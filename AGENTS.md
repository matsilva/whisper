# Repository Guidelines

## Project Structure & Module Organization
- src/: Core C/C++ implementation (C++17), platform backends.
- include/: Public headers (consumed by apps/examples).
- examples/ and samples/: Reference apps and audio samples.
- models/: Helper scripts to fetch/quantize models (do not commit binaries).
- tests/: CTest targets, VAD unit tests, JS/Emscripten tests, integration script.
- scripts/ and cmake/: Build/dev helpers; .github/ has CI workflows.
- build/: CMake build output (generated).

## Build, Test, and Development Commands
- Configure + build (Release): `make build` or `cmake -B build && cmake --build build --config Release`.
- Universal builder: `./build.sh` (auto-detects OS and accelerators).
- Fetch a model: `./models/download-ggml-model.sh large-v3-turbo`.
- Run CLI: `./build/bin/whisper-cli -m models/ggml-large-v3-turbo.bin -f samples/jfk.wav`.
- Run CTest suite: `ctest --test-dir build --output-on-failure`.
- Integration sweep: `tests/run-tests.sh <model> [threads]`.

## Coding Style & Naming Conventions
- Language: C/C++17. Indentation: 4 spaces. Match surrounding style.
- Names: lower_snake_case for functions/vars; macros UPPER_SNAKE_CASE.
- Headers live in `include/`; keep interfaces minimal and documented.
- Prefer small, focused changes; guard platform code with `#ifdef`.

## Testing Guidelines
- Add/extend CTest targets under `tests/CMakeLists.txt` for new logic.
- Keep unit tests fast; use `tests/run-tests.sh` for end-to-end checks.
- When outputs change intentionally, explain and update the corresponding `*-ref.txt` with justification.
- Aim to test features across at least one target platform you modified.

## Commit & Pull Request Guidelines
- Use conventional prefixes: `feat:`, `fix:`, `docs:`, `test:`, `build:`, `ci:`, `refactor:`, `chore:` (optional scope, e.g., `whisper:`).
- Keep PRs focused. Include: clear description, linked issues, affected platforms, sample command(s) used, and before/after perf if relevant.
- Ensure `make build` and `ctest` pass locally; do not commit large artifacts (models, build/).

## Security & Configuration Tips
- Never commit model binaries; fetch via scripts. Avoid secrets in code/CI.
- Prefer environment checks and feature flags over hardcoded paths.

