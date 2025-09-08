#!/usr/bin/env bash
set -euo pipefail

# Download and quantize a small Whisper model for whisper.cpp
# - Defaults: model=base.en, qtype=q5_1, path=models/
# - Uses existing helper scripts and builds the quantizer if needed.
#
# Usage:
#   models/get-small-ggml-model.sh [--model base.en|tiny.en] [--qtype q5_1] [--path models]

MODEL="${MODEL:-base.en}"
QTYPE="${QTYPE:-q5_1}"
OUT_PATH="${OUT_PATH:-}"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --model) MODEL="$2"; shift 2 ;;
    --qtype) QTYPE="$2"; shift 2 ;;
    --path) OUT_PATH="$2"; shift 2 ;;
    -h|--help)
      cat <<USAGE
Usage: $0 [--model base.en|tiny.en] [--qtype q5_1] [--path models]

Env overrides: MODEL, QTYPE, OUT_PATH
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
MODELS_DIR="${OUT_PATH:-$(script_dir)}"

mkdir -p "$MODELS_DIR"

MODEL_FILE_BASENAME="ggml-${MODEL}.bin"
MODEL_FILE_PATH="${MODELS_DIR}/${MODEL_FILE_BASENAME}"
QMODEL_FILE_BASENAME="ggml-${MODEL}-${QTYPE}.bin"
QMODEL_FILE_PATH="${MODELS_DIR}/${QMODEL_FILE_BASENAME}"

if [[ -f "$QMODEL_FILE_PATH" ]]; then
  echo "[ok] Quantized model already exists: $QMODEL_FILE_PATH"
  echo "[hint] Use with: build/bin/whisper-server -m $QMODEL_FILE_PATH ..."
  exit 0
fi

if [[ ! -f "$MODEL_FILE_PATH" ]]; then
  echo "[dl] Downloading model: $MODEL (to $MODELS_DIR) …"
  "${MODELS_DIR}/download-ggml-model.sh" "$MODEL" "$MODELS_DIR"
else
  echo "[use] Using existing: $MODEL_FILE_PATH"
fi

# Ensure quantizer exists
QUANT_BIN1_REL="build/bin/whisper-quantize"
QUANT_BIN2_REL="build/bin/quantize"
QUANT_BIN1="$ROOT_DIR/$QUANT_BIN1_REL"
QUANT_BIN2="$ROOT_DIR/$QUANT_BIN2_REL"

if [[ ! -x "$QUANT_BIN1" && ! -x "$QUANT_BIN2" ]]; then
  echo "[build] Building quantizer (target: quantize) …"
  (cd "$ROOT_DIR" && cmake -B build -DCMAKE_BUILD_TYPE=Release >/dev/null)
  (cd "$ROOT_DIR" && cmake --build build --config Release --target quantize >/dev/null)
fi

QUANT_BIN=""
if [[ -x "$QUANT_BIN1" ]]; then QUANT_BIN="$QUANT_BIN1"; fi
if [[ -z "$QUANT_BIN" && -x "$QUANT_BIN2" ]]; then QUANT_BIN="$QUANT_BIN2"; fi
if [[ -z "$QUANT_BIN" ]]; then
  echo "[err] quantizer binary not found (tried $QUANT_BIN1_REL and $QUANT_BIN2_REL)" >&2
  exit 3
fi

echo "[quant] $MODEL_FILE_BASENAME -> $QMODEL_FILE_BASENAME (type=$QTYPE) via $(basename "$QUANT_BIN")"
"$QUANT_BIN" "$MODEL_FILE_PATH" "$QMODEL_FILE_PATH" "$QTYPE"

echo "[done] Quantized model at: $QMODEL_FILE_PATH"
echo "[hint] Example: ./build/bin/whisper-server -m $QMODEL_FILE_PATH --threads 12 --host 127.0.0.1 --port 9009"
