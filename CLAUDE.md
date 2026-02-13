# ByteBeat Parameter Search

## Project Goal

Find optimal parameterizations of ByteBeat formulas — replacing specific constants with adjustable parameters `a` and `b` for real-time musical expression. Scores candidates on smoothness (gradual audio changes), variance (sonic diversity), and neural quality (musical plausibility).

## Architecture

```
Formula string → Parser → Candidate identification → GPU sweep → Scoring → Ranked JSON output
```

- Expression parser: recursive descent → RPN tokens
- GPU parameter sweep: evaluate formula at grid of (a,b) values in parallel
- Scoring: mel-spectrogram L2 distances (smoothness/variance) + TensorRT neural model
- Dashboard: web UI with 3D quality surface, parameter sliders, audio playback

## Build

```bash
# Configure (first time only)
cmake -B build -T "cuda=C:/Program Files/NVIDIA GPU Computing Toolkit/CUDA/v13.1" -DCMAKE_CUDA_FLAGS="-allow-unsupported-compiler"

# Build
cmake --build build --config Release

# Clean rebuild (required after struct/kernel changes)
cmake --build build --config Release --clean-first
```

## Run

```bash
# Single formula search
.\build\Release\bytebeat_params.exe --formula "t*(t>>8&t>>13)"

# With options
.\build\Release\bytebeat_params.exe --formula "t*(t>>8)" --max-params 2 --grid-size 64 --top 10

# Formula corpus
.\build\Release\bytebeat_params.exe --file data/formulas.json --top 5

# Dashboard mode (run from project root)
.\build\Release\bytebeat_params.exe --formula "t*(t>>8&t>>13)" --dashboard
```

**Important:** Run from project root — relative paths for model (`models/tensorrt/`) and output (`output/`) depend on it.

## Dashboard

```bash
cd dashboard
npm install       # First time
node server.js    # Starts on port 3002
```

Open http://localhost:3002. The dashboard watches `live_dashboard/live_state.json` and `output/results.json`.

## Build Environment

- **CUDA:** 13.1 with sm_120 (RTX 5090 Blackwell)
- **Visual Studio:** 18 (requires `-allow-unsupported-compiler`)
- **TensorRT:** 10.14 (auto-detected, conditional)
- **OS:** Windows 11

## Key Files

| File | Purpose |
|------|---------|
| `src/main.cu` | CLI entry point, JSON output, dashboard mode |
| `src/formula_parser.cu` | Recursive descent expression → RPN parser |
| `src/formula_eval.cu` | GPU evaluator with a,b parameter support |
| `src/param_search.cu` | Candidate enum, smoothness/variance/neural scoring |
| `src/param_sweep_kernel.cu` | Host-side GPU sweep orchestration |
| `src/spectral_distance.cu` | Mel spectrogram pipeline + L2 distance |
| `src/neural_scorer.cu` | TensorRT student model wrapper |
| `src/live_dashboard.cu` | File-based JSON state I/O for dashboard |
| `include/bytebeat_types.h` | Token encoding with VALUE_A/VALUE_B |
| `include/param_types.h` | ParamSlot, ParamConfig, ParamResult types |

## Token System

Inherits from bytebeat-gpu with two parameter tokens:
- `VALUE_A (0xFFFE)` — parameter `a`
- `VALUE_B (0xFFFD)` — parameter `b`

## Scoring

Combined score = smoothness * variance * neural_gate

- **Smoothness:** 1/(mean adjacent mel-spectrogram L2 distance + epsilon), per axis
- **Variance:** mean pairwise mel-spectrogram L2 distance across 2D grid
- **Neural:** TensorRT student model, per-grid-point scores → mean/min/passFraction
- **Quality grid:** per-point neural scores for 3D surface visualization

## Inherited Infrastructure

- Token encoding, Formula struct from `bytebeat-gpu`
- Mel spectrogram pipeline from `bytebeat-gpu`
- TensorRT wrapper pattern from `bytebeat-gpu`
- Student fitness model from `bytebeat-nn`
- File-based dashboard protocol from `bytebeat-gpu`

## Code Style

- Max 500 lines per source file
- `params::` namespace for library code
- CUDA error checking with `cudaGetLastError()`
- Clean rebuild after struct or kernel changes

## Git

- **LFS:** Track `*.plan` files
- Commit after each working feature
