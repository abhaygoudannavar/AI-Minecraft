<p align="center">
  <img src="assets/logo.gif" alt="AI Minecraft logo" width="220">
</p>

<h1 align="center">AI Minecraft</h1>

<p align="center">
A blocky world that lives on its own: talking villagers with daily routines and three
autonomous AI players that gather, craft, mine, build, learn skills and help each other,
powered by large language models on the free Groq API.
</p>

---

## What it is

AI Minecraft is a mod for [Minetest](https://www.minetest.net/) (an open-source voxel game engine,
played here with the Minecraft-like *minetest_game*) plus a small Python service, the **brain**,
that does the thinking. When the server starts, the mod builds a small village and brings two
kinds of AI characters to life:

* **Villagers**: Old Tom the farmer, Greta the blacksmith, Professor Elm the librarian,
  Captain Rhea the guard and Milo the baker. They follow daily routines (farming, smithing,
  reading, baking, patrolling), take breaks at the well, chat with each other, and answer players
  in character, knowing what everyone in the village is doing.
* **AI players**: Aria, Bex and Cody, each driven by a different language model. They play like
  people do: choose their own goals, gather wood and stone, craft tools, mine iron, smelt steel,
  build huts and towers, learn reusable skills from what worked, take requests from human players
  ("Cody, bring me an apple") and ask each other for help.

A human can join, walk around, talk to everyone and give orders, or just watch the world run.

## How to play

The AI runs on our server, so there's nothing else to install, and the game is free.

**Windows: everything included**

