-- Villagers: they do daily work (farming, smithing, reading, baking, patrolling),
-- take breaks at the well where they chat with each other, and talk to players
-- through the Groq brain. Right-click to talk, or type in chat near one.
local VL = {}
aicraft.villagers = VL
local U = aicraft.util
local V = aicraft.village

VL.DEFS = {
	{id = "rhea", name = "Captain Rhea", profession = "guard", skin = "aicraft_villager_guard.png", home = {x = 3, z = -3}, color = "#90caf9"},
	{id = "tom", name = "Old Tom", profession = "farmer", skin = "aicraft_villager_farmer.png", home = {x = 2, z = 10}, color = "#aed581"},
	{id = "greta", name = "Greta", profession = "blacksmith", skin = "aicraft_villager_blacksmith.png", home = {x = -12, z = 7}, color = "#ff8a65"},
	{id = "elm", name = "Professor Elm", profession = "librarian", skin = "aicraft_villager_librarian.png", home = {x = -12, z = -7}, color = "#ce93d8"},
	{id = "milo", name = "Milo", profession = "baker", skin = "aicraft_villager_baker.png", home = {x = 12, z = -7}, color = "#fff59d"},
}
local BY_ID = {}
for _, d in ipairs(VL.DEFS) do BY_ID[d.id] = d end
VL.objs = {}  -- id -> ObjectRef

local function now() return minetest.get_us_time() / 1e6 end

-- village-relative {x, z} -> world position (standing level)
local function wpos(off, dy)
	return {x = V.center.x + off[1], y = V.center.y + (dy or 1), z = V.center.z + off[2]}
end

local function set_anim(self, name)
	if self._anim ~= name then
		self._anim = name
		self.object:set_animation(U.ANIM[name], name == "mine" and 25 or 30, 0, true)
	end
end

local function face(obj, target)
	local p = obj:get_pos()
	if p and target then
		obj:set_yaw(minetest.dir_to_yaw({x = target.x - p.x, y = 0, z = target.z - p.z}))
	end
end

local function set_label(self, label)
	local def = BY_ID[self.vid or ""]
	if not def or self._label == label then return end
	self._label = label
	self.object:set_properties({nametag = def.name .. (label and label ~= "" and ("\n(" .. label .. ")") or "")})
end

---------------------------------------------------------------------------
-- Work effects
---------------------------------------------------------------------------
local function swap_furnace(off, active)
	local p = wpos(off)
	local n = minetest.get_node(p)
	local want = active and "default:furnace_active" or "default:furnace"
	if n.name:find("^default:furnace") and n.name ~= want then
		minetest.swap_node(p, {name = want, param2 = n.param2})
	end
end

local function sparks(off, secs)
	local p = wpos(off)
	minetest.add_particlespawner({
		amount = math.floor(secs * 6), time = secs,
		minpos = {x = p.x - 0.3, y = p.y + 0.5, z = p.z - 0.3}, maxpos = {x = p.x + 0.3, y = p.y + 0.6, z = p.z + 0.3},
		minvel = {x = -1.5, y = 1.5, z = -1.5}, maxvel = {x = 1.5, y = 3, z = 1.5},
		minacc = {x = 0, y = -9, z = 0}, maxacc = {x = 0, y = -9, z = 0},
		minexptime = 0.3, maxexptime = 0.7, minsize = 0.5, maxsize = 1.2,
		texture = "default_mese_crystal.png^[colorize:#ffa020:200", glow = 14,
	})
	for i = 0, math.floor(secs) - 1 do
		minetest.after(i, function()
			minetest.sound_play("default_dig_metal", {pos = p, max_hear_distance = 14, gain = 0.5}, true)
		end)
	end
end

