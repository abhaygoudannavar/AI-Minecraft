-- Chat routing and /ai commands.
local B = aicraft.bots
local VL = aicraft.villagers
local U = aicraft.util

local function mentioned(bots, lower)
	local hits = {}
	for name, bot in pairs(bots) do
		if lower:find("%f[%w]" .. name:lower() .. "%f[%W]") then hits[#hits + 1] = bot end
	end
	if #hits == 0 and (lower:find("%f[%w]everyone%f[%W]") or lower:find("all bots") or lower:find("%f[%w]bots%f[%W]")) then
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
	local pl = minetest.get_player_by_name(name)
	local vid = pl and VL.nearest(pl:get_pos(), 8)
	if vid then VL.talk(vid, name, message) end
	return false
end)

local function find_bot(n)
	for name, bot in pairs(B.list) do
		if name:lower() == tostring(n):lower() then return bot end
	end
end

minetest.register_chatcommand("ai", {
	params = "[summon | pause | resume | goal <name> <task> | inv <name>]",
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
		elseif cmd == "inv" then
			local bot = find_bot(rest)
			if not bot then return false, "Usage: /ai inv <name>" end
			return true, bot.name .. ": " .. U.inv_summary(bot.inv)
		end
		return false, "Unknown subcommand. Try /ai, /ai summon, /ai pause, /ai resume, /ai goal <name> <task>"
	end,
})
