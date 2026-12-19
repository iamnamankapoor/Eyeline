#!/bin/zsh
# Builds Eyeline, installs it to ~/Applications, and opens it.
# Installing to one fixed place keeps the Dock, Spotlight and the icon cache pointed at a single copy.
#
# usage: Tools/run.sh [arguments passed to the app, e.g. --start-prompter]
set -euo pipefail
cd "${0:A:h}/.."

xcodebuild -project Eyeline.xcodeproj -scheme Eyeline -configuration Debug -derivedDataPath build/DerivedData build \
  | grep -E "error|warning: |BUILD" | grep -v -e appintents -e DVT -e CoreSim || true

built="build/DerivedData/Build/Products/Debug/Eyeline.app"
installed="$HOME/Applications/Eyeline.app"
[[ -d "$built" ]] || { echo "Build produced no app." >&2; exit 1 }

# Quit a running copy so the new one replaces it.
osascript -e 'tell application id "app.eyeline.Eyeline" to quit' >/dev/null 2>&1 || true
sleep 1

mkdir -p "$HOME/Applications"
rm -rf "$installed"
cp -R "$built" "$installed"

# Tell macOS the app changed, so it shows the current icon.
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$installed"
touch "$installed"

open "$installed" --args "$@"
echo "Opened $installed"
