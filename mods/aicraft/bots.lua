-- AI players: bodies that look like human players, driven by the brain's
-- Voyager loop. They act on their own whenever the server is running.
local B = {}
aicraft.bots = B
local U = aicraft.util
local A = aicraft.actions
local V = aicraft.village
local S = aicraft.storage

B.DEFS = {
	{name = "Aria", skin = "aicraft_bot_aria.png", color = "#ff7070", model = "gpt-oss-120b"},
	{name = "Bex", skin = "aicraft_bot_bex.png", color = "#6ab4ff", model = "qwen3.8-27b"},
	{name = "Cody", skin = "aicraft_bot_cody.png", color = "#ffd24a", model = "gpt-oss-20b"},
}
B.list = {}
B.paused = false
local ACTION_TIMEOUT = 240

local function now() return minetest.get_us_time() / 1e6 end

---------------------------------------------------------------------------
-- Entity
---------------------------------------------------------------------------
minetest.register_entity("aicraft:bot", {
	initial_properties = {
		physical = true,
		collide_with_objects = true,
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
	end,
	on_step = function(self, dtime, moveresult)
		self._ground = moveresult and moveresult.touching_ground
		local blocked = false
		if moveresult and moveresult.collides then
			for _, c in ipairs(moveresult.collisions) do
				if c.axis ~= "y" then blocked = true end
			end
		end
		self._blocked = blocked
		-- never fall out of the world / stay drowned
		local p = self.object:get_pos()
		if p and p.y < -200 and self.botname and B.list[self.botname] then
			B.bring_near_players(B.list[self.botname])
		end
	end,
	on_rightclick = function(self, clicker)
		local bot = B.list[self.botname or ""]
		if bot and clicker and clicker:is_player() then B.show_mind(bot, clicker:get_player_name()) end
	end,
	on_punch = function(self, puncher)
		local bot = B.list[self.botname or ""]
		if bot and puncher and puncher:is_player() and now() > (bot.last_ouch or 0) + 5 then
			bot.last_ouch = now()
			aicraft.say(bot.name, bot.def.color, "Hey, careful! I'm working here.")
		end
		return true
	end,
})

---------------------------------------------------------------------------
-- State & persistence
---------------------------------------------------------------------------
local function save_bot(bot)
	local items = {}
	for i, s in ipairs(bot.inv:get_list("main")) do items[i] = s:to_string() end
	S:set_string("bot_inv_" .. bot.name, minetest.serialize(items))
	local p = bot.obj and bot.obj:get_pos()
	if p then S:set_string("bot_pos_" .. bot.name, minetest.pos_to_string(vector.round(p))) end
end

for _, def in ipairs(B.DEFS) do
	local inv = minetest.create_detached_inventory("aicraft_" .. def.name, {
		allow_move = function() return 0 end,
		allow_put = function() return 0 end,
		allow_take = function() return 0 end,
	})
	inv:set_size("main", 32)
	local saved = minetest.deserialize(S:get_string("bot_inv_" .. def.name))
	if saved then
		for i, s in ipairs(saved) do inv:set_stack("main", i, ItemStack(s)) end
	end
	B.list[def.name] = {
		name = def.name, def = def, inv = inv, queue = {}, results = nil,
		task = "", thought = "", action_label = "", status = "starting",
		next_think = 0, waiting = false, interrupted = false,
		home = minetest.string_to_pos(S:get_string("bot_pos_" .. def.name)),
	}
end

minetest.register_on_shutdown(function()
	for _, bot in pairs(B.list) do save_bot(bot) end
end)

function B.alive(bot)
	return bot.obj ~= nil and bot.obj:get_pos() ~= nil
end

local function short(s, n)
	s = tostring(s or "")
	return #s > n and s:sub(1, n - 3) .. "..." or s
end

function B.update_tag(bot)
	if not B.alive(bot) then return end
	local line = bot.status == "thinking" and "(thinking...)" or short(bot.task, 34)
	bot.obj:set_properties({nametag = bot.name .. " [AI]\n" .. line, nametag_color = bot.def.color})
end

---------------------------------------------------------------------------
-- Spawning near humans
---------------------------------------------------------------------------
local function nearest_player(pos)
	local best, bd
	for _, pl in ipairs(minetest.get_connected_players()) do
		local d = vector.distance(pl:get_pos(), pos)
		if not bd or d < bd then best, bd = pl, d end
	end
	return best, bd
end

function B.abort(bot, reason)
	bot.co = nil
	bot.queue = {}
	bot.action_label = ""
	bot.interrupted = true
	if bot.waiting then bot.discard_next = true end
	if B.alive(bot) then A.stop(bot) end
	bot.next_think = now() + 1
	if reason then minetest.log("action", "[aicraft] " .. bot.name .. " plan aborted: " .. reason) end
end

local function spawn(bot, pos)
	local obj = minetest.add_entity(pos, "aicraft:bot")
	if not obj then return false end
	obj:get_luaentity().botname = bot.name
	obj:set_properties({textures = {bot.def.skin}})
	bot.obj = obj
	bot.anim = nil
	A.set_anim(bot, "stand")
	A.puff(pos)
	B.update_tag(bot)
	return true
end

function B.bring_near_players(bot, player)
	local pl = player or select(1, nearest_player(bot.obj and bot.obj:get_pos() or {x = 0, y = 0, z = 0}))
	local center = pl and pl:get_pos() or (V.center and V.spawn_pos())
	if not center then return false end
	local spot = U.find_spawn_spot(center, 3, 7)
	if not spot then return false end
	if B.alive(bot) then
		A.puff(bot.obj:get_pos())
		bot.obj:set_pos(spot)
		A.puff(spot)
		return true   -- keep the current plan; actions re-target from the new spot
	end
	B.abort(bot)
	return spawn(bot, spot)
end

-- Keep each bot's map block loaded, so they keep playing with nobody nearby.
local function forceload(bot)
	local p = bot.obj:get_pos()
	local bp = vector.floor(vector.divide(p, 16))
	if bot.fl and vector.equals(bot.fl, bp) then return end
	if bot.fl then minetest.forceload_free_block(vector.multiply(bot.fl, 16), true) end
	minetest.forceload_block(p, true)
	bot.fl = bp
end

local manage_t = 0
local function manage()
	if not V.ready then return end
	local players = minetest.get_connected_players()
	for _, bot in pairs(B.list) do
		if not B.alive(bot) then
			if #players > 0 then
				B.bring_near_players(bot, players[math.random(#players)])
			else
				local c = bot.home or V.spawn_pos()
				if minetest.get_node_or_nil(c) then
					local spot = U.find_spawn_spot(c, 0, 6)
					if spot then spawn(bot, spot) end
				else
					minetest.forceload_block(c, true)
				end
			end
		else
			forceload(bot)
			if #players > 0 then
				local _, d = nearest_player(bot.obj:get_pos())
				if d and d > aicraft.leash then B.bring_near_players(bot) end
			end
		end
	end
end

minetest.register_on_joinplayer(function(player)
	for _, bot in pairs(B.list) do bot.next_think = 0 end
	minetest.after(3, function()
		if not player:is_player() then return end
		for _, bot in pairs(B.list) do
			if V.ready then B.bring_near_players(bot, player) end
		end
		minetest.chat_send_player(player:get_player_name(), minetest.colorize("#a0e0ff",
			"Welcome to the AI Village!\n" ..
			"- Talk to a villager: say their name in chat, right-click them, or chat near one.\n" ..
			"- Aria, Bex and Cody are AI players. Say their name in chat to talk or give orders,\n" ..
			"  e.g. \"Cody, bring me some apples\". Right-click one to see its mind and inventory.\n" ..
			"- Commands: /ai  /ai summon  /ai goal <name> <task>  /village\n" ..
			"- Live brain dashboard: " .. aicraft.brain_url) ..
			(aicraft.brain_online and "" or minetest.colorize("#ff8080",
				"\n[AI] Brain is OFFLINE - run ai_brain/run.sh")))
	end)
end)

---------------------------------------------------------------------------
-- Observation & the think/act loop
---------------------------------------------------------------------------
function B.observe(bot)
	local pos = bot.obj:get_pos()
	U.load_around(pos, 20)
	local rp = vector.round(pos)
	local others = {}
	for _, pl in ipairs(minetest.get_connected_players()) do
		local d = vector.distance(pl:get_pos(), pos)
		if d <= 40 then
			others[#others + 1] = {name = pl:get_player_name(), kind = "human player", dist = math.floor(d)}
		end
	end
	for name, b in pairs(B.list) do
		if b ~= bot and B.alive(b) then
			local d = vector.distance(b.obj:get_pos(), pos)
			if d <= 60 then
				others[#others + 1] = {name = name, kind = "AI player", dist = math.floor(d), task = b.task}
			end
		end
	end
	for _, vd in ipairs(aicraft.villagers.DEFS) do
		local o = aicraft.villagers.objs[vd.id]
		if o and o:get_pos() and vector.distance(o:get_pos(), pos) <= 30 then
			others[#others + 1] = {name = vd.name, kind = "villager " .. vd.profession,
				dist = math.floor(vector.distance(o:get_pos(), pos))}
		end
	end
	local light = minetest.get_natural_light({x = rp.x, y = rp.y + 1, z = rp.z}, 0.5) or 15
	return {
		bot = bot.name, pos = rp, inventory = U.inv_table(bot.inv), nearby = U.scan_nodes(pos, 20),
		others = others, time = aicraft.time_string(), chat = aicraft.chatlog,
		village_dist = V.dist(pos), underground = light < 8,
	}
end

local function think(bot)
	bot.waiting = true
	bot.status = "thinking"
	B.update_tag(bot)
	local obs = B.observe(bot)
	obs.results = bot.results
	obs.interrupted = bot.interrupted
	aicraft.post("/agent/step", obs, function(plan, err)
		bot.waiting = false
		if bot.discard_next then
			bot.discard_next = false
			bot.next_think = 0
			return
		end
		if not plan then
			bot.status = "brain offline"
			bot.task = "waiting for the AI brain"
			bot.thought = err or ""
			bot.next_think = now() + 15
			B.update_tag(bot)
			return
		end
		bot.results = {}
		bot.interrupted = false
		if plan.report and plan.report ~= "" then
			aicraft.say(bot.name, bot.def.color, plan.report)   -- "Done, singleplayer!" / "Sorry, ..."
		end
		bot.task = plan.task or "?"
		bot.thought = plan.thought or ""
		bot.queue = type(plan.actions) == "table" and plan.actions or {}
		local dup = false
		for _, a in ipairs(bot.queue) do
			if type(a) == "table" and a.type == "say" and a.text == plan.say then dup = true end
		end
		if plan.say and plan.say ~= "" and not dup then
			table.insert(bot.queue, 1, {type = "say", text = plan.say})
		end
		bot.plan_len = #bot.queue
		bot.status = "acting"
		B.update_tag(bot)
	end)
end

local function describe(act)
	local arg = act.target or act.item or act.structure or act.player or act.text or ""
	if type(arg) == "table" then arg = minetest.pos_to_string(arg) end
	local s = tostring(act.type) .. " " .. tostring(arg)
	if act.count then s = s .. " x" .. tostring(act.count) end
	return short(s, 60)
end

local function start_action(bot, act)
	local fn = type(act) == "table" and A[act.type]
	bot.action_label = type(act) == "table" and describe(act) or "?"
	if not fn or act.type == "set_anim" or act.type == "stop" then
		table.insert(bot.results, {action = bot.action_label, ok = false, msg = "unknown action"})
		return
	end
	bot.act_started = now()
	bot.co = coroutine.create(function()
		local ok, msg = fn(bot, act)
		bot.last = {ok = ok and true or false, msg = tostring(msg or "")}
	end)
end

local function finish_action(bot, ok, msg)
	minetest.log("action", "[aicraft] " .. bot.name .. ": " .. bot.action_label .. " -> " ..
		(ok and "OK " or "FAIL ") .. tostring(msg))
	table.insert(bot.results, {action = bot.action_label, ok = ok, msg = msg})
	bot.co = nil
	if not ok then
		-- Voyager style: stop the plan at the first error and let the brain re-plan with the critique
		bot.queue = {}
	end
	if #bot.queue == 0 then
		bot.action_label = ""
		bot.next_think = now() + 6
	end
end

local function tick(bot, dtime)
	if bot.co then
		if now() - bot.act_started > ACTION_TIMEOUT then
			A.stop(bot)
			finish_action(bot, false, "action timed out")
			return
		end
		local ok, err = coroutine.resume(bot.co, dtime)
		if not ok then
			minetest.log("warning", "[aicraft] " .. bot.name .. " action error: " .. tostring(err))
			if B.alive(bot) then A.stop(bot) end
			finish_action(bot, false, "internal error")
		elseif coroutine.status(bot.co) == "dead" then
			local r = bot.last or {ok = false, msg = "?"}
			finish_action(bot, r.ok, r.msg)
		end
	elseif #bot.queue > 0 then
		start_action(bot, table.remove(bot.queue, 1))
	elseif not bot.waiting and now() >= bot.next_think and (not aicraft.idle_when_empty
			or #minetest.get_connected_players() > 0) then
		think(bot)
	else
		-- idle: look at a nearby human
		local pos = bot.obj:get_pos()
		local pl, d = nearest_player(pos)
		if pl and d < 6 then A.face(bot, pl:get_pos()) end
		A.stop(bot)
	end
end

local save_t = 0
minetest.register_globalstep(function(dtime)
	manage_t = manage_t + dtime
	if manage_t > 2 then
		manage_t = 0
		manage()
	end
	save_t = save_t + dtime
	if save_t > 20 then
		save_t = 0
		for _, bot in pairs(B.list) do save_bot(bot) end
	end
	if B.paused then return end
	for _, bot in pairs(B.list) do
		if B.alive(bot) then tick(bot, dtime) end
	end
end)

---------------------------------------------------------------------------
-- Talking to a bot
---------------------------------------------------------------------------
-- speaker = a human player name or another bot's name
function B.handle_chat(bot, speaker, message)
	if bot.chatting then return end
	bot.chatting = true
	local other = B.list[speaker]
	local spos
	if other and B.alive(other) then
		spos = other.obj:get_pos()
	else
		local pl = minetest.get_player_by_name(speaker)
		spos = pl and pl:get_pos()
	end
	if spos and B.alive(bot) and vector.distance(spos, bot.obj:get_pos()) < 16 then A.face(bot, spos) end
	aicraft.post("/agent/chat", {bot = bot.name, player = speaker, message = message,
		inventory = U.inv_table(bot.inv), recent_chat = aicraft.chatlog}, function(res, err)
		bot.chatting = false
		if not res then
			if not other then
				minetest.chat_send_player(speaker, minetest.colorize("#ff8080", "[AI] " .. tostring(err)))
			end
			return
		end
		aicraft.say(bot.name, bot.def.color, res.reply or "...")   -- replies never trigger further replies
		if res.order and res.order ~= "" then
			B.abort(bot, "order from " .. speaker)
			bot.task = "Order: " .. res.order
			B.update_tag(bot)
		end
	end)
end

-- When a bot says something that names another bot, that bot answers (with cooldowns
-- so two bots can't ping-pong forever or burn the free API quota).
local last_bot_chat = {}
function B.on_bot_said(bot, text)
	local low = text:lower()
	for name, other in pairs(B.list) do
		if other ~= bot and B.alive(other) and low:find("%f[%w]" .. name:lower() .. "%f[%W]") then
			local key = bot.name .. ">" .. name
			if now() - (last_bot_chat[key] or -1e9) > 45 and now() - (last_bot_chat[name] or -1e9) > 20 then
				last_bot_chat[key], last_bot_chat[name] = now(), now()
				minetest.after(1.5, function() B.handle_chat(other, bot.name, text) end)
			end
		end
	end
end

---------------------------------------------------------------------------
-- "See its mind" panel
---------------------------------------------------------------------------
function B.show_mind(bot, pname)
	local E = minetest.formspec_escape
	local queue = {}
	for i, a in ipairs(bot.queue) do
		if i > 6 then break end
		queue[#queue + 1] = describe(a)
	end
	local last = bot.results and bot.results[#bot.results]
	local text = "TASK: " .. (bot.task ~= "" and bot.task or "-") ..
		"\n\nTHOUGHT: " .. (bot.thought ~= "" and bot.thought or "-") ..
		"\n\nDOING NOW: " .. (bot.action_label ~= "" and bot.action_label or bot.status) ..
		"\nNEXT: " .. (#queue > 0 and table.concat(queue, ", ") or "-") ..
		(last and ("\nLAST RESULT: " .. (last.ok and "OK " or "FAILED ") .. tostring(last.msg)) or "")
	local fs = "formspec_version[4]size[10.8,11]" ..
		"style_type[label;font_size=*1.3]" ..
		"label[0.4,0.55;" .. E(bot.name .. "  - AI player (Groq " .. bot.def.model .. ")") .. "]" ..
		"style_type[label;font_size=*1]" ..
		"textarea[0.4,1.0;10,4.4;;;" .. E(text) .. "]" ..
		"label[0.4,5.8;Inventory]" ..
		"list[detached:aicraft_" .. bot.name .. ";main;0.4,6.1;8,4;]" ..
		"button_exit[8.4,0.2;2,0.7;close;Close]"
	minetest.show_formspec(pname, "aicraft:mind", fs)
end
