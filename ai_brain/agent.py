"""Voyager-style autonomous agents for Minetest.

Voyager (Wang et al., 2023) has three parts, mirrored here:
  1. Automatic curriculum  - the LLM proposes the next task from its progress.
  2. Skill library         - plans that succeeded are stored and reused.
  3. Iterative prompting   - after each attempt the brain checks the result
                             (self-verification) and feeds a critique into the
                             next prompt, retrying up to MAX_ATTEMPTS times.

Difference from Voyager: Voyager lets GPT-4 write JavaScript that is executed
directly. Running model-written Lua on a server is unsafe, so here the LLM
composes plans from a fixed set of safe actions implemented in the mod, and
skills are stored as reusable action sequences.
"""

import json
import os
import logging
import re
import time
from collections import deque
from pathlib import Path

import llm
from knowledge import ACTIONS_GUIDE, AGENTS, DEFAULT_AGENT, GAME_GUIDE

log = logging.getLogger("brain.agent")

DATA = Path(os.environ.get("BRAIN_DATA") or Path(__file__).parent / "data")
DATA.mkdir(exist_ok=True)
SKILLS_FILE = DATA / "skills.json"

MAX_ATTEMPTS = 3
MAX_ACTIONS = 12
ACTION_TYPES = {"collect", "craft", "smelt", "place", "build", "goto", "explore",
                "follow", "give", "say", "wait", "skill"}

events: deque = deque(maxlen=200)   # shown on the dashboard


def log_event(bot: str, kind: str, text: str):
    events.append({"t": time.time(), "bot": bot, "kind": kind, "text": text})
    log.info(f"[{bot}] {kind}: {text}")


# --------------------------------------------------------------------------
# Persistence
# --------------------------------------------------------------------------
def _load(path: Path, default):
    try:
        return json.loads(path.read_text())
    except (FileNotFoundError, json.JSONDecodeError):
        return default


def _save(path: Path, data):
    tmp = path.with_suffix(".tmp")
    tmp.write_text(json.dumps(data, indent=1))
    tmp.replace(path)


skills: dict = _load(SKILLS_FILE, {})
_states: dict[str, dict] = {}


def state(bot: str) -> dict:
    if bot not in _states:
        _states[bot] = _load(DATA / f"agent_{bot}.json", {
            "completed": [], "failed": [], "current": None, "order": None,
            "last_thought": "", "chat": [],
        })
    return _states[bot]


def save_state(bot: str):
    _save(DATA / f"agent_{bot}.json", state(bot))


def agent_cfg(bot: str) -> dict:
    return AGENTS.get(bot, DEFAULT_AGENT)


# --------------------------------------------------------------------------
# Observation formatting
# --------------------------------------------------------------------------
def short(item: str) -> str:
    return str(item).replace("default:", "")


def fmt_inventory(inv) -> str:
    if not isinstance(inv, dict) or not inv:
        return "empty"
    return ", ".join(f"{short(k)} {v}" for k, v in sorted(inv.items()))


def fmt_obs(obs: dict) -> str:
    """Compact observation (token budget matters on the free tier)."""
    p = obs.get("pos") or {}
    lines = [
        f"At ({p.get('x')},{p.get('y')},{p.get('z')}) {'underground' if obs.get('underground') else 'surface'}, "
        f"{obs.get('village_dist', '?')}m from village.",
        f"Inventory: {fmt_inventory(obs.get('inventory'))}",
    ]
    nearby = obs.get("nearby") if isinstance(obs.get("nearby"), dict) else {}
    if nearby:
        top = sorted(nearby.items(), key=lambda kv: kv[1].get("dist", 99))[:10]
        lines.append("Nearby: " + ", ".join(f"{short(k)} {v.get('count')}@{v.get('dist')}m" for k, v in top))
    others = obs.get("others") if isinstance(obs.get("others"), list) else []
    if others:
        others = sorted(others, key=lambda o: o.get("dist", 99))[:5]
        lines.append("People: " + "; ".join(
            f"{o.get('name')} ({o.get('kind')}, {o.get('dist')}m" + (f", {o['task']}" if o.get("task") else "") + ")"
            for o in others))
    chat = obs.get("chat") if isinstance(obs.get("chat"), list) else []
    if chat:
        lines.append("Chat:\n  " + "\n  ".join(c[:120] for c in chat[-5:]))
    return "\n".join(lines)


