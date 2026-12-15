#!/usr/bin/env bash
# Sets up and starts the Minecraft server. Google runs this as root on the VM at every boot (it's the
# VM's startup-script), and `server.sh update` runs it again after a pack change.
#
# Everything comes from the pack's modrinth.index.json, which server.sh stores in the VM's metadata:
# the NeoForge version, and each mod's download link and checksum. Mods already on disk with the
# right checksum are kept; anything not in the pack is removed from the mods folder.
set -euo pipefail
shopt -s nullglob

DIR=/opt/minecraft
META=http://metadata.google.internal/computeMetadata/v1/instance/attributes

# Mods can't be swapped under a running server.
systemctl stop minecraft.service 2>/dev/null || true

if ! command -v java >/dev/null || ! command -v jq >/dev/null; then
  export DEBIAN_FRONTEND=noninteractive
  apt-get update -q
  apt-get install -yq openjdk-21-jre-headless jq curl
fi

id minecraft &>/dev/null || useradd --system --home-dir "$DIR" --shell /usr/sbin/nologin minecraft
install -d -o minecraft -g minecraft "$DIR" "$DIR/mods"
cd "$DIR"

index=$(curl -fsS -H 'Metadata-Flavor: Google' "$META/modrinth-index")
neoforge=$(jq -r .dependencies.neoforge <<<"$index")
[[ $neoforge =~ ^[0-9][0-9.]*(-beta)?$ ]] || { echo "Unexpected NeoForge version: $neoforge"; exit 1; }

# NeoForge server
if [[ ! -f libraries/net/neoforged/neoforge/$neoforge/unix_args.txt ]]; then
  installer=$(mktemp --suffix=.jar)
  curl -fsSLo "$installer" \
    "https://maven.neoforged.net/releases/net/neoforged/neoforge/$neoforge/neoforge-$neoforge-installer.jar"
  chmod 644 "$installer"
  sudo -u minecraft java -jar "$installer" --installServer
  rm -f "$installer"
fi

# Mods
wanted=$(jq -r '.files[] | select(.env.server != "unsupported") | [.path, .hashes.sha512, .downloads[0]] | @tsv' <<<"$index")
while IFS=$'\t' read -r path sha url; do
  [[ $path =~ ^mods/[^/]+\.jar$ ]] || { echo "Skipping unexpected path: $path"; continue; }
  if [[ -f $path ]] && sha512sum --status -c <<<"$sha  $path"; then continue; fi
  echo "Downloading $path"
  curl -fsSLo "$path.part" "$url"
  sha512sum --status -c <<<"$sha  $path.part" || { echo "Checksum mismatch: $path"; rm -f "$path.part"; exit 1; }
  mv "$path.part" "$path"
done <<<"$wanted"
for jar in mods/*.jar; do
  grep -qxF "$jar" <(cut -f1 <<<"$wanted") || { echo "Removing $jar"; rm -f "$jar"; }
done

# Settings. server.properties is only written the first time, so later changes on the VM stick.
echo "eula=true" > eula.txt
if [[ ! -f server.properties ]]; then
  cat > server.properties <<'EOF'
motd=Our Create server
view-distance=10
simulation-distance=8
EOF
fi
# Icon and tagline, if server.sh sent them (scripts/gcp/server-icon.png and motd.txt). The § colour
# codes go in as \u00A7, the escape Java's properties format understands whatever the encoding.
if icon=$(curl -fsS -H 'Metadata-Flavor: Google' "$META/server-icon"); then
  base64 -d <<<"$icon" > server-icon.png
fi
if motd=$(curl -fsS -H 'Metadata-Flavor: Google' "$META/motd"); then
  motd=$(head -n1 <<<"$motd" | sed 's/\\/\\\\/g; s/§/\\u00A7/g')
  sed -i '/^motd=/d' server.properties
  printf 'motd=%s\n' "$motd" >> server.properties
fi
# Heap: all the VM's memory but 2 GB, which the OS and the JVM's own overhead need.
heap=$(( $(free -m | awk '/^Mem:/{print $2}') - 2048 ))
(( heap >= 1024 )) || heap=1024
printf -- '-Xms%dM\n-Xmx%dM\n' "$heap" "$heap" > user_jvm_args.txt
chown -R minecraft:minecraft "$DIR"

# Service. The console is a pipe: whatever is written to /run/minecraft.stdin is typed into the
# server console (server.sh cmd does this). The log goes to the journal.
cat > /etc/systemd/system/minecraft.socket <<'EOF'
[Unit]
Description=Minecraft server console
PartOf=minecraft.service

[Socket]
ListenFIFO=/run/minecraft.stdin
SocketMode=0600
RemoveOnStop=true
EOF
cat > /etc/systemd/system/minecraft.service <<EOF
[Unit]
Description=Minecraft server (NeoForge $neoforge)
Requires=minecraft.socket
After=network-online.target minecraft.socket
Wants=network-online.target

[Service]
User=minecraft
WorkingDirectory=$DIR
ExecStart=/usr/bin/java @user_jvm_args.txt @libraries/net/neoforged/neoforge/$neoforge/unix_args.txt nogui
StandardInput=socket
StandardOutput=journal
StandardError=journal
Restart=on-failure
RestartSec=30
TimeoutStopSec=180
EOF
systemctl daemon-reload
systemctl start minecraft.service

# Auto-shutdown: once nobody has been connected for idle-minutes, save and power the VM off. The
# doorman (door.py) starts it again when someone tries to join. 0 or unset turns this off.
idle=$(curl -fsS -H 'Metadata-Flavor: Google' "$META/idle-minutes" || echo 0)
if [[ $idle =~ ^[1-9][0-9]*$ ]]; then
  cat > /usr/local/sbin/minecraft-idle-check <<'EOF'
#!/usr/bin/env bash
# Powers the VM off once no one has been connected to Minecraft for $1 minutes.
set -euo pipefail
mark=/run/minecraft-idle-since
now=$(date +%s)
if [[ ! -f $mark ]] || [[ $(ss -Htn state established '( sport = :25565 )' | wc -l) -gt 0 ]]; then
  echo "$now" > "$mark"
  exit 0
fi
if (( now - $(cat "$mark") >= $1 * 60 )); then
  echo "Nobody on for $1 minutes: saving and powering off"
  systemctl stop minecraft.service
  systemctl poweroff
fi
EOF
  chmod 755 /usr/local/sbin/minecraft-idle-check
  cat > /etc/systemd/system/minecraft-idle.service <<EOF
[Unit]
Description=Power off when Minecraft has been empty for $idle minutes

[Service]
Type=oneshot
ExecStart=/usr/local/sbin/minecraft-idle-check $idle
EOF
  cat > /etc/systemd/system/minecraft-idle.timer <<'EOF'
[Unit]
Description=Check every minute whether anyone is playing

[Timer]
OnBootSec=1min
OnUnitActiveSec=1min

[Install]
WantedBy=timers.target
EOF
  systemctl daemon-reload
  systemctl enable --now minecraft-idle.timer
  echo "Auto-shutdown after $idle idle minutes"
else
  systemctl disable --now minecraft-idle.timer 2>/dev/null || true
fi
echo "Minecraft server started (NeoForge $neoforge, ${heap} MB heap)"
