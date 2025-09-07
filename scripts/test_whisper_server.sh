#!/usr/bin/env bash
set -euo pipefail

# Simple smoke test for whisper-server
# Requires: running server, curl, python3
# Usage: scripts/test_whisper_server.sh [--base http://127.0.0.1:9009] [--format json] [--file samples/jfk.wav]

BASE_URL=${BASE_URL:-http://127.0.0.1:9009}
RESPONSE_FORMAT=${RESPONSE_FORMAT:-json}
FILE=${FILE:-}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --base) BASE_URL="$2"; shift 2 ;;
    --format) RESPONSE_FORMAT="$2"; shift 2 ;;
    --file) FILE="$2"; shift 2 ;;
    -h|--help)
      echo "Usage: $0 [--base http://127.0.0.1:9009] [--format json|verbose_json|text] [--file samples/jfk.wav]"; exit 0 ;;
    *) echo "Unknown arg: $1"; exit 1 ;;
  esac
done

echo "[check] Health at $BASE_URL/health …"
curl -fsS "$BASE_URL/health" | sed -e 's/.*/[ok] &/'

TMP_DIR=$(mktemp -d)
if [[ -z "$FILE" ]]; then
  if [[ -f samples/jfk.wav ]]; then
    FILE="samples/jfk.wav"
    echo "[use] Using existing sample: $FILE"
  else
    FILE="$TMP_DIR/test-16k.wav"
    echo "[gen] Creating 2s 16 kHz mono test tone … ($FILE)"
    python3 - "$FILE" <<'PY'
import sys, wave, math, struct
path = sys.argv[1]
sr = 16000
sec = 2
freq = 440.0
amp = 0.25
n = sr*sec
with wave.open(path, 'w') as w:
    w.setnchannels(1)
    w.setsampwidth(2)
    w.setframerate(sr)
    for i in range(n):
        v = int(max(-1.0, min(1.0, amp*math.sin(2*math.pi*freq*i/sr))) * 32767)
        w.writeframes(struct.pack('<h', v))
print(path)
PY
  fi
fi

echo "[post] /inference (response_format=$RESPONSE_FORMAT) …"
HTTP_CODE=$(curl -sS -o "$TMP_DIR/resp.json" -w "%{http_code}" \
  -F "file=@$FILE;type=audio/wav" \
  -F "language=en" \
  -F "response_format=$RESPONSE_FORMAT" \
  "$BASE_URL/inference")

if [[ "$HTTP_CODE" != "200" ]]; then
  echo "[fail] HTTP $HTTP_CODE" >&2
  cat "$TMP_DIR/resp.json" >&2 || true
  exit 1
fi

echo "[ok] Inference succeeded (HTTP 200). Snippet:"
head -c 300 "$TMP_DIR/resp.json"; echo

rm -rf "$TMP_DIR"
