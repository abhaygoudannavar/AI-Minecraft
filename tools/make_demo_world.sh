#!/usr/bin/env bash
# Create the "ai_demo" world (fixed seed, creative, no damage, aicraft enabled).
# Usage: tools/make_demo_world.sh [--reset]
set -e
WORLD="${WORLD:-ai_demo}"
W="$HOME/.minetest/worlds/$WORLD"
if [ -d "$W" ] && [ "$1" != "--reset" ]; then echo "World exists: $W (use --reset to recreate)"; exit 0; fi
rm -rf "$W"; mkdir -p "$W"
cat > "$W/world.mt" <<EOT
gameid = minetest
world_name = $WORLD
backend = sqlite3
player_backend = sqlite3
auth_backend = sqlite3
mod_storage_backend = sqlite3
creative_mode = true
enable_damage = false
server_announce = false
load_mod_aicraft = true
EOT
cat > "$W/map_meta.txt" <<EOT
mg_name = v7
seed = ${SEED:-424242}
water_level = 1
chunksize = 5
mg_flags = caves, dungeons, light, decorations, biomes, ores
mgv7_spflags = mountains, ridges, nofloatlands, caverns
[end_of_params]
EOT
if [ "$WORLD" = "ai_demo" ]; then   # only the demo world owns the main brain's memory
  DATA="$(cd "$(dirname "$0")/.." && pwd)/ai_brain/data"
  rm -f "$DATA/"agent_*.json "$DATA/skills.json"
  curl -s -X POST http://127.0.0.1:8100/reset >/dev/null 2>&1 || true
fi
echo "Created $W (seed ${SEED:-424242}); AI memory reset."
