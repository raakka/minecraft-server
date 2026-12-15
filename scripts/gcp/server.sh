#!/usr/bin/env bash
# Create and look after the Minecraft server on Google Cloud. See scripts/gcp/README.md.
#
# Two VMs: the Minecraft server, which powers itself off when nobody's playing, and a small
# always-on "doorman" that holds the public address and wakes the server when someone joins.
#
# Needs: gcloud (logged in), unzip.   Settings: scripts/gcp/config.env (copy config.env.example).
set -euo pipefail
cd "$(dirname "$0")/../.."

[[ -f scripts/gcp/config.env ]] && source scripts/gcp/config.env
: "${PROJECT:?Set PROJECT in scripts/gcp/config.env}" "${ZONE:?Set ZONE in scripts/gcp/config.env}"
NAME=${NAME:-minecraft}
MACHINE=${MACHINE:-e2-standard-2}
DISK_SIZE=${DISK_SIZE:-30GB}
IDLE_MINUTES=${IDLE_MINUTES:-15}
REGION=${ZONE%-*}
DOOR=$NAME-door
DOOR_SA=$DOOR@$PROJECT.iam.gserviceaccount.com
DOOR_ROLE=projects/$PROJECT/roles/minecraftStarter

g() { gcloud --project "$PROJECT" --quiet "$@"; }
vm_ssh() { g compute ssh "$NAME" --zone "$ZONE" "$@"; }
door_ssh() { g compute ssh "$DOOR" --zone "$ZONE" "$@"; }
status() { g compute instances describe "$1" --zone "$ZONE" --format='value(status)' 2>/dev/null; }
exists() { g "$@" &>/dev/null; }
need_running() {
  [[ $(status "$NAME") == RUNNING ]] ||
    { echo "The Minecraft VM is off. Start it with: scripts/gcp/server.sh start"; exit 1; }
}

# The metadata files: the pack, the icon, and the doorman's script. Left in $meta_dir (delete it
# afterwards); the gcloud arguments are in $server_meta and $door_meta.
metadata() {
  meta_dir=$(mktemp -d)
  unzip -p server-pack.mrpack modrinth.index.json > "$meta_dir/index"
  echo "$IDLE_MINUTES" > "$meta_dir/idle"
  echo "$NAME" > "$meta_dir/target"
  server_meta="startup-script=scripts/gcp/startup.sh,modrinth-index=$meta_dir/index,idle-minutes=$meta_dir/idle"
  door_meta="startup-script=scripts/gcp/door-startup.sh,door-script=scripts/gcp/door.py,door-target=$meta_dir/target"
  if [[ -f scripts/gcp/server-icon.png ]]; then
    base64 -w0 scripts/gcp/server-icon.png > "$meta_dir/icon"
    server_meta+=",server-icon=$meta_dir/icon"
    door_meta+=",server-icon=$meta_dir/icon"
  fi
  [[ -f scripts/gcp/motd.txt ]] && server_meta+=",motd=scripts/gcp/motd.txt"
  return 0
}

ip() { g compute addresses describe "$NAME-ip" --region "$REGION" --format='value(address)'; }

create() {
  metadata
  g services enable compute.googleapis.com

  # Daily snapshot of the server's disk (the world lives on it) at 04:00 UTC, kept for 7 days.
  exists compute resource-policies describe "$NAME-daily" --region "$REGION" ||
    g compute resource-policies create snapshot-schedule "$NAME-daily" --region "$REGION" \
      --daily-schedule --start-time 04:00 --max-retention-days 7 \
      --on-source-disk-delete keep-auto-snapshots

  # No fixed address: players reach it through the doorman. It gets a temporary public IP while
  # it's on, to download things, which costs nothing while it's off.
  g compute instances create "$NAME" --zone "$ZONE" --machine-type "$MACHINE" \
    --image-family ubuntu-2404-lts-amd64 --image-project ubuntu-os-cloud \
    --boot-disk-size "$DISK_SIZE" --boot-disk-type pd-balanced --no-boot-disk-auto-delete \
    --tags minecraft --metadata-from-file "$server_meta"
  g compute disks add-resource-policies "$NAME" --zone "$ZONE" --resource-policies "$NAME-daily"
  rm -rf "$meta_dir"

  door
  echo
  echo "Created. The first boot takes a few minutes (Java, NeoForge, mods, then world generation)."
  echo "Watch it with: scripts/gcp/server.sh logs"
}

