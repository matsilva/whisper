#!/usr/bin/env bash
set -euo pipefail

# Simulate streaming by slicing audio into overlapping windows
# and POSTing each slice to /inference, emitting partial/final.
#
# Usage:
#   scripts/test_streaming_windows.sh \
#     --base http://127.0.0.1:9009 \
#     --file samples/jfk.wav \
#     --window 3000 --overlap 500 \
#     [--format json|verbose_json] [--language en]
#

BASE_URL=${BASE_URL:-http://127.0.0.1:9009}
FILE=${FILE:-samples/jfk.wav}
WINDOW_MS=${WINDOW_MS:-3000}
OVERLAP_MS=${OVERLAP_MS:-500}
RESPONSE_FORMAT=${RESPONSE_FORMAT:-json}
LANGUAGE=${LANGUAGE:-en}
# Tuning knobs sent per request
GREEDY=${GREEDY:-1}           # if 1: best_of=1, beam_size=-1
NO_FALLBACK=${NO_FALLBACK:-1} # if 1: temperature_inc=0.0
NO_TIMESTAMPS=${NO_TIMESTAMPS:-1} # if 1: no_timestamps=true
AUDIO_CTX=${AUDIO_CTX:-0}
CSV=${CSV:-}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --base) BASE_URL="$2"; shift 2 ;;
    --file) FILE="$2"; shift 2 ;;
    --window) WINDOW_MS="$2"; shift 2 ;;
    --overlap) OVERLAP_MS="$2"; shift 2 ;;
    --format) RESPONSE_FORMAT="$2"; shift 2 ;;
    --language) LANGUAGE="$2"; shift 2 ;;
    --csv) CSV="$2"; shift 2 ;;
    -h|--help)
      cat <<USAGE
Usage: $0 --base <url> --file <wav> --window <ms> --overlap <ms> [--format json|verbose_json] [--language en] [--csv out.csv]

Env/flags affecting decoder per request:
  GREEDY=1          # set best_of=1 beam_size=-1 (default)
  NO_FALLBACK=1     # set temperature_inc=0.0 to disable fallback (default)
  NO_TIMESTAMPS=1   # no_timestamps=true (default)
  AUDIO_CTX=0       # audio context tokens (0 = auto/all)
USAGE
      exit 0 ;;
    *) echo "Unknown arg: $1"; exit 1 ;;
  esac
done

if [[ ! -f "$FILE" ]]; then
  echo "Input file not found: $FILE" >&2
  exit 2
fi

echo "[check] Health at $BASE_URL/health …"
curl -fsS "$BASE_URL/health" | sed -e 's/.*/[ok] &/'

TMP_DIR=$(mktemp -d)
trap 'rm -rf "$TMP_DIR"' EXIT

echo "[slice] Preparing windows: window=${WINDOW_MS}ms overlap=${OVERLAP_MS}ms"
python3 - "$FILE" "$WINDOW_MS" "$OVERLAP_MS" "$TMP_DIR" <<'PY'
import sys, wave, math, os, struct
src = sys.argv[1]
win_ms = int(sys.argv[2])
ovl_ms = int(sys.argv[3])
outdir = sys.argv[4]

with wave.open(src, 'rb') as r:
    ch = r.getnchannels()
    sw = r.getsampwidth()
    sr = r.getframerate()
    n  = r.getnframes()
    data = r.readframes(n)

bytes_per_frame = ch * sw
total_ms = int(n * 1000 / sr)

def write_slice(start_frame, end_frame, idx):
    frames = data[start_frame*bytes_per_frame:end_frame*bytes_per_frame]
    start_ms = int(start_frame * 1000 / sr)
    end_ms   = int(end_frame   * 1000 / sr)
    path = os.path.join(outdir, f"slice_{idx:04d}_{start_ms:06d}_{end_ms:06d}.wav")
    with wave.open(path, 'wb') as w:
        w.setnchannels(ch)
        w.setsampwidth(sw)
        w.setframerate(sr)
        w.writeframes(frames)
    print(f"{path}\t{start_ms}\t{end_ms}")

step_ms = max(1, win_ms - ovl_ms)
pos_ms = 0
idx = 0
while pos_ms < total_ms:
    start_frame = int(pos_ms * sr / 1000)
    end_ms = min(total_ms, pos_ms + win_ms)
    end_frame = int(end_ms * sr / 1000)
    if end_frame <= start_frame:
        break
    write_slice(start_frame, end_frame, idx)
    pos_ms += step_ms
    idx += 1
PY

echo "[stream] Posting windows to /inference …"
now_ms() {
  if date +%s%3N >/dev/null 2>&1; then
    date +%s%3N
  else
    python3 - <<'PY'
import time; print(int(time.time()*1000))
PY
  fi
}

