#!/usr/bin/env bash
# Start a fresh engine, run the end-to-end simulator against it, then stop it.
# The simulator compares every routing table against an independent
# Floyd-Warshall oracle after each topology event.
set -euo pipefail

PORT=${1:-8080}
ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
LOG=$(mktemp)

java -cp "$ROOT/build" cpe "$PORT" 2>"$LOG" &
ENGINE=$!
trap 'kill "$ENGINE" 2>/dev/null || true; rm -f "$LOG"' EXIT

for _ in $(seq 1 50); do
    grep -q '^READY' "$LOG" && break
    sleep 0.1
done
grep -q '^READY' "$LOG" || { echo "engine did not start:"; cat "$LOG"; exit 1; }

python3 "$ROOT/test/TopologySimulator.py" --port "$PORT"
