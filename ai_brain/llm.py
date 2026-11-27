"""Groq LLM access shared by the villagers and the AI players.

Adapted from the aiVC (GTA) backend: same Groq free tier, same <think> cleanup,
plus per-model pacing so three agents stay inside the free rate limits.
"""

import asyncio
import json
import logging
import os
import re
import time

from groq import AsyncGroq

log = logging.getLogger("brain.llm")

# Free-tier Groq allows ~30 requests/minute per model. Stay well below it.
MIN_GAP_SECONDS = float(os.environ.get("LLM_MIN_GAP", "2.5"))

# Per-model free-tier quirks. qwen allows only 1000 output tokens per MINUTE,
# so each request must ask for less, and requests must be spaced out.
MODEL_LIMITS = {
    # reasoning off: otherwise its thinking eats the token budget and truncates the JSON
    "qwen/qwen3.8-27b": {"max_tokens": 700, "gap": 15, "reasoning": "none"},
}

_client: AsyncGroq | None = None
_locks: dict[str, asyncio.Lock] = {}
_last_call: dict[str, float] = {}
stats = {"calls": 0, "errors": 0, "tokens": 0}


def client() -> AsyncGroq:
    global _client
    if _client is None:
        _client = AsyncGroq(api_key=os.environ.get("GROQ_API_KEY", ""))
    return _client


def clean(text: str) -> str:
    """Strip reasoning tags some models put in their content."""
    return re.sub(r"<think>.*?</think>", "", text or "", flags=re.DOTALL).strip()


def parse_json(text: str) -> dict:
    text = clean(text)
    try:
        return json.loads(text)
    except json.JSONDecodeError:
        m = re.search(r"\{.*\}", text, flags=re.DOTALL)
        if m:
            return json.loads(m.group(0))
        raise


async def chat(model: str, system: str, user: str, *, json_mode: bool = False,
               max_tokens: int = 800, temperature: float = 0.8):
    """One chat completion. Returns str, or dict when json_mode is set.

    Raises on failure so callers can fall back.
    """
    limits = MODEL_LIMITS.get(model, {})
    max_tokens = min(max_tokens, limits.get("max_tokens", max_tokens))
    lock = _locks.setdefault(model, asyncio.Lock())
    async with lock:
        wait = _last_call.get(model, 0) + limits.get("gap", MIN_GAP_SECONDS) - time.monotonic()
        if wait > 0:
            await asyncio.sleep(wait)
        kwargs = dict(
            model=model,
            messages=[{"role": "system", "content": system},
                      {"role": "user", "content": user}],
            max_tokens=max_tokens,
            temperature=temperature,
            reasoning_effort=limits.get("reasoning", "low"),
        )
        if json_mode:
            kwargs["response_format"] = {"type": "json_object"}
        for attempt in range(3):
            _last_call[model] = time.monotonic()
            try:
                stats["calls"] += 1
                resp = await client().chat.completions.create(**kwargs)
                if resp.usage:
                    stats["tokens"] += resp.usage.total_tokens
                content = resp.choices[0].message.content or ""
                return parse_json(content) if json_mode else clean(content)
            except Exception as e:  # rate limit, bad JSON, network...
                stats["errors"] += 1
                msg = str(e)
                i = msg.find("Limit ")
                log.warning(f"{model} attempt {attempt + 1} failed: {msg[:120]}"
                            + (f" ... {msg[i:i + 90]}" if i >= 0 else ""))
                if attempt == 2:
                    raise
                # 429: back off longer; JSON validation errors: retry quickly.
                await asyncio.sleep(20 if "per minute" in msg else 8 if "429" in msg or "rate" in msg.lower() else 1)