# Set up the doorman around an existing Minecraft VM. Safe to run again; it also moves the public
# address over from the Minecraft VM if that still has it (the setup before the doorman existed).
door() {
  metadata
  g services enable compute.googleapis.com iam.googleapis.com

  # A service account that may only look at and start the Minecraft VM.
  exists iam service-accounts describe "$DOOR_SA" ||
    g iam service-accounts create "$DOOR" --display-name "Minecraft doorman"
  exists iam roles describe minecraftStarter --project "$PROJECT" ||
    g iam roles create minecraftStarter --project "$PROJECT" --title "Start the Minecraft VM" \
      --permissions compute.instances.get,compute.instances.start
  local try
  for try in 1 2 3 4 5 6 7; do  # a new service account can take a few seconds to be usable
    g compute instances add-iam-policy-binding "$NAME" --zone "$ZONE" \
      --member "serviceAccount:$DOOR_SA" --role "$DOOR_ROLE" >/dev/null && break
    (( try < 7 )) || { echo "Couldn't let the doorman start the server VM"; exit 1; }
    sleep 10
  done

  # Firewall: the world reaches the doorman; only the doorman reaches the server.
  if exists compute firewall-rules describe "$NAME-allow-minecraft"; then
    g compute firewall-rules update "$NAME-allow-minecraft" --target-tags "$DOOR"
  else
    g compute firewall-rules create "$NAME-allow-minecraft" --network default --direction INGRESS \
      --allow tcp:25565 --target-tags "$DOOR" --source-ranges 0.0.0.0/0
  fi
  exists compute firewall-rules describe "$NAME-from-door" ||
    g compute firewall-rules create "$NAME-from-door" --network default --direction INGRESS \
      --allow tcp:25565 --target-tags minecraft --source-tags "$DOOR"

  # The public address belongs to the doorman. Take it off the Minecraft VM if it's still there,
  # and give that VM a temporary IP instead.
  exists compute addresses describe "$NAME-ip" --region "$REGION" ||
    g compute addresses create "$NAME-ip" --region "$REGION"
  local address nat
  address=$(ip)
  nat=$(g compute instances describe "$NAME" --zone "$ZONE" \
    --format='value(networkInterfaces[0].accessConfigs[0].natIP)')
  if [[ $nat == "$address" ]]; then
    g compute instances delete-access-config "$NAME" --zone "$ZONE" --access-config-name external-nat
    nat=
  fi
  [[ -n $nat ]] || g compute instances add-access-config "$NAME" --zone "$ZONE" --access-config-name external-nat

  # The doorman: an e2-micro, which Google's free tier covers in us-east1, us-central1 and us-west1.
  if exists compute instances describe "$DOOR" --zone "$ZONE"; then
    g compute instances add-metadata "$DOOR" --zone "$ZONE" --metadata-from-file "$door_meta"
    door_ssh --command 'sudo google_metadata_script_runner startup'
  else
    g compute instances create "$DOOR" --zone "$ZONE" --machine-type e2-micro \
      --image-family ubuntu-2404-lts-amd64 --image-project ubuntu-os-cloud \
      --boot-disk-size 10GB --boot-disk-type pd-standard \
      --address "$NAME-ip" --tags "$DOOR" \
      --service-account "$DOOR_SA" --scopes cloud-platform \
      --metadata-from-file "$door_meta"
  fi
  g compute instances add-metadata "$NAME" --zone "$ZONE" --metadata-from-file "$server_meta"
  rm -rf "$meta_dir"
  echo "Doorman set up. Server address: $address"
}

# Push the current pack, scripts, icon and tagline to both VMs. A running server is reinstalled and
# restarted; a stopped one picks the changes up when it next starts.
update() {
  metadata
  g compute instances add-metadata "$NAME" --zone "$ZONE" --metadata-from-file "$server_meta"
  g compute instances add-metadata "$DOOR" --zone "$ZONE" --metadata-from-file "$door_meta"
  rm -rf "$meta_dir"
  door_ssh --command 'sudo google_metadata_script_runner startup'
  if [[ $(status "$NAME") == RUNNING ]]; then
    vm_ssh --command 'sudo google_metadata_script_runner startup'
  else
    echo "The Minecraft VM is off; it'll use the changes when it next starts."
  fi
}

usage() {
  cat <<EOF
Usage: scripts/gcp/server.sh <command>

  create         Create everything: the server VM, the doorman, firewall rules, daily backups
  door           Set up (or refresh) just the doorman around an existing server VM
  update         Push the pack, icon (server-icon.png), tagline (motd.txt) and scripts; restart
  start | stop   Start or stop the Minecraft VM (the doorman also starts it when someone joins)
  status         Show whether each VM is on
  cmd <command>  Type a command into the server console, e.g. cmd whitelist add Steve
  logs [door]    Follow the server's log, or the doorman's (Ctrl-C to quit)
  ssh [door]     Open a shell on the server VM, or the doorman
  ip             Print the server address
EOF
}

case ${1:-} in
  create) create ;;
  door) door ;;
  update) update ;;
  start) g compute instances start "$NAME" --zone "$ZONE"; echo "Server address: $(ip)" ;;
  stop) g compute instances stop "$NAME" --zone "$ZONE" ;;
  status) echo "Minecraft VM: $(status "$NAME")"; echo "Doorman: $(status "$DOOR")" ;;
  cmd) shift; [[ $# -gt 0 ]] || { usage; exit 1; }
       need_running
       vm_ssh --command "echo $(printf '%q' "$*") | sudo tee /run/minecraft.stdin >/dev/null" ;;
  logs) if [[ ${2:-} == door ]]; then door_ssh --command 'sudo journalctl -u minecraft-door -f -n 100'
        else need_running; vm_ssh --command 'sudo journalctl -u minecraft -u minecraft-idle -u google-startup-scripts -f -n 100'; fi ;;
  ssh) if [[ ${2:-} == door ]]; then door_ssh; else need_running; vm_ssh; fi ;;
  ip) ip ;;
  *) usage; exit 1 ;;
esac
