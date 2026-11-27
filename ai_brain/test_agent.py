"""Offline tests for the agent logic (no LLM calls).  Run: venv/bin/python test_agent.py"""
import os
import tempfile

os.environ.setdefault("BRAIN_DATA", tempfile.mkdtemp())

import agent  # noqa: E402

failures = 0


def check(name, ok):
    global failures
    failures += not ok
    print(("  PASS " if ok else "  FAIL ") + name)


# sanitize_plan: drops unknown actions, normalises short item ids, caps length
plan = agent.sanitize_plan({"task": "Make a pickaxe", "success": {"pick_wood": 1},
                            "actions": [{"type": "collect", "target": "tree", "count": 2},
                                        {"type": "fly_to_moon"}, "garbage"] + [{"type": "wait"}] * 20})
check("unknown actions removed", all(a["type"] in agent.ACTION_TYPES for a in plan["actions"]))
check("plan capped at MAX_ACTIONS", len(plan["actions"]) <= agent.MAX_ACTIONS)
check("short success id gets default: prefix", plan["success"] == {"default:pick_wood": 1})
check("empty plan falls back to explore", agent.sanitize_plan({})["actions"][0]["type"] == "explore")

# verify: self-verification against the inventory
cur = {"task": "t", "success": {"default:pick_wood": 1}}
check("success when item is in inventory", agent.verify(cur, {"inventory": {"default:pick_wood": 1}, "results": []})[0])
ok, why = agent.verify(cur, {"inventory": {}, "results": [{"action": "craft", "ok": False, "msg": "missing wood"}]})
check("failure explains the reason", not ok and "missing wood" in why)
check("no criteria: all actions ok = success",
      agent.verify({"task": "t", "success": {}}, {"inventory": {}, "results": [{"ok": True}]})[0])
check("malformed results from Lua are tolerated", agent.verify(cur, {"inventory": None, "results": {}})[0] is False)

# skills: learned once, expanded when reused
agent.skills.clear()
agent.add_skill("Aria", "Craft a wooden pickaxe", [{"type": "collect", "target": "tree"}, {"type": "say", "text": "hi"}])
check("skill stored without say/wait", agent.skills["craft_a_wooden_pickaxe"]["actions"] == [{"type": "collect", "target": "tree"}])
check("skill expands into its actions",
      agent.expand_skills([{"type": "skill", "name": "craft_a_wooden_pickaxe"}]) == [{"type": "collect", "target": "tree"}])

# compact observation formatting
text = agent.fmt_obs({"pos": {"x": 1, "y": 2, "z": 3}, "inventory": {"default:cobble": 5},
                      "nearby": {f"default:n{i}": {"count": 1, "dist": i} for i in range(20)}})
check("inventory shown with short ids", "cobble 5" in text and "default:" not in text)
check("only 10 nearest block types listed", text.count("@") == 10)

print("brain logic:", "all passed" if not failures else f"{failures} failed")
raise SystemExit(1 if failures else 0)
