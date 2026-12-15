#!/usr/bin/env bash
# Build server-pack.mrpack from mods.txt: a Modrinth modpack file that lists each mod's download
# link and checksums (the mods themselves aren't inside it). Prism Launcher, the Modrinth app and
# the server all install from it.
#
# Needs: curl, jq, zip.   Usage: scripts/build-pack.sh
set -euo pipefail
cd "$(dirname "$0")/.."

MC_VERSION=1.21.1
NEOFORGE_VERSION=21.1.268
PACK_NAME="Server pack"
PACK_VERSION=$(date +%Y.%m.%d)
API=https://api.modrinth.com/v2
UA="minecraft-server-pack-builder"

# Each line of mods.txt: a version ID, then optionally "client" or "server" for a mod that only
# runs on that side (the other side skips it). Without one, both need it.
entries=$(sed 's/#.*//' mods.txt | awk 'NF { print $1, ($2 == "" ? "both" : $2) }')
bad=$(awk '$2 != "both" && $2 != "client" && $2 != "server"' <<<"$entries")
[[ -z $bad ]] || { echo "In mods.txt, the side must be client or server: $bad"; exit 1; }
ids=$(awk '{ print $1 }' <<<"$entries" | jq -R . | jq -sc .)
sides=$(jq -Rn '[inputs | split(" ") | { (.[0]): .[1] }] | add' <<<"$entries")
versions=$(curl -fsS -A "$UA" "$API/versions?ids=$(jq -rn --arg i "$ids" '$i|@uri')")

found=$(jq length <<<"$versions"); wanted=$(jq length <<<"$ids")
[[ $found == "$wanted" ]] || { echo "Modrinth knows $found of the $wanted version IDs in mods.txt"; exit 1; }

work=$(mktemp -d); trap 'rm -rf "$work"' EXIT
jq --arg name "$PACK_NAME" --arg ver "$PACK_VERSION" --arg mc "$MC_VERSION" --arg nf "$NEOFORGE_VERSION" \
   --argjson sides "$sides" '{
  formatVersion: 1, game: "minecraft", versionId: $ver, name: $name,
  files: [ .[] | $sides[.id] as $side | (.files | (map(select(.primary)) + .)[0]) | {
    path: ("mods/" + .filename),
    hashes: { sha1: .hashes.sha1, sha512: .hashes.sha512 },
    env: { client: (if $side == "server" then "unsupported" else "required" end),
           server: (if $side == "client" then "unsupported" else "required" end) },
    downloads: [ .url ], fileSize: .size } ],
  dependencies: { minecraft: $mc, neoforge: $nf } }' <<<"$versions" > "$work/modrinth.index.json"

rm -f server-pack.mrpack
(cd "$work" && zip -q -X "$OLDPWD/server-pack.mrpack" modrinth.index.json)
echo "Built server-pack.mrpack ($wanted mods, Minecraft $MC_VERSION, NeoForge $NEOFORGE_VERSION)"
