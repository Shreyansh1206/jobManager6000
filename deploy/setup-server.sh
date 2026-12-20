#!/usr/bin/env bash
# Run once on a fresh Ubuntu server, as the normal "ubuntu" user, after deploy/push.sh has copied the project.
set -euo pipefail
cd "$HOME/Documents/jobManager6000"
export PATH="$HOME/.local/bin:$PATH"
sudo apt-get update -qq
sudo apt-get install -y -qq curl unattended-upgrades
sudo timedatectl set-timezone Asia/Kolkata   # daily search and report times follow this
command -v uv >/dev/null || curl -LsSf https://astral.sh/uv/install.sh | sh
command -v claude >/dev/null || curl -fsSL https://claude.ai/install.sh | bash
command -v tailscale >/dev/null || curl -fsSL https://tailscale.com/install.sh | sh
uv sync --no-dev
mkdir -p ~/.config/systemd/user
cp deploy/jobmanager.service ~/.config/systemd/user/
sudo loginctl enable-linger "$USER"
echo "Next, on this server:
  1. claude                         sign in with your Pro account, then exit
  2. sudo tailscale up              open the link it prints
  3. sudo tailscale serve --bg 8766
  4. systemctl --user daemon-reload && systemctl --user enable --now jobmanager
  5. uv run jobs pair"
