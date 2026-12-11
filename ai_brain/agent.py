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
from collections.abc import MutableMapping
from pathlib import Path

import llm
import tenant
from knowledge import ACTIONS_GUIDE, AGENTS, DEFAULT_AGENT, GAME_GUIDE

log = logging.getLogger("brain.agent")

DATA = Path(os.environ.get("BRAIN_DATA") or Path(__file__).parent / "data")
DATA.mkdir(exist_ok=True)
SKILLS_FILE = DATA / "skills.json"

MAX_ATTEMPTS = 3
MAX_ACTIONS = 12
ACTION_TYPES = {"collect", "craft", "smelt", "place", "build", "goto", "explore",
                "follow", "give", "say", "wait", "skill"}

_events: dict[str, deque] = {}       # tenant -> recent events, shown on the dashboard


def tenant_dir() -> Path:
    """Data folder of the current tenant (the original data folder when run locally)."""
    t = tenant.current()
    if not t:
        return DATA
    d = DATA / "tenants" / t
    d.mkdir(parents=True, exist_ok=True)
    return d


def events_for() -> deque:
    return _events.setdefault(tenant.current(), deque(maxlen=200))


def log_event(bot: str, kind: str, text: str):
    events_for().append({"t": time.time(), "bot": bot, "kind": kind, "text": text})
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


class _TenantSkills(MutableMapping):
    """The skill library of the current tenant; behaves like a dict."""

    def __init__(self):
        self._by_tenant: dict[str, dict] = {}

    def current(self) -> dict:
        t = tenant.current()
        if t not in self._by_tenant:
            self._by_tenant[t] = _load(tenant_dir() / "skills.json", {})
        return self._by_tenant[t]

    def save(self):
        _save(tenant_dir() / "skills.json", self.current())

    def __getitem__(self, k):
        return self.current()[k]

    def __setitem__(self, k, v):
        self.current()[k] = v

    def __delitem__(self, k):
        del self.current()[k]

    def __iter__(self):
        return iter(self.current())

    def __len__(self):
        return len(self.current())


skills = _TenantSkills()
_states: dict[tuple[str, str], dict] = {}   # (tenant, bot) -> state


def state(bot: str) -> dict:
    k = (tenant.current(), bot)
    if k not in _states:
        _states[k] = _load(tenant_dir() / f"agent_{bot}.json", {
            "completed": [], "failed": [], "current": None, "order": None,
            "last_thought": "", "chat": [],
        })
    return _states[k]


def save_state(bot: str):
    _save(tenant_dir() / f"agent_{bot}.json", state(bot))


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
    skills.save()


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
GAVE_RE = re.compile(r"gave (\d+) (\S+) to ")


def given_items(results: list) -> dict:
    """Items handed to someone during the plan ("gave 2 default:dirt to singleplayer")."""
    out: dict = {}
    for r in results:
        m = GAVE_RE.search(str(r.get("msg", ""))) if r.get("ok") else None
        if m:
            out[m.group(2)] = out.get(m.group(2), 0) + int(m.group(1))
    return out


