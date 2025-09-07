#!/usr/bin/env bash
set -euo pipefail

# Simple builder/runner for whisper-server
# Usage: scripts/build_run_whisper_server.sh [--model <path>] [--host 127.0.0.1] [--port 9009] [--threads N] [--extra "--translate"] [--optimized] [--blas OpenBLAS] [--convert] [--no-install]

HOST=${HOST:-127.0.0.1}
PORT=${PORT:-9009}
THREADS=${THREADS:-$(command -v nproc >/dev/null 2>&1 && nproc || sysctl -n hw.ncpu 2>/dev/null || echo 4)}
EXTRA=${EXTRA:-}
CONVERT=${CONVERT:-}
OPTIMIZED=${OPTIMIZED:-}
BLAS_VENDOR=${BLAS_VENDOR:-OpenBLAS}
FFMPEG=${FFMPEG:-}
INSTALL_DEPS=${INSTALL_DEPS:-1}

MODEL=${MODEL:-}

while [[ $# -gt 0 ]]; do
  case "$1" in
  --model)
    MODEL="$2"
    shift 2
    ;;
  --host)
    HOST="$2"
    shift 2
    ;;
  --port)
    PORT="$2"
    shift 2
    ;;
  --threads)
    THREADS="$2"
    shift 2
    ;;
  --extra)
    EXTRA="$2"
    shift 2
    ;;
  --convert)
    CONVERT=1
    shift 1
    ;;
  --optimized)
    OPTIMIZED=1
    shift 1
    ;;
  --blas)
    BLAS_VENDOR="$2"
    shift 2
    ;;
  --ffmpeg)
    FFMPEG=1
    shift 1
    ;;
  --no-ffmpeg)
    FFMPEG=
    shift 1
    ;;
  --no-install)
    INSTALL_DEPS=0
    shift 1
    ;;
  -h | --help)
    cat <<USAGE
Usage: $0 [--model <path>] [--host 127.0.0.1] [--port 9009] [--threads N] [--extra "--translate"] [--convert] [--optimized] [--blas OpenBLAS] [--ffmpeg|--no-ffmpeg] [--no-install]

Flags:
  --convert   Enable server-side ffmpeg conversion (useful for streaming/window tests)
  --optimized Configure with GGML_NATIVE=ON, GGML_BLAS=ON, BLAS vendor, prefer Ninja
  --blas V    BLAS vendor (OpenBLAS, Generic, etc.)
  --ffmpeg    Enable lib-ffmpeg support in build; --no-ffmpeg to disable
  --no-install  Skip auto-installing build dependencies

Env overrides: HOST, PORT, THREADS, MODEL, EXTRA, CONVERT=1, OPTIMIZED=1, BLAS_VENDOR, FFMPEG=1, INSTALL_DEPS=0
USAGE
    exit 0
    ;;
  *)
    echo "Unknown arg: $1"
    exit 1
    ;;
  esac
done

choose_model() {
  # Prefer a production model if present, else fall back to test fixtures
  local candidates=(
    "models/ggml-large-v3-turbo-q5_1.bin"
    "models/ggml-large-v3-turbo.bin"
    "models/ggml-base.en.bin"
    "models/for-tests-ggml-base.en.bin"
  )
  for m in "${candidates[@]}"; do
    [[ -f "$m" ]] && {
      echo "$m"
      return
    }
  done
  return 1
}

if [[ -z "${MODEL}" ]]; then
  if ! MODEL=$(choose_model); then
    echo "No model found. Try: ./models/download-ggml-model.sh large-v3-turbo" >&2
    exit 2
  fi
fi

echo "[build] Configuring (Release) …"
GENERATOR=""
if [[ -n "$OPTIMIZED" ]] && command -v ninja >/dev/null 2>&1; then
  GENERATOR="-G Ninja"
fi

CM_OPTS=(-B build -DCMAKE_BUILD_TYPE=Release)
if [[ -n "$OPTIMIZED" ]]; then
  CM_OPTS+=(-DGGML_NATIVE=ON -DGGML_BLAS=ON -DGGML_BLAS_VENDOR=${BLAS_VENDOR})
