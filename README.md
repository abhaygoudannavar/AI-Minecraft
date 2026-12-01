<p align="center">
  <img src="assets/logo.gif" alt="AIMinecraft logo" width="220">
</p>

<h1 align="center">AIMinecraft: AI Village for Minetest</h1>

<p align="center">
Talking villagers with daily jobs and three Voyager-style AI players that live in a
Minetest world, powered by free Groq models.
</p>

* **Villagers** (Old Tom, Greta, Professor Elm, Captain Rhea, Milo) farm, smith, read, bake and
  patrol; they take breaks at the well and chat with each other, and answer players in chat,
  aware of what they and everyone else are doing.
* **AI players** (Aria, Bex, Cody, each on a different model) choose their own goals, gather,
  craft, mine, smelt and build, verify their own success, learn reusable skills, take orders
  from humans ("Cody, bring me 5 planks" → "Done!"), and ask each other for help.
* **A living world**: a resource keeper replants trees, apple trees and berry bushes and tops up
  iron around the village whenever the AI players use them up; the AI players also replant a
  sapling for every tree they fell.

## Demo for judges (5 minutes)

```bash
cd ~/AIMinecraft/ai_village
tools/run_tests.sh          # optional, 40 s: shows the offline test suite passing (no AI calls)
./play_demo.sh              # starts the AI brain + opens the game in the AI village
```

Open the live brain dashboard in a browser: **http://localhost:8100** (plans, reasoning, skills).
Then type these in the game chat (press `T`):

| Show | Type |
|---|---|
| Villagers know the village | `hi Old Tom` · `hi Greta` · `Milo, what are you baking?` |
| AI players take orders | `Cody, bring me an apple` · `Bex, give me a torch` |
| Teamwork & priorities | `hey everyone, get me a dirt block` (each brings exactly one) |
| They remember their builds | `Aria, show me your house` (she leads you there) |
| Their minds | right-click an AI player (task, thought, plan, inventory) |
| Status / control | `/ai` · `/ai summon` · `/ai goal Bex mine some iron` · `/ai restock` |

Stop everything afterwards (no more API usage): `pkill -x minetest; pkill -x uvicorn`

## Requirements

* Minetest 5.6 with minetest_game (Linux/WSL: `/usr/games/minetest`)
* Python 3.10+
* A free Groq API key: https://console.groq.com/keys

## Setup

Everything for the game lives in one WSL folder, `~/AIMinecraft`. Nothing is stored on the
Windows drive. Minetest's user folder `~/.minetest` and its cache `~/.cache/minetest` are only
links into it:

```
~/AIMinecraft/                 Minetest user folder (~/.minetest -> here)
├── ai_village/                this project (git repository)
├── mods/aicraft -> ../ai_village/mods/aicraft
├── worlds/                    ai_demo, ai_test, sandbox
├── games/minetest_game/
├── minetest.conf, debug.txt
├── cache/                     (~/.cache/minetest -> here)
└── windows-client/            Windows Minetest 5.6.1 client + AI-Village.bat (+ original zip)
```

The Minetest engine itself (`/usr/games/minetest`) is the Ubuntu package, installed with `apt`.

```bash
# Links (one time, already done on this machine)
ln -s ~/AIMinecraft ~/.minetest
ln -s ~/AIMinecraft/cache ~/.cache/minetest

cd ~/AIMinecraft/ai_village

# 0. Let Minetest find the mod (one time)
ln -s "$PWD/mods/aicraft" ~/.minetest/mods/aicraft

# 1. AI brain
cd ai_brain
python3 -m venv venv && venv/bin/pip install -r requirements.txt
cp .env.example .env            # then put your GROQ_API_KEY in .env
cd ..

# 2. Minetest settings: add the lines from minetest.conf.example to ~/.minetest/minetest.conf
# 3. Demo world (fixed seed, creative, the mod enabled)
tools/make_demo_world.sh
```

## Run

```bash
cd ~/AIMinecraft/ai_village
./play_demo.sh              # brain + singleplayer window (inside WSL/Linux)
./start_ai_server.sh        # brain + dedicated server on port 30000
```

**Windows + WSL:** the game window inside WSL has a distorted mouse. Use the native Windows
client instead. It is stored in WSL at `~/AIMinecraft/windows-client/minetest-5.6.1-win64` and
Windows runs it from `\\wsl.localhost\Ubuntu\home\Abhay\AIMinecraft\windows-client\minetest-5.6.1-win64`.
Double-click **AI Village** on the Desktop (it points at `AI-Village.bat` there). It starts the
server in WSL and connects the Windows client to it. After editing `tools/windows/AI-Village.bat`,
copy it into that client folder.

