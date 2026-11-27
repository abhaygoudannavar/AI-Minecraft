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
				U.find_nearest_node(bot.obj:get_pos(), names, 4, nil, true) then return true end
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

function A.collect(bot, act)
	local target = act.target or act.item or act.node or act.block
	local names = U.resolve_node_target(target)
	if not names then return false, "unknown block '" .. tostring(target) .. "'" end
	local want = clamp(act.count or 1, 1, 24)
	local got, black, tries = 0, {}, 0
	local explored, dug_down = 0, false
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
			-- underground: ore hidden behind a block or two is still worth digging to
			tp = U.find_nearest_node(pos, names, 4, black, true)
		end
		if not tp then
			if stone_like(names) and not dug_down then
				dug_down = true
				local ok, msg = A.dig_down(bot, names)
				if not ok then
					return got > 0, msg .. " (collected " .. got .. "/" .. want .. ")"
				end
			elseif explored < 2 then
				explored = explored + 1
				A.explore(bot, {distance = 24})
			else
				break
			end
		else
			local eye = {x = pos.x, y = pos.y + 1.5, z = pos.z}
			local hidden = not U.exposed(tp)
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
				if ok then ok, msg, need_tool = A.dig(bot, tp) end
				if ok then
					got = got + 1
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
			return false, msg
		end
		A.sleep(bot, 0.5)
	end
	A.set_anim(bot, "stand")
	return true, "crafted " .. (U.count(bot.inv, item) - before) .. " " .. item
end

-- Put a node in front of / next to the bot. Returns its position.
function A.place_near(bot, name, param2)
	local f = U.feet(bot.obj)
	local yaw = bot.obj:get_yaw() or 0
	local fwd = minetest.yaw_to_dir(yaw)
	local dirs = {{x = math.floor(fwd.x + 0.5), z = math.floor(fwd.z + 0.5)},
		{x = 1, z = 0}, {x = -1, z = 0}, {x = 0, z = 1}, {x = 0, z = -1}}
	for _, d in ipairs(dirs) do
		if d.x ~= 0 or d.z ~= 0 then
			local p = {x = f.x + d.x, y = f.y, z = f.z + d.z}
			if U.passable(p) and U.solid({x = p.x, y = p.y - 1, z = p.z}) and not V.protected(p) then
				local def = minetest.registered_nodes[name]
				if def and def.paramtype2 == "wallmounted" then param2 = 1 end
				minetest.set_node(p, {name = name, param2 = param2 or 0})
				if def and def.sounds and def.sounds.place then
					minetest.sound_play(def.sounds.place, {pos = p}, true)
				end
				return p
			end
		end
	end
end

function A.place(bot, act)
	local item = U.resolve_item(act.item)
	if not item or not minetest.registered_nodes[item] then
		return false, "'" .. tostring(act.item) .. "' is not a placeable block"
	end
	if U.count(bot.inv, item) < 1 then return false, "I have no " .. item end
	A.set_anim(bot, "mine")
	local p = A.place_near(bot, item)
	A.sleep(bot, 0.4)
	A.set_anim(bot, "stand")
	if not p then return false, "no free space here to place " .. item end
	U.take(bot.inv, item, 1)
	return true, "placed " .. item .. " at " .. minetest.pos_to_string(p)
end

function A.smelt(bot, act)
	local item = U.resolve_item(act.item)
	if not item then return false, "unknown item '" .. tostring(act.item) .. "'" end
	local res = minetest.get_craft_result({method = "cooking", width = 1, items = {ItemStack(item)}})
	if not res or res.item:is_empty() then return false, item .. " can't be smelted" end
	local n = math.min(clamp(act.count or 1, 1, 32), U.count(bot.inv, item))
	if n < 1 then return false, "I have no " .. item .. " to smelt" end

	local pos = bot.obj:get_pos()
	local fpos = minetest.find_node_near(pos, 6, {"default:furnace", "default:furnace_active"})
	if fpos and V.protected(fpos) then fpos = nil end
	local placed = false
	if not fpos then
		if U.count(bot.inv, "default:furnace") < 1 then
			local ok = U.try_craft(bot.inv, "default:furnace")
			if not ok then return false, "need a default:furnace (craft it from 8 cobble)" end
		end
		local face = bot.obj:get_yaw() and minetest.dir_to_facedir(
			vector.multiply(minetest.yaw_to_dir(bot.obj:get_yaw()), -1)) or 0
		fpos = A.place_near(bot, "default:furnace", face)
		if not fpos then return false, "no room to put my furnace down" end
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
	if not mat or not minetest.registered_nodes[mat] then
		return false, "'" .. tostring(act.material) .. "' is not a building block"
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
	return true, "built a " .. act.structure .. " from " .. #todo .. " " .. mat .. " at " .. minetest.pos_to_string(f0)
end

-- Resolve "village", "player:NAME", "bot:NAME", a villager name, or {x,y,z}.
-- `from`: position used to pick the nearest block when the target is a block type
function A.resolve_target(t, from)
	if type(t) == "table" and tonumber(t.x) and tonumber(t.z) then
		return {x = tonumber(t.x), y = tonumber(t.y) or 0, z = tonumber(t.z)}
	end
	if type(t) ~= "string" then return nil end
	local s = t:gsub("^%s+", ""):gsub("%s+$", "")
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
	local tp = A.resolve_target(act.target or act.pos or act.player, bot.obj:get_pos())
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
	local a = math.random() * math.pi * 2
	if V.center and vector.distance(pos, V.center) < V.R + 10 then
		a = math.atan2(pos.z - V.center.z, pos.x - V.center.x) + (math.random() - 0.5)
	end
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