def verify(current: dict, obs: dict) -> tuple[bool, str]:
    results = obs.get("results") if isinstance(obs.get("results"), list) else []
    inv = obs.get("inventory") if isinstance(obs.get("inventory"), dict) else {}
    # Items given away count as obtained: a "bring me X" order is done once X was handed over,
    # otherwise the bot would see X missing from its own inventory and give it again.
    given = given_items(results)
    missing = []
    for item, n in (current.get("success") or {}).items():
        try:
            n = int(n)
        except (TypeError, ValueError):
            n = 1
        have = inv.get(item, 0) + given.get(item, 0)
        if have < n:
            missing.append(f"{item}: have {have}, need {n}")
    failed = [r for r in results if not r.get("ok")]
    if current.get("success") and not missing:
        return True, "success criteria met"
    if current.get("order") and given and not failed:
        return True, "handed over what was asked for"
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
"say": "optional chat line said at the START (don't claim it's done) or empty"}
Never write a "say" (top-level or action) that claims something is done, given or found before
the action that does it has run; say what you are ABOUT to do instead."""

BUILT_RE = re.compile(r"built an? (\w+) from (\d+) (\S+) at \((-?\d+),(-?\d+),(-?\d+)\)")


def record_builds(st: dict, results: list):
    """Remember finished structures so the bot can talk about / show them later."""
    for r in results:
        m = BUILT_RE.search(str(r.get("msg", ""))) if r.get("ok") else None
        if m:
            kind, _, mat, x, y, z = m.groups()
            st.setdefault("builds", []).append(f"{kind} of {short(mat)} at ({x},{y},{z})")
            st["builds"] = st["builds"][-8:]


def fmt_builds(st: dict) -> str:
    return ", ".join(st.get("builds") or []) or "none yet"


def pending_human_order(st: dict):
    """An unfinished request from a human (queued or being worked on), or None."""
    for o in (st.get("order"), (st.get("current") or {}).get("order")):
        if o and o.get("from") not in AGENTS:
            return o
    return None


def build_plan_prompt(bot: str, obs: dict, st: dict) -> tuple[str, str]:
    cfg = agent_cfg(bot)
    system = (f"{cfg['persona']}\nYou are an autonomous player in Minetest (a Minecraft-like game), "
              "acting on your own like a real human player. Other AI players and human players "
              "share the world with you.\n\n" + GAME_GUIDE + "\n\n" + ACTIONS_GUIDE)

    parts = ["CURRENT STATE:", fmt_obs(obs), ""]
    parts.append("Done so far: " + (", ".join(st["completed"][-8:]) or "nothing"))
    if st.get("builds"):
        parts.append("Your builds: " + fmt_builds(st))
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
    if isinstance(obs.get("results"), list):
        record_builds(st, obs["results"])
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
    # A teammate's request must never replace an unfinished request from a human.
    human_order = pending_human_order(st) if from_ai else None
    system = (f"{cfg['persona']}\nYou are an AI player in Minetest, playing on your own like a normal player. "
              "You can: collect resources, craft tools, smelt, place blocks, build (pillar/wall/tower/hut), "
              "follow or go to someone, give items to a human or AI player.\n"
              "Reply like a real player in game chat: 1-2 short sentences, no emojis, no asterisks.\n"
              "Be truthful: only say you did, have, gave or built something if your inventory, 'done so far' "
              "or 'your builds' below shows it. When you agree to do something, say you WILL do it "
              "(e.g. \"On it, I'll bring you one\"), never that it is already done.")
    recent = req.get("recent_chat") if isinstance(req.get("recent_chat"), list) else []
    if human_order:
        order_rule = (f'You are busy with a request from {human_order["from"]} (a human): "{human_order["text"]}". '
                      'Politely tell your teammate you will help after that; "order" MUST be empty string.')
    elif from_ai:
        order_rule = "you may politely decline a teammate if you're busy with something important; otherwise empty string."
    else:
        order_rule = ("always accept reasonable requests from humans, EVEN IF you don't have the items yet: "
                      "the order is to go and get them (collect/craft first, then give). Only leave \"order\" "
                      "empty for plain chat or questions.")
    user = (f"Your current task: {cur}\nYour inventory: {fmt_inventory(req.get('inventory'))}\n"
            f"Done so far: {', '.join(st['completed'][-6:]) or 'nothing yet'}\n"
            f"Your builds: {fmt_builds(st)}\n"
            + ("Recent public chat:\n  " + "\n  ".join(recent[-4:]) + "\n" if recent else "")
            + "Your recent conversation:\n  " + "\n  ".join(st["chat"][-5:]) + "\n\n"
            f"{who} just said to you: \"{message}\"\n"
            'Reply with ONLY JSON: {"reply": "your chat reply", "order": "..."}\n'
            '"order": if they asked you to DO something in the game that you will do, restate it as one '
            f'concrete task including who it is for, using their exact name (e.g. "give {player} 3 default:wood", '
            f'"follow {player} for 60 seconds", "build a pillar of default:wood next to {player}"). '
            'If they want you to show them or take them somewhere (e.g. your house), the order is '
            f'"goto <that place> so {player} can follow" - you lead, you do not follow them. '
            + order_rule)
    try:
        raw = await llm.chat(cfg["model"], system, user, json_mode=True, max_tokens=500, temperature=0.9)
    except Exception as e:
        log_event(bot, "error", f"chat LLM failed: {str(e)[:120]}")
        return {"reply": "Sorry, give me a second, I'm busy.", "order": ""}
    reply = " ".join(str(raw.get("reply", "")).replace("*", "").split())[:250] or "Hm?"
    order = str(raw.get("order", "") or "").strip()[:200]
    if human_order:
        order = ""   # enforced in code too, in case the model ignores the instruction
    st["chat"].append(f"{bot}: {reply}")
    if order:
        st["order"] = {"from": player, "text": order}
        log_event(bot, "order", f"{player}: {order}")
    log_event(bot, "chat", f"{player}: {message} -> {reply}")
    save_state(bot)
    return {"reply": reply, "order": order}


def reset():
    """Forget the current tenant's progress and skills (used when its world is recreated)."""
    t = tenant.current()
    for k in [k for k in _states if k[0] == t]:
        del _states[k]
    skills.clear()
    events_for().clear()
    for f in tenant_dir().glob("*.json"):
        f.unlink()
