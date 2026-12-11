#!/usr/bin/env bash
# Build the ready-to-play Windows download: Luanti + Minetest Game + the aicraft mod + a world
# with the mod on + a launcher. Players extract it, double-click "Play AI Minecraft" and paste
# their API key into the window that opens.
#   tools/package_windows.sh <server URL> <path to minetest_game>
#   e.g. tools/package_windows.sh https://ai.example.com/minecraft /mnt/d/Luanti/games/minetest_game
#        -> dist/AI-Minecraft-Windows.zip
set -eu
cd "$(dirname "$0")/.."
SERVER="${1:?usage: tools/package_windows.sh <server URL> <minetest_game folder>}"
MTG="${2:?usage: tools/package_windows.sh <server URL> <minetest_game folder>}"
LUANTI_VERSION="${LUANTI_VERSION:-5.18.1}"
OUT="dist/AI-Minecraft-Windows.zip"
[ -f "$MTG/game.conf" ] || { echo "no game.conf in $MTG"; exit 1; }

TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT
mkdir -p dist "$TMP/dl"
ZIP="dist/.luanti-$LUANTI_VERSION-win64.zip"
[ -s "$ZIP" ] || curl -fsSL -o "$ZIP" \
  "https://github.com/luanti-org/luanti/releases/download/$LUANTI_VERSION/luanti-$LUANTI_VERSION-win64.zip"
python3 -I -c "import sys,zipfile; zipfile.ZipFile(sys.argv[1]).extractall(sys.argv[2])" "$ZIP" "$TMP/dl"
APP="$TMP/AI Minecraft"
mv "$TMP/dl/luanti-$LUANTI_VERSION-win64" "$APP"

# Minetest Game (the world the mod runs in) and the mod
mkdir -p "$APP/games" "$APP/mods/aicraft" "$APP/worlds/AI Village"
cp -r "$MTG" "$APP/games/minetest_game"
rm -rf "$APP/games/minetest_game/.git"
cp -r mods/aicraft/*.lua mods/aicraft/mod.conf mods/aicraft/settingtypes.txt mods/aicraft/textures "$APP/mods/aicraft/"
cat > "$APP/mods/aicraft/config.txt" <<EOT
# AI Minecraft: Living Pixels AI settings
# You don't need to edit this file: the game asks for your API key the first time you play
# (type /aikey in chat to change it later). Pasting a key after "api_key =" also works.

api_key =

# The Living Pixels AI server (leave this as it is)
server = $SERVER
EOT

# Settings: the mod may use the internet, creative, no damage, the v7 map generator
printf '%s\r\n' "secure.http_mods = aicraft" "creative_mode = true" "enable_damage = false" \
  "mg_name = v7" "menu_last_game = minetest" "maintab_LAST = local" > "$APP/minetest.conf"

# A world with the AI mod already on
printf '%s\n' "gameid = minetest" "world_name = AI Village" "backend = sqlite3" \
  "player_backend = sqlite3" "auth_backend = sqlite3" "mod_storage_backend = sqlite3" \
  "creative_mode = true" "enable_damage = false" "server_announce = false" \
  "load_mod_aicraft = true" > "$APP/worlds/AI Village/world.mt"

cat > "$APP/Play AI Minecraft.bat" <<'EOT'
@echo off
rem Opens the AI Village world directly (no menus).
cd /d "%~dp0bin"
start "" luanti.exe --go --world "%~dp0worlds\AI Village"
EOT
sed -i 's/$/\r/' "$APP/Play AI Minecraft.bat"

cat > "$APP/README - START HERE.txt" <<'EOT'
AI Minecraft by Living Pixels
=============================

1. Double-click "Play AI Minecraft".
   (If Windows says "Windows protected your PC": click "More info", then "Run anyway".)
2. Paste the API key you were given (it starts with lp_) and click "Save key".
3. Play! Aria, Bex and Cody, the AI players, appear in a few seconds.

Things to try (press T to chat):
  Bex, bring me some wood         Cody, follow me        everyone, build a house
  /village   go to the village and talk to the villagers (stand next to one and chat)
  /ai        what the AI players are doing
  /aikey     change your API key
Fly with K (creative mode). Esc opens the menu.

Something wrong? A message in orange appears in chat a few seconds after you join.

This download includes Luanti (luanti.org, LGPL 2.1) and Minetest Game (CC BY-SA 3.0 / LGPL),
both free and open source; their licenses are in the "doc" and "games\minetest_game" folders.
EOT
sed -i 's/$/\r/' "$APP/README - START HERE.txt"

rm -f "$OUT"
python3 - "$TMP" "$OUT" <<'PY'
import os, sys, zipfile
src, out = sys.argv[1], sys.argv[2]
n = 0
with zipfile.ZipFile(out, "w", zipfile.ZIP_DEFLATED) as z:
    for root, _, files in os.walk(os.path.join(src, "AI Minecraft")):
        for f in sorted(files):
            p = os.path.join(root, f); z.write(p, os.path.relpath(p, src)); n += 1
print(f"{n} files")
PY
echo "Built $OUT ($(du -h "$OUT" | cut -f1)) for $SERVER"
