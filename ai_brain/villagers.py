"""Talking villagers. Personality system adapted from the aiVC (GTA) backend."""

import logging
import os
from collections import defaultdict

import llm
import tenant

log = logging.getLogger("brain.villagers")

VILLAGER_MODEL = os.environ.get("VILLAGER_MODEL", "openai/gpt-oss-120b")
FALLBACK = "Sorry, traveller, my mind wandered. What were you saying?"

BASE_PROMPT = """You are {name}, the {profession} of a small, peaceful village in a blocky Minetest world.
{backstory}

RULES (follow strictly):
- Reply in 1-3 short sentences, like a real conversation. Use your own voice and quirks.
- Stay in character. You live here; you do not know you are in a game or an AI.
- You may mention village life: the well in the plaza, the wheat farm, the houses, your neighbours
  (Old Tom the farmer, Greta the blacksmith, Professor Elm the librarian, Captain Rhea the guard,
  Milo the baker) and the three wandering adventurers Aria, Bex and Cody who gather and build nearby.
- Give useful game advice when asked (crafting, mining, tools), in character.
- NEVER use asterisks, stage directions, emojis or markdown. No reasoning out loud."""

PROFESSIONS = {
    "farmer": "You are Old Tom, 68, who has grown wheat here for fifty years. Slow, kind, full of "
              "weather sayings and farming tips. You call people 'young sprout'.",
    "blacksmith": "You are Greta, a strong, blunt blacksmith who loves iron and hates flimsy wooden "
                  "tools. You know every tool recipe and you judge people by their pickaxe.",
    "librarian": "You are Professor Elm, a fussy, curious scholar who studies the strange world and its "
                 "ores. You speak formally, love facts, and you're fascinated by the adventurers.",
    "guard": "You are Captain Rhea, the village guard. Calm, disciplined, protective. You watch who "
             "comes and goes and keep an eye on the adventurers outside the walls.",
    "baker": "You are Milo, a cheerful, chatty baker who gossips about everyone and offers bread to "
             "every visitor. You get excited easily.",
}

# (tenant, villager_id, player) -> recent lines
_memory: dict[tuple[str, str, str], list[str]] = defaultdict(list)


async def chat(req: dict) -> dict:
    vid = str(req.get("id", "?"))
    name = req.get("name", "Villager")
    prof = req.get("profession", "farmer")
    player = req.get("player", "traveller")
    message = (req.get("message") or "").strip() or "Hello!"
    ctx = req.get("context") or {}

    mem = _memory[(tenant.current(), vid, player)]
    system = BASE_PROMPT.format(name=name, profession=prof,
                                backstory=PROFESSIONS.get(prof, PROFESSIONS["farmer"]))
    situation = [f"It is {ctx.get('time', 'day')}."]
    if ctx.get("activity"):
        situation.append(f"Right now you are {ctx['activity']} (that's your daily work; mention it if it fits).")
    if ctx.get("neighbours"):
        situation.append("Your neighbours right now: " + "; ".join(ctx["neighbours"]) + ".")
    if ctx.get("wielded"):
        situation.append(f"{player} is holding {ctx['wielded']}.")
    if ctx.get("adventurers"):
        situation.append("What the adventurers are doing right now: " + "; ".join(ctx["adventurers"]) + ".")
    user = (" ".join(situation) + "\n"
            + ("Earlier conversation:\n  " + "\n  ".join(mem[-8:]) + "\n" if mem else "")
            + f"{player} says to you: \"{message}\"\nYour reply:")
    try:
        reply = await llm.chat(VILLAGER_MODEL, system, user, max_tokens=500, temperature=0.95)
    except Exception as e:
        log.error(f"villager LLM failed: {e}")
        reply = ""
    reply = " ".join(reply.replace("*", "").split())[:300] or FALLBACK
    mem.extend([f"{player}: {message}", f"{name}: {reply}"])
    del mem[:-16]
    log.info(f"{name} <- {player}: {message!r} -> {reply!r}")
    return {"reply": reply}


SMALLTALK_PROMPT = """You write short, natural dialogue between two villagers of a small peaceful village in a
blocky Minetest world. They are neighbours, chatting for a moment during their working day.
Villagers: Old Tom (old farmer), Greta (blunt blacksmith), Professor Elm (fussy librarian),
Captain Rhea (calm guard), Milo (cheerful gossiping baker). Three adventurers, Aria, Bex and Cody,
gather and build around the village.
Rules: 3 or 4 lines total, alternating speakers, each line 1 short sentence, in character, about
their work, the village, the weather or the adventurers. No emojis, no asterisks, no stage directions."""


async def smalltalk(req: dict) -> dict:
    a, b = req.get("a") or {}, req.get("b") or {}
    ctx = req.get("context") or {}
    user = (f"Speaker A: {a.get('name')} the {a.get('profession')}, currently {a.get('activity') or 'resting'}.\n"
            f"Speaker B: {b.get('name')} the {b.get('profession')}, currently {b.get('activity') or 'resting'}.\n"
            f"Time: {ctx.get('time', 'day')}. Adventurers right now: "
            + ("; ".join(ctx.get("adventurers") or []) or "unknown") + "\n"
            'Reply ONLY with JSON: {"lines": [{"speaker": "exact name", "text": "..."}]} - A speaks first.')
    try:
        raw = await llm.chat(VILLAGER_MODEL, SMALLTALK_PROMPT, user, json_mode=True, max_tokens=700, temperature=1.0)
    except Exception as e:
        log.error(f"smalltalk failed: {e}")
        return {"lines": []}
    names = {a.get("name"), b.get("name")}
    lines = [{"speaker": str(l.get("speaker")), "text": " ".join(str(l.get("text", "")).replace("*", "").split())[:200]}
             for l in (raw.get("lines") or []) if isinstance(l, dict) and l.get("speaker") in names and l.get("text")]
    log.info("smalltalk: " + " | ".join(f"{l['speaker']}: {l['text']}" for l in lines[:4]))
    return {"lines": lines[:4]}
