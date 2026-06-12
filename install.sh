#!/usr/bin/env bash
# GW Deck Modder — one-shot bootstrap installer.
#
# Run it straight from the internet (no clone needed):
#   curl -fsSL https://raw.githubusercontent.com/McPeyen/GuildWarsDeck/main/install.sh | bash
#
# It downloads the three scripts that make up the tool into ~/gw-deck-modder/
# and launches the menu. Re-running it just refreshes those scripts to the
# latest version. Nothing is installed system-wide and no root/sudo is used.
set -euo pipefail

REPO="McPeyen/GuildWarsDeck"
BRANCH="main"
RAW="https://raw.githubusercontent.com/$REPO/$BRANCH"
DEST="$HOME/gw-deck-modder"
FILES=(gw-deck-modder.sh steam-shortcuts.py mega_get.py)

# Read interactive prompts from the real terminal, not from the curl pipe.
TTY=/dev/tty; [ -e "$TTY" ] || TTY=/dev/stdin

pause() { read -n1 -rsp $'\nPress any key to close...\n' <"$TTY" 2>/dev/null || true; }
fail()  { echo "  ERROR: $*" >&2; pause; exit 1; }

command -v curl >/dev/null || fail "curl is required but not found."

echo "Installing GW Deck Modder into $DEST ..."
mkdir -p "$DEST/mods"
for f in "${FILES[@]}"; do
    echo "  downloading $f"
    curl -fsSL "$RAW/$f" -o "$DEST/$f.tmp" || fail "could not download $f (check your internet)."
    mv "$DEST/$f.tmp" "$DEST/$f"
done
chmod +x "$DEST/gw-deck-modder.sh" "$DEST"/*.py

echo "Done. Starting GW Deck Modder..."
echo
bash "$DEST/gw-deck-modder.sh" <"$TTY" || true
pause
