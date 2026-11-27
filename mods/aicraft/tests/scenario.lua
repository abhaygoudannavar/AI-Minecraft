-- Live scenario test (uses the AI brain / Groq quota). Run with: tools/run_tests.sh --scenario
local B, VL, A, U = aicraft.bots, aicraft.villagers, aicraft.actions, aicraft.util
local said, built = {}, false
local orig_say = aicraft.say
aicraft.say = function(who, color, text)
	said[#said + 1] = {who = who, text = text}
	return orig_say(who, color, text)
end
local orig_build = A.build
A.build = function(bot, act)
	local ok, msg = orig_build(bot, act)
	if ok and bot.name == "Cody" then built = true end
	return ok, msg
end
local function spoke(who, pattern)
	for _, l in ipairs(said) do
		if l.who == who and (not pattern or l.text:lower():find(pattern)) then return true end
	end
	return false
end

minetest.after(15, function()
	-- give the players a known starting kit
	local kits = {Aria = {"default:pick_stone", "default:cobble 60", "default:stick 6", "default:coal_lump 6"},
		Cody = {"default:tree 8"}, Bex = {"default:tree 4", "default:stick 8"}}
	for name, items in pairs(kits) do
		B.list[name].inv:set_list("main", {})
		for _, it in ipairs(items) do B.list[name].inv:add_item("main", it) end
	end
	VL.talk("greta", "judge", "Hi Greta, what are you working on right now?")
	B.handle_chat(B.list.Cody, "judge", "Cody, build a wall of wood planks")
	B.handle_chat(B.list.Aria, "judge", "Aria, go mine 3 iron ore")
	aicraft.say("Aria", "#ff7070", "Bex, could you give me 4 sticks please?")
	B.on_bot_said(B.list.Aria, "Bex, could you give me 4 sticks please?")
end)

minetest.after(270, function()
	local function check(name, ok)
		minetest.log("action", "[aicraft-test] " .. (ok and "PASS " or "FAIL ") .. name)
		return ok and 1 or 0
	end
	local p = 0
	p = p + check("villager Greta replied", spoke("Greta"))
	p = p + check("Cody accepted the order", spoke("Cody"))
	p = p + check("Cody built the wall", built)
	p = p + check("Bex answered Aria", spoke("Bex"))
	local aria = U.inv_table(B.list.Aria.inv)
	p = p + check("Aria got iron (ore, ingot or steel pick)",
		(aria["default:iron_lump"] or 0) + (aria["default:steel_ingot"] or 0) + (aria["default:pick_steel"] or 0) > 0)
	minetest.log("action", string.format("[aicraft-test] RESULT %d passed, %d failed", p, 5 - p))
	minetest.request_shutdown("scenario done")
end)