# --------------------------------------------------------------------------
# Skill library
# --------------------------------------------------------------------------
def _words(s: str) -> set[str]:
    return set(re.findall(r"[a-z]+", s.lower().replace("default:", " ")))


def relevant_skills(context: str, k: int = 4) -> list[tuple[str, dict]]:
    want = _words(context)
    scored = sorted(skills.items(),
                    key=lambda kv: (len(want & _words(kv[0] + " " + kv[1]["description"])),
                                    kv[1].get("uses", 0)), reverse=True)
    return scored[:k]


def skill_name(task: str) -> str:
    name = re.sub(r"[^a-z0-9]+", "_", task.lower()).strip("_")
    return name[:48] or "skill"


def add_skill(bot: str, task: str, actions: list[dict]):
    useful = [a for a in actions if a.get("type") not in ("say", "wait")]
    if len(useful) < 1:
        return
    name = skill_name(task)
    if name in skills:
        skills[name]["uses"] = skills[name].get("uses", 0) + 1
    else:
        skills[name] = {"description": task, "actions": useful, "author": bot,
                        "uses": 1, "created": time.time()}
        log_event(bot, "skill", f"learned new skill '{name}'")
    _save(SKILLS_FILE, skills)


def expand_skills(actions: list, depth: int = 0) -> list[dict]:
    out = []
    for a in actions:
        if not isinstance(a, dict) or a.get("type") not in ACTION_TYPES:
            continue
        if a["type"] == "skill":
            sk = skills.get(str(a.get("name", "")))
            if sk and depth < 2:
                sk["uses"] = sk.get("uses", 0) + 1
                out.extend(expand_skills(sk["actions"], depth + 1))
            continue
        out.append(a)
    return out[:MAX_ACTIONS]


# --------------------------------------------------------------------------
# Self-verification
# --------------------------------------------------------------------------
def verify(current: dict, obs: dict) -> tuple[bool, str]:
    results = obs.get("results") if isinstance(obs.get("results"), list) else []
    inv = obs.get("inventory") if isinstance(obs.get("inventory"), dict) else {}
    missing = []
    for item, n in (current.get("success") or {}).items():
        try:
            n = int(n)
        except (TypeError, ValueError):
            n = 1
        if inv.get(item, 0) < n:
            missing.append(f"{item}: have {inv.get(item, 0)}, need {n}")
    failed = [r for r in results if not r.get("ok")]
    if current.get("success") and not missing:
        return True, "success criteria met"
    if not current.get("success") and not failed and results:
        return True, "all actions succeeded"
    parts = []
    if failed:
        r = failed[0]
        parts.append(f"action '{r.get('action')}' failed: {r.get('msg')}")
    if missing:
        parts.append("still missing " + "; ".join(missing))
    return False, ". ".join(parts) or "nothing happened"


# --------------------------------------------------------------------------
# Main loop step
# --------------------------------------------------------------------------
PLAN_FORMAT = """Reply ONLY with JSON: {"thought": "1 sentence", "task": "short task name",
"success": {"item": count} or {}, "actions": [4-10 action objects that keep you busy],
"say": "optional chat line said at the START (don't claim it's done) or empty"}"""


