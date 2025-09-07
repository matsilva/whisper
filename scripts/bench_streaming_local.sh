#!/usr/bin/env bash
set -euo pipefail

# End-to-end local benchmark: build+run optimized server, wait for health,
# then run the streaming simulator with metrics and optional CSV.
#
# Usage:
#   scripts/bench_streaming_local.sh \
#     --file samples/jfk.wav \
#     [--model models/ggml-large-v3-turbo-q5_1.bin] \
#     [--port 9009] [--threads $(nproc)] \
#     [--window 2000] [--overlap 400] \
#     [--csv out.csv]

PORT=${PORT:-9009}
THREADS=${THREADS:-$(command -v nproc >/dev/null 2>&1 && nproc || sysctl -n hw.ncpu 2>/dev/null || echo 4)}
MODEL=${MODEL:-}
FILE=${FILE:-samples/jfk.wav}
WINDOW_MS=${WINDOW_MS:-2000}
OVERLAP_MS=${OVERLAP_MS:-400}
CSV=${CSV:-}

while [[ $# -gt 0 ]]; do
  case "$1" in
  --port)
    PORT="$2"
    shift 2
    ;;
  --threads)
    THREADS="$2"
    shift 2
    ;;
  --model)
    MODEL="$2"
    shift 2
    ;;
  --file)
    FILE="$2"
    shift 2
    ;;
  --window)
    WINDOW_MS="$2"
    shift 2
    ;;
  --overlap)
    OVERLAP_MS="$2"
    shift 2
    ;;
  --csv)
    CSV="$2"
    shift 2
    ;;
  -h | --help)
    cat <<USAGE
Usage: $0 --file <wav> [--model <path>] [--port 9009] [--threads N] [--window 2000] [--overlap 400] [--csv out.csv]
USAGE
    exit 0
    ;;
  *)
    echo "Unknown arg: $1"
    exit 1
    ;;
  esac
done

BASE_URL="http://127.0.0.1:${PORT}"

echo "[bench] Starting optimized server on port ${PORT} …"
set -m
bash scripts/build_run_whisper_server.sh \
  --optimized --ffmpeg --convert \
  --threads "$THREADS" \
  ${MODEL:+--model "$MODEL"} \
  --host 127.0.0.1 --port "$PORT" \
  >/tmp/whisper-server.log 2>&1 &
SVR_PID=$!

cleanup() {
  if ps -p $SVR_PID >/dev/null 2>&1; then
    echo "[bench] Stopping server (pid=$SVR_PID) …"
    kill $SVR_PID || true
    wait $SVR_PID 2>/dev/null || true
  fi
}
trap cleanup EXIT

echo "[bench] Waiting for health …"
for i in $(seq 1 50); do
  if curl -fsS "$BASE_URL/health" >/dev/null; then
    echo "[bench] Server is healthy"
    break
  fi
  sleep 0.2
  if [[ $i -eq 50 ]]; then
    echo "[bench] Server did not become healthy"
    exit 1
  fi
done

echo "[bench] Running streaming simulator (window=${WINDOW_MS}ms overlap=${OVERLAP_MS}ms) …"
CSV_ARG=()
[[ -n "$CSV" ]] && CSV_ARG=(--csv "$CSV")

scripts/test_streaming_windows.sh \
  --base "$BASE_URL" \
  --file "$FILE" \
  --window "$WINDOW_MS" \
  --overlap "$OVERLAP_MS" \
  "${CSV_ARG[@]}"

echo "[bench] Done. Logs: /tmp/whisper-server.log"
