# AI Minecraft: what we built, tested and fixed

## The project

AI Minecraft is a [Minetest](https://www.minetest.net/) mod (Lua) plus a Python brain (FastAPI)
using free [Groq](https://groq.com/) models. Five villagers follow daily routines and chat in
character; three AI players (Aria, Bex, Cody), each on its own model, play by themselves using the
[Voyager](https://voyager.minedojo.org/) loop: observe, verify the last plan, save successes as
skills, critique failures, plan again. The model never writes code; it only combines safe Lua
actions.

## Setup and housekeeping

- Moved every game file (Windows client, cache, worlds) into one WSL folder and fixed paths broken
  by an old folder name, including both Python virtual environments.
- Renamed the project to **AI Minecraft** everywhere people see it, including the Windows launcher
  (`tools/windows/AI-Minecraft.bat`).

## Playtests

Live playtests, with the logs watched in real time, exposed: human requests overwritten by AI
teammates, no smelting near the village, chat claiming unfinished work, nearby trees all cut,
villagers ignoring names, misleading crafting errors, unreachable iron, wrong item names, orders
delivered twice, doors that couldn't be placed, and AI players unable to find their own builds.

## The one-hour autonomous run

On 28 November 2026 the AI players ran alone for an hour with no human online: 463 actions worked
and 203 failed (70%), 38 skills, 278 chat lines, 18 hand-offs, 13 structures, 30 iron smelted into
steel, zero crashes. Bex, who left the village, did best (78%, 25 skills). At 19:32 Cody's model hit
Groq's free daily limit. Read the blog post
[One Hour Alone](https://medium.com/@abhaysgoudnvr/one-hour-alone-what-three-ai-players-did-in-ai-minecraft-082370540926).

## What we fixed and added

- **Human requests first**: a teammate can't replace an unfinished human request; items handed
  over count as done, so nothing is delivered twice; AI players accept requests even without the item yet.
- **Truthful chat**: replies say what they *will* do and only claim what their inventory shows.
- **Smelting**: borrow any furnace within 16 blocks, including the village forge; `smelt glass`
  smelts sand.
- **Building and placing**: `build with steel` uses steel blocks, a wider search for free space, and doors can be placed.
- **Crafting**: errors name the easiest recipe, with hints for the right wood type.
- **Mining**: tunnel to hidden ore up to 8 blocks away.
- **Exploring**: search further in one direction when nothing is nearby.
- **Living world**: AI players replant saplings, and picking berries leaves bushes to regrow. A
  resource keeper (`resources.lua`, `/ai restock`) plants apple, pine and aspen trees and berry
  bushes and tops up iron every 10 minutes when they run low. It planted 35 trees on our world.
- **Villagers**: answer when named from anywhere, and a busy villager answers when free.
- **Memory**: AI players remember their builds ("Aria, show me your house").
- **Group chat**: "everyone", "guys", "all of you" and "team" reach all AI players.
- **Food**: the AI knows apples, blueberries and bread are food.

## Results after the fixes

In a test session: 82% of actions worked (up from 70%), 7 of 7 tree collections, all 5 villagers
answered by name, 3 requested items each delivered exactly once, and no errors.

## Testing and docs

`tools/run_tests.sh` runs the brain logic tests and 47 in-game checks on a separate world, with no
API calls. We rewrote the README for developers (how it works, setup, testing), added the logo, and
published the blog post.