1. **Get a free key** on the [Living Pixels website](https://display-nine-orcin.vercel.app/#play) ("Get my free key").
   It looks like `lp_x8Kq...`. Keep it: it's shown only once.
2. **Download [AI-Minecraft-Windows.zip](https://65-20-76-10.sslip.io/downloads/AI-Minecraft-Windows.zip)** (21 MB) and unzip it anywhere,
   for example on your Desktop.
3. **Double-click `Play AI Minecraft`.** The game opens straight into the AI village world.
4. **Paste your key** in the window that asks for it. It's remembered; type `/aikey` to change it.
5. **Play.** Press `T` and type `Cody, follow me` or `hi Old Tom`. Type `/village` to go to the village.
   All the commands are in [Play](#4-play).

**Mac or Linux: add the mod to Luanti**

1. Install [Luanti](https://www.luanti.org/downloads/) 5.x (formerly Minetest) and, in its *Content* tab,
   install **Minetest Game**.
2. Download [AI-Minecraft-mod.zip](https://65-20-76-10.sslip.io/downloads/AI-Minecraft-mod.zip) and unzip the `aicraft` folder into Luanti's `mods` folder.
3. In *Settings*, turn on *Show advanced settings*, search for `http_mods` and enter `aicraft`.
4. Create a world with Minetest Game, click *Select Mods*, enable `aicraft` and play.
   Paste your key in the window that opens.

One key gives 200 AI replies a day and also works in [aiVC](https://github.com/abhaygoudannavar/aiVC-engine).
If the AI players stand still, type `/aikey` and check your key.

## The one-hour test

We left the three AI players alone on a server for one hour, with no human connected, and
recorded everything: 463 actions, 38 skills learned, huts and towers built, 30 iron smelted into
steel, and teamwork nobody asked for. Read what happened in the blog post
**[One Hour Alone: What Three AI Players Did in AI Minecraft](https://medium.com/@abhaysgoudnvr/one-hour-alone-what-three-ai-players-did-in-ai-minecraft-082370540926)**.

## How it works

```
 ┌──────────────────── Minetest server ────────────────────┐        ┌──────────── brain (Python) ────────────┐
 │  mod "aicraft"                                          │  HTTP  │  FastAPI on :8100                      │
 │   village.lua    builds the village, protects it        │ ─────► │   villagers.py  in-character replies   │
 │   villagers.lua  routines, small talk, chat             │        │   agent.py      Voyager-style loop     │
 │   bots.lua       AI player bodies, observe/act loop     │ ◄───── │   llm.py        Groq client + pacing   │
 │   actions.lua    the safe action set                    │  JSON  │   knowledge.py  characters, game facts │
 │   resources.lua  keeps trees/food/iron available        │        │   dashboard     live view of the minds │
 └─────────────────────────────────────────────────────────┘        └────────────────┬───────────────────────┘
                                                                                     │
                                                                              Groq API (LLMs)
```

### The AI players: a Voyager-style loop

The AI players follow the idea of [Voyager](https://voyager.minedojo.org/) (Wang et al., 2023),
adapted for safety and a free API budget:

```
mod observes the world ─► brain /agent/step ─► plan (JSON actions) ─► mod executes them
        ▲                  1. verify the last plan against the inventory (self-verification)
        │                  2. success → save it as a skill · failure → critique, retry ≤ 3
        └── results ◄───── 3. curriculum picks the next task, the planner writes the actions
```

1. **Observe**: the mod sends position, inventory, nearby blocks, nearby people and recent chat.
2. **Verify**: the brain checks whether the previous plan reached its goal (items in the inventory,
   items handed over, or every action succeeded).
3. **Learn**: a successful plan is stored as a named skill and offered again in similar situations;
   a failed one is retried with a critique of what went wrong (up to 3 attempts).
4. **Plan**: one LLM call chooses the next task (or continues a request from a player) and writes
   4-10 actions.
5. **Act**: the mod executes the actions one by one, like a player would, and reports the results.

Unlike Voyager, **the model never writes code**. It can only combine a fixed set of safe actions
implemented in Lua (`collect`, `craft`, `smelt`, `place`, `build`, `goto`, `explore`, `follow`,
`give`, `say`, `wait`, `skill`), which follow normal survival rules: tools are needed to dig
stone, they wear out, furnaces need fuel, and the village centre is protected.

### Making them behave like good players

* **Requests from humans come first.** An AI teammate's request never replaces an unfinished
  request from a human. Items handed over count as done, so nothing is delivered twice.
* **Truthful chat.** AI players say what they *will* do and only claim what their inventory and
  task history show.
* **Forgiving actions.** "smelt glass" smelts sand, "build with steel" uses steel blocks, crafting
  errors name the easiest recipe, hidden ore is reached by tunnelling, doors can be placed, and any
  nearby furnace (including the village forge) can be borrowed.
* **Memory.** Each AI player remembers what it built and where, so "show me your house" works.

### A world that doesn't run out

AI players are very efficient lumberjacks and miners. To keep the world playable:

* they replant a sapling for every tree they fell, and picking berries leaves the bush to regrow;
* a **resource keeper** checks a ring 30-78 blocks around the village at start-up and every
  10 minutes. Below 35 trees, 8 berry bushes or 250 iron ore it plants apple trees (wood and food),
  pine and aspen trees and blueberry bushes, and tops up iron underground (`/ai restock` forces it).

### Running on a free API tier

Each AI player uses a different free Groq model, so they have separate rate limits. The brain
paces requests per model, keeps prompts compact, lets AI players rest while nobody is online, and
only runs villager small talk when a human is near the village.

## Project structure

```
AI-Minecraft/
├── ai_brain/                Python brain (FastAPI)
│   ├── main.py              HTTP endpoints + dashboard
│   ├── agent.py             Voyager loop: verification, skills, planning, chat and orders
│   ├── villagers.py         villager personalities and replies
│   ├── llm.py               Groq client, JSON mode, per-model pacing and retries
│   ├── knowledge.py         AI player personas, game facts, action guide
│   ├── dashboard.html       live view at http://localhost:8100
│   ├── test_agent.py        offline tests of the brain logic
│   ├── requirements.txt
│   └── .env.example         GROQ_API_KEY goes here (copy to .env)
├── mods/aicraft/            Minetest mod (Lua)
│   ├── init.lua             settings, HTTP helper, loads the modules
│   ├── village.lua          finds a flat spot, builds and protects the village, seeds iron
│   ├── villagers.lua        villager entities, routines, small talk, talking
│   ├── bots.lua             AI player entities and the observe/think/act loop
│   ├── actions.lua          the safe action set
│   ├── util.lua             item/block lookup, crafting solver, inventory helpers
│   ├── chat.lua             chat routing and /ai commands
│   ├── resources.lua        the resource keeper
│   ├── tests/               in-game unit tests and a live AI scenario
│   └── textures/            generated skins
├── tools/
│   ├── make_demo_world.sh   creates the "ai_demo" world (fixed seed)
│   ├── run_tests.sh         runs all tests on a separate "ai_test" world
│   ├── gen_skins.py, png.py skin generator (no dependencies)
│   └── windows/AI-Minecraft.bat   Windows client launcher for WSL users
├── assets/logo.gif
├── minetest.conf.example    settings the mod needs
├── play_demo.sh             brain + singleplayer game window
└── start_ai_server.sh       brain + dedicated server (others can join)
```

## Run it on your own machine

Only needed if you want to change the code or run the AI yourself: players can use the
[downloads above](#how-to-play).

Tested on Ubuntu 24.04 (also inside WSL2 on Windows) with Minetest 5.6 and Python 3.12.

### 1. Requirements

* **Minetest 5.6+** and **minetest_game**
  ```bash
  sudo apt install minetest
  # if minetest_game is not included with your package:
  git clone --depth 1 https://github.com/minetest/minetest_game ~/.minetest/games/minetest_game
  ```
* **Python 3.10+** with `venv` (`sudo apt install python3-venv`)
* A free **Groq API key**: https://console.groq.com/keys

### 2. Install

```bash
git clone https://github.com/abhaygoudannavar/AI-Minecraft.git ~/AI-Minecraft
cd ~/AI-Minecraft

# Let Minetest find the mod
mkdir -p ~/.minetest/mods
ln -s "$PWD/mods/aicraft" ~/.minetest/mods/aicraft

# The brain
cd ai_brain
python3 -m venv venv && venv/bin/pip install -r requirements.txt
cp .env.example .env          # then edit .env and set GROQ_API_KEY=...
cd ..

# Minetest settings: allow the mod to make HTTP requests to the brain
cat minetest.conf.example >> ~/.minetest/minetest.conf   # then set "name = YourName" in that file

# Create the world (fixed seed, creative mode, mod enabled)
tools/make_demo_world.sh
```

### 3. Run

```bash
./play_demo.sh            # starts the brain and opens the game in the village
```

or, to let other people join over the network:

```bash
./start_ai_server.sh      # brain + dedicated server on port 30000
# players connect from any Minetest client to <this machine's IP>:30000
```

Open **http://localhost:8100** to watch the AI players' tasks, plans, reasoning and skills live.

Stop everything (no more API usage):

```bash
pkill -x minetest; pkill -x uvicorn
```

**Windows + WSL:** the game window inside WSL can have a distorted mouse. Use the native Windows
Minetest 5.6.1 client instead: put `tools/windows/AI-Minecraft.bat` in its folder (next to `bin\`),
set `PROJECT` in the file to where you cloned the repository inside WSL, and run it. It starts the
server in WSL and connects the Windows client to it.

### 4. Play

Press `T` to chat.

| What | How |
|---|---|
| Talk to a villager | Say their name (`hi Old Tom`, `Greta, what do you make?`), right-click them, or chat near one |
| Talk to / give an order to an AI player | Say its name: `Cody, bring me an apple`, `Aria follow me`, `Bex build a tower` |
| Talk to all AI players | `everyone`, `guys`, `all of you`, `team`: `hey everyone, get me a dirt block` |
| Ask to see what they built | `Aria, show me your house` |
| See an AI player's mind and inventory | Right-click it |
| AI player status | `/ai` |
| Bring the AI players to you | `/ai summon` |
| Give a task directly | `/ai goal Bex mine some iron` |
| Pause / resume the AI players | `/ai pause`, `/ai resume` |
| Back to the village | `/village` |
| Replant trees and berry bushes, top up iron | `/ai restock` |

## Testing

```bash
tools/run_tests.sh              # offline, ~40 s, no API calls
tools/run_tests.sh --scenario   # live scenario with real AI calls, ~5 min (uses API quota)
```

The offline run has two parts:

* **Brain logic** (`ai_brain/test_agent.py`): plan sanitising, self-verification, skills, order
  priority (a teammate can't override a human), handed-over items, build memory.
* **In-game unit tests** (`mods/aicraft/tests/unit.lua`) on a headless server with a fresh
  `ai_test` world: the crafting solver and its error messages, item/block name lookup, tool rules,
  the village and its protection, villagers and AI players spawning, villager name matching,
  `goto` targets and remembered builds, doors, replanting, and the resource keeper.

Tests never touch the `ai_demo` world or the main brain's memory (they use port 8101).

## Configuration

`~/.minetest/minetest.conf`:

| Setting | Default | Meaning |
|---|---|---|
| `secure.http_mods = aicraft` | required | lets the mod call the brain |
| `aicraft.brain_url` | `http://127.0.0.1:8100` | where the brain runs |
| `aicraft.idle_when_empty` | `true` | AI players rest (no API calls) while no human is online |
| `aicraft.always_day` | `true` | keeps it daytime |
| `aicraft.leash` | `64` | AI players stay within this distance of human players |
| `aicraft.restock` | `true` | run the resource keeper |

`ai_brain/.env`: `GROQ_API_KEY` (required), `VILLAGER_MODEL` (default `openai/gpt-oss-120b`),
`LLM_MIN_GAP` (seconds between calls per model). AI player models are set in `ai_brain/knowledge.py`.

## Limits and notes

* Groq's free tier allows about **200,000 tokens per model per day** (rolling 24 h); one AI-player
  decision costs ~1,200 tokens, so roughly an hour of continuous autonomous play per model per day.
* In minetest_game iron only exists very deep; the mod seeds iron 5-45 blocks under the village
  and adds a shallow iron layer to newly generated terrain, so steel tools are reachable.
* AI player skins are generated by `tools/gen_skins.py` from the default character.

## Credits

* [Voyager: An Open-Ended Embodied Agent with Large Language Models](https://voyager.minedojo.org/)
  (Wang et al., 2023), the idea behind the AI players' curriculum, skill library and self-verification.
* [Minetest](https://www.minetest.net/) and [minetest_game](https://github.com/minetest/minetest_game).
* Language models served by [Groq](https://groq.com/).