local function harvest(off)
	local p = wpos(off)
	if minetest.get_node(p).name == "farming:wheat_8" then
		minetest.add_particlespawner({
			amount = 12, time = 0.3, minpos = vector.subtract(p, 0.4), maxpos = vector.add(p, 0.4),
			minvel = {x = -1, y = 1, z = -1}, maxvel = {x = 1, y = 2, z = 1},
			minacc = {x = 0, y = -9, z = 0}, maxacc = {x = 0, y = -9, z = 0},
			minexptime = 0.5, maxexptime = 1, minsize = 1, maxsize = 2, node = {name = "farming:wheat_8"},
		})
		minetest.set_node(p, {name = "farming:wheat_1", param2 = 3})
		minetest.get_node_timer(p):start(math.random(166, 286))   -- regrows like a planted seed
		minetest.sound_play("default_dig_snappy", {pos = p, max_hear_distance = 12}, true)
	end
end

local bread_given = {}
local function offer_bread(self)
	if not minetest.registered_items["farming:bread"] then return end
	local pos = self.object:get_pos()
	for _, pl in ipairs(minetest.get_connected_players()) do
		local n = pl:get_player_name()
		if vector.distance(pl:get_pos(), pos) < 7 and now() - (bread_given[n] or -1e9) > 300 then
			bread_given[n] = now()
			pl:get_inventory():add_item("main", "farming:bread")
			aicraft.say("Milo", BY_ID.milo.color, "Fresh bread, straight from the oven! Take one, " .. n .. ", on the house!")
			return
		end
	end
end

---------------------------------------------------------------------------
-- Jobs: each returns the next task {spot, face, secs, anim, label, on_start, on_end}
---------------------------------------------------------------------------
local function T(spot, facing, secs, anim, label, on_start, on_end)
	return {spot = spot, face = facing, secs = secs, anim = anim, label = label, on_start = on_start, on_end = on_end}
end

local JOBS = {}

JOBS.guard = function(st)
	local pts = {{3, -8}, {-8, -3}, {-3, 8}, {8, 3}, {0, -17}, {-17, 0}, {0, 17}, {17, 0}}
	st.i = (st.i or 0) % #pts + 1
	return T(pts[st.i], nil, 3, "stand", "on patrol")
end

