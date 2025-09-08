#!/usr/bin/env bash
set -euo pipefail

# Smart runner for whisper-server with optimized defaults for short clips.
# - Picks a fast, quantized small model if none provided
# - Builds with CPU optimizations, BLAS; enables Vulkan automatically if available
# - Runs with greedy decode, no timestamps, no context by default
#
# Usage:
#   scripts/run_whisper_server_fast.sh [--host 127.0.0.1] [--port 9009] \
#     [--threads N] [--model-id base.en|tiny.en] [--model-path path/to/model.bin] \
#     [--with-vulkan|--no-vulkan] [--qtype q5_1]

HOST=${HOST:-127.0.0.1}
PORT=${PORT:-9009}
THREADS=${THREADS:-}
MODEL_ID=${MODEL_ID:-base.en}
MODEL_PATH=${MODEL_PATH:-}
QTYPE=${QTYPE:-q5_1}
WITH_VULKAN=${WITH_VULKAN:-}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --host) HOST="$2"; shift 2 ;;
    --port) PORT="$2"; shift 2 ;;
    --threads) THREADS="$2"; shift 2 ;;
    --model-id) MODEL_ID="$2"; shift 2 ;;
    --model-path) MODEL_PATH="$2"; shift 2 ;;
    --qtype) QTYPE="$2"; shift 2 ;;
    --with-vulkan) WITH_VULKAN=1; shift 1 ;;
    --no-vulkan) WITH_VULKAN= ; shift 1 ;;
    -h|--help)
      cat <<USAGE
Usage: $0 [--host 127.0.0.1] [--port 9009] [--threads N]
          [--model-id base.en|tiny.en] [--model-path path/to/model.bin]
          [--with-vulkan|--no-vulkan] [--qtype q5_1]

Env: HOST, PORT, THREADS, MODEL_ID, MODEL_PATH, QTYPE, WITH_VULKAN
USAGE
      exit 0 ;;
    *) echo "Unknown arg: $1"; exit 1 ;;
  esac
done

script_dir() {
  if command -v realpath >/dev/null 2>&1; then
    dirname "$(realpath "$0")"
  else
    (cd "$(dirname "$0")" >/dev/null 2>&1 && pwd -P)
  fi
}

ROOT_DIR="$(script_dir)/.."
cd "$ROOT_DIR"

# Decide thread count: prefer modest parallelism for short clips
if [[ -z "${THREADS}" ]]; then
  if command -v lscpu >/dev/null 2>&1; then
    # Try physical cores; fallback to nproc
    sockets=$(lscpu | awk -F: '/Socket\(s\)/{gsub(/ /,""); print $2}' || true)
    cores_per_socket=$(lscpu | awk -F: '/Core\(s\) per socket/{gsub(/ /,""); print $2}' || true)
    if [[ -n "${sockets}" && -n "${cores_per_socket}" ]]; then
      phys=$(( sockets * cores_per_socket ))
    else
      phys=0
    fi
    total=$(nproc 2>/dev/null || echo 8)
    # Choose a conservative thread count for latency
    if (( phys > 0 )); then
      THREADS=$(( phys < 12 ? phys : 12 ))
    else
      THREADS=$(( total < 12 ? total : 12 ))
    fi
  else
    THREADS=$(( $(nproc 2>/dev/null || echo 8) < 12 ? $(nproc 2>/dev/null || echo 8) : 12 ))
  fi
fi

# Detect Vulkan if not explicitly decided
detect_vulkan() {
  if [[ -n "${WITH_VULKAN}" ]]; then
    return 0
  fi
  if command -v vulkaninfo >/dev/null 2>&1; then
    WITH_VULKAN=1; return 0
  fi
  if pkg-config --exists vulkan 2>/dev/null; then
    WITH_VULKAN=1; return 0
  fi
  # common library path check
  if ls /usr/lib*/libvulkan.so* >/dev/null 2>&1; then
    WITH_VULKAN=1; return 0
  fi
  WITH_VULKAN=
}
detect_vulkan

# Ensure small quantized model exists unless a path is provided
if [[ -z "$MODEL_PATH" ]]; then
  echo "[model] Ensuring ggml-${MODEL_ID}-${QTYPE}.bin exists …"
  MODELS_DIR="${ROOT_DIR}/models"
  mkdir -p "$MODELS_DIR"
  "${MODELS_DIR}/get-small-ggml-model.sh" --model "$MODEL_ID" --qtype "$QTYPE" --path "$MODELS_DIR"
  MODEL_PATH="${MODELS_DIR}/ggml-${MODEL_ID}-${QTYPE}.bin"
fi

if [[ ! -f "$MODEL_PATH" ]]; then
  echo "Model file not found: $MODEL_PATH" >&2
  exit 2
fi

echo "[build] Configuring (Release) …"
GENERATOR=""
command -v ninja >/dev/null 2>&1 && GENERATOR="-G Ninja"

CM_OPTS=( -B build -DCMAKE_BUILD_TYPE=Release -DGGML_NATIVE=ON -DGGML_BLAS=ON )
if [[ -n "${WITH_VULKAN}" ]]; then
  CM_OPTS+=( -DGGML_VULKAN=ON )
fi
cmake ${GENERATOR} "${CM_OPTS[@]}" >/dev/null

echo "[build] Building whisper-server …"
cmake --build build --config Release --target whisper-server >/dev/null

BIN="build/bin/whisper-server"
if [[ ! -x "$BIN" ]]; then
  BIN=$(find build -type f -name whisper-server -perm -111 | head -n1 || true)
fi
if [[ -z "$BIN" || ! -x "$BIN" ]]; then
  echo "whisper-server binary not found after build." >&2
  exit 3
fi

# Fast defaults for short clips
EXTRA=( -bo 1 -bs 1 -nt --no-context )

echo "[run] $BIN -m $MODEL_PATH --host $HOST --port $PORT -t $THREADS ${EXTRA[*]}"
echo "[hint] Health: curl http://$HOST:$PORT/health"

export OPENBLAS_NUM_THREADS=1
export OMP_NUM_THREADS="$THREADS"

exec "$BIN" -m "$MODEL_PATH" --host "$HOST" --port "$PORT" -t "$THREADS" "${EXTRA[@]}"

