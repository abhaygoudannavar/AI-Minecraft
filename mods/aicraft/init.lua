-- aicraft: the AI Minecraft mod (talking villagers + autonomous AI players).
--   * village.lua   builds a demo village at a flat grassland spot near spawn
--   * villagers.lua villagers that talk through the Groq brain
--   * bots.lua      AI players (Voyager-style) that live and act on their own
--   * resources.lua replants trees/berry bushes and tops up iron around the village
aicraft = {}

local modpath = minetest.get_modpath("aicraft")
aicraft.storage = minetest.get_mod_storage()

-- config.txt in this folder: the Living Pixels server and API key, for players who download
-- the mod as a zip ("server = ...", "api_key = ..."). Settings in minetest.conf take priority.
local function read_config()
	local cfg = {}
	local f = io.open(modpath .. "/config.txt", "r")
	if not f then return cfg end
	for line in f:lines() do
		local k, v = line:match("^%s*([%w_]+)%s*=%s*(.-)%s*$")
		if k and v ~= "" and not line:match("^%s*#") then cfg[k] = v end
	end
	f:close()
	return cfg
end
local config = read_config()
local function setting(name, from_file, default)
	local v = minetest.settings:get(name)
	if v and v ~= "" then return v end
	return from_file or default
end
aicraft.brain_url = setting("aicraft.brain_url", config.server, "http://127.0.0.1:8100"):gsub("/+$", "")
-- Living Pixels API key, needed only when brain_url points at the hosted Living Pixels AI server
aicraft.api_key = setting("aicraft.api_key", config.api_key, ""):gsub("%s+", "")
aicraft.remote_brain = not aicraft.brain_url:match("^https?://127%.0%.0%.1") and
	not aicraft.brain_url:match("^https?://localhost")

-- Headers sent with every request to the brain
local function brain_headers(extra)
	local h = extra or {}
	if aicraft.api_key ~= "" then
		table.insert(h, "X-API-Key: " .. aicraft.api_key)
	end
	return h
end
aicraft.always_day = minetest.settings:get_bool("aicraft.always_day", true)
-- Free-tier friendly: AI players rest (no LLM calls) while no human is online
aicraft.idle_when_empty = minetest.settings:get_bool("aicraft.idle_when_empty", true)
aicraft.leash = tonumber(minetest.settings:get("aicraft.leash")) or 64

local http = minetest.request_http_api()
if not http then
	minetest.log("warning", "[aicraft] HTTP is disabled. Add 'secure.http_mods = aicraft' to minetest.conf")
end
aicraft.brain_online = false
aicraft.brain_problem = nil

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
		extra_headers = brain_headers({"Content-Type: application/json"}),
		timeout = 90,
	}, function(res)
		if res.succeeded and res.code == 200 then
			aicraft.brain_online = true
			local parsed = minetest.parse_json(res.data)
			if parsed then callback(parsed) else callback(nil, "bad reply from brain") end
		else
			aicraft.brain_online = false
			if res.code == 401 then
				callback(nil, "AI brain refused the API key (type /aikey to enter it again)")
			elseif res.code == 429 then
				callback(nil, "AI brain limit reached for this API key, try again later")
			else
				callback(nil, "AI brain unreachable at " .. aicraft.brain_url)
			end
		end
	end)
end

function aicraft.check_brain()
	if not http then return end
	http.fetch({url = aicraft.brain_url .. "/health", extra_headers = brain_headers(), timeout = 5}, function(res)
		aicraft.brain_online = res.succeeded and res.code == 200
		if aicraft.brain_online then
			aicraft.brain_problem = nil
		elseif res.code == 401 then
			aicraft.brain_problem = "Your API key was not accepted. Type /aikey to enter it again."
		else
			aicraft.brain_problem = "Can't reach the AI server at " .. aicraft.brain_url .. ". Check your internet connection."
		end
		minetest.log("action", "[aicraft] brain " .. (aicraft.brain_online and "online" or "OFFLINE") ..
			" at " .. aicraft.brain_url)
	end)
end
minetest.after(2, aicraft.check_brain)

