-- The fixed set of safe actions an AI player can perform. Each action runs
-- inside a coroutine: coroutine.yield() waits one server step and returns dtime.
-- Every action returns ok (bool), message (string) - fed back to the LLM.
local A = {}
aicraft.actions = A
local U = aicraft.util
local V = aicraft.village
local Y = coroutine.yield

local function clamp(n, lo, hi)
	n = tonumber(n) or lo
	return math.max(lo, math.min(hi, math.floor(n)))
end

function A.set_anim(bot, name)
	if bot.anim ~= name and bot.obj:get_pos() then
		bot.anim = name
		bot.obj:set_animation(U.ANIM[name], name == "mine" and 40 or 30, 0, true)
	end
end

function A.stop(bot)
	local v = bot.obj:get_velocity()
	if v then bot.obj:set_velocity({x = 0, y = v.y, z = 0}) end
	A.set_anim(bot, "stand")
end

function A.face(bot, p)
	local pos = bot.obj:get_pos()
	if pos and p then
		bot.obj:set_yaw(minetest.dir_to_yaw({x = p.x - pos.x, y = 0, z = p.z - pos.z}))
	end
end

function A.sleep(bot, secs)
	local t = 0
	while t < secs do t = t + Y() end
end

local function puff(pos)
	minetest.add_particlespawner({
		amount = 20, time = 0.3,
		minpos = vector.subtract(pos, 0.4), maxpos = vector.add(pos, {x = 0.4, y = 1.8, z = 0.4}),
		minvel = {x = -1, y = 0.5, z = -1}, maxvel = {x = 1, y = 2, z = 1},
		minexptime = 0.5, maxexptime = 1, minsize = 2, maxsize = 4,
		texture = "default_item_smoke.png",
	})
end
A.puff = puff

---------------------------------------------------------------------------
-- Movement
---------------------------------------------------------------------------
-- goal: node position where the feet should end up (or any position).
function A.walk_to(bot, goal, reach, timeout)
	reach = reach or 1.2
	local obj = bot.obj
	local start = obj:get_pos()
	-- generous for the distance, but never stuck for long on one target
	local by_dist = start and (6 + vector.distance(start, goal) * 0.6) or 45
	timeout = math.min(timeout or 45, by_dist)
	local t, path, pi, check_t, last_pos, stuck = 0, nil, 1, 0, nil, 0
	local function repath()
		path = minetest.find_path(U.feet(obj), vector.round(goal), 48, 1, 4, "A*_noprefetch")
		pi = 2
	end
	repath()
	while true do
		local dt = Y()
		t = t + dt
		local pos = obj:get_pos()
		if not pos then return false, "my body despawned" end
		local fp = {x = pos.x, y = pos.y + 0.5, z = pos.z}
		if vector.distance(fp, goal) <= reach then
			A.stop(bot)
			return true, "arrived"
		end
		if t > timeout then
			A.stop(bot)
			return false, "could not reach the target in time"
		end
		local wp = goal
		if path then
			while path[pi] and U.hdist(pos, path[pi]) < 0.45 and math.abs(fp.y - path[pi].y) < 1.1 do
				pi = pi + 1
			end
			wp = path[pi] or goal
		end
		local dx, dz = wp.x - pos.x, wp.z - pos.z
		local len = math.sqrt(dx * dx + dz * dz)
		local le = obj:get_luaentity() or {}
		local v = obj:get_velocity()
		local speed = 4
		local vx, vz = 0, 0
		if len > 0.05 then
			local s = len < 0.6 and speed * math.max(len, 0.3) or speed
			vx, vz = dx / len * s, dz / len * s
			obj:set_yaw(minetest.dir_to_yaw({x = dx, y = 0, z = dz}))
		end
		local vy = v.y
		local want_up = (wp.y - fp.y > 0.5) or le._blocked
		if want_up and le._ground then vy = 6.5 end
		if U.liquid(vector.round(fp)) then vy = math.max(vy, 3) end
		obj:set_velocity({x = vx, y = vy, z = vz})
		A.set_anim(bot, "walk")

		check_t = check_t + dt
		if check_t >= 1.5 then
			if last_pos and vector.distance(pos, last_pos) < 0.5 then
				stuck = stuck + 1
				repath()
				if stuck >= 3 then
					-- last resort so a demo never stalls: hop to a free spot near the goal
					local spot = U.standable(vector.round(goal)) and vector.round(goal)
						or U.stand_spot_for(vector.round(goal), fp, 3)
					if spot then
						puff(pos)
						obj:set_pos({x = spot.x, y = spot.y - 0.5, z = spot.z})
						puff(spot)
					end
					stuck = 0
					repath()
				end
			else
				stuck = 0
			end
			last_pos = pos
			check_t = 0
		end
	end
end

