-- Shared helpers: node tests, inventory, item lookup, crafting.
local U = {}
aicraft.util = U

U.ANIM = {
	stand = {x = 0, y = 79},
	walk = {x = 168, y = 187},
	mine = {x = 189, y = 198},
	walk_mine = {x = 200, y = 219},
}

-- Survival hand (the creative mod makes the real hand dig everything).
U.HAND_CAPS = {
	full_punch_interval = 0.9,
	max_drop_level = 0,
	groupcaps = {
		crumbly = {times = {[2] = 3.00, [3] = 0.70}, uses = 0, maxlevel = 1},
		snappy = {times = {[3] = 0.40}, uses = 0, maxlevel = 1},
		oddly_breakable_by_hand = {times = {[1] = 3.50, [2] = 2.00, [3] = 0.70}, uses = 0},
	},
}

---------------------------------------------------------------------------
-- Node tests
---------------------------------------------------------------------------
local function def_at(pos)
	local n = minetest.get_node_or_nil(pos)
	if not n or n.name == "ignore" then return nil, n end
	return minetest.registered_nodes[n.name], n
end

-- Can a body occupy this node?
function U.passable(pos)
	local d = def_at(pos)
	return d ~= nil and not d.walkable and d.liquidtype == "none" and (d.damage_per_second or 0) <= 0
end

function U.solid(pos)
	local d = def_at(pos)
	return d ~= nil and d.walkable
end

function U.liquid(pos)
	local d = def_at(pos)
	return d ~= nil and d.liquidtype ~= "none"
end

-- Feet at pos, head at pos+1, ground below.
function U.standable(pos)
	return U.passable(pos) and U.passable({x = pos.x, y = pos.y + 1, z = pos.z})
		and U.solid({x = pos.x, y = pos.y - 1, z = pos.z})
end

function U.exposed(pos)
	for _, o in ipairs({{1,0,0},{-1,0,0},{0,1,0},{0,-1,0},{0,0,1},{0,0,-1}}) do
		local d = def_at({x = pos.x + o[1], y = pos.y + o[2], z = pos.z + o[3]})
		if d and not d.walkable then return true end
	end
	return false
end

-- Node position of an entity's feet (entity pos is at the bottom of its box).
function U.feet(obj)
	local p = obj:get_pos()
	return {x = math.floor(p.x + 0.5), y = math.floor(p.y + 0.6), z = math.floor(p.z + 0.5)}
end

function U.hdist(a, b)
	local dx, dz = a.x - b.x, a.z - b.z
	return math.sqrt(dx * dx + dz * dz)
end

function U.hash(p) return minetest.hash_node_position(p) end

-- Make sure map around pos is in memory (needed when no player is online).
function U.load_around(pos, r)
	r = r or 24
	minetest.load_area(vector.subtract(vector.round(pos), r), vector.add(vector.round(pos), r))
end

-- A random standable spot rmin..rmax away from center. Returns an ENTITY position.
function U.find_spawn_spot(center, rmin, rmax)
	local c = vector.round(center)
	for _ = 1, 40 do
		local a = math.random() * math.pi * 2
		local r = rmin + math.random() * (rmax - rmin)
		local x, z = math.floor(c.x + math.cos(a) * r + 0.5), math.floor(c.z + math.sin(a) * r + 0.5)
		for dy = 5, -8, -1 do
			local p = {x = x, y = c.y + dy, z = z}
			if U.standable(p) and not aicraft.village.inside_building(p) then
				return {x = p.x, y = p.y - 0.5, z = p.z}
			end
		end
	end
	return nil
end