-- Tell a joining player what is missing, so a fresh install explains itself.
local function setup_problem()
	if not http then
		return "AI is off: add aicraft to Settings > All Settings > Trusted HTTP mods (secure.http_mods), then restart."
	elseif aicraft.remote_brain and aicraft.api_key == "" then
		return "AI is off: type /aikey and paste your Living Pixels API key."
	end
	return aicraft.brain_problem
end

-- In-game API key window: players paste their key once; it is saved in minetest.conf
-- (aicraft.api_key), so it works for every world and no file needs editing.
local KEY_FORM = "aicraft:api_key"
local function can_set_key(name)
	return minetest.is_singleplayer() or minetest.check_player_privs(name, {server = true})
end
function aicraft.show_key_form(name, note)
	local msg = note or "Paste the Living Pixels API key you were given (it starts with lp_)."
	minetest.show_formspec(name, KEY_FORM, table.concat({
		"formspec_version[4]size[11,5.6]",
		"label[0.5,0.7;", minetest.formspec_escape("Welcome to AI Minecraft!"), "]",
		"textarea[0.5,1.2;10,1.2;;;", minetest.formspec_escape(msg), "]",
		"pwdfield[0.5,2.8;10,0.8;key;", minetest.formspec_escape("API key"), "]",
		"field_close_on_enter[key;true]",
		"button_exit[0.5,4.3;4.6,0.9;save;Save key]",
		"button_exit[5.9,4.3;4.6,0.9;later;Later]",
	}))
end

local function key_result(name, saved)
	minetest.after(4, function()
		if not minetest.get_player_by_name(name) then return end
		if aicraft.brain_online then
			minetest.chat_send_player(name, minetest.colorize("#80ff80",
				"[AI Minecraft] Key accepted. The AI is on: try \"Bex, bring me some wood\" or /village."))
		elseif aicraft.brain_problem and aicraft.brain_problem:find("API key") then
			aicraft.show_key_form(name, "That key was not accepted. Check it and paste it again.")
		else
			minetest.chat_send_player(name, minetest.colorize("#ff8060", "[AI Minecraft] " ..
				(aicraft.brain_problem or "Can't reach the AI server right now.")))
		end
	end)
end

minetest.register_on_player_receive_fields(function(player, formname, fields)
	if formname ~= KEY_FORM then return end
	local name = player:get_player_name()
	local key = (fields.key or ""):gsub("%s+", "")
	if not (fields.save or fields.key_enter_field == "key" or fields.key_enter) or key == "" then
		if fields.later or fields.quit then
			minetest.chat_send_player(name, minetest.colorize("#ff8060",
				"[AI Minecraft] AI is off until you add a key. Type /aikey any time."))
		end
		return true
	end
	if not can_set_key(name) then return true end
	if not key:match("^lp_[%w_%-]+$") or #key < 20 then
		aicraft.show_key_form(name, "That doesn't look like a Living Pixels key. Keys start with lp_ and are about 35 characters.")
		return true
	end
	aicraft.api_key = key
	minetest.settings:set("aicraft.api_key", key)
	minetest.settings:write()
	minetest.log("action", "[aicraft] API key saved by " .. name)
	minetest.chat_send_player(name, "[AI Minecraft] Checking your key...")
	aicraft.check_brain()
	key_result(name, true)
	return true
end)

minetest.register_chatcommand("aikey", {
	description = "Enter or change your Living Pixels API key",
	func = function(name)
		if not can_set_key(name) then return false, "Only the server admin can set the API key." end
		aicraft.show_key_form(name)
		return true
	end,
})

minetest.register_on_joinplayer(function(player)
	local name = player:get_player_name()
	minetest.after(3, function()
		if not minetest.get_player_by_name(name) then return end
		local problem = setup_problem()
		local key_missing = http and aicraft.remote_brain and
			(aicraft.api_key == "" or (problem and problem:find("API key")))
		if key_missing and can_set_key(name) then
			aicraft.show_key_form(name, aicraft.api_key ~= "" and
				"Your saved key was not accepted. Paste a valid Living Pixels API key." or nil)
		elseif problem then
			minetest.chat_send_player(name, minetest.colorize("#ff8060", "[AI Minecraft] " .. problem))
		end
	end)
end)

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
