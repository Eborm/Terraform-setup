#!/bin/bash
# Init container script for the Minecraft server (runs on the server image,
# which has curl, jq and sha*sum).
#
# Arguments: groups of three, one per plugin or datapack:
#   <path under /data> <checksum> <url>
# The checksum is sha512 (128 characters) or sha256 (64 characters).
#
# 1. Downloads every file to its path and checks its checksum. A file that is
#    already there and matches is kept, so a restart needs no download.
# 2. Removes every other jar from /data/plugins: the list in Terraform is the
#    complete list of plugins. Plugin data folders are never touched, and
#    datapacks are never removed: a world can break without them.
# 3. Adds the bans from /seed to the server's ban lists, once per version of
#    the seed. Bans made in the game stay, and a seeded ban that is lifted in
#    the game does not come back.
set -euo pipefail

plugins=/data/plugins

verify() { # <checksum> <file>
  case ${#1} in
    128) echo "$1  $2" | sha512sum -c --status ;;
    64) echo "$1  $2" | sha256sum -c --status ;;
    *) echo "checksum of $2 is neither sha512 nor sha256" >&2; exit 1 ;;
  esac
}

if [ $(($# % 3)) -ne 0 ] || [ $# -eq 0 ]; then
  echo "usage: prepare.sh <path> <checksum> <url> ..." >&2
  exit 1
fi

# These folders hold files that are mounted into the server container. Created
# here, they belong to the server's user and not to root.
mkdir -p "$plugins/GrimAC" "$plugins/FasterMinecarts"

declare -A wanted
while [ $# -ge 3 ]; do
  name=$1; sum=$2; url=$3
  shift 3
  file=/data/$name
  wanted[$file]=1
  mkdir -p "$(dirname "$file")"

  if [ -f "$file" ] && verify "$sum" "$file"; then
    echo "$name: already present and verified"
    continue
  fi

  until curl -fsSL --retry 3 --connect-timeout 20 --max-time 300 -o "$file.tmp" "$url" && verify "$sum" "$file.tmp"; do
    echo "$name: download or checksum failed, retrying in 15 s"
    rm -f "$file.tmp"
    sleep 15
  done
  mv "$file.tmp" "$file"
  echo "$name: downloaded and verified"
done

for jar in "$plugins"/*.jar; do
  [ -e "$jar" ] || continue
  if [ -z "${wanted[$jar]:-}" ]; then
    echo "removing $(basename "$jar"): not in the plugin list"
    rm -f "$jar"
  fi
done

seed() { # <file> <key>
  src=/seed/$1; dst=/data/$1; marker=/data/.seeded-$1
  hash=$(sha256sum <"$src" | cut -d' ' -f1)
  if [ -f "$marker" ] && [ "$(cat "$marker")" = "$hash" ]; then
    return 0
  fi
  [ -s "$dst" ] || echo '[]' >"$dst"
  jq -s --arg key "$2" '
    .[0] as $current
    | $current + [.[1][] | select(.[$key] as $id | any($current[]; .[$key] == $id) | not)]
  ' "$dst" "$src" >"$dst.tmp"
  mv "$dst.tmp" "$dst"
  echo "$hash" >"$marker"
  echo "$1: $(jq length "$dst") entries after adding the seed"
}

seed banned-players.json uuid
seed banned-ips.json ip
