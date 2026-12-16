"""Ollama /api/chat -> llama.cpp llama-server (OpenAI API) shim.

Keep code written for Ollama working against llama-server with a one-line change:

    import llm_kompat
    r = llm_kompat.chat(json=ollama_style_body, timeout=600)
    text = r.json()["message"]["content"]       # Ollama-shaped response

Translated: messages[].images -> image_url data URIs, format ("json" or a JSON schema) -> response_format,
think (bool or "low"/"medium"/"high"/"xhigh"/"max") -> chat_template_kwargs, options -> OpenAI sampling fields.
num_ctx and keep_alive are ignored: context and unloading are configured on the server.

Server: LLM_URL environment variable, or the url= argument (default http://127.0.0.1:8090).
"""
from __future__ import annotations

import base64
import os

import requests

LLM_URL = os.environ.get("LLM_URL", "http://127.0.0.1:8090")

# Ollama model name -> llama-server model name (router section names cannot contain ':').
MODELS = {
    "qwen4:35b-a3b": "qwen4-35b-a3b",
}
DEFAULT_MODEL = "qwen4-35b-a3b"

_OPTIONS = {"temperature": "temperature", "top_p": "top_p", "top_k": "top_k", "min_p": "min_p", "seed": "seed",
            "stop": "stop", "presence_penalty": "presence_penalty", "frequency_penalty": "frequency_penalty",
            "repeat_penalty": "repeat_penalty", "num_predict": "max_tokens"}

# Ollama thinking levels -> the reasoning_effort values a Qwen4-style chat template accepts.
_EFFORT = {"false": "off", "off": "off", "none": "off", "low": "low", "medium": "high", "high": "high",
           "true": "high", "xhigh": "xhigh", "max": "xhigh"}


def model_name(name: str | None) -> str:
    return MODELS.get(name or "", name or DEFAULT_MODEL)


def _image_url(b64: str) -> str:
    if b64.startswith("data:"):
        return b64
    try:
        head = base64.b64decode(b64[:32] + "=" * (-len(b64[:32]) % 4))
    except ValueError:
        head = b""
    mime = ("image/png" if head.startswith(b"\x89PNG") else "image/webp" if head[8:12] == b"WEBP"
            else "image/gif" if head.startswith(b"GIF") else "image/jpeg")
    return f"data:{mime};base64,{b64}"


def openai_request(p: dict) -> dict:
    """Ollama /api/chat body -> OpenAI /v1/chat/completions body."""
    messages = []
    for m in p.get("messages") or []:
        images = m.get("images") or []
        if images:
            content = [{"type": "text", "text": m.get("content") or ""}]
            content += [{"type": "image_url", "image_url": {"url": _image_url(i)}} for i in images]
        else:
            content = m.get("content") or ""
        messages.append({"role": m.get("role", "user"), "content": content})
    body = {"model": model_name(p.get("model")), "messages": messages, "stream": False}
    for k, v in (p.get("options") or {}).items():
        if k in _OPTIONS and v is not None:
            body[_OPTIONS[k]] = v
    fmt = p.get("format")
    if fmt == "json":
        body["response_format"] = {"type": "json_object"}
    elif isinstance(fmt, dict):
        body["response_format"] = {"type": "json_schema", "json_schema": {"name": "response", "schema": fmt}}
    think = p.get("think")
    if think is not None:
        if isinstance(think, str):
            effort = _EFFORT.get(think.lower(), "high")
            body["chat_template_kwargs"] = {"enable_thinking": effort != "off", "reasoning_effort": effort}
        else:
            body["chat_template_kwargs"] = {"enable_thinking": bool(think)}
    return body


class Response:
    """requests.Response look-alike whose .json() is shaped like Ollama's /api/chat response."""

    def __init__(self, r: requests.Response):
        self._r = r
        self.status_code = r.status_code
        self.ok = r.ok
        self.text = r.text
        self.headers = r.headers

    def raise_for_status(self):
        self._r.raise_for_status()

    def json(self) -> dict:
        d = self._r.json()
        m = ((d.get("choices") or [{}])[0].get("message")) or {}
        u = d.get("usage") or {}
        t = d.get("timings") or {}
        return {"model": d.get("model"), "done": True,
                "message": {"role": "assistant", "content": m.get("content") or "",
                            "thinking": m.get("reasoning_content")},
                "prompt_eval_count": u.get("prompt_tokens"), "eval_count": u.get("completion_tokens"),
                "eval_duration": int(t["predicted_ms"] * 1e6) if t.get("predicted_ms") else None}


def chat(json: dict, timeout: float, url: str | None = None) -> Response:
    """Send one Ollama-style chat request to llama-server."""
    r = requests.post(f"{(url or LLM_URL).rstrip('/')}/v1/chat/completions", json=openai_request(json),
                      timeout=timeout)
    return Response(r)


def available(timeout: float = 3, url: str | None = None, model: str | None = None) -> bool:
    """Is the server up (and, if model is given, does it serve that model)?"""
    try:
        r = requests.get(f"{(url or LLM_URL).rstrip('/')}/v1/models", timeout=timeout)
        if not r.ok:
            return False
        return model is None or model_name(model) in [m.get("id") for m in r.json().get("data", [])]
    except (requests.RequestException, ValueError):
        return False
