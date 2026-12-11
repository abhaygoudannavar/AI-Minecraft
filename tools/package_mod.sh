#!/usr/bin/env bash
# Build the zip players download: the aicraft mod folder with a config.txt for their API key.
#   tools/package_mod.sh https://ai.example.com/minecraft      -> dist/AI-Minecraft-mod.zip
set -eu
cd "$(dirname "$0")/.."
SERVER="${1:?usage: tools/package_mod.sh <server URL, e.g. https://ai.example.com/minecraft>}"
OUT="dist/AI-Minecraft-mod.zip"
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

mkdir -p "$TMP/aicraft" dist
cp -r mods/aicraft/*.lua mods/aicraft/mod.conf mods/aicraft/settingtypes.txt mods/aicraft/textures "$TMP/aicraft/"

cat > "$TMP/aicraft/config.txt" <<EOT
# AI Minecraft: Living Pixels AI settings
#
# The game asks for your API key the first time you play (/aikey changes it).
# Or paste it after "api_key =" below and save this file.
# Don't share your key: requests made with it count toward your daily limit.

api_key =

# The Living Pixels AI server (leave this as it is)
server = $SERVER
EOT

cat > "$TMP/aicraft/HOW_TO_INSTALL.txt" <<'EOT'
AI Minecraft: talking villagers and AI players for Luanti (Minetest)
====================================================================

1. Install Luanti (free) from https://www.luanti.org/downloads/
2. Start Luanti, open the "Content" tab, choose "Browse online content",
   find "Minetest Game" and click Install. Close Luanti.
3. Open Luanti's "mods" folder and put this "aicraft" folder inside it:
     Windows:  the "mods" folder next to the Luanti program
               (or %APPDATA%\Minetest\mods)
     Linux:    ~/.minetest/mods   (Flatpak: ~/.var/app/org.luanti.luanti/.minetest/mods)
     macOS:    ~/Library/Application Support/minetest/mods
   It must end up as  mods/aicraft/init.lua  (not mods/aicraft/aicraft/init.lua).
4. Your API key: the game asks for it the first time you play (type /aikey in chat
   to change it later). Or open aicraft/config.txt, paste it after "api_key =" and save.
5. Start Luanti. Settings, tick "Show advanced settings", search for "HTTP mods"
   (secure.http_mods) and enter:  aicraft
   (Luanti only lets mods use the internet if you allow them here.) Restart Luanti.
6. Start tab: choose "Minetest Game", create a New world, select it, click
   "Select Mods", enable "aicraft", Save. Then Play Game.

A village is built near where you spawn. Talk to villagers by standing next to them and
typing in chat (press T). Aria, Bex and Cody, the AI players, live on their own; give them
orders in chat, e.g. "Bex, bring me some wood".

If something is wrong, a message in orange appears in chat a few seconds after you join.
EOT

rm -f "$OUT"
python3 - "$TMP" "$OUT" <<'PY'
import os, sys, zipfile
src, out = sys.argv[1], sys.argv[2]
with zipfile.ZipFile(out, "w", zipfile.ZIP_DEFLATED) as z:
    for root, _, files in os.walk(os.path.join(src, "aicraft")):
        for f in sorted(files):
            path = os.path.join(root, f)
            z.write(path, os.path.relpath(path, src))
    print("\n".join(f"  {i.filename}" for i in z.infolist()))
PY
echo "Built $OUT for $SERVER"
