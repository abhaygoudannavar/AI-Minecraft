"""Static Minetest knowledge and character definitions for the brain."""

# --------------------------------------------------------------------------
# AI players. Each one runs on a different free Groq model.
# --------------------------------------------------------------------------
AGENTS = {
    "Aria": {
        "model": "openai/gpt-oss-120b",
        "persona": ("You are Aria, an ambitious, organised builder. You love planning projects, "
                    "upgrading tools step by step and eventually building houses. You speak "
                    "confidently and a little competitively."),
    },
    "Bex": {
        "model": "qwen/qwen3.8-27b",
        "persona": ("You are Bex, a curious explorer and miner. You love finding ores, digging "
                    "into stone and discovering new materials. You are witty and enthusiastic."),
    },
    "Cody": {
        "model": "openai/gpt-oss-20b",
        "persona": ("You are Cody, a friendly, helpful gatherer. You like collecting resources, "
                    "making useful items like torches and chests, and helping human players. "
                    "You are warm and chatty."),
    },
}
DEFAULT_AGENT = {"model": "openai/gpt-oss-20b",
                 "persona": "You are a friendly Minetest player."}

# --------------------------------------------------------------------------
# What the planner needs to know about minetest_game.
# --------------------------------------------------------------------------
GAME_GUIDE = """MINETEST FACTS (item ids: "default:" prefix may be omitted, e.g. pick_wood):
- No crafting table needed. Hand digs trees (slow), dirt, sand, gravel, leaves. Stone needs a pickaxe, drops cobble.
- tree -> wood x4 -> stick x4. pick_wood = 3 wood + 2 stick. pick_stone = 3 cobble + 2 stick (mines iron).
  pick_steel = 3 steel_ingot + 2 stick. furnace = 8 cobble. chest = 8 wood. torch x4 = coal_lump + stick.
  axe_/shovel_/sword_ wood|stone|steel, ladder_wood, fence_wood, sign_wall_wood, doors:door_wood. craft makes planks/sticks itself.
- Ores: stone_with_coal -> coal_lump; stone_with_iron -> iron_lump (stone pick, below y=5; collect digs down for you).
- Smelt (furnace + fuel): iron_lump -> steel_ingot, sand -> glass, cobble -> stone. smelt takes the INPUT
  (smelt cobble to get stone); stone and steel_ingot can't be smelted again.
- Build materials must be blocks: cobble, stone, wood, steelblock... (not steel_ingot).
- Planks match their log: acacia_tree -> acacia_wood (fence_acacia_wood), pine_tree -> pine_wood (fence_pine_wood).
- place doors:door_wood puts a door down (craft it from 6 wood).
- Tools wear out; spare pickaxes are crafted automatically if you carry cobble+sticks.
- FOOD (what to give a hungry player): apple (collect "apple" from apple trees), blueberries
  (collect "blueberries" from berry bushes), bread (farming:bread). Leaves, saplings and wood are NOT food.
- No hostile mobs, no hunger. The village centre is protected: gather/build 30+ blocks away."""

ACTIONS_GUIDE = """ACTIONS, run in order, each like {"type":"collect","target":"tree","count":4}:
collect {target, count}: dig nearest blocks (tree, stone, stone_with_iron, sand, group:leaves...)
craft {item, count} | smelt {item, count} | place {item}
build {structure: pillar|platform|wall|tower|hut, material}  (needs 4|9|15|32|71 blocks)
goto {target: "village" | "player:NAME" | "bot:NAME" | "my hut" | "Bex's tower" | "(608,9,21)"} | explore {distance}
  (to show someone your build: goto "my hut" (or its coordinates from "Your builds"); they follow you)
follow {player, seconds} | give {player: human or AI name, item, count} | say {text} | wait {seconds}
skill {name}: reuse a skill from your library"""
