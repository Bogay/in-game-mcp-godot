#!/bin/bash
# Builds dist/in-game-mcp-server-<version>.zip from the committed HEAD, the same way
# GitHub and the Godot Asset Library build release downloads (.gitattributes export-ignore).
# Usage: scripts/package_addon.sh
set -euo pipefail
cd "$(dirname "$0")/.."
version=$(sed -n 's/^version="\(.*\)"$/\1/p' addons/mcp_server/plugin.cfg)
if [ -z "$version" ]; then
    echo "No version in addons/mcp_server/plugin.cfg" >&2
    exit 1
fi
if ! grep -q "## \[$version\]" CHANGELOG.md; then
    echo "CHANGELOG.md has no section for $version" >&2
    exit 1
fi
if [ -n "$(git status --porcelain -- addons/mcp_server CHANGELOG.md README.md LICENSE)" ]; then
    echo "Warning: uncommitted changes in the addon are not in the archive (it is built from HEAD)." >&2
fi
mkdir -p dist
out="dist/in-game-mcp-server-$version.zip"
git archive --format=zip -o "$out" HEAD
# Sanity checks: the addon is there, nothing that would overwrite a user's project is.
listing=$(unzip -Z1 "$out" 2>/dev/null || python3 -c "import sys,zipfile; print('\n'.join(zipfile.ZipFile(sys.argv[1]).namelist()))" "$out")
for required in addons/mcp_server/plugin.cfg addons/mcp_server/mcp_server.gd addons/mcp_server/docs/tools.md LICENSE CHANGELOG.md; do
    grep -qx "$required" <<< "$listing" || { echo "Missing $required in $out" >&2; exit 1; }
done
if grep -qE '^(project\.godot|addons/mold/|tests/|node_modules/)' <<< "$listing"; then
    echo "The archive contains files that must not ship:" >&2
    grep -E '^(project\.godot|addons/mold/|tests/|node_modules/)' <<< "$listing" >&2
    exit 1
fi
echo "Built $out ($(grep -c . <<< "$listing") entries)."
