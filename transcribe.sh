#!/usr/bin/env bash
# transcribe.sh – batch-convert media recordings to Whisper JSON

set -euo pipefail

############################  CONFIG  #########################################
# `.env` values override the sensible defaults below.
# Required vars: MODEL_FILE (Whisper GGML/GGUF model path)
###############################################################################

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ENV_FILE="$SCRIPT_DIR/.env"
[[ -f "$ENV_FILE" ]] && source "$ENV_FILE"

INPUT_DIR="${INPUT_DIR:-$HOME/Recordings}"
PROCESSED_DIR="${PROCESSED_DIR:-$HOME/Recordings/processed}"
OUTPUT_DIR="${OUTPUT_DIR:-$HOME/Recordings/transcripts}"
MODEL_FILE="${MODEL_FILE:-$SCRIPT_DIR/models/ggml-large-v3-turbo-q5_1.bin}"
WHISPER_CLI="${WHISPER_CLI:-$SCRIPT_DIR/build/bin/whisper-cli}"
THREADS="${THREADS:-1}"      # use >1 only if you call script with --threads N and have GNU parallel
###############################################################################

mkdir -p "$OUTPUT_DIR" "$PROCESSED_DIR"

# Find all media files and sort by modification time (newest first)
shopt -s nullglob
files=()
for ext in mkv mp4 webm m4a mp3 wav; do
  for file in "$INPUT_DIR"/*."$ext"; do
    [[ -f "$file" ]] && files+=("$file")
  done
done
shopt -u nullglob

if (( ${#files[@]} == 0 )); then
  echo "No media files found in $INPUT_DIR"
  exit 0
fi

# Sort files by modification time (newest first)
IFS=$'\n' sorted_files=($(ls -t "${files[@]}" 2>/dev/null))
unset IFS

echo "Found ${#sorted_files[@]} media files to process (newest first)"
echo "Output directory: $OUTPUT_DIR"
echo "----------------------------------------"

# Process files
count=0
total=${#sorted_files[@]}

for src in "${sorted_files[@]}"; do 
  count=$((count + 1))
  
  # Extract filename without path and extension
  base="${src##*/}"
  base="${base%.*}"
  
  wav_file="$INPUT_DIR/$base.wav"
  out_json="$OUTPUT_DIR/$base.json"
  
  echo "[$count/$total] Processing: ${src##*/}"
  
  # Skip if transcript already exists
  if [[ -f "$out_json" ]]; then
    echo "  • skipped (exists)  $base"
    continue
  fi
  
  # Convert to WAV (skip if already WAV)
  if [[ "$src" == *.wav ]]; then
    echo "  • already WAV, using directly..."
    wav_file="$src"
  else
    echo "  • converting to WAV..."
    if ! ffmpeg -loglevel error -y -i "$src" -ar 16000 -ac 1 "$wav_file"; then
      echo "  ✗ ffmpeg failed    $base" >&2
      continue
    fi
  fi
  
  # Run Whisper
  if [[ -f "$wav_file" ]]; then
    echo "  • transcribing..."
    if "$WHISPER_CLI" \
        -m "$MODEL_FILE" "$wav_file" -oj -of "${out_json%.json}" 2>/dev/null; then
      echo "  ✓ transcribed      $base"
      # Move to processed folder
      mv -n -- "$src" "$PROCESSED_DIR/" 2>/dev/null || true
    else
      echo "  ✗ whisper failed   $base" >&2
    fi
  fi
  
  # Clean up WAV file (only if we created it)
  if [[ "$src" != *.wav ]] && [[ -f "$wav_file" ]]; then
    rm -f -- "$wav_file"
  fi
done

echo "----------------------------------------"
echo "Processing complete!"