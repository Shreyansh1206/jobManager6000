#!/usr/bin/env bash
# Copy the project to the server:  deploy/push.sh ubuntu@ADDRESS [--with-data]
# --with-data also copies the job list. Use it for the first move only: it replaces the server's list.
set -euo pipefail
cd "$(dirname "$0")/.."
key=${JOBS_SSH_KEY:-$HOME/.ssh/claude-234}
export RSYNC_RSH="ssh -i $key -o IdentitiesOnly=yes -o ConnectTimeout=15 -o ServerAliveInterval=5"
ssh() { command ssh -i "$key" -o IdentitiesOnly=yes -o ConnectTimeout=15 -o ServerAliveInterval=5 "$@"; }
host=${1:?usage: deploy/push.sh ubuntu@ADDRESS [--with-data]}
ssh "$host" 'mkdir -p -m 700 ~/Documents/jobManager6000'
rsync -az --delete --exclude .git --exclude .venv --exclude data --exclude app --exclude '*.egg-info' --exclude deploy/iam-policy.json --exclude __pycache__ --exclude .pytest_cache ./ "$host:Documents/jobManager6000/"
if [ "${2:-}" = --with-data ]; then
  if ss -ltn | grep -q 127.0.0.1:8766; then echo "Stop Job Manager on this computer first, so only one copy is running."; exit 1; fi
  ssh "$host" 'if systemctl --user is-active -q jobmanager; then echo "Stop jobmanager on the server first."; exit 1; fi; mkdir -p ~/Documents/jobManager6000/data'
  python3 -c "import sqlite3; a=sqlite3.connect('data/jobs.db'); b=sqlite3.connect('data/copy.db'); a.backup(b); b.close()"
  rsync -az data/copy.db "$host:Documents/jobManager6000/data/jobs.db"
  rm data/copy.db
else
  ssh "$host" 'systemctl --user try-restart jobmanager'
fi
echo Copied.