JOBS.farmer = function()
	local cells, ripe = {}, {}
	for _, x in ipairs({3, 4, 6, 7}) do
		for z = 8, 18 do
			cells[#cells + 1] = {x, z}
			if minetest.get_node(wpos({x, z})).name == "farming:wheat_8" then ripe[#ripe + 1] = {x, z} end
		end
	end
	local c = #ripe > 0 and ripe[math.random(#ripe)] or cells[math.random(#cells)]
	local stand = {c[1] <= 4 and 2 or 8, c[2]}
	if #ripe > 0 then
		return T(stand, c, 4, "mine", "harvesting wheat", nil, function() harvest(c) end)
	end
	return T(stand, c, 5, "mine", "tending the crops")
end

JOBS.blacksmith = function()
	local r = math.random(3)
	if r == 1 then
		return T({-14, 13}, {-14, 14}, 9, "mine", "smelting iron",
			function() swap_furnace({-14, 14}, true) end, function() swap_furnace({-14, 14}, false) end)
	elseif r == 2 then
		return T({-10, 13}, {-10, 14}, 8, "mine", "hammering at the anvil", function() sparks({-10, 14}, 8) end)
	end
	return T({-11, 13}, {-11, 14}, 4, "stand", "sorting tools")
end

JOBS.librarian = function()
	if math.random(4) == 1 then
		return T({-3, -4}, {0, 0}, 10, "stand", "lecturing at the plaza")
	end
	local x = math.random(-14, -10)
	return T({x, -13}, {x, -14}, 8, "stand", "reading books")
end

JOBS.baker = function()
	local r = math.random(4)
	if r == 1 then
		return T({10, -13}, {10, -14}, 9, "mine", "baking bread",
			function() swap_furnace({10, -14}, true) end, function() swap_furnace({10, -14}, false) end)
	elseif r == 2 then
		return T({14, -13}, {14, -14}, 4, "mine", "storing bread")
	elseif r == 3 then
		return T({0, -2}, {0, 0}, 5, "mine", "fetching water")
	end
	return T({3, -4}, nil, 10, "stand", "selling bread", offer_bread)
end

local BREAK_SPOTS = {{3, -3}, {-3, -3}, {3, 3}, {-3, 3}, {2, -4}, {-2, 4}, {4, 2}, {-4, -2}}

local function next_task(self, def)
	self._st = self._st or {}
	self._done = (self._done or 0) + 1
	if self._done % math.random(4, 6) == 0 then
		return T(BREAK_SPOTS[math.random(#BREAK_SPOTS)], {0, 0}, math.random(20, 30), "stand", "on a break at the well")
	end
	return (JOBS[def.profession] or JOBS.guard)(self._st)
end

---------------------------------------------------------------------------
-- Movement with pathfinding
---------------------------------------------------------------------------
local function set_goal(self, goal)
	self.goal = goal
	local feet = U.feet(self.object)
	self.path = minetest.find_path(feet, goal, 40, 1, 2, "A*_noprefetch")
	self.pi = 2
	self.stuck, self.check_t, self.last_pos = 0, 0, nil
end

-- returns true when arrived
local function move_step(self, dtime, moveresult)
	local obj = self.object
	local pos = obj:get_pos()
	local goal = self.goal
	local fp = {x = pos.x, y = pos.y + 0.5, z = pos.z}
	local v = obj:get_velocity()
	if U.hdist(pos, goal) < 0.45 and math.abs(fp.y - goal.y) < 1.6 then
		obj:set_velocity({x = 0, y = v.y, z = 0})
		return true
	end
	local wp = goal
	if self.path then
		while self.path[self.pi] and U.hdist(pos, self.path[self.pi]) < 0.4
				and math.abs(fp.y - self.path[self.pi].y) < 1.1 do
			self.pi = self.pi + 1
		end
		wp = self.path[self.pi] or goal
	end
	local dx, dz = wp.x - pos.x, wp.z - pos.z
	local len = math.sqrt(dx * dx + dz * dz)
	local blocked = false
	if moveresult and moveresult.collides then
		for _, c in ipairs(moveresult.collisions) do
			if c.axis ~= "y" then blocked = true end
		end
	end
	local vy = v.y
	if ((wp.y - fp.y > 0.5) or blocked) and moveresult and moveresult.touching_ground then vy = 6.5 end
	local speed = 1.8
	if len > 0.05 then
		obj:set_velocity({x = dx / len * speed, y = vy, z = dz / len * speed})
		obj:set_yaw(minetest.dir_to_yaw({x = dx, y = 0, z = dz}))
	end
	set_anim(self, "walk")
	self.check_t = self.check_t + dtime
	if self.check_t > 2 then
		if self.last_pos and vector.distance(pos, self.last_pos) < 0.3 then
			self.stuck = self.stuck + 1
			if self.stuck >= 3 then
				obj:set_pos({x = goal.x, y = goal.y - 0.5, z = goal.z})   -- rare fallback
				self.stuck = 0
			else
				set_goal(self, goal)
			end
		else
			self.stuck = 0
		end
		self.last_pos, self.check_t = pos, 0
	end
	return false
end

---------------------------------------------------------------------------
-- Entity
---------------------------------------------------------------------------
local GRUMBLES = {"Hey! Watch it!", "Ow! What was that for?", "Do that again and I'll call the guard!",
	"Is that how you greet people where you come from?"}

minetest.register_entity("aicraft:villager", {
	initial_properties = {
		physical = true,
		collide_with_objects = false,   -- villagers never block each other in doorways
		collisionbox = {-0.3, 0.0, -0.3, 0.3, 1.7, 0.3},
		selectionbox = {-0.3, 0.0, -0.3, 0.3, 1.7, 0.3},
		visual = "mesh",
		mesh = "character.b3d",
		textures = {"character.png"},
		stepheight = 0.6,
		makes_footstep_sound = true,
		static_save = false,
		hp_max = 20,
	},

	on_activate = function(self)
		self.object:set_armor_groups({immortal = 1})
		self.object:set_acceleration({x = 0, y = -9.81, z = 0})
		set_anim(self, "stand")
	end,

	on_step = function(self, dtime, moveresult)
		local def = BY_ID[self.vid or ""]
		if not def or not V.center then return end
		local obj = self.object
		local pos = obj:get_pos()
		local v = obj:get_velocity()

		-- talking (to a player or another villager): stand still, face them
		if self.talk_until and now() < self.talk_until then
			local target = self.talk_obj and self.talk_obj:get_pos()
			if not target and self.talk_to then
				local pl = minetest.get_player_by_name(self.talk_to)
				target = pl and pl:get_pos()
			end
			if target then face(obj, target) end
			obj:set_velocity({x = 0, y = v.y, z = 0})
			set_anim(self, "stand")
			return
		elseif self.talk_until then
			self.talk_until, self.talk_obj, self.talk_to = nil, nil, nil
			if self.task then set_goal(self, wpos(self.task.spot)) end
		end

		if vector.distance(pos, V.center) > 45 then
			local h = wpos({def.home.x, def.home.z})
			obj:set_pos({x = h.x, y = h.y - 0.5, z = h.z})
			self.task = nil
			return
		end

		-- watchdog: a task can never freeze a villager
		if self.task and now() - (self.task_started or 0) > (self.task.secs or 5) + 45 then
			local spot = wpos(self.task.spot)
			obj:set_pos({x = spot.x, y = spot.y - 0.5, z = spot.z})
			if self.task.on_end then self.task.on_end(self) end
			self.task = nil
		end

		if not self.task then
			self.task = next_task(self, def)
			self.task_started = now()
			self.phase = "move"
			set_goal(self, wpos(self.task.spot))
			set_label(self, self.task.label)
		end

		local task = self.task
		if self.phase == "move" then
			if move_step(self, dtime, moveresult) then
				self.phase = "work"
				self.wt = task.secs
				if task.face then face(obj, wpos(task.face)) end
				set_anim(self, task.anim or "stand")
				if task.on_start then task.on_start(self) end
			end
		else
			obj:set_velocity({x = 0, y = v.y, z = 0})
			self.wt = self.wt - dtime
			if task.face then face(obj, wpos(task.face)) end
			if self.wt <= 0 then
				if task.on_end then task.on_end(self) end
				set_anim(self, "stand")
				self.task = nil
			end
		end
	end,

	on_rightclick = function(self, clicker)
		if clicker and clicker:is_player() then VL.open_talk(self.vid, clicker) end
	end,

	on_punch = function(self, puncher)
		local def = BY_ID[self.vid or ""]
		if def and puncher and puncher:is_player() and now() > (self._ouch or 0) + 3 then
			self._ouch = now()
			aicraft.say(def.name, def.color, GRUMBLES[math.random(#GRUMBLES)])
		end
		return true
	end,
})

function VL.activity(vid)
	local o = VL.objs[vid]
	local e = o and o:get_luaentity()
	return e and e._label or nil
end

---------------------------------------------------------------------------
-- Conversation with players
---------------------------------------------------------------------------
function VL.adventurer_context()
	local list = {}
	for name, bot in pairs(aicraft.bots.list or {}) do
		if bot.task and bot.task ~= "" then list[#list + 1] = name .. ": " .. bot.task end
	end
	return list
end

local function neighbours_context(except)
	local list = {}
	for _, d in ipairs(VL.DEFS) do
		local a = VL.activity(d.id)
		if d.id ~= except and a then list[#list + 1] = d.name .. " is " .. a end
	end
	return list
end

function VL.talk(vid, pname, message, tries)
	local def = BY_ID[vid]
	local obj = VL.objs[vid]
	if not def then return end
	local le = obj and obj:get_luaentity()
	if le then
		if le.busy then
			-- mid-conversation (with you or the other villagers): answer as soon as they're free
			tries = (tries or 0) + 1
			if tries == 1 then
				minetest.chat_send_player(pname, minetest.colorize("#c0c0c0",
					def.name .. " is busy talking - they'll answer you in a moment."))
			end
			if tries <= 10 then minetest.after(3, VL.talk, vid, pname, message, tries) end
			return
		end
		le.busy = true
		le.talk_to, le.talk_obj = pname, nil
		le.talk_until = now() + 25
		obj:set_properties({nametag = def.name .. "\n(thinking...)"})
	end
	local player = minetest.get_player_by_name(pname)
	local wielded = player and player:get_wielded_item()
	aicraft.post("/villager/chat", {
		id = vid, name = def.name, profession = def.profession, player = pname, message = message,
		context = {
			time = aicraft.time_string(),
			activity = le and le._label or nil,
			wielded = wielded and not wielded:is_empty() and wielded:get_short_description() or nil,
			adventurers = VL.adventurer_context(),
			neighbours = neighbours_context(vid),
		},
	}, function(res, err)
		local o = VL.objs[vid]
		local e = o and o:get_luaentity()
		if e then
			e.busy = false
			e.talk_until = now() + 10
			local lbl = e._label
			e._label = nil
			set_label(e, lbl)
		end
		if res and res.reply then
			aicraft.say(def.name, def.color, res.reply)
		else
			minetest.chat_send_player(pname, minetest.colorize("#ff8080", "[AI] " .. (err or "no reply") ..
				" - start it with: ai_brain/run.sh"))
		end
	end)
end

function VL.open_talk(vid, player)
	local def = BY_ID[vid or ""]
	if not def then return end
	local fs = "formspec_version[4]size[10,3.4]" ..
		"label[0.4,0.5;" .. minetest.formspec_escape("Talk to " .. def.name .. " the " .. def.profession) .. "]" ..
		"field[0.4,1.0;9.2,0.8;msg;;]field_close_on_enter[msg;true]" ..
		"button_exit[3.5,2.2;3,0.8;send;Say]"
	minetest.show_formspec(player:get_player_name(), "aicraft:talk:" .. vid, fs)
end

minetest.register_on_player_receive_fields(function(player, formname, fields)
	local vid = formname:match("^aicraft:talk:(.+)$")
	if not vid then return false end
	local msg = (fields.msg or ""):gsub("^%s+", ""):gsub("%s+$", "")
	if msg ~= "" and (fields.send or fields.key_enter_field == "msg") then
		local pname = player:get_player_name()
		minetest.chat_send_all("<" .. pname .. "> " .. msg)
		aicraft.log_chat(pname, msg)
		VL.talk(vid, pname, msg)
	end
	return true
end)

-- Villager whose name (or first/last name, e.g. "Tom", "Elm", "Rhea") is in the message.
function VL.named_in(message)
	local low = " " .. message:lower():gsub("[^%w]+", " ") .. " "
	for _, d in ipairs(VL.DEFS) do
		local full = d.name:lower():gsub("[^%w]+", " ")
		if low:find(" " .. full .. " ", 1, true) then return d.id end
	end
	for _, d in ipairs(VL.DEFS) do
		for w in d.name:lower():gmatch("%w+") do
			-- skip titles so "professor"/"captain"/"old" alone don't match
			if #w > 2 and w ~= "old" and w ~= "professor" and w ~= "captain"
					and low:find(" " .. w .. " ", 1, true) then
				return d.id
			end
		end
	end
end

function VL.nearest(pos, radius)
	local best, bd
	for vid, obj in pairs(VL.objs) do
		local p = obj:get_pos()
		if p then
			local d = vector.distance(p, pos)
			if d <= radius and (not bd or d < bd) then best, bd = vid, d end
		end
	end
	return best
end

---------------------------------------------------------------------------
-- Villagers chatting with each other (only when a human is around to see it)
---------------------------------------------------------------------------
local next_smalltalk = now() + 60
local function smalltalk(force)
	if not V.center then return end
	local watched = force or false
	for _, pl in ipairs(minetest.get_connected_players()) do
		if vector.distance(pl:get_pos(), V.center) < 40 then watched = true end
	end
	if not watched then return end
	-- prefer two villagers on a break, otherwise any two that are close together
	local cands = {}
	for _, d in ipairs(VL.DEFS) do
		local o = VL.objs[d.id]
		local e = o and o:get_luaentity()
		if e and not e.busy and not (e.talk_until and now() < e.talk_until) then
			cands[#cands + 1] = {def = d, obj = o, ent = e, brk = (e._label or ""):find("break") ~= nil}
		end
	end
	if #cands < 2 then return end
	table.sort(cands, function(a, b) return (a.brk and 1 or 0) > (b.brk and 1 or 0) end)
	local a, b = cands[1], cands[2]
	if not (a.brk and b.brk) then
		local best
		for i = 1, #cands do
			for j = i + 1, #cands do
				local d = vector.distance(cands[i].obj:get_pos(), cands[j].obj:get_pos())
				if d < 14 and (not best or d < best) then best, a, b = d, cands[i], cands[j] end
			end
		end
		if not best then return end
	end
	for _, x in ipairs({{a, b}, {b, a}}) do
		x[1].ent.busy = true
		x[1].ent.talk_obj = x[2].obj
		x[1].ent.talk_until = now() + 30
	end
	aicraft.post("/villager/smalltalk", {
		a = {id = a.def.id, name = a.def.name, profession = a.def.profession, activity = a.ent._label},
		b = {id = b.def.id, name = b.def.name, profession = b.def.profession, activity = b.ent._label},
		context = {time = aicraft.time_string(), adventurers = VL.adventurer_context()},
	}, function(res)
		local lines = res and type(res.lines) == "table" and res.lines or {}
		for i, line in ipairs(lines) do
			minetest.after((i - 1) * 4, function()
				local spk = line.speaker == b.def.name and b.def or a.def
				aicraft.say(spk.name, spk.color, tostring(line.text or ""))
			end)
		end
		minetest.after(#lines * 4 + 1, function()
			for _, x in ipairs({a, b}) do
				if x.ent.object:get_pos() then
					x.ent.busy = false
					x.ent.talk_until = now()
				end
			end
		end)
	end)
end

---------------------------------------------------------------------------
-- Keep villagers alive while their area is loaded
---------------------------------------------------------------------------
VL.smalltalk = smalltalk

local t = 0
minetest.register_globalstep(function(dtime)
	t = t + dtime
	if t < 2 or not V.ready then return end
	t = 0
	if now() > next_smalltalk then
		next_smalltalk = now() + math.random(120, 180)
		smalltalk()
	end
	for _, def in ipairs(VL.DEFS) do
		local obj = VL.objs[def.id]
		if not (obj and obj:get_pos()) then
			local home = wpos({def.home.x, def.home.z})
			if minetest.get_node_or_nil(home) then
				local spot = U.standable(home) and {x = home.x, y = home.y - 0.5, z = home.z}
					or U.find_spawn_spot(home, 0, 3)
				if spot then
					local o = minetest.add_entity(spot, "aicraft:villager")
					if o then
						local le = o:get_luaentity()
						le.vid = def.id
						o:set_properties({textures = {def.skin}, nametag = def.name, nametag_color = def.color})
						VL.objs[def.id] = o
					end
				end
			end
		end
	end
end)
