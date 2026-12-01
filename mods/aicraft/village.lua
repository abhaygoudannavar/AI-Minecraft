-- Demo village: found automatically on flat grassland near the world origin,
-- flattened and built once, then used as the spawn point for everyone.
local V = {}
aicraft.village = V
local S = aicraft.storage

local R = 22      -- flattened radius
local BLEND = 6   -- slope back to natural terrain
V.R = R

V.center = minetest.deserialize(S:get_string("village_center"))
V.built = S:get_int("village_built") == 1
V.ready = false
local pending_tp = {}

-- Houses: offset from centre, door faces the x-axis road.
V.HOUSES = {
	{id = "farmer",     x = 12,  z = 12,  wall = "default:wood",        corner = "default:tree",        roof = "default:junglewood"},
	{id = "blacksmith", x = -12, z = 12,  wall = "default:cobble",      corner = "default:stonebrick",  roof = "default:stone_block"},
	{id = "librarian",  x = -12, z = -12, wall = "default:pine_wood",   corner = "default:pine_tree",   roof = "default:brick"},
	{id = "baker",      x = 12,  z = -12, wall = "default:acacia_wood", corner = "default:acacia_tree", roof = "default:junglewood"},
}

local function hdist_c(pos)
	local dx, dz = pos.x - V.center.x, pos.z - V.center.z
	return math.sqrt(dx * dx + dz * dz)
end

function V.protected(pos)
	if not V.center then return false end
	return hdist_c(pos) <= R + 2 and pos.y >= V.center.y - 3 and pos.y <= V.center.y + 14
end

function V.inside_building(pos)
	if not V.center then return false end
	for _, h in ipairs(V.HOUSES) do
		if math.abs(pos.x - (V.center.x + h.x)) <= 3 and math.abs(pos.z - (V.center.z + h.z)) <= 3 then
			return true
		end
	end
	return math.abs(pos.x - V.center.x) <= 1 and math.abs(pos.z - V.center.z) <= 1
end

-- Where players arrive: south edge of the plaza, looking north at the well.
function V.spawn_pos()
	local c = V.center
	return {x = c.x, y = c.y + 1, z = c.z - 7}
end

function V.dist(pos)
	if not V.center then return 0 end
	return math.floor(vector.distance(pos, V.center) + 0.5)
end

---------------------------------------------------------------------------
-- Site search: flat grassland close to (0,0), using mapgen noise only.
---------------------------------------------------------------------------
local PREF = {grassland = 0, deciduous_forest = 3, savanna = 5, coniferous_forest = 6}

local function find_site()
	local best, bestscore
	for ring = 0, 40 do
		local r = ring * 40
		local n = math.max(1, math.floor(2 * math.pi * r / 40))
		for i = 0, n - 1 do
			local a = i / n * 2 * math.pi
			local x, z = math.floor(r * math.cos(a)), math.floor(r * math.sin(a))
			local y = minetest.get_spawn_level(x, z)
			if y and y > 3 and y < 50 then
				local bd = minetest.get_biome_data({x = x, y = y, z = z})
				local pref = bd and PREF[minetest.get_biome_name(bd.biome)]
				if pref then
					local lo, hi, ok = y, y, true
					for dx = -28, 28, 14 do
						for dz = -28, 28, 14 do
							local yy = minetest.get_spawn_level(x + dx, z + dz)
							if not yy then ok = false break end
							lo, hi = math.min(lo, yy), math.max(hi, yy)
						end
						if not ok then break end
					end
					if ok then
						local score = (hi - lo) * 2 + pref + r / 100
						if not bestscore or score < bestscore then
							best, bestscore = {x = x, y = y, z = z}, score
						end
					end
				end
			end
		end
		if bestscore and bestscore <= 4 then break end
		if best and ring >= 15 then break end
	end
	if not best then
		best = {x = 0, y = minetest.get_spawn_level(0, 0) or 10, z = 0}
	end
	minetest.log("action", "[aicraft] village site " .. minetest.pos_to_string(best) ..
		" score " .. tostring(bestscore))
	return best