Live dashboard of the AI's reasoning: http://localhost:8100

## In game

| What | How |
|---|---|
| Talk to a villager | Say their name in chat (`hi Old Tom`), right-click them, or type in chat near one |
| Talk to / order an AI player | Say its name: `Cody, give me 4 planks`, `Aria follow me`, `Bex build a tower` |
| Talk to all AI players | `everyone`, `guys`, `all of you`, `team`: `thanks guys!` |
| See an AI player's mind and inventory | Right-click it |
| AI player status | `/ai` |
| Bring AI players to you | `/ai summon` |
| Give a task | `/ai goal Bex mine some iron` |
| Pause / resume | `/ai pause`, `/ai resume` |
| Back to the village | `/village` |
| Replant trees, berry bushes and iron around the village | `/ai restock` (also automatic every 10 min when low) |

## How the AI players work (Voyager-style)

```
mod observes the world ─► brain /agent/step ─► plan (JSON actions) ─► mod executes them
        ▲                  1. verify last plan against the inventory (self-verification)
        │                  2. success → save as skill · failure → critique, retry ≤ 3
        └── results ◄───── 3. curriculum picks the next task, planner writes the actions
```

Inspired by [Voyager](https://voyager.minedojo.org/) (Wang et al., 2023). Unlike Voyager, the
model never writes code: it combines a fixed set of safe actions (collect, craft, smelt, place,
build, goto, explore, follow, give, say, wait) implemented in `mods/aicraft/actions.lua`,
following survival tool rules.

How they behave like good players:

* **Human requests come first**: a teammate's request never replaces an unfinished request from a
  human; items handed over count as done, so nothing is delivered twice.
* **Truthful chat**: they say what they *will* do and only claim what their inventory and task
  history show.
* **Forgiving actions**: `smelt glass` smelts sand, `build with steel` uses steel blocks, crafting
  errors name the easiest recipe, hidden ore is reached by tunnelling, doors can be placed, any
  nearby furnace (including the village forge) can be borrowed.
* **Memory of builds**: each AI player remembers what it built and where (`goto "my hut"`).

## Project layout

```
ai_village/        (git repository in ~/AIMinecraft; ~/AIMinecraft/mods/aicraft links to mods/aicraft here)
ai_brain/          FastAPI service: agent.py (Voyager loop), villagers.py, llm.py (Groq),
                   knowledge.py (characters + game guide), dashboard.html, test_agent.py
mods/aicraft/      Minetest mod: village.lua, villagers.lua, bots.lua, actions.lua, util.lua,
                   chat.lua, resources.lua (resource keeper), tests/ (unit.lua, scenario.lua),
                   textures/ (generated skins)
tools/             make_demo_world.sh, run_tests.sh, gen_skins.py, png.py, windows/AI-Village.bat
assets/            logo.gif
play_demo.sh, start_ai_server.sh
```

## Stop (no tokens used afterwards)

```bash
pkill -x minetest; pkill -x uvicorn
```

## Tests

```bash
tools/run_tests.sh              # offline: brain logic + in-game unit tests (~40 s, no AI calls)
tools/run_tests.sh --scenario   # live AI scenario (~5 min, uses Groq quota)
```

Tests run on a separate `ai_test` world and a separate brain instance (port 8101).

## Free-tier limits

Groq's free tier allows **200,000 tokens per model per day** (rolling 24 h); one AI-player
decision costs ~1,200 tokens. To make that last, AI players rest while no human is connected
(`aicraft.idle_when_empty`), plans hold 4-10 actions, and villager small talk only happens
when a player is near the village. Avoid long test sessions right before a demo.

## Notes

* In minetest_game iron only exists very deep; the mod seeds iron 5-45 blocks under the village
  and registers a shallow iron layer for new terrain, so the AI players can reach steel tools.
* The resource keeper (`mods/aicraft/resources.lua`) checks a ring 30-78 blocks around the village
  at start-up and every 10 minutes: below 35 trees, 8 berry bushes or 250 iron ore it plants/seeds
  more (apple trees give wood and food). Disable with `aicraft.restock = false`.
* Skins are generated by `tools/gen_skins.py` from the default character (original designs).
