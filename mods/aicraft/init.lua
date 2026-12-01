-- aicraft: the AI Minecraft mod (talking villagers + autonomous AI players).
--   * village.lua   builds a demo village at a flat grassland spot near spawn
--   * villagers.lua villagers that talk through the Groq brain
--   * bots.lua      AI players (Voyager-style) that live and act on their own
--   * resources.lua replants trees/berry bushes and tops up iron around the village
aicraft = {}

local modpath = minetest.get_modpath("aicraft")
aicraft.storage = minetest.get_mod_storage()
aicraft.brain_url = minetest.settings:get("aicraft.brain_url") or "http://127.0.0.1:8100"
aicraft.always_day = minetest.settings:get_bool("aicraft.always_day", true)
-- Free-tier friendly: AI players rest (no LLM calls) while no human is online
aicraft.idle_when_empty = minetest.settings:get_bool("aicraft.idle_when_empty", true)
aicraft.leash = tonumber(minetest.settings:get("aicraft.leash")) or 64

local http = minetest.request_http_api()
if not http then
	minetest.log("warning", "[aicraft] HTTP is disabled. Add 'secure.http_mods = aicraft' to minetest.conf")
end
aicraft.brain_online = false

function aicraft.post(path, data, callback)
	if not http then
		callback(nil, "HTTP disabled (add aicraft to secure.http_mods)")
		return
	end
	local body, err = minetest.write_json(data)
	if not body then
		callback(nil, "could not encode request: " .. tostring(err))
		return
	end
	http.fetch({
		url = aicraft.brain_url .. path,
		method = "POST",
		data = body,
		extra_headers = {"Content-Type: application/json"},
		timeout = 90,
	}, function(res)
		if res.succeeded and res.code == 200 then
			aicraft.brain_online = true
			local parsed = minetest.parse_json(res.data)
			if parsed then callback(parsed) else callback(nil, "bad reply from brain") end
		else
			aicraft.brain_online = false
			callback(nil, "AI brain unreachable at " .. aicraft.brain_url)
		end
	end)
end

function aicraft.check_brain()
	if not http then return end
	http.fetch({url = aicraft.brain_url .. "/health", timeout = 5}, function(res)
		aicraft.brain_online = res.succeeded and res.code == 200
		minetest.log("action", "[aicraft] brain " .. (aicraft.brain_online and "online" or "OFFLINE") ..
			" at " .. aicraft.brain_url)
	end)
end
minetest.after(2, aicraft.check_brain)

-- Recent public chat, shared with the AI players as part of what they "hear".
aicraft.chatlog = {}
function aicraft.log_chat(who, text)
	table.insert(aicraft.chatlog, who .. ": " .. text)
	while #aicraft.chatlog > 12 do table.remove(aicraft.chatlog, 1) end
end

function aicraft.say(who, color, text)
	text = tostring(text):gsub("[\r\n]+", " ")
	minetest.chat_send_all(minetest.colorize(color, "<" .. who .. "> ") .. text)
	minetest.log("action", "[chat] <" .. who .. "> " .. text)
	aicraft.log_chat(who, text)
end

function aicraft.time_string()
	local t = minetest.get_timeofday()
	if t < 0.2 or t > 0.8 then return "night" end
	if t < 0.3 then return "morning" end
	if t > 0.7 then return "evening" end
	return "day"
end

dofile(modpath .. "/util.lua")
dofile(modpath .. "/village.lua")
dofile(modpath .. "/villagers.lua")
dofile(modpath .. "/actions.lua")
dofile(modpath .. "/bots.lua")
dofile(modpath .. "/chat.lua")
dofile(modpath .. "/resources.lua")

-- Developer tests (tools/run_tests.sh sets aicraft.test = unit | scenario)
local test = minetest.settings:get("aicraft.test")
if test == "unit" or test == "scenario" then dofile(modpath .. "/tests/" .. test .. ".lua") end