end

---------------------------------------------------------------------------
-- Terrain: flatten with VoxelManip
---------------------------------------------------------------------------
local ground_cache = {}
local function is_ground(cid)
	local v = ground_cache[cid]
	if v ~= nil then return v end
	local def = minetest.registered_nodes[minetest.get_name_from_content_id(cid)]
	local g = def and def.groups or {}
	v = def ~= nil and def.walkable == true and (g.tree or 0) == 0 and (g.leaves or 0) == 0
		and ((g.soil or 0) > 0 or (g.stone or 0) > 0 or (g.sand or 0) > 0 or (g.crumbly or 0) > 0
			or (g.cracky or 0) > 0)
	ground_cache[cid] = v
	return v
end

local function flatten(est)
	local ext = R + BLEND + 4
	local p1 = {x = est.x - ext, y = est.y - 24, z = est.z - ext}
	local p2 = {x = est.x + ext, y = est.y + 36, z = est.z + ext}
	local vm = minetest.get_voxel_manip()
	local emin, emax = vm:read_from_map(p1, p2)
	local area = VoxelArea:new({MinEdge = emin, MaxEdge = emax})
	local data = vm:get_data()
	local c_air = minetest.get_content_id("air")
	local c_dirt = minetest.get_content_id("default:dirt")
	local c_grass = minetest.get_content_id("default:dirt_with_grass")
	local c_stone = minetest.get_content_id("default:stone")

	local function surface(x, z)
		for y = p2.y, p1.y, -1 do
			if is_ground(data[area:index(x, y, z)]) then return y end
		end
	end

	-- ground level = median surface around the centre
	local hs = {}
	for dx = -6, 6, 3 do
		for dz = -6, 6, 3 do
			hs[#hs + 1] = surface(est.x + dx, est.z + dz) or est.y
		end
	end
	table.sort(hs)
	local G = math.max(hs[math.ceil(#hs / 2)], 3)

	for x = est.x - ext, est.x + ext do
		for z = est.z - ext, est.z + ext do
			local d = math.sqrt((x - est.x) ^ 2 + (z - est.z) ^ 2)
			if d <= R + BLEND then
				local s = surface(x, z) or G
				local target = G
				if d > R then target = math.floor(G + (s - G) * ((d - R) / BLEND) + 0.5) end
				for y = p1.y, p2.y do
					local vi = area:index(x, y, z)
					if y > target then
						data[vi] = c_air
					elseif y == target then
						data[vi] = c_grass
					elseif y > s or y >= target - 3 then
						if y > s or not is_ground(data[vi]) or data[vi] == c_grass then
							data[vi] = (y >= target - 3) and c_dirt or c_stone
						end
					end
				end
			elseif d <= R + BLEND + 4 then
				-- remove leaves/apples floating over the cleared area
				for y = G + 1, p2.y do
					local vi = area:index(x, y, z)
					local name = minetest.get_name_from_content_id(data[vi])
					if minetest.get_item_group(name, "leaves") > 0 or name == "default:apple" then
						data[vi] = c_air
					end
				end
			end
		end
	end
	vm:set_data(data)
	vm:write_to_map(true)
	return G
end

---------------------------------------------------------------------------
-- Structures
---------------------------------------------------------------------------
local function setn(c, dx, dy, dz, name, param2)
	minetest.set_node({x = c.x + dx, y = c.y + dy, z = c.z + dz}, {name = name, param2 = param2 or 0})
end

local function has(name) return minetest.registered_nodes[name] ~= nil end

local function build_house(c, h)
	local hx, hz = h.x, h.z
	local doorside = hz > 0 and -1 or 1 -- door faces the x-axis road
	for lx = -3, 3 do
		for lz = -3, 3 do
			local x, z = hx + lx, hz + lz
			setn(c, x, 0, z, "default:wood")
			local edge = math.abs(lx) == 3 or math.abs(lz) == 3
			local corner = math.abs(lx) == 3 and math.abs(lz) == 3
			for y = 1, 4 do
				if corner then
					setn(c, x, y, z, h.corner)
				elseif edge then
					local window = (y == 2 or y == 3) and ((lx == 0 and lz == -3 * doorside) or
						(lz == 0 and math.abs(lx) == 3))
					local door = lx == 0 and lz == 3 * doorside and y <= 2
					if door then
						setn(c, x, y, z, "air")
					else
						setn(c, x, y, z, window and "default:glass" or h.wall)
					end
				else
					setn(c, x, y, z, "air")
				end
			end
		end
	end
	-- stepped roof
	for level, half in ipairs({4, 3, 2, 1, 0}) do
		for lx = -half, half do
			for lz = -half, half do
				setn(c, hx + lx, 4 + level, hz + lz, h.roof)
			end
		end
	end
	setn(c, hx, 4, hz, "default:meselamp")
	-- furniture against the back wall, facing the door
	local back = -2 * doorside
	local face = doorside < 0 and 0 or 2
	if h.id == "blacksmith" then
		setn(c, hx - 2, 1, hz + back, "default:furnace", face)
		setn(c, hx - 1, 1, hz + back, "default:furnace", face)
		setn(c, hx + 2, 1, hz + back, "default:steelblock")
		setn(c, hx + 1, 1, hz + back, "default:chest", face)
	elseif h.id == "librarian" then
		for lx = -2, 2 do
			setn(c, hx + lx, 1, hz + back, "default:bookshelf", face)
			setn(c, hx + lx, 2, hz + back, "default:bookshelf", face)
		end
	elseif h.id == "baker" then
		setn(c, hx - 2, 1, hz + back, "default:furnace", face)
		setn(c, hx + 2, 1, hz + back, "default:chest", face)
		if has("farming:straw") then setn(c, hx + 1, 1, hz + back, "farming:straw") end
	else
		setn(c, hx + 2, 1, hz + back, "default:chest", face)
		if has("farming:straw") then
			setn(c, hx - 2, 1, hz + back, "farming:straw")
			setn(c, hx - 2, 2, hz + back, "farming:straw")
		end
	end
	-- path from door to the road
	local zdoor = hz + 3 * doorside
	local zstep = doorside
	for z = zdoor + zstep, doorside > 0 and -2 or 2, zstep do
		if math.abs(z) >= 2 then setn(c, hx, 0, z, "default:gravel") end
	end
	-- lamp next to the door
	setn(c, hx + 2, 1, zdoor + zstep, "default:fence_wood")
	setn(c, hx + 2, 2, zdoor + zstep, "default:meselamp")
end

local function build_structures(c)
	-- plaza
	for dx = -5, 5 do
		for dz = -5, 5 do
			local border = math.abs(dx) == 5 or math.abs(dz) == 5
			setn(c, dx, 0, dz, border and "default:stonebrick" or "default:cobble")
		end
	end
	-- roads
	for d = 6, R - 1 do
		for w = -1, 1 do
			setn(c, d, 0, w, "default:gravel"); setn(c, -d, 0, w, "default:gravel")
			setn(c, w, 0, d, "default:gravel"); setn(c, w, 0, -d, "default:gravel")
		end
	end
	-- well
	setn(c, 0, 0, 0, "default:water_source")
	for dx = -1, 1 do
		for dz = -1, 1 do
			if dx ~= 0 or dz ~= 0 then setn(c, dx, 0, dz, "default:stonebrick") end
			if dx ~= 0 or dz ~= 0 then setn(c, dx, 1, dz, "default:stonebrick") end
			if math.abs(dx) == 1 and math.abs(dz) == 1 then
				setn(c, dx, 2, dz, "default:fence_wood"); setn(c, dx, 3, dz, "default:fence_wood")
			end
			setn(c, dx, 4, dz, has("stairs:slab_wood") and "stairs:slab_wood" or "default:wood")
		end
	end
	-- street lamps at plaza corners and along roads
	local lamps = {{6, 6}, {-6, 6}, {6, -6}, {-6, -6}}
	for _, d in ipairs({12, 19}) do
		lamps[#lamps + 1] = {d, 2}; lamps[#lamps + 1] = {-d, -2}
		lamps[#lamps + 1] = {-2, d}; lamps[#lamps + 1] = {2, -d}
	end
	for _, l in ipairs(lamps) do
		setn(c, l[1], 1, l[2], "default:fence_wood")
		setn(c, l[1], 2, l[2], "default:fence_wood")
		setn(c, l[1], 3, l[2], "default:meselamp")
	end
	for _, h in ipairs(V.HOUSES) do build_house(c, h) end
	-- wheat farm beside the farmer's house, along the north road
	if has("farming:soil_wet") and has("farming:wheat_8") then
		for x = 3, 7 do
			for z = 8, 18 do
				if x == 5 then
					setn(c, x, 0, z, "default:water_source")
				else
					setn(c, x, 0, z, "farming:soil_wet")
					setn(c, x, 1, z, "farming:wheat_8", 3)
				end
			end
		end
	end
	-- a ring of trees just outside the village, so wood is always close by
	if default and default.grow_new_apple_tree then
		local planted, tries = 0, 0
		while planted < 16 and tries < 200 do
			tries = tries + 1
			local a = math.random() * math.pi * 2
			local r = 30 + math.random() * 12
			local x, z = math.floor(c.x + math.cos(a) * r), math.floor(c.z + math.sin(a) * r)
			for y = c.y + 10, c.y - 8, -1 do
				local p = {x = x, y = y, z = z}
				local n = minetest.get_node(p).name
				if n == "default:dirt_with_grass" or n == "default:dirt" then
					local above = {x = x, y = y + 1, z = z}
					if minetest.get_node(above).name == "air" and
							not minetest.find_node_near(above, 3, {"group:tree"}) then
						default.grow_new_apple_tree(above)
						planted = planted + 1
					end
					break
				elseif n ~= "air" and minetest.get_item_group(n, "flora") == 0 then
					break
				end
			end
		end
		minetest.log("action", "[aicraft] planted " .. planted .. " trees around the village")
	end
	-- flowers around the plaza
	for _ = 1, 40 do
		local dx, dz = math.random(-R + 2, R - 2), math.random(-R + 2, R - 2)
		local p = {x = c.x + dx, y = c.y, z = c.z + dz}
		if minetest.get_node(p).name == "default:dirt_with_grass" and
				minetest.get_node({x = p.x, y = p.y + 1, z = p.z}).name == "air" and not V.inside_building(p) then
			local fl = ({"flowers:rose", "flowers:tulip", "flowers:dandelion_yellow", "flowers:geranium",
				"default:grass_3"})[math.random(5)]
			if has(fl) then minetest.set_node({x = p.x, y = p.y + 1, z = p.z}, {name = fl}) end
		end
	end
end

---------------------------------------------------------------------------
-- Startup
---------------------------------------------------------------------------
function V.teleport(player)
	if not V.center then return end
	player:set_pos(V.spawn_pos())
	player:set_look_horizontal(0)
	player:set_look_vertical(0.1)
end

local function forceload_village()
	local c = V.center
	for dx = -16, 16, 16 do
		for dz = -16, 16, 16 do
			for dy = 0, 16, 16 do
				minetest.forceload_block({x = c.x + dx, y = c.y + dy, z = c.z + dz}, true)
			end
		end
	end
end

-- In minetest_game iron only appears very deep. For a playable demo, add iron
-- clusters 5-45 blocks under the (already generated) village area, once.
-- `force`: top up again later (used by resources.lua when the AI players mined it out).
function V.seed_iron(force, on_done)
	if S:get_int("iron_seeded") == 1 and not force then return end
	local c = V.center
	local p1 = {x = c.x - 64, y = c.y - 45, z = c.z - 64}
	local p2 = {x = c.x + 64, y = c.y - 5, z = c.z + 64}
	minetest.emerge_area(p1, p2, function(_, _, remaining)
		if remaining > 0 then return end
		local vm = minetest.get_voxel_manip()
		local emin, emax = vm:read_from_map(p1, p2)
		local area = VoxelArea:new({MinEdge = emin, MaxEdge = emax})
		local data = vm:get_data()
		local c_stone = minetest.get_content_id("default:stone")
		local c_iron = minetest.get_content_id("default:stone_with_iron")
		local n = 0
		for i in area:iterp(p1, p2) do
			if data[i] == c_stone and math.random() < 0.003 then
				local pos = area:position(i)
				for dx = 0, 1 do for dy = 0, 1 do for dz = 0, 1 do
					local j = area:index(pos.x + dx, pos.y + dy, pos.z + dz)
					if area:containsi(j) and data[j] == c_stone and math.random() < 0.6 then
						data[j] = c_iron
						n = n + 1
					end
				end end end
			end
		end
		vm:set_data(data)
		vm:write_to_map(false)
		S:set_int("iron_seeded", 1)
		minetest.log("action", "[aicraft] seeded " .. n .. " iron ore under the village area")
		if on_done then on_done(n) end
	end)
end
local seed_iron = V.seed_iron

local function on_ready()
	V.ready = true
	seed_iron()
	forceload_village()
	for name in pairs(pending_tp) do
		local p = minetest.get_player_by_name(name)
		if p then V.teleport(p) end
	end
	pending_tp = {}
	minetest.log("action", "[aicraft] village ready at " .. minetest.pos_to_string(V.center))
end

minetest.after(1, function()
	if V.built and V.center then
		on_ready()
		return
	end
	local est = find_site()
	local ext = R + 26
	minetest.emerge_area({x = est.x - ext, y = est.y - 24, z = est.z - ext},
		{x = est.x + ext, y = est.y + 36, z = est.z + ext}, function(_, _, remaining)
			if remaining > 0 then return end
			local G = flatten(est)
			V.center = {x = est.x, y = G, z = est.z}
			build_structures(V.center)
			S:set_string("village_center", minetest.serialize(V.center))
			S:set_int("village_built", 1)
			V.built = true
			on_ready()
		end)
end)

minetest.register_on_newplayer(function(player)
	if V.ready then
		minetest.after(0.5, function() if player:is_player() then V.teleport(player) end end)
	else
		pending_tp[player:get_player_name()] = true
	end
end)

minetest.register_on_respawnplayer(function(player)
	if V.ready then V.teleport(player) return true end
end)

minetest.register_chatcommand("village", {
	description = "Teleport to the AI village plaza",
	func = function(name)
		local p = minetest.get_player_by_name(name)
		if not p or not V.ready then return false, "The village isn't ready yet." end
		V.teleport(p)
		return true, "Welcome back to the village."
	end,
})

-- Always day (demo friendly)
if aicraft.always_day then
	local t = 0
	minetest.register_globalstep(function(dtime)
		t = t + dtime
		if t < 5 then return end
		t = 0
		local tod = minetest.get_timeofday()
		if tod < 0.24 or tod > 0.76 then minetest.set_timeofday(0.3) end
	end)
end

-- Shallow iron for newly generated terrain (minetest_game only has it deep down).
minetest.register_ore({
	ore_type = "scatter", ore = "default:stone_with_iron", wherein = "default:stone",
	clust_scarcity = 9 * 9 * 9, clust_num_ores = 5, clust_size = 3, y_max = 5, y_min = -80,
})
