#!/usr/bin/env bash
# One command for the demo: start the AI brain (if needed) and open the AI Minecraft world.
cd "$(dirname "$0")"
if ! curl -s http://127.0.0.1:8100/health >/dev/null; then
  echo "Starting AI brain (log: ai_brain/brain.log)..."
  nohup ai_brain/run.sh > ai_brain/brain.log 2>&1 &
  for i in $(seq 1 20); do curl -s http://127.0.0.1:8100/health >/dev/null && break; sleep 0.5; done
fi
[ -d "$HOME/.minetest/worlds/ai_demo" ] || tools/make_demo_world.sh
echo "Dashboard: http://localhost:8100"
exec minetest --go --world "$HOME/.minetest/worlds/ai_demo"
