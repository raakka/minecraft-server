#!/usr/bin/env bash
# Sets up the doorman (door.py) on the small always-on VM. Google runs this as root at every boot,
# and `server.sh update` runs it again. door.py, the icon and the Minecraft VM's name come from this
# VM's metadata, which server.sh sets.
set -euo pipefail

md() { curl -fsS -H 'Metadata-Flavor: Google' "http://metadata.google.internal/computeMetadata/v1/$1"; }

command -v python3 >/dev/null || {
  apt-get update -q
  DEBIAN_FRONTEND=noninteractive apt-get install -yq python3
}

install -d /opt/door
md instance/attributes/door-script > /opt/door/door.py.new
mv /opt/door/door.py.new /opt/door/door.py
if icon=$(md instance/attributes/server-icon); then
  base64 -d <<<"$icon" > /opt/door/server-icon.png
else
  rm -f /opt/door/server-icon.png
fi

project=$(md project/project-id)
zone=$(md instance/zone)
zone=${zone##*/}
target=$(md instance/attributes/door-target)

cat > /etc/systemd/system/minecraft-door.service <<EOF
[Unit]
Description=Minecraft doorman (wakes $target when someone joins)
After=network-online.target
Wants=network-online.target

[Service]
ExecStart=/usr/bin/python3 -I /opt/door/door.py
Environment=PROJECT=$project ZONE=$zone TARGET=$target
DynamicUser=yes
Restart=always
RestartSec=5

[Install]
WantedBy=multi-user.target
EOF
systemctl daemon-reload
systemctl enable minecraft-door.service
systemctl restart minecraft-door.service
echo "Doorman running for $target"
