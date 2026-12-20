#!/usr/bin/env bash
# Build the phone app and offer it to your phone as an update:  deploy/publish-app.sh ubuntu@ADDRESS
# Raise the number after "+" in app/pubspec.yaml first; phones only take a higher one.
set -euo pipefail
cd "$(dirname "$0")/.."
key=${JOBS_SSH_KEY:-$HOME/.ssh/claude-234}
host=${1:?Usage: deploy/publish-app.sh ubuntu@ADDRESS}
remote() { ssh -i "$key" -o IdentitiesOnly=yes "$host" "$@"; }
version=$(sed -n 's/^version: //p' app/pubspec.yaml)
(cd app && flutter analyze && flutter test && JAVA_TOOL_OPTIONS=-Djava.net.preferIPv4Stack=true flutter build apk --release --target-platform android-arm64)
apk=app/build/app/outputs/flutter-apk/app-release.apk
sum=$(sha256sum "$apk" | cut -d' ' -f1)
remote 'mkdir -p -m 700 ~/Documents/jobManager6000/data/app'
rsync -a -e "ssh -i $key -o IdentitiesOnly=yes" "$apk" "$host:Documents/jobManager6000/data/app/$sum.apk"
remote "cd ~/Documents/jobManager6000 && ~/.local/bin/uv run --no-dev jobs publish '$version' '$sum' && find data/app -name '*.apk' ! -name '$sum.apk' -delete"
