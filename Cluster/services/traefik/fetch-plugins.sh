#!/bin/sh
# Init container script for Traefik (runs on the Traefik image, which has
# wget, unzip and sha256sum).
#
# Arguments: groups of four, one per plugin:
#   <name> <module> <version> <sha256>
#
# Fetches each plugin archive into the plugins-local emptyDir, checks its
# sha256 and unpacks it to /plugins-local/<name>. An emptyDir survives a node
# reboot, so after a power outage the cached archive is used and no network is
# needed. A new pod retries until the download works; it stays un-Ready
# meanwhile, and a rollout keeps the old pods serving (maxUnavailable 0).
set -eu

fetch() {
  name=$1; module=$2; version=$3; sum=$4
  zip=/plugins-local/archives/$name-$version.zip
  dest=/plugins-local/$name

  if [ -f "$zip" ] && [ -f "$dest/.traefik.yml" ] && echo "$sum  $zip" | sha256sum -c -s; then
    echo "$name $version: cached archive verified"
    return 0
  fi

  mkdir -p /plugins-local/archives
  tries=0
  until wget -q -T 20 -O "$zip.tmp" "https://plugins.traefik.io/public/download/$module/$version" &&
    echo "$sum  $zip.tmp" | sha256sum -c -s; do
    tries=$((tries + 1))
    echo "$name $version: download or hash check failed (try $tries), retrying in 15 s"
    rm -f "$zip.tmp"
    sleep 15
  done
  mv "$zip.tmp" "$zip"

  rm -rf "$dest" "$dest.unpack"
  mkdir -p "$dest.unpack"
  unzip -q -o "$zip" -d "$dest.unpack"

  # GitHub zipballs wrap the files in one top-level folder.
  manifest=$(find "$dest.unpack" -maxdepth 2 -name .traefik.yml | head -n 1)
  [ -n "$manifest" ] || { echo "$name: no .traefik.yml in archive"; exit 1; }
  mv "$(dirname "$manifest")" "$dest"
  rm -rf "$dest.unpack"
  echo "$name $version: downloaded and verified"
}

if [ $(($# % 4)) -ne 0 ] || [ $# -eq 0 ]; then
  echo "usage: fetch-plugins.sh <name> <module> <version> <sha256> ..." >&2
  exit 1
fi

while [ $# -ge 4 ]; do
  fetch "$1" "$2" "$3" "$4"
  shift 4
done
