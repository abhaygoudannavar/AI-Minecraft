-- Offline tests: no AI calls. Run with tools/run_tests.sh
local U, V, B = aicraft.util, aicraft.village, aicraft.bots
local passed, failed = 0, 0
local function check(name, ok, detail)
	if ok then passed = passed + 1 else failed = failed + 1 end
	minetest.log("action", "[aicraft-test] " .. (ok and "PASS " or "FAIL ") .. name ..
		(detail and (" (" .. tostring(detail) .. ")") or ""))
end

local inv = minetest.create_detached_inventory("aicraft_unittest", {})
inv:set_size("main", 32)
local function with(items)
	inv:set_list("main", {})
	for _, it in ipairs(items) do inv:add_item("main", it) end
	return inv
end

local function crafting()
	for _, c in ipairs({
		{"wooden pickaxe from 1 log", {"default:tree"}, "default:pick_wood", true},
		{"wooden pickaxe from pine logs", {"default:pine_tree 2"}, "default:pick_wood", true},
		{"stone pickaxe (sticks auto-made)", {"default:cobble 3", "default:wood"}, "default:pick_stone", true},
		{"torches", {"default:coal_lump", "default:tree"}, "default:torch", true},
		{"furnace", {"default:cobble 8"}, "default:furnace", true},
		{"pickaxe from nothing fails", {}, "default:pick_wood", false},
	}) do
		local ok, msg = U.try_craft(with(c[2]), c[3])
		check("craft: " .. c[1], (ok == true) == c[4], msg or U.inv_summary(inv))
	end
	-- regression: making planks must never turn planks into slabs
	U.try_craft(with({"default:tree 4"}), "default:pick_wood")
	check("craft: no slabs created", U.count(inv, "group:slab") == 0, U.inv_summary(inv))
	-- bug fix: the error names the easiest recipe (a log), not the 2-slabs recipe
	local _, msg = U.try_craft(with({}), "default:wood")
	check("craft error points to logs, not slabs", msg and msg:find("tree") and not msg:find("slab"), msg)
end

local function fixes()
	local VL, A = aicraft.villagers, aicraft.actions
	for _, c in ipairs({{"hi old tom", "tom"}, {"Professor Elm how are you", "elm"}, {"hey milo", "milo"},
			{"greta?", "greta"}, {"captain rhea!", "rhea"}, {"hello there", nil}, {"the professor is old", nil}}) do
		check("villager named in '" .. c[1] .. "'", VL.named_in(c[1]) == c[2], VL.named_in(c[1]))
	end
	local p = A.resolve_target("(608,9,21)")
	check("goto accepts (x,y,z)", p and p.x == 608 and p.y == 9 and p.z == 21)
	-- builds are remembered per AI player: "my hut", "stone hut", "Bex's tower"
	local aria, bex = B.list.Aria, B.list.Bex
	A.remember_build(aria, "hut", {x = 700, y = 10, z = 50})
	A.remember_build(bex, "tower", {x = 710, y = 11, z = 60})
	local h = A.find_build(aria, "my hut")
	check("goto 'my hut' finds own hut", h and h.x == 700, h and minetest.pos_to_string(h))
	h = A.find_build(aria, "stone house")
	check("goto 'stone house' finds the hut", h and h.x == 700)
	h = A.find_build(aria, "Bex's tower")
	check("goto \"Bex's tower\" finds Bex's build", h and h.x == 710)
	check("unrelated text is not a build", A.find_build(aria, "the river") == nil)
	check("doors are placeable items", minetest.registered_nodes[U.resolve_item("door_wood") .. "_a"] ~= nil,
		U.resolve_item("door_wood"))
	-- replanting: find a grass spot away from the village and fell a fake trunk there
	if V.center then
		local spot = minetest.find_node_near({x = V.center.x + 45, y = V.center.y, z = V.center.z}, 12,
			{"default:dirt_with_grass"})
		if spot then
			local tp = {x = spot.x, y = spot.y + 1, z = spot.z}
			minetest.set_node(tp, {name = "air"})
			check("felled tree is replanted", A.replant(tp, "default:tree") and
				minetest.get_node(tp).name == "default:sapling", minetest.get_node(tp).name)
		end
	end