-- Walk in a direction for some seconds (used for exploring unknown terrain).
function A.walk_dir(bot, dir, secs)
	local obj = bot.obj
	local t, check_t, last = 0, 0, nil
	while t < secs do
		local dt = Y()
		t, check_t = t + dt, check_t + dt
		local pos = obj:get_pos()
		if not pos then return false end
		local le = obj:get_luaentity() or {}
		local v = obj:get_velocity()
		local vy = v.y
		if le._blocked and le._ground then vy = 6.5 end
		if U.liquid(vector.round({x = pos.x, y = pos.y + 0.5, z = pos.z})) then vy = math.max(vy, 3) end
		obj:set_velocity({x = dir.x * 4, y = vy, z = dir.z * 4})
		obj:set_yaw(minetest.dir_to_yaw(dir))
		A.set_anim(bot, "walk")
		if check_t > 1.5 then
			if last and vector.distance(pos, last) < 0.6 then
				local a = math.atan2(dir.z, dir.x) + (math.random() < 0.5 and 1 or -1) * math.pi / 2
				dir = {x = math.cos(a), y = 0, z = math.sin(a)}
			end
			last, check_t = pos, 0
		end
	end
	A.stop(bot)
	return true
end

---------------------------------------------------------------------------
-- Digging
---------------------------------------------------------------------------
function A.dig(bot, p)
	local node = minetest.get_node(p)
	local def = minetest.registered_nodes[node.name]
	if not def or node.name == "air" or node.name == "ignore" then return false, "nothing there to dig" end
	if def.diggable == false or def.liquidtype ~= "none" then return false, "can't dig " .. node.name end
	if V.protected(p) then return false, "that block belongs to the village; gather outside the village" end
	local groups = def.groups or {}
	local idx, params = U.best_tool(bot.inv, groups)
	if not params and (groups.cracky or 0) > 0 then
		-- tool broke? craft a spare from the inventory like a real player would
		for _, tool in ipairs({"default:pick_steel", "default:pick_stone", "default:pick_wood"}) do
			if U.try_craft(bot.inv, tool) then
				idx, params = U.best_tool(bot.inv, groups)
				if params then
					aicraft.say(bot.name, bot.def.color, "My pickaxe broke, crafted a new " ..
						(minetest.registered_items[tool].description or tool) .. ".")
					break
				end
			end
		end
	end
	if not params then
		return false, "need " .. U.suggest_tool(groups) .. " to dig " .. node.name, true
	end
	A.face(bot, p)
	A.stop(bot)
	A.set_anim(bot, "mine")
	local dig_time = math.min(math.max(params.time, 0.3), 4)
	minetest.add_particlespawner({
		amount = math.floor(6 * dig_time) + 4, time = dig_time,
		minpos = vector.subtract(p, 0.5), maxpos = vector.add(p, 0.5),
		minvel = {x = -1, y = 0, z = -1}, maxvel = {x = 1, y = 2, z = 1},
		minacc = {x = 0, y = -9, z = 0}, maxacc = {x = 0, y = -9, z = 0},
		minexptime = 0.4, maxexptime = 0.9, minsize = 1, maxsize = 2,
		node = {name = node.name},
	})
	if def.sounds and def.sounds.dig then
		minetest.sound_play(def.sounds.dig, {pos = p, max_hear_distance = 16}, true)
	end
	A.sleep(bot, dig_time)
	if minetest.get_node(p).name ~= node.name then return false, "the block changed" end
	local toolname = ""
	local list = bot.inv:get_list("main")
	if idx then toolname = list[idx]:get_name() end
	local drops = minetest.get_node_drops(node, toolname)
	minetest.remove_node(p)
	if node.name == "default:blueberry_bush_leaves_with_berries" and def.after_dig_node then
		def.after_dig_node(p, node, {}, nil)   -- picking berries leaves the bush to regrow them
	end
	if def.sounds and def.sounds.dug then
		minetest.sound_play(def.sounds.dug, {pos = p, max_hear_distance = 16}, true)
	end
	if idx then
		local st = bot.inv:get_stack("main", idx)
		st:add_wear(math.floor(params.wear / 3))   -- careful miners: tools last 3x longer
		bot.inv:set_stack("main", idx, st)
	end
	for _, it in ipairs(drops) do U.give(bot.inv, ItemStack(it), p) end
	minetest.check_for_falling(p)
	A.set_anim(bot, "stand")
	return true, "dug " .. node.name
end

local STONEISH = {stone = true, coal = true, iron = true, copper = true, tin = true, gold = true,
	mese = true, diamond = true, cobble = true}
local function stone_like(names)
	for _, n in ipairs(names) do
		for w in n:gmatch("[a-z]+") do if STONEISH[w] then return true end end
	end
	return false
end

-- Staircase down until a matching block is visible.
function A.dig_down(bot, names, maxsteps)
	maxsteps = maxsteps or 32
	local dirs = {{x = 1, z = 0}, {x = -1, z = 0}, {x = 0, z = 1}, {x = 0, z = -1}}
	for _ = 1, 3 do
		local here = bot.obj:get_pos()
		if not (V.center and vector.distance(here, V.center) < V.R + 6) then break end
		A.explore(bot, {distance = 24})   -- explore always heads away from the village
	end
	if not bot.dig_start then bot.dig_start = U.feet(bot.obj) end
	-- dig the staircase away from the village, never towards it
	local d = dirs[math.random(4)]
	if V.center then
		local here = bot.obj:get_pos()
		local ax, az = here.x - V.center.x, here.z - V.center.z
		if math.abs(ax) > math.abs(az) then d = {x = ax > 0 and 1 or -1, z = 0}
		else d = {x = 0, z = az > 0 and 1 or -1} end
	end
	for _ = 1, maxsteps do
		local f = U.feet(bot.obj)
		if V.protected(f) then return false, "can't dig inside the village" end
		local nx = {x = f.x + d.x, y = f.y, z = f.z + d.z}
		U.load_around(nx, 8)
		for _, y in ipairs({f.y, f.y - 1}) do   -- 2 blocks per step
			local p = {x = nx.x, y = y, z = nx.z}
			if minetest.get_node(p).name == "ignore" then return false, "reached unexplored map" end
			if U.liquid(p) or U.liquid({x = p.x, y = p.y + 1, z = p.z}) then
				return false, "hit water while digging down"
			end
			if not U.passable(p) then
				local ok, msg = A.dig(bot, p)
				if not ok then return false, msg end
			end
		end
		A.walk_to(bot, {x = nx.x, y = f.y - 1, z = nx.z}, 0.6, 6)
		if U.find_nearest_node(bot.obj:get_pos(), names, 5) or
				U.find_nearest_node(bot.obj:get_pos(), names, 8, nil, true) then return true end
	end
	return false, "dug down " .. maxsteps .. " steps but found no " .. table.concat(names, "/")
