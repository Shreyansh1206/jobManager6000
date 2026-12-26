#!/usr/bin/env bash
# Put the browser extension on this computer, set up for your server:  deploy/install-extension.sh https://ADDRESS
# The first time, turn on Developer mode on your browser's extensions page, choose "Load unpacked" and pick the folder printed below.
# After running this again, press the reload arrow on the extension's card there.
set -euo pipefail
cd "$(dirname "$0")/.."
server=${1:?Usage: deploy/install-extension.sh https://ADDRESS}
server=${server%/}
[[ $server =~ ^https://[A-Za-z0-9.-]+$ || $server =~ ^http://127\.0\.0\.1:[0-9]+$ ]] || { echo "The address must look like https://name.example"; exit 1; }
to=${2:-$HOME/JobManager/browser-extension}
mkdir -p "$to"
cp extension/popup.html extension/popup.js "$to/"
cp app/assets/logo.png "$to/icon.png"
sed "s|SERVER|$server|" extension/manifest.json > "$to/manifest.json"
echo "Ready in $to"