-- Best spot to stand when working on node `target` (within arm's reach).
function U.stand_spot_for(target, from, reach)
	reach = reach or 4.2
	local best, bestd
	for dx = -3, 3 do
		for dz = -3, 3 do
			for dy = -4, 2 do
				local p = {x = target.x + dx, y = target.y + dy, z = target.z + dz}
				local eye = {x = p.x, y = p.y + 1.5, z = p.z}
				if vector.distance(eye, target) <= reach and U.standable(p) then
					local d = vector.distance(p, from) + math.abs(dy) * 0.3
					if not bestd or d < bestd then best, bestd = p, d end
				end
			end
		end
	end
	return best
end

---------------------------------------------------------------------------
-- Finding blocks
---------------------------------------------------------------------------
function U.find_nearest_node(pos, names, radius, blacklist, allow_hidden)
	local rp = vector.round(pos)
	local vr = math.min(radius, 12)
	local list = minetest.find_nodes_in_area(
		{x = rp.x - radius, y = rp.y - vr, z = rp.z - radius},
		{x = rp.x + radius, y = rp.y + vr, z = rp.z + radius}, names)
	local cands = {}
	for _, p in ipairs(list) do
		if not (blacklist and blacklist[U.hash(p)]) and not aicraft.village.protected(p) then
			cands[#cands + 1] = {p = p, d = vector.distance(rp, p) + math.abs(p.y - rp.y) * 0.5}
		end
	end
	table.sort(cands, function(a, b) return a.d < b.d end)
	for i = 1, math.min(#cands, 300) do
		if allow_hidden or U.exposed(cands[i].p) then return cands[i].p end
	end
	return nil
end

local SCAN = {
	"group:tree", "group:leaves", "default:stone", "default:cobble", "default:desert_stone",
	"default:stone_with_coal", "default:stone_with_iron", "default:stone_with_copper",
	"default:stone_with_tin", "default:stone_with_gold", "default:stone_with_mese",
	"default:stone_with_diamond", "default:sand", "default:desert_sand", "default:gravel",
	"default:clay", "default:water_source", "default:apple", "default:dirt_with_grass",
	"group:flora", "default:furnace", "default:chest", "farming:wheat_8", "default:cactus",
	"default:papyrus", "default:snowblock",
}

-- Summary of interesting blocks around pos: {name = {count=, dist=}}
function U.scan_nodes(pos, r)
	local rp = vector.round(pos)
	local found = minetest.find_nodes_in_area(
		{x = rp.x - r, y = rp.y - 10, z = rp.z - r},
		{x = rp.x + r, y = rp.y + 10, z = rp.z + r}, SCAN, true)
	local out = {}
	for name, list in pairs(found) do
		local count, best = 0, nil
		for _, p in ipairs(list) do
			if not aicraft.village.protected(p) then
				count = count + 1
				local d = vector.distance(rp, p)
				if not best or d < best then best = d end
			end
		end
		if count > 0 then out[name] = {count = count, dist = math.floor(best + 0.5)} end
	end
	return out
end

---------------------------------------------------------------------------
-- Items
---------------------------------------------------------------------------
local GROUP_DEFAULT = {
	wood = "default:wood", stick = "default:stick", stone = "default:cobble", tree = "default:tree",
	sand = "default:sand", wool = "wool:white", leaves = "default:leaves", coal = "default:coal_lump",
}

-- Accepts ids, aliases, "pick_wood", "Wooden Pickaxe", "wooden pickaxe"...
function U.resolve_item(name)
	if type(name) ~= "string" or name == "" then return nil end
	name = name:lower():gsub("^%s+", ""):gsub("%s+$", "")
	local alias = minetest.registered_aliases[name]
	if alias and minetest.registered_items[alias] then return alias end
	if rawget(minetest.registered_items, name) then return name end
	if not name:find(":") then
		for _, mod in ipairs({"default", "farming", "doors", "stairs", "wool", "beds", "bucket", "vessels"}) do
			local n = mod .. ":" .. name:gsub(" ", "_")
			if minetest.registered_items[n] then return n end
		end
	end
	local plain = name:gsub("^[%w_]+:", ""):gsub("_", " ")
	local partial
	for id, def in pairs(minetest.registered_items) do
		local desc = (def.description or ""):lower():gsub("\n.*", "")
		if desc == plain then return id end
		if not partial and desc ~= "" and desc:find(plain, 1, true) and not (def.groups or {}).not_in_creative_inventory then
			partial = id
		end
	end
	return partial
end

-- Node target for collecting: returns list usable by find_nodes_in_area.
function U.resolve_node_target(t)
	if type(t) ~= "string" then return nil end
	t = t:lower()
	if t:sub(1, 6) == "group:" then
		local g = t:sub(7)
		for _, def in pairs(minetest.registered_nodes) do
			if def.groups and (def.groups[g] or 0) > 0 then return {t} end
		end
		t = g  -- not a real group (e.g. "group:stone_with_coal"): try it as a name
	end
	local friendly = {
		wood = "group:tree", tree = "group:tree", trees = "group:tree", log = "group:tree", logs = "group:tree",
		leaves = "group:leaves", stone = "default:stone", cobble = "default:stone", cobblestone = "default:stone",
		["default:cobble"] = "default:stone", coal = "default:stone_with_coal", ["default:coal_lump"] = "default:stone_with_coal",
		iron = "default:stone_with_iron", ["default:iron_lump"] = "default:stone_with_iron",
		sand = "group:sand", dirt = "group:soil", flowers = "group:flower", apple = "default:apple",
		apples = "default:apple", food = "default:apple",
		blueberries = "default:blueberry_bush_leaves_with_berries", berries = "default:blueberry_bush_leaves_with_berries",
		blueberry = "default:blueberry_bush_leaves_with_berries",
		["default:blueberries"] = "default:blueberry_bush_leaves_with_berries",
		["default:wood"] = "group:tree",
	}
	if friendly[t] then return {friendly[t]} end
	local id = U.resolve_item(t)
	if id and minetest.get_item_group(id, "tree") > 0 then return {"group:tree"} end
	if id and minetest.get_item_group(id, "leaves") > 0 then return {"group:leaves"} end
	if id and minetest.registered_nodes[id] then return {id} end
	if id and friendly[id] then return {friendly[id]} end
	return nil
end

function U.matches(name, spec)
	if spec:sub(1, 6) == "group:" then
		for g in spec:sub(7):gmatch("[^,]+") do
			if minetest.get_item_group(name, g) == 0 then return false end
		end
		return true
	end
	return name == (minetest.registered_aliases[spec] or spec)
end

function U.count(inv, spec)
	local n = 0
	for _, s in ipairs(inv:get_list("main")) do
		if not s:is_empty() and U.matches(s:get_name(), spec) then n = n + s:get_count() end
	end
	return n
end

function U.take(inv, spec, n)
	local list = inv:get_list("main")
	for i, s in ipairs(list) do
		if n <= 0 then break end
		if not s:is_empty() and U.matches(s:get_name(), spec) then
			local t = s:take_item(n)
			n = n - t:get_count()
			list[i] = s
		end
	end
	inv:set_list("main", list)
	return n == 0
end

function U.give(inv, stack, drop_pos)
	local left = inv:add_item("main", stack)
	if not left:is_empty() and drop_pos then minetest.add_item(drop_pos, left) end
end

function U.inv_table(inv)
	local t = {}
	for _, s in ipairs(inv:get_list("main")) do
		if not s:is_empty() then t[s:get_name()] = (t[s:get_name()] or 0) + s:get_count() end
	end
	return t
end

function U.inv_summary(inv)
	local parts = {}
	for k, v in pairs(U.inv_table(inv)) do parts[#parts + 1] = k:gsub("^default:", "") .. " x" .. v end
	table.sort(parts)
	return #parts > 0 and table.concat(parts, ", ") or "empty"
end

-- Best tool in inv for these node groups. Returns index (or nil = hand), dig params.
function U.best_tool(inv, groups)
	local best_i, best_p
	for i, s in ipairs(inv:get_list("main")) do
		local def = not s:is_empty() and s:get_definition()
		if def and def.tool_capabilities then
			local p = minetest.get_dig_params(groups, def.tool_capabilities)
			if p.diggable and (not best_p or p.time < best_p.time) then best_i, best_p = i, p end
		end
	end
	local hand = minetest.get_dig_params(groups, U.HAND_CAPS)
	if hand.diggable and (not best_p or hand.time <= best_p.time) then return nil, hand end
	return best_i, best_p
end

function U.suggest_tool(groups)
	if (groups.cracky or 0) > 0 then
		if groups.cracky == 1 then return "a steel pickaxe (default:pick_steel)" end
		if groups.cracky == 2 then return "a stone pickaxe (default:pick_stone) or better" end
		return "a pickaxe (default:pick_wood or better)"
	end
	if (groups.choppy or 0) > 0 then return "an axe" end
	if (groups.crumbly or 0) > 0 then return "a shovel" end
	return "a better tool"
end

---------------------------------------------------------------------------
-- Crafting (with automatic intermediate crafting, e.g. planks and sticks)
---------------------------------------------------------------------------
local group_members = {}
local function craft_candidates(spec)
	if spec:sub(1, 6) ~= "group:" then return {spec} end
	local g = spec:sub(7)
	if not group_members[g] then
		local list = {}
		if GROUP_DEFAULT[g] then list[1] = GROUP_DEFAULT[g] end
		for name in pairs(minetest.registered_items) do
			if name ~= GROUP_DEFAULT[g] and U.matches(name, spec) then
				-- only "raw" members: a recipe that does not consume the same group
				-- (skips e.g. wooden slabs/stairs, which are made from planks)
				for _, r in ipairs(minetest.get_all_craft_recipes(name) or {}) do
					local circular = false
					for _, it in pairs(r.items or {}) do
						if it == spec or (it:sub(1, 6) ~= "group:" and it ~= "" and U.matches(it, spec)) then
							circular = true
						end
					end
					if r.method == "normal" and not circular then
						list[#list + 1] = name
						break
					end
				end
			end
		end
		group_members[g] = list
	end
	return group_members[g]
end

U._craft_candidates = craft_candidates

local function recipe_needs(r)
	local need = {}
	for _, spec in pairs(r.items) do
		if spec ~= "" then need[spec] = (need[spec] or 0) + 1 end
	end
	return need
end

function U.try_craft(inv, item, depth, visiting)
	depth = depth or 0
	visiting = visiting or {}
	local recipes = minetest.get_all_craft_recipes(item)
	if not recipes then return false, "there is no recipe for " .. item end
	visiting[item] = true
	local best_missing, best_short
	-- pass 1: recipes we can make right now; pass 2: allow crafting intermediates
	for pass = 1, 2 do
		for _, r in ipairs(recipes) do
			if r.method == "normal" and r.items and ItemStack(r.output):get_name() == item then
				local need = recipe_needs(r)
				if pass == 2 and depth < 3 then
					-- up to 3 rounds: crafting one ingredient can use up another
					for _ = 1, 3 do
						local short = false
						for spec, n in pairs(need) do
							if U.count(inv, spec) < n then
								for _, sub in ipairs(craft_candidates(spec)) do
									if not visiting[sub] then
										local guard = 0
										while U.count(inv, spec) < n and guard < 16 do
											guard = guard + 1
											if not U.try_craft(inv, sub, depth + 1, visiting) then break end
										end
									end
									if U.count(inv, spec) >= n then break end
								end
							end
							if U.count(inv, spec) < n then short = true end
						end
						if not short then break end
					end
				end
				local missing = {}
				for spec, n in pairs(need) do
					local have = U.count(inv, spec)
					if have < n then missing[#missing + 1] = spec .. " (have " .. have .. ", need " .. n .. ")" end
				end
				if #missing == 0 then
					for spec, n in pairs(need) do U.take(inv, spec, n) end
					U.give(inv, ItemStack(r.output))
					visiting[item] = nil
					return true
				end
				if pass == 2 then
					-- report the recipe that is closest to possible (fewest items short), so the
					-- planner hears "need a log" for planks rather than the 2-slabs recipe
					local text = table.concat(missing, ", ")
					local short = 0
					for spec, n in pairs(need) do short = short + math.max(0, n - U.count(inv, spec)) end
					-- prefer basic ingredients (logs) over recycled/rare ones (slabs, stairs, bush stems)
					if text:find("slab") or text:find("stair") or text:find("bush") then short = short + 0.5 end
					if not best_short or short < best_short then
						best_short, best_missing = short, text
					end
				end
			end
		end
	end
	visiting[item] = nil
	return false, "missing ingredients for " .. item .. ": " .. (best_missing or "no usable recipe")
end