end

---------------------------------------------------------------------------
-- Actions
---------------------------------------------------------------------------
local function underground(pos)
	local p = vector.round({x = pos.x, y = pos.y + 1, z = pos.z})
	return (minetest.get_natural_light(p, 0.5) or 15) < 8
end
A.underground = underground

-- Tunnel (2 blocks high) toward a hidden ore until it is within arm's reach.
function A.tunnel_toward(bot, tp, maxsteps)
	for _ = 1, maxsteps or 12 do
		local pos = bot.obj:get_pos()
		if not pos then return false, "my body despawned" end
		if vector.distance({x = pos.x, y = pos.y + 1.5, z = pos.z}, tp) <= 4.4 then return true end
		local f = U.feet(bot.obj)
		local dx, dz = tp.x - f.x, tp.z - f.z
		local d = {x = 0, z = 0}
		if math.abs(dx) >= math.abs(dz) and dx ~= 0 then d.x = dx > 0 and 1 or -1
		elseif dz ~= 0 then d.z = dz > 0 and 1 or -1 end
		local dy = tp.y < f.y - 1 and -1 or (tp.y > f.y + 2 and 1 or 0)
		local nx = {x = f.x + d.x, y = f.y + dy, z = f.z + d.z}
		local cells = {{x = nx.x, y = nx.y, z = nx.z}, {x = nx.x, y = nx.y + 1, z = nx.z}}
		if dy > 0 then cells[#cells + 1] = {x = f.x, y = f.y + 2, z = f.z} end   -- headroom to step up
		for _, c in ipairs(cells) do
			local name = minetest.get_node(c).name
			if name == "ignore" then return false, "reached unexplored map" end
			if V.protected(c) then return false, "can't dig inside the village" end
			if U.liquid(c) then return false, "hit water while tunnelling" end
			if not U.passable(c) then
				local ok, msg = A.dig(bot, c)
				if not ok then return false, msg end
			end
		end
		if d.x == 0 and d.z == 0 and dy == 0 then return false, "can't get closer" end
		A.walk_to(bot, nx, 0.6, 6)
	end
	return false, "ore is too far inside the rock"
end

-- Back to daylight: walk up the staircase we dug, or climb straight out.
function A.go_surface(bot)
	local pos = bot.obj:get_pos()
	if not pos or not underground(pos) then return true end
	if bot.dig_start and not underground({x = bot.dig_start.x, y = bot.dig_start.y - 0.5, z = bot.dig_start.z}) then
		A.walk_to(bot, bot.dig_start, 1.5, 45)
		pos = bot.obj:get_pos()
		if pos and not underground(pos) then bot.dig_start = nil return true end
	end
	local x, z = math.floor(pos.x + 0.5), math.floor(pos.z + 0.5)
	minetest.load_area({x = x - 1, y = math.floor(pos.y), z = z - 1}, {x = x + 1, y = math.floor(pos.y) + 62, z = z + 1})
	for y = math.floor(pos.y) + 1, math.floor(pos.y) + 60 do
		local p = {x = x, y = y, z = z}
		if U.standable(p) and (minetest.get_natural_light({x = x, y = y + 1, z = z}, 0.5) or 0) >= 12 then
			A.puff(pos)
			bot.obj:set_pos({x = x, y = y - 0.5, z = z})
			A.puff(p)
			bot.dig_start = nil
			return true
		end
	end
	return false
end

-- Good-player rule: felling the bottom log of a tree replants a sapling of the same kind,
-- so the forest near the village regrows (saplings grow in ~5-25 minutes).
local SAPLINGS = {
	["default:tree"] = "default:sapling", ["default:jungletree"] = "default:junglesapling",
	["default:pine_tree"] = "default:pine_sapling", ["default:acacia_tree"] = "default:acacia_sapling",
	["default:aspen_tree"] = "default:aspen_sapling",
}
function A.replant(p, dug_name)
	local sap = SAPLINGS[dug_name]
	if not sap or not minetest.registered_nodes[sap] or V.protected(p) then return false end
	local below = {x = p.x, y = p.y - 1, z = p.z}
	if minetest.get_item_group(minetest.get_node(below).name, "soil") == 0 then return false end
	if minetest.get_node(p).name ~= "air" then return false end
	minetest.set_node(p, {name = sap})   -- on_construct starts the growth timer
	return true
end

function A.collect(bot, act)
	local target = act.target or act.item or act.node or act.block
	local names = U.resolve_node_target(target)
	if not names then return false, "unknown block '" .. tostring(target) .. "'" end
	local want = clamp(act.count or 1, 1, 24)
	local got, black, tries = 0, {}, 0
	local explored, dug_down = 0, false
	local trip = {}   -- one exploring trip keeps a single heading instead of zig-zagging
	local label = table.concat(names, "/")
	local deadline = minetest.get_us_time() + 200 * 1e6
	if not stone_like(names) then A.go_surface(bot) end
	while got < want do
		tries = tries + 1
		if tries > want * 4 + 8 or minetest.get_us_time() > deadline then break end
		local pos = bot.obj:get_pos()
		if not pos then return false, "my body despawned" end
		U.load_around(pos, 24)
		local tp = U.find_nearest_node(pos, names, 24, black)
		if not tp and stone_like(names) then
			-- underground: ore hidden inside the rock is still worth tunnelling to
			tp = U.find_nearest_node(pos, names, 8, black, true)
		end
		if not tp then
			if stone_like(names) and not dug_down then
				dug_down = true
				local ok, msg = A.dig_down(bot, names)
				if not ok then
					return got > 0, msg .. " (collected " .. got .. "/" .. want .. ")"
				end
			elseif explored < 4 then
				-- nearby trees/ore used up: head out further, always in the same direction
				explored = explored + 1
				trip.distance = 32
				A.explore(bot, trip)
			else
				break
			end
		else
			local eye = {x = pos.x, y = pos.y + 1.5, z = pos.z}
			local hidden = not U.exposed(tp)
			if hidden and vector.distance(eye, tp) > 5.5 then
				local ok, msg = A.tunnel_toward(bot, tp, 12)
				if not ok and msg and msg:find("^need ") then
					return got > 0, msg .. " (collected " .. got .. "/" .. want .. ")"
				end
				local np = bot.obj:get_pos()
				if not np then return false, "my body despawned" end
				eye = {x = np.x, y = np.y + 1.5, z = np.z}
			end
			if vector.distance(eye, tp) > 4.4 and not hidden then
				local spot = U.stand_spot_for(tp, pos)
				if spot then A.walk_to(bot, spot, 0.7, 30) end
				local np = bot.obj:get_pos()
				if not np then return false, "my body despawned" end
				eye = {x = np.x, y = np.y + 1.5, z = np.z}
			end
			if vector.distance(eye, tp) > 5.5 then
				black[U.hash(tp)] = true
			else
				local ok, msg, need_tool = true, nil, false
				if hidden then
					-- mine through the blocks between us and the ore
					local center = {x = tp.x, y = tp.y, z = tp.z}
					for pt in minetest.raycast(eye, center, false, false) do
						if pt.type == "node" and not vector.equals(pt.under, tp) and not U.passable(pt.under) then
							ok, msg, need_tool = A.dig(bot, pt.under)
							if not ok then break end
						end
					end
				end
				local dug_name = minetest.get_node(tp).name
				if ok then ok, msg, need_tool = A.dig(bot, tp) end
				if ok then
					got = got + 1
					A.replant(tp, dug_name)
				elseif need_tool then
					return got > 0, msg .. " (collected " .. got .. "/" .. want .. ")"
				else
					black[U.hash(tp)] = true
				end
			end
		end
	end
	if got == 0 then return false, "found no reachable " .. label .. " nearby" end
	return got >= want, "collected " .. got .. "/" .. want .. " " .. label
end

function A.craft(bot, act)
	local item = U.resolve_item(act.item)
	if not item then return false, "unknown item '" .. tostring(act.item) .. "'" end
	local want = clamp(act.count or 1, 1, 64)
	local before = U.count(bot.inv, item)
	A.stop(bot)
	A.set_anim(bot, "mine")
	local guard = 0
	while U.count(bot.inv, item) - before < want and guard < 64 do
		guard = guard + 1
		local ok, msg = U.try_craft(bot.inv, item)
		if not ok then
			local made = U.count(bot.inv, item) - before
			A.set_anim(bot, "stand")
			if made > 0 then return true, "crafted " .. made .. " " .. item .. " (then: " .. msg .. ")" end
			-- wrong wood type? (fence_wood needs apple-tree planks; acacia logs make fence_acacia_wood)
			if item:find("wood$") then
				for _, w in ipairs({"acacia_wood", "pine_wood", "aspen_wood", "junglewood"}) do
					local alt = item:gsub("wood$", w)
					local log = ({acacia_wood = "default:acacia_tree", pine_wood = "default:pine_tree",
						aspen_wood = "default:aspen_tree", junglewood = "default:jungletree"})[w]
					if alt ~= item and minetest.registered_items[alt] and
							(U.count(bot.inv, log) > 0 or U.count(bot.inv, "default:" .. w) > 0) then
						return false, msg .. " - but you can craft " .. alt .. " from the " .. w .. " you have"
					end
				end
			end
			return false, msg
		end
		A.sleep(bot, 0.5)
	end
	A.set_anim(bot, "stand")
	return true, "crafted " .. (U.count(bot.inv, item) - before) .. " " .. item
end

-- Put a node in front of / next to the bot. Returns its position.
-- Free spot on solid ground near the bot: in front first, then the 4 sides, then a ring 2-3 out.
-- `tall`: also needs the block above free (doors).
local function free_spot(bot, tall)
	local f = U.feet(bot.obj)
	local fwd = minetest.yaw_to_dir(bot.obj:get_yaw() or 0)
	local dirs = {{x = math.floor(fwd.x + 0.5), z = math.floor(fwd.z + 0.5)},
		{x = 1, z = 0}, {x = -1, z = 0}, {x = 0, z = 1}, {x = 0, z = -1}}
	for r = 2, 3 do
		for dx = -r, r do for dz = -r, r do
			if math.max(math.abs(dx), math.abs(dz)) == r then dirs[#dirs + 1] = {x = dx, z = dz} end
		end end
	end
	for _, d in ipairs(dirs) do
		if d.x ~= 0 or d.z ~= 0 then
			for _, dy in ipairs({0, 1, -1}) do   -- uneven ground: one step up or down is fine
				local p = {x = f.x + d.x, y = f.y + dy, z = f.z + d.z}
				local above = {x = p.x, y = p.y + 1, z = p.z}
				if U.passable(p) and U.solid({x = p.x, y = p.y - 1, z = p.z}) and not V.protected(p)
						and (not tall or U.passable(above)) then
					return p
				end
			end
		end
	end
end

function A.place_near(bot, name, param2)
	local p = free_spot(bot)
	if not p then return nil end
	local def = minetest.registered_nodes[name]
	if def and def.paramtype2 == "wallmounted" then param2 = 1 end
	minetest.set_node(p, {name = name, param2 = param2 or 0})
	if def and def.sounds and def.sounds.place then
		minetest.sound_play(def.sounds.place, {pos = p}, true)
	end
	return p
end

-- Doors are items whose placement creates two nodes (doors:door_wood -> door_wood_a + doors:hidden).
local function place_door(bot, item)
	local p = free_spot(bot, true)
	if not p then return nil end
	local facing = minetest.dir_to_facedir(minetest.yaw_to_dir(bot.obj:get_yaw() or 0))
	minetest.set_node(p, {name = item .. "_a", param2 = facing})
	if minetest.registered_nodes["doors:hidden"] then
		minetest.set_node({x = p.x, y = p.y + 1, z = p.z}, {name = "doors:hidden", param2 = facing})
	end
	minetest.get_meta(p):set_int("state", 0)
	local def = minetest.registered_nodes[item .. "_a"]
	if def and def.sounds and def.sounds.place then minetest.sound_play(def.sounds.place, {pos = p}, true) end
	return p
end

function A.place(bot, act)
	local item = U.resolve_item(act.item)
	local is_door = item and minetest.registered_nodes[item .. "_a"] ~= nil and item:find("door") ~= nil
	if not item or not (minetest.registered_nodes[item] or is_door) then
		return false, "'" .. tostring(act.item) .. "' is not a placeable block"
	end
	if U.count(bot.inv, item) < 1 then
		U.try_craft(bot.inv, item)
		if U.count(bot.inv, item) < 1 then return false, "I have no " .. item end
	end
	A.set_anim(bot, "mine")
	local p
	if is_door then p = place_door(bot, item) else p = A.place_near(bot, item) end
	A.sleep(bot, 0.4)
	A.set_anim(bot, "stand")
	if not p then return false, "no free space here to place " .. item end
	U.take(bot.inv, item, 1)
	return true, "placed " .. item .. " at " .. minetest.pos_to_string(p)
end

-- What to put in the furnace to get `item` ("glass" -> sand, "stone" -> cobble,
-- "steel_ingot" -> iron_lump). Prefers an input the bot is carrying.
local function smelt_input_for(bot, item)
	local inputs = {}
	for _, r in ipairs(minetest.get_all_craft_recipes(item) or {}) do
		if r.method == "cooking" and r.items and r.items[1] then inputs[#inputs + 1] = r.items[1] end
	end
	for _, spec in ipairs(inputs) do
		for _, s in ipairs(bot.inv:get_list("main")) do
			if not s:is_empty() and U.matches(s:get_name(), spec) then return s:get_name() end
		end
	end
	return nil, inputs[1]
end

function A.smelt(bot, act)
	local item = U.resolve_item(act.item)
	if not item then return false, "unknown item '" .. tostring(act.item) .. "'" end
	local res = minetest.get_craft_result({method = "cooking", width = 1, items = {ItemStack(item)}})
	if not res or res.item:is_empty() then
		-- the planner named the result instead of the input: smelt the input instead
		local input, hint = smelt_input_for(bot, item)
		if not input then
			if hint then return false, item .. " is made by smelting " .. hint .. "; get some " .. hint .. " first" end
			return false, item .. " can't be smelted"
		end
		item = input
		res = minetest.get_craft_result({method = "cooking", width = 1, items = {ItemStack(item)}})
	end
	local n = math.min(clamp(act.count or 1, 1, 32), U.count(bot.inv, item))
	if n < 1 then return false, "I have no " .. item .. " to smelt" end

	-- use any furnace close by, including the village forge (borrowing it is allowed,
	-- only placing/digging blocks in the village is not)
	local pos = bot.obj:get_pos()
	local fpos = minetest.find_node_near(pos, 16, {"default:furnace", "default:furnace_active"})
	local placed = false
	if not fpos then
		if U.count(bot.inv, "default:furnace") < 1 then
			local ok = U.try_craft(bot.inv, "default:furnace")
			if not ok then return false, "need a default:furnace (craft it from 8 cobble)" end
		end
		local face = bot.obj:get_yaw() and minetest.dir_to_facedir(
			vector.multiply(minetest.yaw_to_dir(bot.obj:get_yaw()), -1)) or 0
		fpos = A.place_near(bot, "default:furnace", face)
		if not fpos then
			return false, "no room to put my furnace down here" ..
				(V.protected(U.feet(bot.obj)) and " (inside the village: use its forge or walk out first)" or "")
		end
		U.take(bot.inv, "default:furnace", 1)
		placed = true
	end
	A.walk_to(bot, fpos, 2.5, 10)
	A.face(bot, fpos)

	-- burn fuel from the inventory (coal first)
	local need, burned = res.time * n, 0
	local fuels = {"default:coal_lump", "group:tree", "group:wood", "default:stick"}
	for _, spec in ipairs(fuels) do
		while burned < need do
			local name
			for _, s in ipairs(bot.inv:get_list("main")) do
				if not s:is_empty() and U.matches(s:get_name(), spec) and s:get_name() ~= item then
					name = s:get_name() break
				end
			end
			if not name then break end
			local fr = minetest.get_craft_result({method = "fuel", width = 1, items = {ItemStack(name)}})
			if not fr or fr.time <= 0 then break end
			U.take(bot.inv, name, 1)
			burned = burned + fr.time
		end
	end
	local can = math.min(n, math.floor(burned / res.time))
	if can < 1 then
		if placed then minetest.remove_node(fpos); U.give(bot.inv, ItemStack("default:furnace"), fpos) end
		return false, "no fuel (need default:coal_lump, wood or tree trunks)"
	end
	local node = minetest.get_node(fpos)
	minetest.swap_node(fpos, {name = "default:furnace_active", param2 = node.param2})
	A.set_anim(bot, "mine")
	A.sleep(bot, math.min(res.time * can, 6))
	A.set_anim(bot, "stand")
	minetest.swap_node(fpos, {name = "default:furnace", param2 = node.param2})
	U.take(bot.inv, item, can)
	for _ = 1, can do U.give(bot.inv, ItemStack(res.item), fpos) end
	if placed then
		minetest.remove_node(fpos)
		U.give(bot.inv, ItemStack("default:furnace"), fpos)
	end
	return true, "smelted " .. can .. " " .. item .. " into " .. res.item:get_name()
end

-- Shapes in local coordinates: f = forward, r = right, u = up.
local SHAPES = {}
SHAPES.pillar = function() local t = {} for u = 0, 3 do t[#t + 1] = {f = 2, r = 0, u = u} end return t end
SHAPES.platform = function()
	local t = {} for f = 1, 3 do for r = -1, 1 do t[#t + 1] = {f = f, r = r, u = -1} end end return t
end
SHAPES.wall = function()
	local t = {} for u = 0, 2 do for r = -2, 2 do t[#t + 1] = {f = 2, r = r, u = u} end end return t
end
SHAPES.tower = function()
	local t = {}
	for u = 0, 3 do for f = 2, 4 do for r = -1, 1 do
		if not (f == 3 and r == 0) then t[#t + 1] = {f = f, r = r, u = u} end
	end end end
	return t
end
SHAPES.hut = function()
	local t = {}
	for u = 0, 2 do for f = 2, 6 do for r = -2, 2 do
		local edge = f == 2 or f == 6 or r == -2 or r == 2
		local door = f == 2 and r == 0 and u <= 1
		if edge and not door then t[#t + 1] = {f = f, r = r, u = u} end
	end end end
	for f = 2, 6 do for r = -2, 2 do t[#t + 1] = {f = f, r = r, u = 3} end end
	return t
end
SHAPES.house = SHAPES.hut
SHAPES.shelter = SHAPES.hut

function A.build(bot, act)
	local shape = SHAPES[tostring(act.structure or act.shape or ""):lower()]
	if not shape then return false, "unknown structure; use pillar, platform, wall, tower or hut" end
	local mat = U.resolve_item(act.material or "default:wood")
	if mat and not minetest.registered_nodes[mat] then
		-- "steel" / "steel_ingot" -> default:steelblock, "copper" -> default:copperblock ...
		local base = mat:gsub("^[%w_]+:", ""):gsub("_ingot$", ""):gsub("_lump$", "")
		for _, cand in ipairs({"default:" .. base .. "block", "default:" .. base}) do
			if minetest.registered_nodes[cand] then mat = cand break end
		end
	end
	if not mat or not minetest.registered_nodes[mat] then
		local have = {}
		for _, s in ipairs(bot.inv:get_list("main")) do
			local n = s:get_name()
			local nd = minetest.registered_nodes[n]
			if nd and nd.walkable ~= false and not have[n] and #have < 6 then
				have[n] = true
				have[#have + 1] = n:gsub("^default:", "") .. " " .. U.count(bot.inv, n)
			end
		end
		return false, "'" .. tostring(act.material) .. "' is not a building block; blocks I carry: " ..
			(#have > 0 and table.concat(have, ", ") or "none (collect cobble or tree logs)")
	end
	local f0 = U.feet(bot.obj)
	if V.protected(f0) or vector.distance(f0, V.center or f0) < V.R + 8 then
		return false, "too close to the village; build at least 30 blocks away from its centre"
	end
	local d = minetest.yaw_to_dir(bot.obj:get_yaw() or 0)
	local fwd = math.abs(d.x) > math.abs(d.z) and {x = d.x > 0 and 1 or -1, z = 0} or {x = 0, z = d.z > 0 and 1 or -1}
	local right = {x = fwd.z, z = -fwd.x}
	local cells = shape()
	local todo = {}
	for _, c in ipairs(cells) do
		local p = {x = f0.x + fwd.x * c.f + right.x * c.r, y = f0.y + c.u, z = f0.z + fwd.z * c.f + right.z * c.r}
		local nd = minetest.registered_nodes[minetest.get_node(p).name]
		if nd and (nd.buildable_to or nd.name == "air") then todo[#todo + 1] = p end
	end
	if #todo == 0 then return true, "there is already a finished " .. act.structure .. " right here" end
	local guard = 0
	while U.count(bot.inv, mat) < #todo and guard < 40 do
		guard = guard + 1
		if not U.try_craft(bot.inv, mat) then break end
	end
	local have = U.count(bot.inv, mat)
	if have < #todo then
		return false, "need " .. #todo .. " " .. mat .. " for a " .. act.structure .. ", I have " .. have
	end
	table.sort(todo, function(a, b) return a.y < b.y end)
	local def = minetest.registered_nodes[mat]
	for _, p in ipairs(todo) do
		A.face(bot, p)
		A.set_anim(bot, "mine")
		minetest.set_node(p, {name = mat})
		if def.sounds and def.sounds.place then minetest.sound_play(def.sounds.place, {pos = p}, true) end
		U.take(bot.inv, mat, 1)
		A.sleep(bot, 0.15)
	end
	A.set_anim(bot, "stand")
	A.remember_build(bot, tostring(act.structure):lower(), f0)
	return true, "built a " .. act.structure .. " from " .. #todo .. " " .. mat .. " at " .. minetest.pos_to_string(f0)
end

-- Each AI player remembers what it built and where, so "goto my hut" / "show me your house" works.
function A.remember_build(bot, kind, pos)
	local S = aicraft.storage
	local list = minetest.deserialize(S:get_string("bot_builds_" .. bot.name)) or {}
	list[#list + 1] = {kind = kind, pos = vector.round(pos)}
	while #list > 8 do table.remove(list, 1) end
	S:set_string("bot_builds_" .. bot.name, minetest.serialize(list))
end

local BUILD_WORDS = {hut = "hut", house = "hut", home = "hut", shelter = "hut", base = "hut", cabin = "hut",
	tower = "tower", pillar = "pillar", wall = "wall", platform = "platform", build = "", building = ""}
-- "stone hut", "my house", "Bex's tower", or a copied "(x,y,z)" placeholder -> a remembered build position
function A.find_build(bot, text)
	if not bot then return nil end
	local low = text:lower()
	local want
	for w, kind in pairs(BUILD_WORDS) do
		if low:find("%f[%a]" .. w .. "s?%f[%A]") then want = kind break end
	end
	if not want and not low:find("x%s*,%s*y%s*,%s*z") and not low:find("%?%?") then return nil end
	-- someone else's build? ("Bex's hut")
	local owner = bot.name
	for bname in pairs(aicraft.bots.list) do
		if low:find(bname:lower(), 1, true) then owner = bname end
	end
	local list = minetest.deserialize(aicraft.storage:get_string("bot_builds_" .. owner)) or {}
	for i = #list, 1, -1 do
		if not want or want == "" or list[i].kind == want or (want == "hut" and list[i].kind == "house") then
			return list[i].pos
		end
	end
	return list[#list] and list[#list].pos or nil
end

-- Resolve "village", "player:NAME", "bot:NAME", a villager name, or {x,y,z}.
-- `from`: position used to pick the nearest block when the target is a block type
function A.resolve_target(t, from)
	if type(t) == "table" and tonumber(t.x) and tonumber(t.z) then
		return {x = tonumber(t.x), y = tonumber(t.y) or 0, z = tonumber(t.z)}
	end
	if type(t) ~= "string" then return nil end
	local s = t:gsub("^%s+", ""):gsub("%s+$", "")
	-- "(608,9,21)" / "608, 9, 21" - e.g. a remembered build location
	local cx, cy, cz = s:match("^%(?%s*(-?%d+)%s*,%s*(-?%d+)%s*,%s*(-?%d+)%s*%)?$")
	if cx then return {x = tonumber(cx), y = tonumber(cy), z = tonumber(cz)} end
	local kind, name = s:match("^(%a+):(.+)$")
	name = name or s
	local low = name:lower()
	if low == "village" or low == "home" or low == "plaza" then return V.center and V.spawn_pos() end
	if kind ~= "bot" then
		for _, pl in ipairs(minetest.get_connected_players()) do
			if pl:get_player_name():lower() == low then return pl:get_pos(), pl end
		end
	end
	for bname, b in pairs(aicraft.bots.list) do
		if bname:lower() == low and b.obj and b.obj:get_pos() then return b.obj:get_pos() end
	end
	for _, vd in ipairs(aicraft.villagers.DEFS) do
		local o = aicraft.villagers.objs[vd.id]
		if (vd.name:lower():find(low, 1, true) or vd.profession == low) and o and o:get_pos() then
			return o:get_pos()
		end
	end
	local nodes = U.resolve_node_target(s)
	if nodes then
		local p = from and U.find_nearest_node(from, nodes, 32)
		if p then return U.stand_spot_for(p, p) or p end
	end
	if low == "player" or low == "human" then
		local pl = minetest.get_connected_players()[1]
		if pl then return pl:get_pos(), pl end
	end
	return nil
end

A["goto"] = function(bot, act)
	local target = act.target or act.pos or act.player
	local tp = A.resolve_target(target, bot.obj:get_pos())
	if not tp and type(target) == "string" then tp = A.find_build(bot, target) end
	if not tp then return false, "don't know where '" .. minetest.write_json(act.target or "") .. "' is" end
	local ok, msg = A.walk_to(bot, vector.round(tp), 2.5, 60)
	return ok, ok and "arrived" or msg
end

function A.explore(bot, act)
	local dist = clamp(act.distance or 20, 6, 48)
	A.go_surface(bot)
	local pos = bot.obj:get_pos()
	-- inside the village houses block straight lines: leave along the nearest road first
	if V.center and vector.distance(pos, V.center) < V.R + 4 then
		local ax, az = pos.x - V.center.x, pos.z - V.center.z
		local dir = math.abs(ax) > math.abs(az) and {x = ax > 0 and 1 or -1, z = 0} or {x = 0, z = az > 0 and 1 or -1}
		local road_in = {x = V.center.x + dir.x * 6, y = V.center.y + 1, z = V.center.z + dir.z * 6}
		local road_out = {x = V.center.x + dir.x * (V.R + 3), y = V.center.y + 1, z = V.center.z + dir.z * (V.R + 3)}
		A.walk_to(bot, road_in, 1.5, 25)
		A.walk_to(bot, road_out, 2, 25)
		pos = bot.obj:get_pos() or pos
	end
	local a = tonumber(act.heading) or math.random() * math.pi * 2
	if not act.heading and V.center and vector.distance(pos, V.center) < V.R + 10 then
		a = math.atan2(pos.z - V.center.z, pos.x - V.center.x) + (math.random() - 0.5)
	end
	act.heading = a   -- callers that explore repeatedly keep going the same way
	A.walk_dir(bot, {x = math.cos(a), y = 0, z = math.sin(a)}, dist / 4)
	return true, "explored, now at " .. minetest.pos_to_string(vector.round(bot.obj:get_pos() or pos))
end

function A.follow(bot, act)
	local secs = clamp(act.seconds or 30, 3, 120)
	local t0 = minetest.get_us_time()
	local who = act.player or act.target
	while (minetest.get_us_time() - t0) / 1e6 < secs do
		local tp = A.resolve_target(who)
		if not tp then return false, "can't see " .. tostring(who) end
		local pos = bot.obj:get_pos()
		if not pos then return false, "my body despawned" end
		if vector.distance(pos, tp) > 3.5 then
			A.walk_to(bot, vector.round(tp), 3, 6)
		else
			A.face(bot, tp)
			A.stop(bot)
			A.sleep(bot, 0.5)
		end
	end
	return true, "followed " .. tostring(who)
end

function A.give(bot, act)
	local item = U.resolve_item(act.item)
	if not item then return false, "unknown item '" .. tostring(act.item) .. "'" end
	local want = clamp(act.count or 1, 1, 99)
	local guard = 0
	while U.count(bot.inv, item) < want and guard < 20 do   -- e.g. turn logs into planks
		guard = guard + 1
		if not U.try_craft(bot.inv, item) then break end
	end
	local n = math.min(want, U.count(bot.inv, item))
	if n < 1 then return false, "I don't have any " .. item .. " (collect or craft it first)" end
	local who = tostring(act.player or act.target or ""):gsub("^%a+:", "")
	-- giving to another AI player
	for bname, other in pairs(aicraft.bots.list) do
		if bname:lower() == who:lower() and other ~= bot then
			if not (other.obj and other.obj:get_pos()) then return false, bname .. " is not around" end
			A.walk_to(bot, vector.round(other.obj:get_pos()), 3, 40)
			U.take(bot.inv, item, n)
			U.give(other.inv, ItemStack(item .. " " .. n), other.obj:get_pos())
			A.face(bot, other.obj:get_pos())
			return true, "gave " .. n .. " " .. item .. " to " .. bname
		end
	end
	local tp, pl = A.resolve_target("player:" .. who)
	if not pl then return false, "player " .. who .. " is not online" end
	A.walk_to(bot, vector.round(tp), 3, 40)
	U.take(bot.inv, item, n)
	local left = pl:get_inventory():add_item("main", ItemStack(item .. " " .. n))
	if not left:is_empty() then minetest.add_item(pl:get_pos(), left) end
	A.face(bot, pl:get_pos())
	minetest.chat_send_player(pl:get_player_name(),
		minetest.colorize("#a0ffa0", bot.name .. " gave you " .. n .. " " .. item))
	return true, "gave " .. n .. " " .. item .. " to " .. pl:get_player_name()
end

function A.say(bot, act)
	local text = tostring(act.text or act.message or "")
	if text ~= "" then
		aicraft.say(bot.name, bot.def.color, text)
		aicraft.bots.on_bot_said(bot, text)
	end
	A.sleep(bot, 1)
	return true, "said it"
end

function A.wait(bot, act)
	A.stop(bot)
	A.sleep(bot, clamp(act.seconds or 2, 1, 30))
	return true, "waited"
end
