#!/usr/bin/env bash
# Builds the plugin and copies it into OpenTabletDriver's plugin folder.
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
dest="$HOME/Library/Application Support/OpenTabletDriver/Plugins/PrecisionMode"

dotnet build "$root/plugin" -c Release
mkdir -p "$dest"
cp "$root/plugin/bin/Release/net10.0/PrecisionMode.dll" "$dest/"
echo "Installed to $dest"
echo "Restart OpenTabletDriver, then enable the \"Precision Mode\" filter and click Apply and Save."