dur_file="$TMP_DIR/durations_ms.txt"
touch "$dur_file"
test_start=$(now_ms)
idx=0
count=$(ls "$TMP_DIR"/slice_*.wav 2>/dev/null | wc -l | tr -d ' ')
for wav in $(ls "$TMP_DIR"/slice_*.wav | sort); do
  kind=partial
  if [[ $((idx+1)) -eq $count ]]; then kind=final; fi
  echo "[$kind][$idx/$((count-1))] $(basename "$wav")"
  start_ms=$(now_ms)
  HTTP_CODE=$(curl -sS -o "$TMP_DIR/resp_$idx.json" -w "%{http_code}" \
    -F "file=@$wav;type=audio/wav" \
    -F "language=$LANGUAGE" \
    -F "response_format=$RESPONSE_FORMAT" \
    $( [[ "$GREEDY" = "1" ]] && echo -F "best_of=1" -F "beam_size=-1" ) \
    $( [[ "$NO_FALLBACK" = "1" ]] && echo -F "temperature=0.0" -F "temperature_inc=0.0" ) \
    $( [[ "$NO_TIMESTAMPS" = "1" ]] && echo -F "no_timestamps=true" ) \
    -F "audio_ctx=$AUDIO_CTX" \
    "$BASE_URL/inference")
  end_ms=$(now_ms)
  dur_ms=$((end_ms - start_ms))
  if [[ "$HTTP_CODE" != "200" ]]; then
    echo "[fail] HTTP $HTTP_CODE" >&2
    cat "$TMP_DIR/resp_$idx.json" >&2 || true
    exit 1
  fi
  echo "$dur_ms" >> "$dur_file"
  # print a short snippet
  if [[ "$RESPONSE_FORMAT" == "json" ]]; then
    python3 - <<PY2 "$TMP_DIR/resp_$idx.json" "$kind"
import sys, json
path, kind = sys.argv[1], sys.argv[2]
with open(path) as f:
    j=json.load(f)
txt=j.get('text','')
print(f"[{kind}] {txt[:120].replace('\n',' ')}")
PY2
  else
    head -c 160 "$TMP_DIR/resp_$idx.json"; echo
  fi
  rtf=$(python3 - "$dur_ms" "$WINDOW_MS" <<'PY3'
import sys
d=int(sys.argv[1]); w=int(sys.argv[2])
print("{:.2f}".format(d/float(w) if w>0 else 0))
PY3
)
  echo "    ↳ latency: ${dur_ms} ms (RTF=${rtf}x)"
  if [[ -n "$CSV" ]]; then
    base=$(basename "$wav")
    IFS=_ read -r _ idx_str start_str end_part <<< "$base"
    end_str=$(echo "$end_part" | sed 's/\.wav$//')
    window_ms=$((10#${end_str} - 10#${start_str}))
    snippet=$(python3 - <<'PY4' "$TMP_DIR/resp_$idx.json"
import sys, json
path=sys.argv[1]
try:
  j=json.load(open(path))
  t=j.get('text','')
except Exception:
  t=''
t=t.replace('\n',' ').replace('"','""')
print(t[:100])
PY4
)
    if [[ ! -f "$CSV" ]]; then
      echo 'idx,kind,start_ms,end_ms,window_ms,latency_ms,rtf,text' > "$CSV"
    fi
    echo "$idx,$kind,$((10#$start_str)),$((10#$end_str)),$window_ms,$dur_ms,$rtf,\"$snippet\"" >> "$CSV"
  fi
  idx=$((idx+1))
done

test_end=$(now_ms)
total_ms=$((test_end - test_start))

# Summarize durations
readarray -t durs < <(sort -n "$dur_file")
n=${#durs[@]}
sum=0
min=${durs[0]:-0}
max=${durs[$((n-1))]:-0}
for d in "${durs[@]}"; do sum=$((sum + d)); done
avg=$(( n > 0 ? sum / n : 0 ))
idx50=$(( (n-1) * 50 / 100 ))
idx90=$(( (n-1) * 90 / 100 ))
idx99=$(( (n-1) * 99 / 100 ))
p50=${durs[$idx50]:-0}
p90=${durs[$idx90]:-0}
p99=${durs[$idx99]:-0}

echo "[done] Sent $count windows in ${total_ms} ms"
echo "[metrics] latency ms: p50=$p50 p90=$p90 p99=$p99 avg=$avg min=$min max=$max"
echo "[metrics] window=${WINDOW_MS}ms overlap=${OVERLAP_MS}ms"