fi
# Only enable ffmpeg build integration when explicitly requested
if [[ -n "$FFMPEG" ]]; then
  CM_OPTS+=(-DWHISPER_FFMPEG=ON)
fi

cmake ${GENERATOR} "${CM_OPTS[@]}" >/dev/null

echo "[build] Building target whisper-server …"
cmake --build build --config Release --target whisper-server >/dev/null

# Locate the binary (handle multi-config generators)
BIN="build/bin/whisper-server"
if [[ ! -x "$BIN" ]]; then
  BIN=$(find build -type f -name whisper-server -perm -111 | head -n1 || true)
fi
if [[ -z "$BIN" || ! -x "$BIN" ]]; then
  echo "whisper-server binary not found after build." >&2
  exit 3
fi

if [[ -n "$CONVERT" ]]; then
  EXTRA="--convert ${EXTRA}"
fi

echo "[run] $BIN -m $MODEL --host $HOST --port $PORT -t $THREADS $EXTRA"
echo "[hint] Health: curl http://$HOST:$PORT/health"
export OPENBLAS_NUM_THREADS=1
export OMP_NUM_THREADS="$THREADS"
exec "$BIN" -m "$MODEL" --host "$HOST" --port "$PORT" -t "$THREADS" ${EXTRA}
maybe_install_deps() {
  [[ "$INSTALL_DEPS" = "0" ]] && return 0

  need_cmake=0
  command -v cmake >/dev/null 2>&1 || need_cmake=1
  need_ninja=0
  command -v ninja >/dev/null 2>&1 || need_ninja=1
  # Only consider ffmpeg if explicitly requested (FFMPEG=1) or server-side conversion is enabled
  need_ffmpeg=0
  if [[ -n "${FFMPEG}" || -n "${CONVERT}" ]]; then
    command -v ffmpeg >/dev/null 2>&1 || need_ffmpeg=1
  fi

  # If nothing is missing, skip
  if [[ $need_cmake -eq 0 && $need_ninja -eq 0 && $need_ffmpeg -eq 0 ]]; then
    return 0
  fi

  echo "[deps] Installing build dependencies (cmake ninja openblas sdl2${need_ffmpeg:+ ffmpeg})…"

  # Determine installer
  if command -v pacman >/dev/null 2>&1; then
    PKGS=(cmake ninja openblas sdl2)
    [[ $need_ffmpeg -eq 1 ]] && PKGS+=(ffmpeg)
    CMD=(sudo pacman -S --needed --noconfirm "${PKGS[@]}")
  elif command -v apt-get >/dev/null 2>&1; then
    PKGS=(cmake ninja-build libopenblas-dev libsdl2-dev)
    [[ $need_ffmpeg -eq 1 ]] && PKGS+=(ffmpeg)
    CMD=(sudo bash -lc "apt-get update && apt-get install -y ${PKGS[*]}")
  elif command -v dnf >/dev/null 2>&1; then
    PKGS=(cmake ninja-build openblas-devel SDL2 SDL2-devel)
    [[ $need_ffmpeg -eq 1 ]] && PKGS+=(ffmpeg ffmpeg-devel)
    CMD=(sudo dnf install -y "${PKGS[@]}")
  elif command -v brew >/dev/null 2>&1; then
    PKGS=(cmake ninja openblas sdl2)
    [[ $need_ffmpeg -eq 1 ]] && PKGS+=(ffmpeg)
    CMD=(brew install "${PKGS[@]}")
  else
    echo "[deps] No supported package manager found. Please install: cmake, ninja, OpenBLAS, SDL2${need_ffmpeg:+, ffmpeg}" >&2
    return 0
  fi

  if command -v sudo >/dev/null 2>&1 || [[ "${CMD[0]}" = "brew" ]]; then
    echo "[deps] Running: ${CMD[*]}"
    # shellcheck disable=SC2068
    ${CMD[@]} || echo "[deps] Install command failed; continuing."
  else
    echo "[deps] 'sudo' not available. Please run manually: ${CMD[*]}" >&2
  fi
}

maybe_install_deps
