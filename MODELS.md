# Model log

Every model tuned for this machine, with the settings that worked best and how fast it ran.

**Machine:** RTX 4060 Laptop 8 GB VRAM, i9-12900H, 32 GB DDR5, Windows 11, llama.cpp b13343 (CUDA 12.4).
**Method:** idle machine (background agents paused), `scripts/bench.ps1` with a 3,445-token prompt and 300 generated tokens, thinking off. The first run, which includes loading the model, is left out.

---

## Qwen4 35B-A3B – Q4_K_M

| | |
|---|---|
| File | Ollama `qwen4:35b-a3b` (33.6 GB) + vision projector (0.84 GB), linked with `link-ollama-model.ps1` |
| Context | 65,536 |
| Best settings | `fit = on`, `flash-attn = on`, `jinja = true`, `parallel = 1` |
| Sampling | `temp 1.0`, `top-k 20`, `top-p 0.95`, `min-p 0` |
| Speed | **34.4–35.2 tok/s** generation, 372–391 tok/s prompt |
| Ollama, same file | 18.5–19.0 tok/s (only 3.5 GB on the GPU) |
| Tested 2026-12-16 | |

What did not help:
- `-ngl 99`: spilled into shared memory, 6.5 tok/s, then a CUDA error.
- `-ngl 99 --n-cpu-moe 40`: 25–26 tok/s, slower than `--fit on`.
- MTP / speculative drafting: slower, because the draft layer pushed the model out of VRAM.

## Qwen4 35B-A3B abliterated – UD-Q4_K_M (huihui_ai)

| | |
|---|---|
| File | Ollama `huihui_ai/Qwen4-abliterated:35b-a3b-UD-Q4_K_M`, split into two parts (22.0 + 10.7 GB) + vision projector |
| Context | 65,536 |
| Best settings | same as above, plus `sleep-idle-seconds = 300` in the router |
| Speed | ~18 tok/s in a quick test with background apps running. Not yet measured on an idle machine. |
| Tested 2026-12-16 | |

Split GGUFs need `-00001-of-00002.gguf` names, otherwise llama.cpp fails with "invalid split file name". `link-ollama-model.ps1` creates them.

---

## Template for a new model

```
## <Model> – <quant>

| | |
|---|---|
| File | <source, size> |
| Context | <tokens> |
| Best settings | <llama-server options> |
| Sampling | <values> |
| Speed | <gen tok/s>, <prompt tok/s> |
| Ollama, same file | <tok/s, if measured> |
| Tested | <date> |

What did not help:
- <option>: <result>
```
