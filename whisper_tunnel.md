# Whisper Server + Tunnel Plan

This fork ships an HTTP inference server (`examples/server/whisper-server`) and a real‑time microphone client (`examples/stream/whisper-stream`). There is no built‑in WebSocket server. The plan below uses the HTTP server behind Cloudflare Tunnel and a small broker to bridge client WS streams into batch HTTP requests.

## 1) Build & Run Whisper HTTP Server

- Build (manual): `cmake -B build && cmake --build build --config Release`
- Model: `./models/download-ggml-model.sh large-v3-turbo`
- Run (manual): `./build/bin/whisper-server -m models/ggml-large-v3-turbo.bin --host 127.0.0.1 --port 9009`
  - Health: `curl http://127.0.0.1:9009/health` → `{"status":"ok"}`

### Helper Scripts (new)

- `scripts/build_run_whisper_server.sh` — build and run convenience wrapper.
  - Common flags: `--model <path>`, `--host 127.0.0.1`, `--port 9009`, `--threads N`, `--extra "--translate ..."`.
  - Performance: `--optimized` enables `GGML_NATIVE=ON`, `GGML_BLAS=ON` (BLAS vendor via `--blas <OpenBLAS|Generic|...>`), prefers Ninja.
  - Media: `--ffmpeg`/`--no-ffmpeg` to toggle ffmpeg; `--convert` to allow server‑side audio conversion (useful for streaming/window tests; avoid in prod).
  - Bootstrap: `--no-install` to skip auto‑install of build deps.
  - Example: `scripts/build_run_whisper_server.sh --optimized --ffmpeg --convert --threads $(nproc) --host 127.0.0.1 --port 9009 --model models/ggml-large-v3-turbo.bin`

- `scripts/test_whisper_server.sh` — smoke test: checks `/health`, posts `/inference`.
  - Flags: `--base http://127.0.0.1:9009`, `--format json|verbose_json|text`, `--file samples/jfk.wav`.
  - If no sample is found, it synthesizes a short 16 kHz mono WAV.
  - Example: `scripts/test_whisper_server.sh --base http://127.0.0.1:9009 --file samples/jfk.wav --format json`

- `scripts/test_streaming_windows.sh` — streaming simulator using overlapped windows posted to `/inference`.
  - Required: `--base <url>`, `--file <wav>`, `--window <ms>`, `--overlap <ms>`; optional `--csv out.csv` to log window latency/RTF.
  - Env toggles per request: `GREEDY=1` (best_of=1, beam_size=-1), `NO_FALLBACK=1` (temperature_inc=0), `NO_TIMESTAMPS=1`, `AUDIO_CTX=0`.
  - Example: `scripts/test_streaming_windows.sh --base http://127.0.0.1:9009 --file samples/jfk.wav --window 2000 --overlap 400 --csv out.csv`

- `scripts/bench_streaming_local.sh` — end‑to‑end local bench: starts optimized server, waits for health, then runs the streaming simulator.
  - Flags: `--file <wav>`, optional: `--model <path>`, `--port 9009`, `--threads N`, `--window 2000`, `--overlap 400`, `--csv out.csv`.
  - Example: `scripts/bench_streaming_local.sh --file samples/jfk.wav --csv out.csv`

### Server API (unchanged)

- Endpoints (multipart/form-data):
  - `POST /inference` with `file=@/path/to/audio.wav` and optional fields: `language`, `translate`, `beam_size`, `best_of`, `audio_ctx`, `temperature`, `temperature_inc`, `no_timestamps`, `response_format` (`json|verbose_json|text|srt|vtt`).
  - `POST /load` with `model=<path>` to hot‑swap models.
- Security: Do NOT run as root. Prefer WAV uploads. Avoid `--convert` (ffmpeg) in production.

## 2) Cloudflare Tunnel (HTTP)

- Login: `cloudflared tunnel login`
- Create: `cloudflared tunnel create whisper-local`
- DNS: `cloudflared tunnel route dns <UUID> voice.audetic.link`
- `~/.cloudflared/config.yml`:
  - `tunnel: <UUID>`
  - `credentials-file: ~/.cloudflared/<UUID>.json`
  - `ingress:`
    - `hostname: voice.audetic.link`
      `service: http://127.0.0.1:9009`
    - `service: http_status:404`
- Run: `cloudflared tunnel run whisper-local`
- Verify: `curl https://voice.audetic.link/health`

## 3) Voice Broker (WS → HTTP bridge)

- The Bun/Node broker accepts client WebSocket PCM frames, buffers 2–5 s windows with ~0.5 s overlap and VAD gating, then posts each window to `POST /inference`.
- Audio contract: client sends 16 kHz mono PCM (s16le). Broker wraps frames into a WAV (header + PCM) before upload.
- Partial/final emission: broker streams partial hypotheses based on rolling windows; marks last window as `final` after silence.
- Auth: put Cloudflare Access in front of the tunnel; broker supplies service tokens on HTTP requests (if enabled). Do not expose `/load` publicly.

## 4) Client Settings

- Use AudioWorklet at 48 kHz → resample to 16 kHz mono; 20–40 ms chunks.
- Feature flags: `VOICE_BACKEND=ws`, `VOICE_BROKER_URL=wss://<broker-host>/stream`.

## 5) Performance & Tuning

- Threads: `-t $(nproc)`; enable GPU where available (`whisper` builds support `use_gpu`/flash‑attn if compiled).
- Models: start with `large-v3-turbo` or a quantized `-q5_1` for latency/size.
- Targets: partials < 300–500 ms end‑to‑end.

## 6) Validation & Load

- Local curl: `curl -F file=@samples/jfk.wav -F response_format=json http://127.0.0.1:9009/inference`
- k6 bench: use `examples/server/bench.js` as in `examples/server/README.md`.

## 7) Next Steps (Optional)

- If native WS is desired, add `examples/ws-server (whisper-ws)` using websocketpp and reuse `whisper-stream` logic for true streaming JSON partials/finals over WS.

## Troubleshooting

- 404 at domain: check `ingress` order/hostname in `config.yml`.
- Empty response: ensure 16 kHz mono WAV, or start server with `--convert` in trusted environments.
- Latency high: smaller windows, overlap ~0.5 s, lighter model, confirm all CPU threads.