def build_plan_prompt(bot: str, obs: dict, st: dict) -> tuple[str, str]:
    cfg = agent_cfg(bot)
    system = (f"{cfg['persona']}\nYou are an autonomous player in Minetest (a Minecraft-like game), "
              "acting on your own like a real human player. Other AI players and human players "
              "share the world with you.\n\n" + GAME_GUIDE + "\n\n" + ACTIONS_GUIDE)

    parts = ["CURRENT STATE:", fmt_obs(obs), ""]
    parts.append("Done so far: " + (", ".join(st["completed"][-8:]) or "nothing"))
    if st["failed"]:
        parts.append("Gave up on (avoid for now): " + ", ".join(st["failed"][-3:]))

    ctx = (st["current"] or {}).get("task", "") + " " + fmt_inventory(obs.get("inventory"))
    rel = relevant_skills(ctx)
    if rel:
        parts.append("Skills: " + ", ".join(name for name, _ in rel))

    order = st.get("order")
    cur = st.get("current")
    if order:
        parts.append(f"\nPRIORITY ORDER: {order['from']} asked you: \"{order['text']}\". Do exactly this now. "
                     "If it needs prerequisites (e.g. planks from logs), include those steps in this plan. "
                     f"Unless the order names someone else, \"me\"/\"you\"/items are for {order['from']} - "
                     f"end with a give action to {order['from']} when items were requested.")
    elif cur:
        req = cur.get("order")
        who = f" (requested by {req['from']}: \"{req['text']}\")" if req else ""
        parts.append(f"\nYour current task is \"{cur['task']}\"{who} (attempt {cur['attempts'] + 1} of {MAX_ATTEMPTS}). "
                     f"The last attempt FAILED: {cur.get('critique')}. Write a corrected plan"
                     + (" that still completes the request." if req else
                        ", or switch to a prerequisite task first (e.g. get a better tool or more materials)."))
    else:
        parts.append("\nNEXT TASK: choose one like a normal Minecraft player (progress: wood, pickaxes, furnace, "
                     "torches, iron, steel tools, a hut 30+ blocks from the village, light it). Achievable now, not "
                     "trivial. Teamwork: ask another AI player by name in \"say\" (they answer); help when asked. "
                     "Use \"say\" in about 1 of 3 plans.")
    parts.append("\n" + PLAN_FORMAT)
    return system, "\n".join(parts)


def sanitize_plan(raw: dict) -> dict:
    actions = expand_skills(raw.get("actions") or [])
    success = raw.get("success") if isinstance(raw.get("success"), dict) else {}
    success = {(str(k) if ":" in str(k) else "default:" + str(k)): v for k, v in success.items() if str(k)}
    return {
        "thought": str(raw.get("thought", ""))[:300],
        "task": str(raw.get("task", "Explore"))[:80] or "Explore",
        "success": success,
        "actions": actions or [{"type": "explore", "distance": 15}],
        "say": str(raw.get("say", "") or "")[:200],
    }


async def step(obs: dict) -> dict:
    bot = obs.get("bot", "?")
    st = state(bot)
    cur = st.get("current")
    report = ""

    # 1. Self-verification of the previous attempt.
    order_used = st.get("order")
    if cur and isinstance(obs.get("results"), list) and obs["results"] and not obs.get("interrupted"):
        ok, why = verify(cur, obs)
        req = cur.get("order")
        if ok:
            log_event(bot, "success", f"{cur['task']} ({why})")
            st["completed"].append(cur["task"])
            st["completed"] = st["completed"][-60:]
            add_skill(bot, cur["task"], cur["actions"])
            st["current"] = None
            if req:
                report = f"Done, {req['from']}! ({cur['task']})"
        else:
            cur["attempts"] += 1
            cur["critique"] = why
            log_event(bot, "fail", f"{cur['task']} attempt {cur['attempts']}: {why}")
            if cur["attempts"] >= MAX_ATTEMPTS:
                st["failed"].append(cur["task"])
                st["failed"] = st["failed"][-20:]
                st["current"] = None
                if req:
                    report = f"Sorry {req['from']}, I couldn't manage that: {why[:120]}"
    elif cur and obs.get("interrupted"):
        st["current"] = None   # a new order arrived mid-task

    # 2. Curriculum + planning in one call (saves free-tier quota).
    system, user = build_plan_prompt(bot, obs, st)
    try:
        raw = await llm.chat(agent_cfg(bot)["model"], system, user, json_mode=True, max_tokens=900)
        plan = sanitize_plan(raw)
    except Exception as e:
        log_event(bot, "error", f"LLM failed: {str(e)[:120]}")
        return {"task": "Look around", "thought": "(brain unavailable, exploring)", "say": "", "report": report,
                "actions": [{"type": "explore", "distance": 12}, {"type": "wait", "seconds": 5}]}

    prev = st.get("current")
    same = bool(prev) and (prev["task"] == plan["task"] or (prev.get("order") and not order_used))
    st["current"] = {"task": plan["task"], "success": plan["success"], "actions": plan["actions"],
                     "attempts": prev["attempts"] if same else 0,
                     "critique": prev.get("critique") if same else None,
                     # the order stays attached until the task succeeds or is given up
                     "order": order_used or (prev.get("order") if same else None)}
    if order_used and st.get("order") is order_used:
        st["order"] = None
    st["last_thought"] = plan["thought"]
    save_state(bot)
    log_event(bot, "plan", f"{plan['task']} -> {[a['type'] for a in plan['actions']]} | {plan['thought']}")
    plan["report"] = report
    return plan


