#!/usr/bin/env bash
# Start the AI brain (villager chat + AI players). Dashboard: http://localhost:8100
cd "$(dirname "$0")"
exec ./venv/bin/uvicorn main:app --host 127.0.0.1 --port 8100 --log-level warning