end

local function names()
	for _, c in ipairs({{"wooden pickaxe", "default:pick_wood"}, {"pick_stone", "default:pick_stone"},
			{"Furnace", "default:furnace"}, {"torch", "default:torch"}, {"steel_ingot", "default:steel_ingot"}}) do
		check("item name '" .. c[1] .. "'", U.resolve_item(c[1]) == c[2], U.resolve_item(c[1]))
	end
	for _, c in ipairs({{"tree", "group:tree"}, {"default:tree", "group:tree"}, {"iron", "default:stone_with_iron"},
			{"group:stone_with_coal", "default:stone_with_coal"}, {"cobble", "default:stone"}}) do
		local r = U.resolve_node_target(c[1])
		check("block target '" .. c[1] .. "'", r and r[1] == c[2], r and r[1])
	end
end

local function tools()
	local stone = minetest.registered_nodes["default:stone"].groups
	local _, p = U.best_tool(with({"default:pick_stone 1 52416"}), stone)
	check("worn stone pickaxe digs stone", p ~= nil)
	_, p = U.best_tool(with({}), stone)
	check("bare hand cannot dig stone", p == nil)
	_, p = U.best_tool(with({}), minetest.registered_nodes["default:dirt"].groups)
	check("bare hand digs dirt", p ~= nil)
end

local function world()
	check("village built", V.ready and V.center ~= nil, V.center and minetest.pos_to_string(V.center))
	if not V.center then return end
	check("village centre protected", V.protected(V.center))
	check("spawn point is standable", U.standable(V.spawn_pos()), minetest.pos_to_string(V.spawn_pos()))
	local alive = 0
	for _, o in pairs(aicraft.villagers.objs) do if o:get_pos() then alive = alive + 1 end end
	check("5 villagers alive", alive == 5, alive)
	local working = 0
	for _, d in ipairs(aicraft.villagers.DEFS) do if aicraft.villagers.activity(d.id) then working = working + 1 end end
	check("villagers have a job/activity", working >= 4, working)
	local bots = 0
	for _, b in pairs(B.list) do if B.alive(b) then bots = bots + 1 end end
	check("3 AI players spawned", bots == 3, bots)
	check("iron seeded under the village", aicraft.storage:get_int("iron_seeded") == 1)
	local _, cnt = minetest.find_nodes_in_area(vector.subtract(V.center, {x = 20, y = 35, z = 20}),
		vector.add(V.center, {x = 20, y = -10, z = 20}), {"default:stone_with_iron"})
	check("iron reachable below the village", (cnt["default:stone_with_iron"] or 0) > 50, cnt["default:stone_with_iron"])
end

minetest.after(1, function() crafting(); names(); tools() end)
minetest.after(25, function()
	world()
	fixes()
	local r = U.resolve_node_target("blueberries")
	check("block target 'blueberries'", r and r[1] == "default:blueberry_bush_leaves_with_berries", r and r[1])
	-- resource keeper: after a restock the ring around the village has enough trees, bushes and iron
	local finished = false
	local function finish()
		if finished then return end
		finished = true
		minetest.log("action", string.format("[aicraft-test] RESULT %d passed, %d failed", passed, failed))
		minetest.request_shutdown("tests done")
	end
	aicraft.resources.restock(false, function(report)
		local s = aicraft.resources.stats or {}
		local RS = aicraft.resources
		check("restock: enough trees", (s.trees or 0) >= RS.MIN_TREES, report)
		check("restock: berry bushes", (s.bushes or 0) >= RS.MIN_BUSHES, s.bushes)
		check("restock: iron", (s.iron or 0) >= RS.MIN_IRON, s.iron)
		finish()
	end)
	minetest.after(50, function()
		if not finished then check("restock finished in time", false) finish() end
	end)
end)