# --------------------------------------------------------------------------
# Chat with a player
# --------------------------------------------------------------------------
async def chat(req: dict) -> dict:
    bot, player, message = req.get("bot", "?"), req.get("player", "someone"), req.get("message", "")
    from_ai = player in AGENTS
    st = state(bot)
    cfg = agent_cfg(bot)
    cur = (st.get("current") or {}).get("task", "deciding what to do")
    st["chat"] = (st.get("chat") or [])[-10:] + [f"{player}: {message}"]
    who = f"{player} (another AI player, your teammate)" if from_ai else f"{player} (a human player)"
    system = (f"{cfg['persona']}\nYou are an AI player in Minetest, playing on your own like a normal player. "
              "You can: collect resources, craft tools, smelt, place blocks, build (pillar/wall/tower/hut), "
              "follow or go to someone, give items to a human or AI player.\n"
              "Reply like a real player in game chat: 1-2 short sentences, no emojis, no asterisks.")
    recent = req.get("recent_chat") if isinstance(req.get("recent_chat"), list) else []
    user = (f"Your current task: {cur}\nYour inventory: {fmt_inventory(req.get('inventory'))}\n"
            + ("Recent public chat:\n  " + "\n  ".join(recent[-4:]) + "\n" if recent else "")
            + "Your recent conversation:\n  " + "\n  ".join(st["chat"][-5:]) + "\n\n"
            f"{who} just said to you: \"{message}\"\n"
            'Reply with ONLY JSON: {"reply": "your chat reply", "order": "..."}\n'
            '"order": if they asked you to DO something in the game that you will do, restate it as one '
            'concrete task including who it is for (e.g. "give singleplayer 3 default:wood", "follow '
            'singleplayer for 60 seconds", "build a pillar of default:wood next to singleplayer"); '
            + ("you may politely decline a teammate if you're busy with something important; " if from_ai else
               "always accept reasonable requests from humans; ")
            + 'otherwise empty string.')
    try:
        raw = await llm.chat(cfg["model"], system, user, json_mode=True, max_tokens=500, temperature=0.9)
    except Exception as e:
        log_event(bot, "error", f"chat LLM failed: {str(e)[:120]}")
        return {"reply": "Sorry, give me a second, I'm busy.", "order": ""}
    reply = " ".join(str(raw.get("reply", "")).replace("*", "").split())[:250] or "Hm?"
    order = str(raw.get("order", "") or "").strip()[:200]
    st["chat"].append(f"{bot}: {reply}")
    if order:
        st["order"] = {"from": player, "text": order}
        log_event(bot, "order", f"{player}: {order}")
    log_event(bot, "chat", f"{player}: {message} -> {reply}")
    save_state(bot)
    return {"reply": reply, "order": order}


def reset():
    """Forget all progress and skills (used when the demo world is recreated)."""
    _states.clear()
    skills.clear()
    events.clear()
    for f in DATA.glob("*.json"):
        f.unlink()
