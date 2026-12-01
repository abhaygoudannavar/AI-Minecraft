-- Resource keeper: keeps the land around the village playable for the AI players.
-- They chop every tree near the village and mine the seeded iron, after which most of
-- their tasks fail. Every few minutes this counts what is left in a ring around the
-- village (outside the protected centre) and, when it runs low, plants apple trees
-- (food + wood), pine/aspen trees, blueberry bushes (food) and tops up the iron.
local RS = {}
aicraft.resources = RS
local V = aicraft.village

RS.INNER = V.R + 8        -- ring where resources live: just outside the protected centre...
RS.OUTER = V.R + 56       -- ...to roughly what the AI players can reach by exploring
RS.MIN_TREES = 35         -- below this many standing trees in the ring, plant more
RS.MIN_BUSHES = 8         -- berry bushes (food)
RS.MIN_IRON = 250         -- ore blocks under the village
RS.CHECK_EVERY = 600      -- seconds
RS.stats = nil            -- last count, for /ai restock and the tests

local function box(c, dy1, dy2)
	return {x = c.x - RS.OUTER, y = c.y + dy1, z = c.z - RS.OUTER},
		{x = c.x + RS.OUTER, y = c.y + dy2, z = c.z + RS.OUTER}
end

local function in_ring(c, p)
	local d = math.sqrt((p.x - c.x) ^ 2 + (p.z - c.z) ^ 2)
	return d >= RS.INNER and d <= RS.OUTER
end

-- Count trees (a trunk block standing on soil = one tree), berry bushes and iron.
function RS.count()
	local c = V.center
	local p1, p2 = box(c, -12, 30)
	local trees, bushes = 0, 0
	for _, p in ipairs(minetest.find_nodes_in_area(p1, p2, {"group:tree"})) do
		local below = minetest.get_node({x = p.x, y = p.y - 1, z = p.z}).name
		if in_ring(c, p) and minetest.get_item_group(below, "soil") > 0 then trees = trees + 1 end
	end
	for _, p in ipairs(minetest.find_nodes_in_area(p1, p2,
			{"default:blueberry_bush_leaves_with_berries", "default:blueberry_bush_leaves"})) do
		if in_ring(c, p) then bushes = bushes + 1 end
	end
	bushes = math.floor(bushes / 3)   -- a bush is a few leaf blocks
	local _, iron = minetest.find_nodes_in_area({x = c.x - 64, y = c.y - 45, z = c.z - 64},
		{x = c.x + 64, y = c.y - 5, z = c.z + 64}, {"default:stone_with_iron"})
	return {trees = trees, bushes = bushes, iron = iron["default:stone_with_iron"] or 0}
end

-- A grassy spot in the ring with open sky above, away from other trees and buildings.
local function find_spot(c, clearance)
	for _ = 1, 40 do
		local a = math.random() * math.pi * 2
		local r = RS.INNER + 2 + math.random() * (RS.OUTER - RS.INNER - 4)
		local x, z = math.floor(c.x + math.cos(a) * r + 0.5), math.floor(c.z + math.sin(a) * r + 0.5)
		for y = c.y + 25, c.y - 12, -1 do
			local name = minetest.get_node({x = x, y = y, z = z}).name
			if name == "ignore" then break end
			local def = minetest.registered_nodes[name]
			if def and def.walkable then
				local ground = {x = x, y = y, z = z}
				local pos = {x = x, y = y + 1, z = z}
				if minetest.get_item_group(name, "soil") > 0 and not V.protected(pos)
						and not V.inside_building(pos)
						and not minetest.find_node_near(pos, clearance, {"group:tree", "group:wood", "default:cobble"}) then
					local open = true
					for dy = 0, 6 do
						local n = minetest.get_node({x = x, y = pos.y + dy, z = z}).name
						if n ~= "air" and minetest.get_item_group(n, "flora") == 0 and n ~= "default:grass_1" then
							open = false break
						end
					end
					if open then
						if minetest.get_item_group(minetest.get_node(pos).name, "flora") > 0 then
							minetest.remove_node(pos)
						end
						if name == "default:dirt_with_dry_grass" or name == "default:dry_dirt_with_dry_grass" then
							minetest.set_node(ground, {name = "default:dirt_with_grass"})
						end
						return pos
					end
				end
				break   -- surface found but unsuitable: try another spot
			end
		end
	end
end

local TREES = {
	{w = 6, grow = function(p) default.grow_new_apple_tree(p) end},   -- wood + apples (food)
	{w = 2, grow = function(p) default.grow_new_pine_tree(p) end},
	{w = 2, grow = function(p) default.grow_new_aspen_tree(p) end},
}
local function random_tree()
	local total = 0
	for _, t in ipairs(TREES) do total = total + t.w end
	local r = math.random() * total
	for _, t in ipairs(TREES) do
		r = r - t.w
		if r <= 0 then return t end
	end
	return TREES[1]
end

-- Plant what is missing. `force`: top everything up to the minimum even if not low.
-- `done(report)` is called when finished (the area is loaded first).
function RS.restock(force, done)
	if not V.ready or not V.center then
		if done then done("village not ready yet") end
		return
	end
	local c = V.center
	local p1, p2 = box(c, -45, 30)
	minetest.emerge_area(p1, p2, function(_, _, remaining)
		if remaining > 0 then return end
		local before = RS.count()
		local trees, bushes = 0, 0
		local want_trees = math.max(0, RS.MIN_TREES - before.trees)
		local want_bushes = math.max(0, RS.MIN_BUSHES - before.bushes)
		if force then
			want_trees = math.max(want_trees, 10)
			want_bushes = math.max(want_bushes, 3)
		end
		for _ = 1, want_trees do
			local p = find_spot(c, 3)
			if p then random_tree().grow(p); trees = trees + 1 end
		end
		for _ = 1, want_bushes do
			local p = find_spot(c, 2)
			if p then default.grow_blueberry_bush(p); bushes = bushes + 1 end
		end
		local function finish(iron_added)
			RS.stats = RS.count()
			local report = string.format("planted %d trees and %d berry bushes, added %d iron ore " ..
				"(now %d trees, %d bushes, %d iron)", trees, bushes, iron_added,
				RS.stats.trees, RS.stats.bushes, RS.stats.iron)
			minetest.log("action", "[aicraft] resources: " .. report)
			if done then done(report) end
		end
		if before.iron < RS.MIN_IRON or force then
			V.seed_iron(true, finish)
		else
			finish(0)
		end
	end)
end

-- Automatic: shortly after start-up, then every CHECK_EVERY seconds.
local function loop()
	if V.ready then
		RS.restock(false)
		minetest.after(RS.CHECK_EVERY, loop)
	else
		minetest.after(5, loop)
	end
end
if minetest.settings:get_bool("aicraft.restock", true) then
	minetest.after(8, loop)
end
