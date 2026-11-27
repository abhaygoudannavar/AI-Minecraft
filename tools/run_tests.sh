#!/usr/bin/env bash
# Run the project's tests on a separate "ai_test" world (never touches ai_demo).
#   tools/run_tests.sh             offline tests: brain logic + in-game unit tests (~40 s, no AI calls)
#   tools/run_tests.sh --scenario  live AI scenario (~5 min, uses Groq quota)
set -u
cd "$(dirname "$0")/.."
MODE=unit; [ "${1:-}" = "--scenario" ] && MODE=scenario
TMP=$(mktemp -d)
FAIL=0

if [ "$MODE" = unit ]; then
  echo "== Brain logic tests (Python, offline)"
  (cd ai_brain && BRAIN_DATA="$TMP/brain" ./venv/bin/python test_agent.py) || FAIL=1
fi

echo "== In-game $MODE tests (headless server on port 30999)"
WORLD=ai_test tools/make_demo_world.sh --reset >/dev/null
BASE="$HOME/.minetest/minetest.conf"; [ -f "$BASE" ] || BASE=minetest.conf.example
grep -vE '^(aicraft\.|secure\.http_mods|max_forceloaded_blocks)' "$BASE" > "$TMP/test.conf"
cat >> "$TMP/test.conf" <<EOT
secure.http_mods = aicraft
max_forceloaded_blocks = 64
aicraft.brain_url = http://127.0.0.1:8101
aicraft.test = $MODE
aicraft.idle_when_empty = $([ "$MODE" = scenario ] && echo false || echo true)
EOT

if [ "$MODE" = scenario ]; then
  (cd ai_brain && BRAIN_DATA="$TMP/brain" exec ./venv/bin/uvicorn main:app --host 127.0.0.1 --port 8101 \
     --log-level warning > "$TMP/brain.log" 2>&1) &
  BRAIN_PID=$!
  trap 'kill $BRAIN_PID 2>/dev/null' EXIT
  for i in $(seq 1 30); do curl -s http://127.0.0.1:8101/health >/dev/null && break; sleep 0.5; done
fi

timeout $([ "$MODE" = scenario ] && echo 330 || echo 90) minetest --server --config "$TMP/test.conf" \
  --world "$HOME/.minetest/worlds/ai_test" --gameid minetest --port 30999 --logfile "$TMP/server.log" >/dev/null 2>&1
grep -o '\[aicraft-test\].*' "$TMP/server.log" | sed 's/\[aicraft-test\] /  /'
grep -E 'ERROR\[|stack traceback' "$TMP/server.log" | grep -v 'HTTPFetch' && FAIL=1
grep -qE '\[aicraft-test\] RESULT [0-9]+ passed, 0 failed' "$TMP/server.log" || FAIL=1
[ "$MODE" = scenario ] && echo "  (game chat during the test: grep '\[chat\]' $TMP/server.log)"
if [ $FAIL = 0 ]; then echo "ALL TESTS PASSED"; else echo "SOME TESTS FAILED (logs: $TMP)"; fi
exit $FAIL
