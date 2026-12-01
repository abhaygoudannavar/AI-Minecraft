-- Chat routing and /ai commands.
local B = aicraft.bots
local VL = aicraft.villagers
local U = aicraft.util

local function mentioned(bots, lower)
	local hits = {}
	for name, bot in pairs(bots) do
		if lower:find("%f[%w]" .. name:lower() .. "%f[%W]") then hits[#hits + 1] = bot end
	end
	local group = false
	for _, w in ipairs({"everyone", "everybody", "bots", "guys", "you all", "all of you", "y'all", "team"}) do
		if lower:find("%f[%w]" .. w:gsub("'", "%%'") .. "%f[%W]") then group = true break end
	end
	if #hits == 0 and (group or lower:find("all bots")) then
		for _, bot in pairs(bots) do hits[#hits + 1] = bot end
	end
	return hits
end

minetest.register_on_chat_message(function(name, message)
	if message:sub(1, 1) == "/" then return false end
	aicraft.log_chat(name, message)
	local hits = mentioned(B.list, message:lower())
	if #hits > 0 then
		for _, bot in ipairs(hits) do B.handle_chat(bot, name, message) end
		return false
	end
	-- A villager addressed by name answers wherever they are ("hi old tom");
	-- otherwise the nearest villager within earshot does.
	local vid = VL.named_in(message)
	if not vid then
		local pl = minetest.get_player_by_name(name)
		vid = pl and VL.nearest(pl:get_pos(), 8)
	end
	if vid then VL.talk(vid, name, message) end
	return false
end)

local function find_bot(n)
	for name, bot in pairs(B.list) do
		if name:lower() == tostring(n):lower() then return bot end
	end
end

minetest.register_chatcommand("ai", {
	params = "[summon | pause | resume | goal <name> <task> | inv <name> | restock]",
	description = "Show or control the AI players",
	func = function(name, param)
		local cmd, rest = param:match("^(%S*)%s*(.*)$")
		if cmd == "" or cmd == "status" then
			local lines = {"AI brain: " .. (aicraft.brain_online and "online" or "OFFLINE") .. " (" .. aicraft.brain_url .. ")"}
			for _, def in ipairs(B.DEFS) do
				local bot = B.list[def.name]
				local where = B.alive(bot) and minetest.pos_to_string(vector.round(bot.obj:get_pos())) or "not spawned"
				lines[#lines + 1] = string.format("%s [%s] %s - %s | doing: %s", def.name, def.model, where,
					bot.task ~= "" and bot.task or bot.status, bot.action_label ~= "" and bot.action_label or bot.status)
			end
			return true, table.concat(lines, "\n")
		elseif cmd == "summon" then
			local pl = minetest.get_player_by_name(name)
			for _, bot in pairs(B.list) do B.bring_near_players(bot, pl) end
			return true, "AI players summoned."
		elseif cmd == "pause" then
			B.paused = true
			for _, bot in pairs(B.list) do if B.alive(bot) then aicraft.actions.stop(bot) end end
			return true, "AI players paused."
		elseif cmd == "resume" then
			B.paused = false
			return true, "AI players resumed."
		elseif cmd == "goal" then
			local bn, task = rest:match("^(%S+)%s+(.+)$")
			local bot = bn and find_bot(bn)
			if not bot then return false, "Usage: /ai goal <Aria|Bex|Cody> <task>" end
			B.handle_chat(bot, name, bot.name .. ", please do this now: " .. task)
			return true, "Asked " .. bot.name .. ": " .. task
		elseif cmd == "restock" then
			if not minetest.check_player_privs(name, {server = true}) then
				return false, "Only the server admin can restock the land."
			end
			aicraft.resources.restock(true, function(report)
				minetest.chat_send_player(name, minetest.colorize("#a0ffa0", "[AI Minecraft] Restocked: " .. report))
			end)
			return true, "Restocking trees, berry bushes and iron around the village..."
		elseif cmd == "inv" then
			local bot = find_bot(rest)
			if not bot then return false, "Usage: /ai inv <name>" end
			return true, bot.name .. ": " .. U.inv_summary(bot.inv)
		end
		return false, "Unknown subcommand. Try /ai, /ai summon, /ai pause, /ai resume, /ai goal <name> <task>, /ai restock"
	end,
})
