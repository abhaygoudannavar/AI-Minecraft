"""AI brain for AI Minecraft.

Endpoints used by the `aicraft` mod:
  POST /villager/chat   villager replies to a player
  POST /agent/step      Voyager loop: verify last plan, propose + plan next task
  POST /agent/chat      an AI player answers chat (and may accept an order)
Human-facing:
  GET  /                live dashboard (open http://localhost:8100 during a demo)
  GET  /status          JSON status

Run:  ./run.sh   (or: venv/bin/uvicorn main:app --port 8100)
"""

import logging
import os
import time
from pathlib import Path

# Load .env before importing modules that read settings.
for _line in (Path(__file__).parent / ".env").read_text().splitlines() if (Path(__file__).parent / ".env").exists() else []:
    if "=" in _line and not _line.lstrip().startswith("#"):
        _k, _v = _line.split("=", 1)
        os.environ.setdefault(_k.strip(), _v.strip().strip('"').strip("'"))

from fastapi import FastAPI, Request  # noqa: E402
from fastapi.responses import HTMLResponse  # noqa: E402

import agent  # noqa: E402
import llm  # noqa: E402
import tenant  # noqa: E402
import villagers  # noqa: E402
from knowledge import AGENTS  # noqa: E402

logging.basicConfig(level=logging.INFO, format="%(asctime)s %(name)s %(message)s", datefmt="%H:%M:%S")
log = logging.getLogger("brain")

app = FastAPI(title="AI Minecraft brain")
STARTED = time.time()


@app.middleware("http")
async def set_tenant(request: Request, call_next):
    """Behind the cloud gateway, keep each API key's world separate (see tenant.py)."""
    token = tenant.TENANT.set(tenant.clean(request.headers.get("x-lp-tenant")))
    try:
        return await call_next(request)
    finally:
        tenant.TENANT.reset(token)


@app.get("/health")
async def health():
    return {"status": "ok", "groq_key": bool(os.environ.get("GROQ_API_KEY"))}


@app.post("/villager/chat")
async def villager_chat(req: Request):
    return await villagers.chat(await req.json() or {})


@app.post("/villager/smalltalk")
async def villager_smalltalk(req: Request):
    return await villagers.smalltalk(await req.json() or {})


@app.post("/agent/step")
async def agent_step(req: Request):
    return await agent.step(await req.json() or {})


@app.post("/agent/chat")
async def agent_chat(req: Request):
    return await agent.chat(await req.json() or {})


@app.post("/reset")
async def reset():
    agent.reset()
    return {"ok": True}


@app.get("/status")
async def status():
    bots = []
    for name, cfg in AGENTS.items():
        st = agent.state(name)
        cur = st.get("current") or {}
        bots.append({
            "name": name, "model": cfg["model"], "task": cur.get("task", "-"),
            "attempt": cur.get("attempts", 0), "critique": cur.get("critique"),
            "thought": st.get("last_thought", ""), "completed": st["completed"][-12:],
            "n_completed": len(st["completed"]), "n_failed": len(st["failed"]),
            "plan": [a.get("type") + (":" + str(a.get("target") or a.get("item") or a.get("structure") or "")
                                      if (a.get("target") or a.get("item") or a.get("structure")) else "")
                     for a in cur.get("actions", [])],
        })
    return {
        "uptime": int(time.time() - STARTED), "llm": llm.stats, "bots": bots,
        "skills": [{"name": k, "author": v.get("author"), "uses": v.get("uses", 0)}
                   for k, v in sorted(agent.skills.items(), key=lambda kv: -kv[1].get("created", 0))],
        "events": list(agent.events_for())[-40:][::-1],
    }


DASHBOARD = (Path(__file__).parent / "dashboard.html")


@app.get("/", response_class=HTMLResponse)
async def dashboard():
    return DASHBOARD.read_text()
