#!/usr/bin/env bash
# Build the Linux desktop app and put it in your app menu. Run it again to update.
# To remove it: delete ~/.local/opt/jobmanager and ~/.local/share/applications/dev.jobmanager.jobmanager_app.desktop
set -euo pipefail
cd "$(dirname "$0")/.."
id=dev.jobmanager.jobmanager_app
to=$HOME/.local/opt/jobmanager
share=${XDG_DATA_HOME:-$HOME/.local/share}
(cd app && flutter build linux --release --no-pub)
mkdir -p "$to" "$share/applications"
rsync -a --delete app/build/linux/x64/release/bundle/ "$to/"
install -Dm644 app/assets/logo.png "$share/icons/hicolor/512x512/apps/$id.png"
cat > "$share/applications/$id.desktop" <<D
[Desktop Entry]
Type=Application
Name=Job Manager
Comment=Find, prepare and follow internship applications
Exec="$to/jobmanager_app"
Icon=$id
StartupWMClass=$id
Categories=Office;
Terminal=false
D
gtk-update-icon-cache -q -t "$share/icons/hicolor" 2>/dev/null || true
update-desktop-database "$share/applications" 2>/dev/null || true
echo "Installed $(sed -n 's/^version: //p' app/pubspec.yaml). Open Job Manager from your app menu."
