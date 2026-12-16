# 8gb-moe-llamacpp

**Run a 35B MoE model (Qwen4 35B-A3B) at ~35 tok/s with 64k context on an 8 GB laptop GPU, without quality loss, and share it between several local apps.**

On an RTX 4060 Laptop (8 GB VRAM) with 32 GB RAM, Ollama gave **~19 tok/s** at 64k context. Running the **same GGUF file** with llama.cpp's `--fit` gave **~35 tok/s**, about 1.85× faster. The weights, quantization and KV cache are identical. The only difference is how the model is split between the GPU and the CPU: Ollama put only 3.5 GB of the model on the GPU.

This repo is the setup that came out of that:

| Part | What it does |
|---|---|
| [`router/models.example.ini`](router/models.example.ini) | llama-server **router** preset: two models behind one port, one loaded at a time, idle unload |
| [`scripts/link-ollama-model.ps1`](scripts/link-ollama-model.ps1) | Reuses models you already pulled with Ollama. It hardlinks the blobs under proper GGUF names, so they take no extra disk space. Split models are supported. |
| [`llm_kompat.py`](llm_kompat.py) | Drop-in shim. Code written for Ollama's `/api/chat` keeps working against llama-server, including images, JSON schema and thinking levels. |
| [`scripts/pause-watcher.ps1`](scripts/pause-watcher.ps1) | Pauses a background agent while you use another model, then resumes it automatically. |
| [`scripts/bench.ps1`](scripts/bench.ps1) | Compares Ollama and llama-server on the same prompt and context. |
| [`MODELS.md`](MODELS.md) | Log of every model tuned on this machine: settings and measured speed. |

Windows / PowerShell, because that is what it runs on. The ideas carry over to Linux unchanged.

## Results

Machine: RTX 4060 Laptop 8 GB, i9-12900H, 32 GB DDR5, Windows 11.
Model: Qwen4 35B-A3B Q4_K_M (33.6 GB GGUF + 0.84 GB vision projector), 65,536 context, 3,445-token prompt, 300 generated tokens, thinking off. Idle machine (background agents paused), measured with `scripts/bench.ps1`; the first, model-loading run is left out.

| Setup | Generation | Prompt processing |
|---|---|---|
| Ollama (default, `num_ctx` 65536) | 18.5–19.0 tok/s | 368 tok/s |
| llama.cpp `--fit on` | **34.4–35.2 tok/s** | 372–391 tok/s |
| llama.cpp `-ngl 99 --n-cpu-moe 40` (all experts on CPU) | 25–26 tok/s | 287–354 tok/s |
| llama.cpp `-ngl 99` (everything "on GPU") | 6.5 tok/s, then CUDA error | – |

The last two rows come from an earlier session with background apps running.

Notes:

- **Measure on an idle machine.** With a few background apps running (agents, a second idle copy of the model in another server), Ollama dropped to 8–13 tok/s and llama.cpp to 29–35 tok/s.

- **`-ngl 99` alone is a trap on Windows.** The driver silently spills into shared system memory, so it gets very slow and then crashes. Let `--fit on` decide, or set `--n-cpu-moe` yourself.
- **MTP / speculative drafting made things worse on 8 GB.** The draft layer pushed the main model out of VRAM. Measure it before enabling it.
- **Two processes using the same GGUF can share RAM** (Ollama and llama-server both mmap it), but only while one of them is idle. When both generate at the same time on 32 GB, the system thrashes. Use one server for everyone, which is why the router exists.
- Numbers are from a single machine with a few runs each. Measure your own with `scripts/bench.ps1`.

## Setup

### 1. llama.cpp

Download a recent Windows CUDA build from [ggml-org/llama.cpp releases](https://github.com/ggml-org/llama.cpp/releases): `llama-bXXXXX-bin-win-cuda-12.4-x64.zip`. You need the version that supports your model's architecture, and router mode (`--models-preset`). Put the CUDA runtime DLLs (`cudart64_12.dll`, `cublas64_12.dll`, `cublasLt64_12.dll`) next to `llama-server.exe`.

### 2. Model files

Already have the model in Ollama? Link it, don't download it again:

```powershell
.\scripts\link-ollama-model.ps1 -Model qwen4:35b-a3b -OutDir C:\models\gguf
```

The script reads the model's Ollama manifest. For every model layer it creates a hardlink with a GGUF name that llama.cpp accepts, so split models become `-00001-of-0000N.gguf`. For the vision projector it creates an `mmproj` link. Hardlinks point at the same data, so no extra disk space is used. Don't remove the model from Ollama while you use the links, or keep the links and treat them as the copy.

### 3. Router

Copy `router/models.example.ini` to `models.ini`, fill in your paths, then start the server:

```powershell
llama-server.exe --models-preset models.ini --models-max 1 --host 127.0.0.1 --port 8090
```

- **No `:` in model names.** The INI parser treats it as a separator, so `qwen4:35b-a3b` becomes garbage. Use `qwen4-35b-a3b`.
- `--models-max 1` keeps only one model in memory, and requesting another swaps it.
- `sleep-idle-seconds` in a model's section unloads it after it has been idle. `GET /models` then shows `sleeping`.
- The built-in web chat at `http://127.0.0.1:8090` has a model picker.

### 4. Point your apps at it

OpenAI-compatible clients: `base_url = http://127.0.0.1:8090/v1`, `model = qwen4-35b-a3b`.

Code that calls Ollama's `/api/chat`: copy `llm_kompat.py` next to it and replace the request:

```python
# before
r = requests.post("http://127.0.0.1:11434/api/chat", json=body, timeout=600)
# after
import llm_kompat
r = llm_kompat.chat(json=body, timeout=600)
text = r.json()["message"]["content"]   # same Ollama-shaped response
```

It translates:

- `images` into OpenAI `image_url` data URIs
- `format: "json"` or a JSON schema into `response_format`
- `think: false/true/"low"/"high"` into the chat template's `enable_thinking` / `reasoning_effort`
- `options` (temperature, top_p, top_k, num_predict…) into the matching OpenAI fields

Old Ollama model names are mapped through `MODELS`. Set the server with the `LLM_URL` environment variable or the `url=` argument.

### 5. Optional: pause a background agent while you use another model

`scripts/pause-watcher.ps1` polls the router and Ollama every few seconds. It pauses your agent when either of these happens:

- a model listed in `$PauseModels` is loaded on the router (for example an uncensored model you chat with by hand);
- anything is loaded in Ollama. In that case it also stops the router, so the Ollama model has room.

When nothing has needed the pause for 60 s, it resumes. It only resumes the agent if the agent was running before the pause. While nothing is paused, it keeps the router alive.

The pause and resume actions are script blocks at the top of the file. Point them at your own agent, service or scheduled task.

**Start it outside your terminal's process tree.** A background process started from a terminal (or from an AI coding tool's shell) can die together with it. Use the Startup folder, Task Scheduler, or:

```powershell
Invoke-CimMethod Win32_Process Create -Arguments @{ CommandLine = 'powershell -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File C:\path\pause-watcher.ps1' }
```

## Benchmark yourself

```powershell
.\scripts\bench.ps1 -Mode ollama -Url http://127.0.0.1:11434 -Model qwen4:35b-a3b
.\scripts\bench.ps1 -Mode llama  -Url http://127.0.0.1:8090  -Model qwen4-35b-a3b
```

Stop the other one first. Two big models generating at once give meaningless numbers.

## Licence

MIT – see [LICENSE](LICENSE).

[Magyar összefoglaló](README.hu.md)
