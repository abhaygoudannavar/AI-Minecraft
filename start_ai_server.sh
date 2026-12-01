#!/usr/bin/env bash
# Dedicated server: the AI players keep living even when no human is connected.
# Windows: double-click "AI Minecraft" on the desktop (connects the Windows game client).
# Or join manually from any client: address = WSL IP (hostname -I), port 30000.
cd "$(dirname "$0")"
if pgrep -f "minetest --server --world $HOME/.minetest/worlds/ai_demo" >/dev/null; then
  echo "AI Minecraft server is already running."; exit 0
fi
if ! curl -s http://127.0.0.1:8100/health >/dev/null; then
  nohup ai_brain/run.sh >> ai_brain/brain.log 2>&1 &
  for i in $(seq 1 20); do curl -s http://127.0.0.1:8100/health >/dev/null && break; sleep 0.5; done
fi
[ -d "$HOME/.minetest/worlds/ai_demo" ] || tools/make_demo_world.sh
echo "AI Minecraft server starting on $(hostname -I | awk '{print $1}'):30000  |  dashboard: http://localhost:8100"
exec minetest --server --world "$HOME/.minetest/worlds/ai_demo" --gameid minetest --port 30000
