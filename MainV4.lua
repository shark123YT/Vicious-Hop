getgenv()._bhMainRelease = "2.15.59-planter-glitter-status-webhooks"
-- BubbleHop readable rebuild, based on the supplied BubbleHop, Vic Hop, and Atlas sources.
-- All script updates and post-teleport reloads are pinned to this one canonical GitHub source.
-- No local/previous-build fallback is executed. No key system or external UI loader.

local PLACE_ID = 1537690962
if game.PlaceId ~= PLACE_ID then
	return
end
-- Wait for the engine to finish loading, but not forever: a join that never finishes loading is
-- handled by App:WaitGameData (hide the loading screen or rejoin).
do
	local started = os.clock()
	while not game:IsLoaded() and os.clock() - started < 60 do
		task.wait(0.5)
	end
end

local Environment = getgenv()
local SetIdentity = setthreadidentity or setidentity
if SetIdentity then
	pcall(SetIdentity, 8)
end
local Services = {}
for _, name in ipairs({
	"Players",
	"ReplicatedStorage",
	"RunService",
	"PathfindingService",
	"TeleportService",
	"HttpService",
	"GuiService",
	"UserInputService",
	"Lighting",
	"StarterGui",
	"VirtualUser",
}) do
	Services[name] = game:GetService(name)
end
local Player = Services.Players.LocalPlayer
while not Player do
	task.wait()
	Player = Services.Players.LocalPlayer
end
-- Accounts the owner banned (rule violations in the BubbleHop server): the script kicks them and stops.
local BANNED_USERS = {
	[1286119322] = true,
	[9071846031] = true,
	[994324675] = true,
	[674518263] = true,
	[8509392094] = true,
	[10492045434] = true,
	[1980878381] = true,
	[9235524827] = true,
	[10186801292] = true,
	[8264524040] = true,
	[2001801246] = true,
	[3482767494] = true,
	[3329421453] = true,
	[697014211] = true,
	[5178338042] = true,
	[1553660877] = true,
	[2429240845] = true,
	[2560057194] = true,
	[844665753] = true,
	[1115351441] = true,
}
local function kickIfBanned(player)
	if not BANNED_USERS[player.UserId] then
		return false
	end
	pcall(player.Kick, player, "You are banned from using BubbleHop.")
	return true
end
if kickIfBanned(Player) then
	return
end
local Storage = Services.ReplicatedStorage
local Http = Services.HttpService
local ExecutorRequest = request or http_request or (syn and syn.request) or (http and http.request)
local QueueTeleport = queue_on_teleport
	or queueonteleport
	or (syn and syn.queue_on_teleport)
	or (fluxus and fluxus.queue_on_teleport)
local CLIENT_KEY = "d4cc699732f9386de040210884beeec0f9cf54c44e421e39b351fa8c0da7abf0"
local SOURCE_MARKER = "BUBBLEHOP_READABLE_BUILD_4"
local CANONICAL_SOURCE_URL = "https://raw.githubusercontent.com/shark123YT/Vicious-Hop/main/MainV4.lua"

-- This exact loader is queued after a server transfer. It never reads an arbitrary executor file.
local TELEPORT_BOOTSTRAP = ([=[
getgenv().queue = true
local source = game:HttpGet(%q)
local stamp = 'getgenv()._bhMainRelease = "'
assert(type(source) == "string" and #source > 10000 and source:sub(1, #stamp) == stamp and source:find(%q, 1, true), "Rejected non-canonical BubbleHop source")
local chunk, reason = loadstring(source)
assert(type(chunk) == "function", reason or "BubbleHop source did not compile")
chunk()
]=]):format(CANONICAL_SOURCE_URL, SOURCE_MARKER)

-- Pure helpers also form the boundary for configuration and persistence tests.
local Logic = {}

-- Unix time from an HTTP Date header ("Sat, 29 Nov 2026 23:07:13 GMT"), or nil. Pure arithmetic, so it
-- does not depend on the device's time zone or clock.
local HTTP_MONTHS = { Jan = 1, Feb = 2, Mar = 3, Apr = 4, May = 5, Jun = 6, Jul = 7, Aug = 8, Sep = 9, Oct = 10, Nov = 11, Dec = 12 }
function Logic.httpDate(value)
	if type(value) ~= "string" then
		return nil
	end
	local day, month, year, hour, minute, second = value:match("(%d+) (%a+) (%d+) (%d+):(%d+):(%d+) GMT")
	month = HTTP_MONTHS[month or ""]
	if not month then
		return nil
	end
	local y, m, d = tonumber(year), month, tonumber(day)
	y = m <= 2 and y - 1 or y
	local era = (y >= 0 and y or y - 399) // 400
	local yoe = y - era * 400
	local doy = (153 * (m + (m > 2 and -3 or 9)) + 2) // 5 + d - 1
	local doe = yoe * 365 + yoe // 4 - yoe // 100 + doy
	local days = era * 146097 + doe - 719468
	return days * 86400 + tonumber(hour) * 3600 + tonumber(minute) * 60 + tonumber(second)
end

-- Relay clock minus device clock, in seconds, smoothed. Room messages carry the relay's time; a phone
-- whose clock is a few minutes off would otherwise see every searcher as gone quiet and every report as
-- minutes old (user report: main hopping alone with 3 searchers online, finds 285 s old on arrival).
function Logic.clockOffset(current, sample)
	if type(sample) ~= "number" or math.abs(sample) > 86400 then
		return current
	end
	if type(current) ~= "number" or math.abs(sample - current) > 30 then
		return sample
	end
	return current * 0.8 + sample * 0.2
end

-- What the executor cannot do, and which features that turns off, from a table of its functions.
-- Checked once at startup so the user gets one clear line instead of features failing silently.
function Logic.missingCapabilities(executor)
	local missing = {}
	local function need(ok, name, effect)
		if not ok then
			missing[#missing + 1] = { name = name, effect = effect }
		end
	end
	need(executor.writefile and executor.readfile and executor.isfile, "file access", "settings are not saved and the script cannot reload after a hop")
	need(executor.request, "HTTP requests", "no dashboard, no searcher reports and no shared hop directory")
	need(executor.queueteleport, "a teleport queue", "the script does not restart in the next server (put BubbleHop/readable_boot.lua in autoexec)")
	need(executor.getupvalues, "upvalue reading", "planters are skipped")
	return missing
end

function Logic.number(value, fallback, minimum, maximum)
	local number = (type(value) == "number" or type(value) == "string") and tonumber(value)
	if not number or number ~= number or math.abs(number) == math.huge then
		return fallback
	end
	return math.clamp(number, minimum or -math.huge, maximum or math.huge)
end

Logic.OilTasks = { "Sprout", "Mondo Chick", "Windy Bee", "Vicious Bee", "Coconut Crab" }

function Logic.merge(defaults, saved)
	local result = table.clone(defaults)
	if type(saved) ~= "table" then
		saved = {}
	end
	for key, default in pairs(defaults) do
		local value = saved[key]
		if (key == "raretween" or key == "oiltasks") and type(value) == "table" then
			result[key] = table.clone(value)
		elseif type(default) == "table" then
			result[key] = Logic.merge(default, value)
		elseif type(default) == "number" then
			result[key] = Logic.number(value, default, 0)
		elseif type(value) == type(default) then
			result[key] = value
		end
	end
	-- Tables with no schema hold dynamic item counts, planter options, or field sets.
	for key, value in pairs(saved) do
		if defaults[key] == nil then
			result[key] = value
		end
	end
	return result
end

function Logic.topic(room)
	if #room <= 48 and room:match("^[%w_%-]+$") then
		return "nh_" .. room
	end
	local first, second = 5381, 52711
	for index = 1, #room do
		local byte = room:byte(index)
		first = (first * 33 + byte) % 4294967296
		second = (second * 31 + byte) % 4294967296
	end
	return ("nh_%08x%08x"):format(first, second)
end

function Logic.serverAllowed(server, job, maxPlayers, seen, now, seenSeconds)
	return type(server) == "table"
		and type(server.id) == "string"
		and server.id ~= job
		and type(server.playing) == "number"
		and type(server.maxPlayers) == "number"
		and server.playing < math.min(maxPlayers, server.maxPlayers)
		and now - (tonumber(seen[server.id]) or 0) >= seenSeconds
end

function Logic.serverFull(result, message)
	if result ~= nil and result == Enum.TeleportResult.GameFull then
		return true
	end
	local text = string.lower(tostring(message or ""))
	return text:find("server is full", 1, true) ~= nil
		or text:find("game is full", 1, true) ~= nil
		or text:find("experience is full", 1, true) ~= nil
end

function Logic.harvestReady(growth, name, smoking, options, baseHours)
	if (name == "Ticket Planter" or name == "Sticker Planter" or name == "Festive Planter") and growth < 1 then
		return false
	end
	local ready = growth >= 1
		or (options.harvestpct == true and growth * 100 >= options.harvestat)
		or (options.harvesttime == true and baseHours ~= nil and growth * baseHours >= options.timetoharvest)
	return ready and not (options.ignoresmoking == true and smoking)
end

function Logic.nectarBefore(left, right, options)
	local leftLow = left.hours < options[left.name .. "min"]
	local rightLow = right.hours < options[right.name .. "min"]
	if leftLow ~= rightLow then
		return leftLow
	end
	if leftLow and left.priority ~= right.priority then
		return left.priority > right.priority
	end
	if left.hours ~= right.hours then
		return left.hours < right.hours
	end
	if left.priority ~= right.priority then
		return left.priority > right.priority
	end
	return left.name < right.name
end

function Logic.newRoom()
	return { events = {}, peers = {}, visited = {}, skipped = {}, ids = {}, nextPoll = 0, failures = 0 }
end

function Logic.newPairRoom()
	return { topic = nil, cursor = nil, ids = {}, peers = {}, intents = {}, closed = {}, nextPoll = 0, failures = 0 }
end

function Logic.migrateModes(config, input)
	if input.hopvic == nil and input.hopsprouts == nil and input.hopwindy == nil then
		config.hopvic = config.mode == "vichop"
		config.hopsprouts = config.mode == "sprouts"
		config.hopwindy = config.mode == "windy"
	end
end

-- Roblox matchmaking (a hop with no server picked) can put an account back in a server it was just in.
-- True when the hop that brought us here was matchmade in the last 3 minutes and we were last here within `window`
-- seconds, before that hop.
Logic.REPEAT_WINDOW = 900
function Logic.repeatArrival(seen, job, matchmadeAt, now, window)
	local matchmade = tonumber(matchmadeAt)
	local previous = type(seen) == "table" and tonumber(seen[job]) or nil
	return matchmade ~= nil
		and previous ~= nil
		and now - matchmade >= 0
		and now - matchmade < 180
		and previous <= matchmade
		and now - previous < window
end

-- v3 scheduler stage 2: the one task to run next, by priority (PLAN.md "Main v3 scheduler"). `state` holds what the
-- loop sees right now: hopping, loot (pending loot or our own Robo Bear challenge), sprout (a sprout being farmed),
-- target (kind of a live target here, or nil), ownHive, looking (just arrived for a report, target not loaded yet),
-- event (kind of the next searcher report, or nil), routineDue (no chore turn for 10 minutes), and choresRan and
-- bossesRan (already had their turn since the last fight, report or idle step). Returns one of: wait, loot,
-- sprout, claim, fight, look, chores, bosses, report, idle. Same order as the 2.x loop it replaced.
function Logic.pickTask(state)
	if state.hopping then
		return "wait"
	elseif state.sproutLoot then
		-- A popped sprout's drops are already on the ground. Even a starred report must wait
		-- until the current sprout loot pass completes, otherwise the server hop can strand them.
		return "loot"
	elseif state.event and state.eventStar then
		return "report"
	elseif state.forceReport and state.event then
		return "report"
	elseif state.forceReport then
		return "idle"
	elseif state.loot then
		return "loot"
	end

	local activeSproutPriority = state.sprout and (state.activeSproutPriority or 0) or 0
	local targetPriority = state.target and (state.targetPriority or 0) or 0
	local localPriority = math.max(activeSproutPriority, targetPriority)
	local remotePriority = state.event and (state.eventPriority or 0) or 0

	-- Numeric reports are selected at the next scheduler boundary after the active task returns.
	-- They do not interrupt a current fight/sprout. Star reports were handled above and can pre-empt.
	if state.event and remotePriority > localPriority then
		return "report"
	end
	-- Keep the existing sprout running unless a higher-ranked local target or report appears.
	if state.sprout and activeSproutPriority >= targetPriority then
		return "sprout"
	end
	if state.target and not state.ownHive then
		return "claim"
	elseif state.target then
		return "fight"
	elseif state.looking then
		return "look"
	end
	if state.sprout then
		return "sprout"
	end
	if not state.choresRan and (not state.event or state.routineDue) then
		return "chores"
	elseif not state.event and not state.bossesRan then
		return "bosses"
	elseif state.event then
		return "report"
	end
	return "idle"
end

-- Longest a hop may run before the watchdog cancels it: four times the measured average hop (takes.hopsum /
-- takes.hops) plus a minute, between 180 s and 600 s; 300 s before anything is measured. One 2.14.8 attempt may
-- wait 60 s for a transfer, so the floor leaves room for a few.
function Logic.hopLimit(hopsum, hops)
	local count, total = tonumber(hops) or 0, tonumber(hopsum) or 0
	if count < 3 or total < 0 then
		return 300
	end
	return math.clamp(math.floor(4 * total / count + 60), 180, 600)
end

function Logic.modeEnabled(config, kind)
	local key = ({ vic = "hopvic", spr = "hopsprouts", wnd = "hopwindy", mon = "mondo" })[kind]
	if not key then
		return false
	end
	local legacy = kind ~= "mon" and config.hopvic == nil and config.hopsprouts == nil and config.hopwindy == nil
	local viciousEnabled = config.hopvic == true or (legacy and config.mode == "vichop")
	if kind == "spr" and config.sproutfallback == true and viciousEnabled then
		return true
	end
	if legacy then
		return kind == ({ vichop = "vic", sprouts = "spr", windy = "wnd" })[config.mode]
	end
	return config[key] == true
end

function Logic.walkSpeed(base, config)
	return config.walkdynamic and base * config.walkmult or config.walkspeed
end

Logic.BossRoutes = {
	kb = {
		{ { 182, 4, 150 } },
		{ { 132, 4, 160 }, { 122, 4, 180 } },
		{ { 132, 4, 220 }, { 182, 4, 240 } },
		{ { 232, 4, 220 }, { 242, 4, 180 } },
		{ { 232, 4, 160 }, { 182, 4, 150 } },
	},
	tb = {
		{ { 403, 7, -37 } },
		{ { 453, 7, -37 } },
		{ { 503, 7, -37 } },
		{ { 553, 7, -37 } },
		{ { 553, 7, -59 }, { 503, 7, -59 } },
		{ { 453, 7, -59 } },
		{ { 403, 7, -59 } },
		{ { 403, 7, -37 }, { 453, 7, -37 } },
	},
}

function Logic.babyFresh(started, now)
	return type(started) == "number" and now >= started and now - started <= 20
end

function Logic.bossPathClear(from, to, center, radius)
	local dx, dz = to.X - from.X, to.Z - from.Z
	local length = dx * dx + dz * dz
	local t = length > 0 and math.clamp(((center.X - from.X) * dx + (center.Z - from.Z) * dz) / length, 0, 1) or 0
	local x, z = from.X + dx * t - center.X, from.Z + dz * t - center.Z
	local distance = x * x + z * z
	return distance >= radius * radius, distance
end

Logic.SproutLoot = {
	["Gold Egg"] = { "1471849394" },
	["Diamond Egg"] = { "1471850677" },
	["Silver Egg"] = { "1471848094" },
	["Moon Charm"] = { "2306224708" },
	Gumdrops = { "1838129169" },
	["Mythic Egg"] = { "4520739302" },
	["Gifted Gold Egg"] = { "1987255318" },
	["Gifted Diamond Egg"] = { "1987257040" },
	["Gifted Mythic Egg"] = { "6134473023" },
	["Star Egg"] = { "2007771339" },
	Snowflake = { "6087969886" },
	Blueberry = { "1952680613", "2028453802" },
	Strawberry = { "1952679735", "1952740625" },
	Pineapple = { "1952796032", "1952681305" }, -- 1952796032 from the game's item list (checked live 2026-12-04)
	["Sunflower Seed"] = { "1952682401" },
	Coconut = { "3012679515", "1952681863" }, -- 3012679515 from the game's item list (checked live 2026-12-04)
	["Blue Extract"] = { "2495936060" },
	["Red Extract"] = { "2495935291" },
	Glue = { "2504978518" },
	Oil = { "2545746569" },
	Enzymes = { "2584584968" },
	Glitter = { "2542899798" },
	Ticket = { "1674871631", "1674686518" },
	["Magic Bean"] = { "2529092020" },
	["Star Jelly"] = { "2319943273" },
	["Royal Jelly"] = { "1471882621" },
	["Star Treat"] = { "2028603146" },
	["Field Dice"] = { "2863468407" },
	["Loaded Dice"] = { "8055428094" },
	["Cloud Vial"] = { "3030569073" },
	["Tropical Drink"] = { "3835877932" },
	["Purple Potion"] = { "4935580111" },
	["Super Smoothie"] = { "5144657109" },
	["Marshmallow Bee"] = { "3027672238" },
	["Gingerbread Bear"] = { "6077173317" },
	Neonberry = { "6087992633", "4483267595" },
	Bitterberry = { "6087985073" },
	["Caustic Wax"] = { "8277781666" },
	["Swirled Wax"] = { "8277783113" },
	Turpentine = { "8310376128" },
	-- Buff tokens show the buff's own icon (checked live: Enzymes, Glue and Gumdrops tokens match BuffDefs icons), so
	-- these come from ReplicatedStorage.Buffs.Init.BuffDefs. Before, the Festive tier had no icons and was never picked up.
	["Festive Blessing"] = { "2652424740" },
	["Beesmas Cheer"] = { "2652364563" },
}

-- The owner's sprout loot order, rank 1 first. Names on one line are a tier and share a rank.
-- Users cannot change it. Debug and Sticker sprout drops are left out: they never appear here.
Logic.LootOrder = {
	{ "Diamond Egg" },
	{ "Gold Egg" },
	{ "Silver Egg" },
	{ "Gingerbread Bear" },
	{ "Star Jelly", "Star Treat", "Magic Bean" }, -- rare drops: before materials and fruit (were unlisted, so picked last)
	{ "Red Extract", "Blue Extract", "Oil", "Enzymes", "Glitter", "Glue", "Tropical Drink" },
	{ "Neonberry" },
	{ "Moon Charm" },
	{ "Gumdrops" },
	{ "Blueberry", "Strawberry", "Sunflower Seed", "Pineapple", "Coconut" },
	{ "Ticket" },
	{ "Snowflake" },
	{ "Festive Blessing", "Beesmas Cheer" },
}
-- Never targeted (honey token, Treat, Royal Jelly); still picked up when walked over.
Logic.LootIgnoredIcons = { "1472135114", "2028574353", "1471882621" }
Logic.LootIgnoredNames = { treat = true, royaljelly = true, honey = true }
Logic.LOOT_CLUSTER = 4 -- studs: drops this close are picked up together (pickup range); see client-tests/loot_replay.py
Logic.LOOT_SWEEP = 0.1 -- seconds of overhead per drop picked up
Logic.LOOT_SWITCH = 1.3 -- a new target must score this much better than the current one
-- "nearest" (default since 2.13.21): nearest drop, ranks 1 to LOOT_TOP_RANK still first. "groups": value
-- per second over drops within LOOT_CLUSTER, kept as an option. Replay of 25 real sprouts (client-tests/loot_replay.py):
-- groups -3.4% / -4.9% / -3.0% against plain nearest at 4 / 8 / 12 s, nearest 0% / -1.5% / -0.9%.
Logic.LOOT_MODE = "nearest"
-- Ranks 1 to 6 are taken first (best rank, then nearest), whatever the score. It was 5, so the materials tier (Glue,
-- Glitter, extracts, Oil, Enzymes, Tropical Drink) was picked nearest-first like fruit: fruit beside the player came
-- before a Glue across the field, and with other players on the sprout the materials were gone first (user report:
-- 21 sprouts, only fruit).
Logic.LOOT_TOP_RANK = 6

function Logic.lootKey(text)
	return (text:lower():gsub("[^%w]", ""))
end

-- Value of a loot rank, in fruit: one material is worth 50 fruit (owner: 50 Strawberries make a Red Extract, 50
-- Sunflower Seeds an Oil). Ranks above the materials tier are worth 15% more each, ranks between materials and fruit
-- and below fruit 15% more or less each from 1.
local function tierOf(name)
	for rank, names in ipairs(Logic.LootOrder) do
		if table.find(names, name) then
			return rank
		end
	end
	return nil
end
Logic.LOOT_MATERIAL_RANK, Logic.LOOT_FRUIT_RANK = tierOf("Glue"), tierOf("Strawberry")
Logic.LOOT_MATERIAL_WORTH = 50
function Logic.lootWorth(rank)
	if rank <= Logic.LOOT_MATERIAL_RANK then
		return Logic.LOOT_MATERIAL_WORTH * 0.85 ^ (rank - Logic.LOOT_MATERIAL_RANK)
	end
	return 0.85 ^ (rank - Logic.LOOT_FRUIT_RANK)
end

-- icon id -> { value, rank } for sprout drops (value from Logic.lootWorth).
-- Icons come from Logic.SproutLoot and from the game's own item list (EggTypes), which also covers
-- items missing from Logic.SproutLoot. Ignored icons get value 0; icons of no known item are absent.
function Logic.lootTable(eggTypes)
	local byName, loot = {}, {}
	local function add(icon, rank)
		if icon and loot[icon] == nil then
			loot[icon] = { Logic.lootWorth(rank), rank }
		end
	end
	for rank, names in ipairs(Logic.LootOrder) do
		for _, name in ipairs(names) do
			byName[Logic.lootKey(name)] = rank
			for _, icon in ipairs(Logic.SproutLoot[name] or {}) do
				add(icon, rank)
			end
		end
	end
	for _, icon in ipairs(Logic.LootIgnoredIcons) do
		loot[icon] = { 0, math.huge }
	end
	local function rankOf(text)
		if type(text) ~= "string" then
			return nil
		end
		local key = Logic.lootKey(text)
		return byName[key] or byName[key .. "egg"]
	end
	-- Items the order leaves out (Mythic, Star and gifted eggs, dice, potions, waxes...)
	-- used to have no value, so a sprout that dropped only those was finished with nothing picked up. Unlisted
	-- eggs now share rank 1 with Diamond Egg and every other unlisted item comes after the last tier.
	local last = #Logic.LootOrder + 1
	local function unlistedRank(...)
		for i = 1, select("#", ...) do
			local text = select(i, ...)
			if type(text) == "string" then
				local key = Logic.lootKey(text)
				if Logic.LootIgnoredNames[key] then
					return nil
				end
				if key:sub(-3) == "egg" then
					return 1
				end
			end
		end
		return last
	end
	local items = {}
	for key, item in pairs(type(eggTypes) == "table" and eggTypes or {}) do
		if type(item) == "table" then
			local rank = rankOf(key) or rankOf(item.DisplayName) or rankOf(item.Name)
			if rank then
				for _, field in ipairs({ "Icon", "ProportionateIcon" }) do
					add(type(item[field]) == "string" and item[field]:match("%d+") or nil, rank)
				end
			else
				items[#items + 1] = { key, item }
			end
		end
	end
	for name, icons in pairs(Logic.SproutLoot) do
		local rank = unlistedRank(name)
		for _, icon in ipairs(rank and icons or {}) do
			add(icon, rank)
		end
	end
	for _, entry in ipairs(items) do
		local key, item = entry[1], entry[2]
		local rank = unlistedRank(key, item.DisplayName, item.Name)
		if rank then
			for _, field in ipairs({ "Icon", "ProportionateIcon" }) do
				add(type(item[field]) == "string" and item[field]:match("%d+") or nil, rank)
			end
		end
	end
	return loot
end

-- Orders sprout drops best first. tokens = { {position, value, rank, token}, ... } (position needs X, Z).
-- A drop's group is every drop within LOOT_CLUSTER studs of it (itself included); it scores the group's
-- value divided by walk time plus sweep time. Ranks up to LOOT_TOP_RANK go first, best rank then nearest.
-- keep = the token chosen last step: it stays first unless another scores LOOT_SWITCH times better.
-- Grid cells keep the work near linear: about 9 cell reads per drop instead of comparing every pair.
function Logic.pickLoot(tokens, origin, speed, keep)
	local cell, grid = Logic.LOOT_CLUSTER, {}
	local function cellKey(x, z)
		return (x + 4096) * 8192 + (z + 4096)
	end
	for _, entry in ipairs(tokens) do
		entry.cx, entry.cz = math.floor(entry.position.X / cell), math.floor(entry.position.Z / cell)
		local key = cellKey(entry.cx, entry.cz)
		local bucket = grid[key]
		if not bucket then
			bucket = {}
			grid[key] = bucket
		end
		bucket[#bucket + 1] = entry
	end
	speed = math.max(speed or 0, 1)
	for _, entry in ipairs(tokens) do
		local x, z = entry.position.X, entry.position.Z
		local total, count = 0, 0
		for dx = -1, 1 do
			for dz = -1, 1 do
				for _, other in ipairs(grid[cellKey(entry.cx + dx, entry.cz + dz)] or {}) do
					local ox, oz = other.position.X - x, other.position.Z - z
					if ox * ox + oz * oz <= cell * cell then
						total += other.value
						count += 1
					end
				end
			end
		end
		local fx, fz = x - origin.X, z - origin.Z
		entry.distance = math.sqrt(fx * fx + fz * fz)
		if Logic.LOOT_MODE == "nearest" then
			entry.score = 1 / (entry.distance / speed + Logic.LOOT_SWEEP)
		else
			entry.score = total / (entry.distance / speed + count * Logic.LOOT_SWEEP)
		end
		entry.top = (entry.rank or math.huge) <= Logic.LOOT_TOP_RANK
	end
	table.sort(tokens, function(a, b)
		if a.top ~= b.top then
			return a.top
		end
		if a.top then
			if a.rank ~= b.rank then
				return a.rank < b.rank
			end
			return a.distance < b.distance
		end
		return a.score > b.score
	end)
	if keep ~= nil and tokens[1] and not tokens[1].top then
		for index = 2, #tokens do
			local entry = tokens[index]
			if entry.token == keep then
				if entry.score * Logic.LOOT_SWITCH >= tokens[1].score then
					table.remove(tokens, index)
					table.insert(tokens, 1, entry)
				end
				break
			end
		end
	end
	return tokens
end

Logic.RewardIcons = {}
for _, icons in pairs(Logic.SproutLoot) do
	for _, icon in ipairs(icons) do
		Logic.RewardIcons[icon] = true
	end
end

Logic.SproutRarities = { "Basic", "Rare", "Epic", "Legendary", "Supreme", "Gummy", "Moon", "Festive" }
Logic.SproutOptions = {
	Basic = "farmbasic",
	Rare = "farmrare",
	Epic = "farmepic",
	Legendary = "farmlegendary",
	Supreme = "farmsupreme",
	Gummy = "farmgummy",
	Moon = "farmmoon",
	Festive = "farmfestive",
	["Epic+"] = "farmepic",
	-- A colour the rarity check does not know (a new or event sprout) follows Basic: an account taking the lowest
	-- rarity takes any sprout. Before, both the Searchers and the Main skipped such sprouts outright.
	Unknown = "farmbasic",
}

-- Level filters. An unknown level (0) passes; min and max may be given in either order.
function Logic.levelAllowed(level, minimum, maximum)
	level = tonumber(level) or 0
	local low, high = math.min(minimum or 1, maximum or 25), math.max(minimum or 1, maximum or 25)
	return level <= 0 or (level >= low and level <= high)
end

function Logic.vicAllowed(config, level, gifted)
	if config.giftedonly == true and gifted ~= true then
		return false
	end
	return Logic.levelAllowed(level, config.vicmin, config.vicmax)
end

function Logic.windyAllowed(config, level)
	if not config then
		return Logic.levelAllowed(level, 1, 25)
	end
	return config.starWindy == true or Logic.levelAllowed(level, config.windymin, config.windymax)
end

function Logic.sproutAllowed(config, rarity)
	local key = Logic.SproutOptions[rarity]
	return key ~= nil and config[key] ~= false
end

Logic.SproutRank = {
	Unknown = 0,
	Basic = 1,
	Rare = 2,
	Moon = 3,
	Gummy = 4,
	["Epic+"] = 5,
	Epic = 5,
	Legendary = 6,
	Supreme = 7,
	Festive = 8,
}

-- Numeric reports remain queued until the configurable expiry. Numeric priorities queue
-- while the current target finishes; starred reports may pre-empt the current target immediately.
Logic.DEFAULT_REPORT_TTL = 90
-- Within the selected priority group, prefer reports close to its newest report.
Logic.REPORT_FRESH_GAP = 30

Logic.ReportKindPriority = {
	mon = 10,
	vic = 8,
	spr = 6,
	wnd = 4,
}

-- Per-target star overrides. A checked star promotes only the matching target above
-- every ordinary numeric priority. Vicious level stars apply to that level; the separate
-- Gifted Vicious star applies only to gifted bees. Sprout stars apply to one rarity.
function Logic.isStarPriorityTarget(config, kind, details)
	if type(config) ~= "table" or type(details) ~= "table" then
		return false
	end
	if kind == "mon" then
		return config.starMondo == true
	elseif kind == "wnd" then
		return config.starWindy == true
	elseif kind == "vic" then
		if config.starViciousAny == true or (details.gifted == true and config.starGiftedVicious == true) then
			return true
		end
		local level = math.clamp(math.floor(tonumber(details.level or details.lvl) or 1), 1, 12)
		return config["starVicious" .. tostring(level)] == true
	elseif kind == "spr" then
		if config.starSproutAny == true then
			return true
		end
		local rarity = details.rarity
		return type(rarity) == "string" and config["starSprout" .. rarity] == true
	end
	return false
end

-- Each Vicious level has its own rank. Defaults rank level 12 above 11 ... above 1;
-- after higher-level reports are taken/expire, the lower-level reports remain eligible.
function Logic.vicLevelPriority(config, level)
	level = math.clamp(math.floor(tonumber(level) or 1), 1, 12)
	local key = "priorityvic" .. tostring(level)
	local default = math.floor((level - 1) * 10 / 11 + 0.5)
	return Logic.number(config and config[key], default, 0, 10)
end

-- Configurable target priority. Base rank chooses the target type; Vicious level rank
-- then orders bees within that type. Star targets are an absolute class above ordinary targets.
function Logic.targetPriority(config, kind, details)
	local defaults = Logic.ReportKindPriority
	local key = ({ mon = "prioritymon", vic = "priorityvic", spr = "priorityspr", wnd = "prioritywnd" })[kind]
	local base = key and Logic.number(config and config[key], defaults[kind] or 0, 0, 10) or 0
	if kind == "spr" and details and type(details.rarity) == "string" then
		local rarityKey = "priorityspr" .. details.rarity
		local override = config and tonumber(config[rarityKey])
		-- Zero means inherit the general Sprouts value; 1..10 are directly comparable
		-- with Vicious, Windy and Mondo numeric priorities.
		if override and override > 0 then
			base = math.clamp(override, 0, 10)
		end
	end
	if Logic.isStarPriorityTarget(config, kind, details) then
		return 1000000
	end
	return base
end

-- R6: Vicious kill chances by level band and gifted state, from this account's own taken reports. A band counts
-- only after VIC_ODDS_MIN takes; until then reports are ordered by level alone.
Logic.VIC_ODDS_MIN = 5
function Logic.vicBand(level, gifted)
	level = tonumber(level) or 0
	local band = level >= 13 and "13+" or level >= 9 and "9-12" or level >= 5 and "5-8" or "1-4"
	return (gifted and "g" or "") .. band
end
function Logic.vicKillChance(odds, level, gifted)
	local entry = type(odds) == "table" and odds[Logic.vicBand(level, gifted)]
	local takes = type(entry) == "table" and tonumber(entry.n) or 0
	if takes < Logic.VIC_ODDS_MIN then
		return nil
	end
	return ((tonumber(entry.k) or 0) + 1) / (takes + 2)
end
-- Counts one taken Vicious report; halves the band past 200 takes so old results fade.
function Logic.noteVicOdds(odds, level, gifted, killed)
	local key = Logic.vicBand(level, gifted)
	local entry = type(odds[key]) == "table" and odds[key] or { n = 0, k = 0 }
	entry.n, entry.k = (tonumber(entry.n) or 0) + 1, (tonumber(entry.k) or 0) + (killed and 1 or 0)
	if entry.n > 200 then
		entry.n, entry.k = math.floor(entry.n / 2), math.floor(entry.k / 2)
	end
	odds[key] = entry
	return odds
end

-- One comparator shared by actual report selection and the queue monitor.
-- Order: star override, cross-category numeric priority, per-target priority (Vicious level / sprout rarity),
-- then freshness and stable tie-breakers. This prevents a newer low-level report from hiding an older,
-- still-valid high-level report merely because it falls outside REPORT_FRESH_GAP.
function Logic.eventBefore(a, b, odds, config)
	if not b then
		return true
	end
	local starA = Logic.isStarPriorityTarget(config, a.kind, a)
	local starB = Logic.isStarPriorityTarget(config, b.kind, b)
	if starA ~= starB then
		return starA
	end

	local priorityA = Logic.targetPriority(config, a.kind, a)
	local priorityB = Logic.targetPriority(config, b.kind, b)
	if priorityA ~= priorityB then
		return priorityA > priorityB
	end

	if a.kind == b.kind then
		if a.kind == "vic" then
			local levelPriorityA = Logic.vicLevelPriority(config, a.lvl)
			local levelPriorityB = Logic.vicLevelPriority(config, b.lvl)
			if levelPriorityA ~= levelPriorityB then
				return levelPriorityA > levelPriorityB
			end
			local levelA, levelB = tonumber(a.lvl) or 0, tonumber(b.lvl) or 0
			if levelA ~= levelB then
				return levelA > levelB
			end
			local chanceA = Logic.vicKillChance(odds, levelA, a.gifted)
			local chanceB = Logic.vicKillChance(odds, levelB, b.gifted)
			if chanceA and chanceB and chanceA ~= chanceB then
				return chanceA > chanceB
			end
		elseif a.kind == "spr" then
			local rarityA = Logic.SproutRank[a.rarity] or 0
			local rarityB = Logic.SproutRank[b.rarity] or 0
			if rarityA ~= rarityB then
				return rarityA > rarityB
			end
			if a.players and b.players and a.players ~= b.players then
				return a.players < b.players
			end
		elseif a.kind == "wnd" then
			local levelA, levelB = tonumber(a.lvl) or 0, tonumber(b.lvl) or 0
			if levelA ~= levelB then
				return levelA > levelB
			end
		end
	end

	if (tonumber(a.last) or 0) ~= (tonumber(b.last) or 0) then
		return (tonumber(a.last) or 0) > (tonumber(b.last) or 0)
	end
	if tostring(a.job or "") ~= tostring(b.job or "") then
		return tostring(a.job or "") < tostring(b.job or "")
	end
	return tostring(a.field or "") < tostring(b.field or "")
end

function Logic.lootSkipped(icon)
	return icon == "1472135114" or icon == "2028574353"
end

function Logic.rareLootPriority(config, icon)
	if not (config and config.fastrare) or Logic.lootSkipped(icon) then
		return false
	end
	for name, selected in pairs(config.raretween or {}) do
		if selected and table.find(Logic.SproutLoot[name] or {}, icon) then
			return true
		end
	end
	return false
end

function Logic.sproutPriority(config, icon)
	for name, selected in pairs(config.sproutpriority or {}) do
		if selected and table.find(Logic.SproutLoot[name] or {}, icon) then
			return true
		end
	end
	return false
end

function Logic.minHeap()
	local heap, size = {}, 0
	local queue = {}
	function queue.push(item, score)
		size += 1
		local index = size
		heap[index] = { score, item }
		while index > 1 do
			local parent = index // 2
			if heap[parent][1] <= heap[index][1] then
				break
			end
			heap[parent], heap[index] = heap[index], heap[parent]
			index = parent
		end
	end
	function queue.pop()
		local top = heap[1]
		heap[1], heap[size] = heap[size], nil
		size -= 1
		local index = 1
		while true do
			local left, smallest = index * 2, index
			if left <= size and heap[left][1] < heap[smallest][1] then
				smallest = left
			end
			if left + 1 <= size and heap[left + 1][1] < heap[smallest][1] then
				smallest = left + 1
			end
			if smallest == index then
				break
			end
			heap[smallest], heap[index] = heap[index], heap[smallest]
			index = smallest
		end
		return top[2]
	end
	function queue.size()
		return size
	end
	return queue
end

-- In-field detours around mobs, after Atlas's avoidance grid. Coordinates are field-local X/Z.
function Logic.gridPath(fromX, fromZ, toX, toZ, halfX, halfZ, blocked, step)
	step = step or 3
	local nx, nz = math.max(1, math.floor(halfX * 2 / step)), math.max(1, math.floor(halfZ * 2 / step))
	local function cell(x, z)
		return math.clamp(math.floor((x + halfX) / step + 0.5), 0, nx), math.clamp(math.floor((z + halfZ) / step + 0.5), 0, nz)
	end
	local function coords(i, k)
		return -halfX + i * step, -halfZ + k * step
	end
	local si, sk = cell(fromX, fromZ)
	local gi, gk = cell(toX, toZ)
	local width = nz + 1
	local goalKey = gi * width + gk
	local cache = {}
	local function open(i, k)
		local key = i * width + k
		if key == goalKey then
			return true
		end
		local value = cache[key]
		if value == nil then
			value = not blocked(coords(i, k))
			cache[key] = value
		end
		return value
	end
	local queue, distances, previous = Logic.minHeap(), { [si * width + sk] = 0 }, {}
	local closed, expanded = {}, 0
	queue.push(si * width + sk, 0)
	while queue.size() > 0 and expanded < 6000 do
		local key = queue.pop()
		if not closed[key] then
			closed[key] = true
			expanded += 1
			if key == goalKey then
				local cells = {}
				while key do
					table.insert(cells, 1, key)
					key = previous[key]
				end
				local points = {}
				for index = 2, #cells - 1 do
					-- Keep only the corners of the route.
					if cells[index + 1] - cells[index] ~= cells[index] - cells[index - 1] then
						local x, z = coords(cells[index] // width, cells[index] % width)
						points[#points + 1] = { x, z }
					end
				end
				points[#points + 1] = { toX, toZ }
				return points
			end
			local i, k = key // width, key % width
			for di = -1, 1 do
				for dk = -1, 1 do
					local ni, nk = i + di, k + dk
					if
						(di ~= 0 or dk ~= 0)
						and ni >= 0
						and ni <= nx
						and nk >= 0
						and nk <= nz
						and open(ni, nk)
						and (di == 0 or dk == 0 or (open(i + di, k) and open(i, k + dk)))
					then
						local nextKey = ni * width + nk
						local cost = distances[key] + ((di ~= 0 and dk ~= 0) and 1.4142 or 1) * step
						if cost < (distances[nextKey] or math.huge) then
							distances[nextKey], previous[nextKey] = cost, key
							local hx, hz = (ni - gi) * step, (nk - gk) * step
							queue.push(nextKey, cost + math.sqrt(hx * hx + hz * hz))
						end
					end
				end
			end
		end
	end
	return nil
end

-- Walk-mode routing over the Atlas 1.2 walking graph.
-- Removes route points (and every link to them), for points standing on scenery that Anti Lag destroyed.
function Logic.atlasRemoveNodes(graph, ids)
	for _, id in ipairs(ids) do
		local node = graph.nodes[id]
		if node then
			for peer in pairs(node.edges) do
				local other = graph.nodes[peer]
				if other then
					other.edges[id] = nil
				end
			end
			graph.nodes[id] = nil
		end
	end
	for _, node in pairs(graph.nodes) do
		for _, id in ipairs(ids) do
			node.edges[id] = nil
		end
	end
	for _, bucket in pairs(graph.grid or {}) do
		for index = #bucket, 1, -1 do
			if table.find(ids, bucket[index]) then
				table.remove(bucket, index)
			end
		end
	end
	return graph
end

function Logic.atlasGraph(text)
	local nodes, grid = {}, {}
	local id, x, y, z, previous = 0, 0, 0, 0, nil
	local function node(key)
		local entry = nodes[key]
		if not entry then
			entry = { edges = {} }
			nodes[key] = entry
		end
		return entry
	end
	local function read(row)
		local gap, rest = row:match("^%+(%d+) (.*)$")
		id += gap and tonumber(gap) or 1
		local dx, dy, dz, links = (rest or row):match("^(%S+) (%S+) (%S+) ?(.*)$")
		x, y, z = x + tonumber(dx), y + tonumber(dy), z + tonumber(dz)
		local entry = node(id)
		entry.point = Vector3.new(x, y, z)
		for offset, mark in links:gmatch("(%-?%d+)(%a?)") do
			local peer = id + tonumber(offset)
			if mark == "" then
				entry.edges[peer] = ""
				node(peer).edges[id] = ""
			else
				entry.edges[peer] = mark == "O" and "" or mark
			end
		end
		local key = math.floor(x / 48) .. ":" .. math.floor(z / 48)
		local bucket = grid[key] or {}
		bucket[#bucket + 1] = id
		grid[key] = bucket
	end
	for row in text:gmatch("[^\n]+") do
		local repeats = row:match("^%*(%d+)$")
		if repeats then
			for _ = 1, tonumber(repeats) do
				read(previous)
			end
		else
			read(row)
			previous = row
		end
	end
	-- Drop links to nodes that have no position.
	for key, entry in pairs(nodes) do
		if not entry.point then
			nodes[key] = nil
		end
	end
	for _, entry in pairs(nodes) do
		for peer in pairs(entry.edges) do
			if not nodes[peer] then
				entry.edges[peer] = nil
			end
		end
	end
	return { nodes = nodes, grid = grid }
end

-- Timing for legitimate in-game cannon launches and their built-in glider landing mechanic.
Logic.AtlasFlights = {
	["20BeeGate"] = { 0.6, 5 },
	["Badge Guild"] = { 0.95, 4.7 },
	["Bamboo Field"] = { 1.25, 2 },
	["Blue Flower Field"] = { 0.7, 3.3 },
	["Blue HQ"] = { 0.4, 4.4 },
	["Brown Bear"] = { 1.4, 6 },
	["Cactus Field"] = { 0.95, 2.7 },
	["Clover Field"] = { 0.5, 4 },
	["Honey Bee"] = { 1.15, 6 },
	["Spider Field"] = { 0.9, 0.3 },
	["Star Hall"] = { 0.75, 4.15 },
	["Strawberry Field"] = { 0.7, 1.8 },
	["Stump Field"] = { 1.85, 5.4 },
	["Pineapple Patch"] = { 1.85, 3 },
	["Pine Tree Forest"] = { 0.925, 5 },
	["Polar Bear"] = { 1.2, 1.4 },
	["Pumpkin Patch"] = { 0.95, 3.5 },
	["Rose Field"] = { 0.55, 3 },
	["Treat Dispenser"] = { 1.6, 2.3 },
	["Mythic Meteor Shower"] = { 0.95, 6 },
}
Logic.AtlasToys = {
	RedPortal = "Red Portal",
	BluePortal = "Blue Portal",
	BlueCannon = "Blue Cannon",
	YellowCannon = "Yellow Cannon",
	Slingshot = "Slingshot",
}

function Logic.atlasShortcuts(graph, text)
	graph.shortcuts = {}
	for froms, to, name in text:gmatch("([%d,]+) (%d+) ([^\n]+)\n") do
		to = tonumber(to)
		for from in froms:gmatch("%d+") do
			from = tonumber(from)
			if graph.nodes[from] and graph.nodes[to] then
				graph.nodes[from].edges[to] = "S"
				graph.shortcuts[from .. ":" .. to] = name
			end
		end
	end
	return graph
end

-- Seconds a shortcut takes, or nil when it is not a known shortcut.
function Logic.atlasShortcutSeconds(name)
	local flight = Logic.AtlasFlights[name]
	if flight then
		return 1 + flight[1] + flight[2]
	elseif name == "Mountain Top Field" then
		return 3.25
	elseif name == "RedPortal" or name == "BluePortal" then
		return 2
	elseif Logic.AtlasToys[name] then
		return 4
	end
	return nil
end

function Logic.atlasNearby(graph, position, radius)
	local found = {}
	local cx, cz, reach = math.floor(position.X / 48), math.floor(position.Z / 48), math.ceil(radius / 48)
	for dx = -reach, reach do
		for dz = -reach, reach do
			for _, id in ipairs(graph.grid[(cx + dx) .. ":" .. (cz + dz)] or {}) do
				local distance = (graph.nodes[id].point - position).Magnitude
				if distance <= radius then
					found[#found + 1] = { id = id, cost = distance }
				end
			end
		end
	end
	table.sort(found, function(a, b)
		return a.cost < b.cost
	end)
	return found
end

function Logic.atlasPlan(graph, starts, goal, target, options)
	local nodes, rejected, bees = graph.nodes, options.rejected or {}, options.bees or 0
	-- Shortcuts can beat straight-line distance, so plan them as Dijkstra like Atlas does.
	local heuristic = options.shortcutCost and 0 or 1
	local goalPoint = nodes[goal] and nodes[goal].point
	if not goalPoint or #starts == 0 then
		return nil
	end
	local queue = Logic.minHeap()
	local push, pop = queue.push, queue.pop
	local distances, previous, marks, closed = {}, {}, {}, {}
	for _, start in ipairs(starts) do
		if nodes[start.id] and start.cost < (distances[start.id] or math.huge) then
			distances[start.id] = start.cost
			push(start.id, start.cost + (nodes[start.id].point - goalPoint).Magnitude * heuristic)
		end
	end
	while queue.size() > 0 do
		local id = pop()
		if not closed[id] then
			closed[id] = true
			if id == goal then
				local route = { { point = target, mark = "" } }
				while id do
					local from = previous[id]
					table.insert(route, 1, {
						id = id,
						from = from,
						point = nodes[id].point,
						mark = marks[id] or "",
						name = from and graph.shortcuts and graph.shortcuts[from .. ":" .. id],
					})
					id = from
				end
				return route
			end
			local point = nodes[id].point
			for peer, mark in pairs(nodes[id].edges) do
				local node = nodes[peer]
				if node and not closed[peer] and not rejected[id .. ":" .. peer]
					and (mark ~= "G" or bees >= 35)
					and (options.allowGlider == true or (mark ~= "X" and mark ~= "E" and mark ~= "F" and mark ~= "H")) then
					local step
					if mark == "S" then
						step = options.shortcutCost and options.shortcutCost(graph.shortcuts[id .. ":" .. peer])
					else
						step = (node.point - point).Magnitude + ((mark == "" or mark == "G") and 0 or 4)
					end
					local cost = step and distances[id] + step
					if cost and cost < (distances[peer] or math.huge) then
						distances[peer], previous[peer], marks[peer] = cost, id, mark
						push(peer, cost + (node.point - goalPoint).Magnitude * heuristic)
					end
				end
			end
		end
	end
	return nil
end

local Defaults = {
	mode = "vichop",
	hopvic = true,
	hopsprouts = false,
	hopwindy = false,
	-- Sprouts are a fallback while Vicious is the selected hunt, unless explicitly disabled.
	sproutfallback = true,
	queueExpirySeconds = 90, -- queued target reports expire after this many seconds
	pairWaitSeconds = 10, -- maximum hive synchronization wait before continuing alone
	minHopDelay = 0, -- minimum seconds between server transfer attempts (0 disables pacing)
	pairKey = "", -- private 1-10 character key shared by exactly two main accounts
	monitorLogOpen = false, -- keep the live log open across server hops/reloads until explicitly closed
	monitorQueueOpen = false, -- keep the target queue open across server hops/reloads until explicitly closed
	-- All hunt priorities use one shared 0..10 scale (Mondo > Vicious > Sprout > Windy by default).
	priorityScale = 2,
	prioritymon = 10,
	priorityvic = 8,
	priorityspr = 6,
	prioritywnd = 4,
	starpriority = false, -- legacy setting; per-target star buttons replace the old global switch
	starFinishViciousFight = true, -- starred targets interrupt before combat, but let an active Vicious fight finish
	vicHealthCheck = true, -- after joining a reported Vicious server, reject a bee at/below the configured health percentage
	vicMinHealthPercent = 50,
	prioritysprBasic = 0,
	prioritysprRare = 0,
	prioritysprMoon = 0,
	prioritysprGummy = 0,
	prioritysprEpic = 0,
	prioritysprLegendary = 0,
	prioritysprSupreme = 0,
	prioritysprFestive = 0,
	prioritysprUnknown = 0,
	priorityvic1 = 0,
	priorityvic2 = 1,
	priorityvic3 = 2,
	priorityvic4 = 3,
	priorityvic5 = 4,
	priorityvic6 = 5,
	priorityvic7 = 5,
	priorityvic8 = 6,
	priorityvic9 = 7,
	priorityvic10 = 8,
	priorityvic11 = 9,
	priorityvic12 = 10,
	sproutpriority = {},
	hook = "", -- legacy/general fallback used by Vicious and hourly reports unless overridden
	hookVicious = "",
	hookSprout = "",
	hookPlanters = "",
	hookWindy = "",
	hookMondo = "",
	hookBoss = "",
	hookReport = "",
	uid = "",
	donthop = false,
	nobackend = false,
	movement = "Walk",
	walkspeedon = false,
	walkspeed = 16,
	walkdynamic = false,
	walkmult = 1,
	clickrate = 0.05,
	planters = false,
	pl = {
		preset = "Custom",
		allowed = {},
		fieldsoff = {},
		ignoresmoking = false,
		glitterAfterPlant = true, -- preserve the previous behavior for newly placed planters
		glitterExisting = false, -- optionally glitter planters already active when scanned
		planterWebhookEvents = true, -- preserve existing planted/collected event notifications
		planterWebhookStatus = false, -- optional periodic snapshot of active planters
		planterWebhookInterval = 5, -- minutes, clamped to 1..10
		manualMode = false,
		manualPlanters = { "None", "None", "None" },
		manualFields = {
			{ "None", "None", "None", "None", "None" },
			{ "None", "None", "None", "None", "None" },
			{ "None", "None", "None", "None", "None" },
		},
		harvestpct = false,
		harvestat = 100,
		harvesttime = true,
		timetoharvest = 2,
		comforting = false,
		motivating = false,
		satisfying = false,
		refreshing = false,
		invigorating = false,
		comfortingp = 10,
		motivatingp = 8,
		satisfyingp = 6,
		refreshingp = 4,
		invigoratingp = 2,
		comfortingmin = 16,
		motivatingmin = 16,
		satisfyingmin = 16,
		refreshingmin = 16,
		invigoratingmin = 16,
	},
	refreshblessing = false,
	blessingminutes = 5,
	fastrare = false,
	raretween = {
		["Gold Egg"] = true,
		["Diamond Egg"] = true,
		["Mythic Egg"] = true,
		["Gifted Gold Egg"] = true,
		["Gifted Diamond Egg"] = true,
		["Gifted Mythic Egg"] = true,
		["Star Egg"] = true,
		["Star Treat"] = true,
		["Star Jelly"] = true,
		["Magic Bean"] = true,
		["Blue Extract"] = true,
		["Red Extract"] = true,
		Glue = true,
		Glitter = true,
		Oil = true,
		Enzymes = true,
		["Caustic Wax"] = true,
		["Swirled Wax"] = true,
		Turpentine = true,
	},
	dangermobs = { "Coconut Crab" },
	room = "",
	relay = "https://relay.bubblevichop.party",
	dashboardurl = "https://dashboard.bubblevichop.party",
	autoresume = true,
	preferlow = true,
	maxplayers = 6,
	seenmins = 30,
	hidekey = "RightShift",
	antialag = false,
	lagpopups = false,
	hideeffects = false,
	hidetokens = false,
	honeytokens = false,
	hidebees = false,
	hideactors = false,
	hidescenery = false,
	destroytextures = false,
	destroydecor = false,
	hideballoons = false,
	hidegameui = false,
	hide3d = false,
	windywait = 30,
	vicmin = 1,
	vicmax = 12,
	giftedonly = false,
	viciousmethod = "Walk",
	windymethod = "Walk",
	crabmethod = "Walk",
	farmprecise = true,
	autooil = false,
	oiltasks = { ["Mondo Chick"] = true, ["Windy Bee"] = true, ["Vicious Bee"] = true, ["Coconut Crab"] = true },
	resetconvert = false,
	windymin = 1,
	windymax = 25,
	mondo = false,
	fieldsoff = {},
	farmbasic = true,
	farmrare = true,
	farmmoon = true,
	farmepic = true,
	farmlegendary = true,
	farmsupreme = true,
	farmgummy = true,
	farmfestive = true,
	killkb = false,
	killtb = false,
	killcrab = false,
	babylove = false,
	popups = true,
	dashboard = true,
}
-- Per-target star defaults. Keep the two previous special targets starred by default,
-- while every other level/rarity starts unstarred and can be selected independently.
Defaults.starGiftedVicious = true
Defaults.starSproutSupreme = true
Defaults.starMondo = false
Defaults.starViciousAny = false
Defaults.starSproutAny = false
Defaults.starWindy = false
for level = 1, 12 do
	Defaults["starVicious" .. tostring(level)] = false
end
for _, rarity in ipairs({ "Basic", "Rare", "Moon", "Gummy", "Epic", "Legendary", "Supreme", "Festive", "Unknown" }) do
	if Defaults["starSprout" .. rarity] == nil then
		Defaults["starSprout" .. rarity] = rarity == "Supreme"
	end
end
local SPROUT_GIVE_UP_SECONDS = 1200
-- Atlas 1.2's Anti Lag folder, same names and order.
local PerformanceOptions = {
	{ "hidetokens", "Hide Tokens" },
	{ "honeytokens", "Only Hide Honey Tokens" },
	{ "hideeffects", "Hide Particles" },
	{ "hidebees", "Hide Bees" },
	{ "hidescenery", "Hide Flowers" },
	{ "hideballoons", "Destroy Balloons" },
	{ "destroytextures", "Destroy Textures" },
	{ "destroydecor", "Destroy Decorations" },
	{ "hide3d", "Disable 3D Rendering" },
	{ "hideactors", "Hide Other Players" },
	{ "hidegameui", "Hide BSS UI" },
	{ "antialag", "Anti Lag" },
}

local Ranges = {
	queueExpirySeconds = { 30, 300 },
	minHopDelay = { 0, 10 },
	pairWaitSeconds = { 0, 45 },
	blessingminutes = { 1, 59 },
	prioritymon = { 0, 10 },
	priorityvic = { 0, 10 },
	priorityspr = { 0, 10 },
	prioritywnd = { 0, 10 },
	prioritysprBasic = { 0, 10 },
	prioritysprRare = { 0, 10 },
	prioritysprMoon = { 0, 10 },
	prioritysprGummy = { 0, 10 },
	prioritysprEpic = { 0, 10 },
	prioritysprLegendary = { 0, 10 },
	prioritysprSupreme = { 0, 10 },
	prioritysprFestive = { 0, 10 },
	prioritysprUnknown = { 0, 10 },
	priorityvic1 = { 0, 10 },
	priorityvic2 = { 0, 10 },
	priorityvic3 = { 0, 10 },
	priorityvic4 = { 0, 10 },
	priorityvic5 = { 0, 10 },
	priorityvic6 = { 0, 10 },
	priorityvic7 = { 0, 10 },
	priorityvic8 = { 0, 10 },
	priorityvic9 = { 0, 10 },
	priorityvic10 = { 0, 10 },
	priorityvic11 = { 0, 10 },
	priorityvic12 = { 0, 10 },
	vicMinHealthPercent = { 1, 100 },
	walkspeed = { 30, 140 },
	walkmult = { 1, 2.5 },
	clickrate = { 0.05, 2 },
	maxplayers = { 2, 6 },
	seenmins = { 0, 180 },
	windywait = { 0, 120 },
	vicmin = { 1, 12 },
	vicmax = { 1, 12 },
	windymin = { 1, 25 },
	windymax = { 1, 25 },
}
local Choices = {
	mode = { "vichop", "sprouts", "windy" },
	movement = { "Walk" },
	viciousmethod = { "Walk" },
	windymethod = { "Walk" },
	crabmethod = { "Walk" },
}
local PlanterChoices = { preset = { "Blue", "Red", "White", "Custom" } }
local PlanterPresets = {
	Blue = { "comforting", "motivating", "satisfying", "refreshing", "invigorating" },
	Red = { "invigorating", "refreshing", "motivating", "satisfying", "comforting" },
	White = { "satisfying", "motivating", "refreshing", "comforting", "invigorating" },
}

-- Converts settings saved by builds before the shared 0..10 priority scale.
-- Zero remains "inherit general Sprouts priority" for rarity overrides.
function Logic.migratePriorityScale(config)
	if type(config) ~= "table" or tonumber(config.priorityScale) == 2 then
		return config
	end
	for _, key in ipairs({ "prioritymon", "priorityvic", "priorityspr", "prioritywnd" }) do
		local value = tonumber(config[key])
		if value then config[key] = math.clamp(math.floor(value * 2 + 0.5), 0, 10) end
	end
	for _, rarity in ipairs({ "Basic", "Rare", "Moon", "Gummy", "Epic", "Legendary", "Supreme", "Festive", "Unknown" }) do
		local key = "priorityspr" .. rarity
		local value = tonumber(config[key])
		if value and value > 0 then config[key] = math.clamp(math.floor(value * 2 + 0.5), 1, 10) end
	end
	for level = 1, 12 do
		local key = "priorityvic" .. tostring(level)
		local value = tonumber(config[key])
		if value then
			config[key] = math.clamp(math.floor((value - 1) * 10 / 11 + 0.5), 0, 10)
		end
	end
	for _, nectar in ipairs({ "comforting", "motivating", "satisfying", "refreshing", "invigorating" }) do
		local key = nectar .. "p"
		local value = tonumber(type(config.pl) == "table" and config.pl[key])
		if value then
			config.pl[key] = math.clamp(math.floor((6 - value) * 2 + 0.5), 0, 10)
		end
	end
	config.priorityScale = 2
	return config
end

function Logic.planterPreset(options, preset)
	if preset ~= "Custom" and not PlanterPresets[preset] then
		return false
	end
	-- A preset sets nectar order and targets. It only switches nectars on when none is on yet (a fresh
	-- config), so a nectar the user turned off stays off.
	local anyOn = false
	for _, nectar in ipairs(PlanterPresets.Red) do
		anyOn = anyOn or options[nectar] == true
	end
	for priority, nectar in ipairs(PlanterPresets[preset] or {}) do
		if not anyOn then
			options[nectar] = true
		end
		options[nectar .. "p"] = 12 - priority * 2 -- 10, 8, 6, 4, 2; higher is first
		options[nectar .. "min"] = priority <= 3 and 18 or priority == 4 and 15 or 10
	end
	options.preset = preset
	return true
end

local function discordWebhook(value)
	if type(value) ~= "string" or #value > 256 then
		return nil
	end
	local url = value:match("^%s*(.-)%s*$")
	if url == "" then
		return ""
	end
	local host, id, token = url:match("^https://([%w.]+)/api/webhooks/(%d+)/([%w_%-]+)$")
	if (host == "discord.com" or host == "discordapp.com") and #id >= 5 and #id <= 30 and #token >= 20 and #token <= 100 then
		return url
	end
	return nil
end

local PrivateConfigKeys = {
	hook = true, hookVicious = true, hookSprout = true, hookPlanters = true, hookWindy = true,
	hookMondo = true, hookBoss = true, hookReport = true,
	uid = true, relay = true, dashboardurl = true, room = true, pairKey = true,
}
local WebhookConfigKeys = {
	general = "hook", vic = "hookVicious", spr = "hookSprout", planters = "hookPlanters",
	wnd = "hookWindy", mon = "hookMondo", boss = "hookBoss", report = "hookReport",
}

function Logic.migrateConfig(config, input)
	if input.windymethod == nil and input.windyhover == false then
		config.windymethod = "Walk"
	end
	if input.crabmethod == nil and input.movement == "Walk" then
		config.crabmethod = "Walk"
	end
	if input.antialag == nil and (type(input.lowres) == "boolean" or type(input.nolighting) == "boolean") then
		config.antialag = input.lowres == true or input.nolighting == true
	end
	-- 2.15.24 and older: "Hide players & bees" covered both, "Hide flowers & scenery" also destroyed decorations.
	if input.hidebees == nil and type(input.hideactors) == "boolean" then
		config.hidebees = input.hideactors
	end
	if input.destroydecor == nil and type(input.hidescenery) == "boolean" then
		config.destroydecor = input.hidescenery
	end
	for old, current in pairs({ noeffects = "hideeffects", hideplayers = "hideactors", hidedecor = "hidescenery" }) do
		if input[current] == nil and type(input[old]) == "boolean" then
			config[current] = input[old]
		end
	end
end

function Logic.cleanConfig(config)
	for key in pairs(PrivateConfigKeys) do
		if key:match("^hook") then
			config[key] = discordWebhook(config[key]) or ""
		end
	end
	config.dashboardurl = Defaults.dashboardurl
	config.minHopDelay = Logic.number(config.minHopDelay, 0, 0, 10)
	config.pairWaitSeconds = Logic.number(config.pairWaitSeconds, 10, 0, 45)
	config.pairKey = type(config.pairKey) == "string" and config.pairKey:match("^[%w%p]+$") and #config.pairKey <= 10 and config.pairKey or ""
	if config.oiltasks then
		for name, enabled in pairs(config.oiltasks) do
			if enabled ~= true or not table.find(Logic.OilTasks, name) then
				config.oiltasks[name] = nil
			end
		end
	end
	if config.walkdynamic == true then
		config.walkspeedon = false
	end
	if config.main == true then
		config.donthop = true
	end
	if type(config.pl) == "table" then
		for key in pairs(config.pl) do
			if Defaults.pl[key] == nil then
				config.pl[key] = nil
			end
		end
	end
	-- Old settings and remote presets cannot re-enable flight, tweening or speed boosts.
	config.movement = "Walk"
	config.viciousmethod, config.windymethod, config.crabmethod = "Walk", "Walk", "Walk"
	config.walkspeedon, config.walkdynamic = false, false
	config.walkspeed, config.walkmult = 16, 1
	config.resetconvert = false
	for key in pairs(config) do
		if Defaults[key] == nil then
			config[key] = nil
		end
	end
	return config
end

function Logic.configPatch(input, base)
	if type(input) ~= "table" then
		return nil, "Config must be a JSON object"
	end
	input = table.clone(input)
	Logic.migratePriorityScale(input)
	Logic.migrateConfig(input, input)
	local function apply(values, schema, current, path)
		local result, known = table.clone(current), 0
		for key, value in pairs(values) do
			local default = schema[key]
			if default ~= nil then
				known += 1
				local name = path .. tostring(key)
				if type(value) ~= type(default) then
					error("Invalid setting: " .. name, 0)
				end
				if type(default) == "table" then
					if key == "dangermobs" or key == "raretween" or key == "oiltasks" or next(default) == nil then
						local selected, count = {}, 0
						for entry, item in pairs(value) do
							count += 1
							if count > 128 then
								error("Too many selections: " .. name, 0)
							end
							if key == "dangermobs" then
								if
									type(entry) ~= "number"
									or entry % 1 ~= 0
									or entry < 1
									or entry > 32
									or type(item) ~= "string"
									or #item > 80
								then
									error("Invalid monster list", 0)
								end
								selected[entry] = item
							else
								if type(entry) ~= "string" or #entry > 80 or type(item) ~= "boolean" then
									error("Invalid selections: " .. name, 0)
								end
								if item then
									selected[entry] = true
								end
							end
						end
						result[key] = selected
					else
						result[key] = apply(value, default, current[key], name .. ".")
					end
				elseif type(default) == "number" then
					local number = Logic.number(value, nil)
					if number == nil then
						error("Invalid number: " .. name, 0)
					end
					result[key] = number
				elseif type(default) == "string" then
					if #value > 2048 then
						error("Setting is too long: " .. name, 0)
					end
					result[key] = value
				else
					result[key] = value
				end
			end
		end
		return result, known
	end
	local ok, config, known = pcall(apply, input, Defaults, Logic.merge(Defaults, base or {}), "")
	if not ok then
		return nil, tostring(config)
	end
	if known == 0 then
		return nil, "No BubbleHop settings found"
	end
	for key, values in pairs(Choices) do
		if not table.find(values, config[key]) then
			return nil, "Invalid setting: " .. key
		end
	end
	if not table.find(PlanterChoices.preset, config.pl.preset) then
		return nil, "Invalid planter preset"
	end
	for key, range in pairs(Ranges) do
		config[key] = math.clamp(config[key], range[1], range[2])
	end
	if input.mode ~= nil then
		Logic.migrateModes(config, input)
	end
	config.alt, config.altquick, config.followmain = nil, nil, nil
	if input.walkspeedon == true and input.walkdynamic ~= true then
		config.walkdynamic = false
	end
	return Logic.cleanConfig(config)
end

local App = {
	Version = "2.15.59-planter-glitter-status-webhooks",
	Marker = SOURCE_MARKER,
	Job = game.JobId,
	Alive = true,
	Running = false,
	Generation = 0,
	Moving = false,
	Hopping = false,
	Connections = {},
	Collision = {},
	PerformanceChanges = {}, -- strong keys: see App:ChangeProperty
	Logs = {},
	-- Strong keys (pruned each minute by App:PruneObjectMaps): Roblox drops Instance keys from weak tables while the
	-- object still exists (checked live: 0 of 500 parts kept), so a sprout given up on was farmed again, 20 minutes
	-- at a time, and a skipped Vicious or a finished Windy came back.
	SeenTokens = {},
	Completed = {},
	WindyRetry = {},
	Status = "Ready",
	Folder = "BubbleHop",
	Prefix = "BubbleHop/readable_" .. Player.UserId,
	SourceFile = "BubbleHop/source_readable.lua",
	LastSave = os.clock(),
	Logic = Logic,
	PerformanceOptions = PerformanceOptions,
	Defaults = Defaults,
	Ranges = Ranges,
	Choices = Choices,
	Room = Logic.newRoom(),
	PairRoom = Logic.newPairRoom(),
	PairTargetId = nil,
	Dashboard = { events = {}, nextPoll = 0, failures = 0, commands = {} },
	BossDone = {},
	Workers = {},
	HttpWorkers = {},
}
App.ReleaseURL = CANONICAL_SOURCE_URL

function App:ReportTTL()
	return Logic.number(self.Config and self.Config.queueExpirySeconds, Logic.DEFAULT_REPORT_TTL, 30, 300)
end

-- Atlas 1.2 walking graph, compacted. Each row is one node: an optional "+gap" to its ID (default +1),
-- its X, Y, Z offset from the previous node, then links as ID offsets. A bare offset is a two-way walk,
-- a suffix marks a one-way link: O walk, J/K jump, M multi-jump, C coconut jump, D drop, W wait,
-- N night jump, B King Beetle entry, G needs 35 bees, E/F/H Diamond glider jumps, X glider drop.
-- "*n" repeats the previous row n more times.
local ATLAS_MAP = [=[
47 30 479 1 7 8 2744
0 0 13 1 6 7 8
*4
0 0 13 6 7
13 0 -78 1 7 8 2737 2760
0 0 13 1 6 7 8
*4
0 0 13 6 7
13 0 -78 1 7 8 2730 2753
0 0 13 1 6 7 8
*4
0 0 13 6 7
13 0 -78 1 2740 2741 2746
0 0 13 1 8 2740
0 0 13 1 7 8
0 0 13 1 6 7 8
*2
0 0 13 6 7
+3 13 0 -52 1 7 8 2732
0 0 13 1 6 7 8
*2
0 0 13 6 7
+3 13 0 -52 1 2725 2726 2727 2752 2753
0 0 13 1 2726 2751 2752
0 0 13 1 2725 2748 2750
0 0 13 1 2746 2747 2749
0 0 13 2745 2746
-23 -12 -618 1 6 7
0 0 13 1 6 7 86 95 96
0 0 13 1 5 6 7 85 94 95 96
0 0 13 1 5 6 7 94 95 96
*1
0 0 13 5 6 94 95 96
13 0 -65 1 7 2933
0 0 13 1 6 7
0 0 13 1 5 6 7
*2
0 0 13 5 6 88 89 90
13 0 -65 1 6 7
0 0 13 1 5 6 7
*3
0 0 13 5 6
13 0 -65 1 6 7
0 0 13 1 5 6 7
*3
0 0 13 5 6
13 0 -65 1 6 7
0 0 13 1 5 6 7
*3
0 0 13 5 6
13 0 -65 1 6 7
0 0 13 1 5 6 7
*3
0 0 13 5 6 85
13 0 -65 1 6 7
0 0 13 1 5 6 7
*3
0 0 13 5 6 79 83
13 0 -65 1 6
0 0 13 1 6 7
0 0 13 1 5 6 7
*2
0 0 13 5 6 73 77 81
13 0 -65 1 6
0 0 13 1 6 7
0 0 13 1 5 6 7
*2
0 0 13 5 6 71 75
13 0 -65 1
0 0 13 1
*1
0 0 13 1 2805
0 0 13 1
0 0 13 69
-177 0 -52 1 9 10 2357 2358 2359
0 0 13 1 8 9 10 2357 2358 2359
*5
0 0 13 8 9 2357 2358 2879
+2 13 0 -91 1 9 10
0 0 13 1 8 9 10
*5
0 0 13 8 9
+2 13 0 -91 1 9 10
0 0 13 1 8 9 10
*5
0 0 13 8 9
+2 13 0 -91 1 9 10
0 0 13 1 8 9 10
*3
0 0 13 1 8 9
0 0 13 1 8
0 0 13
+2 13 0 -91 1
0 0 13 1
*3
0 0 13
+2 0 0 26 1 2837 2841
0 0 13 143O 148O 153O 2836 2840
-213 0 -52 1 5 6 2403 2404 2405 2832
0 0 13 4 5 2403 2404 2405 2819
+2 0 0 26 1 5 6 2395 2404
0 0 13 4 5 1061O 1072O 2394 2403 3145
13 0 -52 1 5 6 2240 2398 2399 2400 2827
0 0 13 1 4 5 6 2814
0 0 13 1 4 5 6 2813
0 0 13 1 4 5 6
0 0 13 4 5 1067O 1078O 1089O 2398
13 0 -52 1 2234 2235 2236 2822
0 0 13 1 2234 2235 2236
*1
0 0 13 1 2234 2235 2244 2742
0 0 13 1073O 1084O 1095O 2234 2741
275 0 -36 1 4 5
0 0 13 1 3 4 5
0 0 13 1 3 4 2739
0 0 13 3 163O 164O 168O 169O 173O 174O 179O 2738
13 0 -39 1 4 5
0 0 13 1 3 4 5
0 0 13 3 4 5 2735
+2 13 0 -26 1
0 0 13 1
*1
0 0 13 161O 165O 166O 170O 171O 175O 176O
+2 -103 16 -23 -41O -30O 1 4 5
0 0 13 -40O -31O -30O 1 3 4 5 113O
0 0 13 -31O 3 4 117O 122O 127O 132O
13 0 -39 -131O -125O 1 4 5
0 0 13 1 3 4 5
*1
0 0 13 3 4 123O 128O 133O
13 0 -39 -129O -123O -117O 1 5
0 0 13 1 4 5
0 0 13 1 3 4 5
0 0 13 3 4 124O 129O 134O
+2 13 0 -26 1 4 5
0 0 13 1 3 4 5
0 0 13 3 4 125O 130O 135O
+2 13 0 -26 1 4 5
0 0 13 1 3 4 5
0 0 13 3 4 126O 131O 136O
13 0 -39 -123O -117O -105O -32O -31O -30O -28O -27O 1
0 0 13 -106O -33O -32O -31O -29O -28O -27O 1
0 0 13 -33O -32O -31O -29O 1 2707
0 0 13 -33O -32O -29O 127O 132O 137O
-36 -32 87 1 8 9 2529
0 0 13 1 7 8 9
*5
0 0 13 7 8
13 0 -91 1 8 9 2521
0 0 13 1 7 8 9
*5
0 0 13 7 8
13 0 -91 1 8 9
0 0 13 1 7 8 9
*5
0 0 13 7 8
13 0 -91 1 8 9
0 0 13 1 7 8 9
*5
0 0 13 7 8
13 0 -91 1 8 9
0 0 13 1 7 8 9
*5
0 0 13 7 8
13 0 -91 1 8 9
0 0 13 1 7 8 9
*5
0 0 13 7 8
13 0 -91 1 8 9
0 0 13 1 7 8 9
*5
0 0 13 7 8
13 0 -91 1 8 9 2472
0 0 13 1 7 8 9 2471
0 0 13 1 7 8 9
*4
0 0 13 7 8
13 0 -91 1 8 9 2464
0 0 13 1 7 8 9 2463
0 0 13 1 7 8 9
*4
0 0 13 7 8
13 0 -91 1
0 0 13 1
*5
0 0 13
-209 0 -172 1 5 6
0 0 13 1 4 5 6
*2
0 0 13 4 5 2078 2080
13 0 -52 1 5 6
0 0 13 1 4 5 6
*2
0 0 13 4 5 2073 2075 2566
13 0 -52 1 5 6
0 0 13 1 4 5 6
*2
0 0 13 4 5 2070 2561
13 0 -52 1 5 6
0 0 13 1 4 5 6
*2
0 0 13 4 5 2556
13 0 -52 1 5 6
0 0 13 1 4 5 6
*2
0 0 13 4 5
13 0 -52 1 5 6
0 0 13 1 4 5 6
*2
0 0 13 4 5
13 0 -52 1 5 6
0 0 13 1 4 5 6
*2
0 0 13 4 5
13 0 -52 1 5 6
0 0 13 1 4 5 6
*2
0 0 13 4 5
13 0 -52 1 5 6
0 0 13 1 4 5 6
*2
0 0 13 4 5
13 0 -52 1 5 6
0 0 13 1 4 5 6
*2
0 0 13 4 5
13 0 -52 1 5 6
0 0 13 1 4 5 6
*2
0 0 13 4 5
13 0 -52 -168K 1 5 6
0 0 13 1 4 5 6
*2
0 0 13 4 5
13 0 -52 1 5 6
0 0 13 1 4 5 6
*2
0 0 13 4 5
13 0 -52 -170K 1 5 6
0 0 13 1 4 5 6
*2
0 0 13 4 5
13 0 -52 1 5 6
0 0 13 1 4 5 6
*2
0 0 13 4 5
13 0 -52 1 5 6
0 0 13 1 4 5 6
*2
0 0 13 4 5 2369B
13 0 -52 1
0 0 13 1 2520
0 0 13 1 2518 2519
0 0 13 1 2517 2518
0 0 13 2516
35 0 -38 1 4 5 2517
0 0 13 1 3 4 5 2516 2517
0 0 13 1 3 4 5 2515 2516
0 0 13 3 4 2516
13 0 -39 1 4 5
0 0 13 1 3 4 5
*1
0 0 13 3 4 2512 2513
13 0 -39 1 4 5
0 0 13 1 3 4 5 2512
0 0 13 1 3 4 5
0 0 13 3 4 2509 2510
13 0 -39 1 4 5
0 0 13 1 3 4 5
*1
0 0 13 3 4 2506
13 0 -39 1 4 5 2507
0 0 13 1 3 4 5
0 0 13 1 3 4
0 0 13
13 0 -39 1 2502 2503
0 0 13 1
*1
0 0 13
-50 54 -58 1 3 4
0 0 13 1 2 3 4
0 0 13 2 3 2502 2504 2505K 2506
13 0 -26 1 3 4
0 0 13 1 2 3 4
0 0 13 2 3 2502K
13 0 -26 1 3 4
0 0 13 1 2 3 4
0 0 13 2 3 2499K
13 0 -26 1
0 0 13 1
0 0 13
-698 10 -303 1 12 13 1084 1085 1088
0 0 13 1 11 12 13 1084
0 0 13 1 11 12 13
*4
0 0 13 1 11 12 13 1180
0 0 13 1 11 12 13 1179 1180
0 0 13 1 11 12 13 1178 1179 1180
0 0 13 1 11 12 13 1146 1176 1178 1179
0 0 13 11 12 1145 1146 1178 2784
13 0 -143 1 12 13 1073 1076 1079
0 0 13 1 11 12 13
*9
0 0 13 11 12 1133 2772 2773 2779
13 0 -143 1 12 13 1064 1067 1070
0 0 13 1 11 12 13
*9
0 0 13 11 12 2767
13 0 -143 1 12 13 1055 1058 1061
0 0 13 1 11 12 13
*9
0 0 13 11 12 2754
13 0 -143 1 12 13 1046 1049 1052
0 0 13 1 11 12 13
*9
0 0 13 11 12 2742 2744
13 0 -143 1 12 13 1037 1040 1043
0 0 13 1 11 12 13
*9
0 0 13 11 12 2671 2732
13 0 -143 1 12 13 1028 1031 1034
0 0 13 1 11 12 13
*9
0 0 13 11 12 2659
13 0 -143 1 12 13 1019 1022 1025
0 0 13 1 11 12 13
*9
0 0 13 11 12 2647
13 0 -143 1 13 1010 1013 1016
0 0 13 1 12 13
0 0 13 1 11 12 13
*1
0 0 13 1 11 12
0 0 13 1 11 13
0 0 13 1 12 13
0 0 13 1 11 12 13
0 0 13 1 12 13
0 0 13 1 11 12 13
*1
0 0 13 11 12
+2 13 0 -130 1 11 12 13
0 0 13 1 11 12 13
*1
0 0 13 11 12
+2 0 0 26 1 11 12 13
0 0 13 11 12
0 0 13 1 11 12 13
*2
0 0 13 11 12 2756
13 0 -143 1 12 13 992 994 995
0 0 13 1 11 12 13
*9
0 0 13 11 12 2744 2768
13 0 -143 1 12 13 983
0 0 13 1 11 12 13
*9
0 0 13 11 12 2732 2756
13 0 -143 1 12 13
0 0 13 1 11 12 13
*8
0 0 13 1 11 12
0 0 13 11
13 0 -143 1 12 13
0 0 13 1 11 12 13
*8
0 0 13 11 12 13
+2 13 0 -130 1 12 13
0 0 13 1 11 12 13
*9
0 0 13 11 12
13 0 -143 1 12 13
0 0 13 1 11 12 13
*9
0 0 13 11 12
13 0 -143 1 12 13
0 0 13 1 11 12 13
*9
0 0 13 11 12 1919O 1928O 1937O 1938O 1948O
13 0 -143 1 12 13
0 0 13 1 11 12 13
*9
0 0 13 11 12 1916O 1925O 1934O
13 0 -143 1 12 13
0 0 13 1 11 12 13
*5
0 0 13 1 11 12
0 0 13 1 11 13
0 0 13 1 12 13
0 0 13 1 11 12
0 0 13 11 1904O 1913O 1921O 1922O
13 0 -143 1
0 0 13 1
*5
0 0 13
+2 0 0 26 1
0 0 13
+2 233 -35 221 -332O -327O -322O 1 10 11
0 0 13 1 9 10 11
0 0 13 1 9 10 11 1739O 2219O
0 0 13 1 9 10 11 1738O 1739O 2217
0 0 13 1 9 10 11 1738O 1739O 2216
0 0 13 1 9 10 11 1738O 1739O
*2
0 0 13 1 9 10 11 1738O
0 0 13 9 10
13 0 -117 -337O -332O -327O 1 10 11
0 0 13 1 9 10 11
*1
0 0 13 1 9 10 11 2207
0 0 13 1 9 10 11 2206
0 0 13 1 9 10 11
*3
0 0 13 9 10
13 0 -117 -342O -337O -332O 1 10 11
0 0 13 1 9 10 11
*7
0 0 13 9 10
13 0 -117 -347O -342O -337O 1 10 11
0 0 13 1 9 10 11
*7
0 0 13 9 10
13 0 -117 -352O -347O -342O 1 10 11
0 0 13 1 9 10 11
*7
0 0 13 9 10
13 0 -117 -357O -352O -347O 1 10 11
0 0 13 1 9 10 11
*7
0 0 13 9 10
13 0 -117 -362O -357O -352O 1 10 11
0 0 13 1 9 10 11
*7
0 0 13 9 10
13 0 -117 1 10 11
0 0 13 1 9 10 11
*7
0 0 13 9 10
13 0 -117 1 10 11
0 0 13 1 9 10 11
*6
0 0 13 1 9 10
0 0 13 9
13 0 -117 1 10 11 2149O
0 0 13 1 9 10 11
*6
0 0 13 9 10
+2 13 0 -104 -388O -383O -377O 1 10 11 2139O
0 0 13 1 9 10
0 0 13 1 10 11
0 0 13 1 9 10 11
*4
0 0 13 9 10
+2 13 0 -104 -387O 1 2129O
0 0 13 1 9 2111
0 0 13 1 8 9 2110
0 0 13 1 8 2110
0 0 13 1 2109
0 0 13 1
*2
0 0 13
+2 21 0 -82 1 2 3 2102
0 0 13 1 2 2101 2102 2103
13 0 -13 1 2 3
0 0 13 1 2 2101
13 0 -13 1 2 3
0 0 13 1 2
13 0 -13 1 2 3
0 0 13 1 2
13 0 -13 1 2 3
0 0 13 1 2
13 0 -13 1 2 3
0 0 13 1 2
13 0 -13 1 2 3
0 0 13 1 2
13 0 -13 1
0 0 13
-72 18 13 -15O -13O -11O 1 2 3 2087O
0 0 13 1 2 2086O 2097 2101
13 0 -13 -13O -11O 1 2 3
0 0 13 1 2 2099
13 0 -13 -13O -11O 1 2 3
0 0 13 1 2
13 0 -13 -13O -11O 1
0 0 13
+3 -30 10 11 -9O -7O -5O 1 2 3
0 0 13 1 2
13 0 -13 -9O -7O -5O 1 2 3
0 0 13 1 2
13 0 -13 -9O -7O 1 2 3
0 0 13 1 2
13 0 -13 -9O 1
0 0 13
-31 12 6 -8O -7O -6O -5O -3O 1 3 4
0 0 13 -8O -6O 1 2 3 4
0 0 13 2 3
13 0 -26 -10O -9O -8O -7O -6O -4O 1 3
0 0 13 1 2 4
0 0 13 3
13 0 -26 -11O -10O -9O -8O -7O 3 4
+2 0 0 26 3
13 0 -26 -12O -11O -10O 1
0 0 13 -11O 1
0 0 13
-657 -2 176 1 7 8 1370K 2814J 2815J
0 0 13 1 6 7 8 1369K 1370K
*1
0 0 13 1 6 7 8 1369K
0 0 13 1 6 7 8
*1
0 0 13 6 7
13 0 -78 1 7 8 2807J 2808J
0 0 13 1 6 7 8
*4
0 0 13 6 7
13 0 -78 1 7 8 2801J
0 0 13 1 6 7 8
*4
0 0 13 6 7
13 0 -78 1 7 8 2013O 2016O
0 0 13 1 6 7 8
*4
0 0 13 6 7
13 0 -78 1 7 8 2006O 2009O
0 0 13 1 6 7 8
*4
0 0 13 6 7
13 0 -78 1 7 8 1999O 2002O 2778O
0 0 13 1 6 7 8
*4
0 0 13 6 7
13 0 -78 1 7 8 1992O 1995O 2771O
0 0 13 1 6 7 8
*4
0 0 13 6 7
13 0 -78 1 7 8 2764O
0 0 13 1 6 7 8
*4
0 0 13 6 7
13 0 -78 1 2757O
0 0 13 1
*1
0 0 13 1 2736
0 0 13 1 2735 2736
0 0 13 1 2734 2735
0 0 13 2733 2734
88 -67 -294 1 4 5 365 376 387 1942
0 0 13 1 3 4 5 1940 1941
0 0 13 1 3 4 5 1939 1940
0 0 13 3 4 1366 1373 1380 1937 1938
13 0 -39 1 4 5 372 383 394
0 0 13 1 3 4 5
*1
0 0 13 3 4 1369 1376
13 0 -39 1 4 5 379 390 401
0 0 13 1 3 4 5
*1
0 0 13 3 4
13 0 -39 1 4 5 386 397 408
0 0 13 1 3 4 5
*1
0 0 13 3 4
13 0 -39 1 4 5 393 404 415
0 0 13 1 3 4 5
*1
0 0 13 3 4
13 0 -39 1 4 5 400 411 422
0 0 13 1 3 4 5
*1
0 0 13 3 4 1381 1388 1395
13 0 -39 1 4 5 407 418 429
0 0 13 1 3 4 5
*1
0 0 13 3 4 1384 1391 1398
13 0 -39 1 4 5 414 425 1285
0 0 13 1 3 4 5
*1
0 0 13 3 4 1387 1394
13 0 -39 1 4 5 421 1281 1285
0 0 13 1 3 4 5
*1
0 0 13 3 4
13 0 -39 1 4 5 1277 1281 1285
0 0 13 1 3 4 5
*1
0 0 13 3 4
13 0 -39 1 4 5 1277 1281 1285
0 0 13 1 3 4 5
*1
0 0 13 3 4
13 0 -39 1 4 5 1277 1281 1285
0 0 13 1 3 4 5
*1
0 0 13 3 4
13 0 -39 1 4 5 1277 1281 1285
0 0 13 1 3 4 5
*1
0 0 13 3 4
13 0 -39 1 1277 1281 1938
0 0 13 1 1937
0 0 13 1
0 0 13
-31 172 -494 11 12 2492J 2532 2533
+4 0 0 52 1 10 11 12 2467 2469
0 0 13 1 10 11 12 2466
0 0 13 1 10 11 12
*3
0 0 13 10 11 2460O
13 0 -130 1 11 12 2521 2522
0 0 13 1 10 11 12
0 0 13 1 10 11 12 2480J
0 0 13 1 10 11 12 2479J
0 0 13 1 10 11 12
*5
0 0 13 10 11
13 0 -130 1 11 12 2483 2510 2511
0 0 13 1 10 11 12
*8
0 0 13 10 11
13 0 -130 1 11 12
0 0 13 1 10 11 12
*8
0 0 13 10 11
13 0 -130 1 11 12
0 0 13 1 10 11 12
*8
0 0 13 10 11
13 0 -130 1 11 12
0 0 13 1 10 11 12
*8
0 0 13 10 11 2188 2189
13 0 -130 1 12
0 0 13 1 11 12
0 0 13 1 10 11 12
*7
0 0 13 10 11 2177 2178
+2 13 0 -117 1 12
0 0 13 1 11 12
0 0 13 1 10 11 12
*6
0 0 13 10 11 2166 2167
+3 13 0 -104 1 2404J
0 0 13 1 2408O
0 0 13 1 2406O 2407O
0 0 13 1 2404O 2406O
0 0 13 1 2410O
0 0 13 1 2406O 2409O
0 0 13 1
*1
0 0 13
+4 -168 0 -18 1 5 6 7
0 0 13 1 5 6 7
0 0 13 5 6
13 0 -65 1 6 7
0 0 13 1 5 6 7
*3
0 0 13 5 6
13 0 -65 1 2360
0 0 13 1
*3
0 0 13
+7 -32 56 -488 1 11 12
0 0 13 1 10 11 12
*8
0 0 13 10 11
13 0 -130 1 11 12
0 0 13 1 10 11 12
*8
0 0 13 10 11
13 0 -130 1 11 12
0 0 13 1 10 11 12
*8
0 0 13 10 11
13 0 -130 1 11 12
0 0 13 1 10 11 12
*8
0 0 13 10 11
13 0 -130 1
0 0 13 1
*4
0 0 13 1 12
0 0 13 1 11 12
0 0 13 1 10 11 12
*1
0 0 13 10 11 2331
+8 13 0 -39 1 11 12 2354J
0 0 13 1 10 11 12
*1
0 0 13 10 11 2318 2320
+8 13 0 -39 1 11 12 2343J
0 0 13 1 10 11 12
*1
0 0 13 10 11 2307 2309
+8 13 0 -39 1 11 12 2332J
0 0 13 1 10 11 12
*1
0 0 13 10 11 2296 2298
+8 13 0 -39 1 10 11 12 2321J
0 0 13 1 10 11 12
*1
0 0 13 10 11 2285
13 0 -130 1 11 12
0 0 13 1 10 11 12
*8
0 0 13 10 11 2274
13 0 -130 1 11 12
0 0 13 1 10 11 12
*8
0 0 13 10 11
13 0 -130 1 11 12
0 0 13 1 10 11 12
*8
0 0 13 10 11
13 0 -130 1 11 12
0 0 13 1 10 11 12
*8
0 0 13 10 11
13 0 -130 1
0 0 13 1
*8
0 0 13 2234O
-276 -229 532 1 11 12
0 0 13 1 10 11 12
*4
0 0 13 1 10 11 12 1508 1509
0 0 13 1 10 11 12 1507 1508 1509
0 0 13 1 10 11 12 1507 1508
0 0 13 10 11 12
+2 13 0 -117 -1061K 1 11 12
0 0 13 1 10 11 12
*2
0 0 13 1 10 11
0 0 13 1 10
0 0 13 1 12
0 0 13 1 11 12
0 0 13 1 10 11 12
*1
0 0 13 10 11
13 0 -130 -1072K -1067K 1 11 12
0 0 13 1 10 11 12
*2
0 0 13 10 11 12
+3 0 0 39 1 10 11 12
0 0 13 1 10 11 12
*1
0 0 13 10 11
13 0 -130 -1083K -1078K -1073K 1 11 12
0 0 13 1 10 11 12
*8
0 0 13 10 11
13 0 -130 -1089K -1084K 1 11 12 1657K
0 0 13 1 10 11 12
*8
0 0 13 10 11
13 0 -130 -1095K 1 11 12 1645K 1646K
0 0 13 1 10 11 12
*8
0 0 13 10 11
13 0 -130 1 11 12 1634K 1635K
0 0 13 1 10 11 12
*8
0 0 13 10 11
13 0 -130 1 11 12 1623K
0 0 13 1 10 11 12
0 0 13 1 10 11
0 0 13 1 12
0 0 13 1 11 12
0 0 13 1 10 11 12
*4
0 0 13 10 11
13 0 -130 1 11 12 1124K 1133K 1142K
0 0 13 1 10 11 12
0 0 13 10 11 12
+2 0 0 26 1 10 11 12
0 0 13 1 10 11 12
*4
0 0 13 10 11
13 0 -130 1 11 12 1122K 1131K 1140K
0 0 13 1 10 11 12
*8
0 0 13 10 11
13 0 -130 1
0 0 13 1
*5
0 0 13 1 860 861 1501
0 0 13 1 859 860 861
*1
0 0 13 859 860
-508 120 269 1 11 12 2284 2285 2286
0 0 13 1 10 11 12
*8
0 0 13 10 11
13 0 -130 1 11 12 2274 2275 2276 2277
0 0 13 1 10 11 12
*8
0 0 13 10 11
13 0 -130 1 11 12 97K 2265 2266 2267
0 0 13 1 10 11 12
*8
0 0 13 10 11
13 0 -130 1 11 12 94K 2255 2256 2257 2258
0 0 13 1 10 11 12
*8
0 0 13 10 11
13 0 -130 1 11 12 83K 91K 2245 2246 2247 2248
0 0 13 1 10 11 12
*8
0 0 13 10 11
13 0 -130 1 11 12 80K 88K 2236 2237 2238 2239
0 0 13 1 10 11 12
*8
0 0 13 10 11
13 0 -130 1 11 12 77K 85K 2226 2227 2228 2229
0 0 13 1 10 11 12 2161O
0 0 13 1 10 11 12 2159O 2160O
0 0 13 1 10 11 12 2157O 2158O 2159O
0 0 13 1 10 11 12 2154O 2155O 2156O 2157O 2158O
0 0 13 1 10 11 12 2152O 2153O 2154O 2155O
0 0 13 1 10 11 12 2150O 2151O 2152O 2153O
0 0 13 1 10 11 12 2148O 2149O 2150O 2151O
0 0 13 1 10 11 12 2145O 2146O 2147O
0 0 13 1 10 11 12 2143O 2144O
0 0 13 10 11
13 0 -130 1 752O 753O 758O 2133O 2134O 2135O 2217 2218
0 0 13 1 751O 752O 2132O 2133O 2134O 2135O
0 0 13 1 751O 2129O 2134O 2135O 2161O
0 0 13 1 2121O 2158O 2159O 2160O
0 0 13 1 2156O 2157O 2158O
0 0 13 1 2154O 2155O 2156O
0 0 13 1 2152O 2153O 2154O
0 0 13 1 2151O 2152O
0 0 13 1 2148O 2150O
0 0 13 1 2148O 2157O
0 0 13 2144O 2145O 2155O
-100 15 -231 1 8 9
0 0 13 1 7 8 9
*5
0 0 13 -95O 7 8
13 0 -91 1 8 9
0 0 13 1 7 8 9
*5
0 0 13 -103O -92O 7 8
13 0 -91 1 8
0 0 13 1 7 9
0 0 13 1 8 9
0 0 13 1 7 8 9
0 0 13 1 7 8
0 0 13 1 7
0 0 13 1 9
0 0 13 -111O -100O -89O 8
13 0 -91 8 9
+2 0 0 26 1 7 8 2169
0 0 13 1 7 2168
0 0 13 9 2167
+3 0 0 39 -108O -97O -86O 7 8
13 0 -91 1 8 9
0 0 13 1 7 8 9
0 0 13 7 8 2161
+3 0 0 39 1 8 9 2158
0 0 13 1 7 8 9
0 0 13 -105O -94O -83O 7 8
13 0 -91 1 8 9
0 0 13 1 7 8 9
0 0 13 7 8 9 2153
+3 0 0 39 1 7 8 9 2150
0 0 13 1 7 8 9
0 0 13 -102O -91O -80O 7 8
13 0 -91 1 8 9
0 0 13 1 7 8 9
0 0 13 1 7 8 9 2145
0 0 13 1 7 8 9 2144
0 0 13 1 7 8 9 2143
0 0 13 1 7 8 9 2142
0 0 13 1 7 8 9
0 0 13 -99O -88O -77O 7 8
13 0 -91 1 8 9
0 0 13 1 7 8 9
*5
0 0 13 -96O -85O -74O 7 8
13 0 -91 1 1997O 2156O 2157O
0 0 13 1 627O 1996O
0 0 13 1 626O 628O 629O 1991O 1995O
0 0 13 1 625O 627O 628O 629O 1990O 1994O
0 0 13 1 624O 626O 627O 628O 669O 670O 1989O 1993O
0 0 13 1 626O 668O 669O 673O 678O 1988O
0 0 13 1 626O 671O 672O 673O 675O 677O
0 0 13 -93O -82O 625O 671O 672O 673O 674O 676O 677O
68 -70 -712 1 3 4
0 0 13 1 2 3 4
0 0 13 2 3
13 0 -26 1 3 4
0 0 13 1 2 3 4
0 0 13 2 3
13 0 -26 1 3 4
0 0 13 1 2 3 4
0 0 13 2 3
13 0 -26 1 3 4
0 0 13 1 2 3 4
0 0 13 2 3
13 0 -26 1 3 4
0 0 13 1 2 3 4
0 0 13 2 3
13 0 -26 1 3 4
0 0 13 1 2 3 4
0 0 13 2 3
13 0 -26 1 3 4
0 0 13 1 2 3 4
0 0 13 2 3
13 0 -26 1 3 4
0 0 13 1 2 3 4
0 0 13 2 3
13 0 -26 1 3 4
0 0 13 1 2 3 4
0 0 13 2 3
13 0 -26 1 3 4
0 0 13 1 2 3 4
0 0 13 2 3
13 0 -26 1
0 0 13 1 1653
0 0 13 1652
+2 -193 0 178 1 9 10 11
0 0 13 1 9 10 11
*1
0 0 13 1 9 10 11 1673 1674
0 0 13 1 9 10 11 1672 1673
0 0 13 1 9 10 11
0 0 13 9 10 11
+3 13 0 -91 1 10 11
0 0 13 1 9 10 11
*6
0 0 13 9 10 11
+2 13 0 -104 1 10 11
0 0 13 1 9 10 11
*7
0 0 13 9 10
13 0 -117 1 10 11
0 0 13 1 9 10 11
*7
0 0 13 9 10
13 0 -117 1 1639
0 0 13 1 1638
0 0 13 1
*6
0 0 13
-91 0 -166 1 3 4
0 0 13 1 2 3 4
0 0 13 2 3
13 0 -26 1 4 1576
0 0 13 1 3 4
0 0 13 2 3
+2 13 0 -13 1 3 4 1572
0 0 13 2 3
+2 13 0 -13 1 4 1569 1570 1573J
0 0 13 3
+3 13 0 0 3 1566
+3 13 0 0 2 3 1561 1563 1568J
+2 13 0 -13 1 2 3 4 1558 1559
0 0 13 2 3
13 0 -26 1 1556
0 0 13 1
0 0 13
-91 22 -45 1 2 3
0 0 13 -25O 1 2
13 0 -13 1 2 3
0 0 13 -24O 1 2
13 0 -13 1 2 3
0 0 13 1 2
13 0 -13 1 2 3
0 0 13 1 2 1553O
13 0 -13 1 2 3
0 0 13 1 2 1550O
13 0 -13 1 2 3 14
0 0 13 1 2 1547O
13 0 -13 1 2 3 11 12 21 1545O
0 0 13 1 2 11
13 0 -13 -1198O -1197O 1 10 18 19
0 0 13 -1198O -1197O -18O 18
-13 0 -129 1 9 10 1551 1552
0 0 13 1 8 9 10 1550 1551
0 0 13 1 8 9 10 1544 1546 1549 1550
0 0 13 1 8 9 10 1543 1545 1546 1549
0 0 13 1 8 9 10
*3
0 0 13 8 9
13 0 -104 -132O -131O 1
0 0 13 -132O -131O 1
0 0 13 -1217O -132O 1
0 0 13 -1218O -1217O 1
*4
0 0 13 -1218O -1217O
-89 14 -106 1 4 5
0 0 13 1 3 4 5
*1
0 0 13 3 4 9J 14
13 0 -39 1 4 5
0 0 13 1 3 4 5
*1
0 0 13 3 4 5 10J 15
13 0 -39 1 1527O 1528O 1531
0 0 13 1 1530
0 0 13 1 1521O 1529 1530
0 0 13 6 11J 16 1529
-24 7 20 -9O 1 5
0 0 13 1 4
0 0 13 1 6
0 0 13 1 5 6
0 0 13 -50O -48O 4 5
13 0 -52 -10O 5
+3 0 0 39 1 5 6
0 0 13 -53O -51O 4 5
13 0 -52 -11O 5 6 1519
+3 0 0 39 1 6
0 0 13 -56O -54O 5
13 0 -52 1 5 6 1514 1515
0 0 13 4 5 6
+3 0 0 39 -59O -57O 4 5
13 0 -52 1 5 6 1509 1510
0 0 13 1 4 5 6
*2
0 0 13 -62O -60O 4 5
13 0 -52 -51O -50O 1 1505
0 0 13 -51O -50O 1
*2
0 0 13 -65O -63O -51O
+2 -126 -43 126 1 4
0 0 13 1
0 0 13 6
+2 13 0 -39 5
+4 0 0 52 5
13 0 -52 5 6
+4 0 0 52 4 5
13 0 -52 1 5 6
0 0 13 1 4 5 6
*2
0 0 13 4 5
13 0 -52 1 5 6
0 0 13 1 4 5 6
*2
0 0 13 4 5
13 0 -52 1 1502
0 0 13 1 1501 1502
0 0 13 1 1500 1501
0 0 13 1 1500
0 0 13 1499
663 0 -276 1 7 8
0 0 13 1 6 7 8
*4
0 0 13 6 7
13 0 -78 1 7 8
0 0 13 1 6 7 8
*4
0 0 13 6 7 1289
13 0 -78 1 7 8
0 0 13 1 6 7 8
*4
0 0 13 6 7 1282 1283
13 0 -78 1 7 8
0 0 13 1 6 7 8
*4
0 0 13 6 7 1275 1276 1277
13 0 -78 1 7 8
0 0 13 1 6 7 8
*4
0 0 13 6 7 1269 1270 1271
13 0 -78 1 7 8
0 0 13 1 6 7 8
*4
0 0 13 6 7 1263 1264 1265
13 0 -78 1 7 8
0 0 13 1 6 7 8
*4
0 0 13 6 7 1257 1258 1259
13 0 -78 1 7 8
0 0 13 1 6 7 8
*4
0 0 13 6 7 1251 1252 1253
13 0 -78 1 7 8
0 0 13 1 6 7 8
*4
0 0 13 6 7 1245 1246 1247
13 0 -78 1
0 0 13 1
*1
0 0 13 1 1319
0 0 13 1 1317 1318
0 0 13 1 1316
0 0 13 1239 1240
-184 0 30 1 5 6
0 0 13 1 4 5 6
*2
0 0 13 4 5 1227
13 0 -52 1 5 6
0 0 13 1 4 5 6
*2
0 0 13 4 5 1221 1222
13 0 -52 1 5 6
0 0 13 1 4 5 6
*2
0 0 13 4 5 1216 1217
13 0 -52 1 5 6 1214
0 0 13 1 4 5 6
*2
0 0 13 4 5 1211 1212
13 0 -52 1
0 0 13 1 5 6
0 0 13 1 4 5 6
*1
0 0 13 4 5 1206 1207
+2 13 0 -39 1 5 6
0 0 13 1 4 5 6
*1
0 0 13 4 5 1201
+2 13 0 -39 1 4 5 6
0 0 13 1 4 5 6
*1
0 0 13 4 5 1121
13 0 -52 1 5 6 1197 1198
0 0 13 1 4 5 6
*2
0 0 13 4 5 1115 1116
13 0 -52 1 5 6 1192 1193 1194
0 0 13 1 4 5 6
*2
0 0 13 4 5 1105 1110 1111
13 0 -52 1 5 6 1188 1189 1190
0 0 13 1 4 5 6
*2
0 0 13 4 5 1100 1105
13 0 -52 1 5 6 1184 1185 1186
0 0 13 1 4 5 6
*2
0 0 13 4 5 1197 1203
13 0 -52 1 5 6 1180 1181 1182
0 0 13 1 4 5 6
*2
0 0 13 4 5 1192 1198
13 0 -52 1 1176 1177 1178 1182 1185
0 0 13 1 1184 1185
*2
0 0 13 1160 1184 1185 1187
-675 -48 177 1 7 8 1381
0 0 13 1 6 7 8 1379 1380
0 0 13 6 7 8 1378 1404K 1460J
+5 13 0 -26 1 7 8 1374
0 0 13 1 6 7 8 1372 1373
0 0 13 1 6 7 8 1371
0 0 13 1 6 7 8
*2
0 0 13 6 7
13 0 -78 1 7 8 1364
0 0 13 1 6 7 8
*4
0 0 13 6 7
13 0 -78 1 7 8 1354 1357
0 0 13 1 6 7 8
*4
0 0 13 6 7
13 0 -78 1 7 8 1347 1350
0 0 13 1 6 7 8
*4
0 0 13 6 7
13 0 -78 1 7 8 1340
0 0 13 1 6 7 8
*4
0 0 13 6 7
13 0 -78 1 7 8
0 0 13 1 6 7 8
*4
0 0 13 6 7
13 0 -78 1 7 8
0 0 13 1 6 7 8
*4
0 0 13 6 7
13 0 -78 1 7 8
0 0 13 1 6 7 8
*4
0 0 13 6 7 1350 1359
13 0 -78 1
0 0 13 1
*3
0 0 13 1 1342
0 0 13 1341 1342 1343
+6 -107 0 20 1 5 6
0 0 13 1 4 5 6
*2
0 0 13 4 5
13 0 -52 1 5 6
0 0 13 1 4 5 6
*2
0 0 13 4 5 37
13 0 -52 1 5 6
0 0 13 1 4 5 6
*2
0 0 13 4 5
13 0 -52 1 5 6
0 0 13 1 4 5 6
*2
0 0 13 4 5
13 0 -52 1 5 6
0 0 13 1 4 5 6
*2
0 0 13 4 5
13 0 -52 1
0 0 13 1 1321 1322
0 0 13 1 1320 1321
0 0 13 1 1319 1320
0 0 13
-109 26 24 1 4
0 0 13 1
0 0 13 1 5
0 0 13 4
13 0 -39 4 5
+3 0 0 39 3 4
13 0 -39 1 4 5
0 0 13 1 3 4 5
*1
0 0 13 3 4
13 0 -39 1 4 5
0 0 13 1 3 4 5
*1
0 0 13 3 4
13 0 -39 1 4 5
0 0 13 1 3 4 5
*1
0 0 13 3 4 27O 29O
13 0 -39 1 5 1334 1349
0 0 13 1 4 5
0 0 13 1 3 4 5
0 0 13 3 4 23O 25O 27O
+2 13 0 -26 1 4 5 1329 1344
0 0 13 1 3 4 5
0 0 13 3 4 21O 23O 25O
+2 13 0 -26 1 4 5 1325 1326 1339
0 0 13 1 3 4 5
0 0 13 3 4 19O 21O 23O
+2 13 0 -26 1 4 5 1322
0 0 13 1 3 4 5
0 0 13 3 4 17O 19O 21O
+2 13 0 -26 1 4 5 1318
0 0 13 1 3 4 5
0 0 13 3 4 15O 17O 19O
+2 13 0 -26 1 1280O 1283O
0 0 13 1 365O 366O
0 0 13 15O 17O 364O 365O
-92 -26 14 1 2
0 0 13 1
13 0 -13 2 3
+2 13 0 0 1 2 3
0 0 13 1 2
13 0 -13 1 2 3
0 0 13 1 2
13 0 -13 1 2 3
0 0 13 1 2
13 0 -13 1 2 3
0 0 13 1 2
13 0 -13 1 2 3
0 0 13 1 2 1473
13 0 -13 1 2 3
0 0 13 1 2 847 1471
13 0 -13 1 351O 352O 808
0 0 13 807 845
-101 48 -155 -155O -148O 1 7 8
0 0 13 6 7
+6 13 0 -13 -162O -155O -148O 1 7 8
0 0 13 6 7
+4 0 0 52 1 7 8
0 0 13 -59O -55O 6 7
13 0 -78 -162O -155O -148O 1 7 8
0 0 13 6 7
+4 0 0 52 1 6 7 1275
0 0 13 -62O -57O 6 1274
13 0 -78 -162O -155O -148O 1 7 8
0 0 13 1 6 7 8
0 0 13 1 6 7 8 1275K
0 0 13 1 6 7 8 1273K
0 0 13 1 6 7 8 1271K
0 0 13 6 7 1268
+2 13 0 -65 -162O -155O -148O 1 7 8
0 0 13 1 6 7 8
*3
0 0 13 6 7 8 1261
+2 13 0 -65 -162O -155O -148O 1 7 8
0 0 13 1 6 7 8
*3
0 0 13 1 6 7 8 1254
0 0 13 -70O -66O 6 7 1253
13 0 -78 -162O -155O 1
0 0 13 1
*4
0 0 13 -73O -69O
-75 -18 106 1 4 5
0 0 13 1 3 4 5 57G
0 0 13 1G 3 4 5 56G 57G
0 0 13 -1O 3O 4O 55 56 57
13 0 -39 1 4 5
0 0 13 1 3 4 5 1583O
0 0 13 -3G 1 3 4
0 0 13 -4G 3
13 0 -39 1 4 5
0 0 13 1 3 4 5
0 0 13 3 4 5
+2 13 0 -26 1 4 5 1408O 1409G
0 0 13 1 3 4 5
*1
0 0 13 3 4
13 0 -39 1 4 5
0 0 13 1 3 4 5
*1
0 0 13 3 4
13 0 -39 1 4 5 1399O
0 0 13 1 3 4 5
*1
0 0 13 3 4
13 0 -39 1 771O
0 0 13 1
*1
0 0 13
-222 0 -14 1 3 4
0 0 13 1 2 3 4
0 0 13 2 3
13 0 -26 1 3 4
0 0 13 1 2 3 1386
0 0 13 2 40 1385
13 0 -26 1 3 4
0 0 13 2 3 1383
+2 13 0 -13 1 3 4
0 0 13 2 3 1380
+2 13 0 -13 1 3 4
0 0 13 2 3 1377
+2 13 0 -13 1 3 4
0 0 13 2 3
+2 13 0 -13 1 3 4
0 0 13 2 3 1375
+2 13 0 -13 1 3 4
0 0 13 2 3 1372
+2 13 0 -13 1 4 1373
0 0 13 3 1368 1369 1372
+3 13 0 0 2 3 4 1365 1369
+2 13 0 -13 -57O -56O 1 1367
0 0 13 -57O 1 1362 1366
0 0 13 1361
+13 -103 0 17 1 1345
0 0 13 1
*9
0 0 13
+13 64 22 -144 1 4 5
0 0 13 1 3 4 5
*1
0 0 13 3 4
13 0 -39 1 4 5 1320O 1321O 1322 1323
0 0 13 1 3 4 5
*1
0 0 13 3 4
13 0 -39 -45O 1 4 5 1316O
0 0 13 1 3 4 5
*1
0 0 13 3 4
13 0 -39 -106O -56O 1
0 0 13 1 1313 1314
0 0 13 1 1312 1313
0 0 13 1311 1312
+9 35 10 -16 1 2 3 4 1436 1437 1454K 1455K
0 0 13 2 3 1435 1436
13 0 -26 1 3 4 1453K 1454K
0 0 13 1 2 3 4 1452K
0 0 13 2 3
13 0 -26 1 3 4 1447 1450K 1451K
0 0 13 1 2 3 4
0 0 13 2 3
13 0 -26 -1370O -1369O 1 1444 1448K
0 0 13 -1370O -1369O 1
0 0 13 -1370O -1369O
305 -78 -300 1 4 5 640 641
0 0 13 1 3 4 5
*1
0 0 13 3 4
13 0 -39 1 4 5 635 636
0 0 13 1 3 4 5
*1
0 0 13 3 4
13 0 -39 1 4 5 631 632
0 0 13 1 3 4 5
*1
0 0 13 3 4
13 0 -39 1 4 5 171 173
0 0 13 1 3 4 5
*1
0 0 13 3 4
13 0 -39 1 4 5 167 169 171
0 0 13 1 3 4 5
*1
0 0 13 3 4
13 0 -39 1 165 167
0 0 13 1 167K 168K
*1
0 0 13
-247 0 66 1 7 8 155 605
0 0 13 1 6 7 8 154 155 604
0 0 13 1 6 7 8 150 153 154 155
0 0 13 1 6 7 8 152 153 154
0 0 13 1 6 7 8 150 152 153 648 649
0 0 13 6 7 152 638 648
+2 13 0 -65 1 7 8
0 0 13 1 6 7 8
*3
0 0 13 6 7 631
+2 13 0 -65
0 0 13 1 6 7 8
*3
0 0 13 6 7
+2 13 0 -65 1 7 8 588
0 0 13 1 6 7 8
*3
0 0 13 6 7
+2 13 0 -65 1 7 8 581 583
0 0 13 1 6 7 8
*3
0 0 13 6 7
+2 13 0 -65 1 7 8 571 574
0 0 13 1 6 7 8
*3
0 0 13 6 7
+2 13 0 -65 1 7 8 564
0 0 13 1 6 7 8
*3
0 0 13 6 7
+2 13 0 -65 1 7 8
0 0 13 1 6 7 8
*3
0 0 13 6 7
+2 13 0 -65 1 8
0 0 13 1 7 8
0 0 13 1 6 7 8
*2
0 0 13 6 7
+3 13 0 -52 1 7 8
0 0 13 1 6 7 8
*2
0 0 13 6 7
+2 13 0 -65 1 7 575
0 0 13 1 6 8 574
0 0 13 1 7 8
0 0 13 1 6 7 8
*1
0 0 13 6 7
+2 13 0 -65 7 568 569
+2 0 0 26 1 7 8 565
0 0 13 1 6 7 8
*1
0 0 13 6 7
+2 13 0 -65 7 8 561 562
+2 0 0 26 1 6 7 8 558
0 0 13 1 6 7 8
*1
0 0 13 6 7
+2 13 0 -65 1 8 555
0 0 13 1 7 8 554
0 0 13 1 6 7 8
*2
0 0 13 6 7
+3 13 0 -52 1 7 8
0 0 13 1 6 7 8
*2
0 0 13 6 7
+3 13 0 -52 1 6 7 8
0 0 13 1 6 7 8
*2
0 0 13 6 7 8
+2 13 0 -65 1 7 8
0 0 13 1 6 7 8
*2
0 0 13 1 6 7
0 0 13 1 6
0 0 13 409M 410M
13 0 -78 1 7 8
0 0 13 1 6 7 8
*2
0 0 13 6 7 403J
+3 13 0 -52 1 7 8
0 0 13 1 6 7 8
*2
0 0 13 6 7 396J
+3 13 0 -52 1
0 0 13 1
0 0 13 1 457
0 0 13 1
0 0 13
+3 -324 0 -31 1 3 4
0 0 13 2 3 4
+2 13 0 -13 1 3 4
0 0 13 1 2 3 4
0 0 13 2 3
13 0 -26 1 3 4 456
0 0 13 1 2 3 4
0 0 13 2 3
13 0 -26 1 3 4 453
0 0 13 1 2 3 4
0 0 13 2 3 497 504
13 0 -26 1 3 4 450 452 453
0 0 13 1 2 3 4
0 0 13 2 3 494 501
13 0 -26 1 449 450
0 0 13 1
0 0 13 436 490 495 498
233 0 -181 1 2 3
0 0 13 1 2
13 0 -13 1 3 491
0 0 13 2 490
+2 13 0 0 488
16 15 21 -168O -167O 1 7 8 494J
0 0 13 -168O -167O 1 6 7 8
*1
0 0 13 -1449O -168O 1 6 7 8
0 0 13 -1450O -1449O 1 4 6 7 8 11 488
0 0 13 -1450O -1449O 1 6 7 8
0 0 13 -1450O -1449O 6 7
13 0 -78 1 7 8 487J
0 0 13 1 6 7 8
*3
0 0 13 1 6 7
0 0 13 6
13 0 -78 -1739K -1738K 1 480J 494
0 0 13 1 478
0 0 13 -1739K -1738K 1 493
0 0 13 1
*1
0 0 13
+2 -187 1 -293 1 9 10
0 0 13 1 8 9 10
*2
0 0 13 1 8 9 10 588
0 0 13 1 8 9 10 587
0 0 13 1 8 9 10
*1
0 0 13 8 9 506 507
13 0 -104 1 9 10
0 0 13 1 8 9 10
*6
0 0 13 8 9 497 498
13 0 -104 1 9 10
0 0 13 1 8 9 10
*6
0 0 13 8 9 488
13 0 -104 1 9 10
0 0 13 1 8 9 10
*6
0 0 13 8 9 479
13 0 -104 1 9 10
0 0 13 1 8 9 10
*6
0 0 13 8 9 470
13 0 -104 1 9 10
0 0 13 1 8 9 10
*6
0 0 13 8 9
13 0 -104 1 9 10
0 0 13 1 8 9 10
*6
0 0 13 8 9 387 389
13 0 -104 1 9 10
0 0 13 1 8 9 10
*6
0 0 13 8 9 377 378 380
13 0 -104 1
0 0 13 1
*6
0 0 13 368 369
+2 54 45 229 -141O -140O -139O 1 5 6 7
0 0 13 -142O -141O -140O -139O 5 6 7
+2 0 0 26 -142O -141O -140O 1 6 7
0 0 13 -142O -141O 5 6 260O
13 0 -65 -1552O -103O -102O -96O 1 6 7
0 0 13 1 5 6 7
*3
0 0 13 5 6 254O 260O
13 0 -65 -109O -108O -102O 1 6 7
0 0 13 1 5 6 7
*2
0 0 13 1 5 6
0 0 13 5 247O 254O
13 0 -65 -1839O -1829O -108O -102O 1 1150 1154
0 0 13 1 1149 1151 1152 1153 1175
0 0 13 1 1148 1150 1151 1152
0 0 13 1 1149
0 0 13 1148
+2 -321 -45 -372 1 9 10
0 0 13 1 8 9 10
*6
0 0 13 8 9
13 0 -104 1 9 10
0 0 13 1 8 9 10
*6
0 0 13 8 9
13 0 -104 1 9 10
0 0 13 1 8 9 10
*6
0 0 13 8 9
13 0 -104 1 9 10
0 0 13 1 8 9 10
*6
0 0 13 8 9 737K 769K
13 0 -104 1 9 10
0 0 13 1 8 9 10
*6
0 0 13 8 9 760J
13 0 -104 1 9 10
0 0 13 1 8 9 10
*6
0 0 13 8 9
13 0 -104 1
0 0 13 1
*2
0 0 13 1 426J
0 0 13 1
*2
0 0 13
518 76 -264 1 8 9 526 534O
0 0 13 1 7 8 9 523O 525
0 0 13 1 7 8 9 522O 523O 524
0 0 13 1 7 8 9 448O 521O 522O
0 0 13 1 7 8 9 447O 520O
0 0 13 1 7 8 9 449O
0 0 13 1 7 8 9 448O 467O
0 0 13 7 8 447O 466O
13 0 -91 1 8 9 526O
0 0 13 1 7 8 9
*5
0 0 13 7 8
13 0 -91 1 8 9 518O 519O
0 0 13 1 7 8 9
*5
0 0 13 7 8
13 0 -91 1 8 9 511O 512O
0 0 13 1 7 8 9
*5
0 0 13 7 8
13 0 -91 1 8 9 503O 504O
0 0 13 1 7 8 9
*5
0 0 13 7 8
13 0 -91 1 8 9 496O
0 0 13 1 7 8 9
*5
0 0 13 7 8
13 0 -91 1 8 9 489O
0 0 13 1 7 8 9
*5
0 0 13 7 8
13 0 -91 1 481O 482O
0 0 13 1
*5
0 0 13
-715 -92 201 1 15 16
0 0 13 1 14 15 16
*6
0 0 13 1 14 15 16 614K
0 0 13 1 14 15 16 615K
0 0 13 1 14 15 16 614K 616K
0 0 13 1 14 15 16 615K 617K
0 0 13 1 14 15 16 616K 618K
0 0 13 14 15 16 610K 617K
+2 13 0 -169 1 15 16
0 0 13 1 14 15 16
*12
0 0 13 14 15 157 158
13 0 -182 1 15 16
0 0 13 1 14 15 16
*12
0 0 13 14 15 142 143 144
13 0 -182 1 15 16
0 0 13 1 14 15 16
*12
0 0 13 14 15 128 129
13 0 -182 1 15 16
0 0 13 1 14 15 16
*12
0 0 13 14 15
13 0 -182 1 15 16
0 0 13 1 14 15 16
*12
0 0 13 14 15
13 0 -182 1
0 0 13 1
*12
0 0 13
-115 15 127 79 115 118
597 117 -360 350 351 352O 353O
-95 -132 130
-96 0 -10 -2410J
-89 4 196 -410O -403O -396O 1J
-3 8 14 -409O -1O 1 4 6 8 9
-13 0 10 -410O 7 8 62O 63O
69 -2 -28 1
-18 0 3 1 2
-10 2 8 -5O 1 5
2 0 14 -6O 1
-11 0 16 1 3
-23 0 24 1 2 55K
-22 0 9 1 6
24 0 -32
53 11 -26 -8O -6O -5O
-8 1 19 -6O -5O -1O 1
-11 -1 17 -7O -6O
-23 8 42 -6O 1 2 3
-37 -1 -8 1 2
49 0 40 -8O 1 23
16 0 -6 21 22
158 13 29 1 5
-20 0 -17 1 3 4
-20 0 -19 2
-34 0 -2 1 4 5
17 0 18 1 2 3 4
21 0 23 1 2
-21 0 19 1 16O 17O
-21 0 -23 1
-17 0 -18 11
9 -13 -57 1 3
11 0 12 1
-22 1 20 1 2 3
-15 0 -11 1 2
-18 -1 14 1 7
11 0 17 1 6
-12 0 11 1 5 6
1 0 20 1 3
25 1 7 1 26 27
16 0 17 18 25 26
-18 10 -44 -2728O -4O -2O
-38 -11 -21 1
-5 0 19
89 0 55 1 14
11 0 24 1 15
-6 0 28 1 14
-4 0 133 1
-59 0 -5 1
-88 0 -9 1
-3 18 -65 1
-2 16 -73 -2772O -2771O -2770O 1
0 0 -19 -2773O -2772O -2771O 1K
0 6 -20 -2776O -2775O -2774O -2773O -1O 1 4
0 1 -31 1 2O 3
-6 -1 -23 -43O -36O 1O 2
-15 -9 -1 -37O -2J
39 9 32 -2774O -2773O -2772O -2771O
114 -40 35 1 6 8
4 0 30 1 5 7
16 0 1 1
-31 0 -1 1 3
-12 0 -1 1
-1 0 -12 1 2
11 0 0 1
-11 1 -14 1
10 -1 0
-99 -10 -116 -49J
-6 -11 -66 -473O -472O -460O -62J
-11 0 5 -473O -63J
59 -6 -60
-288 8 48 1 50O 54 59 60O 823
-9 4 10 1 5 48 53 822
-11 1 -2 1 2 3 46 47 59 821
-4 0 -10 1 2
-10 0 2 1 44
2 0 10 1 42 43 44
12 -1 14 1 41 43 817
0 1 22
-28 -1 -61 -457O -454O -453O -451O -450O 38 40 48 49
29 -13 -48 1 2
-1 0 -13 1
11 0 5 1
13 0 -3
78 1 -13 1 3 4
0 0 -15 1 2 3 7
0 0 -12 2 6
-13 0 26 1 2 3
0 0 -15 1 2
-13 -1 15 1
2 1 -15 1
3 -1 -19 1
11 1 4
152 3 -77 -627O -457O 1 3 4
-12 0 0 1 2 3 4
-13 0 0 -1502O 2 3
25 3 -14 -2538O -459O 1 3 4
-12 0 0 1 2 3 4
-13 0 0 -1518O -1516O 2 3
25 3 -15 -2542O -2541O -462O 1 3 4
-12 0 0 1 2 3 4
-13 0 0 -1521O -1520O 2 3
25 3 -15 -2545O -2544O -466O 1 3 4
-12 0 0 1 2 3 4
-13 0 0 -1525O -1524O 2 3
25 3 -15 -2549O -2547O 1 3 4
-12 0 0 1 2 3 4
-13 0 0 -1529O -1528O 2 3
25 0 -15 -2553O -2552O 1 3 4
-12 0 0 1 2 3 5
-10 0 3 2 3
21 0 -17 1
-12 0 -1 2
-19 0 13 -1536O 1
6 0 -13
-266 -3 305 1 2 3 4
-9 2 -11 1 625
9 0 -8 1 2 3 624
20 -2 21 1 2
2 0 -22 9
21 0 14 774
38 -11 -19 -50J 11J
153 -1 -50 1 2
-5 0 -9 1
10 0 0
-179 9 65 8
-4 -10 -24 7
-31 13 18 1
-9 0 6
320 -15 -215
-261 3 195
4 -2 5 -60J
-19 12 20 -11O
5 -11 -29
272 1 -101
48 29 -38
-26 -11 -31 -494O -487O -480O
178 11 7
3 -1 28 1 6 9 10
23 0 -1 5 8 9
-21 12 69 -2107O 1 5 6
0 0 -12 -2109O -2108O 1 4 5 6
0 0 -13 -2111O -2110O -2109O 1 4 5 6
0 0 -12 -2113O -2112O -2111O 1 4 5
0 -5 -13 -2115O -2114O -2113O 4
17 5 50 1
0 1 -12 1
0 0 -13 1 2K
4 -6 -23 5K
10 8 15 -3O -2O -1O
-190 -29 -46
0 0 13
-42 -15 32
228 43 -16 -5O
-41 -43 -95 1 2
0 0 -13 1
15 0 0 1
0 0 13
17 0 26 1
12 0 0 1
13 0 0
41 0 -56 1 2
-14 0 -11
14 9 35 -2507O -2506O 1
-1 11 30 1
-55 24 1 1
-23 10 -1 1 3
2 0 -13 2 4
51 0 15 -3O
-33 0 -21 -4O 1K 2
18 4 -7 -2505O -2502O -2499O -5O -1O
-31 -4 -20
-17 0 -8 -2542O -2541O -2537O
0 0 14 -2543O -2542O -2541O
0 0 24 -2543O -2542O -2541O
0 0 16 -2538O -2537O -2159O -2150O -2149O
-9 -9 -28 -2546O -2545O -2544O
-323 -29 -47 -1645O -1634O -1623O 1
-19 0 0 -1657O -1646O -1635O
262 0 -5
38 8 -45 -2810O -2809O -2734O 1
1 8 26 -2816O -2737O 1
3 5 19 -2740O -2567O -2562O -2557O -2552O -2547O -3O 1 2
8 0 -2 1 3 8
-1 0 6 -2564O -2559O -2554O -2549O 1
18 0 0 -2560O -2555O -2550O 6
-17 7 -28 1 5 6
0 6 -18 1 5 6
0 7 -23 1 4 5 6
*1
0 0 -23 4 5 6 7
19 -19 87 1
1 5 -19 1
1 8 -24 1 4
1 6 -22 1 3
2 0 -25 1 2
-24 0 -18 1
33 0 45 1
1 0 21 -6O -5O -4O 1
0 0 29 -7O -6O 1J
0 7 10 -17O -15O -14O -13O -8O -7O -1O 1
0 -4 11 -18O -16O -15O -14O 1 2
5 -4 17 1 2
-6 -3 10 -2574O -2568O -18O -12O
12 6 4 1 8 9
13 0 0 1 6 7 8
14 0 0 1 4 5 6
14 0 0 1 2 3 4
14 0 0 1 2
0 14 14 1 7 8
-14 -1 0 1 5 6 7
-14 0 0 1 3 4 5
-14 0 0 1 2 3
-13 0 0 1
13 9 13 1 6 7
14 0 0 1 4 5 6
14 0 0 1 2 3 4
14 0 0 1 2
0 0 23 1 2 7 8
-14 0 0 1 5 6 7
-14 0 0 1 3 4 5
-14 0 0 1 2 3
-13 -9 12 1 2 8
13 0 0 1 6 7
14 0 0 1 3 4 5 6
14 0 0 1 2 3 4
14 0 0 1 2
0 -13 14 1
-14 0 0 1
*1
-14 0 0
-24 -50 -81 -2597O -2596O 1
1 0 -12 1
2 0 -12 1J
4 9 -1 -2O -1O 1 2
8 0 1 1 2 3
0 0 12 1 2
13 0 0 1
0 0 -12
15 8 12 -2O -1O 1 2 3
0 0 -12 -3O -2O 1 2
20 0 12 1
0 0 -12
-438 -17 -17
18 13 -43 -579O -578O -577O 1 6 7
-9 0 0 1 4 5 6 8O 9O
-7 0 0 1 2 3 4 6O 7O
-8 0 0 -423O -422O -421O 1 2 5O
1 0 -11 -424O -423O 1
7 0 0 2
7 0 0 1
9 0 0 -586O -585O
-23 -5 21 -2829O -2824O -426O -425O -6J -5J 1
11 -2 -1 -8J -7J 1 2O
6 -1 1 1O
-1 -5 9 -2J -1J
276 0 54
-56 2 -114
-38 -3 112 4
-7 0 4 1 2
4 0 10 -2690O -2685O 1
-14 0 -6
20 0 5 -2697O -2692O -2687O -2682O
-35 0 -2 1
-6 0 -6
253 47 -125 1 26 27
0 22 21 1W
0 0 5 1D
0 -82 0 1
119 0 9
-237 61 -121
0 -1 90 -2927O -2922O -2921O -2916O -2915O -2910O -2909O -2903O 1
-18 0 0 -2934O -2929O -2928O -2923O -2922O -2917O -2916O -2910O
75 0 -86 1
11 0 0 1
13 0 0 1
*3
13 0 0 1 4
13 0 0 1 3 4
13 0 0 1 2 3 4
13 0 0 -448M -447M 2 3
-28 0 12 1 3 28
16 0 0 1 28
16 0 0 17 19
-46 0 9 1
0 0 13 1
*3
0 0 9 8
-24 0 0 1 6
0 0 10 1 5
7 0 0
23 0 27 1 4
-19 0 0 1
-22 0 -1 1
0 0 -17
41 0 -9
-9 16 17 -1O
-23 0 0 -1206O -8O
72 -16 -81 1 2 3
0 0 14 1 2
17 0 -14 1 2
0 0 14 1
15 0 6 1 2 3 4
0 0 22 1
21 0 13 1
23 0 -3 1
13 4 -7
-121 4 -39 -25O -24O -23O 1 2 3
16 0 0 -30O -27O 1 2
0 5 16 -31O -28O 1 2 3
-16 0 0 -27O -26O -25O 1 2
0 5 14 -27O -26O 1 2 3
16 0 0 1 2 10J
0 5 15 1 2 3 8J
-16 0 0 -29O -28O 1 2
0 5 15 -29O -28O 1 2 3
16 0 0 1 2
0 5 15 1 2 3
-16 0 0 1 2
0 4 17 1 8 9 12 13 14
16 0 0 7 8
10 -12 -48 -8O 1 2
0 0 -14 -10O 1 4
13 1 6 1 2 3
15 -1 8 1
-1 1 -14 -26O -24O 1
-14 -1 -8 -28O -27O -25O
-23 12 80 1 2 3
-16 0 0 1 2 3 4 5
0 0 13 1 3 4
16 0 0
-39 0 -20 1 12K
0 0 11 1 10J 11J
0 0 12 1 3 4 9J
-12 0 2 1 2 3 4 8J 11J
-12 0 0 -147J 2 3 10J
22 0 12 1 3
-10 0 0 1 2 3 4
-12 0 0 -151J -150J 2 3
21 0 14 1
-9 0 0 1
-12 0 0 -160J -154J -153J -143J
12 6 -36 -10O -9O -8O 1 2 3 4
0 1 -20 -46O -12O -11O 1 2 3
-11 0 0 -47O 2
1 -1 19 -11O -10O 1
-1 1 -10
50 23 25 -19O -15O -14O
0 2 27 -146J -145J -144J 2O
-18 -13 -19 -30O -17O -16O -12O -2O 1
0 0 27 -149J -148J -147J
33 -53 -223 -523M -522M -521M -520M 1
0 3 -15 -523M -522M 1O
36 21 -16 -1M 1
5 -8 -25 1J
2 3 -10 -1O 1 6
2 0 -19 1 5
18 0 -2 1 4 5
19 0 -2 1 3 4 5
19 0 -2 1 3 4
17 0 -1 3 4 6M
-53 0 17 -534J -526J -518J -8O -7O 1
19 0 0 -519J -511J -503J 1
23 0 0 -512J -504J -496J 1
42 0 6 -489J -481J 1
9 0 13 -482J
-44 13 -48 -6O 1 4
-22 0 2 -9O -8O 1 3
-21 0 2 -11O -10O 1 2 3
-13 0 1 -13O -12O 1 2
15 0 -19 1
-18 0 -21 3M
20 16 7 -2O 1
-15 -1 -15 1
-5 -1 -9 -3O 1
17 1 -18 1
16 1 -16 1
15 0 -15 1
16 0 -16 1J
7 6 -8 -1O 1J
6 7 5 -1O 1 5 9
1 0 27 4 8 9
-60 0 47 -14O -13O -10O 1 4 5
15 0 -19 -9O -8O -7O 1 4
15 0 -19 -9O -8O -7O 1
15 0 -19 -9O -8O -7O
-30 0 68 -19O -18O -17O 1 2 6 7
6 1 -10 1 5
8 -1 19 -21O -20O 3 4 6 7
54 0 -92
-28 0 50 2
-12 3 53 -29O -28O -24O 3 4 9 11O
-1 -3 -35 1
3 0 6 1J
13 7 12 -7O -1O 1 2 3 6
1 0 7 -8O 1 2 7O
33 1 -32 1 2 4 5
10 0 21 2 3
-8 0 -41 1 2 3
27 0 49 1
31 4 -47
-19 -4 -21
-71 -8 89 -40O -39O -11J -7J 1
11 0 6 -41O -40O 1
39 0 13 1
48 0 -24 1
47 0 -24 1O
4 -7 -8 -1J 1O
-4 -11 -8 -1J 1O
-9 -8 -12 -1J 1
-1 0 -10 1 2
18 0 -10 1
-14 0 -10
-907 -38 317 61 144 147
-92 0 -42 1 4J
-6 0 11 3J 7J
-45 2 -7 5J
25 0 12 5J
17 11 -19 -1545J -4O -3O 1 4
-6 0 0 -1547J 1 3
-13 0 0 -1573O -1550J 1 2
-13 0 0 -1553J -5O 1
21 0 8 -1568O -7O -5O
9 9 -104 1 2 3
-11 0 0 1 2 3
11 0 -13 1 2 3 4
-11 0 0 1 2
-10 1 -6 4J 5J
11 0 -8 1 3J
2 0 -13 1J
-8 7 -1 -1O 1 2 3
-1 0 12 -4O -3O 1 2
-7 0 -1 -5O 1 2J
-2 0 -9 1J
-8 7 12 -2O -1O 1
5 0 27 -11O -9O 1J
4 7 10 -1O 1
26 0 0 -1557O -1556O
212 -23 -28 1
53 23 0 1
25 8 0 1 3
-1 0 38 1 2
0 0 17 1
22 0 3 1
8 0 19 2 12
0 0 52 1 2 11 12K 18
8 0 9 1 2 7 10 17
-24 1 5 6 14 15 16
120 29 -2 1 3 4 5
67 28 2 1 2
15 1 10 -3133O -3127O -3121O -3038O 1
-54 -16 0 -3075O -3066O -3057O -3048O 1
-28 -13 0 1 2
-51 -23 0 -765O -756O -747O -738O 10
51 23 11 1D
0 -60 0
-105 30 -65 2K
-9 9 22 -12O 1 2
0 0 -19 -2O 1
-8 1 8 1
-13 -1 0 -2578O -2577O -2566O -2565O
5 -8 33 -2578J -2577J -2576J -2575J 1 2
0 0 10 -3043J -799J -791J -790J -651J -640J -639J 1
10 0 0 -800J -792J -791J
-351 -53 63 1
0 0 14
89 2 -72 1
5 0 11 1
2 0 110 -1338O -1331O 1 2
0 0 18 -1360O -1359O -1345O -1337O -1332O -1331O 1 2O
-20 0 -3 1O
-36 -5 11 10J
87 5 -151 1 2 3 6
-24 0 1 2 5
34 0 4 83 86
-11 -14 39 1
0 -18 47 1 4
0 -16 56 2 3
-22 34 -103 1
0 -18 47 1
0 -16 56
-95 22 34 3O 6 8 20O 21O 22O 23O 27O
53 -22 0 1 2K 26K
0 0 -14 1K 24K
-27 5 6 -3M -2O -1O 17J 23 24
-1 -2 51 1K 3M
0 2 -14 -1O 1M 22 78
-15 16 -9 -5O -4O -1O 1O 2 5 21O
-1 -4 26 -3O -2O -1K 4K 6
-24 4 -25 1K 3 6O
-12 6 -2 -1O 1 3 91 92
-2 13 -18 -10O -7O -4O 90
25 -19 31 -4O 2O 3O
-28 7 0 -1O 3O 87 88
31 -11 17 -2K 1 3O 6O
-16 0 -2 -6K -3K 1 3O 5O
-21 0 4 -3K 2O 3O
37 -7 10 -3K 1 3
-18 0 -4 -3K 2
-27 0 4 -3K
35 0 -7 -6K -5K
27 0 -70 -20M -17O 1K 5 6O
-10 7 -4 -21K -1O 1 4O 7O
-11 0 -5 -22K 1 6O 7O
-14 0 0 -23K 1 7O
-19 0 -3
57 -7 2 -4K 1O 3
12 -4 5 -1405O -24O -6K -1K 1
7 0 36 -1404O -26O 56
-31 4 -47 -7K -6K
-20 0 2 -7K 1
-10 0 0 -7K
205 -12 78 -613O -600O -599O 1 2O 20
0 0 15 -614O -613O -599O -598O 1 2 3
-15 0 0 1 2 9
15 0 15 -616O -615O -614O -601O -600O -599O 1 2 3
-15 0 0 1 2 7 8
15 0 15 -617O -616O -615O -602O -601O -600O 1 2 3
-15 0 0 1 2 5 6 7
15 0 15 -618O -617O -616O -603O -602O -601O 1 2 3
-15 0 0 1 2 4 5
15 0 15 -618O -617O -603O -602O -601O 1 5 6
-15 0 0 3 4 9
-7 0 -45 1
0 0 15 1
0 0 17
17 0 26 1 2K 5
6 0 -2 1K 3K
-6 9 17 -2O -1O 1 2 3O
19 0 8 -909O -906O -609O -453O -452O 1
-2 0 -17 -611O -610O -453O -3O
-31 -7 -8 -3K
19 10 -111 1
0 20 -46 -1374O -624O 1O 4 19
25 -16 -11 -640O -625O -610O 1 12 17 34 35
32 0 0 -611O -596O -581O 1O 16 34
12 -5 -14 -737O -1J 32
-75 22 7 1 15 16
-6 0 -12 1 15
-18 0 -6 1 15 16 17 34
-19 0 0 1 14 15 16 33
0 18 -16 1 2 18J
-3 -1 -31 -67O -65O -62O 1 15 18
7 0 0 14 15J 16J 17
28 6 -5 1 14 15
12 0 0 1J
17 -19 -1 1 4O 5O 23
23 0 0 -771O -770O -769O -768O 22 23
-32 -10 -51 1
0 0 29 1
0 0 26 -4J 1
1 0 20 -5J
-8 6 58 -18O 1 2 3
-9 0 -7 1 2
-11 0 -1 1
-11 0 7 -1410O -1403O -1396O 1
-13 0 0 -1418O -1411O -1404O
5 17 -93 1J
8 6 17 -15O -1O 1
13 0 18 -18O -16O
-32 -6 -48 -84O -81O
-22 -24 297 1 2
18 0 0 13
-18 22 -18
-58 -38 -125 -1460O
44 45 94 -1271O 1
0 0 -9 -1273O 1
0 0 -9 -1275O
169 -45 -151 -769O -760O 1
-45 7 -3
2 33 -104 -795O
-91 -17 99 1
11 0 -1 1
3 1 8
-36 -6 204 1 2
9 0 3
-19 0 0
-117 1 -134 -88O 5
-4 0 0
-12 0 0 1
0 0 5 1
6 0 3
9 0 1
-3 69 -205 -167O 1 8 9
15 0 0 -1737O -168O -167O 1 7 8 9
15 0 0 -1738O -1731O -169O -168O 1 7 8 9
15 0 0 -1739O -1732O -1730O -1729O -169O 1 7 8 9
15 0 0 -1731O -1730O -172O -170O 1 7 8 9
15 0 0 -2909O -2896O -2895O -2894O -173O 7 8 9
+3 -75 0 15 1 8 9
15 0 0 1 7 8 9
*4
15 0 0 -2917O -2905O -2904O -2903O -2892O 7 8 9
+2 -90 0 15 1 8 9
15 0 0 1 7 8 9
*5
15 0 0 -2913O -2901O -2888O -2876O 7 8
-105 0 15 1 8 9
15 0 0 1 7 8 9
*5
15 0 0 -2908O -2896O -2884O -138O -136O -135O 7 8
-105 0 15 1 8 9
15 0 0 1 7 8 9
*5
15 0 0 -2916O -2904O -2892O -146O -145O -143O 7 8
-105 0 15 1 8 9
15 0 0 1 7 8 9
*5
15 0 0 -2912O -2900O -153O 7 8
-105 0 15 1 8 32
15 0 0 1 7 9 31 32
15 0 0 1 8 9 31
15 0 0 1 7 8 9
*3
15 0 0 -161O 7 8
-105 0 15 8 9 24 25
+2 30 0 0 1 7 8 9 23
15 0 0 1 7 8 9
*3
15 0 0 -1509O -177O -169O 7 8
-105 0 15 1 8 9 16
15 0 0 1 7 8 9 15
15 0 0 1 7 8 9
*3
15 0 0 1 7 8
15 0 0 -1517O -185O -172O 7
-105 0 15 1
15 0 0 1
*2
15 0 0 -1542O -1535O 1
15 0 0 -1543O -1537O -1536O -189O 1
15 0 0 -1537O -1524O -192O -190O
+2 -82 0 -24 2
12 0 -12 1
-6 0 5
473 60 -121 -218D
-33 0 -91 1 2 19
-22 1 -10 18 19
35 -1 0 17
-47 8 -21 -230O -229O -228O -226O 1 4
22 0 0 1 2 3 4 16O
27 0 0 1 2 17O
0 0 -14 -2465O -2464O -2463O 1 2 15O
-32 0 -3 1 2J
23 0 -11 13O
-28 10 -3 -6O -5O -4O -2O 1J
1 12 -9 -1O 1
-92 26 0 1X
-210 -98 0 -2984O -2972O -2960O -2948O -2936O -1905O -1902O 1
0 -2 -15 1E
0 0 -27 -1H 1
0 0 -9 1E
0 0 -37 -1H 1
0 0 -11 1E
0 0 -31 -1F
320 44 192 1
-5 0 -10 -16J
35 3 -34 -2492O -15J 1
0 0 24 -2480O -2479O -17J
132 3 -11 -2404O 1 2O 4O 7O 8O
-17 0 -13 -2417O -2416O
76 -20 33 4 5 6 7 8
-69 8 20 -2404J 1 2
0 0 -8 -2406J
12 -1 5 1O
9 -9 -3 -1J 1 2 3
10 0 31 -1649O -1644O -1639O 1 3
37 0 -8 -1621O -428O 1 2
25 0 -34 -1694O -1692O -1691O -428O 1
-78 0 34
-98 69 -246 1J 2 4 27 28
-5 3 -10 -1O 1O 2
-21 -3 9 1J 25 26
-2 3 -9 -3O -1O
73 -3 -6 1
46 0 -31 -2234J 1N
12 2 5 -1N 1
11 0 6 1N
10 10 15 -1N 1
9 0 7 1N
5 7 24 -1N 1
0 0 11 1N
-1 8 19 -1N 1
-1 0 14 1N
-1 7 14 -1N 1
-5 0 11 1N
-7 10 11 -1N 1
-9 0 9 1N
-9 6 14 -1N 1
-10 0 6 1N
-13 6 12 -1N 1
-12 0 -1 1N
-29 25 -6 -1N 1
-56 -6 -14 1 3O
-52 6 15 1
1 3 13 -2O
51 -9 -55 1O
1 -105 -5 1
-14 -7 30 1K
-10 3 -1 -1O 1
-57 0 -2 1O 2O 3O
-40 -12 -20 1 2
-6 0 27 1
32 0 -9 -3J
93 53 -207 -2367O -2366O -2354O -2343O -2332O -2321O -2312O -2311O
-527 -184 922
194 -35 -67 1K
-24 16 6 -1408K -1O
-89 17 63 -1409O -1320C
-21 0 -5 -1321C
54 22 51 1 134K 135K
-1 0 -12 133K 134K
-25 -22 -59
86 45 84 -2659O -2658O -2657O -2656O -1300O -1297O 1 5 6
0 0 10 -2658O -2657O -2656O 1 4 5 6
0 0 10 -2658O -2657O 1 4 5 6
0 0 10 -2659O -2658O -2657O 1 4 5 6
0 0 10 -2659O -2658O 4 5 6
-8 0 -40 -1307O -1305O -1304O -1302O -1301O 1 6 7
0 0 10 1 5 6 7
*3
0 0 10 5 6 57
-8 0 -50 -1313O -1310O -1307O 1 6 7
0 0 10 1 5 6 7
*3
0 0 10 5 6 51
-8 0 -50 -1322O -1319O -1317O -1316O 1 6 7
0 0 10 1 5 6 7
*3
0 0 10 5 6 45
-8 0 -50 -1325O -1323O 1 6 7 108O
0 0 10 1 5 6 7
*3
0 0 10 5 6 39
-8 0 -50 -1334O -1331O 1 6 7
0 0 10 1 5 6 7
*2
0 0 10 1 5 6
0 0 10 5 10 33 88K
-8 0 -50 -1340O 1 5 6 96O
0 0 10 1 4 5 6
*2
0 0 10 4 5
-8 0 -40 -1356O 1 5 6 91O
0 0 10 1 4 5 6
*1
0 0 10 1 4 5
0 0 10 4 8 12 69K 75K
-8 0 -40 -1360O 1 4 5
0 0 10 1 3 4 5 85O
0 0 10 1 3 4 5
0 0 10 3 4
-8 0 -30 -1368O -1364O 1 4 5
0 0 10 1 3 4 5
*1
0 0 10 3 4
-8 0 -30 -1372O -1368O 1 4 5
0 0 10 1 3 4 5
0 0 10 1 3 4
0 0 10 3 6 43K
-8 0 -30 -1380O -1376O -1372O 1 3 4
0 0 10 1 2 3 4
0 0 10 2 3
-8 0 -20 -1387O -1383O -1379O 1 3 4
0 0 10 1 2 3
0 0 10 2 4 28K
-8 0 -20 -1390O -1386O -1382O 1 2 3
0 0 10 1 2
-8 0 -10 -1392O -1388O 1
0 0 10
88 0 47
-89 14 76 -2143K 1 12 13
0 0 -10 -2145K -2144K 1 11 12 13
0 0 -10 -2146K 1 11 12 13
0 0 -10 -2148K -2147K 1 11 12 13
0 0 -10 -2150K -2149K 1 11 12 13
0 0 -10 -2152K -2151K -2150K 1 11 12 13
0 0 -10 -2154K -2153K -2152K -2151K 1 11 12 13
0 0 -10 -2155K -2154K -2153K 1 11 12 13
0 0 -10 -2157K -2156K -2155K 1 11 12 13
0 0 -10 -2159K -2158K -2157K 1 11 12 13
0 0 -10 -2161K -2160K -2159K -2158K 1 11 12
0 0 -10 -18O -15O -13O 11
10 0 110 1 11
0 0 -10 1 10 11
0 0 -10 1 9 10 11
0 0 -10 1 9 10
0 0 -10 1 9 11
0 0 -10 1 10 11
0 0 -10 1 9 10 11
*2
0 0 -10 1 9 10 38
0 0 -10 -28O 37
10 0 90 1 9
0 0 -10 1 8 9
0 0 -10 7 8
+2 0 0 -20 1 8 9
0 0 -10 1 7 8 9
*2
0 0 -10 -43O 7 8 28
10 0 70 1 8
0 0 -10 7
+2 0 0 -20 1 7 8
0 0 -10 1 6 7 8
*2
0 0 -10 6 7 20
10 0 60 7
+2 0 0 -20 1 5 6 7
0 0 -10 1 5 6 7
*1
0 0 -10 -69O 1 5 6
0 0 -10 -71O -67O -66O -63O
10 0 50 1 5
0 0 -10 1 4 5
0 0 -10 1 3 4 5
*1
0 0 -10 -75O 3 4
10 0 30 1 4
0 0 -10 1 3 4
0 0 -10 -88O 1 3
0 0 -10 -96O -95O -90O -85O -80O
10 0 20 1 2
0 0 -10 1
10 0 0 -116O -111O -110O -105O -99O -93O
-60 0 -30 -77O -76O -73O -72O -69O -68O -66O -65O -63O
229 -37 5 1 2
46 0 -10 1
-40 1 34
-190 8 -74 -134O -133O -96K -91K -85K 1
0 0 -10 -135O -134O 17K
-115 61 -38
-60 -19 51 1
9 0 0 1
*9
9 0 0
240 -106 -92
-111 65 45 -2814O -2807O -1559O -1555O -1551O -1547O -777O 1
30 -3 1 -2815O -2808O -2801O -1555O -1551O -781O -778O
-85 9 20 -1454O -17O 1 3 4 5
18 1 -5 -1455O -1453O -1452O -1450O 1 2 3 4
18 0 -8 -1454O -1451O -1448O -4O 1 3
-1 -1 -17 -1568O -1564O -1560O -1556O 1
-15 0 5 -1565O -1564O -1561O 1
-21 -1 9 1O
-7 -6 -10 -1572O -1528O -1K 1
-9 0 -15 1
-6 0 -21 -1579O -1578O -1575O 1K
-5 11 -13 -1580O -1579O -1535O -1534O -163O -1O 1K 2
-12 9 -12 -1645O -1585O -1536O -1535O -1532O -1529O -1O 2O
16 -10 -1 -1646O 1
0 -1 -40 -1688O -1684O -1680O -1679O
41 -44 42 -1583K
-105 76 -3 -5O -4O
589 -57 -66 1 2 4 5 6 26
11 0 -11 2 3
-28 0 26 3 4 24
38 0 -37 -2972O -2962O -2952O -2942O -2932O 1
-31 0 0 -2993O -2983O -2973O -2963O -2953O -1255O
6 0 52 1 2 3 4 5 21
19 0 -14 1 2 3 4 20
-17 0 38 1 2 3
44 1 -26 1 2
2 -1 20 1 3K
-18 0 16 1K
8 6 8 -1O 1 2 3
17 0 -15 -3O 1 2
10 0 13 1 2K
-15 0 13 2K
20 6 -7 -2O 1 2 3
-14 0 13 -2O 1 2
21 0 21 1 3K
12 0 -10 1K
5 7 6 -1O 1 2 3
-12 0 10 -3O 1 2
27 0 10 1 2K
-8 0 7 2K
14 5 0 -2O 1 2
-8 0 6 -2O 1
18 2 15 1O
-94 -26 -108
118 25186 -1042 1
8 2 -8 1 6
-7 2 -7 1 2 5
-6 2 5 1 4
-8 -2 -5 1 3
-7 -2 7 1 2
8 -2 9
7 32 -123 1K 2 4
0 9 -7 -1O 2 4 7
-13 -7 -2 1K 5
5 7 -2 -1O 5
22 -7 2 1K 2
-5 7 -2 -1O 3
6 -2 -18 2
-28 0 0 1
13 2 0
]=]
-- Shortcut links from Atlas 1.2: launch node IDs, landing node, toy or destination name.
local ATLAS_SHORTCUTS = [=[
2725 382 BluePortal
2726 1916 RedPortal
2798,2799,2800,2801 70 Bamboo Field
2798,2799,2800,2801 326 Blue Flower Field
2798,2799,2800,2801 361 Blue HQ
2798,2799,2800,2801 411 Badge Guild
2798,2799,2800,2801 438 Pine Tree Forest
2798,2799,2800,2801 570 Pumpkin Patch
2798,2799,2800,2801 577 Cactus Field
2798,2799,2800,2801 685 Clover Field
2798,2799,2800,2801 777 Brown Bear
2798,2799,2800,2801 973 Mountain Top Field
2798,2799,2800,2801 1617 Honey Bee
2798,2799,2800,2801 1737 Pineapple Patch
2798,2799,2800,2801 1792 Treat Dispenser
2798,2799,2800,2801 1876 Rose Field
2798,2799,2800,2801 2426 Spider Field
2798,2799,2800,2801 2489 Star Hall
2798,2799,2800,2801 2524 Strawberry Field
2798,2799,2800,2801 2584 Stump Field
2798,2799,2800,2801 2743 20BeeGate
2798,2799,2800,2801 3176 Polar Bear
2798,2799,2800,2801 3367 Mythic Meteor Shower
2861 1782 Slingshot
3075 2252 YellowCannon
3288 714 BlueCannon
]=]

function App:OwnsClient()
	return self.Alive and Environment.BubbleHop == self and game.JobId == self.Job
end

function App:IsRunning(generation)
	return self:OwnsClient() and self.Running and self.Generation == generation
end

function App:Notify(text)
	if self.Config and not self.Config.popups then
		return
	end
	pcall(Services.StarterGui.SetCore, Services.StarterGui, "SendNotification", {
		Title = "BubbleHop",
		Text = tostring(text):sub(1, 180),
		Duration = 5,
	})
end

local function safeDiagnostic(value, ...)
	local text = tostring(value)
	if #text > 16384 then
		return "Diagnostic message exceeded 16 KB"
	end
	for index = 1, select("#", ...) do
		local secret = select(index, ...)
		if type(secret) == "string" and secret ~= "" and text:find(secret, 1, true) then
			if #secret < 5 then
				return "Diagnostic contains a private setting"
			end
			local pattern = secret:gsub("(%W)", "%%%1")
			text = text:gsub(pattern, "[redacted]")
		end
	end
	text = text:gsub([[https://[%w%.]+/api/webhooks/[^%s"']+]], "[redacted webhook]")
	text = text:gsub("([?&]code=)[%w_%-]+", "%1[redacted]")
	return text
end

function App:DiagnosticText(value)
	local config = self.Config or {}
	return safeDiagnostic(value, CLIENT_KEY, self.PersonalRoom, self.Backend and self.Backend.Code, config.hook, config.room)
end

function App:Log(text)
	text = self:DiagnosticText(text):sub(1, 1000)
	table.insert(self.Logs, 1, os.date("%H:%M:%S") .. "  " .. text)
	if #self.Logs > 80 then
		table.remove(self.Logs)
	end
	if self.LogLabel then
		self.LogLabel.Text = table.concat(self.Logs, "\n")
	end
	-- The optional live log window reads the same scrubbed in-memory log buffer.
	if self.UI and self.UI.RefreshLogMonitor then
		pcall(self.UI.RefreshLogMonitor, self.UI)
	end
end

function App:SetStatus(text)
	if text ~= self.Status then
		self.Status = text
		self:Log(text)
	end
	if self.StatusLabel then
		self.StatusLabel.Text = text
	end
end

function App:Read(path, fallback, raw)
	if not (isfile and readfile) then
		return fallback
	end
	local ok, value = pcall(function()
		if not isfile(path) then
			return fallback
		end
		local text = readfile(path)
		return raw and text or Http:JSONDecode(text)
	end)
	return ok and value or fallback
end

function App:Write(path, value, raw)
	if not writefile then
		return false
	end
	local ok = pcall(function()
		if isfolder and makefolder and not isfolder(self.Folder) then
			makefolder(self.Folder)
		end
		writefile(path, raw and tostring(value) or Http:JSONEncode(value))
	end)
	if not ok then
		self:Log("Could not save a local BubbleHop file")
	end
	return ok
end

function App:NewSession()
	return {
		id = Http:GenerateGUID(false),
		kills = 0,
		gifted = 0,
		stingers = 0,
		sprouts = 0,
		tokens = 0,
		windy = 0,
		windyFound = 0,
		wtokens = 0,
		mondo = 0,
		mtokens = 0,
		start = os.time(),
		loot = {},
		mt = {},
		srar = {},
		boss = {},
		planters = 0,
	}
end

function App:EnsureSession()
	local now = os.time()
	local last = tonumber(self.Stats.sessionLastActive) or tonumber(self.Stats.last) or now
	if not self.Running and now - last >= 3600 then
		self.Stats.s = self:NewSession()
		self.Stats.hourly = { at = now, sid = self.Stats.s.id }
		last = now
	end
	self.Stats.sessionLastActive = math.min(now, last)
end

function App:Load()
	local saved = self:Read(self.Prefix .. ".json", nil)
	if type(saved) ~= "table" then
		saved = self:Read("BubbleHop/" .. Player.UserId .. ".json", {})
	end
	local hasSavedConfig = type(saved) == "table" and type(saved.cfg) == "table"
	self.Stats = Logic.merge({
		ttime = 0,
		last = os.time(),
		on = false,
		ts = 0,
		tkills = 0,
		tgifted = 0,
		tstingers = 0,
		oilLastUsed = 0,
		tsprouts = 0,
		twindy = 0,
		tmondo = 0,
		tplanters = 0,
		mt = {},
		tboss = {},
		s = self:NewSession(),
		cfg = {},
	}, saved)
	self:EnsureSession()
	Logic.migratePriorityScale(self.Stats.cfg)
	self.Stats.tgifted = math.max(Logic.number(self.Stats.tgifted, 0, 0), Logic.number(self.Stats.s.gifted, 0, 0))
	self.Config = Logic.merge(Defaults, self.Stats.cfg)
	if not self.Stats.backendVersion then
		self.Config.dashboard = true
		self.Stats.backendVersion = 1
	end
	if type(self.Stats.s.id) ~= "string" or #self.Stats.s.id < 8 then
		self.Stats.s.id = Http:GenerateGUID(false)
	end
	local queued = self:Read(self.Prefix .. ".events.json", {})
	self.Dashboard.events = type(queued) == "table" and queued or {}
	while #self.Dashboard.events > 50 do
		table.remove(self.Dashboard.events, 1)
	end
	local savedPlanters = type(self.Stats.cfg.pl) == "table" and self.Stats.cfg.pl or {}
	-- Older builds stored the Auto Planters switch in the wrong group.
	if type(savedPlanters.planters) == "boolean" then
		self.Config.planters = savedPlanters.planters
	end
	if savedPlanters.allowed == nil then
		for name, selected in pairs(savedPlanters) do
			if type(name) == "string" and name:find("Planter", 1, true) and type(selected) == "boolean" then
				self.Config.pl.allowed[name] = selected and true or nil
			end
		end
	end
	if savedPlanters.harvestat == nil and savedPlanters.harvest ~= nil then
		self.Config.pl.harvestat = Logic.number(savedPlanters.harvest, 100, 1, 100)
		self.Config.pl.harvestpct, self.Config.pl.harvesttime = true, false
	end
	self.Config.pl.harvest = nil
	if not hasSavedConfig then
		for key in pairs(Defaults) do
			if Environment[key] ~= nil then
				self.Config[key] = Environment[key]
			end
		end
	end
	for key, default in pairs(Defaults) do
		local value = self.Config[key]
		if type(default) ~= "table" and type(default) ~= "number" and type(value) ~= type(default) then
			self.Config[key] = default
		end
		if type(default) == "table" and type(value) ~= "table" then
			self.Config[key] = table.clone(default)
		end
	end
	for key, range in pairs(Ranges) do
		self.Config[key] = Logic.number(self.Config[key], Defaults[key], range[1], range[2])
	end
	for key, values in pairs(Choices) do
		if key == "mode" and self.Config.mode == "mondo" then
			self.Config.mode, self.Config.mondo = Defaults.mode, true
		end
		if not table.find(values, self.Config[key]) then
			self.Config[key] = Defaults[key]
		end
	end
	Logic.migrateModes(self.Config, hasSavedConfig and self.Stats.cfg or Environment)
	Logic.migrateConfig(self.Config, hasSavedConfig and self.Stats.cfg or Environment)
	Logic.cleanConfig(self.Config)
	self:NormalizePlanters()
	self.Config.alt, self.Config.altquick, self.Config.followmain = nil, nil, nil
	self.SeenServers = self:Read(self.Prefix .. ".seen.json", {})
	if type(self.SeenServers) ~= "table" then
		self.SeenServers = {}
	end
	self.RepeatArrival = Logic.repeatArrival(self.SeenServers, self.Job, self.Stats.matchmade, os.time(), Logic.REPEAT_WINDOW)
	self.Stats.matchmade = nil
	self.SeenServers[self.Job] = os.time()
	self.RoomOverride = self:SavedRoomOverride()
	self.Config.room = self.RoomOverride or self:PersonalRoomKey()
	self.ActiveClock = os.clock()
	self.Stats.on = false
end

function App:Save()
	local now = os.clock()
	if self.Running then
		self.Stats.sessionLastActive = os.time()
		local elapsed = math.max(0, now - self.ActiveClock)
		self.Stats.ttime += elapsed
		local modeTimes = self.Stats.s.mt
		local mode = self.ActiveMode or self.Config.mode
		modeTimes[mode] = Logic.number(modeTimes[mode], 0, 0) + elapsed
		self.Stats.mt[mode] = Logic.number(self.Stats.mt[mode], 0, 0) + elapsed
	end
	self.ActiveClock = now
	self.Stats.last, self.Stats.on, self.Stats.cfg = os.time(), self.Running, self.Config
	self.LastSave = now
	local saved = self:Write(self.Prefix .. ".json", self.Stats)
	self.ConfigSaved, self.ConfigDirty = saved, not saved
	self:Write(self.Prefix .. ".run", self.Running and os.time() or 0, true)
	self:Write(self.Prefix .. ".seen.json", self.SeenServers)
	return saved
end

function App:QueueSave()
	self.ConfigDirty = true
	if self.SaveQueued then
		return
	end
	self.SaveQueued = true
	task.delay(0.25, function()
		self.SaveQueued = false
		if self.ConfigDirty and self:OwnsClient() then
			self:Save()
		end
	end)
end

function App:TrackMode(mode)
	if self.ActiveMode ~= mode then
		self:Save()
		self.ActiveMode = mode
	end
end

function App:ResetBackendSession()
	self.Room = Logic.newRoom()
	self.ReportWaitingSince = nil
	self.Dashboard.nextPoll, self.Dashboard.failures = 0, 0
	self.RelayFailures, self.RelayQuietUntil = nil, nil
	self.Stats.leaseRetry = nil
end

function App:SetOption(key, value, deferSave)
	if key == "movement" or key == "tween" or key == "walkspeedon" or key == "walkspeed"
		or key == "walkdynamic" or key == "walkmult" or key == "viciousmethod"
		or key == "windymethod" or key == "crabmethod" or key == "resetconvert" then
		return false
	end
	local default = Defaults[key]
	if default == nil then
		return false
	end
	if Ranges[key] then
		value = Logic.number(value, nil, Ranges[key][1], Ranges[key][2])
	elseif type(value) ~= type(default) then
		return false
	end
	if value == nil or (Choices[key] and not table.find(Choices[key], value)) then
		return false
	end
	if key:match("^hook") then
		value = discordWebhook(value)
		if value == nil then
			return false
		end
	elseif key == "pairKey" then
		value = value:match("^%s*(.-)%s*$")
		if value ~= "" and (#value > 10 or not value:match("^[%w%p]+$")) then
			return false
		end
	end
	if key == "room" then
		value = value:match("^%s*(.-)%s*$")
		local personal = self:PersonalRoomKey()
		if value ~= "" and value ~= personal then
			return false
		end
		value = personal
	end
	local otherWalkMode = key == "walkspeedon" and "walkdynamic" or key == "walkdynamic" and "walkspeedon" or nil
	if self.Config[key] == value and not (otherWalkMode and value and self.Config[otherWalkMode]) then
		return true
	end
	if key == "planters" and value then
		local ready, reason = self:PlanterReady()
		if not ready then
			self:Notify(reason)
			return false
		end
	end
	local restart = self.Running and (key == "mode" or key == "room")
	if restart then
		self:Stop("setting change")
	end
	self.Config[key] = value
	if key == "planters" then
		self.NextPlanterCheck = 0
		if not value then
			self.PendingPlanterLoot = nil
		end
	end
	if otherWalkMode and value then
		self.Config[otherWalkMode] = false
	end
	if key == "movement" then
		self:CancelMovement()
	end
	if key == "room" or key == "relay" or key == "nobackend" then
		self:ResetBackendSession()
	end
	if key == "pairKey" then
		self.PairRoom = Logic.newPairRoom()
		self.PairTargetId = nil
	end
	if not deferSave then
		self:Save()
		if self.RefreshControls then
			self:RefreshControls()
		end
	else
		self:QueueSave()
	end
	if
		table.find({
			"antialag",
			"hideeffects",
			"hidetokens",
			"honeytokens",
			"hidebees",
			"hideactors",
			"hidescenery",
			"destroytextures",
			"destroydecor",
			"hideballoons",
			"hidegameui",
			"hide3d",
		}, key)
	then
		self:ApplyPerformance()
	end
	if restart then
		self:Start()
	end
	return true
end

function App:ExportConfig()
	local shared, reason = Logic.configPatch(self.Config, Defaults)
	assert(shared, reason)
	for key in pairs(PrivateConfigKeys) do
		shared[key] = nil
	end
	return Http:JSONEncode({ format = "BubbleHop", version = 1, settings = shared })
end

local function validRoomKey(key)
	return type(key) == "string" and #key >= 24 and #key <= 80 and key:match("^[a-z0-9_]+$") ~= nil
end

function App:SavedRoomOverride()
	local key = self:Read(self.Folder .. "/room_override_" .. Player.UserId .. ".txt", "", true)
	return validRoomKey(key) and key or nil
end

function App:SetRoomOverride(key)
	if key ~= nil then
		key = key:match("^%s*(.-)%s*$")
		if not validRoomKey(key) then
			return false, "Paste the room key copied from your old Main."
		end
	end
	local personal = self:PersonalRoomKey()
	if key == personal then
		key = nil
	end
	if not self:Write(self.Folder .. "/room_override_" .. Player.UserId .. ".txt", key or "", true) then
		return false, "Could not save your room choice."
	end
	self.RoomOverride, self.PendingRoom = key, key or personal
	self:ApplyPendingRoom()
	return true
end

function App:ApplyPendingRoom()
	local room = self.PendingRoom
	if not room or self.Hopping or self.TaskThread or self.ActiveTask or self.ActiveSprout
		or self.PendingEventLoot or self.PendingSproutLoot or self.PendingBossLoot
		or (self.Config.planters and self.PendingPlanterLoot)
		or self.BlessingOwnChallenge then
		return false
	end
	self.PendingRoom = nil
	if self.Config.room ~= room then
		self.Config.room = room
		self.Take, self.Stats.take, self.HopHold = nil, nil, nil
		self:ResetBackendSession()
	end
	self:RefreshControls()
	return true
end

function App:PersonalRoomKey()
	if self.PersonalRoom then
		return self.PersonalRoom
	end
	local path = self.Folder .. "/room_" .. Player.UserId .. ".txt"
	local saved = self:Read(path, "", true)
	if not validRoomKey(saved) then
		saved = validRoomKey(self.Stats.personalRoom) and self.Stats.personalRoom
			or "bh_" .. Player.UserId .. "_" .. Http:GenerateGUID(false):gsub("%-", ""):lower():sub(1, 24)
		self.RoomKeySaved = self:Write(path, saved, true)
	else
		self.RoomKeySaved = true
	end
	self.PersonalRoom, self.Stats.personalRoom = saved, saved
	return saved
end

function App:ResetRoomKey()
	self:PersonalRoomKey()
	local key = "bh_" .. Player.UserId .. "_" .. Http:GenerateGUID(false):gsub("%-", ""):lower():sub(1, 24)
	if not self:Write(self.Folder .. "/room_" .. Player.UserId .. ".txt", key, true) then
		return false, "Could not save a new room key"
	end
	self.PersonalRoom, self.Stats.personalRoom, self.RoomKeySaved = key, key, true
	if not self.RoomOverride then
		self.PendingRoom = key
		self:ApplyPendingRoom()
	end
	return true
end

function App:ApplyConfig(config)
	Logic.cleanConfig(config)
	config.room = self.Config.room
	self:NormalizePlanters(config.pl)
	local previous, running = self.Config, self.Running
	if running then
		self:Stop("new settings applied")
	end
	self.Config = config
	if not self:Save() then
		self.Config, self.Stats.cfg = previous, previous
		if running then
			self:Start()
		end
		return false, "Could not save config. Check executor file access."
	end
	if previous.room ~= config.room or previous.relay ~= config.relay or previous.nobackend ~= config.nobackend then
		self:ResetBackendSession()
	end
	if previous.pairKey ~= config.pairKey then
		self.PairRoom = Logic.newPairRoom()
		self.PairTargetId = nil
	end
	self:ApplyPerformance()
	self:RefreshControls()
	if running then
		self:Start()
	end
	return true
end

function App:ImportConfig(text)
	if type(text) ~= "string" or #text == 0 or #text > 65536 then
		return false, "Paste a config under 64 KB"
	end
	local ok, value = pcall(Http.JSONDecode, Http, text)
	if not ok or type(value) ~= "table" then
		return false, "Invalid config JSON"
	end
	if value.format ~= nil and (value.format ~= "BubbleHop" or value.version ~= 1) then
		return false, "Unsupported config format or version"
	end
	local imported = value.settings or value
	if type(imported) ~= "table" then
		return false, "Config settings must be an object"
	end
	imported = table.clone(imported)
	for key in pairs(PrivateConfigKeys) do
		imported[key] = nil
	end
	local config, reason = Logic.configPatch(imported, self.Config)
	if not config then
		return false, reason
	end
	return self:ApplyConfig(config)
end

-- Settings a preset never touches: private or per-account values (keys, webhook, room, dashboard),
-- the account's own progress (owned planters, locked fields), device performance options and UI keys.
Logic.PresetKeeps = {
	hook = true, hookVicious = true, hookSprout = true, hookPlanters = true, hookWindy = true,
	hookMondo = true, hookBoss = true, hookReport = true,
	uid = true, room = true, relay = true, dashboardurl = true, hidekey = true,
	fieldsoff = true, popups = true, dashboard = true, nobackend = true, sproutpriority = true, mode = true,
	pairKey = true, minHopDelay = true, pairWaitSeconds = true,
	antialag = true, lagpopups = true, hideeffects = true, hidetokens = true, honeytokens = true, hidebees = true,
	hideactors = true, hidescenery = true, destroytextures = true, destroydecor = true,
	hideballoons = true, hidegameui = true, hide3d = true, walkspeedon = true, walkspeed = true,
	walkdynamic = true, walkmult = true, clickrate = true, oiltasks = true,
}

-- Best settings for a red-hive main. "Main (Searchers)" waits for its room's reports; "Main (Solo)" hunts
-- by hopping itself. Why each value:
--   hopvic/hopsprouts/hopwindy: one visit checks every target, so taking all of them costs no extra hops.
--   windymax 15 (Solo 10): high Windy levels kill weaker mains; a main alone has no searcher to re-find it.
--   vicmin/vicmax 1-12, giftedonly off: every Vicious level gives Stingers.
--   Legacy platform combat methods are disabled; all three fights use ground movement.
--   mondo and bosses on, Baby Love on: they run only between reports (2.13.1 order) and Baby Love speeds
--   King Beetle and Tunnel Bear.
--   farmprecise, fastrare: precise targets speed kills and pops; selected drops receive walking priority.
--   autooil: maintain Oil during the selected tasks once the existing buff expires.
--   resetconvert off: respawning at the hive is not yet checked on a live account.
--   All sprout rarities: a reported sprout is worth popping at any rarity.
--   refreshblessing off: blessing upkeep costs hunting time.
--   Planters on with the Red nectar order (planterPreset keeps any nectar the user switched off).
--   preferlow, maxplayers 5 (Searchers 6): emptier servers mean less competition for targets; with
--   searchers the target server is already chosen, so allow full ones.
--   Ground movement is used throughout. Vicious Bee is approached on foot so the bee often
--   fights another player and the kill pays no Stingers (Walk got 2.5x the Stingers in a user's comparison).
-- "Stingers only": the Searchers preset with everything that is not a Vicious Bee switched off. Mondo reports
-- outrank Vicious ones, a sprout in the current server is farmed first (up to 20 minutes), and bosses, Windy,
-- Baby Love and planters all take turns between reports, so with everything on a Main spends much of its hour
-- away from Vicious fights.
function Logic.accountPreset(name, currentPlanters)
	local stingers = name == "Stingers only"
	local searchers = name == "Main (Searchers)" or stingers
	if not searchers and name ~= "Main (Solo)" then
		return nil
	end
	local preset = {
		hopvic = true, hopsprouts = true, hopwindy = true,
		donthop = searchers, autoresume = true, preferlow = true,
		maxplayers = searchers and 6 or 5, seenmins = 30,
		movement = "Walk",
		walkspeedon = false, walkspeed = 16, walkdynamic = false, walkmult = 1,
		vicmin = 1, vicmax = 12, giftedonly = false,
		windymin = 1, windymax = searchers and 15 or 10, windywait = 30,
		viciousmethod = "Walk", windymethod = "Walk", crabmethod = "Walk",
		farmprecise = true, fastrare = true, autooil = true, resetconvert = false,
		mondo = true, killkb = true, killtb = true, killcrab = true, babylove = true,
		farmbasic = true, farmrare = true, farmmoon = true, farmepic = true, farmlegendary = true,
		farmsupreme = true, farmgummy = true, farmfestive = true,
		refreshblessing = false, blessingminutes = 5,
		planters = true,
		dangermobs = { "Coconut Crab" },
		raretween = table.clone(Defaults.raretween),
		pl = Logic.merge(Defaults.pl, currentPlanters or {}),
	}
	preset.pl.harvesttime, preset.pl.timetoharvest = true, 2
	preset.pl.harvestpct, preset.pl.ignoresmoking = false, false
	Logic.planterPreset(preset.pl, "Red")
	if stingers then
		preset.hopsprouts, preset.hopwindy, preset.mondo, preset.babylove, preset.planters = false, false, false, false, false
		preset.killkb, preset.killtb, preset.killcrab = false, false, false
	end
	return preset
end

function App:ApplyPreset(name)
	local changes = Logic.accountPreset(name, self.Config.pl)
	if not changes then
		return false, "Unknown preset"
	end
	if self.Config.room == "" then
		changes.room = self:PersonalRoomKey()
	end
	local config, reason = Logic.configPatch(changes, self.Config)
	if not config then
		return false, reason
	end
	return self:ApplyConfig(config)
end

local RELAY_FAILURE_LIMIT, RELAY_QUIET_SECONDS = 5, 60

-- The part of a relay address after the relay itself, or nil for any other host.
local function relayPath(options)
	local url = options.Url
	if type(url) == "string" and url:sub(1, #Defaults.relay) == Defaults.relay then
		return url:sub(#Defaults.relay + 1)
	end
	return nil
end

-- Seconds to wait before the second attempt, 0.5 to 1.5 times the pause: Retry-After for a server
-- error (at most 15 s), otherwise one second.
local function retryPause(response)
	local pause = 1
	if response and response.StatusCode >= 500 then
		for key, value in pairs(type(response.Headers) == "table" and response.Headers or {}) do
			if type(key) == "string" and key:lower() == "retry-after" then
				pause = tonumber(value) or pause
				break
			end
		end
	end
	return math.clamp(pause, 0.5, 15) * (0.5 + math.random())
end

-- Counts relay failures (no answer, 429, 5xx) in a row. After five the relay is left alone for a minute.
function App:NoteRelayResult(response)
	if response and response.StatusCode ~= 429 and response.StatusCode < 500 then
		self.RelayFailures, self.RelayQuietUntil = 0, nil
		return
	end
	self.RelayFailures = (self.RelayFailures or 0) + 1
	if self.RelayFailures >= RELAY_FAILURE_LIMIT then
		self.RelayQuietUntil = os.clock() + RELAY_QUIET_SECONDS
	end
end

-- One HTTP attempt. Returns the response, or nil and the reason.
function App:RequestOnce(options, timeout)
	if not ExecutorRequest then
		return nil, "Executor has no HTTP request function"
	end
	local done, ok, response = false, false, nil
	local worker = task.spawn(function()
		ok, response = pcall(ExecutorRequest, options)
		done = true
	end)
	self.HttpWorkers[worker] = true
	local started = os.clock()
	while not done and self:OwnsClient() and os.clock() - started < (timeout or 6) do
		task.wait(0.05)
	end
	self.HttpWorkers[worker] = nil
	if not done then
		-- A timed-out request is left to finish on its own, never cancelled: the executor resumes the request's thread when
		-- the response arrives, and resuming a cancelled thread logs "cannot resume dead coroutine" (and crashed some
		-- executors after a few minutes of timeouts).
		return nil, "Request timed out or owner unloaded"
	end
	if not ok or type(response) ~= "table" then
		return nil, tostring(response)
	end
	local status = tonumber(response.StatusCode or response.Status)
	local body = response.Body or ""
	if
		not status
		or status ~= status
		or status < 100
		or status > 599
		or status % 1 ~= 0
		or type(body) ~= "string"
		or #body > 2097152
	then
		return nil, "Invalid or oversized HTTP response"
	end
	response.StatusCode, response.Body = status, body
	if relayPath(options) and type(response.Headers) == "table" then
		for key, value in pairs(response.Headers) do
			if type(key) == "string" and key:lower() == "date" then
				local server = Logic.httpDate(value)
				if server then
					self.ClockOffset = Logic.clockOffset(self.ClockOffset, server - os.time())
				end
				break
			end
		end
	end
	return response
end

-- attempts (default 1, at most 2): the second attempt only follows a failure to answer or a 5xx, never a 429.
-- Relay requests stop for a minute after five failures in a row, except the server lease, which falls back
-- to Roblox's own matchmaking when it fails.
function App:Request(options, timeout, attempts)
	local path = relayPath(options)
	if path and os.clock() < (self.RelayQuietUntil or 0) and path:sub(1, 6) ~= "/h/hop" then
		return nil, "Relay requests paused after repeated failures"
	end
	local limit = math.min(attempts or 1, 2)
	local room = self.Room
	local function relayDisabled()
		return path and ((self.Config and self.Config.nobackend) or self.Room ~= room)
	end
	local response, reason
	for attempt = 1, limit do
		if relayDisabled() then
			return nil, "Relay is disabled or its settings changed"
		end
		response, reason = self:RequestOnce(options, timeout)
		if relayDisabled() then
			return nil, "Relay is disabled or its settings changed"
		end
		if response and (response.StatusCode == 429 or response.StatusCode < 500) or not self:OwnsClient() then
			break
		end
		if attempt < limit then
			task.wait(retryPause(response))
		end
	end
	if path then
		self:NoteRelayResult(response)
	end
	return response, reason
end

function App:Connect(signal, callback)
	local connection = signal:Connect(callback)
	table.insert(self.Connections, connection)
	return connection
end

function App:Cache()
	local ok, stats = pcall(function()
		return self.StatCache:Get()
	end)
	return ok and type(stats) == "table" and stats or {}
end

-- Bee Swarm shows a blue loading screen (ReplicatedFirst.LoadingGui) until its own client calls Hide().
-- After some joins, most often into a server a searcher found, that never happens and the account
-- would wait forever. Returns the screen's message frame while it is showing.
function App:LoadingScreenUp()
	local gui = Player:FindFirstChildOfClass("PlayerGui")
	local screen = gui and gui:FindFirstChild("LoadingScreenGui")
	local message = screen and screen:IsA("ScreenGui") and screen.Enabled and screen:FindFirstChild("LoadingMessage", true)
	return message and message:IsA("GuiObject") and message.Visible and message or nil
end

function App:HideLoadingScreen()
	pcall(function()
		require(game:GetService("ReplicatedFirst").LoadingGui).Hide()
	end)
	task.wait(1)
	local message = self:LoadingScreenUp()
	if message then
		pcall(function()
			message:FindFirstAncestorOfClass("ScreenGui").Enabled = false
		end)
	end
end

-- Stuck loading: rejoin this same server first (the target may still be there), then any server.
-- Saved in Stats so a rejoin loop backs off instead of repeating every minute.
function App:RejoinStuck(generation)
	local now = os.time()
	local tries = now - Logic.number(self.Stats.loadRejoinAt, 0, 0) < 600 and Logic.number(self.Stats.loadRejoins, 0, 0) or 0
	self.Stats.loadRejoins, self.Stats.loadRejoinAt = tries + 1, now
	self.Stats.s.stuckloads = Logic.number(self.Stats.s.stuckloads, 0, 0) + 1
	self:Save()
	if tries >= 3 then
		self:SetStatus("Stuck loading after 3 rejoins. Waiting 5 minutes")
		self:Log("Stuck on the loading screen after 3 rejoins; waiting 5 minutes before trying again")
		local deadline = os.clock() + 300
		while self:IsRunning(generation) and os.clock() < deadline do
			task.wait(1)
		end
	end
	if not self:IsRunning(generation) then
		return
	end
	self:SetStatus("Stuck loading. Rejoining")
	self:Log("Stuck on Bee Swarm's loading screen; rejoining " .. (tries == 0 and "this server" or "another server"))
	if QueueTeleport and Environment.queue ~= false then
		pcall(QueueTeleport, TELEPORT_BOOTSTRAP)
	end
	pcall(function()
		if tries == 0 and game.JobId ~= "" then
			Services.TeleportService:TeleportToPlaceInstance(PLACE_ID, game.JobId, Player)
		else
			Services.TeleportService:Teleport(PLACE_ID, Player)
		end
	end)
	local deadline = os.clock() + 30
	while self:IsRunning(generation) and os.clock() < deadline do
		task.wait(1)
	end
end

-- Startup could not reach Bee Swarm's game data because the join never finished loading. Unloading would leave the
-- account in a broken server until the user clicked Hop, so with a run to resume, rejoin: this server first, then any,
-- at most 3 times in 10 minutes (kept in its own file: the settings may not have loaded).
function App:RejoinFailedStartup()
	local path = self.Prefix .. ".startup-rejoins.json"
	local saved = self:Read(path, {})
	local now = os.time()
	saved = type(saved) == "table" and saved or {}
	local tries = now - Logic.number(saved.at, 0, 0) < 600 and Logic.number(saved.n, 0, 0) or 0
	if tries >= 3 then
		return false
	end
	self:Write(path, { n = tries + 1, at = now })
	if QueueTeleport and Environment.queue ~= false then
		pcall(QueueTeleport, TELEPORT_BOOTSTRAP)
	end
	pcall(function()
		if tries == 0 and game.JobId ~= "" then
			Services.TeleportService:TeleportToPlaceInstance(PLACE_ID, game.JobId, Player)
		else
			Services.TeleportService:Teleport(PLACE_ID, Player)
		end
	end)
	return true
end

-- Waits for Bee Swarm's account data and the character.
-- * Data and character ready but the loading screen still up after LOADING_HIDE_SECONDS: hide it, play.
-- * No data or character after LOADING_REJOIN_SECONDS: rejoin (RejoinStuck).
-- After a hop to a searcher's report the find is gone within minutes, so the screen is hidden after
-- LOADING_HIDE_URGENT once everything the script needs has loaded (it only covers the view; the game keeps loading).
local LOADING_HIDE_SECONDS, LOADING_REJOIN_SECONDS, LOADING_HIDE_URGENT = 5, 75, 2
local function gameLoaded()
	local ok, loaded = pcall(function()
		return game:IsLoaded()
	end)
	return not ok or loaded == true
end

-- The game's own modules (ClientStatCache, EggTypes, planters) are required only once the game has loaded and
-- spawned the character. Required earlier, as an auto-execute script on a slow phone does, a module can run before
-- the game's own client has, and the game then never finishes loading (user report, mobile). After GAME_START_WAIT
-- startup goes on anyway, and WaitGameData's rejoin handles a join that never loads.
local GAME_START_WAIT = 120
function App:WaitGameStarted(wait)
	local started = os.clock()
	while not (gameLoaded() and Player.Character) do
		if os.clock() - started >= GAME_START_WAIT then
			return false
		end
		(wait or task.wait)(0.5)
	end
	return true
end
function App:WaitGameData(generation)
	local started = os.clock()
	while self:IsRunning(generation) do
		local stats = self:Cache()
		local ready = type(stats.Honeycomb) == "table" and type(stats.Eggs) == "table" and stats.UserId == Player.UserId
		local _, _, root = self:Character()
		local screen = self:LoadingScreenUp()
		local waited = os.clock() - started
		-- Data and a character are not enough: after some joins the map itself never arrives.
		local world = workspace:FindFirstChild("FlowerZones") and workspace:FindFirstChild("HivePlatforms")
		if ready and root and world then
			if not screen then
				self.Stats.loadRejoins = 0
				return true
			end
			if waited >= (type(self.Stats.take) == "table" and LOADING_HIDE_URGENT or LOADING_HIDE_SECONDS) then
				self:Log("Bee Swarm's loading screen did not close; continuing without it")
				self:HideLoadingScreen()
				self.Stats.loadRejoins = 0
				return true
			end
		-- The reload boot no longer waits for game:IsLoaded() (up to 60 s) before starting the script, so a slow
		-- load is given that time on top here, as before.
		elseif waited >= LOADING_REJOIN_SECONDS and (gameLoaded() or waited >= LOADING_REJOIN_SECONDS + 60) then
			self:RejoinStuck(generation)
			return false
		end
		self:SetStatus(
			screen and "Waiting for Bee Swarm to finish loading"
				or (ready and root and "Waiting for the map to load")
				or "Waiting for Bee Swarm account data"
		)
		task.wait(0.25)
	end
	return false
end

-- Bee Swarm's client cache only changes when the game pushes an update, and in some servers item counts were seen
-- frozen until the next server: kills paid Stingers and sprouts paid loot that the script (and the game's own
-- inventory screen) never saw. With fresh = true the counts are fetched from the server through the game's own
-- ClientStatCache:Update("Eggs") (one RetrievePlayerStat call, about 0.3 s, checked live), which also refreshes
-- the game's cache. At most one fetch a second; otherwise, or if the fetch fails, the cached counts are used.
function App:Inventory(fresh)
	if fresh and self.StatCache and os.clock() - (self.InventoryFetchedAt or -math.huge) >= 1 then
		self.InventoryFetchedAt = os.clock()
		local ok, eggs = pcall(function()
			return self.StatCache:Update("Eggs")
		end)
		if ok and type(eggs) == "table" then
			return eggs
		end
	end
	return self:Cache().Eggs or {}
end

function App:Remote(name, ...)
	local events = Storage:FindFirstChild("Events")
	local remote = events and events:FindFirstChild(name)
	if not remote then
		return false, "Missing game event " .. name
	end
	local args = table.pack(...)
	return pcall(function()
		if remote:IsA("RemoteFunction") then
			return remote:InvokeServer(table.unpack(args, 1, args.n))
		end
		remote:FireServer(table.unpack(args, 1, args.n))
		return nil
	end)
end

function App:Character()
	local character = Player.Character
	local humanoid = character and character:FindFirstChildOfClass("Humanoid")
	local root = character and character:FindFirstChild("HumanoidRootPart")
	if humanoid and humanoid.Health > 0 and root then
		return character, humanoid, root
	end
	return nil
end

function App:WaitCharacter(generation, timeout)
	local deadline = os.clock() + (timeout or 20)
	while self:IsRunning(generation) and os.clock() < deadline do
		local character, humanoid, root = self:Character()
		if root then
			return character, humanoid, root
		end
		task.wait(0.25)
	end
	return nil
end

function App:Position(instance)
	if typeof(instance) == "Vector3" then
		return instance
	end
	if not instance or typeof(instance) ~= "Instance" then
		return nil
	end
	if instance:IsA("BasePart") then
		return instance.Position
	end
	local root = instance:FindFirstChild("HumanoidRootPart")
		or instance:FindFirstChild("Plane")
		or instance:FindFirstChildWhichIsA("BasePart", true)
	return root and root.Position
end

function App:Field(position, nearest)
	local zones = workspace:FindFirstChild("FlowerZones")
	local best, distance = nil, math.huge
	if not zones or not position then
		return nil
	end
	for _, zone in ipairs(zones:GetChildren()) do
		if zone:IsA("BasePart") then
			local localPosition = zone.CFrame:PointToObjectSpace(position)
			local inside = math.abs(localPosition.X) <= zone.Size.X / 2 + 3
				and math.abs(localPosition.Z) <= zone.Size.Z / 2 + 3
			local flatDistance = Vector3.new(localPosition.X, 0, localPosition.Z).Magnitude
			if (inside or nearest) and flatDistance < distance then
				best, distance = zone, flatDistance
			end
		end
	end
	return best
end

function App:BeeCount()
	local count = 0
	for _, row in pairs(self:Cache().Honeycomb or {}) do
		if type(row) == "table" then
			for _, cell in pairs(row) do
				if type(cell) == "table" and cell.Type and cell.Type ~= "Empty" then
					count += 1
				end
			end
		end
	end
	return count
end

function App:FieldAllowed(field, excludedFields)
	if not field or (excludedFields and excludedFields[field.Name]) then
		return false
	end
	local required = {
		["Bamboo Field"] = 5,
		["Spider Field"] = 5,
		["Strawberry Field"] = 5,
		["Pineapple Patch"] = 10,
		["Stump Field"] = 10,
		["Pine Tree Forest"] = 15,
		["Rose Field"] = 15,
		["Cactus Field"] = 15,
		["Pumpkin Patch"] = 15,
		["Mountain Top Field"] = 25,
		["Coconut Field"] = 35,
		["Pepper Patch"] = 35,
	}
	return self:BeeCount() >= (required[field.Name] or 0)
end

function App:RestoreCollision()
	for part, collision in pairs(self.Collision) do
		if part.Parent then
			part.CanCollide = collision
		end
	end
	table.clear(self.Collision)
end

function App:CancelMovement()
	self.MovementSerial = (self.MovementSerial or 0) + 1
	self.Moving = false
	if self.MovementObjects then
		for _, object in ipairs(self.MovementObjects) do
			object:Destroy()
		end
		self.MovementObjects = nil
	end
	self:RestoreCollision()
	local _, humanoid, root = self:Character()
	if root then
		humanoid:MoveTo(root.Position)
		humanoid:Move(Vector3.zero, false)
	end
end

function App:AtlasRoute(from, target, rejected)
	if not self.AtlasGraph then
		self.AtlasGraph = Logic.atlasShortcuts(Logic.atlasGraph(ATLAS_MAP), ATLAS_SHORTCUTS)
		if self.DecorationsDestroyed then
			Logic.atlasRemoveNodes(self.AtlasGraph, Logic.ATLAS_DECORATION_NODES)
		end
	end
	local graph = self.AtlasGraph
	if not self.AtlasRay then
		local include = {}
		for _, name in ipairs({ "Map", "Decorations", "Gates", "Leaderboards" }) do
			local folder = workspace:FindFirstChild(name)
			if folder then
				include[#include + 1] = folder
			end
		end
		self.AtlasRay = RaycastParams.new()
		self.AtlasRay.FilterType = Enum.RaycastFilterType.Include
		self.AtlasRay.FilterDescendantsInstances = include
	end
	local starts, nearest, checked = {}, nil, 0
	for _, entry in ipairs(Logic.atlasNearby(graph, from, 100)) do
		if not rejected[entry.id] then
			nearest = nearest or entry
			checked += 1
			local point = graph.nodes[entry.id].point
			if not workspace:Raycast(from, point - from, self.AtlasRay) then
				starts[#starts + 1] = { id = entry.id, cost = entry.cost * 2 }
				if #starts >= 4 or checked >= 24 then
					break
				end
			elseif checked >= 24 then
				break
			end
		end
	end
	if #starts == 0 and nearest then
		starts[1] = { id = nearest.id, cost = nearest.cost * 2 }
	end
	local goal
	for _, radius in ipairs({ 48, 120, 400 }) do
		goal = Logic.atlasNearby(graph, target, radius)[1]
		if goal then
			break
		end
	end
	local _, humanoid = self:Character()
	local speed = math.max(16, humanoid and humanoid.WalkSpeed or 16)
	return goal
		and Logic.atlasPlan(graph, starts, goal.id, target, {
			rejected = rejected,
			bees = self:BeeCount(),
			shortcutCost = function(name)
				local seconds = Logic.atlasShortcutSeconds(name)
				return seconds and self:ToyReady(Logic.AtlasToys[name] or "Red Cannon") and seconds * speed or nil
			end,
		})
end

function App:ToyModule()
	if self.ToysModule == nil then
		local ok, module = pcall(function()
			return require(Storage.Activatables.Toys)
		end)
		self.ToysModule = ok and type(module) == "table" and module or false
	end
	return self.ToysModule or nil
end

-- A toy is usable when it exists, the game does not show it red, and it has not failed recently.
function App:ToyReady(name)
	self.ToyBlocked = self.ToyBlocked or {}
	if os.clock() < (self.ToyBlocked[name] or 0) then
		return false
	end
	local toys = workspace:FindFirstChild("Toys")
	local toy = toys and toys:FindFirstChild(name)
	local module = self:ToyModule()
	if not toy or not toy:FindFirstChild("Platform") or not module or type(module.ButtonText) ~= "function" then
		return false
	end
	local ok, text, color = pcall(module.ButtonText, Player, toy)
	return ok and text ~= nil and color ~= "Red"
end

-- Walks onto a toy's platform and activates it through the game's own toy module.
-- The Red Cannon needs a real obstacle-aware approach: direct Humanoid:Move toward its centre
-- could push against nearby geometry, then the old 0.3 s stall detector rejected the cannon
-- shortcut. That made the route planner backtrack and appear to oscillate beside the cannon.
function App:UseToy(name, alive, frame)
	local toys = workspace:FindFirstChild("Toys")
	local toy = toys and toys:FindFirstChild(name)
	local platform = toy and toy:FindFirstChild("Platform")
	local module = self:ToyModule()
	local _, humanoid, root = self:Character()
	if not platform or not module or not root or not humanoid then
		return false
	end

	if name == "Red Cannon" then
		-- Match the previously reliable Atlas approach: ordinary Humanoid steering toward
		-- the platform, stopping within eight studs. No TweenService, custom flight mover,
		-- CFrame repositioning, or physics constraints are used to reach the cannon.
		local target = platform.Position
		local started, previous, stalled = os.clock(), root.Position, 0
		self:Log("Red Cannon: using legacy Humanoid walk-in approach")
		while (root.Position - target).Magnitude > 8 do
			if not alive() or os.clock() - started > 6 then
				humanoid:Move(Vector3.zero, false)
				self:Log("Red Cannon: legacy walk-in timed out before reaching activation range")
				return false
			end
			local offset = Vector3.new(target.X - root.Position.X, 0, target.Z - root.Position.Z)
			if offset.Magnitude > 0.1 then
				humanoid:Move(offset.Unit, false)
			else
				humanoid:Move(Vector3.zero, false)
			end
			local elapsed = frame:Wait()
			if os.clock() - started > 0.2 and (root.Position - previous).Magnitude < 0.1 then
				stalled += tonumber(elapsed) or 1 / 60
				if stalled > 0.3 then
					humanoid:Move(Vector3.zero, false)
					self:Log("Red Cannon: legacy walk-in detected no movement")
					return false
				end
			else
				previous, stalled = root.Position, 0
			end
		end
		humanoid:Move(Vector3.zero, false)
		self:Log("Red Cannon: legacy walk-in reached the eight-stud activation range")
	else
		-- Keep the existing approach for the other in-game toys unchanged.
		local target, started, previous, stalled = platform.Position, os.clock(), root.Position, 0
		while (root.Position - target).Magnitude > 8 do
			if not alive() or os.clock() - started > 6 then
				humanoid:Move(Vector3.zero, false)
				return false
			end
			local offset = Vector3.new(target.X - root.Position.X, 0, target.Z - root.Position.Z)
			if offset.Magnitude > 0.1 then
				humanoid:Move(offset.Unit, false)
			end
			local elapsed = frame:Wait()
			if os.clock() - started > 0.2 and (root.Position - previous).Magnitude < 0.1 then
				stalled += tonumber(elapsed) or 1 / 60
				if stalled > 0.3 then
					humanoid:Move(Vector3.zero, false)
					return false
				end
			else
				previous, stalled = root.Position, 0
			end
		end
		humanoid:Move(Vector3.zero, false)
	end

	-- Stand still and become grounded before pressing the toy. ButtonEffect can return nil on
	-- success; only an explicit false or a thrown error is treated as an immediate rejection.
	local groundedDeadline = os.clock() + 5.5
	while alive() and humanoid.FloorMaterial == Enum.Material.Air and os.clock() < groundedDeadline do
		frame:Wait()
	end
	if not alive() or humanoid.FloorMaterial == Enum.Material.Air then
		if name == "Red Cannon" then
			self:Log("Red Cannon: still airborne after waiting to settle")
		end
		return false
	end

	local ok, _, color = pcall(module.ButtonText, Player, toy)
	if name == "Red Cannon" then
		-- Give the game's local interaction state time to replicate after stepping into range.
		local readyDeadline = os.clock() + 5
		while alive() and (not ok or color == "Red") and os.clock() < readyDeadline do
			task.wait(0.25)
			ok, _, color = pcall(module.ButtonText, Player, toy)
		end
	end
	if not ok or color == "Red" then
		if name == "Red Cannon" then
			self:Log("Red Cannon: button remained unavailable after settling")
		end
		return false
	end

	local launchOrigin = name == "Red Cannon" and root.Position or nil
	local effectOK, effectResult = pcall(module.ButtonEffect, Player, toy)
	if not effectOK or effectResult == false then
		if name == "Red Cannon" then
			self:Log("Red Cannon: game rejected ButtonEffect")
		end
		return false
	end

	if name == "Red Cannon" then
		-- Confirm that the in-game cannon actually launched the character before the route
		-- advances to its ordinary, game-provided glider segment.
		local function waitForLaunch(seconds)
			local deadline = os.clock() + seconds
			while alive() and os.clock() < deadline do
				local rise = root.Position.Y - launchOrigin.Y
				local velocity = root.AssemblyLinearVelocity
				local state = humanoid:GetState()
				if rise >= 2.25 or velocity.Y >= 18
					or ((state == Enum.HumanoidStateType.Freefall or state == Enum.HumanoidStateType.Jumping) and rise >= 1.25)
				then
					return true
				end
				frame:Wait()
			end
			return false
		end

		local launched = waitForLaunch(6)
		if not launched and alive() then
			task.wait(0.75)
			local retryOK, _, retryColor = pcall(module.ButtonText, Player, toy)
			if retryOK and retryColor ~= "Red" and humanoid.FloorMaterial ~= Enum.Material.Air then
				pcall(module.ButtonEffect, Player, toy)
				launched = waitForLaunch(5.5)
			end
		end
		if not launched then
			self:Log("Red Cannon: no launch detected after activation; rejecting shortcut")
			return false
		end
		self:Log("Red Cannon: launch confirmed")
	end

	local limit = os.clock() + (name == "Red Cannon" and 0.2 or 1)
	while os.clock() < limit do
		if not alive() then
			return false
		end
		frame:Wait()
	end
	return true
end

-- Follows one planned route. Returns true on arrival, false when cancelled, or nil and the blocked link.
local function moveContext(move)
	return move.humanoid, move.root, move.frame, move.alive, move.flat
end

-- Route step "S": walk onto and activate the in-game toy/cannon, then use its normal launch/glider mechanic.
-- Returns true to go on, false when the walk ended, nil when the toy failed (the caller rejects the link).
function App:AtlasToyStep(move, step, point)
	local humanoid, _, frame, alive, flat = moveContext(move)
	local pause, land, glide = move.pause, move.land, move.glide
	local name = step.name
	local toy = Logic.AtlasToys[name] or "Red Cannon"
	if not self:UseToy(toy, alive, frame) then
		if not alive() then
			return false
		end
		self.ToyBlocked = self.ToyBlocked or {}
		-- A missed Red Cannon approach is often temporary (another avatar crossing the
		-- platform or a path recomputation). Do not suppress this important route for a full
		-- minute; other toy failures retain their longer cooldown.
		local retryDelay = toy == "Red Cannon" and 12 or 60
		self.ToyBlocked[toy] = os.clock() + retryDelay
		self.Stats.s.toyFails = (tonumber(self.Stats.s.toyFails) or 0) + 1
		if toy == "Red Cannon" then
			self:Log(("Red Cannon platform approach failed; will retry after %ds"):format(retryDelay))
		end
		humanoid:Move(Vector3.zero, false)
		return nil
	end
	local flight = Logic.AtlasFlights[name]
	if flight then
		if not pause(flight[1]) then
			return false
		end
		-- Two jumps in the air open the glider, as in Atlas.
		humanoid.Jump = true
		humanoid.Jump = false
		humanoid.Jump = true
		humanoid.Jump = false
		if not glide(point, flight[2]) then
			return false
		end
	elseif name == "Mountain Top Field" then
		local limit = os.clock() + 2.25
		while alive() and os.clock() < limit and flat(point).Magnitude >= 4 do
			frame:Wait()
		end
		if not land() then
			return false
		end
	end
	return true
end

-- Plain route step (and jumps "J"/"K"): walk to the point, skipping ahead after a drop. Same returns as AtlasToyStep;
-- nil when the step ran out of time or the character stalled.
function App:AtlasWalkStep(move, route, index, point, mark)
	local humanoid, root, frame, alive, flat = moveContext(move)
	local land, pause = move.land, move.pause

	-- Atlas J/K links are jumps between two known graph nodes. The previous version fired
	-- Jump immediately while the avatar was still carrying movement momentum from the prior
	-- waypoint. On tight platforms (notably the last approach into Pepper Patch), that made
	-- the avatar cut the corner and leave the platform before the jump direction had settled.
	-- Stop, settle, align to the graph edge, then perform one deliberate jump while holding
	-- that same edge direction. No position/CFrame changes or physics forces are used.
	if mark == "J" or mark == "K" then
		if mark == "K" and humanoid.WalkSpeed > 55 and not pause(0.1) then
			return false
		end
		if not land() then
			return false
		end

		humanoid:Move(Vector3.zero, false)
		if not pause(0.12) or not land() then
			return false
		end
		local groundDeadline = os.clock() + 0.75
		while alive() and humanoid.FloorMaterial == Enum.Material.Air and os.clock() < groundDeadline do
			frame:Wait()
		end
		if not alive() then
			return false
		elseif humanoid.FloorMaterial == Enum.Material.Air then
			-- Do not initiate the jump while already stepping/falling off the launch platform.
			return nil
		end

		local direction
		local previousStep = route[index - 1]
		if previousStep and previousStep.point then
			local edge = Vector3.new(
				point.X - previousStep.point.X,
				0,
				point.Z - previousStep.point.Z
			)
			if edge.Magnitude > 0.5 then
				direction = edge.Unit
			end
		end
		if not direction then
			local offset = flat(point)
			if offset.Magnitude < 0.1 then
				return true
			end
			direction = offset.Unit
		end

		-- Give the Humanoid one frame to face the outgoing edge before the jump pulse.
		if not alive() then
			return false
		end
		humanoid:Move(direction, false)
		frame:Wait()
		if not alive() then
			humanoid:Move(Vector3.zero, false)
			return false
		end
		if not (humanoid.FloorMaterial == Enum.Material.Air) then
			humanoid.Jump = true
			frame:Wait()
			humanoid.Jump = false
		end

		local started = os.clock()
		local distance = flat(point).Magnitude
		local limit = started + math.clamp(distance / math.max(12, humanoid.WalkSpeed) * 2.5 + 2, 3, 8)
		local bestDistance, lastProgress = distance, started
		while alive() and flat(point).Magnitude > 3.5 and os.clock() < limit do
			-- Keep the direction of this authored jump edge during the jump. Re-aiming at
			-- the target every frame can cause an abrupt mid-air turn at narrow platforms.
			humanoid:Move(direction, false)
			frame:Wait()
			local currentDistance = flat(point).Magnitude
			if currentDistance < bestDistance - 0.15 then
				bestDistance, lastProgress = currentDistance, os.clock()
			elseif os.clock() - lastProgress > 1.5 then
				humanoid:Move(Vector3.zero, false)
				return nil
			end
		end
		humanoid:Move(Vector3.zero, false)
		if not alive() then
			return false
		end
		if flat(point).Magnitude > 4.5 then
			return nil
		end
		if not land() then
			return false
		end
		-- Landing momentum can carry the avatar beyond the platform edge; only accept this
		-- graph node if the character is still close after the jump has actually finished.
		return flat(point).Magnitude <= 5
	end

	local startY, previous, stalled = root.Position.Y, root.Position, 0
	local started = os.clock()
	local limit = started + flat(point).Magnitude / math.max(16, humanoid.WalkSpeed) + 3
	local final = index == #route
	while true do
		if not alive() then
			humanoid:Move(Vector3.zero, false)
			return false
		end
		local offset = flat(point)
		if offset.Magnitude < (final and 3 or 4) then
			break
		end
		-- After dropping off a ledge, skip ahead when the next waypoint is already closer.
		local nextStep = route[index + 1]
		if root.Position.Y + 2 < startY and nextStep and flat(nextStep.point).Magnitude < offset.Magnitude then
			break
		end
		if os.clock() > limit then
			humanoid:Move(Vector3.zero, false)
			return nil
		end
		humanoid:Move(offset.Unit, false)
		local elapsed = frame:Wait()
		if os.clock() - started > 0.25 and (root.Position - previous).Magnitude < 0.1 then
			stalled += tonumber(elapsed) or 1 / 60
			if stalled > 0.35 then
				humanoid:Move(Vector3.zero, false)
				return nil
			end
		else
			previous, stalled = root.Position, 0
		end
	end
	return true
end

function App:FollowAtlasRoute(route, generation, serial, interrupt, deadline)
	local _, humanoid, root = self:Character()
	if not root then
		return false
	end
	local frame = Services.RunService.PreRender
	local function alive()
		return self:IsRunning(generation)
			and self.MovementSerial == serial
			and root.Parent ~= nil
			and humanoid.Health > 0
			and os.clock() < deadline
			and (not interrupt or not interrupt())
	end
	local function flat(point)
		return Vector3.new(point.X - root.Position.X, 0, point.Z - root.Position.Z)
	end
	local function airborne()
		local state = humanoid:GetState()
		return humanoid.Jump or state == Enum.HumanoidStateType.Freefall or state == Enum.HumanoidStateType.Jumping
	end
	local function land()
		local limit = os.clock() + 4
		while alive() and airborne() and os.clock() < limit do
			frame:Wait()
		end
		return alive()
	end
	local function pause(seconds)
		local limit = os.clock() + seconds
		while alive() and os.clock() < limit do
			frame:Wait()
		end
		return alive()
	end
	-- Steers toward a point for a fixed time or until within four studs. For multi-jump
	-- links, issue at most one jump per grounded cycle; setting Jump=true every render frame
	-- can queue another jump the instant the avatar lands and throw it off a narrow platform.
	local function steer(point, seconds, jumpWhenOff)
		local limit = os.clock() + seconds
		local wasAirborne = airborne()
		local jumpedThisGrounding = false
		while alive() and os.clock() < limit do
			local offset = flat(point)
			if offset.Magnitude < 4 then
				return true
			end
			if jumpWhenOff and math.abs(root.Position.Y - point.Y) > 2 then
				local inAir = airborne()
				if inAir then
					wasAirborne = true
				elseif wasAirborne then
					wasAirborne = false
					jumpedThisGrounding = false
				end
				if not inAir and humanoid.FloorMaterial ~= Enum.Material.Air and not jumpedThisGrounding then
					humanoid:Move(Vector3.zero, false)
					frame:Wait()
					if not alive() then
						return false
					end
					local aligned = flat(point)
					if aligned.Magnitude > 0.1 then
						humanoid:Move(aligned.Unit, false)
						frame:Wait()
						if alive() and not airborne() and humanoid.FloorMaterial ~= Enum.Material.Air then
							humanoid.Jump = true
							frame:Wait()
							humanoid.Jump = false
							jumpedThisGrounding = true
						end
					end
				else
					humanoid:Move(offset.Unit, false)
				end
			else
				humanoid:Move(offset.Unit, false)
			end
			frame:Wait()
		end
		return alive()
	end
	-- Glide toward a point, then close the glider and land.
	local function glide(target, seconds)
		steer(target, seconds)
		if not alive() then
			return false
		end
		humanoid.Jump = true
		return land()
	end
	local move = { humanoid = humanoid, root = root, frame = frame, alive = alive, flat = flat, land = land, pause = pause,
		steer = steer, glide = glide }
	for index, step in ipairs(route) do
		if not alive() then
			humanoid:Move(Vector3.zero, false)
			return false
		end
		local mark, point = step.mark, step.point
		local key = step.from and (step.from .. ":" .. step.id) or step.id
		if mark == "S" then
			local toy = Logic.AtlasToys[step.name] or "Red Cannon"
			local ok = self:AtlasToyStep(move, step, point)
			if ok == false then
				return false
			elseif ok == nil then
				-- Preserve which in-game toy failed so AtlasWalk can apply a targeted
				-- recovery for the Red Cannon instead of immediately rejecting the link.
				return nil, key, toy
			end
		elseif mark == "X" or mark == "E" or mark == "F" or mark == "H" then
			-- Non-toy aerial shortcuts are never followed; recalculate a ground/cannon route instead.
			return nil, key
		elseif mark == "D" then
			if not pause(0.5) or not land() then
				return false
			end
		elseif mark == "W" then
			if not pause(0.2) or not steer(point, 0.2) or not steer(point + Vector3.new(0, 0, 2), 0.2) then
				return false
			end
		elseif mark == "N" then
			if not pause(0.25) then
				return false
			end
			humanoid.Jump = true
			if not steer(point, 1) or not land() then
				return false
			end
		elseif mark == "M" then
			steer(point, 2, true)
			if not alive() then
				return false
			end
			if flat(point).Magnitude >= 4 then
				humanoid:Move(Vector3.zero, false)
				return nil, key
			end
		elseif mark == "C" then
			local landing, limit = point + Vector3.new(0, 0, 10), os.clock() + 2
			while alive() and os.clock() < limit do
				if humanoid:GetState() == Enum.HumanoidStateType.Landed and math.abs(root.Position.Y - landing.Y) < 2 then
					break
				end
				humanoid.Jump = true
				humanoid:Move(flat(landing).Unit, false)
				frame:Wait()
			end
			if not alive() then
				return false
			end
		elseif mark == "B" then
			local misc = workspace:FindFirstChild("Decorations") and workspace.Decorations:FindFirstChild("Misc")
			local points = misc and misc:FindFirstChild("Blue Flower 5")
					and { Vector3.new(227, 4, 120), "jump", Vector3.new(219, 18, 132), Vector3.new(219, 4, 150) }
				or { Vector3.new(219, 4, 125), "jump", Vector3.new(219, 4, 150) }
			for _, entry in ipairs(points) do
				if entry == "jump" then
					if not pause(0.35) then
						return false
					end
					humanoid.Jump = true
				elseif not steer(entry, 4) then
					return false
				end
			end
		else
			local ok = self:AtlasWalkStep(move, route, index, point, mark)
			if ok == false then
				return false
			elseif ok == nil then
				return nil, key
			end
		end
	end
	humanoid:Move(Vector3.zero, false)
	return true
end

-- If the Red Cannon is still available but its activation/launch failed, returning to the
-- player's normal spawn/hive area can reset a bad pad approach without spending a minute
-- taking the long ground route. This is a bounded recovery: one return-and-retry per
-- AtlasWalk call, using ordinary PathfindingService + Humanoid movement only.
function App:ReturnToSpawnForCannonRetry(generation, interrupt)
	local destination
	local spawn = Player:FindFirstChild("SpawnPos")
	if spawn and spawn.Value then
		local ok, position = pcall(function()
			return spawn.Value.Position
		end)
		if ok and typeof(position) == "Vector3" then
			destination = position
		end
	end
	if not destination then
		local hive = self:OwnHive()
		local platform = hive and hive:FindFirstChild("Platform")
		if platform and platform:IsA("BasePart") then
			destination = platform.Position + Vector3.new(0, 0, 5)
		end
	end
	if not destination then
		self:Log("Red Cannon recovery: spawn/hive position is unavailable")
		return false
	end
	self:SetStatus("Returning to hive to retry Red Cannon")
	self:Log("Red Cannon recovery: returning to spawn/hive before one retry")
	local returned = self:PathfindTo(destination, generation, 9, interrupt, 2)
	if not returned then
		self:Log("Red Cannon recovery: could not reach spawn/hive; using alternate ground route")
		return false
	end
	self:Log("Red Cannon recovery: reached spawn/hive; retrying the cannon route")
	return true
end

function App:AtlasWalk(target, generation, serial, interrupt)
	local rejected = {}
	local deadline = os.clock() + 150
	local cannonReturnRetryUsed = false
	for _ = 1, 5 do
		local _, _, root = self:Character()
		if not root or not self:IsRunning(generation) or self.MovementSerial ~= serial then
			return false
		end
		local route = self:AtlasRoute(root.Position, target, rejected)
		if not route then
			return false
		end
		local arrived, blocked, failedToy = self:FollowAtlasRoute(route, generation, serial, interrupt, deadline)
		if arrived ~= nil then
			return arrived
		end

		if failedToy == "Red Cannon" and not cannonReturnRetryUsed and self:IsRunning(generation)
			and not (interrupt and interrupt())
		then
			cannonReturnRetryUsed = true
			-- AtlasToyStep sets a short failure backoff. Clear it temporarily only to
			-- re-check the game's actual button state; never retry a cannon that is red.
			self.ToyBlocked = self.ToyBlocked or {}
			local previousBlock = self.ToyBlocked["Red Cannon"]
			self.ToyBlocked["Red Cannon"] = nil
			if self:ToyReady("Red Cannon") then
				local returned = self:ReturnToSpawnForCannonRetry(generation, interrupt)
				-- PathfindTo owns/cancels its own movement serial; continue the route with
				-- the fresh serial it leaves behind.
				serial = self.MovementSerial
				if returned and self:IsRunning(generation) and not (interrupt and interrupt()) then
					self.ToyBlocked["Red Cannon"] = nil
					continue
				end
				self.ToyBlocked["Red Cannon"] = previousBlock or (os.clock() + 12)
			else
				self.ToyBlocked["Red Cannon"] = previousBlock or (os.clock() + 12)
				self:Log("Red Cannon recovery: cannon is no longer available; skipping the retry")
			end
		end

		if blocked then
			rejected[blocked] = true
		else
			return false
		end
	end
	return false
end

-- Ordinary ground navigation through Roblox PathfindingService and Humanoid:MoveTo.
function App:PathfindTo(position, generation, radius, interrupt, maxAttempts)
	if typeof(position) ~= "Vector3" or not self:IsRunning(generation) or (interrupt and interrupt()) then
		self.LastPathFailure = "invalid destination or movement was cancelled"
		return false
	end
	local character, humanoid, root = self:WaitCharacter(generation)
	if not root or not character or not self:IsRunning(generation) then
		self.LastPathFailure = "character is not available"
		return false
	end
	self.LastPathFailure = nil
	self:CancelMovement()
	local serial = self.MovementSerial
	local acceptedRadius = radius or 4
	local attempts = maxAttempts or 3
	local pathService = Services.PathfindingService

	local function alive()
		return self:IsRunning(generation)
			and self.MovementSerial == serial
			and root.Parent ~= nil
			and humanoid.Parent ~= nil
			and humanoid.Health > 0
			and (not interrupt or not interrupt())
	end

	if (root.Position - position).Magnitude <= acceptedRadius then
		return true
	end

	for attempt = 1, attempts do
		if not alive() then
			break
		end

		local path = pathService:CreatePath({
			AgentRadius = 2,
			AgentHeight = 5,
			AgentCanJump = true,
			AgentCanClimb = true,
			WaypointSpacing = 6,
		})
		local computed, computeError = pcall(function()
			path:ComputeAsync(root.Position, position)
		end)
		if not computed then
			self.LastPathFailure = "path computation error: " .. tostring(computeError)
		elseif path.Status ~= Enum.PathStatus.Success then
			self.LastPathFailure = "PathfindingService returned " .. tostring(path.Status)
		end

		if computed and path.Status == Enum.PathStatus.Success then
			local waypoints = path:GetWaypoints()
			local blockedAt, currentWaypointIndex = nil, 1
			local blockedConnection = path.Blocked:Connect(function(waypointIndex)
				-- Path.Blocked can fire for a waypoint already behind the player. Ignore those;
				-- only a blocked waypoint at/ahead of our current position invalidates this route.
				if waypointIndex >= currentWaypointIndex then
					blockedAt = math.min(blockedAt or waypointIndex, waypointIndex)
				end
			end)
			local complete = true

			for index, waypoint in ipairs(waypoints) do
				currentWaypointIndex = index
				if not alive() then
					complete = false
					break
				end
				local waypointRadius = index == #waypoints and acceptedRadius or 3
				if (root.Position - waypoint.Position).Magnitude <= waypointRadius then
					continue
				end
				if waypoint.Action == Enum.PathWaypointAction.Jump then
					humanoid.Jump = true
				end
				humanoid:MoveTo(waypoint.Position)

				local distance = (root.Position - waypoint.Position).Magnitude
				-- Humanoid:MoveTo times out internally after about eight seconds. Re-issue the
				-- same waypoint before that timeout so long hive approaches do not stop halfway.
				local travelSpeed = math.max(4, humanoid.WalkSpeed)
				local startedAt = os.clock()
				local deadline = startedAt + math.clamp(distance / travelSpeed * 2.5 + 10, 12, 30)
				local nextMoveRefresh = startedAt + 6.5
				local lastProgressAt, bestDistance = startedAt, distance
				local stalled = false
				while alive()
					and (root.Position - waypoint.Position).Magnitude > waypointRadius
					and os.clock() < deadline
					and not (blockedAt and blockedAt >= index)
				do
					local now = os.clock()
					if now >= nextMoveRefresh then
						humanoid:MoveTo(waypoint.Position)
						nextMoveRefresh = now + 6.5
					end
					local currentDistance = (root.Position - waypoint.Position).Magnitude
					if currentDistance < bestDistance - 0.2 then
						bestDistance = currentDistance
						lastProgressAt = now
					elseif now - lastProgressAt >= 10 then
						stalled = true
						break
					end
					task.wait(0.05)
				end

				if not alive()
					or stalled
					or (blockedAt and blockedAt >= index)
					or (root.Position - waypoint.Position).Magnitude > waypointRadius + 2
				then
					if stalled then
						self.LastPathFailure = ("no movement progress at waypoint %d/%d"):format(index, #waypoints)
					elseif blockedAt and blockedAt >= index then
						self.LastPathFailure = ("path blocked ahead at waypoint %d (current %d)"):format(blockedAt, index)
					elseif alive() then
						self.LastPathFailure = ("waypoint %d was not reached"):format(index)
					else
						self.LastPathFailure = "movement was cancelled or the character changed"
					end
					complete = false
					break
				end
			end
			blockedConnection:Disconnect()

			if complete and alive() and (root.Position - position).Magnitude <= acceptedRadius then
				if self.MovementSerial == serial then
					self:CancelMovement()
				end
				return true
			end
		end

		if attempt < attempts and alive() then
			task.wait(0.2)
		end
	end

	local arrived = self:IsRunning(generation)
		and self.MovementSerial == serial
		and root.Parent ~= nil
		and humanoid.Health > 0
		and (root.Position - position).Magnitude <= acceptedRadius
		and not (interrupt and interrupt())
	if self.MovementSerial == serial then
		self:CancelMovement()
	end
	if not arrived and not self.LastPathFailure then
		self.LastPathFailure = "no usable path was completed"
	end
	return arrived
end

function App:MoveTo(position, generation, interrupt, arrivalRadius, preferNativePathfinding)
	if not self:IsRunning(generation) or (interrupt and interrupt()) then
		return false
	end
	local _, _, root = self:WaitCharacter(generation)
	if not root or typeof(position) ~= "Vector3" then
		return false
	end
	arrivalRadius = math.max(1, tonumber(arrivalRadius) or 4)
	if (root.Position - position).Magnitude <= arrivalRadius then
		return true
	end

	-- Hive claiming prioritizes Roblox's native pathfinder. If the navmesh cannot reach the
	-- hive approach, the map graph is the fallback and may use a real in-game cannon.
	local pathAttempts = preferNativePathfinding and 1 or 3
	if preferNativePathfinding then
		if self:PathfindTo(position, generation, arrivalRadius, interrupt, pathAttempts) then
			return true
		end
		if not self:IsRunning(generation) or (interrupt and interrupt()) then
			return false
		end
		local _, _, currentRoot = self:Character()
		if not currentRoot then
			return false
		end
		self:Log("Native pathfinding could not reach the hive approach; trying the in-game walking route")
	end

	-- Prefer the existing in-game route graph for long trips so official cannons and other
	-- ordinary in-game toys remain usable. Non-toy aerial shortcuts stay filtered out.
	if self.Config.movement == "Walk" then
		local offset = position - root.Position
		if Vector3.new(offset.X, 0, offset.Z).Magnitude >= 32 or math.abs(offset.Y) >= 7 then
			self:CancelMovement()
			local serial = self.MovementSerial
			if self:AtlasWalk(position, generation, serial, interrupt) then
				self.LastPathFailure = nil
				return true
			end
			if not self:IsRunning(generation) or self.MovementSerial ~= serial or (interrupt and interrupt()) then
				return false
			end
		end
	end

	-- Movement uses ordinary Humanoid controls and Roblox pathfinding. Callers such as hive
	-- claiming can request a smaller arrival radius so the final interaction check is reliable.
	return self:PathfindTo(position, generation, arrivalRadius, interrupt, pathAttempts)
end

function App:BossAlive(character, generation)
	local current, humanoid, root = self:Character()
	return self:IsRunning(generation) and current == character and humanoid ~= nil and root ~= nil
end

function App:WalkBossPoint(position, generation, radius, character, interrupt, continuous, token)
	character = character or select(1, self:Character())
	if not self:BossAlive(character, generation) then
		return false
	end
	if not continuous or self.Moving or self.MovementObjects then
		self:CancelMovement()
	else
		self.MovementSerial = (self.MovementSerial or 0) + 1
	end
	local serial = self.MovementSerial
	local _, humanoid, root = self:Character()
	local started, previous, stalled = os.clock(), root.Position, 0
	local limit = math.max(8, (root.Position - position).Magnitude / math.max(16, humanoid.WalkSpeed) + 4)
	local arrived, frame = false, 1 / 60
	while self:BossAlive(character, generation) and self.MovementSerial == serial and os.clock() - started < limit do
		if interrupt and interrupt() then
			break
		end
		if token and not token.Parent then
			arrived = true
			break
		end
		local delta = Vector3.new(position.X - root.Position.X, 0, position.Z - root.Position.Z)
		local distance = delta.Magnitude
		if distance < (radius or 8) then
			arrived = true
			break
		end
		local direction = delta.Unit
		if token then
			-- Limit the final step to the remaining distance at low frame rates.
			local stride = humanoid.WalkSpeed * frame * 2
			if stride > distance then
				direction = Vector3.new(delta.X / stride, 0, delta.Z / stride)
			end
		end
		humanoid:Move(direction, false)
		local elapsed = Services.RunService.PreRender:Wait()
		frame = math.clamp(tonumber(elapsed) or 1 / 60, 1 / 60, 0.15)
		if os.clock() - started > 0.2 and (root.Position - previous).Magnitude < 0.1 then
			stalled += tonumber(elapsed) or 1 / 60
			if stalled > 0.1 then
				break
			end
		else
			previous, stalled = root.Position, 0
		end
	end
	if self.MovementSerial == serial and (not continuous or not arrived) then
		humanoid:Move(Vector3.zero, false)
	end
	return arrived and self:BossAlive(character, generation)
end

function App:BossPause(seconds, generation, character, interrupt)
	local deadline = os.clock() + seconds
	while self:BossAlive(character, generation) and os.clock() < deadline do
		if interrupt and interrupt() then
			return false
		end
		Services.RunService.Heartbeat:Wait()
	end
	return self:BossAlive(character, generation)
end

function App:BabyLoveFresh()
	if not self.BuffTile then
		local ok, module = pcall(function()
			return require(Storage.Gui.TileDisplay.BuffTile)
		end)
		if ok then
			self.BuffTile = module
		end
	end
	if not self.BuffTile then
		return false
	end
	local ok, started = pcall(self.BuffTile.GetBuffInfo, "Baby Love")
	return ok and Logic.babyFresh(started, os.time())
end

-- Baby Love before a boss, as one sub-task with its own limit (SUBTASK_BUDGETS.babylove, v3 scheduler time limits).
function App:AcquireBabyLove(name, fieldName, generation, character)
	if not self.Config.babylove or self:BabyLoveFresh() then
		return true
	end
	local outer = self.SubTask
	self.SubTask = "babylove"
	local ok, result = pcall(self.FetchBabyLove, self, name, fieldName, generation, character)
	if self.SubTask == "babylove" then
		self.SubTask = outer
	end
	if not ok then
		error(result, 0)
	end
	return result
end

function App:FetchBabyLove(name, fieldName, generation, character)
	local fields = workspace:FindFirstChild("FlowerZones")
	local field = fields and fields:FindFirstChild(fieldName)
	if not field or not self:GoToField(field, generation) then
		return false
	end
	local deadline = os.clock() + 120
	while self:BossAlive(character, generation) and os.clock() < deadline do
		if self:BabyLoveFresh() then
			return true
		end
		self:SetStatus("Getting Baby Love for " .. name)
		self:AtlasFarmStep(field, generation, { character = character, priorityIcon = "1472256444" })
	end
	self:SetStatus("Baby Love unavailable; boss postponed")
	return false
end

function App:OwnHive()
	local platforms = workspace:FindFirstChild("HivePlatforms")
	for _, hive in ipairs(platforms and platforms:GetChildren() or {}) do
		local owner = hive:FindFirstChild("PlayerRef")
		if owner and owner.Value == Player then
			return hive
		end
	end
	return nil
end

-- Straight-line hive approach for the open spawn-to-hive aisle. PathfindingService can
-- produce short waypoint chains on the hive pad's navigation seam; each tiny segment makes
-- the avatar stop/restart. Use one normal Humanoid:MoveTo target first, refresh it before the
-- engine's MoveTo timeout, and fall back to native pathfinding only if direct walking stalls.
function App:WalkToHiveApproach(position, generation, arrivalRadius)
	if typeof(position) ~= "Vector3" or not self:IsRunning(generation) then
		return false
	end
	local character, humanoid, root = self:WaitCharacter(generation)
	if not character or not humanoid or not root then
		self.LastPathFailure = "character is not available for hive approach"
		return false
	end

	self:CancelMovement()
	local serial = self.MovementSerial
	local radius = tonumber(arrivalRadius) or 2.25
	local function alive()
		return self:IsRunning(generation)
			and self.MovementSerial == serial
			and character == Player.Character
			and root.Parent ~= nil
			and humanoid.Parent ~= nil
			and humanoid.Health > 0
	end
	local function distance()
		local offset = root.Position - position
		return Vector3.new(offset.X, 0, offset.Z).Magnitude
	end

	local initialDistance = distance()
	if initialDistance <= radius then
		return true
	end

	local started = os.clock()
	local walkSpeed = math.max(8, tonumber(humanoid.WalkSpeed) or 16)
	local deadline = started + math.clamp(initialDistance / walkSpeed * 1.8 + 4, 7, 18)
	local nextRefresh = started + 5.5
	local bestDistance, lastProgressAt = initialDistance, started
	local refreshedAfterStall = false
	local directArrived = false

	humanoid:MoveTo(position)
	while alive() and os.clock() < deadline do
		local now = os.clock()
		local currentDistance = distance()
		if currentDistance <= radius then
			directArrived = true
			break
		end

		-- A single long MoveTo is smoother than stopping at every 6-stud path waypoint.
		-- Refresh at 5.5 s so the engine's internal MoveTo timeout cannot cancel it.
		if now >= nextRefresh then
			humanoid:MoveTo(position)
			nextRefresh = now + 5.5
		end

		if currentDistance < bestDistance - 0.35 then
			bestDistance, lastProgressAt = currentDistance, now
		elseif now - lastProgressAt >= 3.5 then
			if not refreshedAfterStall then
				humanoid:MoveTo(position)
				refreshedAfterStall = true
				lastProgressAt = now
			else
				self.LastPathFailure = "direct hive walk stalled before reaching the pad"
				break
			end
		end
		task.wait(0.1)
	end

	if alive() and distance() <= radius + 0.5 then
		directArrived = true
	end
	if directArrived then
		if self.MovementSerial == serial then
			humanoid:MoveTo(root.Position)
			humanoid:Move(Vector3.zero, false)
		end
		self.LastPathFailure = nil
		return true
	end

	if self.MovementSerial == serial then
		self:CancelMovement()
	end
	if not self:IsRunning(generation) then
		return false
	end

	-- Only invoke the waypoint pathfinder after the direct aisle walk actually stalls.
	local ok = self:PathfindTo(position, generation, radius, nil, 1)
	if not ok and not self.LastPathFailure then
		self.LastPathFailure = "direct walk and native pathfinding both failed"
	end
	return ok
end

function App:ClaimHive(generation)
	if self:OwnHive() then
		return true
	end
	self:SetStatus("Finding the nearest available hive")
	local platforms = workspace:FindFirstChild("HivePlatforms")
	local loadDeadline = os.clock() + 6
	while not platforms and self:IsRunning(generation) and os.clock() < loadDeadline do
		task.wait(0.25)
		platforms = workspace:FindFirstChild("HivePlatforms")
	end
	if not platforms then
		self:SetStatus("Hive platforms have not loaded")
		return false
	end

	local _, _, initialRoot = self:WaitCharacter(generation)
	if not initialRoot then
		self:SetStatus("Waiting for character before claiming hive")
		return false
	end

	local function scanCandidates()
		local found = {}
		for _, hive in ipairs(platforms:GetChildren()) do
			local owner = hive:FindFirstChild("PlayerRef")
			local reference = hive:FindFirstChild("Hive")
			local platform = hive:FindFirstChild("Platform")
			local id = reference and reference.Value and reference.Value:FindFirstChild("HiveID")
			if owner and owner.Value == nil and platform and platform:IsA("BasePart") and id and id.Value ~= nil then
				found[#found + 1] = {
					hive = hive, owner = owner, platform = platform, id = id,
					distance = (initialRoot.Position - platform.Position).Magnitude,
				}
			end
		end
		table.sort(found, function(a, b) return a.distance < b.distance end)
		return found
	end

	local candidates = scanCandidates()
	local slotDeadline = os.clock() + 3
	while #candidates == 0 and self:IsRunning(generation) and os.clock() < slotDeadline do
		task.wait(0.2)
		platforms = workspace:FindFirstChild("HivePlatforms") or platforms
		candidates = scanCandidates()
	end

	if #candidates == 0 then
		self:SetStatus("No unclaimed hive is currently available")
		return false
	end

	local function horizontalDistance(root, platform)
		return Vector3.new(root.Position.X - platform.Position.X, 0, root.Position.Z - platform.Position.Z).Magnitude
	end

	local function claimIfClose(candidate)
		local _, _, root = self:Character()
		if not root or horizontalDistance(root, candidate.platform) > 9 then
			return false
		end
		for attempt = 1, 5 do
			if not self:IsRunning(generation) then
				return false
			end
			if self:OwnHive() then
				return true
			end
			if candidate.owner.Value ~= nil then
				self:Log("That hive was claimed by another player")
				return false
			end

			local sent, result = self:Remote("ClaimHive", candidate.id.Value)
			if not sent then
				self:Log("Hive claim request failed: " .. tostring(result))
				return false
			end
			local deadline = os.clock() + 0.7
			repeat
				if self:OwnHive() then
					self:SetStatus("Hive claimed")
					return true
				end
				if candidate.owner.Value ~= nil then
					break
				end
				task.wait(0.1)
			until not self:IsRunning(generation) or os.clock() >= deadline
		end
		local claimed = self:OwnHive() ~= nil
		if not claimed then
			self:Log("Hive claim requests were sent, but the server did not assign this hive")
		end
		return claimed
	end

	for _, candidate in ipairs(candidates) do
		if not self:IsRunning(generation) then
			return false
		end
		if self:OwnHive() then
			return true
		end
		if candidate.owner.Value ~= nil or not candidate.platform.Parent then
			continue
		end

		local _, _, root = self:Character()
		if not root then
			return false
		end
		local platform = candidate.platform
		local towardPlayer = Vector3.new(
			root.Position.X - platform.Position.X,
			0,
			root.Position.Z - platform.Position.Z
		)
		if towardPlayer.Magnitude < 0.1 then
			towardPlayer = Vector3.new(platform.CFrame.LookVector.X, 0, platform.CFrame.LookVector.Z)
		end
		if towardPlayer.Magnitude < 0.1 then
			towardPlayer = Vector3.new(0, 0, -1)
		end
		towardPlayer = towardPlayer.Unit
		local side = Vector3.new(-towardPlayer.Z, 0, towardPlayer.X)

		-- Try the player's side first, then the two sides and the far side. A single target
		-- can be blocked by a hive model, decoration or an awkward navmesh edge.
		local directions = { towardPlayer, side, -side, -towardPlayer }
		-- Aim inside the outer edge of the pad, with enough margin that the final
		-- MoveTo tolerance cannot leave the player just outside the server's 9-stud claim range.
		local approachRadius = math.clamp(math.max(platform.Size.X, platform.Size.Z) * 0.3, 3.5, 5.0)

		for directionIndex, direction in ipairs(directions) do
			if not self:IsRunning(generation) or candidate.owner.Value ~= nil then
				break
			end
			local _, _, currentRoot = self:Character()
			if not currentRoot then
				return false
			end
			if horizontalDistance(currentRoot, platform) <= 9 and claimIfClose(candidate) then
				return true
			end

			-- Raycast the actual floor/pad surface at this approach point. Keeping the old
			-- root Y could leave the target below or above a slightly raised hive pad, which
			-- makes the pathfinder stop on the grass just short of the claim radius.
			local approachX = platform.Position.X + direction.X * approachRadius
			local approachZ = platform.Position.Z + direction.Z * approachRadius
			local rayParams = RaycastParams.new()
			rayParams.FilterType = Enum.RaycastFilterType.Exclude
			rayParams.FilterDescendantsInstances = { Player.Character }
			rayParams.IgnoreWater = true
			local rayOrigin = Vector3.new(approachX, math.max(currentRoot.Position.Y, platform.Position.Y) + 24, approachZ)
			local ground = workspace:Raycast(rayOrigin, Vector3.new(0, -80, 0), rayParams)
			local _, approachHumanoid, approachRoot = self:Character()
			local approachY = currentRoot.Position.Y
			if ground and approachHumanoid and approachRoot then
				approachY = ground.Position.Y + approachHumanoid.HipHeight + approachRoot.Size.Y * 0.5
			end
			local approach = Vector3.new(approachX, approachY, approachZ)
			self:SetStatus(("Walking to nearest hive (%d studs, route %d/4)"):format(
				math.floor((currentRoot.Position - approach).Magnitude), directionIndex
			))
			self.LastPathFailure = nil

			-- The spawn-to-hive aisle is open and flat on normal maps. Use one continuous
			-- Humanoid:MoveTo first; pathfinding is only the fallback when the direct walk stalls.
			local reached = self:WalkToHiveApproach(approach, generation, 1.75)
			local _, _, arrivedRoot = self:Character()
			if arrivedRoot and horizontalDistance(arrivedRoot, platform) <= 9 then
				if claimIfClose(candidate) then
					self:SetStatus("Hive claimed")
					return true
				end
			elseif not reached then
				local reason = self.LastPathFailure or "walking route did not reach the approach point"
				self:Log("Hive approach route " .. directionIndex .. " failed: " .. tostring(reason))
			end
		end
	end

	if self:OwnHive() then
		self:SetStatus("Hive claimed")
		return true
	end
	self:SetStatus("Could not reach or claim an available hive; check the log for route details")
	return false
end

function App:MonsterLevel(monster)
	local value = monster and monster:FindFirstChild("Level")
	return value and tonumber(value.Value) or tonumber(monster and monster.Name:match("%d+")) or 0
end

function App:FindMonster(name, requireHumanoid)
	local monsters = workspace:FindFirstChild("Monsters")
	for _, monster in ipairs(monsters and monsters:GetChildren() or {}) do
		local humanoid = monster:FindFirstChildOfClass("Humanoid")
		if monster.Name:find(name, 1, true)
			and (humanoid and humanoid.Health > 0 or not humanoid and not requireHumanoid)
			and self:Position(monster)
		then
			return monster
		end
	end
	return nil
end

function App:FindViciousThorn(expectedField)
	local particles = workspace:FindFirstChild("Particles")
	local thorns = particles and particles:FindFirstChild("WTs")
	for _, thorn in ipairs(thorns and thorns:GetChildren() or {}) do
		if thorn.Name == "WaitingThorn" and thorn:IsA("BasePart") then
			local retryAt = self.ViciousThornRetry and self.ViciousThornRetry[thorn]
			local field = self:Field(thorn.Position)
			if self:FieldAllowed(field) and (not expectedField or field == expectedField) then
				if expectedField or not retryAt or os.clock() >= retryAt then
					return thorn, field
				end
			end
		end
	end
	return nil
end

-- Find the exact Vicious Bee a searcher reported, rather than accepting a different local bee.
-- The searcher report includes level, gifted state and field; these are all checked where available.
function App:FindReportedVicious(take)
	if type(take) ~= "table" or take.kind ~= "vic" then
		return nil
	end
	local monsters = workspace:FindFirstChild("Monsters")
	local zones = workspace:FindFirstChild("FlowerZones")
	local expectedField = type(take.field) == "string" and zones and zones:FindFirstChild(take.field) or nil
	for _, monster in ipairs(monsters and monsters:GetChildren() or {}) do
		if monster.Name:find("Vicious Bee", 1, true) then
			local level = self:MonsterLevel(monster)
			local gifted = monster.Name:find("Gifted", 1, true) ~= nil
			local position = self:Position(monster)
			local field = position and self:Field(position, true) or nil
			if not field and expectedField then
				field = expectedField
			end
			local levelMatches = take.lvl == nil or level == take.lvl
			local giftedMatches = gifted == (take.gifted == true)
			local fieldMatches = not expectedField or field == expectedField
			local humanoid = monster:FindFirstChildOfClass("Humanoid")
			if levelMatches and giftedMatches and fieldMatches and field and position and humanoid then
				return monster, field, level, gifted, humanoid
			end
		end
	end
	return nil
end

function App:FindVicious(expectedField, unfiltered)
	local monsters = workspace:FindFirstChild("Monsters")
	local best, bestField, bestLevel, bestGifted, bestPriority, bestLevelPriority
	for _, monster in ipairs(monsters and monsters:GetChildren() or {}) do
		if monster.Name:find("Vicious Bee", 1, true) and not self.Completed[monster] then
			local humanoid = monster:FindFirstChildOfClass("Humanoid")
			local gifted, level = monster.Name:find("Gifted", 1, true) ~= nil, self:MonsterLevel(monster)
			local field = self:Field(self:Position(monster), true)
			local details = { level = level, gifted = gifted }
			local priority = Logic.targetPriority(self.Config, "vic", details)
			local levelPriority = Logic.vicLevelPriority(self.Config, level)
			if
				humanoid
				and humanoid.Health > 0
				and self:FieldAllowed(field)
				and (not expectedField or field == expectedField)
				and (unfiltered or Logic.vicAllowed(self.Config, level, gifted)
					or Logic.isStarPriorityTarget(self.Config, "vic", details))
				and (not best or priority > bestPriority
					or (priority == bestPriority and levelPriority > bestLevelPriority)
					or (priority == bestPriority and levelPriority == bestLevelPriority and level > bestLevel))
			then
				best, bestField, bestLevel, bestGifted = monster, field, level, gifted
				bestPriority, bestLevelPriority = priority, levelPriority
			end
		end
	end
	if expectedField then
		return best, bestField, bestLevel, bestGifted
	end
	local thorn, thornField = self:FindViciousThorn(bestField)
	return best, bestField or thornField, bestLevel, bestGifted, thorn
end

function App:WebhookURL(category)
	category = category or "general"
	local key = WebhookConfigKeys[category]
	local url = key and discordWebhook(self.Config[key]) or ""
	if url and url ~= "" then
		return url
	end
	-- Preserve the old single-webhook setup: Vicious and hourly reports fall back to `hook`.
	-- Other categories stay isolated so a dedicated webhook never cross-posts unexpectedly.
	if category == "vic" or category == "report" or category == "general" then
		return discordWebhook(self.Config.hook) or ""
	end
	return ""
end

function App:Webhook(payload, category)
	local url = self:WebhookURL(category or "general")
	if not url or url == "" then
		return false
	end
	payload.username = "BubbleHop"
	payload.allowed_mentions = payload.allowed_mentions or { parse = {} }
	payload.avatar_url = "https://dashboard.bubblevichop.party/icon.png"
	local response = self:Request({
		Url = url,
		Method = "POST",
		Headers = { ["Content-Type"] = "application/json" },
		Body = Http:JSONEncode(payload),
	})
	return response ~= nil and response.StatusCode >= 200 and response.StatusCode < 300
end

-- Category-specific activity notifications. A blank category URL disables that category,
-- except Vicious/hourly which retain the legacy `hook` fallback for existing configurations.
function App:SendEventWebhook(category, title, fields)
	if category == "planters" and self.Config.pl.planterWebhookEvents ~= true then
		return false
	end
	if self:WebhookURL(category) == "" then
		return false
	end
	local displayFields = {}
	for name, value in pairs(type(fields) == "table" and fields or {}) do
		local kind = type(value)
		if kind == "string" or kind == "number" or kind == "boolean" then
			local rendered
			if kind == "boolean" then
				rendered = value and "Yes" or "No"
			elseif kind == "number" and tostring(name):lower():find("duration", 1, true) then
				rendered = ("%.1f s"):format(math.max(0, value))
			else
				rendered = tostring(value)
			end
			displayFields[#displayFields + 1] = { name = tostring(name):sub(1, 256), value = rendered:sub(1, 1024), inline = true }
		end
	end
	table.sort(displayFields, function(a, b) return a.name < b.name end)
	while #displayFields > 25 do
		table.remove(displayFields)
	end
	local colors = { spr = 0xD6B32A, wnd = 0x6DAAF5, mon = 0xE67E22, boss = 0x9B59B6, planters = 0x2ECC71 }
	local payload = {
		embeds = {{
			title = tostring(title or "BubbleHop event"):sub(1, 256),
			description = ("**%s** · %s"):format(Player.Name, game.JobId ~= "" and ("Server `" .. game.JobId .. "`") or "server unknown"),
			color = colors[category] or 0x7289DA,
			fields = displayFields,
			timestamp = os.date("!%Y-%m-%dT%H:%M:%SZ"),
			footer = { text = "BubbleHop • " .. tostring(category) .. " notifications" },
		}},
		allowed_mentions = { parse = {} },
	}
	task.spawn(function()
		local ok, sent = pcall(self.Webhook, self, payload, category)
		if not ok or not sent then
			pcall(self.Log, self, tostring(category) .. " webhook failed")
		end
	end)
	return true
end

-- Average Stingers per hour for the current farming session. Uses session totals, including
-- delayed inventory reconciliation, divided by elapsed wall-clock time since the session began.
function App:SessionStingersPerHour()
	local session = self.Stats and self.Stats.s or {}
	local started = tonumber(session.start) or os.time()
	local elapsed = math.max(1, os.time() - started)
	local total = math.max(0, tonumber(session.stingers) or 0)
	return total * 3600 / elapsed
end

-- Clears the current farming session so the Vicious kills and Stingers/hour start fresh.
-- Lifetime totals, settings, webhook configuration, and movement state are deliberately preserved.
function App:ResetSessionStats()
	if type(self.Stats) ~= "table" then
		return false
	end

	-- Flush the current session's elapsed runtime before replacing its counters.
	if self.Running then
		self:Save()
	end

	-- Establish a fresh inventory baseline so rewards from before this reset are not counted
	-- as new-session Stingers. Discard delayed-reward bookkeeping from the old session as well.
	local currentStingers
	local inventoryOK, inventory = pcall(function()
		return self:Inventory(true)
	end)
	if inventoryOK and type(inventory) == "table" then
		currentStingers = tonumber(inventory.Stinger)
	end

	local now = os.time()
	self.Stats.s = self:NewSession()
	self.Stats.sessionLastActive = now
	self.Stats.hourly = { at = now, sid = self.Stats.s.id }
	self.Stats.pendingVicWebhook = {}
	self.Stats.stingerLateUntil = nil
	self.Stats.stingerLateKills = nil
	self.Stats.stingerSeen = currentStingers
	self.NextFreshStingers = 0
	self.ActiveClock = os.clock()

	self:Save()
	self:RefreshControls()
	self:Log("Session statistics reset; lifetime totals and settings were preserved")
	self:SetStatus("Session statistics reset")
	return true
end

-- Immediate Discord notification for each confirmed Vicious defeat. `stingers` is nil when
-- the game has not replicated the reward yet; ReconcileStingers sends a second message later.
function App:SendViciousWebhook(level, gifted, stingers, late, note, fieldName)
	if self:WebhookURL("vic") == "" then
		return false
	end
	local session = self.Stats.s or {}
	local average = self:SessionStingersPerHour()
	local giftedText = type(gifted) == "boolean" and (gifted and "Yes" or "No") or tostring(gifted or "Unknown")
	local stingerText
	if type(stingers) == "number" and stingers > 0 then
		stingerText = (late and "+%d (received late)" or "+%d received now"):format(stingers)
	else
		stingerText = "Pending — inventory has not updated yet"
	end
	local description = ("**%s** defeated a Vicious Bee."):format(Player.Name)
	if note and note ~= "" then
		description = description .. "\n" .. note
	end
	local embed = {
		title = late and "🟢 Vicious Bee reward confirmed" or (gifted == true and "💜 Gifted Vicious Bee defeated" or "🐝 Vicious Bee defeated"),
		description = description,
		color = gifted == true and 0xB56AE8 or 0xE34B4B,
		fields = {
			{ name = "Level", value = tostring(level or "Unknown"), inline = true },
			{ name = "Gifted", value = giftedText, inline = true },
			{ name = "Field", value = tostring(fieldName or "Unknown"), inline = true },
			{ name = "Stingers", value = stingerText, inline = true },
			{ name = "Average Stingers / hour", value = ("%.1f"):format(average), inline = true },
			{ name = "Session kills", value = tostring(tonumber(session.kills) or 0), inline = true },
			{ name = "Session Stingers", value = tostring(tonumber(session.stingers) or 0), inline = true },
		},
		timestamp = os.date("!%Y-%m-%dT%H:%M:%SZ"),
		footer = { text = "BubbleHop • Vicious Bee tracker" },
	}
	local payload = { embeds = { embed }, allowed_mentions = { parse = {} } }
	task.spawn(function()
		local ok, sent = pcall(self.Webhook, self, payload, "vic")
		if not ok or not sent then
			pcall(self.Log, self, "Vicious kill webhook failed")
		end
	end)
	return true
end

function App:RecordLoot(kind, before)
	local items = self.Stats.s.loot[kind]
	if type(items) ~= "table" then
		items = {}
		self.Stats.s.loot[kind] = items
	end
	local gained = {}
	for name, count in pairs(self:Inventory(true)) do
		local delta = type(count) == "number" and math.max(0, count - (tonumber(before[name]) or 0)) or 0
		if delta > 0 then
			items[name] = Logic.number(items[name], 0, 0) + delta
			gained[name] = delta
		end
	end
	self.RecentLoot = self.RecentLoot or {}
	self.RecentLoot[kind] = gained
	return gained
end

function App:ReportEmbed()
	local session = self.Stats.s
	local rarities = {}
	for _, rarity in ipairs({
		"Supreme",
		"Legendary",
		"Epic",
		"Epic+",
		"Gummy",
		"Moon",
		"Rare",
		"Basic",
		"Festive",
		"Unknown",
	}) do
		local count = tonumber(session.srar[rarity]) or 0
		if count > 0 then
			rarities[#rarities + 1] = count .. " " .. rarity
		end
	end
	local totals = {}
	for _, items in pairs(session.loot) do
		for name, amount in pairs(items) do
			local key = name:lower():gsub("[^%a]", "")
			if
				key ~= "honey"
				and key ~= "royaljelly"
				and key ~= "royaljellies"
				and key ~= "treat"
				and key ~= "treats"
				and key ~= "stinger"
				and key ~= "stingers"
				and type(amount) == "number"
				and amount > 0
			then
				totals[name] = (totals[name] or 0) + amount
			end
		end
	end
	local names = {}
	for name in pairs(totals) do
		names[#names + 1] = name
	end
	table.sort(names)
	local fields = {
		{
			name = "🐝 Vicious Bee kills",
			value = ("**%d** · +%d stingers"):format(session.kills, session.stingers),
			inline = true,
		},
		{ name = "🌪️ Windy Bees found", value = tostring(session.windyFound or 0), inline = true },
		{ name = "🐤 Mondo Chick kills", value = tostring(session.mondo), inline = true },
		{
			name = "🌱 Sprouts farmed",
			value = "**"
				.. session.sprouts
				.. "**"
				.. (#rarities > 0 and " (" .. table.concat(rarities, ", ") .. ")" or ""),
			inline = false,
		},
	}
	local lines, size = {}, 0
	local function flush()
		if #lines > 0 then
			fields[#fields + 1] = {
				name = #fields == 4 and "🎁 Loot" or "🎁 Loot continued",
				value = table.concat(lines, "\n"),
				inline = false,
			}
			lines, size = {}, 0
		end
	end
	for _, name in ipairs(names) do
		local definition = self.EggTypes and self.EggTypes[name]
		local display = type(definition) == "table" and definition.DisplayName or name:gsub("(%l)(%u)", "%1 %2")
		local line = display .. " × **" .. math.floor(totals[name]) .. "**"
		if size + #line + 1 > 1000 then
			flush()
		end
		lines[#lines + 1], size = line, size + #line + 1
	end
	flush()
	if #fields == 4 then
		fields[5] = { name = "🎁 Loot", value = "No items collected yet.", inline = false }
	end
	return {
		title = "📊 Hourly Farming Report",
		description = "**" .. Player.Name .. "** · Farming since <t:" .. session.start .. ":t>",
		color = 7241983,
		fields = fields,
		footer = { text = "BubbleHop • Totals since this farming session began" },
		timestamp = os.date("!%Y-%m-%dT%H:%M:%SZ"),
	}
end

function App:Event(kind, title, fields)
	if kind ~= "vic" then
		self:SendEventWebhook(kind, title, fields)
	end
	if self.Config.nobackend then
		if self.RecentLoot then
			self.RecentLoot[kind] = nil
		end
		self:Save()
		return
	end
	fields = fields or {}
	local event = {
		id = Http:GenerateGUID(false),
		sid = self.Stats.s.id,
		job = self.Job,
		k = kind,
		at = os.time(),
		items = self.RecentLoot and self.RecentLoot[kind] or {},
		gift = fields.Gifted == true,
		lvl = tonumber(fields.Level) or 0,
		n = kind == "wnd" and math.max(1, tonumber(fields.Levels) or 1) or 1,
		r = kind == "spr" and type(fields.Rarity) == "string" and fields.Rarity or nil,
	}
	if self.RecentLoot then
		self.RecentLoot[kind] = nil
	end
	table.insert(self.Dashboard.events, event)
	while #self.Dashboard.events > 50 do
		table.remove(self.Dashboard.events, 1)
	end
	self:Write(self.Prefix .. ".events.json", self.Dashboard.events)

	self:Save()
end

function App:Report(scheduled)
	if self.ReportInFlight or self:WebhookURL("report") == "" then
		return false
	end
	local now, session = os.time(), self.Stats.s
	local window = self.Stats.hourly
	if type(window) ~= "table" or window.sid ~= session.id or type(window.at) ~= "number" or window.at > now then
		self.Stats.hourly = { at = now, sid = session.id }
		self:Save()
		window = self.Stats.hourly
		if scheduled then
			return false
		end
	end
	if scheduled and (now - window.at < 3600 or now < (self.NextReportAttempt or 0)) then
		return false
	end
	if scheduled then
		self.NextReportAttempt = now + 30
	end
	local payload = { embeds = { self:ReportEmbed() }, allowed_mentions = { parse = {} } }
	local uid = tostring(self.Config.uid or ""):match("^%s*(%d+)%s*$")
	if scheduled and uid and #uid >= 15 and #uid <= 22 then
		payload.content = "<@" .. uid .. ">"
		payload.allowed_mentions.users = { uid }
	end
	self.ReportInFlight = true
	local ok, sent = pcall(self.Webhook, self, payload, "report")
	self.ReportInFlight = false
	if ok and sent then
		if scheduled then
			window.at = now
		end
		self:Save()
	end
	self:Log(ok and sent and (scheduled and "Hourly report sent" or "Report sent") or "Report failed")
	return ok and sent or false
end

-- The Vicious Bee creates a WarningDisk before the spike appears. The game then adds
-- the actual spike as a direct child of Workspace.Particles named "Thorn". Track both:
-- the disk gives an early warning, while the Thorn keeps the danger active after the
-- disk vanishes. Do not match Particles.Vicious.Thorn (the bee's decorative body parts).
function App:ViciousSpikes()
	local now = os.clock()
	if now < (self.NextViciousSpikeScan or 0) then
		return self.ViciousSpikeHazards or {}
	end
	self.NextViciousSpikeScan = now + 0.05
	local active = self.ViciousSpikePositions or {}
	self.ViciousSpikePositions = active
	local particles = workspace:FindFirstChild("Particles")
	if particles then
		-- Descendant events catch short-lived warning disks and the direct-child Thorn without
		-- rescanning the complete effects tree on every combat frame.
		local tracker = self.ViciousWarningTracker
		if not tracker or tracker.folder ~= particles then
			tracker = { folder = particles, disks = {}, spikes = {} }
			self.ViciousWarningTracker = tracker
			local function consider(instance)
				if not instance or not instance:IsA("BasePart") then
					return
				end
				if instance.Name == "WarningDisk" then
					tracker.disks[instance] = true
				elseif instance.Name == "Thorn" and instance.Parent == particles then
					-- The inspector found Workspace.Particles.Thorn (MeshPart), distinct
					-- from Workspace.Particles.Vicious.Thorn (bee decoration).
					tracker.spikes[instance] = true
				end
			end
			for _, descendant in ipairs(particles:GetDescendants()) do
				consider(descendant)
			end
			self:Connect(particles.DescendantAdded, function(descendant)
				consider(descendant)
				task.defer(function()
					if descendant.Parent then
						consider(descendant)
					end
				end)
			end)
			self:Connect(particles.DescendantRemoving, function(descendant)
				tracker.disks[descendant] = nil
				tracker.spikes[descendant] = nil
			end)
		end

		for part in pairs(tracker.disks) do
			if part.Parent and part.Name == "WarningDisk" then
				local diameter = math.max(part.Size.X, part.Size.Z)
				-- Vicious warning circles are small; ignore the much larger Coconut Crab disks.
				if diameter >= 3 and diameter <= 30 then
					active[part] = {
						position = part.Position,
						radius = diameter * 0.5 + 3,
						expires = now + 2,
					}
				else
					active[part] = nil
				end
			else
				tracker.disks[part] = nil
			end
		end

		for spike in pairs(tracker.spikes) do
			if spike.Parent == particles and spike.Name == "Thorn" then
				-- Keep the physical spike unsafe even after its WarningDisk is removed.
				-- Use its X/Z footprint, not its tall Y dimension, for ground navigation.
				local footprint = math.max(spike.Size.X, spike.Size.Z)
				active[spike] = {
					position = spike.Position,
					radius = footprint * 0.5 + 3.5,
					expires = now + 1.25,
				}
			else
				tracker.spikes[spike] = nil
			end
		end
	end

	local hazards = {}
	for part, warning in pairs(active) do
		if now < warning.expires then
			hazards[#hazards + 1] = warning
		else
			active[part] = nil
		end
	end
	self.ViciousSpikeHazards = hazards
	return hazards
end

local VICIOUS_COMBAT_ICONS = { ["1442700745"] = true, ["1629649299"] = true }

-- Walks into the field for a Walk fight. With the bee's position (near), it heads for a safe spot 14 studs from the
-- bee on this player's side, so it goes straight to the fight instead of the field corner nearest the player.
local VICIOUS_STANDOFF = 14 -- inside the bee's 20-stud targeting range, outside its 4.5-stud attack and its lunge
function App:ApproachViciousField(field, generation, near, interrupt)
	local _, _, root = self:Character()
	if not root then
		return false
	end
	if self:Field(root.Position) == field and math.abs(root.Position.Y - field.Position.Y) < 12 then
		return true
	end
	local hazards = self:Hazards()
	for _, hazard in ipairs(self:ViciousSpikes()) do
		hazards[#hazards + 1] = hazard
	end
	local best, distance
	if near then
		for i = 0, 7 do
			local angle = i * math.pi / 4
			local point = Vector3.new(near.X + math.cos(angle) * VICIOUS_STANDOFF, field.Position.Y + 3,
				near.Z + math.sin(angle) * VICIOUS_STANDOFF)
			local inside = field.CFrame:PointToObjectSpace(point)
			local d = (point - root.Position).Magnitude
			if math.abs(inside.X) <= field.Size.X / 2 - 3 and math.abs(inside.Z) <= field.Size.Z / 2 - 3
				and (not distance or d < distance) and self:SafePosition(point, nil, hazards)
			then
				best, distance = point, d
			end
		end
	end
	for _, point in ipairs(best == nil and self:BossFieldPoints(field) or {}) do
		local d = (point - (near or root.Position)).Magnitude
		if (not distance or d < distance) and self:SafePosition(point, nil, hazards) then
			best, distance = point, d
		end
	end
	if not best then
		if not (interrupt and interrupt()) then
			self.LastViciousApproachFailure = "no safe approach point in the field"
			self:Log(("Vicious approach failed at %s: no safe point was available"):format(field.Name))
		end
		return false
	end
	self.LastPathFailure = nil
	local arrived = self:MoveTo(best, generation, function()
		return (interrupt and interrupt()) or not self:SafePosition(best, nil, self:ViciousSpikes())
	end)
	if not arrived and not (interrupt and interrupt()) then
		local reason = tostring(self.LastPathFailure or "path ended before the approach point")
		self.LastViciousApproachFailure = reason
		self:Log(("Vicious approach failed at %s: %s"):format(field.Name, reason:sub(1, 180)))
	end
	return arrived
end

function App:ViciousWalkStep(field, generation, monster, enemy, myHumanoid, position, recovering, interrupt)
	local health = myHumanoid.Health / math.max(myHumanoid.MaxHealth, 1)
	recovering = health < (recovering and 0.65 or 0.35)
	self:AtlasFarmStep(field, generation, {
		avoid = self.ViciousSpikes,
		origin = Vector3.new(position.X, field.Position.Y, position.Z),
		range = 30,
		combatIcons = VICIOUS_COMBAT_ICONS,
		priorityIcon = "2319083910", -- Impale
		recovering = recovering,
		skipFieldApproach = true,
		interrupt = function()
			return (interrupt and interrupt()) or not monster.Parent or enemy.Health <= 0
				or (not recovering and myHumanoid.Health / math.max(myHumanoid.MaxHealth, 1) < 0.35)
		end,
	})
	return recovering
end

-- Oil: x1.2 bee and player movespeed for 10 minutes (EggTypes.Oil). Checked live on the test account:
-- PlayerActivesCommand { Name = "Oil" } uses one, and BuffTile.GetBuffInfo("Oil") returns its start time.
local OIL_SECONDS = 600
function App:OilRemaining()
	local ok, started = pcall(function()
		if not self.BuffTile then
			self.BuffTile = require(Storage.Gui.TileDisplay.BuffTile)
		end
		return self.BuffTile.GetBuffInfo("Oil")
	end)
	if not ok then
		return nil
	end
	if type(started) ~= "number" then
		return 0
	end
	return math.max(0, OIL_SECONDS - (os.time() - started))
end

-- Fight loops can run every frame. Sample the buff at most once a second and give activation time to replicate.
function App:UseOil(activity)
	if not self.Config.autooil or self.Config.oiltasks[activity] ~= true then
		return false
	end
	local nowClock, nowUnix = os.clock(), os.time()
	if nowClock < (self.NextOilCheck or 0) then
		return false
	end
	-- One shared cooldown for every selected activity. Persist it so a server hop or script reload
	-- cannot consume another Oil while the previous 10-minute effect should still be active.
	local lastUsed = tonumber(self.Stats and self.Stats.oilLastUsed) or 0
	local localRemaining = OIL_SECONDS - math.max(0, nowUnix - lastUsed)
	if localRemaining > 0 then
		self.NextOilCheck = nowClock + math.min(30, localRemaining)
		return false
	end
	self.NextOilCheck = nowClock + 5
	local buffRemaining = self:OilRemaining()
	if buffRemaining == nil or buffRemaining > 0 then
		-- Unknown buff state is fail-closed: do not waste an Oil because the buff API failed.
		return false
	end
	if (tonumber(self:Inventory().Oil) or 0) < 1 then
		return false
	end
	local ok = self:Remote("PlayerActivesCommand", { Name = "Oil" })
	if ok then
		self.Stats.oilLastUsed = nowUnix
		self.NextOilCheck = nowClock + OIL_SECONDS
		self:Save()
		self:Log(("Used Oil for %s; next use in 10 minutes"):format(tostring(activity)))
		return true
	end
	return false
end

-- Whether the Vicious Bee is fighting this player: true, false, or nil when the game gives no Target to read.
function App:ViciousTargetsMe(monster, character)
	local target = monster:FindFirstChild("Target")
	if not target or not target:IsA("ObjectValue") then
		return nil
	end
	local value = target.Value
	if value == nil then
		return false
	end
	if value == Player or value == character then
		return true
	end
	local ok, inside = pcall(function()
		return character ~= nil and value:IsDescendantOf(character)
	end)
	return ok and inside == true
end

-- A Vicious Bee only targets players within 20 studs (MonsterTypes "Vicious Bee" Stats.TargetingDistance, read
-- live) and bees only fight what targets you, so a Walk fight that stays in the field while the bee sits past its
-- edge (by a fence, say) never joins the fight and the kill pays no Stingers. After this long untargeted AND more
-- than VICIOUS_ENGAGE_RANGE studs away, walk to a safe spot VICIOUS_STANDOFF studs from it (outside the field if
-- need be). Never closer: the bee's target can read empty between attacks, and walking in then meant taking hits.
local VICIOUS_ENGAGE_SECONDS, VICIOUS_ENGAGE_RANGE = 3, 20
function App:EngageVicious(monster, position, generation, character, interrupt)
	local _, _, root = self:Character()
	if not root then
		return false
	end
	local away = Vector3.new(root.Position.X - position.X, 0, root.Position.Z - position.Z)
	if away.Magnitude <= VICIOUS_ENGAGE_RANGE then
		return false
	end
	local hazards = self:Hazards(nil, monster)
	for _, hazard in ipairs(self:ViciousSpikes()) do
		hazards[#hazards + 1] = hazard
	end
	local base = math.atan2(away.Z, away.X)
	for i = 0, 7 do
		-- Nearest side first: straight back toward this player, then 45 degrees either way.
		local angle = base + (i % 2 == 0 and 1 or -1) * math.ceil(i / 2) * math.pi / 4
		local point = Vector3.new(position.X + math.cos(angle) * VICIOUS_STANDOFF, root.Position.Y,
			position.Z + math.sin(angle) * VICIOUS_STANDOFF)
		if self:SafePosition(point, nil, hazards) then
			self:WalkBossPoint(point, generation, 3, character, function()
				return (interrupt and interrupt()) or not monster.Parent or self:ViciousTargetsMe(monster, character) == true
					or not self:SafePosition(point, nil, self:ViciousSpikes())
			end)
			return true
		end
	end
	return false
end

-- From an elevated combat platform, a Vicious Bee that picks another player may not come to
-- this one, so its bees never fight it and the kill pays no Stingers (Walk got 2.5x the Stingers in a
-- user's 12 h / 6 h comparison). After this long without being its target, the fight finishes on foot.
local VICIOUS_UNTARGETED_SECONDS = 4
local VICIOUS_REWARD_SECONDS = 15 -- maximum wait for delayed Stinger inventory updates after an unconfirmed fight
-- When the bee fought this player the kill counts even if the game's count lags (ReconcileStingers adds the
-- Stingers later), so waiting the full 15 s only delays the next find.
local VICIOUS_REWARD_FOUGHT_SECONDS = 4
-- Always remain in the server for at least one second after defeat so the game's kill/reward update can settle.
-- The longer inventory-reconciliation window below still applies when the Stinger count has not updated yet.
local VICIOUS_POST_KILL_SETTLE_SECONDS = 1
local STINGER_LATE_SECONDS = 1800 -- Stingers the inventory shows this long after an unconfirmed kill still count

-- Counts Stingers that reached the inventory after their kill was already recorded (the game's count lags). Only
-- while an unconfirmed kill is waiting, so Stingers from anywhere else are never counted; otherwise it just
-- remembers the current count. Called before each Vicious fight and from the scheduler every few seconds.
function App:ReconcileStingers()
	local stats = self.Stats
	local saveAfterReconcile = false
	-- From the server every 30 s (see App:Inventory); the cached count in between.
	local fresh = os.clock() >= (self.NextFreshStingers or 0)
	if fresh then
		self.NextFreshStingers = os.clock() + 30
	end
	local count = tonumber(self:Inventory(fresh).Stinger)
	if not count then
		return -- the inventory has not loaded yet (just joined)
	end
	local seen, untilTime = tonumber(stats.stingerSeen), tonumber(stats.stingerLateUntil)
	if untilTime and os.time() > untilTime then
		stats.stingerLateUntil, stats.stingerLateKills, untilTime = nil, nil, nil
	end
	if seen and untilTime and count > seen then
		local late = count - seen
		stats.tstingers = Logic.number(stats.tstingers, 0, 0) + late
		stats.s.stingers = Logic.number(stats.s.stingers, 0, 0) + late
		-- One rise per waiting kill: with two kills waiting, the second kill's Stingers can come separately.
		stats.stingerLateKills = math.max(0, Logic.number(stats.stingerLateKills, 1, 0) - 1)
		if stats.stingerLateKills == 0 then
			stats.stingerLateUntil = nil
		end
		self:Log(("+%d Stingers from an earlier Vicious kill arrived late"):format(late))
		local pending = type(stats.pendingVicWebhook) == "table" and stats.pendingVicWebhook or {}
		if #pending > 0 then
			local record = table.remove(pending, 1)
			stats.pendingVicWebhook = pending
			local note = #pending > 0
				and ("Late inventory update matched one of " .. tostring(#pending + 1) .. " pending Vicious rewards; exact kill attribution may be ambiguous.")
				or "The game updated the Stinger inventory after the kill."
			self:SendViciousWebhook(record.level, record.gifted, late, true, note, record.field)
			saveAfterReconcile = true
		end
	end
	stats.stingerSeen = count
	if saveAfterReconcile then
		self:Save()
	end
end

function App:FightVicious(monster, field, level, gifted, generation, thorn)
	self.ViciousCombatStarted = nil
	self.StarDeferredForVicious = nil
	local walkStarted = os.clock()
	local priorityDetails = { gifted = gifted == true, level = level }
	local priorityInterrupt = self:MakePriorityInterrupt("vic", priorityDetails)
	if not self:ClaimHive(generation) then
		if self.Take and self.Take.pair then Backend:PairRelease(self.Take.pairTargetId, "no-hive") end
		self:SetStatus("No hive available")
		return false
	end
	self:WaitForPairHive(generation, field, level, gifted)
	if not self:IsRunning(generation) then return false end
	self:ReconcileStingers()
	local before = table.clone(self:Inventory(true))
	local startStingers = tonumber(before.Stinger) or 0
	self:SetStatus("Going to Vicious Bee at " .. field.Name)
	local marker = thorn and thorn.Parent and self:Position(thorn)
	local approach = marker and marker + Vector3.new(0, 2, 0) or self:Position(monster)
	if marker then
		-- Atlas waits just beside the thorn, not on top of it.
		approach = marker + Vector3.new(0, 0, 5)
	end
	if not approach then
		return false
	end
	local arrived
	if priorityInterrupt() then
		return false
	end
	if monster then
		arrived = self:ApproachViciousField(field, generation, self:Position(monster), priorityInterrupt)
	else
		arrived = self:MoveTo(approach, generation, priorityInterrupt)
	end
	-- Touching the thorn can consume it before the final waypoint is reached.
	if not arrived and not (not monster and thorn and not thorn.Parent) then
		return false
	end
	if not monster then
		self:SetStatus("Waiting for Vicious Bee to spawn")
		local deadline = os.clock() + 5
		while self:IsRunning(generation) and not priorityInterrupt() do
			local found, _, foundLevel, foundGifted = self:FindVicious(field, true)
				monster, level, gifted = found, foundLevel, foundGifted
			priorityDetails.gifted, priorityDetails.level = gifted == true, level
			if monster or os.clock() >= deadline then
				break
			end
			task.wait(0.05)
		end
		self.ViciousThornRetry = self.ViciousThornRetry or {}
		if priorityInterrupt() then
			return false
		end
		if not monster then
			self.ViciousThornRetry[thorn] = os.clock() + 8
			return false
		end
		-- A thorn hides the level and gifted status until the bee wakes up.
		if not Logic.vicAllowed(self.Config, level, gifted) then
			self.Completed[monster] = true
			self.ViciousThornRetry[thorn] = os.clock() + 600
			self:SetStatus(("Skipped a level %d%s Vicious Bee (outside your filters)"):format(level or 0, gifted and " gifted" or ""))
			return false
		end
	end
	local humanoid = monster:FindFirstChildOfClass("Humanoid")
	if not humanoid or not self:IsRunning(generation) then
		return false
	end
	self:SetStatus("Fighting Vicious Bee on foot at " .. field.Name)
	-- The combat flag is set only after hive claiming and travel to the field have completed.
	-- Star targets can still override during claim/approach, but may be deferred during this fight.
	self.ViciousCombatStarted = monster
	self.StarDeferredForVicious = nil
	local started, lastHiveCheck = os.clock(), os.clock()
	local recovering, targetedAt, engaging = false, os.clock(), false
	local seenTarget, knowsTarget = false, false -- was this player ever the bee's target; can the game tell us
	while self:IsRunning(generation) and monster.Parent and humanoid.Health > 0 and os.clock() - started < 480 do
		if priorityInterrupt() then
			break
		end
		local _, myHumanoid, root = self:Character()
		if not root then
			self:SetStatus("Respawning and returning to the vic")
			if not self:WaitCharacter(generation) then
				break
			end
			targetedAt = os.clock()
			if not self:ApproachViciousField(field, generation, self:Position(monster), priorityInterrupt) then
				break
			end
			continue
		end
		local position = self:Position(monster)
		if not position then
			break
		end
		if os.clock() - lastHiveCheck >= 2 then
			lastHiveCheck = os.clock()
			if not self:OwnHive() and self:ClaimHive(generation) then
				continue
			end
		end
		self:UseOil("Vicious Bee")
		local character = select(1, self:Character())
		local targeted = self:ViciousTargetsMe(monster, character)
		if targeted ~= false then
			targetedAt = os.clock()
		end
		seenTarget, knowsTarget = seenTarget or targeted == true, knowsTarget or targeted ~= nil
		if targeted == false and not recovering and os.clock() - targetedAt >= VICIOUS_ENGAGE_SECONDS then
			if not engaging then
				engaging = true
				self:Log("The Vicious Bee is out of reach; walking up to it so the fight pays Stingers")
			end
			if self:EngageVicious(monster, position, generation, character, priorityInterrupt) then
				continue
			end
		elseif targeted then
			engaging = false
		end
		recovering = self:ViciousWalkStep(field, generation, monster, humanoid, myHumanoid, position, recovering, priorityInterrupt)
	end
	if not self:IsRunning(generation) then
		self.ViciousCombatStarted = nil
		self.StarDeferredForVicious = nil
		return false
	end
	-- A dying bee can lose its parts before its health replicates as 0. That used to read as "timed out": no wait for
	-- Stingers, no kill counted, and the Main moved on (or hopped) within seconds, which can lose a reward the game
	-- pays a moment after the death. A bee with no parts left is treated as defeated. Check defeat BEFORE honoring
	-- a newly arrived star report: if the bee has already died, finish reward settlement instead of abandoning it.
	local defeated = not monster.Parent or humanoid.Health <= 0 or not self:Position(monster)
	if not defeated then
		if priorityInterrupt() then
			self.ViciousCombatStarted = nil
			self.StarDeferredForVicious = nil
			return false
		end
		self.ViciousCombatStarted = nil
		self.StarDeferredForVicious = nil
		self:SetStatus("Vic fight timed out")
		return false
	end
	-- The battle is over now. A starred report may be selected after reward settlement; it no longer needs
	-- to wait for this fight, but the one-second post-kill settle is protected from any interrupt.
	self.ViciousCombatStarted = nil
	self.StarDeferredForVicious = nil
	self:SetStatus("Waiting for stingers")
	local defeatedAt = os.clock()
	local minimumSettleAt = defeatedAt + VICIOUS_POST_KILL_SETTLE_SECONDS
	local deadline = defeatedAt + (seenTarget and VICIOUS_REWARD_FOUGHT_SECONDS or VICIOUS_REWARD_SECONDS)
	while
		self:IsRunning(generation)
		and (os.clock() < minimumSettleAt
			or (os.clock() < deadline and (tonumber(self:Inventory(true).Stinger) or 0) <= startStingers))
	do
		task.wait(0.5)
	end
	if not self:IsRunning(generation) then
		return false
	end
	local count = tonumber(self:Inventory(true).Stinger) or 0
	local gained = math.max(0, count - startStingers)
	self.Completed[monster] = true
	if gained > 0 then
		self.Stats.stingerSeen = count
	elseif seenTarget or not knowsTarget then
		-- The game pays the Stingers but its inventory count can lag minutes behind, sometimes until the next server
		-- (a user saw 65 become 68 only after a hop). The bee fought this player, so the kill counts now and the
		-- Stingers are added when the count catches up (ReconcileStingers).
		self.Stats.stingerSeen = startStingers
		self.Stats.stingerLateUntil = os.time() + STINGER_LATE_SECONDS
		self.Stats.stingerLateKills = Logic.number(self.Stats.stingerLateKills, 0, 0) + 1
		self:Log("Vic killed; the game has not shown its Stingers yet, they are counted when they arrive")
	else
		self:SetStatus("Vic disappeared without confirmed stinger reward")
		return false
	end
	self.Stats.tkills += 1
	self.Stats.tstingers += gained
	self.Stats.s.kills += 1
	self.Stats.s.stingers += gained
	if gifted then
		self.Stats.s.gifted += 1
		self.Stats.tgifted = Logic.number(self.Stats.tgifted, 0, 0) + 1
	end
	self:RecordLoot("vic", before)
	-- Where a kill's time went (the dashboard's per-kill line, see App:TakeFight): getting there, the fight, the Stinger wait.
	self.ViciousStages = { at = os.clock(), walk = started - walkStarted, fight = defeatedAt - started, reward = os.clock() - defeatedAt }
	self:SetStatus(gained > 0 and "Vic killed (+" .. gained .. " stingers)" or "Vic killed (stingers not shown by the game yet)")
	if gained <= 0 and self:WebhookURL("vic") ~= "" then
		self.Stats.pendingVicWebhook = type(self.Stats.pendingVicWebhook) == "table" and self.Stats.pendingVicWebhook or {}
		table.insert(self.Stats.pendingVicWebhook, {
			level = level,
			gifted = gifted == true,
			field = field.Name,
			at = os.time(),
			session = self.Stats.s.id,
		})
	end
	self:Event("vic", (gifted and "Gifted " or "") .. "Vicious Bee defeated", {
		Level = level,
		Gifted = gifted,
		Field = field.Name,
		Stingers = gained > 0 and gained or "arriving late",
		["Session kills"] = self.Stats.s.kills,
	})
	self:SendViciousWebhook(level, gifted, gained > 0 and gained or nil, false, nil, field.Name)
	return true
end

function App:PollenStats()
	local core = Player:FindFirstChild("CoreStats")
	return core and core:FindFirstChild("Pollen"), core and core:FindFirstChild("Capacity")
end

function App:PollenFull()
	local pollen, capacity = self:PollenStats()
	return pollen ~= nil and capacity ~= nil and capacity.Value > 0 and pollen.Value >= capacity.Value
end

function App:Dig()
	local active = self.DiggingSprout
	if not active or not active.object.Parent or os.clock() - (self.LastDig or 0) < self.Config.clickrate
		or self.Converting or self:PollenFull() then
		return
	end
	local character, humanoid = self:Character()
	if not character then
		return
	end
	self.LastDig = os.clock()
	-- The game's own collector routine (LocalCollect.Run: its cooldown, the swing animation and the ToolCollect call;
	-- checked live: 8 swings and pollen in 4 s). A failed require is retried every 30 s instead of never.
	if not self.CollectorRun and os.clock() >= (self.CollectorRetryAt or 0) then
		local ok, collect = pcall(function()
			return require(Storage.Collectors.LocalCollect).Run
		end)
		self.CollectorRun = ok and type(collect) == "function" and collect or nil
		self.CollectorRetryAt = os.clock() + 30
	end
	if self.CollectorRun and pcall(self.CollectorRun) then
		return
	end
	local tool = character:FindFirstChildOfClass("Tool")
	if not tool then
		local backpack = Player:FindFirstChildOfClass("Backpack")
		tool = backpack and backpack:FindFirstChildOfClass("Tool")
		if tool then
			humanoid:EquipTool(tool)
		end
	end
	local click = tool and tool:FindFirstChild("ClickEvent")
	if tool and type(tool.Activate) == "function" and pcall(tool.Activate, tool) then
		return
	elseif click and click:IsA("RemoteEvent") and pcall(click.FireServer, click) then
		return
	end
	self:Remote("ToolCollect")
end

function App:GoToField(field, generation, interrupt)
	local _, _, root = self:Character()
	if not root then
		return self:WaitCharacter(generation) ~= nil and self:GoToField(field, generation, interrupt)
	end
	if self:Field(root.Position) == field and math.abs(root.Position.Y - field.Position.Y) < 12 then
		return true
	end
	return self:MoveTo(field.Position + Vector3.new(0, 3, 0), generation, interrupt)
end

-- Sprinklers go in the centre of the sprout's field: the first at the centre, any others in a tight ring.
-- The game places a sprinkler where the player stands; travel to each spot uses normal walking/pathfinding.
local SPRINKLER_COUNTS = {
	["Basic Sprinkler"] = 1,
	["Silver Soakers"] = 2,
	["Golden Gushers"] = 3,
	["Diamond Drenchers"] = 4,
	["The Supreme Saturator"] = 1,
}
local SPRINKLER_RING = 6
function App:SprinklerSpots(field, count)
	local spots = { field.Position + Vector3.new(0, 3, 0) }
	for index = 2, count do
		local angle = (index - 2) * math.pi * 2 / (count - 1)
		spots[index] = field.Position + Vector3.new(math.cos(angle) * SPRINKLER_RING, 3, math.sin(angle) * SPRINKLER_RING)
	end
	return spots
end

function App:PlaceSprinklers(field, generation, interrupt)
	if self.SprinklerField == field then
		return
	end
	local name = self:Cache().EquippedSprinkler
	if type(name) ~= "string" or name == "" or name == "None" then
		return
	end
	self:SetStatus("Placing sprinkler at the centre of " .. field.Name)
	local placed = 0
	for _, spot in ipairs(self:SprinklerSpots(field, SPRINKLER_COUNTS[name] or 1)) do
		if not self:IsRunning(generation) or (interrupt and interrupt()) or not self:GoToField(field, generation) then
			break
		end
		self:MoveTo(spot, generation, interrupt)
		local _, _, root = self:Character()
		local offset = root and Vector3.new(root.Position.X - spot.X, 0, root.Position.Z - spot.Z).Magnitude
		if offset and offset <= 8 and self:Field(root.Position) == field and not (interrupt and interrupt()) then
			self:Remote("PlayerActivesCommand", { Name = "Sprinkler Builder" })
			placed += 1
			task.wait(0.5)
		end
	end
	if placed > 0 then
		self.SprinklerField = field
	end
end

function App:StopConversion()
	local stop = self.ConversionStop
	self.ConversionStop, self.Converting = nil, false
	if stop then
		stop()
	end
end

-- The key fallback sends a real key into the game on the user's device, so every press is logged and counted (the
-- dashboard's "hive key press" chip), and a bag gets at most HIVE_KEY_LIMIT presses (reset once the bag is empty).
local HIVE_KEY_LIMIT = 3
function App:PressHivePrompt(hiveRef, hive, cancelled)
	if type(keypress) ~= "function" or type(keyrelease) ~= "function" or (self.HiveKeyPresses or 0) >= HIVE_KEY_LIMIT then
		return false
	end
	local gui = Player:FindFirstChildOfClass("PlayerGui")
	for _, label in ipairs(gui and gui:GetDescendants() or {}) do
		if (label:IsA("TextLabel") or label:IsA("TextButton")) and label.Text == "Make Honey" then
			local node = label
			while node and node ~= gui do
				if (node:IsA("GuiObject") and not node.Visible) or (node:IsA("LayerCollector") and not node.Enabled) then
					break
				end
				node = node.Parent
			end
			if node == gui and hiveRef.Value == hive and not cancelled() and not Services.UserInputService:GetFocusedTextBox() then
				local key = 0x45 -- E
				local pressed = pcall(keypress, key)
				task.delay(0.06, function()
					pcall(keyrelease, key)
				end)
				if pressed then
					self.HiveKeyPresses = (self.HiveKeyPresses or 0) + 1
					self.Stats.s.hivekeys = Logic.number(self.Stats.s.hivekeys, 0, 0) + 1
					self:Log(("Pressed E on the Make Honey prompt (%d of %d for this bag)"):format(self.HiveKeyPresses, HIVE_KEY_LIMIT))
				end
				return pressed
			end
		end
	end
	return false
end

function App:StartHiveConversion(hiveRef, hive, phase, platform, pollen, cancelled)
	if phase.Value ~= "Idle" then
		return true
	end
	local function waitForStart()
		local deadline = os.clock() + 3
		while phase.Value == "Idle" and pollen.Value > 0 and not cancelled() and os.clock() < deadline do
			task.wait(0.1)
		end
		return phase.Value ~= "Idle" or pollen.Value <= 0
	end
	local ok, button = pcall(function()
		return require(Storage.Activatables.Hives).ButtonEffect
	end)
	if cancelled() then
		return false
	end
	if phase.Value ~= "Idle" then
		return true
	end
	local started = ok and type(button) == "function" and pcall(button, Player, platform) and waitForStart()
	if started then
		if self.Converting and phase.Value ~= "Idle" then
			self.ConversionStop = function()
				if hiveRef.Value == hive and phase.Value == "ProducingHoney" and pollen.Value > 0 then
					pcall(button, Player, platform)
				end
			end
		end
		return true
	end
	if cancelled() or phase.Value ~= "Idle" or pollen.Value <= 0 then
		return not cancelled() and (phase.Value ~= "Idle" or pollen.Value <= 0)
	end
	-- The game can still accept its normal interaction when the direct call did not start it.
	return self:PressHivePrompt(hiveRef, hive, cancelled) and waitForStart()
end

function App:ReachHive(position, generation, interrupt)
	if typeof(position) ~= "Vector3" then
		return false
	end
	-- Approach from the aisle so the avatar can reach the normal interaction area.
	local approach = position + Vector3.new(0, 2, 6)
	if self:PathfindTo(approach, generation, 8, interrupt, 4) then
		return true
	end
	return self:PathfindTo(position, generation, 8, interrupt, 2)
end

-- Waits while the hive empties the bag. It used to stop after a fixed 180 s even while pollen was still going down; a
-- big bag on a slower account takes longer, so 10 to 15% of the bag was left (user report). Now it runs while pollen
-- keeps leaving the bag (CONVERSION_STALL_SECONDS without any is a stall), up to CONVERSION_WAIT_LIMIT, under the
-- conversion task's 600 s budget. A report waiting (interrupt) ends it only when the rest would take longer than
-- CONVERSION_FINISH_SECONDS at the rate so far, so a nearly empty bag is finished first. False when it gave way.
local CONVERSION_STALL_SECONDS = 15
local CONVERSION_WAIT_LIMIT = 480 -- leaves 2 minutes of the 600 s conversion budget for the walk to the hive
local CONVERSION_FINISH_SECONDS = 30
function App:WaitHoneyConversion(phase, pollen, stopped, interrupt)
	self:SetStatus("Converting honey")
	local started, lastProgress, remaining, initial = os.clock(), os.clock(), pollen.Value, pollen.Value
	while not stopped() and pollen.Value > 0 and phase.Value ~= "Idle" do
		local now = os.clock()
		if pollen.Value < remaining then
			lastProgress, remaining = now, pollen.Value
		end
		if now - lastProgress >= CONVERSION_STALL_SECONDS or now - started >= CONVERSION_WAIT_LIMIT then
			break
		end
		if interrupt and interrupt() then
			local rate = (initial - pollen.Value) / math.max(now - started, 0.25)
			if rate <= 0 or pollen.Value / rate > CONVERSION_FINISH_SECONDS then
				return false
			end
		end
		task.wait(0.25)
	end
	return true
end

function App:Convert(generation, interrupt)
	local function cancelled()
		return not self:IsRunning(generation) or (interrupt and interrupt())
	end
	if cancelled() then
		return false
	end
	local pollen, capacity = self:PollenStats()
	if not capacity or not pollen or capacity.Value <= 0 then
		return false
	end
	if pollen.Value <= 0 then
		self.ConversionPending, self.ConversionRetry, self.HiveKeyPresses = nil, nil, nil
		return false
	end
	if not self.ConversionPending and pollen.Value < capacity.Value then
		return false
	end
	-- Once a full bag triggers conversion, a partial drain can still be retried.
	self.ConversionPending = true
	if self.ConversionRetry and os.clock() < self.ConversionRetry.at then
		return false
	end
	self.DiggingSprout = nil
	local function postpone(reason)
		if not cancelled() then
			self.ConversionRetry = { at = os.clock() + 10, reason = reason }
			self:Log(("Honey conversion %s; retrying in 10 s"):format(reason))
		end
		return false
	end
	local hiveRef, spawn = Player:FindFirstChild("Honeycomb"), Player:FindFirstChild("SpawnPos")
	local hive = hiveRef and hiveRef.Value
	local phase, platform = hive and hive:FindFirstChild("Phase"), hive and hive:FindFirstChild("Platform")
	platform = platform and platform.Value
	if not phase or not platform or not spawn then
		return postpone("could not find the claimed hive")
	end

	-- resetconvert is forced off; return through the normal pathfinder.
	self:SetStatus("Returning to hive")
	if not self:ReachHive(spawn.Value.Position, generation, interrupt) or cancelled() then
		return postpone("could not reach the hive")
	end
	if pollen.Value <= 0 then
		self.ConversionPending, self.ConversionRetry, self.HiveKeyPresses = nil, nil, nil
		return true
	end

	self.Converting = true
	if not self:StartHiveConversion(hiveRef, hive, phase, platform, pollen, cancelled) then
		self:StopConversion()
		return postpone("did not start at the hive")
	end

	local stopped = function()
		return not self:IsRunning(generation)
	end
	local finished = self:WaitHoneyConversion(phase, pollen, stopped, interrupt)
	self:StopConversion()
	if stopped() or (not finished and pollen.Value > 0) then
		return false
	end
	if pollen.Value > 0 then
		return postpone("stopped with pollen still in the bag")
	end
	self.ConversionPending, self.ConversionRetry, self.HiveKeyPresses = nil, nil, nil
	return true
end

function App:TokenIcon(token)
	local decal = token:FindFirstChildWhichIsA("Decal")
	return decal and decal.Texture:match("%d+") or ""
end

function App:Hazards(radius, ignoredMonster)
	local hazards = {}
	local monsters = workspace:FindFirstChild("Monsters")
	for _, monster in ipairs(monsters and monsters:GetChildren() or {}) do
		if monster == ignoredMonster then
			continue
		end
		local center = self:Position(monster)
		local humanoid = monster:FindFirstChildOfClass("Humanoid")
		if center and humanoid and humanoid.Health > 0 then
			local danger = monster.Name:find("Mondo", 1, true) and 35 or radius or 13
			for _, name in ipairs(self.Config.dangermobs) do
				if type(name) == "string" and monster.Name:find(name, 1, true) then
					danger = math.max(danger, 40)
				end
			end
			hazards[#hazards + 1] = { position = center, radius = danger }
		end
	end
	return hazards
end

function App:SafePosition(position, radius, hazards)
	for _, hazard in ipairs(hazards or self:Hazards(radius)) do
		local center = hazard.position
		if Vector3.new(center.X - position.X, 0, center.Z - position.Z).Magnitude < hazard.radius then
			return false
		end
	end
	return true
end

function App:ObserveTokenPickup(token, generation)
	self.CountedTokens = self.CountedTokens or {}
	if self.CountedTokens[token] then
		return false
	end
	self.CountedTokens[token] = true
	local height = token.Parent and token.Position.Y
	local function confirm()
		-- Taken tokens rise before they are removed (App:TokenTaken), so a rise counts as picked up too.
		local taken = not token.Parent or (height and token.Position.Y - height > 1)
		if taken and self:IsRunning(generation) then
			self.Stats.s.tokens += 1
		else
			self.CountedTokens[token] = nil
		end
	end
	if not token.Parent then
		confirm()
		return true
	end
	task.delay(0.15, confirm)
	return false
end

function App:FieldPathSafe(from, to, hazards)
	for _, hazard in ipairs(hazards) do
		if not Logic.bossPathClear(from, to, hazard.position, hazard.radius) then
			return false
		end
	end
	return true
end

function App:WalkFieldPoint(position, generation, character, token, hazards, radius, interrupt, refreshHazards, hazardInterval)
	local nextCheck = 0
	local initialHazards = hazards
	return self:WalkBossPoint(position, generation, radius or 2, character, function()
		if interrupt and interrupt() then
			return true
		end
		if os.clock() < nextCheck then
			return false
		end
		nextCheck = os.clock() + (hazardInterval or 0.15)
		local _, _, root = self:Character()
		local currentHazards = initialHazards or (refreshHazards and refreshHazards()) or self:Hazards()
		initialHazards = nil
		return not root or not self:FieldPathSafe(root.Position, position, currentHazards)
	end, true, token)
end

function App:WalkFieldDetour(field, token, generation, character, hazards, radius, interrupt, edge, refreshHazards, hazardInterval)
	local _, _, root = self:Character()
	if not root then
		return false
	end
	local frame, size = field.CFrame, field.Size
	local localHazards = {}
	for _, hazard in ipairs(hazards) do
		local point = frame:PointToObjectSpace(hazard.position)
		localHazards[#localHazards + 1] = { point.X, point.Z, (hazard.radius + 1.5) ^ 2 }
	end
	local start, goal = frame:PointToObjectSpace(root.Position), frame:PointToObjectSpace(token.Position)
	local margin = edge or 1
	local points = Logic.gridPath(start.X, start.Z, goal.X, goal.Z, size.X / 2 + margin, size.Z / 2 + margin, function(x, z)
		for _, hazard in ipairs(localHazards) do
			local dx, dz = x - hazard[1], z - hazard[2]
			if dx * dx + dz * dz < hazard[3] then
				return true
			end
		end
		return false
	end)
	if not points then
		return false
	end
	for index, point in ipairs(points) do
		local last = index == #points
		local world = last and token.Position or frame:PointToWorldSpace(Vector3.new(point[1], goal.Y, point[2]))
		if not self:WalkFieldPoint(world, generation, character, last and token or nil, nil, last and radius or 3, interrupt, refreshHazards, hazardInterval) then
			return false
		end
	end
	return true
end

function App:EscapeFieldMobs(field, generation, character, hazards, refreshHazards, interrupt)
	local _, _, root = self:Character()
	if not root or self:SafePosition(root.Position, nil, hazards) then
		return false
	end
	local target, score
	for _, point in ipairs(self:BossFieldPoints(field)) do
		local clearance = math.huge
		for _, hazard in ipairs(hazards) do
			local d = Vector3.new(point.X - hazard.position.X, 0, point.Z - hazard.position.Z).Magnitude
			clearance = math.min(clearance, d - hazard.radius)
		end
		local rank = clearance - (root.Position - point).Magnitude * 0.05
		if not score or rank > score then
			target, score = point, rank
		end
	end
	if target and (target - root.Position).Magnitude > 3 then
		local nextCheck = 0
		self:WalkBossPoint(target, generation, 3, character, function()
			if interrupt and interrupt() then
				return true
			end
			local now = os.clock()
			if now < nextCheck then
				return false
			end
			nextCheck = now + 0.15
			local current = refreshHazards and refreshHazards() or self:Hazards()
			return self:SafePosition(root.Position, nil, current)
		end)
	else
		self:CancelMovement()
	end
	-- An instant abort must give the physics and hazard updates a frame to run.
	Services.RunService.Heartbeat:Wait()
	return true
end

function App:SproutType(sprout)
	if sprout.Name ~= "Sprout" or not sprout:IsA("BasePart") then
		return nil
	end
	local colors = {
		["Sage green"] = "Basic",
		["Light grey metallic"] = "Rare",
		["Medium blue"] = "Moon",
		Alder = "Gummy",
		["New Yeller"] = "Epic",
		["Gold"] = "Epic",
		["Pastel blue-green"] = "Legendary",
		["Teal"] = "Legendary",
		["Lime green"] = "Supreme",
	}
	local known = {
		Basic = true,
		Rare = true,
		Epic = true,
		Legendary = true,
		Supreme = true,
		Gummy = true,
		Moon = true,
		Festive = true,
	}
	for _, key in ipairs({ "Rarity", "SproutType", "Type" }) do
		local value = sprout:GetAttribute(key)
		if type(value) == "string" and known[value] then
			return value
		end
	end
	local named = colors[sprout.BrickColor.Name]
	if named then
		return named
	end
	local c = sprout.Color
	if c then
		if c.R > 0.55 and c.G > 0.4 and c.B < 0.3 then
			return "Epic"
		end
		if c.G > 0.5 and c.B > 0.45 and c.R < c.G * 0.8 and c.R < c.B * 0.8 then
			return "Legendary"
		end
		if c.G > 0.8 and c.R < 0.45 and c.B < 0.45 then
			return "Supreme"
		end
	end
	return "Unknown"
end

function App:FindSprout(exclude)
	local sprouts = workspace:FindFirstChild("Sprouts")
	local rank = Logic.SproutRank
	local best, bestField, bestType, bestPriority
	for _, sprout in ipairs(sprouts and sprouts:GetChildren() or {}) do
		local kind = self:SproutType(sprout)
		if kind == "Unknown" then
			self.UnknownSproutColours = self.UnknownSproutColours or {}
			local colour = sprout.BrickColor.Name
			if not self.UnknownSproutColours[colour] then
				self.UnknownSproutColours[colour] = true
				self:Log("Sprout of unknown rarity, colour " .. colour .. " (farmed when Basic sprouts are on)")
			end
		end
		local field = kind and self:Field(sprout.Position)
		if
			kind ~= nil
			and sprout ~= exclude
			and not self.Completed[sprout]
			and self:FieldAllowed(field, self.Config.fieldsoff)
			and (Logic.sproutAllowed(self.Config, kind)
				or Logic.isStarPriorityTarget(self.Config, "spr", { rarity = kind }))
		then
			local priority = Logic.targetPriority(self.Config, "spr", { rarity = kind })
			if not best or priority > bestPriority
				or (priority == bestPriority and (rank[kind] or 0) > (rank[bestType] or 0)) then
				best, bestField, bestType, bestPriority = sprout, field, kind, priority
			end
		end
	end
	return best, bestField, bestType
end

function App:HigherPriorityThan(kind, details)
	-- Numeric priorities are a queue, not an interrupt: let the active target finish.
	-- A different local starred target may take over at the next safe movement boundary.
	local localTarget = self:FindTarget(true, true)
	if localTarget
		and localTarget.object ~= (self.ActiveTarget and self.ActiveTarget.object)
		and Logic.isStarPriorityTarget(self.Config, localTarget.kind, localTarget)
	then
		return "local", localTarget
	end

	-- A starred ALT report or a paired Vicious commitment may interrupt an active battle.
	-- The pair is a coordinated destination; the normal finish-current-Vicious setting still
	-- controls whether an already-started Vicious fight is allowed to complete first.
	local backend = self.Backend
	local event = backend and self.Config.room ~= "" and backend:NextEvent() or nil
	if event and (event.pair == true or Logic.isStarPriorityTarget(self.Config, event.kind, event)) then
		return "report", event
	end
	return nil
end

function App:MakePriorityInterrupt(kind, details)
	local nextCheck, winner = 0, nil
	return function()
		if winner then
			return true
		end
		local now = os.clock()
		if now < nextCheck then
			return false
		end
		nextCheck = now + 0.4
		local source, target = self:HigherPriorityThan(kind, details)
		if target then
			local activeVic = self.ViciousCombatStarted
			local activeVicHumanoid = activeVic and activeVic.Parent and activeVic:FindFirstChildOfClass("Humanoid")
			local finishCurrentVic = kind == "vic"
				and self.Config.starFinishViciousFight == true
				and activeVic ~= nil
				and activeVicHumanoid ~= nil
				and activeVicHumanoid.Health > 0
			if finishCurrentVic then
				-- Do not latch the interrupt: keep the star report available, and re-check after the current bee dies.
				if self.StarDeferredForVicious ~= target then
					local label = ({ vic = "Vicious Bee", spr = "sprout", wnd = "Windy Bee", mon = "Mondo Chick" })[target.kind] or target.kind
					self.StarDeferredForVicious = target
					self:SetStatus("Finishing current Vicious Bee before starred " .. label)
					self:Log("Star-priority target queued until the current Vicious fight finishes")
				end
				return false
			end
			winner = target
			local label = ({ vic = "Vicious Bee", spr = "sprout", wnd = "Windy Bee", mon = "Mondo Chick" })[target.kind] or target.kind
			self:SetStatus("Yielding immediately to starred " .. label)
			self:Log(("Star-priority switch: %s pre-empts %s (%s)"):format(label, kind, source or "target"))
			return true
		end
		return false
	end
end

function App:FarmSprout(sprout, field, kind, generation)
	local active = self.ActiveSprout
	if active and active.object ~= sprout then
		return false
	end
	if not active then
		active = {
			object = sprout,
			field = field,
			kind = kind,
			before = table.clone(self:Inventory(true)),
			started = os.clock(),
		}
		self.ActiveSprout = active
	end
	local function popped()
		return not sprout.Parent
	end
	local function shouldInterrupt()
		if popped() then
			return true
		end
		if active.yieldTo then
			return true
		end
		local now = os.clock()
		if now < (active.nextPriorityCheck or 0) then
			return false
		end
		active.nextPriorityCheck = now + 0.5
		local source, higher = self:HigherPriorityThan("spr", { rarity = kind })
		if higher then
			active.yieldTo = { source = source, kind = higher.kind, at = now }
			return true
		end
		return false
	end
	if sprout.Parent and os.clock() - active.started >= SPROUT_GIVE_UP_SECONDS then
		self.Completed[sprout] = true
		self.ActiveSprout = nil
		self:SetStatus("Gave up on a " .. kind .. " sprout that did not pop in time")
		return false
	end
	local inField = false
	local started = os.clock()
	local options = { dig = true, interrupt = shouldInterrupt, noLink = true }
	while
		self:IsRunning(generation)
		and sprout.Parent
		and os.clock() - started < 300
		and os.clock() - active.started < SPROUT_GIVE_UP_SECONDS
	do
		if shouldInterrupt() then
			break
		end
		if self:Convert(generation, shouldInterrupt) then
			inField = false
			continue
		end
		if not self:IsRunning(generation) or shouldInterrupt() then
			break
		end
		if self:PollenFull() then
			self.DiggingSprout = nil
			local retry = self.ConversionRetry
			self:SetStatus("Bag full: " .. (retry and retry.reason or "waiting to convert"))
			task.wait(0.5)
			continue
		end
		if not inField then
			if not self:GoToField(field, generation, shouldInterrupt) then
				break
			end
			self:PlaceSprinklers(field, generation, shouldInterrupt)
			inField = true
		end
		if not shouldInterrupt() and self:IsRunning(generation) then
			self:SetStatus("Farming " .. kind .. " sprout at " .. field.Name)
			self:UseOil("Sprout")
			-- Stays set between steps (cleared for a full bag, conversion and when the sprout is done), so the
			-- background collector keeps swinging the whole time instead of only inside each step.
			self.DiggingSprout = active
			self:AtlasFarmStep(field, generation, options)
		end
	end
	self.DiggingSprout = nil
	if sprout.Parent and active.yieldTo then
		local yielded = active.yieldTo
		self.ActiveSprout = nil
		self.DiggingSprout = nil
		local label = ({ vic = "Vicious Bee", spr = "sprout", wnd = "Windy Bee", mon = "Mondo Chick" })[yielded.kind] or yielded.kind
		self:SetStatus("Yielding sprout immediately to starred " .. label)
		return false
	end
	if not self:IsRunning(generation) or sprout.Parent then
		return false
	end
	self.PendingSproutLoot = active
	return self:FinishSproutLoot(generation)
end

-- Loot pickups that time out are retried, but not forever: an unreachable drop used to keep the
-- account collecting indefinitely instead of hunting. Returns true when we should give up.
local LOOT_TRIES = 3
function App:LootGiveUp(pending, generation, label)
	if self:IsRunning(generation) then
		pending.tries = (pending.tries or 0) + 1
	end
	if (pending.tries or 0) < LOOT_TRIES then
		return false
	end
	self:Log("Gave up on unreachable " .. label .. " loot after " .. LOOT_TRIES .. " tries")
	return true
end

function App:FinishSproutLoot(generation)
	self.DiggingSprout = nil
	local pending = self.PendingSproutLoot
	if not pending then
		return true
	end
	local character = select(1, self:Character())
	if not character then
		return false
	end
	local field = pending.field
	self:SetStatus("Collecting sprout loot")
	local tokens, complete = 0, false
	if self:GoToField(field, generation) then
		if not pending.recorded then
			pending.recorded = true
			self:RecordSproutDrops(field)
		end
		-- Up to 40 s (55 s while drops remain); it ends 2.5 s after the last wanted drop is picked up.
		tokens, complete = self:AtlasLoot(field, 40, generation, character, {
			edge = 7, radius = 1.25, noLink = true, sprout = true, minSeconds = 8,
		})
	end
	pending.tokens = (pending.tokens or 0) + tokens
	if (not complete or not self:BossAlive(character, generation)) and not self:LootGiveUp(pending, generation, "sprout") then
		return false
	end
	self.Completed[pending.object] = true
	self.Stats.s.sprouts += 1
	self.Stats.tsprouts += 1
	self.Stats.s.srar[pending.kind] = Logic.number(self.Stats.s.srar[pending.kind], 0, 0) + 1
	self:RecordLoot("spr", pending.before)
	self:Event(
		"spr",
		"Sprout destroyed",
		{ Rarity = pending.kind, Field = field.Name, Tokens = pending.tokens, Duration = os.clock() - pending.started }
	)
	self.PendingSproutLoot = nil
	if self.ActiveSprout and self.ActiveSprout.object == pending.object then
		self.ActiveSprout = nil
	end
	return true
end

-- The wild Windy (NPCBees) is the same object all server long, so it is retried after a pause instead of marked done:
-- a 6 s chase that did not start the fight is tried again soon, and a Windy that flew off after a fight is taken again
-- if it comes back. (While Completed had weak keys these marks vanished within seconds anyway.)
local WINDY_CHASE_RETRY = 15
local WINDY_RETURN_RETRY = 300
function App:RetryWindyLater(bee, seconds)
	self.WindyRetry[bee] = os.clock() + seconds
end

function App:FindWindy()
	local monster = self:FindMonster("Windy Bee")
	if monster then
		local level = self:MonsterLevel(monster)
		local field = self:Field(self:Position(monster), true)
		if self:FieldAllowed(field) and not self.Completed[monster] and os.clock() >= (self.WindyRetry[monster] or 0)
			and Logic.windyAllowed(self.Config, level) then
			return monster, field, level
		end
	end
	local npcs = workspace:FindFirstChild("NPCBees")
	for _, bee in ipairs(npcs and npcs:GetChildren() or {}) do
		if bee.Name:find("Windy", 1, true) and not self.Completed[bee] and os.clock() >= (self.WindyRetry[bee] or 0) then
			local field = self:Field(self:Position(bee))
			if self:FieldAllowed(field) and Logic.windyAllowed(self.Config, self:MonsterLevel(bee)) then
				return bee, field, self:MonsterLevel(bee)
			end
		end
	end
	return nil
end

-- Windy moves naturally between fields; this threshold only identifies its next field.
local WINDY_TRAVEL_SPEED = 20

-- The field whose centre lies closest to a heading line, ahead of the starting point. Windy flies
-- centre to centre, so its destination sits on the line while fields it only passes over sit off it.
function App:FieldAhead(from, direction)
	local zones = workspace:FindFirstChild("FlowerZones")
	local best, bestOffset
	for _, field in ipairs(zones and zones:GetChildren() or {}) do
		if field:IsA("BasePart") then
			local to = Vector3.new(field.Position.X - from.X, 0, field.Position.Z - from.Z)
			local along = to:Dot(direction)
			if along > 5 then
				local offset = (to - direction * along).Magnitude
				if offset < math.max(field.Size.X, field.Size.Z) / 2 and (not bestOffset or offset < bestOffset) then
					best, bestOffset = field, offset
				end
			end
		end
	end
	return best
end

-- Where the wild Windy Bee is flying. Compares it with where it was a quarter second ago, so it
-- never blocks. Returns (field, travelling): the predicted field while it travels, the field below
-- it otherwise, and (nil, nil) until there is a first sample.
function App:WindyDestination(bee)
	local position = self:Position(bee)
	if not position then
		return nil, nil
	end
	local now, track = os.clock(), self.WindyTrack
	if not track or track.bee ~= bee or now - track.at > 2 then
		self.WindyTrack = { bee = bee, at = now, position = position }
		return nil, nil
	end
	if now - track.at < 0.25 then
		return track.field, track.moving
	end
	local delta = Vector3.new(position.X - track.position.X, 0, position.Z - track.position.Z)
	local moving = delta.Magnitude / (now - track.at) > WINDY_TRAVEL_SPEED
	local field
	if moving then
		field = self:FieldAhead(position, delta.Unit)
	else
		field = self:Field(position, true)
	end
	self.WindyTrack = { bee = bee, at = now, position = position, field = field, moving = moving }
	return field, moving
end

-- Precise bees mark spots as "Crosshair" parts in workspace.Particles; standing on one gives a large
-- damage boost. Flint-coloured crosshairs are already spent. accept(position) filters candidates.
-- The live set of Crosshair parts, kept up to date by ChildAdded/ChildRemoved on workspace.Particles
-- instead of rescanning its many children every step (v3 plan: cheaper on weak devices).
function App:Crosshairs()
	local particles = workspace:FindFirstChild("Particles")
	if not particles then
		return {}
	end
	if typeof(particles) ~= "Instance" then
		-- Not a real folder (tests): scan.
		local marks = {}
		for _, child in ipairs(particles:GetChildren()) do
			if child.Name == "Crosshair" then
				marks[child] = true
			end
		end
		return marks
	end
	local tracker = self.CrosshairTracker
	if not tracker or tracker.folder ~= particles then
		tracker = { folder = particles, marks = {} }
		self.CrosshairTracker = tracker
		local function consider(child)
			if child.Parent == particles and child.Name == "Crosshair" and child:IsA("BasePart") then
				tracker.marks[child] = true
			end
		end
		for _, child in ipairs(particles:GetChildren()) do
			consider(child)
		end
		self:Connect(particles.ChildAdded, function(child)
			consider(child)
			task.defer(consider, child) -- in case it is named after it is parented
		end)
		self:Connect(particles.ChildRemoved, function(child)
			tracker.marks[child] = nil
		end)
	end
	return tracker.marks
end

function App:PreciseTarget(root, accept)
	if not self.Config.farmprecise or not root then
		return nil
	end
	self.TouchedPrecise = self.TouchedPrecise or {}
	local best, bestDistance
	for mark in pairs(self:Crosshairs()) do
		if
			mark.Parent
			and mark.Name == "Crosshair"
			and mark:IsA("BasePart")
			and mark.BrickColor.Name ~= "Flint"
			and os.clock() - (self.TouchedPrecise[mark] or -10) >= 3
			and accept(mark.Position)
		then
			local distance = Vector3.new(mark.Position.X - root.Position.X, 0, mark.Position.Z - root.Position.Z).Magnitude
			if not bestDistance or distance < bestDistance then
				best, bestDistance = mark, distance
			end
		end
	end
	return best
end

function App:FightWindy(bee, field, _, generation)
	local priorityInterrupt = self:MakePriorityInterrupt("wnd", { level = self:MonsterLevel(bee) })
	local before = table.clone(self:Inventory(true))
	local lastSeen = os.clock()
	local fields = { [field] = true }
	local lastLevel = self:MonsterLevel(bee)
	local counted, observed = {}, {}
	local kills = 0
	local function countDefeatedLevels()
		for monster, entry in pairs(observed) do
			if entry.humanoid.Health <= 0 and not counted[monster] then
				counted[monster] = true
				kills += 1
			end
		end
	end
	local function windyMonster()
		return self:FindMonster("Windy Bee")
	end
	-- Atlas walks under the Windy NPC and jumps until its fight starts.
	if not windyMonster() and bee.Parent then
		self:SetStatus("Chasing Windy at " .. field.Name)
		if priorityInterrupt() then return false end
		if not self:GoToField(field, generation, priorityInterrupt) then
			return false
		end
		local limit = os.clock() + 6
		while self:IsRunning(generation) and bee.Parent and not windyMonster() and os.clock() < limit do
			if priorityInterrupt() then return false end
			local position = self:Position(bee)
			local _, humanoid, root = self:Character()
			if not position or not root then
				break
			end
			local chaseLimit = os.clock() + 0.5
			self:WalkFieldPoint(Vector3.new(position.X, root.Position.Y, position.Z), generation, nil, nil, {}, 8, function()
				return priorityInterrupt() or os.clock() > chaseLimit or windyMonster() ~= nil
			end)
			humanoid.Jump = true
		end
		if not windyMonster() then
			self:RetryWindyLater(bee, WINDY_CHASE_RETRY)
			return false
		end
	end
	local first = windyMonster()
	if first and not Logic.windyAllowed(self.Config, self:MonsterLevel(first)) then
		self.Completed[bee], self.Completed[first] = true, true
		return false
	end
	while self:IsRunning(generation) do
		if priorityInterrupt() then return false end
		countDefeatedLevels()
		local monster = windyMonster()
		-- Windy climbs a level after each defeat; stop once it passes your maximum.
		if monster and not Logic.windyAllowed(self.Config, self:MonsterLevel(monster)) then
			self.Completed[monster] = true
			break
		end
		local target = monster or (bee.Parent and bee)
		local position = self:Position(target)
		local currentField = self:Field(position)
		if target and position and self:FieldAllowed(currentField) then
			self.Stats.s.windySeen = { job = self.Job, at = os.time() }
			field, lastSeen = currentField, os.clock()
			fields[field] = true
			lastLevel = self:MonsterLevel(target)
			self:SetStatus("Fighting Windy at " .. field.Name)
			if monster then
				local humanoid = monster:FindFirstChildOfClass("Humanoid")
				if humanoid then
					self:UseOil("Windy Bee")
					observed[monster] = { humanoid = humanoid, level = lastLevel }
				end
			end
			self:AtlasFarmStep(field, generation, {
				loot = true,
				origin = position - Vector3.new(0, 15, 0),
				range = 50,
				interrupt = priorityInterrupt,
			})
			if priorityInterrupt() then return false end
		else
			if os.clock() - lastSeen >= math.max(5, self.Config.windywait) then
				break
			end
			-- Atlas grabs Cloud Vials while Windy flies to its next field.
			self:SetStatus("Waiting for Windy's next level")
			self:AtlasFarmStep(field, generation, { loot = true, priorityIcon = "3030569073", interrupt = priorityInterrupt })
			if priorityInterrupt() then return false end
		end
	end
	if not self:IsRunning(generation) or priorityInterrupt() then
		return false
	end
	self:RetryWindyLater(bee, WINDY_RETURN_RETRY)
	countDefeatedLevels()
	self.PendingEventLoot = { kind = "wnd", before = before, fields = fields, kills = kills, level = lastLevel, tokens = 0 }
	return self:FinishEventLoot(generation)
end

function App:BossFieldPoints(field)
	local x, z = field.Size.X / 2 - 5, field.Size.Z / 2 - 5
	local points = {}
	for _, offset in ipairs({ { -x, -z }, { 0, -z }, { x, -z }, { x, 0 }, { x, z }, { 0, z }, { -x, z }, { -x, 0 } }) do
		points[#points + 1] = field.CFrame:PointToWorldSpace(Vector3.new(offset[1], 3, offset[2]))
	end
	return points
end

function App:MondoPathClear(monster, from, to, radius, escaping)
	local center = self:Position(monster)
	if not center then
		return false
	end
	local body = monster:FindFirstChild("HumanoidRootPart")
	local velocity = body and body.AssemblyLinearVelocity or Vector3.zero
	local ahead = center + Vector3.new(velocity.X, 0, velocity.Z) * 0.35
	local function clear(position)
		local safe, clearance = Logic.bossPathClear(from, to, position, radius)
		if safe or not escaping then
			return safe
		end
		local _, initial = Logic.bossPathClear(from, from, position, radius)
		return clearance + 0.01 >= initial
	end
	return clear(center) and clear(ahead)
end

function App:MondoFightPoint(field, from, center, hazards, radius, pathClear)
	local frame, size = field.CFrame, field.Size
	local localCenter = frame:PointToObjectSpace(center)
	local _, fromClearance = Logic.bossPathClear(from, from, center, radius)
	local best, bestDistance
	for i = 0, 15 do
		local angle = i * math.pi / 8
		local distanceFromMondo = radius + 6
		local x = localCenter.X + math.cos(angle) * distanceFromMondo
		local z = localCenter.Z + math.sin(angle) * distanceFromMondo
		if math.abs(x) <= size.X / 2 - 2 and math.abs(z) <= size.Z / 2 - 2 then
			local point = frame:PointToWorldSpace(Vector3.new(x, 3, z))
			local _, clearance = Logic.bossPathClear(from, point, center, radius)
			local distance = (point - from).Magnitude
			-- When already too close, allow a path that only increases the clearance.
			if clearance + 0.01 >= math.min(fromClearance, radius * radius)
				and (not pathClear or pathClear(from, point, true))
				and self:FieldPathSafe(from, point, hazards)
				and (not bestDistance or distance < bestDistance)
			then
				best, bestDistance = point, distance
			end
		end
	end
	return best
end

function App:BossFieldStep(field, generation, options)
	local character, ended = options.character, options.ended
	local interrupt = options.interrupt
	if (interrupt and interrupt()) or (ended and ended()) or not self:BossAlive(character, generation) then
		return false
	end
	local _, _, root = self:Character()
	local hazards = options.farm and self:Hazards(nil, options.monster) or {}
	local center = options.monster and self:Position(options.monster)
	local radius = options.radius or 0
	local function flatDistance(a, b)
		return Vector3.new(a.X - b.X, 0, a.Z - b.Z).Magnitude
	end
	local engage, pathClear = options.engagementRange, options.pathClear
	local function moveUnsafe(target)
		local current = options.monster and self:Position(options.monster)
		return (interrupt and interrupt()) or (ended and ended()) or (options.hit and options.hit())
			or (pathClear and not pathClear(root.Position, target, false))
			or (current and (flatDistance(root.Position, current) < radius
			or (engage and (flatDistance(target, current) > engage
				or not Logic.bossPathClear(root.Position, target, current, radius)))))
	end
	if center and engage then
		local distance = flatDistance(root.Position, center)
		if distance < radius or (not options.retreat and distance > engage)
			or not pathClear(root.Position, root.Position, false)
		then
			local point = self:MondoFightPoint(field, root.Position, center, hazards, radius, pathClear)
			if point then
				self:WalkBossPoint(point, generation, 2, character, function()
					if interrupt and interrupt() then return true end
					local current = self:Position(options.monster)
					if ended() or not current then
						return true
					end
					return (not options.retreat and options.hit and options.hit())
						or (not options.retreat and flatDistance(point, current) > engage)
						or not pathClear(root.Position, point, true)
				end)
			else
				self:CancelMovement()
			end
			Services.RunService.Heartbeat:Wait()
			return false
		end
	end
	if options.retreat then
		self:CancelMovement()
		Services.RunService.Heartbeat:Wait()
		return false
	end
	if options.farm and self:EscapeFieldMobs(field, generation, character, hazards, nil, function()
		return (interrupt and interrupt()) or (ended and ended()) or (options.hit and options.hit())
			or (pathClear and not pathClear(root.Position, root.Position, false))
	end) then
		return false
	end

	local folder = workspace:FindFirstChild("Collectibles")
	local selected, selectedIcon, score
	local fieldFrame, halfX, halfZ = field.CFrame, field.Size.X / 2 + 3, field.Size.Z / 2 + 3
	local function inField(position)
		local point = fieldFrame:PointToObjectSpace(position)
		return math.abs(point.X) <= halfX and math.abs(point.Z) <= halfZ and (not engage or math.abs(point.Y) <= 12)
	end
	for _, token in ipairs(folder and folder:GetChildren() or {}) do
		if
			token:IsA("BasePart")
			and token.Transparency < 0.1
			and not self:TokenTaken(token)
			and os.clock() - (self.SeenTokens[token] or -10) >= 0.8
			and inField(token.Position)
			and (not engage or not center or flatDistance(token.Position, center) <= engage)
		then
			local icon = self:TokenIcon(token)
			local skipped = Logic.lootSkipped(icon)
			local safe = (not pathClear or pathClear(root.Position, token.Position, false))
				and (not center or Logic.bossPathClear(root.Position, token.Position, center, radius))
				and (not options.farm or self:FieldPathSafe(root.Position, token.Position, hazards))
			local allowed = (token.Position - (options.origin or field.Position)).Magnitude <= (options.range or 150)
			if options.minY and token.Position.Y < options.minY then
				allowed = false
			end
			local distance = (token.Position - root.Position).Magnitude
			local rank = distance - (options.tokenLink and icon == "1629547638" and 100000 or 0)
			if not skipped and safe and allowed and (not score or rank < score) then
				selected, selectedIcon, score = token, icon, rank
			end
		end
	end
	local target = selected and selected.Position
	local precise
	-- Precise targets come before ordinary tokens in every boss fight; loot windows skip them.
	if not options.loot and not (selected and Logic.rareLootPriority(self.Config, selectedIcon)) then
		local mark = self:PreciseTarget(root, function(point)
			return inField(point) and (not pathClear or pathClear(root.Position, point, false))
				and (not engage or not center or (flatDistance(point, center) >= radius + 1 and flatDistance(point, center) <= engage))
				and (point - (options.origin or field.Position)).Magnitude <= (options.range or 150)
				and (not options.minY or point.Y >= options.minY)
				and (not options.farm or (self:SafePosition(point, nil, hazards) and self:FieldPathSafe(root.Position, point, hazards)))
				and (not center or Logic.bossPathClear(root.Position, point, center, radius))
		end)
		if mark then
			precise = mark
			selected, target = nil, mark.Position
		end
	end

	if target then
		if selected then
			self.SeenTokens[selected] = os.clock()
		end
		if selected and Logic.rareLootPriority(self.Config, selectedIcon) then
			self:MoveTo(target, generation, function() return moveUnsafe(target) end)
		elseif self:WalkBossPoint(target, generation, precise and 2 or 3, character, function()
			return moveUnsafe(target)
		end, true, selected) and precise then
			self.TouchedPrecise[precise] = os.clock()
		end
		if selected then
			return self:ObserveTokenPickup(selected, generation)
		end
	else
		if engage then
			self:CancelMovement()
		end
		Services.RunService.Heartbeat:Wait()
	end
	return false
end

function App:FightMondo(monster, field, generation)
	local priorityInterrupt = self:MakePriorityInterrupt("mon", { level = self:MonsterLevel(monster) })
	local character = select(1, self:Character())
	if not character then
		return false
	end
	local before, level = table.clone(self:Inventory(true)), self:MonsterLevel(monster)
	local humanoid = monster:FindFirstChildOfClass("Humanoid")
	local center = self:Position(monster)
	local _, playerHumanoid, root = self:Character()
	if not root or not center or not humanoid then
		return false
	end
	local function ended()
		return not monster.Parent or humanoid.Health <= 0
	end
	local radius, engagementRange = 18, 30
	local health, recoverAt, healing = playerHumanoid.Health, 0, false
	local function hit()
		if playerHumanoid.Health < health then
			recoverAt = os.clock() + 4
			return true
		end
		return false
	end
	local function pathClear(from, to, escaping)
		return self:MondoPathClear(monster, from, to, radius, escaping)
	end
	if not ended() and (self:Field(root.Position) ~= field or math.abs(root.Position.Y - field.Position.Y) > 12) then
		if priorityInterrupt() then return false end
		local entry = self:MondoFightPoint(field, root.Position, center, self:Hazards(nil, monster), radius, pathClear)
		if (not entry or not self:MoveTo(entry, generation, function()
			return priorityInterrupt() or ended() or hit() or not pathClear(root.Position, entry, false)
		end)) and not ended() then
			return false
		end
	end

	while self:BossAlive(character, generation) and not ended() do
		if priorityInterrupt() then return false end
		hit()
		health = playerHumanoid.Health
		local ratio = health / math.max(1, playerHumanoid.MaxHealth)
		healing = ratio < (healing and 0.8 or 0.65)
		local retreat = healing or os.clock() < recoverAt
		radius = retreat and 31 or 18
		if not retreat then
			self:UseOil("Mondo Chick")
		end
		self:SetStatus(retreat and "Backing away from Mondo Chick" or "Fighting Mondo Chick")
		self:BossFieldStep(field, generation, {
			character = character,
			monster = monster,
			ended = ended,
			hit = hit,
			retreat = retreat,
			pathClear = pathClear,
			radius = radius,
			engagementRange = engagementRange,
			farm = true,
			interrupt = priorityInterrupt,
		})
		if priorityInterrupt() then return false end
	end
	if not self:BossAlive(character, generation) then
		return false
	end
	self:CancelMovement()
	self.Completed[monster] = true
	self.PendingEventLoot = {
		kind = "mon",
		before = before,
		fields = { [field] = true },
		level = level,
		tokens = 0,
	}
	return self:FinishEventLoot(generation)
end

function App:FinishEventLoot(generation)
	local pending = self.PendingEventLoot
	if not pending then
		return true
	end
	local character = select(1, self:Character())
	if not character then
		return false
	end
	for field in pairs(pending.fields) do
		self:SetStatus("Collecting " .. (pending.kind == "wnd" and "Windy" or "Mondo") .. " loot")
		local options = pending.kind == "mon" and { skipFieldApproach = true } or nil
		-- Up to 15 s (30 s while drops remain), ending once nothing wanted is left: 6 s left Mondo drops behind.
		local count, done = self:AtlasLoot(field, 15, generation, character, options)
		pending.tokens += count
		if not done and not self:LootGiveUp(pending, generation, pending.kind == "wnd" and "Windy" or "Mondo") then
			return false
		end
		pending.fields[field] = nil
	end
	self:RecordLoot(pending.kind, pending.before)
	if pending.kind == "wnd" then
		self.Stats.s.windy += pending.kills
		self.Stats.twindy += pending.kills
		self.Stats.s.wtokens += pending.tokens
		if pending.kills > 0 then
			self:Event(
				"wnd",
				"Windy Bee defeated",
				{ Levels = pending.kills, Level = pending.level, Tokens = pending.tokens }
			)
		end
	else
		self.Stats.s.mondo += 1
		self.Stats.tmondo += 1
		self.Stats.s.mtokens += pending.tokens
		self:Event("mon", "Mondo Chick defeated", { Level = pending.level, Tokens = pending.tokens })
	end
	self.PendingEventLoot = nil
	return true
end

local Backend = {}
App.Backend = Backend

function Backend:Role()
	return App.Config.donthop and "main" or "solo"
end

function Backend:Request(path, payload, timeout, attempts)
	local url = App.Config.relay:gsub("/+$", "")
	if url ~= Defaults.relay then
		return nil, "Use the BubbleHop relay URL"
	end
	return App:Request({
		Url = url .. path,
		Method = payload and "POST" or "GET",
		Headers = { ["Content-Type"] = "text/plain", ["X-BubbleHop-Client"] = CLIENT_KEY },
		Body = payload and Http:JSONEncode(payload) or nil,
	}, timeout or 6, attempts)
end

function Backend:Publish(message, timeout)
	if App.Config.room == "" then
		return false
	end
	local response = self:Request("/" .. Logic.topic(App.Config.room), message, timeout, timeout and 1 or 2)
	return response ~= nil and response.StatusCode >= 200 and response.StatusCode < 300
end

function Backend:PairEnabled()
	return not App.Config.nobackend and type(App.Config.pairKey) == "string" and App.Config.pairKey ~= ""
end

function Backend:PairTopic()
	return Logic.topic("pair:" .. tostring(App.Config.pairKey or ""))
end

function Backend:PairPublish(message)
	if not self:PairEnabled() then
		return false
	end
	local response = self:Request("/" .. self:PairTopic(), message, 6, 1)
	return response ~= nil and response.StatusCode >= 200 and response.StatusCode < 300
end

local PAIR_INTENT_TTL = 90
local PAIR_PEER_TTL = 45

function Backend:PairTargetId(event)
	if type(event) ~= "table" or type(event.job) ~= "string" or event.kind ~= "vic" then
		return nil
	end
	local field = type(event.field) == "string" and event.field:sub(1, 80) or "?"
	return table.concat({ event.job, field, tostring(tonumber(event.lvl) or 0), event.gifted and "1" or "0" }, "|")
end

function Backend:PairSendIntent(event)
	if not self:PairEnabled() or type(event) ~= "table" or event.kind ~= "vic" then
		return event
	end
	local targetId = self:PairTargetId(event)
	if not targetId or App.PairRoom.closed[targetId] then
		return event
	end
	local maximum = Logic.number(event.maxPlayers, 6, 1, 50)
	local reportedPlayers = tonumber(event.players)
	-- Do not advertise a pair when the report lacks capacity data; the old solo-hop
	-- behavior is safer than guessing that an unknown server has two free places.
	if not reportedPlayers then return event end
	local players = Logic.number(reportedPlayers, maximum, 0, 50)
	local freesReporterSlot = event.hold == true
	-- A full report, or a report without room for two arrivals, remains a normal single-account hop.
	if players >= maximum or maximum - players + (freesReporterSlot and 1 or 0) < 2 then
		self:PairRelease(targetId, "reported-full")
		return event
	end
	local published = self:PairPublish({
		t = "intent", uid = Player.UserId, name = Player.Name, job = event.job,
		targetId = targetId, kind = "vic", field = event.field,
		lvl = tonumber(event.lvl) or 0, gifted = event.gifted == true,
		players = players, maxPlayers = maximum, hold = freesReporterSlot, created = os.time(),
	})
	if not published then return event end
	event.pair, event.pairTargetId = true, targetId
	App.PairTargetId = targetId
	return event
end

function Backend:PairAccept(event)
	if not self:PairEnabled() or type(event) ~= "table" or event.pair ~= true then
		return
	end
	self:PairPublish({ t = "accept", uid = Player.UserId, name = Player.Name,
		job = App.Job, targetId = event.pairTargetId, host = event.pairPartnerUserId })
	App.PairTargetId = event.pairTargetId
end

function Backend:PairRelease(targetId, reason)
	if not self:PairEnabled() or type(targetId) ~= "string" or targetId == "" then
		return
	end
	self:PairPublish({ t = "release", uid = Player.UserId, name = Player.Name,
		job = App.Job, targetId = targetId, reason = tostring(reason or "released"):sub(1, 32) })
	App.PairRoom.closed[targetId] = { at = os.time(), reason = tostring(reason or "released"):sub(1, 32) }
	App.PairRoom.intents[targetId] = nil
	if App.PairTargetId == targetId then
		App.PairTargetId = nil
	end
end

function Backend:HandlePairEnvelope(envelope)
	local room = App.PairRoom
	if type(envelope) ~= "table" or envelope.event ~= "message"
		or type(envelope.id) ~= "string" or #envelope.id == 0 or #envelope.id > 128
		or type(envelope.message) ~= "string" or #envelope.message > 4096
		or room.ids[envelope.id] then
		return
	end
	local now = os.time()
	local timestamp = Logic.number(envelope.time, nil, 0)
	timestamp = timestamp and math.floor(timestamp - (tonumber(App.ClockOffset) or 0) + 0.5)
	if not timestamp or timestamp < now - 600 or timestamp > now + 60 then
		return
	end
	room.ids[envelope.id], room.cursor = now, envelope.id
	local ok, message = pcall(Http.JSONDecode, Http, envelope.message)
	if not ok or type(message) ~= "table" then
		return
	end
	local uid = tonumber(message.uid)
	local targetId = type(message.targetId) == "string" and #message.targetId <= 180 and message.targetId or nil
	if not uid or uid <= 0 or uid == Player.UserId then
		return
	end
	local job = type(message.job) == "string" and #message.job == 36
		and message.job:match("^%x+%-%x+%-%x+%-%x+%-%x+$") and message.job or nil
	local name = type(message.name) == "string" and message.name:sub(1, 32) or "Paired account"
	if message.t == "intent" and targetId and job and message.kind == "vic" then
		room.intents[targetId] = {
			uid = uid, name = name, job = job, targetId = targetId,
			kind = "vic", field = type(message.field) == "string" and message.field:sub(1, 80) or "?",
			lvl = Logic.number(message.lvl, 0, 0, 25), gifted = message.gifted == true,
			players = Logic.number(message.players, 0, 0, 50),
			maxPlayers = Logic.number(message.maxPlayers, 6, 1, 50),
			created = timestamp, last = timestamp,
		}
	elseif (message.t == "accept" or message.t == "ready" or message.t == "presence" or message.t == "go") and job then
		-- Keep a live target discoverable while its owner is already fighting. The paired account
		-- may still be loading in another server; its late arrival should skip the wait, not miss the find.
		local intent = targetId and room.intents[targetId]
		if intent and intent.uid == uid then
			intent.last = timestamp
		end
		local peer = room.peers[uid] or {}
		local previousTarget = peer.targetId
		peer.uid, peer.name, peer.job, peer.last = uid, name, job, timestamp
		if targetId then
			if previousTarget ~= targetId then
				peer.ready, peer.go = false, false
			end
			peer.targetId = targetId
		elseif message.t == "presence" then
			peer.targetId, peer.ready, peer.go = nil, false, false
		end
		if message.t == "accept" then
			peer.accepted = true
		elseif message.t == "ready" then
			peer.ready = message.ready == true
		elseif message.t == "go" then
			peer.ready, peer.go = true, true
		elseif message.t == "presence" and targetId then
			peer.ready = message.ready == true
		end
		room.peers[uid] = peer
	elseif (message.t == "release" or message.t == "done") and targetId then
		room.closed[targetId] = { at = timestamp, reason = tostring(message.reason or message.t):sub(1, 32) }
		room.intents[targetId] = nil
	end
end

function Backend:PollPair()
	local room, config = App.PairRoom, App.Config
	if not self:PairEnabled() then
		return
	end
	local requestedKey, requestedRelay = config.pairKey, config.relay
	local topic = self:PairTopic()
	if room.topic ~= topic then
		App.PairRoom = Logic.newPairRoom()
		room = App.PairRoom
		room.topic = topic
	end
	if os.clock() < room.nextPoll then
		return
	end
	room.nextPoll = os.clock() + 2.5
	local longPoll = os.clock() >= (room.shortPollUntil or 0)
	local path = "/" .. topic .. "/json?poll=1&since=" .. Http:UrlEncode(room.cursor or "5m")
	local response = self:Request(path .. (longPoll and "&wait=25" or ""), nil, longPoll and 28 or 6)
	if not App:OwnsClient() or App.PairRoom ~= room or App.Config.pairKey ~= requestedKey or App.Config.relay ~= requestedRelay then
		return
	end
	if not response or response.StatusCode ~= 200 then
		if longPoll and (not response or response.StatusCode == 400 or response.StatusCode == 422) then
			room.shortPollUntil = os.clock() + 60
			room.nextPoll = os.clock() + 1
			return
		end
		room.failures += 1
		room.nextPoll = os.clock() + math.min(30, 2 * 2 ^ math.min(room.failures, 4))
		return
	end
	room.failures = 0
	local lines = 0
	for line in response.Body:gmatch("[^\r\n]+") do
		lines += 1
		if lines > 128 then break end
		local ok, envelope = pcall(Http.JSONDecode, Http, line)
		if ok then self:HandlePairEnvelope(envelope) end
	end
	local now = os.time()
	for key, item in pairs(room.intents) do
		if now - item.last > PAIR_INTENT_TTL or room.closed[key] then room.intents[key] = nil end
	end
	for uid, peer in pairs(room.peers) do
		if now - peer.last > PAIR_PEER_TTL then room.peers[uid] = nil end
	end
	for key, item in pairs(room.closed) do
		if now - item.at > 180 then room.closed[key] = nil end
	end
	local idCount = 0
	for id, seenAt in pairs(room.ids) do
		if now - seenAt > 600 or idCount >= 512 then
			room.ids[id] = nil
		else
			idCount += 1
		end
	end
end

function Backend:PairHeartbeatLoop()
	while App:OwnsClient() do
		if self:PairEnabled() then
			local take = App.Take
			pcall(self.PairPublish, self, {
				t = "presence", uid = Player.UserId, name = Player.Name, job = App.Job,
				targetId = take and take.pair and take.pairTargetId or nil,
				ready = take and take.pair == true and App:OwnHive() ~= nil or false,
			})
		end
		task.wait(8)
	end
end

function Backend:PairEvent()
	if not self:PairEnabled() then return nil end
	local room, now = App.PairRoom, os.time()
	local best
	for targetId, event in pairs(room.intents) do
		if event.uid ~= Player.UserId and event.job ~= App.Job and now - event.last < PAIR_INTENT_TTL
			and not room.closed[targetId]
			and event.maxPlayers - event.players + (event.hold and 1 or 0) >= 2 then
			if not best or event.created < best.created or (event.created == best.created and event.uid < best.uid) then
				best = event
			end
		end
	end
	if not best then return nil end
	return {
		job = best.job, kind = "vic", lvl = best.lvl, gifted = best.gifted,
		field = best.field, players = best.players, maxPlayers = best.maxPlayers,
		last = best.last, hold = best.hold == true, by = best.name,
		pair = true, pairTargetId = best.targetId, pairPartnerUserId = best.uid,
	}
end

function Backend:PairStatus()
	if not self:PairEnabled() then return "Off" end
	local now = os.time()
	for uid, peer in pairs(App.PairRoom.peers) do
		if uid ~= Player.UserId and now - peer.last < PAIR_PEER_TTL then
			return peer.name .. (peer.ready and " · hive claimed" or " · connected")
		end
	end
	return "Waiting for paired account"
end

function App:WaitForPairHive(generation, field, level, gifted)
	local take = self.Take
	if not take or take.kind ~= "vic" or take.pair ~= true or not Backend:PairEnabled() then
		return true
	end
	local targetId = take.pairTargetId
	if type(targetId) ~= "string" or targetId == "" then return true end
	if (take.field and field and take.field ~= field.Name)
		or (take.lvl and tonumber(take.lvl) ~= tonumber(level))
		or take.gifted ~= (gifted == true) then
		Backend:PairRelease(targetId, "target-mismatch")
		self:SetStatus("Paired Vicious target did not match; continuing alone")
		return true
	end
	-- A short default protects farming uptime; the setting can be raised when both clients load slowly.
	local waitSeconds = Logic.number(self.Config.pairWaitSeconds, 10, 0, 45)
	if waitSeconds <= 0 then
		-- Skip the barrier, but keep the intent alive so the other account can still join this
		-- Vicious server while the first account is fighting it.
		Backend:PairPublish({ t = "go", uid = Player.UserId, name = Player.Name,
			job = self.Job, targetId = targetId, ready = true, solo = true })
		self:SetStatus("Pair wait disabled; continuing while partner can still join")
		return true
	end
	local deadline = os.clock() + waitSeconds
	local nextReady, nextGo = 0, 0
	local fullCheckAfter = os.clock() + 1.25 -- let an already-arrived partner's accept/ready message replicate
	self:SetStatus("Waiting for paired account to claim its hive")
	while self:IsRunning(generation) and os.clock() < deadline do
		local now = os.time()
		local partnerReady, partnerGo, partnerUserId = false, false, take.pairPartnerUserId
		for uid, peer in pairs(self.PairRoom.peers) do
			if uid ~= Player.UserId and peer.targetId == targetId and now - peer.last < PAIR_PEER_TTL then
				partnerUserId = partnerUserId or uid
				if peer.job == self.Job and peer.ready == true then
					partnerReady, partnerGo = true, peer.go == true
				end
			end
		end
		-- Two-phase barrier: once both have claimed, each sends GO and waits until it has
		-- observed the other account's GO. This prevents the first account from killing the
		-- target before the second has even cleared its own hive wait.
		if partnerReady and now >= nextGo then
			Backend:PairPublish({ t = "go", uid = Player.UserId, name = Player.Name,
				job = self.Job, targetId = targetId, ready = true })
			nextGo = now + 1
		end
		if partnerReady and partnerGo then
			self:SetStatus("Both paired accounts claimed their hives; starting together")
			return true
		end
		local partnerInServer = false
		if partnerUserId then
			for _, other in ipairs(Services.Players:GetPlayers()) do
				if other.UserId == partnerUserId then partnerInServer = true; break end
			end
		end
		local playerCount = #Services.Players:GetPlayers()
		local maxPlayers = Services.Players.MaxPlayers or 6
		if playerCount >= maxPlayers and not partnerInServer and os.clock() >= fullCheckAfter then
			Backend:PairRelease(targetId, "server-full")
			self:SetStatus("Server is full; continuing without waiting for the paired account")
			return true
		end
		if now >= nextReady then
			Backend:PairPublish({ t = "ready", uid = Player.UserId, name = Player.Name,
				job = self.Job, targetId = targetId, ready = true, field = field and field.Name,
				lvl = level, gifted = gifted == true })
			nextReady = now + 2
		end
		if self.PairRoom.closed[targetId] then
			self:SetStatus("Pair wait released; continuing the Vicious hunt")
			return true
		end
		task.wait(0.25)
	end
	if not self:IsRunning(generation) then
		return false
	end
	-- Timeout ends only this account's wait. Do not close the target: a paired account
	-- still on its previous server can follow the live intent and will see this GO message.
	Backend:PairPublish({ t = "go", uid = Player.UserId, name = Player.Name,
		job = self.Job, targetId = targetId, ready = true, solo = true })
	self:SetStatus("Pair wait expired; fighting now. Partner can still join this target")
	return true
end

function Backend:HandleEnvelope(envelope)
	local room = App.Room
	if
		type(envelope) ~= "table"
		or envelope.event ~= "message"
		or type(envelope.id) ~= "string"
		or #envelope.id == 0
		or #envelope.id > 128
		or type(envelope.message) ~= "string"
		or #envelope.message > 8192
		or room.ids[envelope.id]
	then
		return
	end
	local now = os.time()
	local timestamp = Logic.number(envelope.time, nil, 0)
	-- Relay time to device time (App.ClockOffset comes from the relay's Date header).
	timestamp = timestamp and math.floor(timestamp - (tonumber(App.ClockOffset) or 0) + 0.5)
	if not timestamp or timestamp < now - 600 or timestamp > now + 60 then
		return
	end
	room.ids[envelope.id], room.cursor = now, envelope.id
	local ok, message = pcall(Http.JSONDecode, Http, envelope.message)
	if not ok or type(message) ~= "table" then
		return
	end
	local named = type(message.name) == "string" and #message.name <= 32 and message.name:match("^[%w_]+$")
	if message.t == "cmd" then
		-- A dashboard command was queued for an account in this room: check in now instead of at the next pace.
		if message.name == Player.Name then
			App.Dashboard.nextPoll = 0
		end
	elseif message.t == "here" and named and now - timestamp < 90 then
		room.peers[message.name] = { role = message.role, mode = message.mode, job = message.job, last = timestamp }
	elseif type(message.job) == "string" and #message.job == 36 and message.job:match("^%x+%-%x+%-%x+%-%x+%-%x+$") then
		if message.t == "seen" then
			room.visited[message.job] = now
		elseif message.t == "take" then
			for key, event in pairs(room.events) do
				if event.job == message.job then
					room.events[key] = nil
				end
			end
		elseif message.t == "gone" then
			-- R4: the searcher holding that server's slot saw the target disappear, so do not hop to it.
			local field = type(message.field) == "string" and message.field:sub(1, 80) or "?"
			local key = message.job .. ":" .. tostring(message.kind) .. ":" .. field
			if room.events[key] then
				room.events[key] = nil
				Backend:CountReport("warned")
			end
		elseif message.t == "vic" or message.t == "spr" or message.t == "wnd" or message.t == "mon" then
			local age = math.max(0, now - timestamp)
			if age < App:ReportTTL() then
				room.events[message.job .. ":" .. message.t .. ":" .. (type(message.field) == "string" and message.field:sub(
					1,
					80
				) or "?")] =
					{
						job = message.job,
						kind = message.t,
						lvl = Logic.number(message.lvl, 0, 0, 25),
						gifted = message.gifted == true,
						hold = message.hold == true,
						field = type(message.field) == "string" and message.field:sub(1, 80) or "?",
						rarity = type(message.rarity) == "string" and message.rarity:sub(1, 16) or nil,
						players = tonumber(message.players) and Logic.number(message.players, 0, 0, 50) or nil,
						maxPlayers = tonumber(message.maxPlayers) and Logic.number(message.maxPlayers, 1, 1, 50) or 6,
						last = now - age,
						by = message.by,
					}
			end
		end
	end
end

-- Keep room traffic alive during target fights so new higher-priority reports are not missed.
local function pollDue(room)
	-- Keep polling during fights. A higher-priority report can then be queued and taken
	-- at the next safe task boundary instead of remaining invisible until the fight ends.
	if room.paused then
		room.paused, room.nextPoll = nil, 0
	end
	return os.clock() >= room.nextPoll
end

-- Adds one to a report outcome the Main did not take itself (R4): "warned" (a searcher said it was gone) or
-- "expired" (it aged out untaken, including reports this Main's settings skip). Sent with the takes counts.
function Backend:CountReport(outcome)
	local stats = App.Stats and App.Stats.s
	if type(stats) ~= "table" then
		return
	end
	local takes = type(stats.takes) == "table" and stats.takes or {}
	takes[outcome] = Logic.number(takes[outcome], 0, 0) + 1
	stats.takes = takes
end

-- Forgets target reports after 90 seconds, plus other room state when it is too old or beyond its cap.
function Backend:ExpireRoom(room)
	local now = os.time()
	for job, event in pairs(room.events) do
		if now - event.last >= App:ReportTTL() then
			room.events[job] = nil
			self:CountReport("expired")
		end
	end
	for _, entries in ipairs({
		{ room.ids, 600, 2048 },
		{ room.visited, 600, 512 },
		{ room.peers, 90, 512 },
		{ room.skipped, 240, 512 },
	}) do
		local count = 0
		for key, value in pairs(entries[1]) do
			local timestamp = type(value) == "table" and value.last or value
			if now - timestamp > entries[2] or count >= entries[3] then
				entries[1][key] = nil
			else
				count += 1
			end
		end
	end
end

function Backend:PollRoom()
	local room, config = App.Room, App.Config
	if config.nobackend or config.room == "" or not pollDue(room) then
		return
	end
	local requestedRoom, requestedRelay = config.room, config.relay
	local topic = Logic.topic(requestedRoom)
	if room.topic ~= topic then
		room.topic, room.cursor, room.events, room.ids, room.peers, room.visited = topic, nil, {}, {}, {}, {}
		room.skipped = {}
	end
	room.nextPoll = os.clock() + 3
	local longPoll = os.clock() >= (room.shortPollUntil or 0)
	local path = "/" .. topic .. "/json?poll=1&since=" .. Http:UrlEncode(room.cursor or "5m")
	local response = self:Request(path .. (longPoll and "&wait=25" or ""), nil, longPoll and 28 or 6)
	if
		not App:OwnsClient()
		or App.Room ~= room
		or App.Config.room ~= requestedRoom
		or App.Config.relay ~= requestedRelay
	then
		return
	end
	if not response or response.StatusCode ~= 200 then
		if longPoll and (not response or response.StatusCode == 400 or response.StatusCode == 422) then
			room.shortPollUntil = os.clock() + 60
			room.nextPoll = os.clock() + 1
			return
		end
		room.failures += 1
		room.nextPoll = os.clock() + math.min(60, 3 * 2 ^ math.min(room.failures, 5))
		return
	end
	room.failures = 0
	for key, value in pairs(type(response.Headers) == "table" and response.Headers or {}) do
		if type(key) == "string" and key:lower() == "x-bubblehop-long-poll" and value == "1" then
			room.nextPoll = os.clock() + 0.25
			break
		end
	end
	local lines = 0
	for line in response.Body:gmatch("[^\r\n]+") do
		lines += 1
		if lines > 256 then
			break
		end
		local ok, envelope = pcall(Http.JSONDecode, Http, line)
		if ok then
			self:HandleEnvelope(envelope)
		end
	end
	self:ExpireRoom(room)
end

function Backend:Heartbeat()
	if App.Config.nobackend or App.Config.room == "" then
		return
	end
	local sprouts = {}
	for _, rarity in ipairs(Logic.SproutRarities) do
		if Logic.modeEnabled(App.Config, "spr") and (Logic.sproutAllowed(App.Config, rarity)
			or Logic.isStarPriorityTarget(App.Config, "spr", { rarity = rarity })) then
			sprouts[#sprouts + 1] = rarity
		end
	end
	-- Searchers keep only the rarities listed here, so an unrecognised sprout is listed when it is allowed.
	if Logic.modeEnabled(App.Config, "spr") and (Logic.sproutAllowed(App.Config, "Unknown")
		or Logic.isStarPriorityTarget(App.Config, "spr", { rarity = "Unknown" })) then
		sprouts[#sprouts + 1] = "Unknown"
	end
	self:Publish({
		t = "here",
		nonce = Http:GenerateGUID(false),
		name = Player.Name,
		role = self:Role() == "main" and "Main" or "Solo",
		mode = App.Config.mode,
		s = { sprouts = sprouts },
		job = App.Job,
	})
end

-- Presence goes out once a minute: the relay and the searchers only need to know the account is alive.
function Backend:HeartbeatLoop()
	while App:OwnsClient() do
		local ok, message = pcall(self.Heartbeat, self)
		if not ok then
			App:Log("Room heartbeat failed " .. tostring(message))
		end
		task.wait(60)
	end
end

-- True when a searcher in the room is working: the relay counted one in its last dashboard reply, or one has
-- checked in ("here") recently.
function Backend:SearchersActive()
	local now = os.time()
	local counted = App.Room.searchers
	if counted and counted.count > 0 and counted.room == App.Config.room and now - counted.at < 150 then
		return true
	end
	for name, peer in pairs(App.Room.peers) do
		if name ~= Player.Name and peer.role == "Alt" and now - (tonumber(peer.last) or 0) < 120 then
			return true
		end
	end
	-- A report from another account in the last 2 minutes also proves searchers are working, even if
	-- their "here" check-ins were missed.
	for _, event in pairs(App.Room.events) do
		if event.by ~= Player.Name and now - (tonumber(event.last) or 0) < App:ReportTTL() then
			return true
		end
	end
	return false
end

function Backend:NextEvent()
	if App.Config.nobackend then
		return nil
	end
	local room, now = App.Room, os.time()
	local zones = workspace:FindFirstChild("FlowerZones")
	local paired = self:PairEvent()
	if paired and now - (tonumber(paired.last) or 0) < App:ReportTTL()
		and Logic.modeEnabled(App.Config, "vic")
		and (Logic.vicAllowed(App.Config, paired.lvl, paired.gifted)
			or Logic.isStarPriorityTarget(App.Config, "vic", paired)) then
		local pairedField = zones and zones:FindFirstChild(paired.field)
		if not pairedField or App:FieldAllowed(pairedField) then return paired end
	end
	local best
	for _, event in pairs(room.events) do
		local skippedAt = room.skipped and room.skipped[event.job]
		local field = zones and zones:FindFirstChild(event.field)
		local matching = Logic.modeEnabled(App.Config, event.kind)
			and event.job ~= App.Job
			and now - event.last < App:ReportTTL()
			and (not skippedAt or now - skippedAt >= 240)
			-- Hopping to a find in a field we are not allowed into yet would only waste the trip.
			and (not field or App:FieldAllowed(field, event.kind == "spr" and App.Config.fieldsoff or nil))
		if event.kind == "mon" then
			matching = matching and App:BeeCount() >= 25
		elseif event.kind == "vic" then
			matching = matching and (Logic.vicAllowed(App.Config, event.lvl, event.gifted)
				or Logic.isStarPriorityTarget(App.Config, "vic", event))
		elseif event.kind == "wnd" then
			matching = matching and (Logic.windyAllowed(App.Config, event.lvl)
				or Logic.isStarPriorityTarget(App.Config, "wnd", event))
		elseif event.kind == "spr" then
			matching = matching and (Logic.sproutAllowed(App.Config, event.rarity)
				or Logic.isStarPriorityTarget(App.Config, "spr", event))
		end
		if matching and (not best or Logic.eventBefore(event, best, App.Stats and App.Stats.vicodds, App.Config)) then
			best = event
		end
	end
	return best
end

-- Read-only view of eligible reports for the in-game queue monitor. This deliberately
-- mirrors NextEvent's eligibility checks but keeps lower numeric priorities visible as queued items.
function Backend:QueueSnapshot()
	local snapshot = {}
	if App.Config.nobackend or App.Config.room == "" then
		return snapshot
	end
	local room, now = App.Room, os.time()
	local zones = workspace:FindFirstChild("FlowerZones")
	local nextEvent = self:NextEvent()
	for key, event in pairs(room.events) do
		local skippedAt = room.skipped and room.skipped[event.job]
		local field = zones and zones:FindFirstChild(event.field)
		local matching = Logic.modeEnabled(App.Config, event.kind)
			and event.job ~= App.Job
			and now - event.last < App:ReportTTL()
			and (not skippedAt or now - skippedAt >= 240)
			and (not field or App:FieldAllowed(field, event.kind == "spr" and App.Config.fieldsoff or nil))
		if event.kind == "mon" then
			matching = matching and App:BeeCount() >= 25
		elseif event.kind == "vic" then
			matching = matching and (Logic.vicAllowed(App.Config, event.lvl, event.gifted)
				or Logic.isStarPriorityTarget(App.Config, "vic", event))
		elseif event.kind == "wnd" then
			matching = matching and (Logic.windyAllowed(App.Config, event.lvl)
				or Logic.isStarPriorityTarget(App.Config, "wnd", event))
		elseif event.kind == "spr" then
			matching = matching and (Logic.sproutAllowed(App.Config, event.rarity)
				or Logic.isStarPriorityTarget(App.Config, "spr", event))
		end
		if matching then
			local star = Logic.isStarPriorityTarget(App.Config, event.kind, event)
			snapshot[#snapshot + 1] = {
				key = key,
				event = event,
				priority = Logic.targetPriority(App.Config, event.kind, event),
				detailPriority = event.kind == "vic" and Logic.vicLevelPriority(App.Config, event.lvl) or nil,
				star = star,
				isNext = event == nextEvent,
				age = math.max(0, now - (tonumber(event.last) or now)),
				remaining = math.max(0, App:ReportTTL() - math.max(0, now - (tonumber(event.last) or now))),
			}
		end
	end
	table.sort(snapshot, function(a, b)
		local odds = App.Stats and App.Stats.vicodds
		if Logic.eventBefore(a.event, b.event, odds, App.Config) then
			return true
		elseif Logic.eventBefore(b.event, a.event, odds, App.Config) then
			return false
		end
		return tostring(a.key) < tostring(b.key)
	end)
	return snapshot
end

function Backend:DashboardCode()
	if self.Code then
		return self.Code
	end
	local code = App:Read("BubbleHop/dashcode.txt", "", true)
	code = type(code) == "string" and code:match("^%s*([a-z0-9]+)%s*$") or nil
	if not code or #code < 8 or #code > 32 then
		code = Http:GenerateGUID(false):gsub("%-", ""):lower():sub(1, 24)
		App:Write("BubbleHop/dashcode.txt", code, true)
	end
	self.Code = code
	return code
end

function Backend:Command(command)
	if App.Config.nobackend or type(command) ~= "table" or not App:OwnsClient() then
		return
	end
	local action, value, key = command.a, command.v, command.k
	if action == "start" then
		App:Start()
	elseif action == "stop" then
		App:Stop("Stop from the dashboard")
	elseif action == "restart" then
		App:Stop("restart from the dashboard")
		App:Start()
	elseif action == "config" and type(value) == "table" then
		local ok, reason = App:ImportConfig(Http:JSONEncode({ format = "BubbleHop", version = 1, settings = value }))
		App:Log(ok and "Dashboard config applied" or "Dashboard config rejected: " .. tostring(reason))
		App:Notify(ok and "Config updated from the dashboard" or "Dashboard config rejected")
	elseif action == "update" then
		local ok, reason = App:Update("main")
		App:Log(ok and "Updating from the pinned MainV4.lua source"
			or "Update failed: " .. tostring(reason))
	elseif action == "hop" or action == "rejoin" then
		if App.Running then
			App:Hop(App.Generation, action == "rejoin" and App.Job or nil, true)
		end
	elseif action == "mode" and table.find(Choices.mode, value) then
		local running = App.Running
		if running then
			App:Stop("mode change from the dashboard")
		end
		App:SetOption("mode", value)
		App.Config.hopvic, App.Config.hopsprouts, App.Config.hopwindy =
			value == "vichop", value == "sprouts", value == "windy"
		App:Save()
		App:RefreshControls()
		if running then
			App:Start()
		end
	elseif action == "set" and key == "role" and table.find({ "main", "solo" }, value) then
		local running = App.Running
		App:Stop("role change from the dashboard")
		App.Config.donthop = value == "main"
		App:Save()
		App:RefreshControls()
		if running then
			App:Start()
		end
	elseif
		action == "set"
		and table.find({
			"maxplayers",
			"donthop",
			"preferlow",
			"popups",
			"farmbasic",
			"farmrare",
			"farmmoon",
			"farmepic",
			"farmlegendary",
			"farmsupreme",
			"farmgummy",
			"farmfestive",
			"hopvic",
			"hopsprouts",
			"hopwindy",
			"mondo",
		}, key)
	then
		App:SetOption(key, value)
	end
end

-- The dashboard command receipts for one dashboard code, kept for an hour so a command is never run twice.
function Backend:LoadDashboardReceipts(dashboard, receiptPath)
	dashboard.receiptPath = receiptPath
	dashboard.commands = {}
	dashboard.receipts = App:Read(receiptPath, {})
	if type(dashboard.receipts) ~= "table" then
		dashboard.receipts = {}
	end
	for id, timestamp in pairs(dashboard.receipts) do
		if type(id) == "string" and type(timestamp) == "number" and os.time() - timestamp < 3600 then
			dashboard.commands[id] = timestamp
		else
			dashboard.receipts[id] = nil
		end
	end
end

-- What one check-in tells the dashboard about this account.
function Backend:DashboardState()
	return {
		on = App.Running,
		sid = App.Stats.s.id,
		sent = DateTime.now().UnixTimestampMillis,
		uptime = App.Stats.ttime + (App.Running and math.max(0, os.clock() - App.ActiveClock) or 0),
		-- What it is hunting right now (a reported Windy, a sprout...), not just the setting.
		mode = (App.ActiveMode == "vichop" or App.ActiveMode == "sprouts" or App.ActiveMode == "windy")
				and App.ActiveMode
			or App.Config.mode,
		waitingForReports = App.ActiveTask == nil and App.Status == "Waiting for searcher reports",
		takes = type(App.Stats.s.takes) == "table" and App.Stats.s.takes or nil,
		issue = type(App.Stats.issue) == "table" and App.Stats.issue or nil,
		status = App.Stuck and ("%s (stuck %d min)"):format(tostring(App.Status), App.Stuck) or App.Status,
		players = #Services.Players:GetPlayers(),
		started = App.Stats.s.start,
		ver = App.Version,
		bees = App:BeeCount(),
		job = App.Job,
		room = App.Config.room,
		personalRoom = App:PersonalRoomKey(),
		hasHook = App:WebhookURL("vic") ~= "" or App:WebhookURL("report") ~= ""
			or App:WebhookURL("spr") ~= "" or App:WebhookURL("planters") ~= ""
			or App:WebhookURL("wnd") ~= "" or App:WebhookURL("mon") ~= "" or App:WebhookURL("boss") ~= "",
		health = {
			route = tonumber(App.Stats.s.routeBlocked) or 0,
			toy = tonumber(App.Stats.s.toyFails) or 0,
			caps = #(App.MissingCapabilities or {}),
			clockoff = math.floor(math.abs(tonumber(App.ClockOffset) or 0) + 0.5),
			cancels = tonumber(App.Stats.s.cancels) or 0,
			stuckloads = tonumber(App.Stats.s.stuckloads) or 0,
			keys = tonumber(App.Stats.s.hivekeys) or 0,
		},
		s = App.Stats.s,
		cfg = {
			role = self:Role(),
			maxplayers = App.Config.maxplayers,
			donthop = App.Config.donthop,
			preferlow = App.Config.preferlow,
			popups = App.Config.popups,
			farmbasic = App.Config.farmbasic,
			farmrare = App.Config.farmrare,
			farmmoon = App.Config.farmmoon,
			farmepic = App.Config.farmepic,
			farmlegendary = App.Config.farmlegendary,
			farmsupreme = App.Config.farmsupreme,
			farmgummy = App.Config.farmgummy,
			farmfestive = App.Config.farmfestive,
			hopvic = App.Config.hopvic,
			hopsprouts = App.Config.hopsprouts,
			hopwindy = App.Config.hopwindy,
			mondo = App.Config.mondo,
		},
	}
end

-- The relay's count of accounts scanning for this room, with when and for which room it was given. Only sent
-- for an account that has a room, and not by an older relay.
function Backend:NoteSearchers(body, room)
	local count = body.searchers
	App.Room.searchers = type(count) == "number" and room ~= "" and { count = count, at = os.time(), room = room } or nil
end

-- Runs new dashboard commands (at most 24 a check-in), each once: its receipt is saved before it runs.
function Backend:RunDashboardCommands(dashboard, body, receiptPath)
	for index, command in ipairs(body.c) do
		if index > 24 then
			break
		end
		if type(command) == "table" then
			local id = command.id
			if type(id) == "string" and #id > 0 and #id <= 128 and not dashboard.commands[id] then
				dashboard.commands[id] = os.time()
				dashboard.receipts[id] = os.time()
				if not App:Write(receiptPath, dashboard.receipts) then
					dashboard.commands[id], dashboard.receipts[id] = nil, nil
					App:Log("Dashboard command skipped: cannot save receipt")
					continue
				end
				task.spawn(function()
					local success, message = pcall(self.Command, self, command)
					if not success then
						App:Log("Dashboard command failed " .. tostring(message))
					end
				end)
			end
		end
	end
end

function Backend:PollDashboard()
	local dashboard = App.Dashboard
	if App.Config.nobackend or not App.Config.dashboard or dashboard.inFlight or os.clock() < dashboard.nextPoll then
		return
	end
	dashboard.nextPoll = os.clock() + 15
	local receiptCode = self:DashboardCode()
	local receiptRelay, requestedRoom = App.Config.relay, App.Room
	local receiptPath = App.Prefix .. ".commands-" .. receiptCode .. ".json"
	if dashboard.receiptPath ~= receiptPath then
		self:LoadDashboardReceipts(dashboard, receiptPath)
	end
	local acknowledgements = {}
	for id in pairs(dashboard.receipts) do
		if #acknowledgements >= 200 then
			break
		end
		table.insert(acknowledgements, id)
	end
	local events = table.clone(dashboard.events)
	local payload = {
		nid = dashboard.notice,
		evts = events,
		ack = acknowledgements,
		st = self:DashboardState(),
	}
	dashboard.inFlight = true
	local requested, response = pcall(
		self.Request,
		self,
		"/h/s?code=" .. self:DashboardCode() .. "&name=" .. Http:UrlEncode(Player.Name),
		payload
	)
	dashboard.inFlight = false
	if not requested then
		response = nil
	end
	if
		not App:OwnsClient()
		or App.Config.nobackend
		or not App.Config.dashboard
		or App.Room ~= requestedRoom
		or self:DashboardCode() ~= receiptCode
		or App.Config.relay ~= receiptRelay
	then
		return
	end
	if not response or response.StatusCode ~= 200 then
		dashboard.failures += 1
		dashboard.nextPoll = os.clock() + math.min(120, 5 * 2 ^ math.min(5, dashboard.failures))
		return
	end
	local ok, body = pcall(Http.JSONDecode, Http, tostring(response.Body))
	if not ok or type(body) ~= "table" then
		return
	end
	dashboard.failures = 0
	dashboard.nextPoll = os.clock() + Logic.number(body.n, 15, 3, 60)
	self:NoteSearchers(body, payload.st.room)
	local sentEvents, delivered = {}, {}
	for _, event in ipairs(events) do
		sentEvents[event.id or event] = true
	end
	if type(body.evack) == "table" then
		for _, id in ipairs(body.evack) do
			if type(id) == "string" and sentEvents[id] then
				delivered[id] = true
			end
		end
	else
		delivered = sentEvents
	end
	local previousCount = #dashboard.events
	for index = previousCount, 1, -1 do
		local event = dashboard.events[index]
		if delivered[event.id or event] then
			table.remove(dashboard.events, index)
		end
	end
	if #dashboard.events ~= previousCount then
		App:Write(App.Prefix .. ".events.json", dashboard.events)
	end
	if #acknowledgements > 0 then
		for _, id in ipairs(acknowledgements) do
			dashboard.receipts[id] = nil
		end
		App:Write(receiptPath, dashboard.receipts)
	end
	for id, timestamp in pairs(dashboard.commands) do
		if os.time() - timestamp > 3600 then
			dashboard.commands[id] = nil
		end
	end
	if type(body.notice) == "table" and body.notice.id ~= dashboard.notice then
		dashboard.notice = body.notice.id
		App:Notify(tostring(body.notice.text or ""))
	end
	if type(body.c) == "table" then
		self:RunDashboardCommands(dashboard, body, receiptPath)
	end
end

-- The auto-execute file is only a thin bootstrap for the same canonical source.
-- It deliberately does not load source snapshots or discover other files as code.
function App:EnsureBoot()
	local boot = ([=[
local environment = getgenv()
if environment.queue == false then return end
if environment._bhReadableBoot == game.JobId and environment.BubbleHop and environment.BubbleHop.Alive then return end
if environment._bhReadableBootLoading == game.JobId then return end
environment._bhReadableBootLoading = game.JobId
local sourceUrl = %q
local marker = %q
task.spawn(function()
    for attempt = 1, 3 do
        if environment.queue == false then break end
        local ok, message = pcall(function()
            local source = game:HttpGet(sourceUrl)
            local stamp = 'getgenv()._bhMainRelease = "'
            assert(type(source) == "string" and #source > 10000 and source:sub(1, #stamp) == stamp and source:find(marker, 1, true), "Rejected non-canonical BubbleHop source")
            local chunk, reason = loadstring(source)
            assert(type(chunk) == "function", reason or "BubbleHop source did not compile")
            chunk()
        end)
        local app = environment.BubbleHop
        if ok and app and app.Alive and app.StartupReady ~= false then
            environment._bhReadableBoot = game.JobId
            environment._bhReadableBootLoading = nil
            return
        end
        warn("[BubbleHop] canonical reload attempt " .. attempt .. " failed: " .. tostring(message))
        if attempt < 3 then task.wait(attempt) end
    end
    environment._bhReadableBootLoading = nil
end)
]=]):format(CANONICAL_SOURCE_URL, SOURCE_MARKER)

	if self:Read("BubbleHop/readable_boot.lua", nil, true) == boot then
		return true
	end
	return self:Write("BubbleHop/readable_boot.lua", boot, true)
end

-- Updates are accepted only from the single canonical MainV4.lua URL. No canary URL,
-- dashboard-provided URL, local source candidate, or previous-build fallback is executable.
function App:Update(channel)
	if channel ~= nil and channel ~= "main" then
		return false, "Only the pinned MainV4.lua source is allowed"
	end
	local fetched, source = pcall(function()
		return game:HttpGet(CANONICAL_SOURCE_URL .. "?t=" .. os.time())
	end)
	if not fetched then
		return false, "Pinned GitHub fetch failed: " .. tostring(source)
	end
	local stamp = 'getgenv()._bhMainRelease = "'
	if type(source) ~= "string"
		or #source < 10000
		or #source > 2097152
		or source:sub(1, #stamp) ~= stamp
		or not source:find(SOURCE_MARKER, 1, true)
	then
		return false, "Pinned MainV4.lua download failed validation"
	end
	local chunk, reason = loadstring(source)
	if type(chunk) ~= "function" then
		return false, "Pinned MainV4.lua did not compile: " .. tostring(reason)
	end
	if not self:Write(self.SourceFile, source, true) then
		return false, "Could not save the pinned source snapshot"
	end
	if self.Running then
		self:Save()
	end
	task.spawn(chunk)
	return true
end

-- One page of Roblox's public server list as compact rows for the backend: {servers = {{id,
-- playing, max}, ...}, next = cursor}. cursor "" is the first page; emptiest servers come first.
function App:FetchServerPage(cursor, order, timeout)
	local url = ("https://games.roblox.com/v1/games/%d/servers/Public?sortOrder=%s&excludeFullGames=true&limit=100"):format(
		PLACE_ID,
		order == "Desc" and "Desc" or "Asc"
	)
	if type(cursor) == "string" and cursor ~= "" then
		url ..= "&cursor=" .. Http:UrlEncode(cursor)
	end
	local response = self:Request({ Url = url, Method = "GET" }, timeout)
	if not response or response.StatusCode ~= 200 then
		return nil
	end
	local ok, body = pcall(Http.JSONDecode, Http, response.Body)
	if not ok or type(body) ~= "table" or type(body.data) ~= "table" then
		return nil
	end
	local rows = {}
	for _, server in ipairs(body.data) do
		if type(server.id) == "string" and type(server.playing) == "number" and type(server.maxPlayers) == "number" then
			rows[#rows + 1] = { server.id, math.floor(server.playing), math.floor(server.maxPlayers) }
		end
	end
	return { servers = rows, next = type(body.nextPageCursor) == "string" and body.nextPageCursor or nil }
end

-- Ask the backend for the next server. It keeps one shared directory and gives every account a
-- different server: not taken by another account, not visited recently, not just scanned by the
-- room's searchers, under "Max in server", emptier and older first. When its directory runs low it
-- asks us to load one page of Roblox's list for it. Returns nil when the backend cannot help.
function App:LeaseServer(generation, deadline)
	-- Saved in Stats because the script reloads in every server.
	if self.Config.nobackend or self.Config.relay:gsub("/+$", "") ~= Defaults.relay or os.time() < (tonumber(self.Stats.leaseRetry) or 0) then
		return nil
	end
	local failed = self.FailedServer
	self.FailedServer = nil
	local function ask(page)
		local remaining = deadline - os.clock()
		if remaining <= 0 or not self:IsRunning(generation) then
			return nil
		end
		local response = Backend:Request("/h/hop?name=" .. Http:UrlEncode(Player.Name), {
			room = self.Config.room ~= "" and self.Config.room or nil,
			job = self.Job,
			-- A Main only reports the server it leaves as seen; it is not a searcher and must not be counted as one.
			scanned = not self.Config.donthop or nil,
			seen = self.Config.donthop or nil,
			failed = failed,
			maxp = self.Config.maxplayers,
			list = page,
		}, remaining)
		if not response or response.StatusCode ~= 200 then
			-- Let a slow or temporarily unavailable relay recover. An unsupported route stays out longer.
			local code = response and response.StatusCode
			local transient = not code or code == 429 or code >= 500
			self.Stats.leaseRetry = os.time() + (transient and 15 or 300)
			return nil
		end
		local ok, body = pcall(Http.JSONDecode, Http, response.Body)
		return ok and type(body) == "table" and body or nil
	end
	local answer = ask(nil)
	local remaining = deadline - os.clock()
	if answer and answer.fetch ~= nil and remaining > 0 and self:IsRunning(generation) then
		-- If the page cannot be loaded (rate limit, expired cursor), an empty page restarts the
		-- backend's crawl instead of leaving every client stuck on the same bad cursor.
		answer = ask(self:FetchServerPage(answer.fetch, nil, remaining) or { servers = {} })
	end
	local job = answer and answer.job
	return type(job) == "string" and #job == 36 and job ~= self.Job and job or nil
end

function App:PickServer(generation)
	local started = os.clock()
	local deadline = started + 3
	local now = os.time()
	local function occupied(job)
		for name, peer in pairs(self.Room.peers) do
			if name ~= Player.Name and peer.job == job and now - peer.last < 90 then
				return true
			end
		end
		return false
	end
	local leased = not self.Config.nobackend and self:LeaseServer(generation, started + 1)
	if leased and not occupied(leased) then
		return leased
	end
	local cursor, candidates = nil, {}
	for job, timestamp in pairs(self.SeenServers) do
		if now - (tonumber(timestamp) or 0) > math.max(3600, self.Config.seenmins * 60) then
			self.SeenServers[job] = nil
		end
	end
	for _ = 1, 3 do
		local remaining = deadline - os.clock()
		if remaining <= 0 or not self:IsRunning(generation) then
			return nil
		end
		local page = self:FetchServerPage(cursor, self.Config.preferlow and "Asc" or "Desc", remaining)
		if not page then
			break
		end
		for _, row in ipairs(page.servers) do
			local server = { id = row[1], playing = row[2], maxPlayers = row[3] }
			if
				Logic.serverAllowed(
					server,
					self.Job,
					self.Config.maxplayers,
					self.SeenServers,
					now,
					self.Config.seenmins * 60
				)
			then
				if not occupied(server.id) then
					table.insert(candidates, server)
				end
			end
		end
		cursor = page.next
		if #candidates > 0 or not cursor then
			break
		end
	end
	if #candidates == 0 then
		return nil
	end
	if self.Config.preferlow then
		table.sort(candidates, function(left, right)
			return left.playing < right.playing
		end)
	end
	return candidates[math.random(1, math.min(#candidates, 8))].id
end

-- A hop from the farm loop, or from the scheduler's task thread (v3), keeps the loop; any other caller (a manual hop)
-- stops the loop first and restarts it if the hop fails (resumeWorker).
-- Work that must finish before any hop (a fight, a sprout, pending loot, the blessing). Sets the status when busy.
function App:HopBlocked()
	if
		self.ActiveTask
		or self.ActiveSprout
		or self.PendingSproutLoot -- never leave after a sprout pops until its drops are collected or retries exhaust
		or self.PendingBossLoot
		or (self.Config.planters and self.PendingPlanterLoot)
		or self.PendingEventLoot
		or self.BlessingBusy
		or self.BlessingOwnChallenge
	then
		self:SetStatus("Finishing current tasks before hopping")
		return true
	end
	return false
end

-- Tells the room this account is taking the find in `destination`, and drops that server's other reports.
function App:AnnounceTake(destination)
	-- Sent alongside the teleport rather than before it: the teleport takes seconds, so the message still goes out,
	-- and a searcher holding the slot leaves while Roblox is already starting the join.
	local hold = self.HopHold
	task.spawn(function()
		pcall(Backend.Publish, Backend, { t = "take", job = destination }, hold and 2 or 1)
	end)
	for key, event in pairs(self.Room.events) do
		if event.job == destination then
			self.Room.events[key] = nil
		end
	end
end

-- Waits for one teleport attempt: 10 s for Roblox to start it (or until the full-server deadline), then up to 60 s
-- once a transfer is under way (2.14.8). Marks TeleportFailed when it never happens.
function App:AwaitTeleport(generation, fullDeadline)
	local deadline = math.min(os.clock() + 10, fullDeadline or math.huge)
	local transferDeadline
	while self:IsRunning(generation) and not self.TeleportFailed do
		if self.TeleportInProgress and not transferDeadline then
			transferDeadline = os.clock() + 60
			self:SetStatus("Roblox is transferring to another server")
		end
		local remaining = (transferDeadline or deadline) - os.clock()
		if remaining <= 0 then
			self.TeleportFailed = true
			self:Log(transferDeadline and "Server transfer timed out" or "Teleport did not start")
			break
		end
		task.wait(math.min(0.2, remaining))
	end
end

-- Waits the configured minimum interval from the last recorded transfer attempt. The timestamp is
-- stored in Stats so it survives the canonical-source reload after a successful teleport.
function App:WaitHopCooldown(generation)
	local delay = Logic.number(self.Config.minHopDelay, 0, 0, 10)
	local last = Logic.number(self.Stats.lastHopAt, 0, 0)
	while delay > 0 and self:IsRunning(generation) do
		local now = DateTime.now().UnixTimestampMillis / 1000
		local remaining = delay - math.max(0, now - last)
		if remaining <= 0 then return true end
		self:SetStatus(("Hop cooldown: %ds"):format(math.ceil(remaining)))
		task.wait(math.min(0.25, remaining))
	end
	return self:IsRunning(generation)
end

-- The teleport attempts of one hop. Returns the full-server deadline (set when a reported server was full) and
-- whether the hop was abandoned because the backend was turned off meanwhile.
function App:TeleportAttempts(generation, destination, reported)
	-- A searcher in a full server keeps its slot until it sees our "take", then needs a few seconds to
	-- teleport out. Always give a reported server that time: the relay can drop the "hold" flag, and
	-- giving up after 8 seconds lost finds in full servers.
	local held = reported
	local maxAttempts = 6
	local fullDeadline
	for attempt = 1, maxAttempts do
		if reported and self.Config.nobackend then
			return fullDeadline, true
		end
		if not self:IsRunning(generation) or (fullDeadline and os.clock() >= fullDeadline) then
			break
		end
		local server = destination
		if not server then
			self:SetStatus("Looking up a new server")
			local picked, result = pcall(self.PickServer, self, generation)
			if picked then
				server = result
			else
				self:Log("Server lookup failed: " .. tostring(result):sub(1, 120))
			end
		end
		if not self:IsRunning(generation) then
			break
		end
		if not self:WaitHopCooldown(generation) then
			break
		end
		-- Matchmaking (no server picked) is remembered so the next server can tell if it sent us back.
		self.Stats.matchmade = not server and os.time() or nil
		self.Stats.lastHopAt = DateTime.now().UnixTimestampMillis / 1000
		self:Save()
		self:SetStatus("Hopping (attempt " .. attempt .. ")")
		pcall(Services.TeleportService.TeleportCancel, Services.TeleportService)
		self.TeleportFailed, self.TeleportFull, self.TeleportInProgress = false, false, false
		if server then
			self.SeenServers[server] = os.time()
			self:Write(self.Prefix .. ".seen.json", self.SeenServers)
		end
		local ok, message = pcall(function()
			if server then
				Services.TeleportService:TeleportToPlaceInstance(PLACE_ID, server, Player)
			else
				Services.TeleportService:Teleport(PLACE_ID, Player)
			end
		end)
		if not ok then
			self.TeleportFull = self.TeleportFull or Logic.serverFull(nil, message)
			self:Log("Teleport rejected " .. tostring(message):sub(1, 120))
		end
		if ok then
			self:AwaitTeleport(generation, fullDeadline)
		end
		if server and (not ok or self.TeleportFailed) then
			self.FailedServer = server
		end
		if not self:IsRunning(generation) then
			break
		end
		if reported and self.TeleportFull then
			fullDeadline = fullDeadline or os.clock() + (held and 20 or 8)
		elseif not reported and (not self.Config.donthop or self.Config.nobackend) and destination ~= self.Job then
			destination = nil
		end
		if reported and not fullDeadline and attempt >= 2 then
			break
		end
		if attempt < maxAttempts then
			if fullDeadline then
				local remaining = fullDeadline - os.clock()
				if remaining <= 0 then
					break
				end
				self:SetStatus("Server full. Waiting for a slot")
				task.wait(math.min(attempt + 2, remaining))
			else
				task.wait(math.min(attempt, 3))
			end
		end
	end
	return fullDeadline, false
end

-- After the attempts ran out: a reported server is skipped and counted as a failed join; the status says why.
function App:HopGaveUp(generation, destination, reported, room, fullDeadline)
	if self:IsRunning(generation) then
		if reported then
			if self.Room == room then
				room.skipped[destination] = os.time()
			end
			if type(self.Stats.take) == "table" and self.Stats.take.job == destination then
				local savedTake = self.Stats.take
				if savedTake.pair and savedTake.pairTargetId then
					Backend:PairRelease(savedTake.pairTargetId, "joinfail")
				end
				self.Stats.take = nil
				self:NoteTake("joinfail")
			end
			pcall(Services.TeleportService.TeleportCancel, Services.TeleportService)
			self:SetStatus(
				fullDeadline and "Server full. Checking the next report"
					or "Server unavailable. Checking the next report"
			)
		else
			self:SetStatus("Teleport attempts exhausted. Retrying on the next scan")
		end
	end
end

function App:Hop(generation, destination, manual, hiveUnavailable)
	if not self:IsRunning(generation) or self.Hopping or (self.Config.donthop and not self.Config.nobackend and not manual and not destination) then
		return false
	end
	if self:HopBlocked() then
		return false
	end
	if Environment.queue ~= false and not self.BootReady then
		self:SetStatus("Reload loader is unavailable. Check executor file permissions")
		return false
	end
	self.Hopping = true
	local resumeWorker = self.FarmWorker and self.FarmWorker ~= coroutine.running() and self.TaskThread ~= coroutine.running()
	if resumeWorker then
		-- A worker cancelled while converting never reaches StopConversion, and a stuck Converting flag would stop
		-- the collector for the rest of the server if the hop then fails.
		if self.Converting then
			self:StopConversion()
		end
		pcall(task.cancel, self.FarmWorker)
		self.FarmWorker = nil
		self.Generation += 1
		generation = self.Generation
	end
	self:CancelMovement()
	-- Hops to a searcher's find are urgent: the find is gone within minutes.
	local urgent = destination ~= nil and destination ~= self.Job and not manual
	local ready, prepared, reason = pcall(self.PrepareHop, self, generation, urgent, hiveUnavailable, not destination and (not manual or self.TaskKind == "idle"))
	if not ready then
		self:Log("Before-hop work failed: " .. tostring(prepared))
		prepared, reason = false, "Before-hop work failed. See console"
	end
	if not prepared then
		self:FinishHop(generation, resumeWorker)
		if self:IsRunning(generation) then
			self:SetStatus(reason or "Finishing work before hopping")
		end
		return false
	end
	local room = self.Room
	local reported = destination and destination ~= self.Job and not manual
	if reported and self.Config.nobackend then
		self:FinishHop(generation, resumeWorker)
		return false
	end
	if destination and destination ~= self.Job and not self.Config.nobackend then
		self:AnnounceTake(destination)
	end
	if self.Take then
		-- Leaving before the reported target was fought: it was not found here.
		self:NoteTake("gone")
	end
	self:Save()
	if QueueTeleport and Environment.queue ~= false then
		pcall(QueueTeleport, TELEPORT_BOOTSTRAP)
	elseif Environment.queue ~= false then
		self:Log("Executor has no teleport queue. Put the generated BubbleHop/readable_boot.lua in autoexec for canonical-source reloads")
	end
	local fullDeadline, aborted = self:TeleportAttempts(generation, destination, reported)
	if aborted then
		self:FinishHop(generation, resumeWorker)
		return false
	end
	self:HopGaveUp(generation, destination, reported, room, fullDeadline)
	self:FinishHop(generation, resumeWorker)
	return false
end

-- Roblox matchmaking, used when no server could be looked up, can put us back in a server we just left (users saw
-- "joins you to the same server"). Hop again at once, at most REPEAT_BOUNCES times in 10 minutes, unless there is
-- something to hunt right here.
local REPEAT_BOUNCES = 3
function App:BounceRepeat(generation)
	local now = os.time()
	local count = now - Logic.number(self.Stats.repeatAt, 0, 0) < 600 and Logic.number(self.Stats.repeatHops, 0, 0) or 0
	if count >= REPEAT_BOUNCES or self:FindTarget() then
		return false
	end
	self.Stats.repeatHops, self.Stats.repeatAt = count + 1, now
	self:Log("Roblox matchmaking sent us back to a server we were just in; hopping again")
	self:SetStatus("Back in a server we just left. Hopping again")
	return self:Hop(generation, nil, true, true)
end

function App:FinishHop(generation, resumeWorker)
	if self.Generation ~= generation then
		return
	end
	self.Hopping = false
	if resumeWorker and self.Running and not self.FarmWorker then
		self.Running = false
		self:Start()
	end
end

function App:BalloonBlessingRemaining()
	local ok, started = pcall(function()
		if not self.BuffTile then
			self.BuffTile = require(Storage.Gui.TileDisplay.BuffTile)
		end
		return self.BuffTile.GetBuffInfo("Balloon Blessing")
	end)
	if not ok or type(started) ~= "number" or started > os.time() then
		return nil
	end
	return math.max(0, 3600 - (os.time() - started))
end

function App:RoboChallenge()
	local challenges = self:Cache().RoboChallenges
	local active = challenges and challenges.ActiveChallenge
	if active and active.RoundState ~= "Lost" and active.RoundState ~= "Complete" then
		return active
	end
	return nil
end

-- Robo Bear's platform when a Balloon Blessing refresh is due and possible, else nil. Marks the attempt
-- (next one in 5 minutes) once the blessing is low enough, so a refresh that cannot happen is not
-- checked every loop pass.
function App:BlessingPlatform()
	if not self.Config.refreshblessing or os.time() < (self.Stats.nextBlessingAttempt or 0) then
		return nil
	end
	local remaining = self:BalloonBlessingRemaining()
	if not remaining or remaining <= 0 or remaining > self.Config.blessingminutes * 60 or self:RoboChallenge() then
		return nil
	end
	self.Stats.nextBlessingAttempt = os.time() + 300
	self:Save()
	if (tonumber(self:Inventory().RoboPass) or 0) < 1 or self:BeeCount() < 25 then
		return nil
	end
	local ok, unlocked = pcall(function()
		return require(Storage.StatReqs).Check(self:Cache(), { Type = "Completed Quests", Name = "Robo1" })
	end)
	if not ok or not unlocked then
		return nil
	end
	local npcs = workspace:FindFirstChild("NPCs")
	local robo = npcs and npcs:FindFirstChild("Robo Bear")
	return robo and robo:FindFirstChild("Platform") or nil
end

-- interrupt: give up this attempt before the Robo Bear challenge starts (and retry in 30 s) when it
-- returns true. A challenge already started is always ended.
function App:RefreshBalloonBlessing(generation, interrupt)
	local owned = self.BlessingOwnChallenge
	if not owned then
		local platform = self:BlessingPlatform()
		if not platform then
			return true
		end
		self.BlessingBusy = true
		self:SetStatus("Refreshing Balloon Blessing")
		local moved = self:MoveTo(platform.Position + Vector3.new(0, 3, 0), generation, interrupt)
		if interrupt and interrupt() then
			self.BlessingBusy = false
			self.Stats.nextBlessingAttempt = os.time() + 30
			return true
		end
		if not moved or not self:IsRunning(generation) then
			self.BlessingBusy = false
			return false
		end
		if not self:Remote("SelectNPCOption", "StartRoboBearChallenge") then
			self.BlessingBusy = false
			return true
		end
		local deadline = os.clock() + 8
		repeat
			task.wait(0.2)
		until self:RoboChallenge() or os.clock() >= deadline or not self:IsRunning(generation)
		if not self:RoboChallenge() then
			self.BlessingBusy = false
			self:Log("Balloon refresh: RBC did not start")
			return true
		end
		self.BlessingOwnChallenge = true
	end
	self.BlessingBusy = true
	self:Remote("RoboBearRoundEnd", true)
	local deadline = os.clock() + 8
	repeat
		task.wait(0.2)
	until not self:RoboChallenge() or os.clock() >= deadline
	if self:RoboChallenge() then
		self.BlessingBusy = false
		-- Give up after a few tries so a stuck challenge cannot stall the farm loop forever.
		self.BlessingEndTries = (self.BlessingEndTries or 0) + 1
		if self.BlessingEndTries < 5 then
			return false
		end
		self:Log("Balloon refresh: the Robo Bear challenge would not end; carrying on")
	end
	self.BlessingOwnChallenge, self.BlessingBusy, self.BlessingEndTries = nil, false, nil
	pcall(function()
		require(Storage.Gui.RoboBearGui).ClosePromptBox()
	end)
	local remaining = self:BalloonBlessingRemaining()
	self:Log(
		remaining and remaining > self.Config.blessingminutes * 60 and "Balloon Blessing refreshed"
			or "Balloon refresh ended; waiting before another attempt"
	)
	self:Save()
	return true
end

-- Work to finish before leaving a server. urgent (a hop to a searcher's find) only finishes work
-- already in progress and skips planter and boss rounds, which can take minutes.
function App:PrepareHop(generation, urgent, hiveUnavailable, yieldToReport)
	if self.ActiveTask or self.BlessingBusy then
		return false, "Finishing current task"
	end
	if self.ActiveSprout and not self.PendingSproutLoot then
		return false, "Finishing the current sprout before hopping"
	end
	if not self:FinishSproutLoot(generation) then
		return false, "Finishing sprout loot before hopping"
	end
	if not self:FinishEventLoot(generation) then
		return false, "Finishing loot"
	end
	if (self.BlessingOwnChallenge or (not urgent and self:OwnHive())) and not self:RefreshBalloonBlessing(generation) then
		return false, "Finishing Balloon Blessing refresh"
	end
	if not self:IsRunning(generation) then
		return false
	end
	if urgent then
		return self:IsRunning(generation)
	end
	local function reportReady()
		return yieldToReport and self.Config.room ~= "" and Backend:NextEvent() ~= nil
	end
	if reportReady() then
		return false, "Taking a searcher report before a solo hop"
	end
	self:SetStatus("Checking planters before hopping")
	self.NextPlanterCheck = 0
	if self:ManagePlanters(generation, reportReady) == false then
		return false, "Collecting planter loot before hopping"
	end
	if not self:IsRunning(generation) then
		return false
	end
	if self:OwnHive() then
		self:TrackMode("bosses")
		self:SetStatus("Checking bosses before hopping")
		if self:ManageBosses(generation, reportReady) == false then
			return false, "Waiting for enabled bosses to finish"
		end
		self.NextPlanterCheck = 0
		if self:ManagePlanters(generation, reportReady) == false then
			return false, "Collecting planter loot before hopping"
		end
	end
	if reportReady() then
		return false, "Taking a searcher report before a solo hop"
	end
	if not hiveUnavailable and self:FindTarget() then
		return false, "Finishing remaining targets before hopping"
	end
	return self:IsRunning(generation)
end

local NectarFields = {
	comforting = { "Pine Tree Forest", "Bamboo Field", "Dandelion Field" },
	invigorating = { "Pepper Patch", "Mountain Top Field", "Cactus Field", "Clover Field" },
	refreshing = { "Coconut Field", "Strawberry Field", "Blue Flower Field" },
	satisfying = { "Pumpkin Patch", "Pineapple Patch", "Sunflower Field" },
	motivating = { "Rose Field", "Spider Field", "Stump Field", "Mushroom Field" },
}
local NectarIcons = {
	["8137322789"] = "comforting",
	["8137317537"] = "motivating",
	["8137320184"] = "satisfying",
	["8137318809"] = "refreshing",
	["8137321630"] = "invigorating",
}
local PlanterRank = {
	["Plastic Planter"] = 2,
	["Candy Planter"] = 4,
	["Red Clay Planter"] = 6,
	["Blue Clay Planter"] = 6,
	["Tacky Planter"] = 8,
	["Pesticide Planter"] = 10,
	["Hydroponic Planter"] = 12,
	["Heat-Treated Planter"] = 12,
	["Petal Planter"] = 14,
	["The Planter Of Plenty"] = 16,
}

local PlanterHours = table.clone(PlanterRank)
PlanterHours["Paper Planter"], PlanterHours["Ticket Planter"] = 1, 2
PlanterHours["Sticker Planter"], PlanterHours["Festive Planter"] = 3, 4

local ManualPlanterTypes = {
	["Paper Planter"] = true, ["Ticket Planter"] = true, ["Sticker Planter"] = true,
	["Festive Planter"] = true, ["Plastic Planter"] = true, ["Candy Planter"] = true,
	["Red Clay Planter"] = true, ["Blue Clay Planter"] = true, ["Tacky Planter"] = true,
	["Pesticide Planter"] = true, ["Petal Planter"] = true, ["Heat-Treated Planter"] = true,
	["Hydroponic Planter"] = true, ["The Planter Of Plenty"] = true,
}
local ManualFieldTypes = {
	["Sunflower Field"] = true, ["Dandelion Field"] = true, ["Mushroom Field"] = true,
	["Blue Flower Field"] = true, ["Clover Field"] = true, ["Spider Field"] = true,
	["Strawberry Field"] = true, ["Bamboo Field"] = true, ["Pineapple Patch"] = true,
	["Stump Field"] = true, ["Cactus Field"] = true, ["Pumpkin Patch"] = true,
	["Pine Tree Forest"] = true, ["Rose Field"] = true, ["Mountain Top Field"] = true,
	["Pepper Patch"] = true, ["Coconut Field"] = true, ["Ant Field"] = true,
	["Blue Brick Field"] = true, ["Hub Field"] = true, ["Mixed Brick Field"] = true,
	["Red Brick Field"] = true, ["White Brick Field"] = true,
}
local MANUAL_PLANTER_SLOTS, MANUAL_FIELD_SLOTS = 3, 5
local PLANTER_GLITTER_COOLDOWN_SECONDS = 15 * 60 + 5 -- 15:05, shared by every planter/field

function App:NormalizePlanters(options)
	options = options or self.Config.pl
	for key, default in pairs(Defaults.pl) do
		if type(default) == "boolean" and type(options[key]) ~= "boolean" then
			options[key] = default
		elseif type(default) == "table" and type(options[key]) ~= "table" then
			options[key] = {}
		end
	end
	options.harvestat = Logic.number(options.harvestat, 100, 1, 100)
	options.timetoharvest = Logic.number(options.timetoharvest, 2, 1, 6)
	options.planterWebhookInterval = Logic.number(options.planterWebhookInterval, 5, 1, 10)
	if not table.find(PlanterChoices.preset, options.preset) then
		options.preset = "Custom"
	end
	for nectar in pairs(NectarFields) do
		options[nectar .. "p"] = Logic.number(options[nectar .. "p"], Defaults.pl[nectar .. "p"], 0, 10)
		options[nectar .. "min"] = Logic.number(options[nectar .. "min"], 16, 1, 24)
	end
	for name, selected in pairs(options.allowed) do
		if selected ~= true then
			options.allowed[name] = nil
		end
	end
	for name, excluded in pairs(options.fieldsoff) do
		if excluded ~= true then
			options.fieldsoff[name] = nil
		end
	end
	if type(options.manualPlanters) ~= "table" then
		options.manualPlanters = table.clone(Defaults.pl.manualPlanters)
	end
	if type(options.manualFields) ~= "table" then
		options.manualFields = table.clone(Defaults.pl.manualFields)
	end
	for slot = 1, MANUAL_PLANTER_SLOTS do
		local planterName = options.manualPlanters[slot]
		if type(planterName) ~= "string" or (planterName ~= "None" and not ManualPlanterTypes[planterName]) then
			options.manualPlanters[slot] = "None"
		end
		if type(options.manualFields[slot]) ~= "table" then
			options.manualFields[slot] = table.clone(Defaults.pl.manualFields[slot])
		end
		for fieldIndex = 1, MANUAL_FIELD_SLOTS do
			local fieldName = options.manualFields[slot][fieldIndex]
			if type(fieldName) ~= "string" or (fieldName ~= "None" and not ManualFieldTypes[fieldName]) then
				options.manualFields[slot][fieldIndex] = "None"
			end
		end
	end
end

function App:PlanterReady()
	local options = self.Config.pl
	if options.manualMode then
		local configured = 0
		local seen = {}
		for slot = 1, MANUAL_PLANTER_SLOTS do
			local planterName = options.manualPlanters[slot]
			if planterName ~= "None" and ManualPlanterTypes[planterName] and not seen[planterName] then
				seen[planterName] = true
				for fieldIndex = 1, MANUAL_FIELD_SLOTS do
					local fieldName = options.manualFields[slot][fieldIndex]
					if fieldName ~= "None" and ManualFieldTypes[fieldName] then
						configured += 1
						break
					end
				end
			end
		end
		if configured == 0 then
			return false, "Choose a manual planter and add at least one field to its queue"
		end
	else
		if next(options.allowed) == nil then
			return false, "Pick at least one planter"
		end
		local selected = false
		for nectar in pairs(NectarFields) do
			selected = selected or options[nectar] == true
		end
		if not selected then
			return false, "Pick at least one nectar"
		end
	end
	if not options.harvestpct and not options.harvesttime then
		return false, "Pick a harvest rule"
	end
	return true
end

function App:PlanterName(planter)
	local info = self.PlanterTypes and self.PlanterTypes[planter.Type]
	return info and info.DisplayName
		or (planter.Type == "Plenty" and "The Planter Of Plenty" or planter.Type .. " Planter")
end

function App:PlanterSmoking(planter)
	if planter.Puffshroom == true then
		return true
	end
	local emitter = planter.BulbPart and planter.BulbPart:FindFirstChild("PuffshroomSpores")
	return emitter ~= nil and emitter:IsA("ParticleEmitter") and emitter.Enabled
end

function App:NectarHours()
	local result = {}
	local gui = Player:FindFirstChild("PlayerGui")
	local screen = gui and gui:FindFirstChild("ScreenGui")
	for _, object in ipairs(screen and screen:GetDescendants() or {}) do
		if object.Name == "BG" then
			local icon, bar = object:FindFirstChild("Icon"), object:FindFirstChild("Bar")
			if icon and icon:IsA("ImageLabel") and bar and bar:IsA("GuiObject") then
				local nectar = NectarIcons[icon.Image:match("%d+") or ""]
				if nectar then
					result[nectar] = math.clamp(bar.Size.Y.Scale * 24, 0, 24)
				end
			end
		end
	end
	return result
end

function App:OwnedPlanters()
	local module = self.LocalPlanters
	local getter = module and module.CheckForNearbyHarvestablePlanters
	if not getter then
		return {}, false
	end
	local ok, planters = pcall(function()
		if debug.getupvalues then
			for _, value in pairs(debug.getupvalues(getter)) do
				if type(value) == "table" then
					return value
				end
			end
		elseif debug.getupvalue then
			local value, second = debug.getupvalue(getter, 1)
			return type(value) == "table" and value or second
		end
		return nil
	end)
	if not ok or type(planters) ~= "table" then
		return {}, false
	end
	local owned = {}
	for _, planter in pairs(planters) do
		if
			type(planter) == "table"
			and planter.IsMine
			and planter.Active ~= false
			and planter.ActorID
			and typeof(planter.Pos) == "Vector3"
		then
			table.insert(owned, planter)
		end
	end
	return owned, true
end

function App:PlanterInventory(fresh)
	local result = {}
	local inventory = self:Inventory(fresh == true)
	for eggKey, eggType in pairs(self.EggTypes or {}) do
		if
			type(eggType) == "table"
			and type(eggType.DisplayName) == "string"
			and eggType.DisplayName:find("Planter", 1, true)
			and (tonumber(inventory[eggKey]) or 0) > 0
		then
			result[eggType.DisplayName] = { key = eggKey, count = inventory[eggKey] }
		end
	end
	return result
end

function App:FinishPlanterLoot(generation)
	local pending = self.PendingPlanterLoot
	if not pending then
		return true
	end
	if not self.Config.planters then
		self.PendingPlanterLoot = nil
		return true
	end
	local character = select(1, self:Character())
	if not character or not self:BossAlive(character, generation) then
		return false
	end
	self:SetStatus("Collecting " .. pending.name .. " loot")
	local _, complete = self:AtlasLoot(pending.field, 5, generation, character, {
		interrupt = function() return not self.Config.planters end,
	})
	if not self.Config.planters then
		self.PendingPlanterLoot = nil
		return true
	end
	if (not complete or not self:BossAlive(character, generation)) and not self:LootGiveUp(pending, generation, "planter") then
		return false
	end
	local gained = self:RecordLoot("planters", pending.before)
	local lootSummary = {}
	for item, count in pairs(gained) do
		if count > 0 then lootSummary[#lootSummary + 1] = ("%s ×%d"):format(item, count) end
	end
	table.sort(lootSummary)
	self:SendEventWebhook("planters", "Planter harvested", {
		Planter = pending.name,
		Field = pending.field and pending.field.Name or "Unknown",
		Loot = #lootSummary > 0 and table.concat(lootSummary, ", ") or "No inventory drops recorded",
	})
	self.Stats.s.planters = Logic.number(self.Stats.s.planters, 0, 0) + 1
	self.Stats.tplanters = Logic.number(self.Stats.tplanters, 0, 0) + 1
	self.PendingPlanterLoot = nil
	self:Save()
	self:Log("Harvested " .. pending.name)
	return true
end

function App:ConfirmPlanterPlacement(previousCount, generation, timeout)
	local updated, supported = self:OwnedPlanters()
	local deadline = os.clock() + (timeout or 1.5)
	while supported and #updated <= previousCount and self:IsRunning(generation) and os.clock() < deadline do
		task.wait(0.2)
		updated, supported = self:OwnedPlanters()
	end
	return updated, supported and #updated > previousCount
end

function App:GlitterCooldownRemaining()
	local now = os.time()
	if self.PlanterGlitterCooldownReadAt == now then
		return self.PlanterGlitterCooldownRemaining or 0
	end
	local remaining = math.max(0,
		(tonumber(self.Stats.planterGlitterLastUsedAt) or 0) + PLANTER_GLITTER_COOLDOWN_SECONDS - now
	)
	-- The game's buff tile also exposes the start time. This catches a Glitter used before this
	-- version was installed; the saved timestamp then carries the cooldown across server hops.
	local ok, started = pcall(function()
		if not self.BuffTile then
			self.BuffTile = require(Storage.Gui.TileDisplay.BuffTile)
		end
		return self.BuffTile.GetBuffInfo("Glitter")
	end)
	if ok and type(started) == "number" and started > 0 then
		local age = math.max(0, now - started)
		local buffRemaining = math.max(0, PLANTER_GLITTER_COOLDOWN_SECONDS - age)
		remaining = math.max(remaining, buffRemaining)
		if started > (tonumber(self.Stats.planterGlitterLastUsedAt) or 0) then
			self.Stats.planterGlitterLastUsedAt = started
			self:Save()
		end
	end
	self.PlanterGlitterCooldownReadAt = now
	self.PlanterGlitterCooldownRemaining = remaining
	return remaining
end

function App:PlanterGlitterQueue()
	if type(self.Stats.planterGlitterQueue) ~= "table" then
		self.Stats.planterGlitterQueue = {}
	end
	return self.Stats.planterGlitterQueue
end

function App:QueuePlanterGlitter(fieldName, source)
	if type(fieldName) ~= "string" or not ManualFieldTypes[fieldName] then
		return "Skipped (invalid field)"
	end
	local options = self.Config.pl
	if (source == "new" and options.glitterAfterPlant ~= true)
		or (source == "existing" and options.glitterExisting ~= true) then
		return "Disabled"
	end
	local queue = self:PlanterGlitterQueue()
	for _, item in ipairs(queue) do
		if type(item) == "table" and item.field == fieldName then
			if source == "new" and item.source ~= "new" then
				item.source = "new" -- freshly planted targets take precedence over older queued fields
				item.queuedAt = os.time()
				table.sort(queue, function(a, b)
					local ap = type(a) == "table" and a.source == "new" and 0 or 1
					local bp = type(b) == "table" and b.source == "new" and 0 or 1
					if ap ~= bp then return ap < bp end
					local at, bt = tonumber(a.queuedAt) or 0, tonumber(b.queuedAt) or 0
					return at == bt and tostring(a.field) < tostring(b.field) or at < bt
				end)
				self:Save()
			end
			return self:GlitterCooldownRemaining() > 0
				and ("Queued (cooldown " .. tostring(math.ceil(self:GlitterCooldownRemaining())) .. "s)")
				or "Queued"
		end
	end
	queue[#queue + 1] = { field = fieldName, source = source, queuedAt = os.time() }
	table.sort(queue, function(a, b)
		local ap = type(a) == "table" and a.source == "new" and 0 or 1
		local bp = type(b) == "table" and b.source == "new" and 0 or 1
		if ap ~= bp then return ap < bp end
		local at, bt = tonumber(a.queuedAt) or 0, tonumber(b.queuedAt) or 0
		return at == bt and tostring(a.field) < tostring(b.field) or at < bt
	end)
	self:Save()
	local remaining = self:GlitterCooldownRemaining()
	return remaining > 0 and ("Queued (cooldown " .. tostring(math.ceil(remaining)) .. "s)") or "Queued"
end

function App:SyncPlanterGlitterQueue(owned, addExisting)
	local queue, activeFields = self:PlanterGlitterQueue(), {}
	for _, planter in ipairs(owned or {}) do
		local field = self:Field(planter.Pos, true)
		if field then activeFields[field.Name] = true end
	end
	local changed = false
	for index = #queue, 1, -1 do
		local item = queue[index]
		local enabled = type(item) == "table" and (
			(item.source == "new" and self.Config.planters == true and self.Config.pl.glitterAfterPlant == true)
			or (item.source == "existing" and self.Config.pl.glitterExisting == true)
		)
		if not enabled or not activeFields[item.field] then
			table.remove(queue, index)
			changed = true
		end
	end
	if addExisting == true and self.Config.pl.glitterExisting == true then
		for fieldName in pairs(activeFields) do
			local found = false
			for _, item in ipairs(queue) do
				if type(item) == "table" and item.field == fieldName then
					found = true
					break
				end
			end
			if not found then
				queue[#queue + 1] = { field = fieldName, source = "existing", queuedAt = os.time() }
				changed = true
			end
		end
	end
	if changed then
		table.sort(queue, function(a, b)
			local ap = a.source == "new" and 0 or 1
			local bp = b.source == "new" and 0 or 1
			if ap ~= bp then return ap < bp end
			local at, bt = tonumber(a.queuedAt) or 0, tonumber(b.queuedAt) or 0
			return at == bt and tostring(a.field) < tostring(b.field) or at < bt
		end)
		self:Save()
	end
	return changed
end

function App:PlanterGlitterPending()
	local queue = self:PlanterGlitterQueue()
	if #queue == 0 or os.time() < (tonumber(self.Stats.planterGlitterRetryAt) or 0) then
		return false
	end
	for _, item in ipairs(queue) do
		if type(item) == "table" and (
			(item.source == "new" and self.Config.planters == true and self.Config.pl.glitterAfterPlant == true)
			or (item.source == "existing" and self.Config.pl.glitterExisting == true)
		) then
			return true
		end
	end
	return false
end

function App:ScanExistingPlantersForGlitter()
	if self.Config.pl.glitterExisting ~= true then
		return false
	end
	local owned, supported = self:OwnedPlanters()
	if not supported then
		return false
	end
	return self:SyncPlanterGlitterQueue(owned, true)
end

function App:PlanterGlitterDue()
	return self:PlanterGlitterPending() and self:GlitterCooldownRemaining() <= 0
end

function App:ProcessPlanterGlitterQueue(generation, interrupt)
	local queue = self:PlanterGlitterQueue()
	if #queue == 0 or not self:PlanterGlitterDue() then return self:IsRunning(generation) end
	if interrupt and interrupt() then return self:IsRunning(generation) end
	local inventory = self:Inventory(true)
	if (tonumber(inventory.Glitter) or 0) < 1 then
		self.Stats.planterGlitterRetryAt = os.time() + 30
		self:Save()
		return self:IsRunning(generation)
	end
	local owned, supported = self:OwnedPlanters()
	if not supported then
		self.Stats.planterGlitterRetryAt = os.time() + 30
		self:Save()
		return self:IsRunning(generation)
	end
	self:SyncPlanterGlitterQueue(owned, false)
	queue = self:PlanterGlitterQueue()
	local target = queue[1]
	if not target then return self:IsRunning(generation) end
	local zones = workspace:FindFirstChild("FlowerZones")
	local field = zones and zones:FindFirstChild(target.field)
	if not field then
		table.remove(queue, 1)
		self:Save()
		return self:IsRunning(generation)
	end
	if interrupt and interrupt() then return self:IsRunning(generation) end
	self:SetStatus("Using Glitter at " .. target.field)
	local glitterStillEnabled = (target.source == "existing" and self.Config.pl.glitterExisting == true)
		or (target.source == "new" and self.Config.planters == true and self.Config.pl.glitterAfterPlant == true)
	if not self:GoToField(field, generation, interrupt) or not glitterStillEnabled then
		self.Stats.planterGlitterRetryAt = os.time() + 15
		self:Save()
		return self:IsRunning(generation)
	end
	-- Re-check both cooldown and inventory after walking; another task or account-side action may
	-- have consumed Glitter while this target was waiting in the queue.
	if self:GlitterCooldownRemaining() > 0 then return self:IsRunning(generation) end
	inventory = self:Inventory(true)
	if (tonumber(inventory.Glitter) or 0) < 1 then
		self.Stats.planterGlitterRetryAt = os.time() + 30
		self:Save()
		return self:IsRunning(generation)
	end
	local ok, result = self:Remote("PlayerActivesCommand", { Name = "Glitter" })
	if ok and result ~= false then
		self.Stats.planterGlitterLastUsedAt = os.time()
		self.Stats.planterGlitterRetryAt = nil
		table.remove(queue, 1)
		self.PlanterGlitterCooldownReadAt = nil
		self:Save()
		self:Log(("Used Glitter for planted planter at %s; next use in 15:05"):format(target.field))
		self:SendEventWebhook("planters", "Planter Glitter used", { Field = target.field, QueueRemaining = #queue })
	else
		self.Stats.planterGlitterRetryAt = os.time() + 15
		self:Save()
		self:Log("Glitter activation failed at " .. tostring(target.field) .. ": " .. tostring(result))
	end
	return self:IsRunning(generation)
end

function App:MaybeSendPlanterStatusWebhook()
	local options = self.Config.pl
	if not self.Running or options.planterWebhookStatus ~= true or self:WebhookURL("planters") == "" then
		return false
	end
	local now = os.time()
	if now < (tonumber(self.Stats.planterStatusWebhookRetryAt) or 0) then
		return false
	end
	local interval = Logic.number(options.planterWebhookInterval, 5, 1, 10) * 60
	local last = tonumber(self.Stats.planterStatusWebhookAt) or 0
	if now - last < interval then
		return false
	end
	local owned, supported = self:OwnedPlanters()
	if not supported then
		return false -- wait until the game exposes the owned-planter table
	end
	local fields = {}
	for index, planter in ipairs(owned) do
		local field = self:Field(planter.Pos, true)
		local growth = Logic.number(planter.GrowthPercent, 0, 0, 1) * 100
		local smoking = self:PlanterSmoking(planter)
		fields[#fields + 1] = {
			name = ("Planter %d — %s"):format(index, self:PlanterName(planter)):sub(1, 256),
			value = ("Field: **%s**\nGrowth: **%.1f%%**\nSmoking: **%s**"):format(
				field and field.Name or "Unknown", growth, smoking and "Yes" or "No"
			),
			inline = true,
		}
	end
	if #fields == 0 then
		fields[1] = { name = "Active planters", value = "No owned active planters found.", inline = false }
	end
	local payload = {
		embeds = {{
			title = "Current planter status",
			description = ("**%s** · %d/3 active planters"):format(Player.Name, #owned),
			color = 0x2ECC71,
			fields = fields,
			timestamp = os.date("!%Y-%m-%dT%H:%M:%SZ"),
			footer = { text = "BubbleHop • planter status" },
		}},
		allowed_mentions = { parse = {} },
	}
	local ok, sent = pcall(self.Webhook, self, payload, "planters")
	if ok and sent then
		self.Stats.planterStatusWebhookAt = now
		self.Stats.planterStatusWebhookRetryAt = nil
		self:Save()
		return true
	end
	self.Stats.planterStatusWebhookRetryAt = now + 60
	self:Save()
	self:Log("Planter status webhook failed; retrying in 60 seconds")
	return false
end

function App:PlanterDefinition(name)
	for _, definition in pairs(self.PlanterTypes or {}) do
		if definition.DisplayName == name then
			return definition
		end
	end
	return {}
end

function App:PlanterFieldPressure(name)
	local record = self.Stats.planterFields and self.Stats.planterFields[name]
	return type(record) == "table"
			and math.max(
				0,
				(tonumber(record.pressure) or 0) - math.max(0, os.time() - (tonumber(record.at) or os.time()))
			)
		or 0
end

function App:ObservePlanterField(planter, field, harvested)
	if not field then
		return
	end
	self.Stats.planterFields = self.Stats.planterFields or {}
	local pressure = self:PlanterFieldPressure(field.Name)
	local measured = Logic.number(planter.FieldDeg, nil, 0, 1)
	if measured then
		pressure = measured * 48 * 3600
	end
	if harvested then
		local definition = self:PlanterDefinition(self:PlanterName(planter))
		pressure += 3600 + (tonumber(definition.MaxGrowth) or (PlanterHours[self:PlanterName(planter)] or 2) * 3600) * Logic.number(
			planter.GrowthPercent,
			0,
			0,
			1
		)
	end
	self.Stats.planterFields[field.Name] = { at = os.time(), pressure = math.min(48 * 3600, pressure) }
end

function App:PlanterFieldScore(name, field, nectar)
	local definition = self:PlanterDefinition(name)
	local multipliers = definition.GrowthMultipliers or {}
	local growth = (multipliers.Zones or {})[field.Name] or 1
	local colors, total = 0, 0
	for _, color in ipairs({ "Red", "Blue", "White" }) do
		local value = field:FindFirstChild(color)
		local amount = value and tonumber(value.Value) or 0
		colors += amount * ((multipliers.Colors or {})[color] or 1)
		total += amount
	end
	if total > 0 then
		growth *= colors / total
	end
	local kind = nectar:sub(1, 1):upper() .. nectar:sub(2)
	local bonus = (definition.NectarMultipliers or {})[kind] or 1
	local duration = tonumber(definition.MaxGrowth) or (PlanterHours[name] or 2) * 3600
	return bonus * growth * duration / (duration + self:PlanterFieldPressure(field.Name))
end

-- Records a planter problem once in the log. Planter problems never stop hunting or hopping:
-- the check simply runs again later.
-- One backoff ladder for every kind of work (v3 scheduler stage 1): each failure of the same work
-- (planters or one boss) waits 15 s, then 2 min, then 10 min before it is tried again, and a
-- success clears it. Saved in Stats with wall time, so a hop does not start a broken setup over in every
-- new server. A failure more than an hour after the last starts the ladder again.
local BACKOFF_STEPS = { 15, 120, 600 }
local BACKOFF_FORGET = 3600
function App:BackoffLeft(key)
	local all = self.Stats.backoff
	local entry = type(all) == "table" and all[key]
	return type(entry) == "table" and math.max(0, Logic.number(entry.at, 0, 0) - os.time()) or 0
end

function App:BackoffFail(key)
	local now = os.time()
	local all = type(self.Stats.backoff) == "table" and self.Stats.backoff or {}
	for name, entry in pairs(all) do
		if type(entry) ~= "table" or now - Logic.number(entry.at, 0, 0) > BACKOFF_FORGET then
			all[name] = nil
		end
	end
	local fails = Logic.number(type(all[key]) == "table" and all[key].n, 0, 0) + 1
	local delay = BACKOFF_STEPS[math.min(fails, #BACKOFF_STEPS)]
	all[key] = { n = fails, at = now + delay }
	self.Stats.backoff = all
	return fails, delay
end

function App:BackoffClear(key)
	if type(self.Stats.backoff) == "table" then
		self.Stats.backoff[key] = nil
	end
end

function App:PlanterProblem(reason)
	if self.PlanterWarning ~= reason then
		self.PlanterWarning = reason
		self:Log(reason)
	end
	self:BackoffFail("planters")
end

-- Harvests ready planters and places new ones. Returns false only while a harvested planter's loot
-- is still being collected (or the run stopped), so the caller waits a moment. Any other problem is
-- logged and retried later; returning false for those used to stall the farm loop and block hops,
-- which left accounts with no kills at all.
-- interrupt: stop between planters (before walking to the next one) when it returns true, without
-- counting a failure. Loot from a harvested planter is always collected first.
-- Harvests every ready planter and collects its loot. Returns nil to carry on with planting, or the value
-- ManagePlanters should return.
function App:HarvestPlanters(owned, generation, interrupt)
	local function yield()
		return not self.Config.planters or (interrupt ~= nil and interrupt())
	end
	if not self.Config.planters then
		return true
	end
	for _, planter in ipairs(owned) do
		if not self.Config.planters then
			return true
		end
		if not self:IsRunning(generation) then
			return false
		end
		if yield() then
			return true
		end
		self:ObservePlanterField(planter, self:Field(planter.Pos, true))
		local growth = Logic.number(planter.GrowthPercent, 0, 0, 1)
		local name = self:PlanterName(planter)
		if Logic.harvestReady(growth, name, self:PlanterSmoking(planter), self.Config.pl, PlanterHours[name]) then
			local field = self:Field(planter.Pos, true)
			if not field then
				self:PlanterProblem("Waiting for the field of a ready planter")
				self.NextPlanterCheck = os.clock() + 5
				return self:IsRunning(generation)
			end
			if self:FieldAllowed(field, self.Config.pl.fieldsoff) then
				if
					not self:GoToField(field, generation, yield)
					or not self:WalkBossPoint(planter.Pos + Vector3.new(0, 3, 0), generation, 3, nil, yield)
				then
					if yield() then
						return self:IsRunning(generation)
					end
					self:PlanterProblem("Could not reach a ready planter")
					return self:IsRunning(generation)
				end
				local before = table.clone(self:Inventory(true))
				self:SetStatus("Harvesting " .. tostring(planter.Type) .. " planter")
				-- Atlas sends the collect twice when the first one does not take.
				for _ = 1, 2 do
					if not self.Config.planters or planter.Active == false or not planter.PotModel or not planter.PotModel.Parent then
						break
					end
					self:Remote("PlanterModelCollect", planter.ActorID)
					local deadline = os.clock() + 2.5
					repeat
						task.wait(0.2)
					until not self:IsRunning(generation)
						or planter.Active == false
						or not planter.PotModel
						or not planter.PotModel.Parent
						or os.clock() > deadline
				end
				if not self.Config.planters then
					return true
				elseif planter.Active == false or not planter.PotModel or not planter.PotModel.Parent then
					self:ObservePlanterField(planter, field, true)
					self.PendingPlanterLoot = {
						name = name,
						field = field,
						origin = planter.Pos + Vector3.new(0, 3, 0),
						range = math.sqrt(field.Size.X * field.Size.X + field.Size.Z * field.Size.Z),
						before = before,
					}
					if not self:FinishPlanterLoot(generation) then
						return false
					end
				else
					self:PlanterProblem("Planter harvest was not confirmed")
					return self:IsRunning(generation)
				end
			end
		end
	end
	return nil
end

-- Keeps each manual slot's place in its own five-field rotation across hops/reloads.
-- If a matching planter is already active on a field in that slot's queue, resume after that field.
function App:ManualPlanterQueueCursor(slot, planterName, fields, owned)
	local all = type(self.Stats.planterQueueCursor) == "table" and self.Stats.planterQueueCursor or {}
	self.Stats.planterQueueCursor = all
	local key = tostring(slot)
	local signature = table.concat(fields, "\31")
	local state = all[key]
	local changed = false
	if type(state) ~= "table" or state.planter ~= planterName or state.signature ~= signature then
		state = { planter = planterName, signature = signature, next = 1 }
		all[key] = state
		changed = true
	end
	local nextIndex = math.clamp(math.floor(tonumber(state.next) or 1), 1, MANUAL_FIELD_SLOTS)
	for _, planter in ipairs(owned) do
		if self:PlanterName(planter) == planterName then
			local currentField = self:Field(planter.Pos, true)
			if currentField then
				for fieldIndex = 1, MANUAL_FIELD_SLOTS do
					if fields[fieldIndex] ~= "None" and fields[fieldIndex] == currentField.Name then
						local after = fieldIndex % MANUAL_FIELD_SLOTS + 1
						if state.next ~= after then
							state.next = after
							changed = true
						end
						nextIndex = after
						break
					end
				end
			end
		end
	end
	state.next = nextIndex
	return state, changed
end

-- Run before harvesting: a planter may already be ready on a queued field when manual mode is enabled.
-- Save that field's successor before HarvestPlanters removes it from the owned list.
function App:SyncManualPlanterQueueCursors(owned)
	if not self.Config.pl.manualMode then
		return false
	end
	local seen, changed = {}, false
	for slot = 1, MANUAL_PLANTER_SLOTS do
		local planterName = self.Config.pl.manualPlanters[slot]
		if planterName ~= "None" and ManualPlanterTypes[planterName] and not seen[planterName] then
			seen[planterName] = true
			local _, updated = self:ManualPlanterQueueCursor(slot, planterName, self.Config.pl.manualFields[slot], owned)
			changed = changed or updated
		end
	end
	if changed then
		self:Save()
	end
	return changed
end

-- Manual mode places each configured planter type once, in slot order, and can fill all free
-- planter spaces in one pass. Each slot rotates only through its own ordered five-field queue.
function App:PlantManualPlanters(generation, interrupt)
	local function yield()
		return not self.Config.planters or (interrupt ~= nil and interrupt())
	end
	local owned = self:OwnedPlanters()
	if #owned >= 3 or not self:IsRunning(generation) then
		return self:IsRunning(generation)
	end
	local occupiedFields, occupiedTypes = {}, {}
	for _, planter in ipairs(owned) do
		local field = self:Field(planter.Pos, true)
		if field then occupiedFields[field.Name] = true end
		occupiedTypes[self:PlanterName(planter)] = true
	end
	local inventory = self:PlanterInventory(true)
	local seenTypes = {}
	for slot = 1, MANUAL_PLANTER_SLOTS do
		if yield() then
			return self:IsRunning(generation)
		end
		if #owned >= 3 or not self:IsRunning(generation) then
			break
		end
		local planterName = self.Config.pl.manualPlanters[slot]
		if planterName ~= "None" and ManualPlanterTypes[planterName] and not seenTypes[planterName] then
			seenTypes[planterName] = true
			local fields = self.Config.pl.manualFields[slot]
			local cursor, cursorChanged = self:ManualPlanterQueueCursor(slot, planterName, fields, owned)
			if cursorChanged then
				self:Save()
			end
			if not occupiedTypes[planterName] and inventory[planterName]
				and (tonumber(inventory[planterName].count) or 0) > 0
			then
				local selectedField, selectedFieldName, selectedIndex
				local zones = workspace:FindFirstChild("FlowerZones")
				for offset = 0, MANUAL_FIELD_SLOTS - 1 do
					local fieldIndex = ((cursor.next - 1 + offset) % MANUAL_FIELD_SLOTS) + 1
					local fieldName = fields[fieldIndex]
					if fieldName ~= "None" and not occupiedFields[fieldName] and not self.Config.pl.fieldsoff[fieldName] then
						local field = zones and zones:FindFirstChild(fieldName)
						if field and self:FieldAllowed(field, self.Config.pl.fieldsoff) then
							selectedField, selectedFieldName, selectedIndex = field, fieldName, fieldIndex
							break
						end
					end
				end
				if selectedField then
					if yield() then
						return self:IsRunning(generation)
					end
					if not self:GoToField(selectedField, generation, yield) or not self.Config.planters then
						if yield() then return self:IsRunning(generation) end
						self:PlanterProblem("Could not reach manual planter field " .. selectedFieldName)
						return self:IsRunning(generation)
					end
					self:SetStatus("Planting " .. planterName .. " at " .. selectedFieldName)
					local placeOK, placeResult = self:Remote("PlayerActivesCommand", { Name = planterName })
					if not placeOK or placeResult == false then
						self:PlanterProblem("Manual planter placement remote failed: " .. tostring(placeResult))
						return self:IsRunning(generation)
					end
					-- Wait one second after the placement request, then confirm the planter before spending Glitter.
					task.wait(1)
					local updated, placed = self:ConfirmPlanterPlacement(#owned, generation, 1.5)
					if placed then
						local glitterStatus = self:QueuePlanterGlitter(selectedFieldName, "new")
						owned = updated
						occupiedFields[selectedFieldName], occupiedTypes[planterName] = true, true
						cursor.next = selectedIndex % MANUAL_FIELD_SLOTS + 1
						self:Save()
						self:SendEventWebhook("planters", "Manual planter placed", {
							Planter = planterName,
							Field = selectedFieldName,
							Queue = ("Slot %d, position %d/%d"):format(slot, selectedIndex, MANUAL_FIELD_SLOTS),
							Glitter = glitterStatus,
						})
						self:Log(("Manual planter placed: %s at %s; next queue position %d"):format(
							planterName, selectedFieldName, cursor.next
						))
					else
						self:PlanterProblem("Manual planter placement was not confirmed")
						return self:IsRunning(generation)
					end
				end
			end
		end
	end
	self.PlanterWarning = nil
	self:BackoffClear("planters")
	return self:IsRunning(generation)
end

-- Places planters for the nectars that need them most, up to three, in automatic mode.
function App:PlantPlanters(generation, interrupt)
	local function yield()
		return not self.Config.planters or (interrupt ~= nil and interrupt())
	end
	if not self.Config.planters then
		return self:IsRunning(generation)
	end
	local ready, reason = self:PlanterReady()
	if not ready then
		self:PlanterProblem(reason)
		return self:IsRunning(generation)
	end
	if self.Config.pl.manualMode then
		return self:PlantManualPlanters(generation, interrupt)
	end
	local owned = self:OwnedPlanters()
	if #owned >= 3 or not self:IsRunning(generation) then
		return self:IsRunning(generation)
	end
	local occupiedFields, occupiedTypes = {}, {}
	for _, planter in ipairs(owned) do
		local field = self:Field(planter.Pos, true)
		if field then
			occupiedFields[field.Name] = true
		end
		local name = self:PlanterName(planter)
		occupiedTypes[name] = true
	end
	local hours, priorities = self:NectarHours(), {}
	for nectar in pairs(NectarFields) do
		if self.Config.pl[nectar] == true then
			table.insert(priorities, {
				name = nectar,
				hours = hours[nectar] or 0,
				priority = Logic.number(self.Config.pl[nectar .. "p"], Defaults.pl[nectar .. "p"], 0, 10),
			})
		end
	end
	table.sort(priorities, function(left, right)
		return Logic.nectarBefore(left, right, self.Config.pl)
	end)
	local inventory = self:PlanterInventory()
	for _, nectar in ipairs(priorities) do
		if not self.Config.planters then
			return self:IsRunning(generation)
		end
		if #owned >= 3 or not self:IsRunning(generation) then
			break
		end
		local selected, rank = nil, -1
		for name in pairs(inventory) do
			local allowed = self.Config.pl.allowed[name] == true
			if allowed and not occupiedTypes[name] and (PlanterRank[name] or 0) > rank then
				selected, rank = name, PlanterRank[name] or 0
			end
		end
		if selected then
			local candidates = {}
			local zones = workspace:FindFirstChild("FlowerZones")
			for _, fieldName in ipairs(NectarFields[nectar.name]) do
				local field = zones and zones:FindFirstChild(fieldName)
				if not occupiedFields[fieldName] and self:FieldAllowed(field, self.Config.pl.fieldsoff) then
					candidates[#candidates + 1] =
						{ field = field, score = self:PlanterFieldScore(selected, field, nectar.name) }
				end
			end
			table.sort(candidates, function(a, b)
				return a.score > b.score or (a.score == b.score and a.field.Name < b.field.Name)
			end)
			for _, candidate in ipairs(candidates) do
				local field, fieldName = candidate.field, candidate.field.Name
				do
					if yield() then
						return self:IsRunning(generation)
					end
					if self:GoToField(field, generation, yield) and self.Config.planters then
						self:SetStatus("Planting " .. selected .. " at " .. fieldName)
						local placeOK, placeResult = self:Remote("PlayerActivesCommand", { Name = selected })
						if not placeOK or placeResult == false then
							self:PlanterProblem("Planter placement remote failed: " .. tostring(placeResult))
							return self:IsRunning(generation)
						end
						task.wait(1)
						local updated, placed = self:ConfirmPlanterPlacement(#owned, generation, 1.5)
						if placed then
							local glitterStatus = self:QueuePlanterGlitter(fieldName, "new")
							owned = updated
							occupiedFields[fieldName], occupiedTypes[selected] = true, true
							self:Save()
							self:SendEventWebhook("planters", "Planter placed", {
								Planter = selected, Field = fieldName, Nectar = nectar.name, Glitter = glitterStatus,
							})
						else
							self:PlanterProblem("Planter placement was not confirmed")
							return self:IsRunning(generation)
						end
					elseif not self.Config.planters or yield() then
						return self:IsRunning(generation)
					else
						self:PlanterProblem("Could not reach a planter field")
						return self:IsRunning(generation)
					end
					break
				end
			end
		end
	end
	self.PlanterWarning = nil
	self:BackoffClear("planters")
	return self:IsRunning(generation)
end

function App:ManagePlanters(generation, interrupt)
	-- Existing-planter Glitter is independent of harvesting/placement automation. This lets a user
	-- start BubbleHop solely to Glitter planters that were already active before the script started.
	if not self.Config.planters then
		self.PendingPlanterLoot = nil
		if self.Config.pl.glitterExisting ~= true then
			return self:IsRunning(generation)
		end
		self:ScanExistingPlantersForGlitter()
		return self:ProcessPlanterGlitterQueue(generation, interrupt)
	end
	if not self:FinishPlanterLoot(generation) then
		return false
	end
	-- A queued Glitter gets its own scheduler wake-up at cooldown expiry. Do not make the normal
	-- harvest/plant pass run early just because Glitter became available.
	if os.clock() < (self.NextPlanterCheck or 0) then
		if self:PlanterGlitterDue() then
			return self:ProcessPlanterGlitterQueue(generation, interrupt)
		end
		return self:IsRunning(generation)
	end
	if self:BackoffLeft("planters") > 0 then
		if self:PlanterGlitterDue() then
			return self:ProcessPlanterGlitterQueue(generation, interrupt)
		end
		return self:IsRunning(generation)
	end
	self.NextPlanterCheck = os.clock() + 5
	local owned, supported = self:OwnedPlanters()
	if not supported then
		if self.Config.planters then
			self:PlanterProblem("Planters need an executor with upvalue inspection; skipping planters")
		end
		self.NextPlanterCheck = os.clock() + 300
		return self:IsRunning(generation)
	end
	self:SyncPlanterGlitterQueue(owned, true)
	if self.Config.pl.manualMode then
		self:SyncManualPlanterQueueCursors(owned)
	end
	local result = self:HarvestPlanters(owned, generation, interrupt)
	if result ~= nil then
		return result
	end
	local planted = self:PlantPlanters(generation, interrupt)
	if not planted or not self:IsRunning(generation) then
		return planted
	end
	-- The pass may have harvested/placed planters; re-read ownership so stale queue entries are
	-- removed and newly planted targets are retained. Exactly one Glitter can be used per 15:05.
	local refreshed, canRead = self:OwnedPlanters()
	if canRead then
		self:SyncPlanterGlitterQueue(refreshed, false)
	end
	return self:ProcessPlanterGlitterQueue(generation, interrupt)
end

local Bosses = {
	{
		key = "kb",
		option = "killkb",
		name = "King Beetle",
		spawner = "King Beetle Cave",
		bees = 0,
		origin = Vector3.new(178, 5, 188),
		entry = Vector3.new(182, 4, 150),
		range = 50,
		cooldown = 86400,
		lootSeconds = 12,
		babyField = "Blue Flower Field",
	},
	{
		key = "tb",
		option = "killtb",
		name = "Tunnel Bear",
		spawner = "TunnelBear",
		bees = 15,
		origin = Vector3.new(709, 6, -42),
		entry = Vector3.new(403, 7, -37),
		range = 200,
		cooldown = 172800,
		lootSeconds = 10,
		babyField = "Pineapple Patch",
	},
	{
		key = "crab",
		option = "killcrab",
		name = "Coconut Crab",
		spawner = "CoconutCrab",
		bees = 35,
		origin = Vector3.new(-258, 106, 483),
		entry = Vector3.new(-450, 123, 483),
		range = 140,
		cooldown = 129600,
		lootSeconds = 40,
		babyField = "Pepper Patch",
	},
}
App.Bosses = Bosses

function App:BossCooldown(boss)
	if not self.MonsterTools then
		pcall(function()
			self.MonsterTools = require(Storage.ClientMonsterTools)
		end)
	end
	if not self.MonsterTypes then
		pcall(function()
			self.MonsterTypes = require(Storage.MonsterTypes).GetTypes()
		end)
	end
	local cooldown = boss.cooldown
		or ({ ["King Beetle Cave"] = 86400, TunnelBear = 172800, CoconutCrab = 129600 })[boss.spawner]
	local reduction = 0
	if self.MonsterTools then
		local ok, spawner = pcall(self.MonsterTools.GetSpawner, boss.spawner)
		local kind = ok and spawner and spawner:FindFirstChild("MonsterType")
		local definition = kind and self.MonsterTypes and self.MonsterTypes[kind.Value]
		if definition and definition.Stats then
			cooldown = definition.Stats.RespawnCooldown or cooldown
		end
		local reduced, value = pcall(self.MonsterTools.GetMonsterCooldownReduction)
		if reduced then
			reduction = Logic.number(value, 0, 0, 1)
		end
	end
	local last = Logic.number((self:Cache().MonsterTimes or {})[boss.spawner], 0, 0)
	return math.max(0, last + (cooldown or 86400) * (1 - reduction) - os.time())
end

function App:RewardIcons()
	if not self.RewardTokenIcons then
		self.RewardTokenIcons = table.clone(Logic.RewardIcons)
		for _, item in pairs(self.EggTypes or {}) do
			for _, key in ipairs({ "Icon", "ProportionateIcon" }) do
				local asset = type(item) == "table" and item[key]
				local icon = type(asset) == "string" and asset:match("%d+")
				if icon then
					self.RewardTokenIcons[icon] = true
				end
			end
		end
	end
	return self.RewardTokenIcons
end

-- Saves where a popped sprout's drops landed (icon, value, rank, x, z relative to the player) to
-- <Prefix>.sproutdrops.json, the last 30 sprouts, for the loot replay test (tests compare
-- Logic.pickLoot against nearest-first on real layouts). Small, and written once per sprout.
function App:RecordSproutDrops(field)
	local _, _, root = self:Character()
	if not root or not field then
		return
	end
	local loot, drops = self:LootValues(), {}
	local frame = field.CFrame
	for token in pairs(self:TrackedTokens()) do
		if token.Parent and token:IsA("BasePart") and token.Transparency < 0.1 then
			local point = frame:PointToObjectSpace(token.Position)
			if math.abs(point.X) <= field.Size.X / 2 + 7 and math.abs(point.Z) <= field.Size.Z / 2 + 7 then
				local icon = self:TokenIcon(token)
				local info = loot[icon]
				drops[#drops + 1] = {
					icon = icon,
					v = info and math.floor(info[1] * 100 + 0.5) / 100 or nil,
					r = info and info[2] ~= math.huge and info[2] or nil,
					x = math.floor((token.Position.X - root.Position.X) * 10 + 0.5) / 10,
					z = math.floor((token.Position.Z - root.Position.Z) * 10 + 0.5) / 10,
				}
			end
		end
	end
	if #drops == 0 then
		return
	end
	local path = self.Prefix .. ".sproutdrops.json"
	local saved = self:Read(path, {})
	if type(saved) ~= "table" then
		saved = {}
	end
	table.insert(saved, { field = field.Name, at = os.time(), drops = drops })
	while #saved > 30 do
		table.remove(saved, 1)
	end
	self:Write(path, saved)
end

function App:LootValues()
	if not self.SproutLootValues then
		self.SproutLootValues = Logic.lootTable(self.EggTypes)
	end
	return self.SproutLootValues
end

-- Icons seen during sprout loot with no rank, so new drops can be added to the order. Most are bee
-- ability tokens, so they go to <Prefix>.unranked.json (up to 50 a session), not the user's log.
function App:NoteUnknownLoot(icon)
	self.UnknownLoot = self.UnknownLoot or {}
	if icon == "" or icon == "1629547638" or self.UnknownLoot[icon] or (self.UnknownLootCount or 0) >= 50 then
		return -- 1629547638 is Token Link
	end
	self.UnknownLoot[icon] = os.time()
	self.UnknownLootCount = (self.UnknownLootCount or 0) + 1
	self:Write(self.Prefix .. ".unranked.json", self.UnknownLoot)
end

-- Picks the sprout drop to walk to: best by Logic.pickLoot, and the first of those that is safe.
-- Safety checks run only down the ranked list until one passes, not on every drop.
function App:PickSproutLoot(candidates, rootPosition, character, hazards, frame)
	if #candidates == 0 then
		self.LootTarget = nil
		return nil
	end
	local humanoid = character and character:FindFirstChildOfClass("Humanoid")
	local speed = humanoid and humanoid.WalkSpeed or 0
	for _, entry in ipairs(Logic.pickLoot(candidates, rootPosition, speed > 0 and speed or 30, self.LootTarget)) do
		if self:SafePosition(entry.position, nil, hazards) then
			local direct = self:FieldPathSafe(rootPosition, entry.position, hazards)
			if direct or frame then
				self.LootTarget = entry.token
				return { entry.token, entry.icon, not direct }
			end
		end
	end
	self.LootTarget = nil
	return nil
end

local TOKEN_LINK_ICON = "1629547638"

-- Keeps the set of token parts in both collectible folders up to date from their child events.
-- A token someone picked up rises about 3.5 studs and stays fully visible for about a second before it is removed
-- (checked live 2026-12-04; a token that times out fades instead). Without this the collector walked back to a token
-- it had just taken and circled until it vanished (user report). Heights are taken TOKEN_SETTLE_SECONDS after the
-- token appears, so a sprout drop still flying out is not mistaken for a taken one.
local TOKEN_SETTLE_SECONDS, TOKEN_RISE = 1.5, 1
function App:TokenTaken(token)
	local rest = self.TokenTracker and self.TokenTracker.rest and self.TokenTracker.rest[token]
	return rest ~= nil and token.Position.Y - rest > TOKEN_RISE
end

function App:TrackedTokens()
	local tracker = self.TokenTracker
	if not tracker then
		tracker = { tokens = {}, folders = {}, rest = {} }
		self.TokenTracker = tracker
	end
	local live = false
	for _, name in ipairs({ "Collectibles", "TreasureCollectibles" }) do
		local folder = workspace:FindFirstChild(name)
		if type(folder) ~= "userdata" then
			-- Not a real folder (tests): fall back to a fresh scan.
			if folder then
				tracker.scan = tracker.scan or {}
				for _, child in ipairs(folder:GetChildren()) do
					if child:IsA("BasePart") then
						tracker.scan[child] = true
					end
				end
			end
		elseif tracker.folders[name] ~= folder then
			tracker.folders[name] = folder
			for _, child in ipairs(folder:GetChildren()) do
				if child:IsA("BasePart") then
					tracker.tokens[child] = true
				end
			end
			self:Connect(folder.ChildAdded, function(child)
				if child:IsA("BasePart") then
					tracker.tokens[child] = true
					-- Resting height, once a thrown drop has landed (see App:TokenTaken).
					task.delay(TOKEN_SETTLE_SECONDS, function()
						if child.Parent and tracker.tokens[child] then
							tracker.rest[child] = child.Position.Y
						end
					end)
				end
			end)
			self:Connect(folder.ChildRemoved, function(child)
				tracker.tokens[child], tracker.rest[child] = nil, nil
				-- The icon cache and pickup marks are strong-keyed: forget a token as it leaves, in case the game reuses it.
				if self.TokenIconCache then self.TokenIconCache[child] = nil end
				if self.CountedTokens then self.CountedTokens[child] = nil end
			end)
			live = true
		else
			live = true
		end
	end
	if tracker.scan then
		local scanned = tracker.scan
		tracker.scan = nil
		if not live then
			return scanned
		end
		for token in pairs(scanned) do
			tracker.tokens[token] = true
		end
	end
	return tracker.tokens
end

-- A compact version of Atlas's farm step: grab the best token, otherwise roam the field to pollinate.
-- Options: loot, honey, ignoreprio, priorityIcon, origin, range, checkheight, ignorefield, avoid,
-- edge, radius, dig, noroam, noLink, interrupt, character, combatIcons, recovering.
-- In loot mode only real drops count: inventory rewards, selected items, and Token Link when other drops
-- are nearby. Returns whether it went for a drop, and whether reward drops are still waiting.
-- One pass over the drops in reach (AtlasFarmStep): the best token by distance and priority, Token Link, how many
-- wanted drops are left, and for sprouts the ranked candidates for Logic.pickLoot.
function App:FieldTokenScan(scan)
	local options, frame, halfX, halfZ = scan.options, scan.frame, scan.halfX, scan.halfZ
	local origin, range, rootPosition, now, hazards = scan.origin, scan.range, scan.rootPosition, scan.now, scan.hazards
	local sprout, lootValues, rewards, iconCache = scan.sprout, scan.lootValues, scan.rewards, scan.iconCache
	local best, bestScore, link, linkScore, others, pending = nil, math.huge, nil, math.huge, 0, false
	local candidates = {}
	for _, tokens in ipairs({ self:TrackedTokens() }) do
		-- A live list kept by ChildAdded/ChildRemoved, instead of rescanning both folders every step.
		for token in pairs(tokens) do
			if token.Parent and token.Transparency < 0.1 and not self:TokenTaken(token) then
				local position = token.Position
				local allowed = true
				if frame then
					local point = frame:PointToObjectSpace(position)
					allowed = math.abs(point.X) <= halfX and math.abs(point.Z) <= halfZ and math.abs(point.Y) <= 12
				elseif origin then
					allowed = math.abs(position.Y - origin.Y) < 12
				end
				if allowed and origin and range then
					allowed = (position - origin).Magnitude <= range
				end
				if allowed and options.checkheight then
					allowed = math.abs(position.Y - rootPosition.Y) < 6
				end
				if allowed then
					local icon = iconCache[token]
					if not icon then
						icon = self:TokenIcon(token)
						if icon ~= "" then
							iconCache[token] = icon
						end
					end
					if sprout then
						local loot = lootValues[icon]
						if not loot then
							self:NoteUnknownLoot(icon)
						elseif loot[1] > 0 then
							pending = true
							if now - (self.SeenTokens[token] or -10) >= 0.8 then
								candidates[#candidates + 1] = { position = position, value = loot[1], rank = loot[2], token = token, icon = icon }
							end
						end
						continue
					end
					local reward = rewards[icon] == true
					local isLink = icon == TOKEN_LINK_ICON
					local selected = options.priorityIcon == icon or Logic.sproutPriority(self.Config, icon)
					local wanted
					if options.combatIcons then
						wanted = not options.recovering and (isLink or options.priorityIcon == icon or options.combatIcons[icon])
					elseif options.loot then
						wanted = reward or selected or isLink
					else
						wanted = options.honey ~= false or not Logic.lootSkipped(icon)
					end
					pending = pending or reward or (options.completeDrops and wanted and not isLink)
					if wanted and not isLink then
						others += 1
					end
					if wanted and now - (self.SeenTokens[token] or -10) >= 0.8 and not (isLink and options.noLink) then
						-- Tokens inside a mob's reach are skipped; a blocked straight path can still detour.
						local safe = self:SafePosition(position, nil, hazards)
						local direct = safe and self:FieldPathSafe(rootPosition, position, hazards)
						if direct or (frame and safe) then
							local score = Vector3.new(position.X - rootPosition.X, 0, position.Z - rootPosition.Z).Magnitude
								+ (direct and 0 or 25)
							if options.priorityIcon == icon then
								score -= 200000
							elseif not options.ignoreprio and selected then
								score -= 2000
							elseif reward and (options.loot or not options.ignoreprio) then
								-- Top-rank drops (eggs, Star Jelly, materials) also beat a precise target (-1500), so a drop
								-- that lands while farming a sprout is taken before someone else gets it.
								local ranked = lootValues[icon]
								score -= (ranked and ranked[2] <= Logic.LOOT_TOP_RANK) and 1800 or 1000
							end
							local entry = { token, icon, not direct }
							if isLink then
								if score < linkScore then
									link, linkScore = entry, score
								end
							elseif score < bestScore then
								best, bestScore = entry, score
							end
						end
					end
				end
			end
		end
	end
	return { best = best, bestScore = bestScore, link = link, linkScore = linkScore, others = others, pending = pending,
		candidates = candidates }
end

-- Walks to the token AtlasFarmStep chose, then marks it so the next steps do not turn back for it.
function App:CollectChosenToken(chosen, field, generation, character, hazards, options, frame, refreshHazards, hazardInterval)
	local token, icon, detour = chosen[1], chosen[2], chosen[3]
	self.SeenTokens[token] = os.clock()
	local arrived
	if not options.combatIcons and Logic.rareLootPriority(self.Config, icon) then
		arrived = self:MoveTo(token.Position, generation, options.interrupt)
	elseif detour then
		arrived = self:WalkFieldDetour(field, token, generation, character, hazards, options.radius, options.interrupt, options.edge, refreshHazards, hazardInterval)
	elseif frame then
		arrived = self:WalkFieldPoint(token.Position, generation, character, token, hazards, options.radius, options.interrupt, refreshHazards, hazardInterval)
	else
		arrived = self:WalkBossPoint(token.Position, generation, options.radius or 2, character, options.interrupt, true, token)
	end
	local _, _, reached = self:Character()
	if not arrived then
		self.SeenTokens[token] = os.clock() + 1
	elseif not token.Parent or (reached and (token.Position - reached.Position).Magnitude <= 6) then
		-- Reached: it is ours, though it stays on screen for about a second while it rises (App:TokenTaken).
		self.SeenTokens[token] = os.clock() + 2
	end
	self:ObserveTokenPickup(token, generation)
end

function App:AtlasFarmStep(field, generation, options)
	local character = options.character or select(1, self:Character())
	if not self:BossAlive(character, generation) or (options.interrupt and options.interrupt()) then
		return false, false
	end
	local inField = field and not options.ignorefield
	if inField and not options.skipFieldApproach then
		-- Atlas returns to the field before every step.
		local _, _, current = self:Character()
		local zone = self:Field(current.Position)
		if (zone ~= field or math.abs(current.Position.Y - field.Position.Y) >= 12)
			and not self:GoToField(field, generation, options.interrupt)
		then
			return false, false
		end
	end
	local _, _, root = self:Character()
	if not root then
		return false, false
	end
	if options.dig then
		self:Dig()
	end
	local function refreshHazards()
		local hazards = self:Hazards()
		local extra = options.avoid
		if type(extra) == "function" then
			extra = extra(self)
		end
		for _, hazard in ipairs(extra or {}) do
			hazards[#hazards + 1] = hazard
		end
		return hazards
	end
	local hazards = refreshHazards()
	local hazardInterval = options.combatIcons and 0.05 or nil
	if inField
		and (options.combatIcons or not options.skipFieldApproach or self:Field(root.Position) == field)
		and self:EscapeFieldMobs(field, generation, character, hazards, refreshHazards, options.interrupt)
	then
		return false, true
	end
	local rewards = self:RewardIcons()
	self.TokenIconCache = self.TokenIconCache or {}
	local iconCache = self.TokenIconCache
	local frame, halfX, halfZ
	if inField then
		frame = field.CFrame
		halfX, halfZ = field.Size.X / 2 + (options.edge or 1), field.Size.Z / 2 + (options.edge or 1)
	end
	local rootPosition, now = root.Position, os.clock()
	local origin, range = options.origin, options.range
	-- Sprout loot uses the fixed loot order and group scoring (Logic.pickLoot) instead of nearest-first.
	local sprout = options.loot and options.sprout
	local lootValues = self:LootValues()
	-- A move that fails instantly must still yield, or a farming loop would never let a frame pass.
	local function settle()
		if os.clock() == now then
			Services.RunService.Heartbeat:Wait()
		end
	end
	local found = self:FieldTokenScan({
		options = options, frame = frame, halfX = halfX, halfZ = halfZ, origin = origin, range = range,
		rootPosition = rootPosition, now = now, hazards = hazards, sprout = sprout, lootValues = lootValues,
		rewards = rewards, iconCache = iconCache,
	})
	local best, bestScore, link, linkScore, others, pending = found.best, found.bestScore, found.link, found.linkScore,
		found.others, found.pending
	local candidates = found.candidates
	if sprout then
		best = self:PickSproutLoot(candidates, rootPosition, character, hazards, frame)
	end
	-- Token Link comes first, as in Atlas, but only when it has other drops to pull in.
	local chosen = best
	if link and (options.combatIcons or others > 0) then
		chosen = link
	end
	-- Precise targets speed up kills and sprout pops, so they outrank ordinary tokens
	-- but not loot you marked as priority. Loot windows skip them.
	if not options.loot and not options.recovering and not (options.combatIcons and chosen == link and link ~= nil) then
		local mark = self:PreciseTarget(root, function(position)
			if frame then
				local point = frame:PointToObjectSpace(position)
				if math.abs(point.X) > halfX or math.abs(point.Z) > halfZ or math.abs(point.Y) > 12 then
					return false
				end
			elseif origin and math.abs(position.Y - origin.Y) >= 12 then
				return false
			end
			if origin and range and (position - origin).Magnitude > range then
				return false
			end
			return self:SafePosition(position, nil, hazards) and self:FieldPathSafe(rootPosition, position, hazards)
		end)
		local chosenScore = chosen == link and linkScore or bestScore
		local markScore = mark
			and Vector3.new(mark.Position.X - rootPosition.X, 0, mark.Position.Z - rootPosition.Z).Magnitude - 1500
		if mark and markScore < chosenScore then
			self.TouchedPrecise[mark] = os.clock()
			if frame then
				self:WalkFieldPoint(mark.Position, generation, character, nil, hazards, 2, options.interrupt, refreshHazards, hazardInterval)
			else
				self:WalkBossPoint(mark.Position, generation, 2, character, options.interrupt)
			end
			settle()
			return true, pending
		end
	end
	if chosen then
		self:CollectChosenToken(chosen, field, generation, character, hazards, options, frame, refreshHazards, hazardInterval)
		settle()
		return true, pending
	end
	if frame and not options.noroam and not options.loot then
		-- Nothing to grab: walk toward a random safe spot for up to a second, like Atlas.
		for _ = 1, 20 do
			local x = (math.random() * 2 - 1) * math.max(1, halfX - 4)
			local z = (math.random() * 2 - 1) * math.max(1, halfZ - 4)
			local point = frame:PointToWorldSpace(Vector3.new(x, 0, z))
			point = Vector3.new(point.X, rootPosition.Y, point.Z)
			if
				(point - rootPosition).Magnitude > 6
				and (not origin or not range or (point - origin).Magnitude <= range)
				and self:SafePosition(point, nil, hazards)
				and self:FieldPathSafe(rootPosition, point, hazards)
			then
				local limit = os.clock() + 1
				self:WalkFieldPoint(point, generation, character, nil, hazards, 3, function()
					return os.clock() > limit or (options.interrupt and options.interrupt())
				end, refreshHazards, hazardInterval)
				settle()
				return false, pending
			end
		end
	end
	Services.RunService.Heartbeat:Wait()
	return false, pending
end

-- Atlas-style loot window. It ends early once the area has been empty for a moment, and stays open
-- while real drops remain so hopping waits for them.
function App:AtlasLoot(field, seconds, generation, character, options)
	options = table.clone(options or {})
	options.loot, options.character = true, character
	local started, collected = os.clock(), self.Stats.s.tokens
	local minimum, finish, busy = options.minSeconds or math.min(seconds, 5), started + seconds + 15, started
	-- R8: with a report waiting, the window closes the moment no wanted drop is left, so the hop starts at once.
	local reportCheckAt, reportWaiting = 0, false
	while self:BossAlive(character, generation) and not (options.interrupt and options.interrupt()) do
		local moved, pending = self:AtlasFarmStep(field, generation, options)
		local now = os.clock()
		if moved or pending then
			busy = now
		end
		if now >= reportCheckAt then
			reportCheckAt = now + 1
			reportWaiting = self.Config ~= nil and self.Config.room ~= "" and Backend ~= nil and Backend:NextEvent() ~= nil
		end
		local elapsed = now - started
		-- A queued report must not close a sprout loot window: the sprout has already popped,
		-- and leaving after one second strands its drops. Other loot windows retain the quick-hop rule.
		local reportCanEndWindow = reportWaiting and not options.sprout and elapsed >= 1
		if not pending and (elapsed >= seconds or (elapsed >= minimum and now - busy >= 2.5) or reportCanEndWindow) then
			self:CancelMovement()
			return self.Stats.s.tokens - collected, true
		end
		if now >= finish then
			self:CancelMovement()
			return self.Stats.s.tokens - collected, false
		end
	end
	self:CancelMovement()
	return self.Stats.s.tokens - collected, false
end

function App:EnterBossArena(boss, generation, character)
	self:SetStatus("Walking to " .. boss.name)
	return self:BossAlive(character, generation) and self:MoveTo(boss.entry, generation)
end

function App:WaitOwnBoss(boss, generation, character)
	local deadline = os.clock() + 5
	repeat
		local folder = workspace:FindFirstChild("Monsters")
		for _, monster in ipairs(folder and folder:GetChildren() or {}) do
			local target = monster:FindFirstChild("Target")
			local root = monster:FindFirstChild("HumanoidRootPart")
			local humanoid = monster:FindFirstChildOfClass("Humanoid")
			if
				monster.Name:find(boss.name, 1, true)
				and target
				and (target.Value == Player or target.Value == character)
				and root
				and humanoid
				and humanoid.Health > 0
			then
				return monster, humanoid
			end
		end
		Services.RunService.Heartbeat:Wait()
	until not self:BossAlive(character, generation) or os.clock() > deadline
	return nil
end

function App:GroundBossFight(boss, monster, humanoid, generation, character)
	local groups, index = Logic.BossRoutes[boss.key], 1
	local function ended()
		return not monster.Parent or humanoid.Health <= 0
	end
	while self:BossAlive(character, generation) and not ended() do
		for _, coordinates in ipairs(groups[index]) do
			if ended() or not self:BossAlive(character, generation) then
				break
			end
			local arrived = self:WalkBossPoint(Vector3.new(table.unpack(coordinates)), generation, 8, character, ended)
			if not arrived and not ended() then
				return false
			end
		end
		if not ended() then
			if boss.key == "tb" then
				while self:BossAlive(character, generation) and not ended() do
					local _, _, root = self:Character()
					local bear = self:Position(monster)
					if not root or not bear then
						return false
					end
					if Vector3.new(bear.X - root.Position.X, 0, bear.Z - root.Position.Z).Magnitude < 25 then
						break
					end
					Services.RunService.Heartbeat:Wait()
				end
			else
				self:BossPause(1, generation, character, ended)
			end
		end
		index = index == #groups and (boss.key == "tb" and 3 or 2) or index + 1
	end
	return self:BossAlive(character, generation) and ended()
end

-- Atlas's walking Coconut Crab method: stay in Coconut Field, keep clear of the crab and the lanes its
-- coconuts fall in, and pick up tokens while it fights.
function App:CrabWalkFight(monster, humanoid, field, generation, character)
	local root = monster:FindFirstChild("HumanoidRootPart")
	local particles = workspace:FindFirstChild("Particles")
	local coconuts = 0
	local disks = {} -- strong: weak Instance keys vanish while the disk still exists
	local connection = particles
		and particles.ChildAdded:Connect(function(child)
			if child.Name == "WarningDisk" and child:IsA("BasePart") and child.Size.X > 38 then
				disks[child] = true
				coconuts += 1
			end
		end)
	local ok = true
	while self:BossAlive(character, generation) and monster.Parent and humanoid.Health > 0 do
		local center = root and root.Parent and root.Position or self:Position(monster)
		if not center then
			break
		end
		self:UseOil("Coconut Crab")
		local avoid = { { position = center, radius = 50 } }
		for step = 1, 5 do
			avoid[#avoid + 1] = { position = center + Vector3.new(30 * step, 0, 0), radius = 30 }
			avoid[#avoid + 1] = { position = center - Vector3.new(30 * step, 0, 0), radius = 30 }
		end
		if coconuts == 0 or coconuts >= 8 then
			coconuts = 0
			for step = 1, 4 do
				avoid[#avoid + 1] = { position = center + Vector3.new(0, 0, 40 * step), radius = 40 }
				avoid[#avoid + 1] = { position = center - Vector3.new(0, 0, 40 * step), radius = 40 }
			end
		end
		for disk in pairs(disks) do
			if disk.Parent then
				avoid[#avoid + 1] = { position = disk.Position, radius = disk.Size.X / 2 + 3 }
			else
				disks[disk] = nil
			end
		end
		self:AtlasFarmStep(field, generation, { character = character, avoid = avoid })
	end
	if connection then
		connection:Disconnect()
	end
	return ok and self:BossAlive(character, generation)
end

function App:FightBoss(boss, generation)
	local character = select(1, self:Character())
	if not character or not self:IsRunning(generation) then
		return false
	end
	local ok, result = xpcall(function()
		if not self:AcquireBabyLove(boss.name, boss.babyField, generation, character) then
			return false
		end
		local before = table.clone(self:Inventory(true))
		local crabWalk = boss.key == "crab" -- Coconut Crab is always fought on foot
		local crabField = workspace.FlowerZones:FindFirstChild("Coconut Field")
		if crabWalk then
			self:SetStatus("Going to " .. boss.name)
			if not crabField or not self:GoToField(crabField, generation) then
				return false
			end
		elseif not self:BossAlive(character, generation) or not self:EnterBossArena(boss, generation, character) then
			return false
		end
		local monster, humanoid = self:WaitOwnBoss(boss, generation, character)
		if not monster then
			self:Log(boss.name .. " did not spawn for this account")
			return false
		end
		local monsterRoot = monster:FindFirstChild("HumanoidRootPart")
		local started = os.clock()
		self:SetStatus("Fighting " .. boss.name)
		if crabWalk then
			if not self:CrabWalkFight(monster, humanoid, crabField, generation, character) then
				return false
			end
		elseif not self:GroundBossFight(boss, monster, humanoid, generation, character) then
			return false
		end
		if humanoid.Health > 0 and self:BossCooldown(boss) == 0 then
			self:Log(boss.name .. " disappeared without a confirmed defeat")
			return false
		end
		if not self:BossAlive(character, generation) then
			return false
		end
		self:SetStatus("Collecting " .. boss.name .. " loot")
		local lootField = boss.key == "crab" and workspace.FlowerZones["Coconut Field"] or nil
		self.PendingBossLoot = {
			boss = boss,
			origin = lootField and lootField.Position + Vector3.new(0, 3, 0)
				or (monsterRoot and monsterRoot.Position)
				or boss.origin,
			field = lootField,
			before = before,
			started = started,
		}
		return self:FinishBossLoot(generation, character)
	end, debug.traceback)
	if self.Generation == generation then
		self:CancelMovement()
	end
	if not ok then
		self:Log("Boss fight failed: " .. tostring(result))
		return false
	end
	return result
end

function App:FinishBossLoot(generation, character)
	local pending = self.PendingBossLoot
	if not pending then
		return true
	end
	character = character or select(1, self:Character())
	if not character or not self:BossAlive(character, generation) then
		return false
	end
	local boss = pending.boss
	self:SetStatus("Collecting " .. boss.name .. " loot")
	-- Atlas collects every drop near the boss, honey included, for a fixed window.
	local _, complete = self:AtlasLoot(pending.field, boss.lootSeconds, generation, character, {
		origin = boss.key == "kb" and boss.origin or (not pending.field and pending.origin or nil),
		range = not pending.field and boss.range or nil,
		honey = not pending.field,
		ignoreprio = not pending.field,
		checkheight = boss.key == "tb",
		minSeconds = boss.key == "kb" and 10 or nil,
		radius = boss.key == "kb" and 1.25 or nil,
		completeDrops = boss.key == "kb",
	})
	if (not complete or not self:BossAlive(character, generation)) and not self:LootGiveUp(pending, generation, boss.name) then
		return false
	end
	self.Stats.s.boss[boss.key] = Logic.number(self.Stats.s.boss[boss.key], 0, 0) + 1
	self.Stats.tboss[boss.key] = Logic.number(self.Stats.tboss[boss.key], 0, 0) + 1
	self:RecordLoot("boss", pending.before)
	self:Event("boss", boss.name .. " defeated", { Boss = boss.key, Duration = os.clock() - pending.started })
	self.BossDone[boss.key], self.PendingBossLoot = true, nil
	return true
end

function App:ManageBosses(generation, interrupt)
	if not self:FinishBossLoot(generation) then
		return false
	end
	-- A boss that keeps failing (it never spawns, Baby Love fails...) backs off on the shared ladder,
	-- saved across hops. Waiting to retry never holds up hunting or hopping: returning false here used
	-- to keep accounts in one server forever. "bosses" backs off all of them after a cancelled boss task.
	local hasHive = self:OwnHive()
	-- During a hunt, personal bosses can use a claimed hive but must not claim one in a scan-only server.
	if (not hasHive and #self:EnabledModes() > 0) or self:BackoffLeft("bosses") > 0 then
		return self:IsRunning(generation)
	end
	for _, boss in ipairs(Bosses) do
		if not self:IsRunning(generation) then
			return false
		end
		if interrupt and interrupt() then
			return true
		end
		if
			self.Config[boss.option]
			and not self.BossDone[boss.key]
			and self:BackoffLeft("boss:" .. boss.key) == 0
			and self:BeeCount() >= boss.bees
			and self:BossCooldown(boss) == 0
		then
			if not hasHive then
				if not self:ClaimHive(generation) then
					self:BackoffFail("bosses")
					return false
				end
				hasHive = true
			end
			if not self:FightBoss(boss, generation) then
				local fails, delay = self:BackoffFail("boss:" .. boss.key)
				if fails >= 2 then
					self:Log(("%s failed %d times; retrying in %d min"):format(boss.name, fails, math.floor(delay / 60)))
					self:Save()
				end
				return false
			end
			self:BackoffClear("boss:" .. boss.key)
			self.BossDone[boss.key] = true
		end
	end
	return self:IsRunning(generation)
end

-- Guards put a changed property back if the game resets it. They listen to that one property only: a guard on
-- object.Changed ran Lua for every CFrame step of every moving part (bees, tokens), which cost more frames than
-- Anti Lag saved. Records of destroyed objects are dropped by App:PrunePerformance.
function App:WatchPerformance(object, property)
	self.PerformanceGuards = self.PerformanceGuards or {} -- strong, see App:ChangeProperty
	local guard = self.PerformanceGuards[object]
	if not guard then
		guard = { writing = false, connections = {}, watched = {} }
		self.PerformanceGuards[object] = guard
	end
	if property == nil or guard.watched[property] then
		return guard
	end
	guard.watched[property] = true
	pcall(function()
		guard.connections[property] = object:GetPropertyChangedSignal(property):Connect(function()
			if guard.writing then
				return
			end
			local targets = self.PerformanceTargets[object]
			local setting = targets and targets[property]
			if not setting then
				return
			end
			local ok, current = pcall(function()
				return object[property]
			end)
			if ok and current ~= setting.value then
				self.PerformanceChanges[object][property] = current
				guard.writing = true
				pcall(function()
					object[property] = setting.value
				end)
				guard.writing = false
			end
		end)
	end)
	return guard
end

-- The Performance settings are Atlas 1.2's Anti Lag folder, one setting each, doing what Atlas does.
-- * Put back when turned off: Anti Lag (quality level, lighting, water, post effects, pollen pop-ups), Hide BSS UI and
--   Disable 3D Rendering. A few objects only, recorded by App:ChangeProperty and guarded by App:WatchPerformance.
-- * One way until the next server, as in Atlas: Hide Flowers, Destroy Balloons, Destroy Textures and Destroy
--   Decorations destroy what they cover; Hide Tokens, Hide Particles, Hide Bees and Hide Other Players hide or destroy
--   what they cover, including what appears later, through a few folder connections (stopped at once when turned off).
-- Nothing else in the map is recorded or watched. Recording every object (2.15.23 and older) wore the game down over
-- a long session (user report: 3 FPS after a day).

function App:ChangeProperty(object, property, value)
	local ok, original = pcall(function()
		return object[property]
	end)
	if not ok then
		return false
	end
	self.PerformanceTargets = self.PerformanceTargets or {}
	local properties = self.PerformanceChanges[object]
	if not properties then
		properties = {}
		self.PerformanceChanges[object] = properties
	end
	if properties[property] == nil then
		properties[property] = original
	end
	local targets = self.PerformanceTargets[object]
	if not targets then
		targets = {}
		self.PerformanceTargets[object] = targets
	end
	targets[property] = { value = value }
	local guard = self:WatchPerformance(object, property)
	guard.writing = true
	local changed = pcall(function()
		if object[property] ~= value then
			object[property] = value
		end
	end)
	guard.writing = false
	if not changed then
		targets[property], properties[property] = nil, nil
	end
	return changed
end

-- Puts one changed property back and stops guarding it.
function App:RevertProperty(object, property)
	local properties = self.PerformanceChanges[object]
	if not properties or properties[property] == nil then
		return
	end
	local guard = self.PerformanceGuards and self.PerformanceGuards[object]
	local connection = guard and guard.connections[property]
	if connection then
		connection:Disconnect()
		guard.connections[property], guard.watched[property] = nil, nil
	end
	local original = properties[property]
	properties[property] = nil
	if self.PerformanceTargets and self.PerformanceTargets[object] then
		self.PerformanceTargets[object][property] = nil
	end
	pcall(function()
		object[property] = original
	end)
	if next(properties) == nil then
		self.PerformanceChanges[object] = nil
	end
end

-- Sets a property while `on`, puts it back otherwise.
function App:SetVisual(object, property, value, on)
	if object == nil then
		return
	end
	if on then
		self:ChangeProperty(object, property, value)
	else
		self:RevertProperty(object, property)
	end
end

function App:StopVisualWatchers()
	for _, connection in pairs(self.VisualConnections or {}) do
		pcall(connection.Disconnect, connection)
	end
	self.VisualConnections = {}
end

function App:RestorePerformance()
	self.PerformanceSweep = (self.PerformanceSweep or 0) + 1 -- stops a pass still running
	self:StopVisualWatchers()
	for _, guard in pairs(self.PerformanceGuards or {}) do
		for _, connection in pairs(guard.connections) do
			connection:Disconnect()
		end
	end
	if self.PerformanceGuards then
		table.clear(self.PerformanceGuards)
	end
	if self.PerformanceTargets then
		table.clear(self.PerformanceTargets)
	end
	for object, properties in pairs(self.PerformanceChanges) do
		for property, value in pairs(properties) do
			pcall(function()
				object[property] = value
			end)
		end
	end
	table.clear(self.PerformanceChanges)
	pcall(function()
		Services.RunService:Set3dRenderingEnabled(true)
	end)
end

-- Atlas 1.2's "Destroy Decorations" list (workspace children, then Decorations children). Nothing here is used by
-- the script: routes, raycasts and boss approaches either ignore these or check whether they still exist.
local DESTROY_WORKSPACE = {
	"Amulets", "Shell Amulets", "Stickbug Amulets", "BallArrowFolder", "BoostBalls", "Campsite", "ClassicMinigame",
	"Cubs", "Faces", "FieldDecos", "Frame", "Frogs", "Goo", "Paths", "Invisible Walls", "Leaderboards", "Territories",
	"TheGamesEvent", "TheGames_WideBanners", "Bee Bear Hive", "Noob Bear", "OnettNPC", "Pro Bear", "Top Bear",
	"BuckoAtHQ", "RileyAtHQ", "Honey", "Lion",
}
local DESTROY_DECORATIONS = {
	"35ZoneCave", "BubbleWandChimney", "TreatBooth", "Coconut Field", "Pepper Patch", "Pine Tree", "SpiderCave",
	"Petal Shop", "JumpGames", "PEggMaze",
}
local DECORATION_PATTERNS = { "Dandelion", "Clover", "Rose", "Sign", "Glider" }
local MISC_NAMES = { Bamboo = true, Bush = true, Mushroom = true }
-- Route points that stand on the Treat Booth; Atlas drops them when it destroys decorations, and so do we.
Logic.ATLAS_DECORATION_NODES = { 3263, 3264, 3265 }

local function destroy(parent, name)
	local object = parent and parent:FindFirstChild(name)
	if object then
		pcall(object.Destroy, object)
		return 1
	end
	return 0
end

-- Returns how many objects it destroyed.
function App:DestroyDecorations()
	local count = 0
	for _, name in ipairs(DESTROY_WORKSPACE) do
		count += destroy(workspace, name)
	end
	count += destroy(workspace:FindFirstChild("Map"), "Fences")
	count += destroy(workspace:FindFirstChild("HiveDeco"), "HiveModels")
	local decorations = workspace:FindFirstChild("Decorations")
	if decorations then
		local misc = decorations:FindFirstChild("Misc")
		for _, child in ipairs(misc and misc:GetChildren() or {}) do
			if MISC_NAMES[child.Name] or child.Name:find("Blue Flower", 1, true) then
				pcall(child.Destroy, child)
				count += 1
			end
		end
		for _, name in ipairs(DESTROY_DECORATIONS) do
			count += destroy(decorations, name)
		end
		for _, child in ipairs(decorations:GetChildren()) do
			local name = child.Name
			local match = name == "ShopWord"
			for _, pattern in ipairs(DECORATION_PATTERNS) do
				match = match or name:find(pattern, 1, true) ~= nil
			end
			if match then
				pcall(child.Destroy, child)
				count += 1
			end
		end
	end
	for _, child in ipairs(workspace:GetChildren()) do
		if child:IsA("BasePart") and child.CollisionGroup == "BoostBallBarrier" then
			pcall(child.Destroy, child)
			count += 1
		end
	end
	self.DecorationsDestroyed = true
	if self.AtlasGraph then
		Logic.atlasRemoveNodes(self.AtlasGraph, Logic.ATLAS_DECORATION_NODES)
	end
	return count
end

-- What the one-way map pass leaves alone: things the script reads, and the game's moving actors.
local function keepObject(object, keep)
	for _, folder in ipairs(keep) do
		if object:IsDescendantOf(folder) then
			return true
		end
	end
	local model = object:FindFirstAncestorOfClass("Model")
	return model ~= nil and Services.Players:GetPlayerFromCharacter(model) ~= nil
end

-- One pass over the map (Atlas "Destroy Textures"): plain materials, decals, textures and particle emitters
-- destroyed. A few milliseconds per frame, so it never freezes a slow phone; a newer pass or an unload stops it.
local PERFORMANCE_BUDGET, PERFORMANCE_CHECK = 0.004, 25
function App:FlattenMap()
	local sweep = self.PerformanceSweep
	task.spawn(function()
		local keep = {}
		for _, name in ipairs({ "Collectibles", "TreasureCollectibles", "Particles", "Toys", "Planters", "Sprouts", "Bees",
			"NPCBees", "Monsters", "Gadgets" }) do
			local folder = workspace:FindFirstChild(name)
			if folder then
				keep[#keep + 1] = folder
			end
		end
		local started, visited = os.clock(), 0
		for _, object in ipairs(workspace:GetDescendants()) do
			if visited % PERFORMANCE_CHECK == 0 and os.clock() - started >= PERFORMANCE_BUDGET then
				task.wait()
				started = os.clock()
				if self.PerformanceSweep ~= sweep or not self:OwnsClient() then
					return
				end
			end
			visited += 1
			if object.Parent and not keepObject(object, keep) then
				pcall(function()
					if object:IsA("BasePart") then
						if object.CollisionGroup == "BoostBallBarrier" then
							object:Destroy()
						else
							object.Material, object.Reflectance = Enum.Material.Plastic, 0
						end
					elseif object:IsA("Decal") or object:IsA("Texture") then
						object:Destroy()
					elseif object:IsA("ParticleEmitter") and object.Name ~= "PuffshroomSpores" then
						object:Destroy()
					end
				end)
			end
		end
	end)
end

function App:WatchVisual(signal, handler)
	self.VisualConnections = self.VisualConnections or {}
	local connection = signal:Connect(function(...)
		pcall(handler, ...)
	end)
	table.insert(self.VisualConnections, connection)
	return connection
end

local EFFECTS = { ParticleEmitter = true, Trail = true, Beam = true, Smoke = true, Fire = true, Sparkles = true }
local function quiet(object)
	if EFFECTS[object.ClassName] then
		object.Enabled = false
	end
end

local function hidePart(object)
	if object:IsA("BasePart") then
		object.LocalTransparencyModifier = 1
	elseif object:IsA("Decal") or object:IsA("Texture") then
		object.Transparency = 1
	else
		quiet(object)
	end
end

local HONEY_TOKEN = "1472135114"

-- Destroys a folder's children now and as they arrive (Atlas Hide Bees).
function App:ClearFolder(folder)
	if not folder then
		return
	end
	folder:ClearAllChildren()
	self:WatchVisual(folder.ChildAdded, function(child)
		Services.RunService.Heartbeat:Wait()
		child:Destroy()
	end)
end

-- Hide Tokens hides every token, or with Only Hide Honey Tokens just honey tokens. The token parts stay, since the
-- script finds tokens through them.
function App:HideTokens(each)
	for _, name in ipairs({ "Collectibles", "TreasureCollectibles" }) do
		local folder = workspace:FindFirstChild(name)
		if folder and self.Config.honeytokens then
			local function check(token)
				task.wait() -- the icon decal arrives with or just after the part
				if token.Parent and self:TokenIcon(token) == HONEY_TOKEN then
					hidePart(token)
					for _, object in ipairs(token:GetDescendants()) do
						pcall(hidePart, object)
					end
				end
			end
			for _, token in ipairs(folder:GetChildren()) do
				task.spawn(pcall, check, token)
			end
			self:WatchVisual(folder.ChildAdded, check)
		elseif folder then
			each(folder, hidePart)
		end
	end
end

-- Hide Other Players destroys their characters, as Atlas does.
function App:HidePlayers()
	local function dropCharacter(character)
		Services.RunService.Heartbeat:Wait()
		character:Destroy()
	end
	for _, player in ipairs(Services.Players:GetPlayers()) do
		if player ~= Player then
			if player.Character then
				pcall(dropCharacter, player.Character)
			end
			self:WatchVisual(player.CharacterAdded, dropCharacter)
		end
	end
	self:WatchVisual(Services.Players.PlayerAdded, function(player)
		self:WatchVisual(player.CharacterAdded, dropCharacter)
	end)
end

-- The hide settings. App:ApplyPerformance drops every connection when the settings change and sets up the ones
-- still on, so a hide setting turned off stops affecting new objects at once.
function App:StartVisualWatchers()
	self:StopVisualWatchers()
	local config = self.Config
	local function each(folder, handler)
		if not folder then
			return
		end
		for _, object in ipairs(folder:GetDescendants()) do
			pcall(handler, object)
		end
		self:WatchVisual(folder.DescendantAdded, handler)
	end
	if config.hidebees then
		self:ClearFolder(workspace:FindFirstChild("Bees"))
	end
	if config.hideactors then
		self:HidePlayers()
	end
	if config.hidetokens then
		self:HideTokens(each)
	end
	if config.hideeffects then
		each(workspace:FindFirstChild("Particles"), hidePart)
		self:ClearFolder(workspace:FindFirstChild("PlayerFlames"))
		if not config.hidebees then
			each(workspace:FindFirstChild("Bees"), function(object)
				if EFFECTS[object.ClassName] then
					object:Destroy()
				end
			end)
		end
		for _, name in ipairs({ "Collectibles", "TreasureCollectibles" }) do
			each(workspace:FindFirstChild(name), quiet)
		end
	end
	if config.hideballoons then
		local balloons = workspace:FindFirstChild("Balloons")
		destroy(balloons, "FieldBalloons")
		if balloons then
			self:WatchVisual(balloons.ChildAdded, function(child)
				if child.Name == "FieldBalloons" then
					child:Destroy()
				end
			end)
		end
	end
end

-- Drops the guard records of objects that left the game (only a few are ever guarded now).
function App:PrunePerformance()
	for _, map in ipairs({ self.PerformanceChanges, self.PerformanceTargets or {}, self.PerformanceGuards or {} }) do
		local gone = {}
		for object in pairs(map) do
			local ok, parent = pcall(function() return object.Parent end)
			if not ok or (parent == nil and object ~= Services.Lighting) then gone[#gone + 1] = object end
		end
		for _, object in ipairs(gone) do
			local guard = map == self.PerformanceGuards and map[object]
			if guard then
				for _, connection in pairs(guard.connections) do pcall(connection.Disconnect, connection) end
			end
			map[object] = nil
		end
	end
end

-- Drops entries for objects that left the game from the strong-keyed maps (see Completed in App).
function App:PruneObjectMaps()
	for _, key in ipairs({ "Completed", "SeenTokens", "ViciousThornRetry", "CountedTokens", "TouchedPrecise",
		"TokenIconCache", "WalkMassChanges", "WindyRetry" }) do
		local map = self[key]
		if type(map) == "table" then
			local gone = {}
			for object in pairs(map) do
				local ok, parent = pcall(function() return object.Parent end)
				if not ok or parent == nil then gone[#gone + 1] = object end
			end
			for _, object in ipairs(gone) do
				map[object] = nil
			end
		end
	end
end

-- Atlas's Anti Lag also turns the game's pollen pop-ups off. That is the player's own game setting, saved on the
-- account, so `lagpopups` remembers that we turned it off and it is turned back on with Anti Lag, even after a hop.
function App:SetPollenPopUps(off)
	local gameSettings = self:Cache().Settings
	if off and not self.Config.lagpopups and type(gameSettings) == "table" and gameSettings.PollenPopUps ~= false then
		gameSettings.PollenPopUps = false
		self.Config.lagpopups = true
		self:Remote("PlayerSettingsEvent", "PollenPopUps", false)
		self:QueueSave()
	elseif not off and self.Config.lagpopups then
		if type(gameSettings) == "table" then
			gameSettings.PollenPopUps = true
		end
		self.Config.lagpopups = false
		self:Remote("PlayerSettingsEvent", "PollenPopUps", true)
		self:QueueSave()
	end
end

-- Destroy settings run once per server; turning one off takes effect in the next server.
function App:DestroyOnce()
	local config = self.Config
	if config.destroytextures and not self.TexturesDestroyed then
		self.TexturesDestroyed = true
		self:FlattenMap()
	end
	if config.destroydecor and not self.DecorationsDestroyed then
		self:Log("Destroy Decorations: removed " .. self:DestroyDecorations() .. " objects for this server")
	end
	if config.hidescenery and not self.FlowersDestroyed then
		self.FlowersDestroyed = true
		destroy(workspace, "Flowers")
	end
end

function App:ApplyPerformance()
	if not self.Config then
		return
	end
	local config = self.Config
	local lag = config.antialag == true
	pcall(function()
		self:SetVisual(settings().Rendering, "QualityLevel", Enum.QualityLevel.Level01, lag)
	end)
	for property, value in pairs({ GlobalShadows = false, FogStart = 100000, FogEnd = 100000, Brightness = 0 }) do
		self:SetVisual(Services.Lighting, property, value, lag)
	end
	local terrain = workspace:FindFirstChildOfClass("Terrain")
	for property, value in pairs({ WaterWaveSize = 0, WaterWaveSpeed = 0, WaterReflectance = 0, WaterTransparency = 0 }) do
		self:SetVisual(terrain, property, value, lag)
	end
	for _, effect in ipairs(Services.Lighting:GetChildren()) do
		if effect:IsA("PostEffect") then
			self:SetVisual(effect, "Enabled", false, lag)
		end
	end
	pcall(self.SetPollenPopUps, self, lag)
	local gui = Player:FindFirstChild("PlayerGui")
	self:SetVisual(gui and gui:FindFirstChild("ScreenGui"), "Enabled", false, config.hidegameui == true)
	self:DestroyOnce()
	self:StartVisualWatchers()
	pcall(function()
		Services.RunService:Set3dRenderingEnabled(not config.hide3d)
	end)
end
-- Interface ----------------------------------------------------------------------------------------
-- Built entirely in code with the original BubbleHop look: a 600px window with a 162px sidebar,
-- compact 24px rows, pill switches, filled-bar sliders and full-width dropdown buttons.
-- Every control binds to a setting and refreshes itself through UI.Controls.
local UI = {
	Controls = {},
	Tabs = {},
	ActiveTab = "main",
	Window = nil,
	Width = 600,
	SidebarWidth = 162,
	HeaderHeight = 54,
	FooterHeight = 14,
	MinScale = 0.4, -- corner-grip scale limits
	MaxScale = 1.5,
	MinHeight = 200, -- smallest content height; the largest is whatever fits on screen
	Theme = {
		Window = Color3.fromRGB(17, 18, 23),
		Sidebar = Color3.fromRGB(11, 12, 16),
		Card = Color3.fromRGB(24, 26, 34),
		StatusCard = Color3.fromRGB(27, 30, 44),
		StatusLine = Color3.fromRGB(40, 44, 62),
		Tile = Color3.fromRGB(17, 18, 23),
		Line = Color3.fromRGB(34, 37, 48),
		Control = Color3.fromRGB(44, 47, 60),
		Selected = Color3.fromRGB(29, 32, 48),
		Accent = Color3.fromRGB(110, 128, 255),
		Green = Color3.fromRGB(70, 200, 120),
		Red = Color3.fromRGB(235, 110, 125),
		Stop = Color3.fromRGB(46, 28, 34),
		Hop = Color3.fromRGB(30, 34, 50),
		HopText = Color3.fromRGB(201, 209, 255),
		Pill = Color3.fromRGB(35, 42, 69),
		ModePill = Color3.fromRGB(38, 48, 78),
		PillText = Color3.fromRGB(170, 182, 255),
		Discord = Color3.fromRGB(88, 101, 242),
		Text = Color3.fromRGB(236, 238, 245),
		Option = Color3.fromRGB(200, 200, 200),
		Muted = Color3.fromRGB(150, 155, 172),
		Faint = Color3.fromRGB(98, 103, 122),
		White = Color3.new(1, 1, 1),
	},
	-- Lucide icons (the set Fluent and Atlas use), tinted by ImageColor3.
	Icons = {
		main = "rbxassetid://10723407389", -- home
		vicious = "rbxassetid://10734975692", -- swords
		sprouts = "rbxassetid://10734965572", -- sprout
		windy = "rbxassetid://10747382750", -- wind
		mondo = "rbxassetid://10709818626", -- crown
		planters = "rbxassetid://10747830374", -- flower
		utility = "rbxassetid://10747383470", -- wrench
		priorities = "rbxassetid://10734983496", -- sliders
		settings = "rbxassetid://10734950309", -- settings
		webhooks = "rbxassetid://10734950309", -- webhook routing
		close = "rbxassetid://10747384394", -- x
		minimize = "rbxassetid://10734896206", -- minus
		play = "rbxassetid://10734923549", -- play
		stop = "rbxassetid://10734965702", -- square
		hop = "rbxassetid://10734953451", -- shuffle
		arrow = "rbxassetid://10709790948", -- chevron-down
	},
}
App.UI = UI
local T = UI.Theme

local FONT = "rbxasset://fonts/families/GothamSSm.json"
local function font(weight)
	return Font.new(FONT, Enum.FontWeight[weight or "Regular"], Enum.FontStyle.Normal)
end

local function isPress(input)
	return input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch
end

local LogoPng =
	[==[iVBORw0KGgoAAAANSUhEUgAAAHAAAABTCAMAAABwBnPhAAABgFBMVEWOpajm+PfP7fAWLTRSWmODoKyu0NnZ8vJ1kpqFnazg+fkVHiYiaWpIWWNGWGRykZ4YIy0YKjYPD2qRrbSu0Nex2OJTZXJyjJckNUQ1R1dqFRWMrsO32OIrPkg2TmRVVaphdoB7oK5/qtSjv8efv8f/AAD/AP/MmZkAAAAOFBsFCQ96mq0XJjJNY3BWc4SFpbMQGSMvTWTT+PtHW2n///8zSFemydCTtLrE6fB+fn5th5Lu/v4zUWew1Nu74+snOUiqqqq22+ObvMN8oLOBnKhVqqp/f795mKwPFBYHCA16mK0PFBt4lJsOFBohLDcPFBsnMjpQVVVacnxkfIez//9SboF7lqm3vb0GCAwQFRpBUlx/f/+dwccGCxA8UVl7mKx6max/v7+DmakAAD8AAP8OFBkeMkMA//8vSExxh4h///8OExo/Pz9xioqBnauBnK8DCAsHCQ8AVVU7O3Y/f39BTlpFUVtCUFxmenp4k5l2k5d6lpt9mKx9lKWVlZWGna7FnRJwAAAAgHRSTlMTYNYWHKubGSFQq6QOYaNjTeME4yZb89rlRAT/zE2sA4WVBkC9AQEFAP7+/v7+/v7+//3+Av7+/v4D/Pv+/v7+A/79/v0DBLMVKdPR/pT+c/4I/vwD/1IHcVD6Av/Q/WyQBCoEATH+AQ1MAq8EkW2TR7EDBAT1jM8yc7PSFSgHGdl8XX4AAAcoSURBVHja7ZpXW9tIFIa9lIQSIG3Tt7fRWLJkdcmWewHj2JRA6BBCQjrpfZO/vmdGMrZkWcjG5GKfnAvHT0Dz+jt1xkMEHdsMNKT/gOSQvx05PvAOmkp8Y+CzxJj8DYG30HAicTGsxC6AHVbcR+d5MbxPj69wHz04IeBp/zUfofe5xAkAZTTgv+hr9HBDTAz0HXgbUsOXeAs9VQFo9DtLi2hCT/h5VUaXASheBN/2N4YyupAYy5xuI8qZTwT4I0jtLzCDng4kxtokGsgoADBxCpzeb+B7zScbM+ghfzJAZBif9ASE8ZFH4aimiqJ441W47tYFsISmSDpGbslu4AcK1C+C2D4rRO8LqQSE0ZUd6/LHEwA2NJkkWt58/KSpOhBDpmlIhY/sID7ls7QC7rT8aCRqA0/1EQjpINsJWcjB2gO3Zbuv3CV+HuE1NQUuvYH6lzSRAbvFGKXLmkXE/PX7oPOjM+gDBeq6ejsUMRKyx5wmDjPQUz5nuw/kTa/Wp+HfjwDM6noq+0eorImEKvmHImhcRw/uPqzyEDA99WFlfJZhBGa2PtMApsKVfjiF81pijP6mbPI5C1ZXWSwwYILAmAC0UqlsH4GDr+VhPTE2dLZ+c3OrwIOelF4g+sAwWyXALNifMBr7VRbTv5ocRwQxdP1syrIWMcgTaveTBV7bULNZS81Bzsy/JJOslMns9Q6cWa3PMgLGmKG2ZoIgXbf4GqvE48k4x/NaTrUsVc1NXn3Q0pdK6z0CX2DiPFBjA7GQVpJcjFPiyWQ8HldiAASJqrqRi8WTP/8EcR49GF7+QpTeMXoBrhyKIz5l2fvptAIWd8zkqUQQuGHeT7PC5pVL0evX+Wh5dJd2/Ed7vQAJUhCARXRRa/CS1QIB5tSclqvSj8QwrMJF4WNEy1O7/5CdeVHuAYhxTWnhxJvAKPFpLpfTtILgeB6D3xcos7ITIc41MkZ44HMHCM5UPLBkUkkWyMKA1OCVdfwOVGAq0Wg0z/OVneWvJKCGHDZLD4Ese05pspJxBUImcAWK03Iab7KNSNsVGqWW5/MQ0H+7KIsWIJgdRgJjSfIyeE6RFqtVk9tKMy7DCh9tGDh3ePgrbe5dAwmSKGtZGduv2ANMN4E2s1zsDcgKrqUFO1FaPwIxtlWhjYz2DvSo8cJoR2I4D7A8RfZ14YGCC+h1YJtxWGoF7ix/DpU0e8XSq01/YCASz5k41gBWypQm/3IU0CjRct0U5uZ8gQFIzJnYbGgjjGJGDlS45zT7yOj2sCRxnMJixgfYkYijHDZ5om2EfPLifmBrW79ToifC3Wc7FegfMQASZDdA1lLw4sEy9ZN7NnqB6xna9kYi2+UK1E4eOoUN5DjpXGggVrIsQzZ2xaIcMJ6MElWGdrd/u2DDaGuygRIXiyWvtAOFOT+gqWJmxhgKGMDFDKlK9PfucrlMukLT8qajMBaL2Y51Ay/5AAWVx8xg54lvOMqeHVToUHFZK9BGuoF8rc2xeEvk8GzgnubLyFQjZl5zAwnSBcQa1x5JTa8FASOjB5V83qusYQUPMBaTWBeQx21Vr28wzONOQAOdWfRT1hnINUWSikux3jmxIMIm8mZnhfOwBwkwH+AhElZfFL0+xbyoBAEN9FaRovlugKT51Bygoltp7B6EugqzP0ghmlAkk+9I5NoVAlFxCp+1RHcUsSmaOBAIxKE30iIfGigRhXMOEPN6SmolClaWPQKInqChd8oCHwa4xBGXKunDoYglephqCpSoQKYeWIdP0INJifMPZGHhMIhLS0vwItWE1l7KwmFNZVuKkApkVoMPM/Po2ts1Kcp3BkocoUHdp1l388acnhWrjkQBc+Ib+v4IIBzW0ds3vqlToGkJYQN3kt0hy3qnxYae1Rewk6KW8+7ekce1J2hibcuPaCeJJCXTznzyAPGank3piu3fC1v22ZiZPvp8+ApdXduKRQte4GXIS6UmNPcYXoVQ/KkUrUa8pji8MEA7WX26TmWScW1q2gYwNi1dtFgaw0buhAFC6sy/uyS5NVa24VwwsxkIhIMEp1lzuHGuCA1EL0l5SGZz87r9FXYc+2fIqS0ICEiGbdn4hwaSZJ20vZq3tSHknO2enwsENmzRGcizob9UuIYmSD2Wdz7TvUBzEzQ/HgDETM3po5L9H+GBaAhNlJ+R7eS+4flS4GzHpGEXyC6GTMLGrKp38bWJgdyn5IadR4Pj/mXB5kTdMlnBnhMgr97dF0Pn10u+9x4vHZFtQF5MiVAXWZ2OjdnV6b5ddoFIyB3G61JN56uaalXpWLrX19u1u8StXiAcuzE5e8DLEbjervPOtieN/Wb25vRJ3B/eJV+H+dRhYOiOe2G50gZ8fC/ckz3fkL5wAeszYZ/r/Up25RD4uD4d/rFj3AE/36TAx6tdPXWsS+fxEGXQ31vumemuH+nDHw58B34H/t+A/wEG4ywnNUrd5AAAAABJRU5ErkJggg==]==]

local function decodeBase64(text)
	local alphabet = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
	local digits, bytes = {}, {}
	for index = 1, #alphabet do
		digits[alphabet:sub(index, index)] = index - 1
	end
	for index = 1, #text, 4 do
		local a, b, c, d =
			text:sub(index, index),
			text:sub(index + 1, index + 1),
			text:sub(index + 2, index + 2),
			text:sub(index + 3, index + 3)
		local number = digits[a] * 262144 + digits[b] * 4096 + (digits[c] or 0) * 64 + (digits[d] or 0)
		bytes[#bytes + 1] = string.char(math.floor(number / 65536) % 256)
		if c ~= "=" then
			bytes[#bytes + 1] = string.char(math.floor(number / 256) % 256)
		end
		if d ~= "=" then
			bytes[#bytes + 1] = string.char(number % 256)
		end
	end
	return table.concat(bytes)
end

-- Primitives ---------------------------------------------------------------------------------------

function UI:Create(class, properties, parent)
	App.UIStage = "create " .. class
	local object = Instance.new(class)
	for key, value in pairs(properties) do
		App.UIStage = class .. "." .. key
		object[key] = value
	end
	App.UIStage = class .. ".Parent"
	object.Parent = parent
	return object
end

function UI:Corner(object, radius)
	return self:Create("UICorner", { CornerRadius = UDim.new(0, radius or 8) }, object)
end

function UI:Stroke(object, color)
	return self:Create("UIStroke", { Color = color or T.Line, Thickness = 1 }, object)
end

function UI:Pad(object, left, top, right, bottom)
	return self:Create("UIPadding", {
		PaddingLeft = UDim.new(0, left or 0),
		PaddingTop = UDim.new(0, top or 0),
		PaddingRight = UDim.new(0, right or left or 0),
		PaddingBottom = UDim.new(0, bottom or top or 0),
	}, object)
end

function UI:List(object, padding)
	return self:Create("UIListLayout", { SortOrder = Enum.SortOrder.LayoutOrder, Padding = UDim.new(0, padding or 0) }, object)
end

function UI:Label(parent, text, properties)
	local label = self:Create("TextLabel", {
		Text = text or "",
		FontFace = font(),
		TextSize = 15,
		TextColor3 = T.Text,
		TextXAlignment = Enum.TextXAlignment.Left,
		TextTruncate = Enum.TextTruncate.AtEnd,
		BackgroundTransparency = 1,
		Size = UDim2.new(1, 0, 0, 20),
	}, parent)
	for key, value in pairs(properties or {}) do
		label[key] = value
	end
	return label
end

function UI:Icon(parent, image, properties)
	local icon = self:Create("ImageLabel", {
		Image = image,
		BackgroundTransparency = 1,
		ScaleType = Enum.ScaleType.Fit,
		AnchorPoint = Vector2.new(0.5, 0.5),
		Size = UDim2.fromOffset(16, 16),
	}, parent)
	for key, value in pairs(properties or {}) do
		icon[key] = value
	end
	return icon
end

-- A rounded pill that grows with its text (version tag, mode tag).
function UI:Pill(parent, radius, properties)
	local pill = self:Label(parent, "", {
		FontFace = font("Bold"),
		TextSize = 12,
		TextColor3 = T.PillText,
		TextXAlignment = Enum.TextXAlignment.Center,
		TextTruncate = Enum.TextTruncate.None,
		BackgroundTransparency = 0,
		BackgroundColor3 = T.Pill,
		AutomaticSize = Enum.AutomaticSize.X,
		AnchorPoint = Vector2.new(1, 0.5),
		Size = UDim2.fromOffset(0, 20),
	})
	for key, value in pairs(properties or {}) do
		pill[key] = value
	end
	self:Corner(pill, radius)
	self:Pad(pill, radius, 0)
	return pill
end

function UI:Preferences()
	if type(App.Stats.ui) ~= "table" then
		App.Stats.ui = {}
	end
	if type(App.Stats.ui.sections) ~= "table" then
		App.Stats.ui.sections = {}
	end
	return App.Stats.ui
end

function UI:On(object, callback)
	App:Connect(object.Activated, function()
		local ok, message = pcall(callback)
		if not ok then
			App:Log("UI action failed: " .. tostring(message))
		end
	end)
end

function UI:Bind(update)
	table.insert(self.Controls, update)
end

function UI:Visible(object, condition)
	self:Bind(function()
		object.Visible = condition() == true
	end)
	return object
end

function UI:Get(key, group)
	return (group == "pl" and App.Config.pl or App.Config)[key]
end

function UI:Set(key, value, group, deferSave)
	if group ~= "pl" then
		return App:SetOption(key, value, deferSave)
	end
	if App.Config.pl[key] == value then
		return true
	end
	if key == "preset" then
		if not Logic.planterPreset(App.Config.pl, value) then
			return false
		end
	else
		App.Config.pl[key] = value
		if key:match("p$") or key:match("min$") or NectarFields[key] then
			App.Config.pl.preset = "Custom"
		end
	end
	if key == "glitterAfterPlant" or key == "glitterExisting" then
		App.NextPlanterCheck = 0
		App.Stats.lastRoutineCheck = 0 -- wake maintenance so the new choice is scanned promptly
	end
	if key == "planterWebhookStatus" and value == true then
		local interval = Logic.number(App.Config.pl.planterWebhookInterval, 5, 1, 10) * 60
		App.Stats.planterStatusWebhookAt = os.time() - interval
		App.Stats.planterStatusWebhookRetryAt = nil
	end
	if not deferSave then
		App:Save()
		App:RefreshControls()
	else
		App:QueueSave()
	end
	return true
end

function UI:Range(key, group, minimum, maximum)
	if group ~= "pl" and Ranges[key] then
		return Ranges[key][1], Ranges[key][2]
	end
	return minimum, maximum
end

-- Layout order inside a card is the order controls are added.
local orders = {} -- strong: weak Instance keys vanish while the frame still exists, which reset the order
local function nextOrder(parent)
	orders[parent] = (orders[parent] or 0) + 1
	return orders[parent]
end

-- Cards and rows -------------------------------------------------------------------------------

function UI:Card(page, title, color, line)
	local card = self:Create("Frame", {
		Name = "Card_" .. (title or "Panel"),
		BackgroundColor3 = color or T.Card,
		BorderSizePixel = 0,
		Size = UDim2.new(1, 0, 0, 0),
		AutomaticSize = Enum.AutomaticSize.Y,
		LayoutOrder = nextOrder(page),
	}, page)
	self:Corner(card, 10)
	self:Stroke(card, line)
	self:Pad(card, 12, 10)
	self:List(card, 6)
	if title then
		self:Heading(card, title)
	end
	return card
end

function UI:Heading(card, text)
	return self:Label(card, text, { Name = "Title", FontFace = font("Medium"), LayoutOrder = nextOrder(card) })
end

function UI:Text(card, text, color)
	return self:Label(card, text, {
		TextSize = 13,
		TextColor3 = color or T.Text,
		TextWrapped = true,
		TextTruncate = Enum.TextTruncate.None,
		Size = UDim2.new(1, 0, 0, 0),
		AutomaticSize = Enum.AutomaticSize.Y,
		LayoutOrder = nextOrder(card),
	})
end

function UI:Row(card, text, height)
	local row = self:Create("Frame", {
		Name = "Row_" .. (text or ""),
		BackgroundTransparency = 1,
		Size = UDim2.new(1, 0, 0, height or 24),
		LayoutOrder = nextOrder(card),
	}, card)
	if text then
		self:Label(row, text, { Name = "Label", TextColor3 = T.Muted, Size = UDim2.new(0.6, 0, 1, 0) })
	end
	return row
end

-- Controls ---------------------------------------------------------------------------------------

function UI:Switch(parent, get, set)
	local track = self:Create("TextButton", {
		Name = "Switch",
		Text = "",
		AutoButtonColor = false,
		AnchorPoint = Vector2.new(1, 0.5),
		Position = UDim2.new(1, 0, 0.5, 0),
		Size = UDim2.fromOffset(40, 20),
		BackgroundColor3 = T.Control,
		BorderSizePixel = 0,
	}, parent)
	self:Corner(track, 10)
	local knob = self:Create("Frame", {
		Name = "Knob",
		Position = UDim2.fromOffset(3, 3),
		Size = UDim2.fromOffset(14, 14),
		BackgroundColor3 = T.White,
		BorderSizePixel = 0,
	}, track)
	self:Corner(knob, 7)
	self:On(track, function()
		set(not get())
	end)
	self:Bind(function()
		local on = get() == true
		track.BackgroundColor3 = on and T.Green or T.Control
		knob.Position = UDim2.fromOffset(on and 23 or 3, 3)
	end)
	return track
end

function UI:Toggle(card, text, key, group)
	local row = self:Row(card, text)
	self:Switch(row, function()
		return self:Get(key, group)
	end, function(value)
		self:Set(key, value, group)
	end)
	return row
end

-- properties may include Radius (corner size); everything else is set on the TextButton.
function UI:Button(parent, text, style, callback, properties)
	local accent = style == "accent"
	properties = table.clone(properties or {})
	local radius = properties.Radius or 6
	properties.Radius = nil
	local button = self:Create("TextButton", {
		Name = "Button_" .. text,
		Text = text,
		FontFace = font("Medium"),
		TextSize = 14,
		TextColor3 = T.Text,
		AutoButtonColor = true,
		BackgroundColor3 = accent and T.Accent or T.Control,
		BorderSizePixel = 0,
		Size = UDim2.new(1, 0, 0, 28),
	}, parent)
	for key, value in pairs(properties) do
		button[key] = value
	end
	self:Corner(button, radius)
	if callback then
		self:On(button, callback)
	end
	return button
end

-- A full-width button inside a card.
function UI:WideButton(card, text, style, callback, properties)
	properties = table.clone(properties or {})
	properties.LayoutOrder = nextOrder(card)
	return self:Button(card, text, style, callback, properties)
end

-- Buttons side by side; each entry is { text, style, callback }.
function UI:Buttons(card, entries, height, textSize, radius)
	local row = self:Create("Frame", {
		Name = "Buttons",
		BackgroundTransparency = 1,
		Size = UDim2.new(1, 0, 0, height or 22),
		LayoutOrder = nextOrder(card),
	}, card)
	local count, buttons = #entries, {}
	for index, entry in ipairs(entries) do
		buttons[index] = self:Button(row, entry[1], entry[2], entry[3], {
			TextSize = textSize or 14,
			Position = UDim2.new((index - 1) / count, index == 1 and 0 or 3, 0, 0),
			Size = UDim2.new(1 / count, -3, 1, 0),
			Radius = radius,
		})
	end
	return row, buttons
end

-- "-  [value]  +" with a typeable value, used for server settings.
function UI:NumberBox(card, text, key)
	local minimum, maximum = self:Range(key)
	local row = self:Row(card, text)
	local box = self:Create("TextBox", {
		Name = "Value",
		Text = "",
		FontFace = font("Medium"),
		TextSize = 15,
		TextColor3 = T.Text,
		ClearTextOnFocus = false,
		BackgroundTransparency = 1,
		AnchorPoint = Vector2.new(1, 0.5),
		Position = UDim2.new(1, -26, 0.5, 0),
		Size = UDim2.fromOffset(30, 22),
	}, row)
	local function set(value)
		self:Set(key, math.clamp(value, minimum, maximum))
	end
	for _, entry in ipairs({ { "+", 0, 1 }, { "-", -58, -1 } }) do
		local step = entry[3]
		self:Button(row, entry[1], nil, function()
			set((tonumber(self:Get(key)) or minimum) + step)
		end, {
			FontFace = font("Bold"),
			TextSize = 16,
			AnchorPoint = Vector2.new(1, 0.5),
			Position = UDim2.new(1, entry[2], 0.5, 0),
			Size = UDim2.fromOffset(22, 22),
		})
	end
	App:Connect(box.FocusLost, function()
		set(Logic.number(box.Text, self:Get(key), minimum, maximum))
	end)
	self:Bind(function()
		if not box:IsFocused() then
			box.Text = tostring(self:Get(key))
		end
	end)
	return row
end

-- Small "-  value  +" stepper, used for bee level filters.
function UI:Stepper(card, text, key, minimum, maximum)
	minimum, maximum = self:Range(key, nil, minimum, maximum)
	local row = self:Row(card, text, 26)
	local holder = self:Create("Frame", {
		Name = "Stepper",
		AnchorPoint = Vector2.new(1, 0.5),
		Position = UDim2.new(1, 0, 0.5, 0),
		Size = UDim2.fromOffset(82, 22),
		BackgroundTransparency = 1,
	}, row)
	local function step(delta)
		local current = tonumber(self:Get(key)) or minimum
		self:Set(key, math.clamp(current + delta, minimum, maximum))
		self:UpdateControls()
	end
	for _, entry in ipairs({ { "-", 0, -1 }, { "+", 60, 1 } }) do
		local delta = entry[3]
		self:Button(holder, entry[1], nil, function()
			step(delta)
		end, {
			BackgroundColor3 = T.Selected,
			Position = UDim2.fromOffset(entry[2], 0),
			Size = UDim2.fromOffset(22, 22),
			Radius = 5,
		})
	end
	local value = self:Label(holder, "", {
		Name = "Value",
		TextSize = 13,
		TextXAlignment = Enum.TextXAlignment.Center,
		Position = UDim2.fromOffset(22, 0),
		Size = UDim2.fromOffset(38, 22),
	})
	self:Bind(function()
		value.Text = tostring(self:Get(key))
	end)
	return row
end

-- The whole row is the track; the fill grows behind the label and value.
function UI:Slider(card, text, key, group, minimum, maximum, step, suffix)
	minimum, maximum = self:Range(key, group, minimum, maximum)
	step, suffix = step or 1, suffix or ""
	local track = self:Create("Frame", {
		Name = "Slider_" .. key,
		ClipsDescendants = true,
		BackgroundColor3 = T.Control,
		BorderSizePixel = 0,
		Size = UDim2.new(1, 0, 0, 24),
		LayoutOrder = nextOrder(card),
	}, card)
	self:Corner(track, 6)
	local fill = self:Create("Frame", { Name = "Fill", BackgroundColor3 = T.Accent, BorderSizePixel = 0 }, track)
	self:Corner(fill, 6)
	self:Label(track, text, {
		FontFace = font("Medium"),
		TextSize = 14,
		ZIndex = 2,
		Position = UDim2.fromOffset(8, 0),
		Size = UDim2.new(1, -64, 1, 0),
	})
	local value = self:Label(track, "", {
		FontFace = font("Bold"),
		TextSize = 14,
		ZIndex = 2,
		TextXAlignment = Enum.TextXAlignment.Right,
		AnchorPoint = Vector2.new(1, 0),
		Position = UDim2.new(1, -8, 0, 0),
		Size = UDim2.new(0, 56, 1, 0),
	})
	local hit = self:Create("TextButton", {
		Name = "Hit",
		Text = "",
		BackgroundTransparency = 1,
		ZIndex = 3,
		Size = UDim2.fromScale(1, 1),
	}, track)
	local function drag(input)
		local ratio = math.clamp((input.Position.X - track.AbsolutePosition.X) / math.max(1, track.AbsoluteSize.X), 0, 1)
		local raw = minimum + math.floor(ratio * (maximum - minimum) / step + 0.5) * step
		self:Set(key, math.clamp(math.floor(raw * 100 + 0.5) / 100, minimum, maximum), group, true)
		self:UpdateControls()
	end
	App:Connect(hit.InputBegan, function(input)
		if isPress(input) then
			self.SliderDrag = { input = input, update = drag }
			drag(input)
		end
	end)
	self:Bind(function()
		local current = tonumber(self:Get(key, group)) or minimum
		fill.Size = UDim2.new(math.clamp((current - minimum) / math.max(1e-6, maximum - minimum), 0, 1), 0, 1, 0)
		value.Text = tostring(current) .. suffix
	end)
	return track
end

-- Priority slider with a compact star button at its right edge. The filled star is an
-- independent absolute-priority override for this exact target, not a second numeric rank.
function UI:PrioritySlider(card, text, key, starKey, minimum, maximum, step, suffix)
	local row = self:Create("Frame", {
		Name = "PriorityRow_" .. key,
		BackgroundTransparency = 1,
		Size = UDim2.new(1, 0, 0, 24),
		LayoutOrder = nextOrder(card),
	}, card)
	local sliderHost = self:Create("Frame", {
		Name = "SliderHost",
		BackgroundTransparency = 1,
		Position = UDim2.fromOffset(0, 0),
		Size = UDim2.new(1, -32, 1, 0),
	}, row)
	self:Slider(sliderHost, text, key, "", minimum, maximum, step, suffix)
	local star = self:Button(row, "☆", nil, function()
		self:Set(starKey, self:Get(starKey) ~= true)
	end, {
		Name = "Star_" .. starKey,
		AnchorPoint = Vector2.new(1, 0.5),
		Position = UDim2.new(1, 0, 0.5, 0),
		Size = UDim2.fromOffset(26, 22),
		BackgroundColor3 = T.Control,
		TextColor3 = T.Muted,
		TextSize = 18,
		Radius = 5,
	})
	self:Bind(function()
		local selected = self:Get(starKey) == true
		star.Text = selected and "★" or "☆"
		star.TextColor3 = selected and Color3.fromRGB(255, 198, 72) or T.Muted
		star.BackgroundColor3 = selected and T.Selected or T.Control
	end)
	return row
end

function UI:StarToggle(card, text, key)
	local row = self:Row(card, text, 24)
	local star = self:Button(row, "☆", nil, function()
		self:Set(key, self:Get(key) ~= true)
	end, {
		Name = "Star_" .. key,
		AnchorPoint = Vector2.new(1, 0.5),
		Position = UDim2.new(1, 0, 0.5, 0),
		Size = UDim2.fromOffset(26, 22),
		BackgroundColor3 = T.Control,
		TextColor3 = T.Muted,
		TextSize = 18,
		Radius = 5,
	})
	self:Bind(function()
		local selected = self:Get(key) == true
		star.Text = selected and "★" or "☆"
		star.TextColor3 = selected and Color3.fromRGB(255, 198, 72) or T.Muted
		star.BackgroundColor3 = selected and T.Selected or T.Control
	end)
	return row
end

-- Full-width header button with an arrow; the option list opens directly below it inside the card,
-- so it pushes content down instead of being clipped by the scrolling page.
function UI:Expander(card, height)
	local header = self:Create("TextButton", {
		Name = "Header",
		Text = "",
		FontFace = font("Bold"),
		TextSize = 14,
		TextColor3 = T.Text,
		TextXAlignment = Enum.TextXAlignment.Left,
		TextTruncate = Enum.TextTruncate.AtEnd,
		AutoButtonColor = false,
		BackgroundColor3 = T.Control,
		BorderSizePixel = 0,
		Size = UDim2.new(1, 0, 0, height or 24),
		LayoutOrder = nextOrder(card),
	}, card)
	self:Corner(header, 6)
	local arrow = self:Icon(header, self.Icons.arrow, {
		ImageColor3 = T.Muted,
		AnchorPoint = Vector2.new(1, 0.5),
		Position = UDim2.new(1, -6, 0.5, 0),
		Size = UDim2.fromOffset(15, 15),
		Rotation = -90,
	})
	return header, arrow
end

function UI:CloseDropdown()
	if self.OpenDropdown then
		self.OpenDropdown.Visible = false
		self.OpenDropdown = nil
		self:UpdateControls()
	end
end

-- multi: items toggle on and off. allText: summarise as All/None instead of n/total.
function UI:Dropdown(card, title, items, get, set, multi, allText)
	local header, arrow = self:Expander(card)
	local list = self:Create("ScrollingFrame", {
		Name = "Options_" .. title,
		Visible = false,
		BackgroundColor3 = T.Control,
		BorderSizePixel = 0,
		Size = UDim2.new(1, 0, 0, math.min(160, #items * 20 + 4)),
		CanvasSize = UDim2.new(),
		AutomaticCanvasSize = Enum.AutomaticSize.Y,
		ElasticBehavior = Enum.ElasticBehavior.Never,
		ScrollBarThickness = 4,
		ScrollBarImageColor3 = T.Muted,
		LayoutOrder = nextOrder(card),
	}, card)
	self:Corner(list, 6)
	self:Pad(list, 2, 2)
	self:List(list, 0)
	local options = {}
	for index, item in ipairs(items) do
		local option = self:Create("TextButton", {
			Name = "Option",
			Text = "",
			FontFace = font("Bold"),
			TextSize = 15,
			TextColor3 = T.Option,
			TextXAlignment = Enum.TextXAlignment.Left,
			TextTruncate = Enum.TextTruncate.AtEnd,
			AutoButtonColor = false,
			BackgroundTransparency = 1,
			BorderSizePixel = 0,
			Size = UDim2.new(1, 0, 0, 20),
			LayoutOrder = index,
		}, list)
		options[index] = option
		self:On(option, function()
			if multi then
				set(item, not get(item))
			else
				set(item)
				self:CloseDropdown()
			end
			App:Save()
			App:RefreshControls()
		end)
	end
	self:On(header, function()
		local wasOpen = self.OpenDropdown == list
		self:CloseDropdown()
		if not wasOpen then
			list.Visible = true
			self.OpenDropdown = list
			self:UpdateControls()
		end
	end)
	self:Bind(function()
		arrow.Rotation = list.Visible and 0 or -90
		if not multi then
			header.Text = "   " .. title .. ": " .. tostring(get())
			for index, item in ipairs(items) do
				options[index].Text = "   " .. item
			end
			return
		end
		local selected = 0
		for index, item in ipairs(items) do
			local on = get(item) == true
			selected += on and 1 or 0
			options[index].Text = "   " .. (on and "✓  " or "   ") .. item
		end
		local summary = selected .. "/" .. #items
		if allText then
			summary = selected == #items and "All" or selected == 0 and "None" or summary
		end
		header.Text = "   " .. title .. ": " .. summary
	end)
	return header, list
end

-- A header that shows or hides the controls below it; open state is remembered per key.
function UI:Collapsible(card, title, key)
	local header, arrow = self:Expander(card, 26)
	local body = self:Create("Frame", {
		Name = "Body_" .. key,
		BackgroundTransparency = 1,
		Size = UDim2.new(1, 0, 0, 0),
		AutomaticSize = Enum.AutomaticSize.Y,
		LayoutOrder = nextOrder(card),
	}, card)
	self:List(body, 6)
	local function sections()
		return self:Preferences().sections
	end
	self:On(header, function()
		sections()[key] = not sections()[key]
		App:Save()
		self:UpdateControls()
	end)
	self:Bind(function()
		local open = sections()[key] == true
		body.Visible = open
		arrow.Rotation = open and 0 or -90
		header.Text = "   " .. (type(title) == "function" and title() or title)
	end)
	return body
end

function UI:Input(card, placeholder, properties, get, commit)
	local box = self:Create("TextBox", {
		Name = "Input",
		Text = "",
		PlaceholderText = placeholder,
		ClearTextOnFocus = false,
		FontFace = font(),
		TextSize = 14,
		TextColor3 = T.Text,
		PlaceholderColor3 = T.Muted,
		TextXAlignment = Enum.TextXAlignment.Left,
		TextTruncate = Enum.TextTruncate.AtEnd,
		BackgroundColor3 = T.Control,
		BorderSizePixel = 0,
		Size = UDim2.new(1, 0, 0, 28),
		LayoutOrder = nextOrder(card),
	}, card)
	local multiline = properties and properties.Size and properties.Size.Y.Offset > 40
	if multiline then
		box.TextSize, box.TextWrapped, box.TextTruncate = 12, true, Enum.TextTruncate.None
		box.TextYAlignment = Enum.TextYAlignment.Top
	end
	for key, value in pairs(properties or {}) do
		box[key] = value
	end
	self:Corner(box, box.Size.Y.Offset > 30 and 7 or 6)
	self:Pad(box, 8, multiline and 8 or 0)
	if commit then
		App:Connect(box.FocusLost, function(enter)
			local ok, message = pcall(commit, box.Text, enter)
			if not ok then
				App:Log("UI action failed: " .. tostring(message))
			end
		end)
	end
	if get then
		self:Bind(function()
			if not box:IsFocused() then
				box.Text = get()
			end
		end)
	end
	return box
end

-- Label on the left, live value on the right.
function UI:Value(card, text, get)
	local row = self:Row(card, text)
	local value = self:Label(row, "", {
		Name = "Value",
		FontFace = font("Medium"),
		TextXAlignment = Enum.TextXAlignment.Right,
		Position = UDim2.fromScale(0.6, 0),
		Size = UDim2.new(0.4, 0, 1, 0),
	})
	self:Bind(function()
		value.Text = tostring(get())
	end)
	return row
end

function UI:Feedback(text, ok)
	if self.FeedbackLabel then
		self.FeedbackLabel.Text = text or ""
		self.FeedbackLabel.TextColor3 = ok == false and T.Red or (ok and T.Green or T.Muted)
	end
end

-- Window -------------------------------------------------------------------------------------------

function UI:SidebarGroup(text)
	local label = self:Label(self.TabList, text, {
		Name = "Group_" .. text,
		FontFace = font("Bold"),
		TextSize = 12,
		TextColor3 = T.Faint,
		Size = UDim2.new(1, 0, 0, 16),
		LayoutOrder = nextOrder(self.TabList),
	})
	self:Pad(label, 10, 0, 0, 0)
end

function UI:Page(key, title, group)
	if group then
		self:SidebarGroup(group)
	end
	local page = self:Create("Frame", {
		Name = "Page_" .. key,
		Visible = false,
		BackgroundTransparency = 1,
		Size = UDim2.new(1, 0, 0, 0),
		AutomaticSize = Enum.AutomaticSize.Y,
	}, self.Scroll)
	self:List(page, 8)
	local button = self:Create("TextButton", {
		Name = "Tab_" .. key,
		Text = "",
		AutoButtonColor = false,
		BackgroundColor3 = T.Sidebar,
		BorderSizePixel = 0,
		Size = UDim2.new(1, 0, 0, 32),
		LayoutOrder = nextOrder(self.TabList),
	}, self.TabList)
	self:Corner(button)
	local icon = self:Icon(button, self.Icons[key], { Position = UDim2.new(0, 18, 0.5, 0), ImageColor3 = T.Muted })
	local label = self:Label(button, title, {
		FontFace = font("Medium"),
		TextColor3 = T.Muted,
		Position = UDim2.fromOffset(36, 0),
		Size = UDim2.new(1, -40, 1, 0),
	})
	local marker = self:Create("Frame", {
		Name = "Marker",
		Visible = false,
		AnchorPoint = Vector2.new(0, 0.5),
		Position = UDim2.new(0, -8, 0.5, 0),
		Size = UDim2.fromOffset(3, 16),
		BackgroundColor3 = T.Green,
		BorderSizePixel = 0,
	}, button)
	self:Corner(marker, 2)
	table.insert(self.Tabs, { key = key, title = title, page = page, button = button, icon = icon, label = label, marker = marker })
	self:On(button, function()
		self:Select(key)
	end)
	return page
end

function UI:Select(key)
	self:CloseDropdown()
	self.ActiveTab = key
	for _, tab in ipairs(self.Tabs) do
		local active = tab.key == key
		local color = active and T.Text or T.Muted
		tab.page.Visible = active
		tab.button.BackgroundColor3 = active and T.Selected or T.Sidebar
		tab.label.TextColor3 = color
		tab.icon.ImageColor3 = color
		tab.marker.Visible = active
		if active then
			self.TitleLabel.Text = tab.title
		end
	end
	self.Scroll.CanvasPosition = Vector2.zero
	self:Update()
end

function UI:BuildSidebar()
	local sidebar = self:Create("Frame", {
		Name = "Sidebar",
		BackgroundColor3 = T.Sidebar,
		BorderSizePixel = 0,
		ZIndex = 2,
		Size = UDim2.new(0, self.SidebarWidth, 1, 0),
	}, self.Window)
	self.Sidebar = sidebar
	self:Corner(sidebar, 14)
	-- Square off the right edge so only the window's outer corners are rounded.
	self:Create("Frame", {
		Name = "Edge",
		BackgroundColor3 = T.Sidebar,
		BorderSizePixel = 0,
		Position = UDim2.new(1, -14, 0, 0),
		Size = UDim2.new(0, 14, 1, 0),
	}, sidebar)
	self:Create("Frame", {
		Name = "Divider",
		BackgroundColor3 = T.Line,
		BorderSizePixel = 0,
		Position = UDim2.new(1, -1, 0, 0),
		Size = UDim2.new(0, 1, 1, 0),
	}, sidebar)
	local badge = self:Create("Frame", {
		Name = "Badge",
		BackgroundColor3 = T.White,
		Position = UDim2.fromOffset(13, 13),
		Size = UDim2.fromOffset(26, 26),
	}, sidebar)
	self:Corner(badge)
	self.BadgeGradient = self:Create("UIGradient", {
		Rotation = 45,
		Color = ColorSequence.new(Color3.fromRGB(128, 145, 255), Color3.fromRGB(92, 64, 240)),
	}, badge)
	self.Brand = self:Icon(badge, "", { AnchorPoint = Vector2.zero, Size = UDim2.fromScale(1, 1) })
	self:Label(sidebar, "BubbleHop", { FontFace = font("Bold"), Position = UDim2.fromOffset(47, 11), Size = UDim2.new(1, -52, 0, 16) })
	self:Label(sidebar, "Forever Free", {
		TextSize = 13,
		TextColor3 = T.Faint,
		Position = UDim2.fromOffset(47, 27),
		Size = UDim2.new(1, -52, 0, 14),
	})
	-- Tabs stack with 4px gaps from y=56 and scroll on short windows.
	self.TabList = self:Create("ScrollingFrame", {
		Name = "Tabs",
		Active = true,
		BackgroundTransparency = 1,
		BorderSizePixel = 0,
		Position = UDim2.fromOffset(0, 56),
		Size = UDim2.new(1, 0, 1, -56 - 8),
		CanvasSize = UDim2.new(),
		AutomaticCanvasSize = Enum.AutomaticSize.Y,
		ScrollBarThickness = 3,
		ScrollBarImageColor3 = T.Control,
		ScrollingDirection = Enum.ScrollingDirection.Y,
	}, sidebar)
	self:Pad(self.TabList, 8, 0)
	self:List(self.TabList, 4)
end

function UI:BuildHeader()
	local header = self:Create("Frame", {
		Name = "Header",
		Active = true,
		BackgroundTransparency = 1,
		Position = UDim2.fromOffset(self.SidebarWidth, 0),
		Size = UDim2.new(1, -self.SidebarWidth, 0, self.HeaderHeight),
	}, self.Window)
	self.Header = header
	self.TitleLabel = self:Label(header, "", {
		FontFace = font("Bold"),
		TextSize = 18,
		AnchorPoint = Vector2.new(0, 0.5),
		Position = UDim2.new(0, 16, 0.5, 0),
		Size = UDim2.new(1, -270, 0, 20),
	})
	self:Button(header, "Reset size", nil, function()
		self:ResetWindowSize()
	end, {
		Name = "ResetWindowSize",
		AnchorPoint = Vector2.new(1, 0.5),
		Position = UDim2.new(1, -162, 0.5, 0),
		Size = UDim2.fromOffset(82, 28),
		TextSize = 12,
	})
	self:Pill(header, 7, { Text = App.Version, Position = UDim2.new(1, -100, 0.5, 0) })
	self.HeaderImage = self:Icon(header, "", {
		AnchorPoint = Vector2.new(1, 0.5),
		Position = UDim2.new(1, -64, 0.5, 0),
		Size = UDim2.fromOffset(28, 28),
	})
	local function iconButton(image, x, callback)
		local button = self:Create("TextButton", {
			Text = "",
			BackgroundTransparency = 1,
			AnchorPoint = Vector2.new(1, 0.5),
			Position = UDim2.new(1, x, 0.5, 0),
			Size = UDim2.fromOffset(24, 24),
		}, header)
		self:Icon(button, image, { Position = UDim2.fromScale(0.5, 0.5), ScaleType = Enum.ScaleType.Stretch, ImageColor3 = T.Muted })
		self:On(button, callback)
	end
	iconButton(self.Icons.minimize, -30, function()
		self:Show(false)
	end)
	iconButton(self.Icons.close, -4, function()
		App:Unload("window closed")
	end)
end

function UI:BuildWindow()
	self.Window = self:Create("Frame", {
		Name = "BubbleHopWindow",
		Active = true,
		BackgroundColor3 = T.Window,
		BorderSizePixel = 0,
		Size = UDim2.fromOffset(self.Width, 560 + self.HeaderHeight + self.FooterHeight),
	}, self.Gui)
	self:Corner(self.Window, 14)
	self:Stroke(self.Window)
	self.WindowScale = self:Create("UIScale", { Scale = 0.85 }, self.Window)
	self:BuildSidebar()
	self:BuildHeader()
	self.Scroll = self:Create("ScrollingFrame", {
		Name = "Content",
		BackgroundTransparency = 1,
		BorderSizePixel = 0,
		Position = UDim2.fromOffset(self.SidebarWidth, self.HeaderHeight),
		Size = UDim2.new(1, -self.SidebarWidth, 1, -self.HeaderHeight - self.FooterHeight),
		CanvasSize = UDim2.new(),
		AutomaticCanvasSize = Enum.AutomaticSize.Y,
		ElasticBehavior = Enum.ElasticBehavior.Never,
		ScrollBarThickness = 5,
		ScrollBarImageColor3 = T.Control,
	}, self.Window)
	self:Pad(self.Scroll, 14, 0, 14, 8)
	self:List(self.Scroll, 8)
	-- Drag to resize: sideways scales the whole window, up and down changes its height, and the
	-- top-left corner stays put.
	self.CornerGrip = self:Create("TextButton", {
		Name = "CornerGrip",
		Text = "◢",
		FontFace = font("Bold"),
		TextSize = 14,
		TextColor3 = T.Muted,
		AutoButtonColor = false,
		BackgroundTransparency = 1,
		ZIndex = 5,
		AnchorPoint = Vector2.new(1, 1),
		Position = UDim2.new(1, -2, 1, -2),
		Size = UDim2.fromOffset(22, 22),
	}, self.Window)
	self.ResizeHandle = self:Create("TextButton", {
		Name = "Resize",
		Text = "· · ·",
		FontFace = font("Bold"),
		TextSize = 14,
		TextColor3 = T.Muted,
		AutoButtonColor = false,
		BackgroundTransparency = 1,
		AnchorPoint = Vector2.new(0, 1),
		Position = UDim2.new(0, self.SidebarWidth, 1, 0),
		Size = UDim2.new(1, -self.SidebarWidth, 0, self.FooterHeight),
	}, self.Window)
end

-- Pages --------------------------------------------------------------------------------------------

local FIELDS = {
	"Sunflower Field", "Dandelion Field", "Mushroom Field", "Blue Flower Field", "Clover Field", "Spider Field",
	"Strawberry Field", "Bamboo Field", "Pineapple Patch", "Stump Field", "Cactus Field", "Pumpkin Patch",
	"Pine Tree Forest", "Rose Field", "Mountain Top Field", "Pepper Patch", "Coconut Field", "Ant Field",
	"Blue Brick Field", "Hub Field", "Mixed Brick Field", "Red Brick Field", "White Brick Field",
}
local PLANTERS = {
	"Paper Planter", "Ticket Planter", "Sticker Planter", "Festive Planter", "Plastic Planter", "Candy Planter",
	"Red Clay Planter", "Blue Clay Planter", "Tacky Planter", "Pesticide Planter", "Petal Planter",
	"Heat-Treated Planter", "Hydroponic Planter", "The Planter Of Plenty",
}

function UI:LootItems()
	local items = {}
	for name in pairs(Logic.SproutLoot) do
		items[#items + 1] = name
	end
	table.sort(items)
	return items
end

-- Multi-select dropdown backed by a set table in App.Config (name -> true).
function UI:SetDropdown(card, title, configKey, items, allText)
	return self:Dropdown(card, title, items, function(name)
		return App.Config[configKey][name] == true
	end, function(name, enabled)
		App.Config[configKey][name] = enabled and true or nil
	end, true, allText)
end

function UI:BuildStatusCard(page)
	local card = self:Card(page, nil, T.StatusCard, T.StatusLine)
	local function dot(parent)
		local frame = self:Create("Frame", {
			Size = UDim2.fromOffset(8, 8),
			Position = UDim2.new(0, 0, 0.5, -4),
			BackgroundColor3 = T.Control,
			BorderSizePixel = 0,
		}, parent)
		self:Corner(frame, 4)
		return frame
	end
	local stateRow = self:Row(card, nil, 20)
	local stateDot = dot(stateRow)
	local state = self:Label(stateRow, "", { FontFace = font("Bold"), Position = UDim2.fromOffset(16, 0), Size = UDim2.new(1, -90, 1, 0) })
	local mode = self:Pill(stateRow, 9, { BackgroundColor3 = T.ModePill, Position = UDim2.new(1, 0, 0.5, 0), Size = UDim2.fromOffset(0, 18) })
	local statusRow = self:Row(card, nil, 18)
	dot(statusRow)
	App.StatusLabel = self:Label(statusRow, "", {
		TextSize = 14,
		TextColor3 = T.Muted,
		Position = UDim2.fromOffset(16, 0),
		Size = UDim2.new(1, -16, 1, 0),
	})
	local _, buttons = self:Buttons(card, {
		{ "Start", "accent", function()
			if App.Running then
				App:Stop("Stop button")
			else
				App:Start()
			end
		end },
		{ "Hop server", nil, function()
			if App.Running then
				task.spawn(function()
					App:Hop(App.Generation, nil, true)
				end)
			end
		end },
	}, 30, 14, 9)
	local start, hop = buttons[1], buttons[2]
	App.StartButton = start
	for _, button in ipairs(buttons) do
		button.FontFace = font("Bold")
		self:Pad(button, 18, 0, 0, 0)
	end
	start.TextColor3 = T.White
	hop.BackgroundColor3, hop.TextColor3 = T.Hop, T.HopText
	-- Icons sit just left of the centered text.
	local startIcon = self:Icon(start, self.Icons.play, { AnchorPoint = Vector2.new(1, 0.5), Position = UDim2.new(0.5, -18, 0.5, 0), Size = UDim2.fromOffset(14, 14), ZIndex = 2 })
	local hopIcon = self:Icon(hop, self.Icons.hop, { AnchorPoint = Vector2.new(1, 0.5), Position = UDim2.new(0.5, -33, 0.5, 0), Size = UDim2.fromOffset(14, 14), ZIndex = 2, ImageColor3 = T.HopText })
	self:Bind(function()
		local running = App.Running
		stateDot.BackgroundColor3 = running and T.Green or T.Control
		state.Text = running and "Running" or "Stopped"
		mode.Text = App:ModeLabel():upper()
		App.StatusLabel.Text = App.Status
		start.Text = running and "Stop" or "Start"
		start.BackgroundColor3 = running and T.Stop or T.Accent
		startIcon.Image = running and self.Icons.stop or self.Icons.play
		hop.TextTransparency = running and 0 or 0.5
		hopIcon.ImageTransparency = running and 0 or 0.5
	end)
end

function UI:BuildSummary(card)
	local grid = self:Create("Frame", {
		Name = "InfoBoxes",
		BackgroundTransparency = 1,
		Size = UDim2.new(1, 0, 0, 52),
		LayoutOrder = nextOrder(card),
	}, card)
	self:Create("UIGridLayout", {
		CellSize = UDim2.new(0.25, -6, 0, 52),
		CellPadding = UDim2.fromOffset(8, 0),
		SortOrder = Enum.SortOrder.LayoutOrder,
	}, grid)
	for index, item in ipairs({
		{ "sprouts", "Sprouts" },
		{ "windyFound", "Windy Bees" },
		{ "kills", "Vicious Bees" },
		{ "mondo", "Mondo Chicks" },
	}) do
		local tile = self:Create("Frame", { Name = item[1], LayoutOrder = index, BackgroundColor3 = T.Tile, BorderSizePixel = 0 }, grid)
		self:Corner(tile, 5)
		self:Stroke(tile)
		local value = self:Label(tile, "0", {
			FontFace = font("Bold"),
			TextSize = 18,
			Position = UDim2.fromOffset(9, 6),
			Size = UDim2.new(1, -14, 0, 20),
		})
		self:Label(tile, item[2], {
			TextSize = 12,
			TextColor3 = T.Muted,
			Position = UDim2.fromOffset(9, 27),
			Size = UDim2.new(1, -14, 0, 14),
		})
		self:Bind(function()
			value.Text = tostring(App.Stats.s[item[1]] or 0)
		end)
	end
	local time = self:Value(card, "Session time", function()
		local elapsed = math.max(0, os.time() - (App.Stats.s.start or os.time()))
		return ("%02d:%02d:%02d"):format(elapsed // 3600, elapsed % 3600 // 60, elapsed % 60)
	end)
	time.Size = UDim2.new(1, 0, 0, 24)
	time.Value.FontFace = font()
	local rate = self:Value(card, "Vicious Stingers / hour", function()
		return ("%.1f"):format(App:SessionStingersPerHour())
	end)
	rate.Size = UDim2.new(1, 0, 0, 24)
	rate.Value.FontFace = font("Bold")
	self:Text(card, "Reset clears current-session counters and the hourly-rate baseline. Lifetime totals and settings stay unchanged.", T.Muted)
	self:WideButton(card, "Reset session stats", nil, function()
		if App:ResetSessionStats() then
			self:Feedback("Session stats cleared. Fresh Stingers/hour started.", true)
		end
	end, { Name = "ResetSessionStats", TextSize = 13, Size = UDim2.new(1, 0, 0, 32) })
end

-- Optional live monitor windows. They are read-only and use App.Logs / Backend room state directly.
function UI:BuildMonitorPanel(kind, title, offsetY)
	local panel = self:Create("Frame", {
		Name = "BubbleHop" .. (kind == "log" and "LogWindow" or "QueueWindow"),
		Active = true,
		Visible = false,
		AnchorPoint = Vector2.new(1, 1),
		Position = UDim2.new(1, -12, 1, -12),
		Size = UDim2.fromOffset(322, 206),
		BackgroundColor3 = T.Window,
		BorderSizePixel = 0,
		ZIndex = 20,
	}, self.Gui)
	self:Corner(panel, 10)
	self:Stroke(panel, T.Accent)
	local scale = self:Create("UIScale", { Scale = 1 }, panel)
	local header = self:Create("Frame", {
		Name = "Header",
		BackgroundColor3 = T.Sidebar,
		BorderSizePixel = 0,
		Size = UDim2.new(1, 0, 0, 34),
		ZIndex = 21,
	}, panel)
	self:Corner(header, 9)
	local heading = self:Label(header, title, {
		FontFace = font("Bold"),
		TextSize = 13,
		Position = UDim2.fromOffset(10, 0),
		Size = UDim2.new(1, -48, 1, 0),
		ZIndex = 22,
	})
	local close = self:Create("TextButton", {
		Name = "Close",
		Text = "×",
		FontFace = font("Bold"),
		TextSize = 20,
		TextColor3 = T.Muted,
		BackgroundColor3 = T.Control,
		BorderSizePixel = 0,
		AnchorPoint = Vector2.new(1, 0.5),
		Position = UDim2.new(1, -6, 0.5, 0),
		Size = UDim2.fromOffset(25, 25),
		ZIndex = 22,
	}, header)
	self:Corner(close, 6)
	local scroll = self:Create("ScrollingFrame", {
		Name = "ContentScroll",
		Active = true,
		BackgroundColor3 = T.Tile,
		BorderSizePixel = 0,
		Position = UDim2.fromOffset(8, 41),
		Size = UDim2.new(1, -16, 1, -49),
		CanvasSize = UDim2.new(0, 0, 0, 0),
		AutomaticCanvasSize = Enum.AutomaticSize.Y,
		ScrollingDirection = Enum.ScrollingDirection.Y,
		ScrollBarThickness = 4,
		ScrollBarImageColor3 = T.Control,
		ElasticBehavior = Enum.ElasticBehavior.Never,
		ZIndex = 21,
	}, panel)
	self:Corner(scroll, 6)
	local text = self:Label(scroll, "Waiting for data...", {
		Name = "Content",
		FontFace = font(),
		TextSize = 11,
		TextColor3 = T.Text,
		TextWrapped = true,
		TextTruncate = Enum.TextTruncate.None,
		TextYAlignment = Enum.TextYAlignment.Top,
		Position = UDim2.fromOffset(8, 7),
		Size = UDim2.new(1, -16, 0, 0),
		AutomaticSize = Enum.AutomaticSize.Y,
		ZIndex = 22,
	})
	self.MonitorWindows = self.MonitorWindows or {}
	self.MonitorWindows[kind] = { Frame = panel, Scale = scale, Scroll = scroll, Text = text, OffsetY = offsetY or 0 }
	self:On(close, function()
		panel.Visible = false
		local key = kind == "log" and "monitorLogOpen" or "monitorQueueOpen"
		App:SetOption(key, false)
		self:RefreshMonitorButtonLabels()
		self:LayoutMonitorWindows()
	end)
	return panel
end

function UI:LayoutMonitorWindows()
	if not self.MonitorWindows then
		return
	end
	local viewport = self:Viewport()
	local width, height, gap, margin = 322, 206, 8, 12
	local count = (self.MonitorWindows.log and self.MonitorWindows.log.Frame.Visible and 1 or 0)
		+ (self.MonitorWindows.queue and self.MonitorWindows.queue.Frame.Visible and 1 or 0)
	local scale = math.min(1, math.max(0.55, (viewport.X - 2 * margin) / width))
	if count > 0 then
		scale = math.min(scale, math.max(0.55, (viewport.Y - 2 * margin - gap * (count - 1)) / (height * count)))
	end
	local visibleIndex = 0
	for _, kind in ipairs({ "queue", "log" }) do
		local item = self.MonitorWindows[kind]
		if item then
			item.Scale.Scale = scale
			if item.Frame.Visible then
				local y = margin + visibleIndex * (height * scale + gap)
				item.Frame.Position = UDim2.new(1, -margin, 1, -y)
				visibleIndex += 1
			end
		end
	end
end

function UI:RefreshMonitorButtonLabels()
	if self.MonitorLogButton and self.MonitorWindows and self.MonitorWindows.log then
		self.MonitorLogButton.Text = self.MonitorWindows.log.Frame.Visible and "Close live log window" or "Open live log window"
	end
	if self.MonitorQueueButton and self.MonitorWindows and self.MonitorWindows.queue then
		self.MonitorQueueButton.Text = self.MonitorWindows.queue.Frame.Visible and "Close target queue" or "Open target queue"
	end
end

function UI:ToggleMonitorWindow(kind)
	local item = self.MonitorWindows and self.MonitorWindows[kind]
	if not item then
		return
	end
	local visible = not item.Frame.Visible
	local key = kind == "log" and "monitorLogOpen" or "monitorQueueOpen"
	if not App:SetOption(key, visible) then
		return
	end
	item.Frame.Visible = visible
	self:LayoutMonitorWindows()
	self:RefreshMonitorButtonLabels()
	if item.Frame.Visible then
		if kind == "log" then
			self:RefreshLogMonitor()
		else
			self:RefreshQueueMonitor()
		end
	end
end

function UI:RefreshLogMonitor()
	local item = self.MonitorWindows and self.MonitorWindows.log
	if not item or not item.Frame.Visible then
		return
	end
	local source = App.Logs or {}
	local lines = {}
	for index = 1, math.min(60, #source) do
		lines[#lines + 1] = tostring(source[index]):sub(1, 260)
	end
	local wasAtTop = item.Scroll.CanvasPosition.Y <= 8
	item.Text.Text = #lines > 0 and table.concat(lines, "\n") or "No log entries yet."
	if wasAtTop then
		item.Scroll.CanvasPosition = Vector2.zero
	end
end

function UI:RefreshQueueMonitor()
	local item = self.MonitorWindows and self.MonitorWindows.queue
	if not item or not item.Frame.Visible then
		return
	end
	local lines = {}
	lines[#lines + 1] = "STATUS  " .. tostring(App.Status or "Unknown")
	local current = App.ActiveTarget
	if current then
		local name = current.kind == "vic" and ((current.gifted and "Gifted " or "") .. "Vicious L" .. tostring(current.level or "?"))
			or current.kind == "spr" and ((current.rarity or "") .. " Sprout")
			or current.kind == "wnd" and "Windy Bee"
			or current.kind == "mon" and "Mondo Chick" or "Active target"
		lines[#lines + 1] = "CURRENT  " .. name .. (current.field and current.field.Name and (" · " .. current.field.Name) or "")
	elseif App.ArrivalLock then
		lines[#lines + 1] = "CURRENT  Validated Vicious target"
	elseif App.Take then
		lines[#lines + 1] = "CURRENT  Checking reported " .. (({ vic = "Vicious Bee", spr = "sprout", wnd = "Windy Bee", mon = "Mondo Chick" })[App.Take.kind] or "target")
	else
		lines[#lines + 1] = "CURRENT  No committed target"
	end
	local snapshot = Backend:QueueSnapshot()
	lines[#lines + 1] = ""
	lines[#lines + 1] = ("PENDING REPORTS  %d  ·  expiry %ds"):format(#snapshot, App:ReportTTL())
	if #snapshot == 0 then
		lines[#lines + 1] = "No eligible reports in the current room."
	else
		for index = 1, math.min(30, #snapshot) do
			local entry, event = snapshot[index], snapshot[index].event
			local label
			if event.kind == "vic" then
				label = (event.gifted and "Gifted " or "") .. "Vicious L" .. tostring(event.lvl or "?")
			elseif event.kind == "spr" then
				label = tostring(event.rarity or "Unknown") .. " Sprout"
			elseif event.kind == "wnd" then
				label = "Windy Bee L" .. tostring(event.lvl or "?")
			else
				label = "Mondo Chick"
			end
			local marker = entry.star and "★ STAR" or (entry.isNext and "NEXT" or ("P" .. tostring(entry.priority) .. "/10"))
			if event.kind == "vic" then
				marker = marker .. (entry.star and " · L" or " · LVL ") .. tostring(entry.detailPriority or Logic.vicLevelPriority(App.Config, event.lvl)) .. "/10"
			end
			local detail = (event.field or "Unknown field") .. " · " .. tostring(event.by or "searcher")
			lines[#lines + 1] = ("%02d  %s  %s"):format(index, marker, label)
			lines[#lines + 1] = ("    %s  ·  %ds left"):format(detail, entry.remaining)
		end
		if #snapshot > 30 then
			lines[#lines + 1] = ("… and %d more queued reports"):format(#snapshot - 30)
		end
	end
	local wasAtTop = item.Scroll.CanvasPosition.Y <= 8
	item.Text.Text = table.concat(lines, "\n")
	if wasAtTop then
		item.Scroll.CanvasPosition = Vector2.zero
	end
end

function UI:BuildMonitorWindows()
	self.MonitorWindows = {}
	self:BuildMonitorPanel("queue", "TARGET QUEUE", 0)
	self:BuildMonitorPanel("log", "LIVE ACTIVITY LOG", 1)
	-- Restore the user's monitor visibility settings after a server hop or script reload.
	self.MonitorWindows.queue.Frame.Visible = App.Config.monitorQueueOpen == true
	self.MonitorWindows.log.Frame.Visible = App.Config.monitorLogOpen == true
	self:LayoutMonitorWindows()
	self:RefreshMonitorButtonLabels()
	if self.MonitorWindows.queue.Frame.Visible then
		self:RefreshQueueMonitor()
	end
	if self.MonitorWindows.log.Frame.Visible then
		self:RefreshLogMonitor()
	end
	if not self.MonitorRefreshStarted then
		self.MonitorRefreshStarted = true
		task.spawn(function()
			while App.Alive and self.Gui and self.Gui.Parent do
				if self.MonitorWindows.queue and self.MonitorWindows.queue.Frame.Visible then
					pcall(self.RefreshQueueMonitor, self)
				end
				if self.MonitorWindows.log and self.MonitorWindows.log.Frame.Visible then
					pcall(self.RefreshLogMonitor, self)
				end
				task.wait(1)
			end
		end)
	end
end

function UI:BuildMainPage()
	local page = self:Page("main", "Main", "OVERVIEW")
	self:BuildStatusCard(page)
	local monitors = self:Card(page, "Live monitors")
	self.MonitorLogButton = self:WideButton(monitors, "Open live log window", nil, function()
		self:ToggleMonitorWindow("log")
	end, { TextSize = 12, Size = UDim2.new(1, 0, 0, 30) })
	self.MonitorQueueButton = self:WideButton(monitors, "Open target queue", nil, function()
		self:ToggleMonitorWindow("queue")
	end, { TextSize = 12, Size = UDim2.new(1, 0, 0, 30) })
	local targets = self:Card(page)
	self:Toggle(targets, "Vicious Bee hop", "hopvic")
	self:Toggle(targets, "Sprout hop", "hopsprouts")
	self:Toggle(targets, "Windy Bee hop", "hopwindy")
	self:Toggle(targets, "Mondo Chick hop", "mondo")
	local servers = self:Card(page)
	local searcherOption = self:Toggle(servers, "No hop (uses searchers)", "donthop")
	self:Bind(function()
		searcherOption.Visible = not App.Config.nobackend
	end)
	self:Toggle(servers, "No Backend", "nobackend")
	self:Text(servers, "(Hops faster, servers may already be looted, no dashboard)", T.Muted)
	self:Toggle(servers, "Resume after hop", "autoresume")
	self:Toggle(servers, "Prefer emptier servers", "preferlow")
	self:NumberBox(servers, "Max in server", "maxplayers")
	self:BuildSummary(servers)
end

-- Boss fights use normal ground movement.
function UI:KillMethod(card, key)
	return self:Dropdown(card, "Kill method", Choices[key], function()
		return App.Config[key]
	end, function(value)
		App:SetOption(key, value)
	end)
end

function UI:BuildLevelPage(key, title, heading, group, levels)
	local card = self:Card(self:Page(key, title, group), heading)
	if key == "vicious" then
		self:Toggle(card, "Only gifted", "giftedonly")
		self:Toggle(card, "Check reported bee health after joining", "vicHealthCheck")
		self:Visible(self:Slider(card, "Minimum health to accept", "vicMinHealthPercent", "", 1, 100, 1, "%"), function()
			return App.Config.vicHealthCheck == true
		end)
		self:Toggle(card, "Finish current Vicious fight before starred target", "starFinishViciousFight")
		self:Text(card, "ON: starred targets still interrupt hive claiming and travel, but wait until an active Vicious fight finishes. OFF: starred targets interrupt the attack at the next safe checkpoint. After a kill, the Main waits at least 1 second for reward updates before switching.", T.Muted)
	end
	self:Stepper(card, "Min level", levels .. "min", 1, key == "vicious" and 12 or 25)
	self:Stepper(card, "Max level", levels .. "max", 1, key == "vicious" and 12 or 25)
end

function UI:BuildSproutsPage()
	local page = self:Page("sprouts", "Sprouts")
	local card = self:Card(page)
	self:Text(card, "Set Sprout and rarity priorities in the dedicated Priorities tab.", T.Muted)
	self:Toggle(card, "Farm sprouts when no higher-priority target is available", "sproutfallback")
	local rarities = Logic.SproutOptions
	self:Dropdown(card, "Farm sprouts", Logic.SproutRarities, function(value)
		return Logic.sproutAllowed(App.Config, value)
	end, function(value, selected)
		self:Set(rarities[value], selected)
	end, true, true)
	-- Sprout loot order is fixed in Logic.LootOrder; users do not reorder it.
	self:Dropdown(card, "Sprout fields", FIELDS, function(value)
		return not App.Config.fieldsoff[value]
	end, function(value, selected)
		App.Config.fieldsoff[value] = not selected and true or nil
	end, true)
	self:Buttons(card, {
		{ "All fields", nil, function()
			table.clear(App.Config.fieldsoff)
			App:Save()
			App:RefreshControls()
		end },
		{ "No fields", nil, function()
			for _, field in ipairs(FIELDS) do
				App.Config.fieldsoff[field] = true
			end
			App:Save()
			App:RefreshControls()
		end },
	}, 22)
end

function UI:BuildBossesPage()
	local card = self:Card(self:Page("mondo", "Bosses"))
	self:Toggle(card, "Get Baby Love before bosses", "babylove")
	for _, boss in ipairs({ { "King Beetle", "killkb", "kb" }, { "Tunnel Bear", "killtb", "tb" }, { "Coconut Crab", "killcrab", "crab" } }) do
		local body = self:Collapsible(card, boss[1], boss[3])
		self:Toggle(body, "Auto kill " .. boss[1], boss[2])
	end
end

function UI:BuildPlantersPage()
	local page = self:Page("planters", "Planters")
	local mode = self:Card(page, "Planter automation")
	self:Text(mode, "Automatic mode follows nectar priority. Manual mode uses three separate planter slots, each with its own ordered five-field rotation. Existing planters still use the selected harvest percentage/time rules.", T.Muted)
	self:Toggle(mode, "Enable planter automation", "planters")
	self:Toggle(mode, "Use manual planter queues", "manualMode", "pl")

	local automatic = self:Card(page, "Automatic nectar placement")
	self:Text(automatic, "Used only when manual queues are disabled. Nectar priorities are organized in the Priorities tab.", T.Muted)
	self:Dropdown(automatic, "Preset", PlanterChoices.preset, function()
		return App.Config.pl.preset
	end, function(value)
		self:Set("preset", value, "pl")
		App.Config.pl.manualMode = false
	end)
	self:Dropdown(automatic, "Allowed planters", PLANTERS, function(value)
		return App.Config.pl.allowed[value] == true
	end, function(value, selected)
		App.Config.pl.allowed[value] = selected and true or nil
	end, true)
	for _, kind in ipairs({ "comforting", "motivating", "satisfying", "refreshing", "invigorating" }) do
		self:Toggle(automatic, "Farm " .. kind:sub(1, 1):upper() .. kind:sub(2) .. " nectar", kind, "pl")
		self:Slider(automatic, "Minimum", kind .. "min", "pl", 1, 24, 1, "h")
	end
	self:Visible(automatic, function()
		return not App.Config.pl.manualMode
	end)

	local manual = self:Card(page, "Manual planter rotations")
	self:Text(manual, "Choose a different planter for each slot, then order up to five fields. None ends the queue. After a planter on a queued field is harvested, that slot continues from the next field. If it is already planted on a field in the queue after a hop/reload, the queue resumes after that field. Duplicate planter selections are cleared automatically.", T.Muted)
	local planterChoices, fieldChoices = { "None" }, { "None" }
	for _, name in ipairs(PLANTERS) do planterChoices[#planterChoices + 1] = name end
	for _, name in ipairs(FIELDS) do fieldChoices[#fieldChoices + 1] = name end
	for slot = 1, MANUAL_PLANTER_SLOTS do
		local slotBody = self:Collapsible(manual, function()
			return ("Slot %d — %s"):format(slot, tostring(App.Config.pl.manualPlanters[slot] or "None"))
		end, "manual_planter_slot_" .. tostring(slot))
		self:Dropdown(slotBody, "Planter type", planterChoices, function()
			return App.Config.pl.manualPlanters[slot] or "None"
		end, function(value)
			App.Config.pl.manualPlanters[slot] = value
			if value ~= "None" then
				for other = 1, MANUAL_PLANTER_SLOTS do
					if other ~= slot and App.Config.pl.manualPlanters[other] == value then
						App.Config.pl.manualPlanters[other] = "None"
					end
				end
			end
		end)
		for fieldIndex = 1, MANUAL_FIELD_SLOTS do
			self:Dropdown(slotBody, "Queue field " .. tostring(fieldIndex), fieldChoices, function()
				return App.Config.pl.manualFields[slot][fieldIndex] or "None"
			end, function(value)
				App.Config.pl.manualFields[slot][fieldIndex] = value
			end)
		end
	end
	self:Visible(manual, function()
		return App.Config.pl.manualMode
	end)

	local fields = self:Card(page, "Allowed fields")
	self:Text(fields, "This restriction also applies to fields in manual queues. Disable a field here to prevent any planter from being placed there.", T.Muted)
	self:Dropdown(fields, "Allowed fields", FIELDS, function(value)
		return not App.Config.pl.fieldsoff[value]
	end, function(value, selected)
		App.Config.pl.fieldsoff[value] = not selected and true or nil
	end, true)

	local harvest = self:Card(page, "Harvest rules")
	self:Toggle(harvest, "Harvest at percentage", "harvestpct", "pl")
	self:Visible(self:Slider(harvest, "Harvest at", "harvestat", "pl", 1, 100, 1, "%"), function()
		return App.Config.pl.harvestpct
	end)
	self:Toggle(harvest, "Harvest after time", "harvesttime", "pl")
	self:Slider(harvest, "Time to harvest", "timetoharvest", "pl", 1, 6, 1, "h")
	self:Toggle(harvest, "Don't harvest smoking", "ignoresmoking", "pl")

	local glitter = self:Card(page, "Planter Glitter")
	self:Text(glitter, "Glitter has one shared 15:05 cooldown. Targets stay queued while the cooldown is active and are handled at the first safe scheduler opportunity after it expires.", T.Muted)
	self:Toggle(glitter, "Glitter after placing a new planter", "glitterAfterPlant", "pl")
	self:Toggle(glitter, "Glitter already planted planters", "glitterExisting", "pl")
end

function UI:BuildPrioritiesPage()
	local page = self:Page("priorities", "Priorities", "CONTROL")
	local targets = self:Card(page, "Target priorities")
	self:Text(targets, "Every hunt uses the same 0–10 scale: a Sprout priority of 5 equals a Vicious Bee priority of 5. Higher values win. Numeric reports queue until the current target finishes; starred targets can interrupt immediately.", T.Muted)
	self:PrioritySlider(targets, "Mondo Chick", "prioritymon", "starMondo", 0, 10, 1, "")
	self:PrioritySlider(targets, "Vicious Bee (all levels)", "priorityvic", "starViciousAny", 0, 10, 1, "")
	self:PrioritySlider(targets, "Sprouts (all rarities)", "priorityspr", "starSproutAny", 0, 10, 1, "")
	self:PrioritySlider(targets, "Windy Bee", "prioritywnd", "starWindy", 0, 10, 1, "")
	self:StarToggle(targets, "Gifted Vicious Bee", "starGiftedVicious")

	local vicious = self:Card(page, "Vicious level priorities")
	self:Text(vicious, "These 0–10 values rank Vicious levels within the Vicious category. A higher value is hunted first; lower levels remain eligible when higher-ranked reports are unavailable. Stars override every numeric target priority.", T.Muted)
	for level = 12, 1, -1 do
		self:PrioritySlider(vicious, ("Vicious level %d"):format(level), "priorityvic" .. tostring(level), "starVicious" .. tostring(level), 0, 10, 1, "")
	end

	local sprouts = self:Card(page, "Sprout rarity priorities")
	self:Text(sprouts, "Use 0 to inherit the general Sprouts priority. Values 1–10 directly override it and are comparable with the other target types. Star a rarity to make it an immediate override.", T.Muted)
	for _, rarity in ipairs({ "Basic", "Rare", "Moon", "Gummy", "Epic", "Legendary", "Supreme", "Festive", "Unknown" }) do
		self:PrioritySlider(sprouts, rarity, "priorityspr" .. rarity, "starSprout" .. rarity, 0, 10, 1, "")
	end

	local queueSettings = self:Card(page, "Queue settings")
	self:Text(queueSettings, "How long alt reports remain eligible before they expire. Changing this also updates the remaining-time display in the live queue window.", T.Muted)
	self:Slider(queueSettings, "Report expiry", "queueExpirySeconds", "", 30, 300, 15, " s")

	local nectar = self:Card(page, "Planter nectar order")
	self:Text(nectar, "Separate from hunt priorities. Nectars below their minimum hours are considered first; among those, higher 0–10 priority wins. When none are below minimum, the nectar with fewer hours is topped up first. Presets set priorities automatically; changing a slider switches the preset to Custom.", T.Muted)
	for _, kind in ipairs({ "comforting", "motivating", "satisfying", "refreshing", "invigorating" }) do
		self:Slider(nectar, kind:sub(1, 1):upper() .. kind:sub(2), kind .. "p", "pl", 0, 10, 1, "")
	end
end

function UI:BuildUtilityPage()
	local page = self:Page("utility", "Utility")
	local loot = self:Card(page, "Loot collection")
	self:Toggle(loot, "Farm precise targets", "farmprecise")
	self:Toggle(loot, "Auto Oil", "autooil")
	self:SetDropdown(loot, "Auto Oil tasks", "oiltasks", Logic.OilTasks, true)
	self:Toggle(loot, "Prioritize selected rare loot", "fastrare")
	self:SetDropdown(loot, "Rare items to prioritize", "raretween", self:LootItems(), true)
	local blessing = self:Card(page, "Balloon Blessing")
	self:Toggle(blessing, "Refresh Balloon Blessing", "refreshblessing")
	self:Slider(blessing, "Refresh below", "blessingminutes", "", 1, 59, 1, " min")
	local performance = self:Card(page, "Performance")
	for _, option in ipairs(PerformanceOptions) do
		self:Toggle(performance, option[2], option[1])
	end
end

function UI:WebhookEditor(webhook, key, category)
	local hookBox
	hookBox = self:Input(webhook, "Paste Discord webhook URL and press Enter", nil, nil, function(text, enter)
		if enter and text ~= "" then
			if not self:Set(key, text) then
				self:Feedback("Enter a valid Discord webhook URL.", false)
			elseif App.ConfigSaved then
				self:Feedback("Webhook saved.", true)
			else
				self:Feedback("Webhook set for this run. Local save unavailable.", false)
			end
			hookBox.Text = ""
		end
	end)
	self:WideButton(webhook, "Clear webhook", nil, function()
		hookBox.Text = ""
		self:Set(key, "")
		local saved = App.ConfigSaved == true
		self:Feedback(saved and "Webhook cleared." or "Cleared for this run. Local save unavailable.", saved)
	end)
	self:WideButton(webhook, "Send test message", "accent", function()
		task.spawn(function()
			local payload = { embeds = {{
				title = "BubbleHop webhook test",
				description = ("This message confirms the **%s** webhook is connected."):format(category),
				color = 0x5865F2,
				timestamp = os.date("!%Y-%m-%dT%H:%M:%SZ"),
			}}, allowed_mentions = { parse = {} } }
			local ok, sent = pcall(App.Webhook, App, payload, category)
			self:Feedback(ok and sent and "Test message sent." or "Test failed. Check the URL and HTTP access.", ok and sent)
		end)
	end, { Size = UDim2.new(1, 0, 0, 26) })
end

function UI:BuildWebhooksPage()
	local page = self:Page("webhooks", "Webhooks", "TOOLS")
	local card = self:Card(page, "Discord webhook routing")
	self:Text(card, "Each event type has its own Discord destination. Leave a category empty to disable it. General is the legacy fallback for Vicious and hourly reports; dedicated Vicious or hourly URLs override it.", T.Muted)
	local function add(title, key, category, sectionKey)
		local section = self:Collapsible(card, function()
			return title .. "  (" .. (App.Config[key] == "" and "not set" or "set") .. ")"
		end, sectionKey)
		self:WebhookEditor(section, key, category)
		if category == "planters" then
			self:Toggle(section, "Send event messages (planted / collected / Glitter)", "planterWebhookEvents", "pl")
			self:Toggle(section, "Send periodic current-planter status", "planterWebhookStatus", "pl")
			local interval = self:Slider(section, "Status report interval", "planterWebhookInterval", "pl", 1, 10, 1, " min")
			self:Visible(interval, function()
				return App.Config.pl.planterWebhookStatus == true
			end)
		end
	end
	add("General / legacy fallback", "hook", "general", "webhook_general")
	add("Vicious Bee", "hookVicious", "vic", "webhook_vicious")
	add("Sprouts", "hookSprout", "spr", "webhook_sprouts")
	add("Planters", "hookPlanters", "planters", "webhook_planters")
	add("Windy Bee", "hookWindy", "wnd", "webhook_windy")
	add("Mondo Chick", "hookMondo", "mon", "webhook_mondo")
	add("Bosses", "hookBoss", "boss", "webhook_bosses")
	local report = self:Collapsible(card, function()
		return "Hourly report  (" .. (App.Config.hookReport == "" and "not set" or "set") .. ")"
	end, "webhook_hourly")
	self:WebhookEditor(report, "hookReport", "report")
	self:Input(report, "Discord user ID for hourly report pings", nil, function()
		return App.Config.uid
	end, function(text)
		self:Set("uid", text)
	end)
	self:WideButton(report, "Send hourly report now", "accent", function()
		task.spawn(function() App:Report(false) end)
	end, { Size = UDim2.new(1, 0, 0, 26) })
end

function UI:BuildSettingsPage()
	local page = self:Page("settings", "Settings")
	local community = self:Card(page, "Community")
	self:WideButton(community, "Join Discord", nil, function()
		if setclipboard then
			setclipboard("https://discord.gg/ybCcve5h26")
			App:Notify("Discord invite copied")
		end
	end, { BackgroundColor3 = T.Discord, TextColor3 = T.White, TextSize = 16, Size = UDim2.new(1, 0, 0, 40), Radius = 8 })

	local interface = self:Card(page, "Interface")
	self:Toggle(interface, "Action Pop-ups", "popups")
	local keyButton = self:Button(self:Row(interface, "Hide key"), "", nil, function()
		self.CapturingKey = true
		self:UpdateControls()
	end, { AnchorPoint = Vector2.new(1, 0.5), Position = UDim2.new(1, 0, 0.5, 0), Size = UDim2.fromOffset(96, 22) })
	self:Bind(function()
		keyButton.Text = self.CapturingKey and "Press a key..." or App.Config.hidekey
	end)

	local pacing = self:Card(page, "Hop pacing")
	self:Text(pacing, "Minimum pause between consecutive server transfer attempts. Zero disables the delay.", T.Muted)
	self:Slider(pacing, "Minimum hop delay", "minHopDelay", nil, 0, 10, 1, " s")

	local pairing = self:Card(page, "Two-account Vicious pairing")
	self:Text(pairing, "Enter the same 1–10 character code on both main accounts. The pair channel shares Vicious targets and waits for both hive claims when the server has room.", T.Muted)
	self:Slider(pairing, "Maximum hive sync wait", "pairWaitSeconds", nil, 0, 45, 1, " s")
	self:Text(pairing, "Maximum time to wait for the other account after claiming a hive. On timeout it continues alone; 0 skips the wait.", T.Muted)
	self:Input(pairing, "Private pair code (1–10 characters)", { Size = UDim2.new(1, 0, 0, 36) }, function()
		return App.Config.pairKey
	end, function(value, enter)
		if not enter then return end
		value = value:match("^%s*(.-)%s*$")
		local ok = App:SetOption("pairKey", value)
		self:Feedback(ok and (value == "" and "Pairing disabled." or "Pair code applied to this account.")
			or "Use 1–10 visible non-space characters.", ok)
	end)
	self:Value(pairing, "Pair status", function() return Backend:PairStatus() end)

	local config = self:Card(page, "Configuration")
	self:Text(config, "Export config")
	self.ExportConfigBox = self:Input(config, "Your current config appears here", { Size = UDim2.new(1, 0, 0, 96) })
	App:Connect(self.ExportConfigBox.Focused, function()
		self.ExportConfigBox.Text = App:ExportConfig()
		self.ExportConfigBox.CursorPosition, self.ExportConfigBox.SelectionStart = #self.ExportConfigBox.Text + 1, 1
	end)
	App:Connect(self.ExportConfigBox.FocusLost, function()
		self:RefreshConfigExport()
	end)
	self:Text(config, "Import config — paste and press Enter")
	self.ImportConfigBox = self:Input(config, "Paste config and press Enter", { Size = UDim2.new(1, 0, 0, 72) }, nil, function(text, enter)
		if not enter then
			return
		end
		local ok, reason = App:ImportConfig(text)
		self:Feedback(ok and "Config imported." or reason, ok)
		if ok then
			self.ImportConfigBox.Text = ""
		end
		self:RefreshConfigExport()
	end)
	self:Text(config, "Presets")
	local presets = {}
	for _, name in ipairs({ "Main (Searchers)", "Main (Solo)", "Stingers only" }) do
		presets[#presets + 1] = { name, nil, function()
			local ok, reason = App:ApplyPreset(name)
			self:Feedback(ok and name .. " preset saved" or reason, ok)
			self:RefreshConfigExport()
		end }
	end
	self:Buttons(config, presets, 36, 12, 7)

	local room = self:Card(page, "Room & dashboard")
	self:Text(room, "Active room key")
	self:Input(room, "", { Size = UDim2.new(1, 0, 0, 36), TextSize = 12, TextEditable = false }, function()
		return App.Config.room
	end)
	self:Buttons(room, {
		{ "Copy key", nil, function()
			if not setclipboard then
				return self:Feedback("Clipboard is unavailable in this executor.", false)
			end
			local ok = pcall(setclipboard, App.Config.room)
			self:Feedback(ok and "Room key copied." or "Could not copy the room key.", ok)
			return nil
		end },
		{ "Reset my key", nil, function()
			local ok, reason = App:ResetRoomKey()
			self:Feedback(ok and "Personal room key reset." or reason, ok)
			self:RefreshConfigExport()
		end },
	}, 32, 13, 7)
	local existingKey = self:Input(room, "Paste the room key from your old Main")
	self:Buttons(room, {
		{ "Use existing room key", nil, function()
			local ok, reason = App:SetRoomOverride(existingKey.Text)
			if ok then
				existingKey.Text = ""
			end
			local message = App.Config.nobackend and "Room saved. Turn off No Backend to use it."
				or App.PendingRoom and "Room saved. Switching after the current task."
				or "Room key applied. Stop your old Main if it is still running."
			self:Feedback(ok and message or reason, ok)
		end },
		{ "Use my own key", nil, function()
			local ok, reason = App:SetRoomOverride(nil)
			local message = App.PendingRoom and "Room saved. Switching after the current task." or "Using your personal room key."
			self:Feedback(ok and message or reason, ok)
		end },
	}, 32, 12, 7)
	self:Heading(room, "Dashboard")
	local dashboardCode = self:Value(room, "Your code", function()
		return App.Config.nobackend and "" or Backend:DashboardCode()
	end)
	local dashboardLink = self:WideButton(room, "Copy dashboard link", "accent", function()
		if setclipboard and not App.Config.nobackend then
			setclipboard(Defaults.dashboardurl .. "/dash?code=" .. Backend:DashboardCode())
			self:Feedback("Dashboard link copied.", true)
		end
	end)
	local dashboardDisabled = self:Text(room, "Dashboard disabled by No Backend", T.Muted)
	self:Bind(function()
		dashboardCode.Visible = not App.Config.nobackend
		dashboardLink.Visible = not App.Config.nobackend
		dashboardDisabled.Visible = App.Config.nobackend
	end)
	self.FeedbackLabel = self:Text(room, "", T.Muted)

end

function UI:RefreshConfigExport()
	if self.ExportConfigBox and not self.ExportConfigBox:IsFocused() then
		local ok, text = pcall(App.ExportConfig, App)
		if ok then
			self.ExportConfigBox.Text = text
		end
	end
	if App.ConfigSaved == false or App.RoomKeySaved == false then
		self:Feedback("Could not save settings.", false)
	end
end

-- Minimized pill -------------------------------------------------------------------------------

function UI:BuildMinimized(asset)
	self.ToggleButton = self:Create("TextButton", {
		Name = "BubbleHopMinimized",
		Text = "",
		AutoButtonColor = false,
		BackgroundColor3 = T.Window,
		Size = UDim2.fromOffset(300, 46),
		Position = self.Window.Position,
		Visible = false,
	}, self.Gui)
	self:Corner(self.ToggleButton, 21)
	self:Stroke(self.ToggleButton)
	self.ToggleImage = self:Icon(self.ToggleButton, asset or "", {
		Name = "Logo",
		AnchorPoint = Vector2.zero,
		Position = UDim2.fromOffset(7, 7),
		Size = UDim2.fromOffset(28, 28),
	})
	self.MiniTitle = self:Label(self.ToggleButton, "", { FontFace = font("Bold"), TextSize = 14, Position = UDim2.fromOffset(43, 5), Size = UDim2.new(1, -55, 0, 17) })
	self.MiniSubtitle = self:Label(self.ToggleButton, "", { TextSize = 12, TextColor3 = T.Muted, Position = UDim2.fromOffset(43, 21), Size = UDim2.new(1, -55, 0, 15) })
	App:Connect(self.ToggleButton.InputBegan, function(input)
		if isPress(input) then
			self.MiniDrag = { input = input, start = input.Position, position = self.ToggleButton.Position, moved = false }
		end
	end)
end

function UI:UpdateMinimized()
	if not self.MiniTitle then
		return
	end
	self.MiniTitle.Text = App:ModeLabel() .. " · " .. (App.Running and "running" or "stopped")
	self.MiniSubtitle.Text = (App.CurrentField or "") .. " · " .. #Services.Players:GetPlayers() .. "/6"
end

function UI:MoveMinimized(input)
	local drag = self.MiniDrag
	if not drag or not (input == drag.input or input.UserInputType == Enum.UserInputType.MouseMovement) then
		return
	end
	local delta = input.Position - drag.start
	if delta.Magnitude > 6 then
		drag.moved = true
	end
	if not drag.moved then
		return
	end
	local position = UDim2.fromOffset(drag.position.X.Offset + delta.X, drag.position.Y.Offset + delta.Y)
	self.ToggleButton.Position = self:ClampPosition(position, self:Viewport(), self.ToggleButton.Size.X.Offset, 46)
	self.Window.Position = self.ToggleButton.Position
end

function UI:EndMinimized(input)
	local drag = self.MiniDrag
	if not drag or not (input == drag.input or input.UserInputType == Enum.UserInputType.MouseButton1) then
		return
	end
	self.MiniDrag = nil
	if drag.moved then
		self:SavePosition()
	else
		self:Show(true)
	end
end

function UI:Show(visible)
	if not visible and self.Window.Visible then
		self.ToggleButton.Position = self:ClampPosition(self.Window.Position, self:Viewport(), self.ToggleButton.Size.X.Offset, 46)
	end
	if visible then
		self:Layout()
	end
	self.Window.Visible = visible
	self.ToggleButton.Visible = not visible
	self:UpdateMinimized()
	if not visible then
		self:CloseDropdown()
	end
end

function UI:BuildLogo()
	local asset
	local getAsset = getcustomasset or getsynasset
	if writefile and getAsset then
		local ok, result = pcall(function()
			local path = App.Folder .. "/logo.png"
			App:Write(path, decodeBase64(LogoPng), true)
			return getAsset(path)
		end)
		if ok then
			asset = result
		else
			App:Log("Logo unavailable: " .. tostring(result))
		end
	end
	if asset then
		-- The logo replaces the gradient badge.
		self.Brand.Image, self.HeaderImage.Image = asset, asset
		self.Brand.Parent.BackgroundTransparency = 1
		self.BadgeGradient.Enabled = false
	end
	return asset
end

-- Refresh and layout -------------------------------------------------------------------------

function UI:UpdateControls()
	for _, update in ipairs(self.Controls) do
		update()
	end
	self:UpdateMinimized()
	if self.ActiveTab == "settings" then
		self:RefreshConfigExport()
	end
end

function UI:Update()
	self:UpdateControls()
end

function App:RefreshControls()
	if UI.Window then
		UI:Update()
	end
end

function App:UpdateUI()
	if UI.Window then
		UI:Update()
	end
end

function UI:Viewport()
	local size = self.Gui.AbsoluteSize
	if size.X > 16 and size.Y > 16 then
		return size
	end
	return workspace.CurrentCamera and workspace.CurrentCamera.ViewportSize or Vector2.new(1280, 720)
end

function UI:ClampPosition(position, viewport, width, height)
	return UDim2.fromOffset(
		math.clamp(position.X.Offset, 8, math.max(8, viewport.X - width - 8)),
		math.clamp(position.Y.Offset, 8, math.max(8, viewport.Y - height - 8))
	)
end

-- Fit the current viewport without overwriting the size saved by the resize grip.
function UI:Layout()
	local viewport = self:Viewport()
	local preferences = self:Preferences()
	local chrome = self.HeaderHeight + self.FooterHeight
	local widthAvailable, heightAvailable = math.max(1, viewport.X - 16), math.max(1, viewport.Y - 16)
	local fitScale = math.min(widthAvailable / self.Width, heightAvailable / (self.MinHeight + chrome))
	local desired = Logic.number(preferences.scale, 0.85, self.MinScale, self.MaxScale)
	local scale = math.min(desired, fitScale)
	local maxContent = math.max(self.MinHeight, heightAvailable / scale - chrome)
	local height = math.clamp(Logic.number(preferences.h, 560), self.MinHeight, maxContent) + chrome
	self.Scale = scale
	self.WindowScale.Scale = scale
	self.Window.Size = UDim2.fromOffset(self.Width, height)
	self.Window.Position = self:ClampPosition(self.Window.Position, viewport, self.Width * scale, height * scale)
	if self.ToggleButton then
		local width = math.min(300, widthAvailable)
		self.ToggleButton.Size = UDim2.fromOffset(width, 46)
		self.ToggleButton.Position = self:ClampPosition(self.ToggleButton.Position, viewport, width, 46)
	end
end

function UI:ResetWindowSize()
	local preferences = self:Preferences()
	preferences.scale, preferences.h = nil, nil
	self.WindowDrag = nil
	self:Layout()
	self:SavePosition()
end

function UI:SavePosition()
	local p = self:Preferences()
	p.xs, p.ys = 0, 0
	p.xo, p.yo = self.Window.Position.X.Offset, self.Window.Position.Y.Offset
	App:Save()
end

function UI:MountGui(gui)
	gui.Parent = assert(Player:WaitForChild("PlayerGui", 15), "PlayerGui is unavailable")
end

function UI:Build()
	self.Gui = self:Create("ScreenGui", {
		Name = "BubbleHop",
		ResetOnSpawn = false,
		IgnoreGuiInset = false,
		DisplayOrder = 3,
		ZIndexBehavior = Enum.ZIndexBehavior.Sibling,
	})
	self:MountGui(self.Gui)
	App.UIStage = "window"
	self:BuildWindow()
	local preferences = self:Preferences()
	self.Window.Position = UDim2.fromOffset(preferences.xo or 190, preferences.yo or 100)
	App.UIStage = "pages"
	self:BuildMainPage()
	self:BuildPrioritiesPage()
	self:BuildLevelPage("vicious", "Vicious", "Vicious Bee", "FARMING", "vic")
	self:BuildSproutsPage()
	self:BuildLevelPage("windy", "Windy", "Windy Bee", nil, "windy")
	self:BuildBossesPage()
	self:BuildPlantersPage()
	self:BuildUtilityPage()
	self:BuildWebhooksPage()
	self:BuildSettingsPage()
	self:BuildMonitorWindows()
	App.UIStage = "logo"
	self:BuildMinimized(self:BuildLogo())
	self:BindInput()
	self:Layout()
	self:Select("main")
end

function UI:BindInput()
	-- mode: "move" (title bar), "height" (bottom bar) or "corner" (corner grip).
	local function begin(input, mode)
		if isPress(input) then
			self.WindowDrag = {
				input = input,
				mode = mode,
				start = input.Position,
				position = self.Window.Position,
				scale = self.Scale,
				height = self.Window.Size.Y.Offset - self.HeaderHeight - self.FooterHeight,
			}
		end
	end
	App:Connect(self.Header.InputBegan, function(input)
		begin(input, "move")
	end)
	App:Connect(self.ResizeHandle.InputBegan, function(input)
		begin(input, "height")
	end)
	App:Connect(self.CornerGrip.InputBegan, function(input)
		begin(input, "corner")
	end)
	App:Connect(Services.UserInputService.InputChanged, function(input)
		self:MoveMinimized(input)
		local slider = self.SliderDrag
		if slider and (input == slider.input or input.UserInputType == Enum.UserInputType.MouseMovement) then
			slider.update(input)
		end
		local drag = self.WindowDrag
		if drag and (input == drag.input or input.UserInputType == Enum.UserInputType.MouseMovement) then
			local delta = input.Position - drag.start
			local preferences = self:Preferences()
			local chrome = self.HeaderHeight + self.FooterHeight
			if drag.mode == "height" then
				preferences.h = math.max(self.MinHeight, drag.height + delta.Y / self.Scale)
			elseif drag.mode == "corner" then
				-- The bottom-right corner follows the pointer: width sets the scale, then height fills in.
				local scale = math.clamp((self.Width * drag.scale + delta.X) / self.Width, self.MinScale, self.MaxScale)
				local screenHeight = (drag.height + chrome) * drag.scale + delta.Y
				preferences.scale = scale
				preferences.h = math.max(self.MinHeight, screenHeight / scale - chrome)
			else
				self.Window.Position = UDim2.fromOffset(drag.position.X.Offset + delta.X, drag.position.Y.Offset + delta.Y)
			end
			self:Layout()
		end
	end)
	App:Connect(Services.UserInputService.InputEnded, function(input)
		self:EndMinimized(input)
		if not isPress(input) then
			return
		end
		if self.SliderDrag and (input == self.SliderDrag.input or input.UserInputType == Enum.UserInputType.MouseButton1) then
			self.SliderDrag = nil
			App:Save()
		end
		if self.WindowDrag and (input == self.WindowDrag.input or input.UserInputType == Enum.UserInputType.MouseButton1) then
			self.WindowDrag = nil
			self:SavePosition()
		end
	end)
	App:Connect(Services.UserInputService.InputBegan, function(input, processed)
		if self.CapturingKey and input.UserInputType == Enum.UserInputType.Keyboard then
			self.CapturingKey = false
			if input.KeyCode ~= Enum.KeyCode.Unknown then
				App:SetOption("hidekey", input.KeyCode.Name)
			end
			self:UpdateControls()
			return
		end
		if not processed and input.KeyCode.Name == App.Config.hidekey then
			self:Show(not self.Window.Visible)
		end
		if input.KeyCode == Enum.KeyCode.Escape then
			self:CloseDropdown()
		end
	end)
	App:Connect(self.Gui:GetPropertyChangedSignal("AbsoluteSize"), function()
		self:Layout()
		self:LayoutMonitorWindows()
	end)
end

function App:FindTarget(ignoreActiveSprout, ignoreArrivalLock)
	if not ignoreArrivalLock and self.ArrivalLock then
		local lock = self.ArrivalLock
		local humanoid = lock.object and lock.object.Parent and lock.object:FindFirstChildOfClass("Humanoid")
		if humanoid and humanoid.Health > 0 and lock.field and lock.field.Parent then
			return {
				kind = "vic", object = lock.object, field = lock.field, level = lock.level,
				gifted = lock.gifted, arrivalLocked = true,
				priority = Logic.targetPriority(self.Config, "vic", { level = lock.level, gifted = lock.gifted }),
			}
		end
		self.ArrivalLock = nil
	end
	local candidates = {}
	local active = self.ActiveSprout
	if active and not ignoreActiveSprout and active.object and active.object.Parent then
		candidates[#candidates + 1] = {
			kind = "spr", object = active.object, field = active.field, rarity = active.kind, level = 0,
			priority = Logic.targetPriority(self.Config, "spr", { rarity = active.kind }),
		}
	end
	for _, mode in ipairs(self:EnabledModes()) do
		if mode == "mondo" then
			local monster = self:FindMonster("Mondo Chick", true)
			local zones = workspace:FindFirstChild("FlowerZones")
			local field = zones and zones:FindFirstChild("Mountain Top Field")
			if monster and not self.Completed[monster] and self:FieldAllowed(field) then
				candidates[#candidates + 1] = { kind = "mon", object = monster, field = field, level = self:MonsterLevel(monster) }
			end
		elseif mode == "vichop" then
			local monster, field, level, gifted, thorn = self:FindVicious()
			if monster or thorn then
				candidates[#candidates + 1] = { kind = "vic", object = monster, field = field, level = level, gifted = gifted, thorn = thorn }
			end
		elseif mode == "sprouts" and not (active and active.object) then
			local sprout, field, rarity = self:FindSprout()
			if sprout then
				candidates[#candidates + 1] = { kind = "spr", object = sprout, field = field, level = 0, rarity = rarity }
			end
		elseif mode == "sprouts" and ignoreActiveSprout then
			-- During an active sprout, do not switch to a different sprout just because its rarity is higher.
			-- The active sprout is interrupted only by a higher-priority target type or alt report.
		elseif mode == "windy" then
			local bee, field, level = self:FindWindy()
			if bee then
				candidates[#candidates + 1] = { kind = "wnd", object = bee, field = field, level = level }
			end
		end
	end
	for _, target in ipairs(candidates) do
		target.priority = Logic.targetPriority(self.Config, target.kind, target)
	end
	table.sort(candidates, function(a, b)
		if a.priority ~= b.priority then
			return a.priority > b.priority
		end
		if a.kind == "spr" and b.kind == "spr" then
			return (Logic.SproutRank[a.rarity] or 0) > (Logic.SproutRank[b.rarity] or 0)
		end
		return tostring(a.kind) < tostring(b.kind)
	end)
	return candidates[1]
end

function App:EnabledModes()
	local modes = {}
	if self.Config.mondo and self:BeeCount() >= 25 then
		modes[#modes + 1] = "mondo"
	end
	for _, mode in ipairs({ "vichop", "sprouts", "windy" }) do
		if Logic.modeEnabled(self.Config, ({ vichop = "vic", sprouts = "spr", windy = "wnd" })[mode]) then
			modes[#modes + 1] = mode
		end
	end
	return modes
end

function App:ModeLabel()
	local modes = {}
	for _, option in ipairs({ { "vic", "Vic" }, { "spr", "Sprouts" }, { "wnd", "Windy" }, { "mon", "Mondo" } }) do
		if Logic.modeEnabled(self.Config, option[1]) then
			modes[#modes + 1] = option[2]
		end
	end
	return #modes > 0 and table.concat(modes, " + ") or "No hop targets"
end

function App:EffectiveMode()
	return self:EnabledModes()[1] or self.Config.mode
end

function App:AnnounceTarget(target)
	if target.kind ~= "wnd" then
		return
	end
	local session, now = self.Stats.s, os.time()
	local seen = session.windySeen
	if type(seen) ~= "table" or seen.job ~= self.Job or now - seen.at > 300 then
		session.windyFound = (tonumber(session.windyFound) or 0) + 1
	end
	session.windySeen = { job = self.Job, at = now }
end

-- Give routine work a turn during a sustained stream of searcher finds. Use wall time
-- so teleporting into a new server does not restart the grace period.
local ROUTINE_INTERVAL = 600

-- Ordinary chores give way at a safe point when an eligible report arrives. The guaranteed ten-minute
-- turn can finish even if a report is already waiting.
function App:RunMaintenance(generation, mayYield)
	self.Stats.lastRoutineCheck = os.time()
	local interrupt = mayYield and function()
		return self.Config.room ~= "" and Backend:NextEvent() ~= nil
	end or nil
	self.ActiveTask = "planters"
	local planterDone = self:ManagePlanters(generation, interrupt)
	self.ActiveTask = nil
	if planterDone == false then
		self:SetStatus("Collecting planter loot")
		return false
	end
	-- Hives are claimed only for a visible target (2.14.1), so a Main waiting for reports in an empty server never
	-- converted a full bag. A full bag (or a conversion already under way) claims one, unless a report is waiting.
	if not self:OwnHive() then
		local bagFull = self.ConversionPending or self:PollenFull()
		if not bagFull or (interrupt and interrupt()) or not self:ClaimHive(generation) then
			return self:IsRunning(generation)
		end
	end
	if not self:RefreshBalloonBlessing(generation, interrupt) then
		return false
	end
	self.ActiveTask = "conversion"
	local converted = self:Convert(generation, interrupt)
	self.ActiveTask = nil
	return not converted
end

-- What happened to each searcher report this main took, counted in Stats.s.takes and sent with each
-- check-in: kill (the target was killed or popped), lost (it was there but the fight did not end in a
-- kill), died (the main died during that fight), timeout (the fight ran its full time, or the watchdog
-- cancelled it), gone (no such target on arrival), joinfail (the join failed or landed in another server).
-- The main is the only one in its room, so every report in the room is its own to take.
local TAKE_PROGRESS = { vic = "kills", spr = "sprouts", wnd = "windy", mon = "mondo" }
local TAKE_GONE_SECONDS = 20
local TAKE_TIMEOUT_SECONDS = 280 -- a lost fight this long ran out of time (Vicious and sprout passes stop at 300 s)
local TAKE_LOOK_SECONDS = 10 -- after arriving, wait this long for the reported target before anything else
local VICIOUS_ARRIVAL_FIND_SECONDS = 8 -- after the hive is claimed, allow the reported Vicious Bee to replicate locally
local TAKE_LABELS = { vic = "Vicious Bee", spr = "sprout", wnd = "Windy Bee", mon = "Mondo Chick" }

function App:NoteTake(outcome)
	local takes = type(self.Stats.s.takes) == "table" and self.Stats.s.takes or {}
	takes[outcome] = Logic.number(takes[outcome], 0, 0) + 1
	-- Seconds from the searcher's report to our arrival, summed per outcome (killage / goneage), to
	-- tell whether finds are gone because they were already old when we got there.
	local take = self.Take
	if take and take.age and (outcome == "kill" or outcome == "gone") then
		takes[outcome .. "age"] = Logic.number(takes[outcome .. "age"], 0, 0) + take.age
	end
	-- R6: kill chance by level band, for reports the Main actually fought (gone and failed joins say nothing about it).
	if take and take.kind == "vic" and take.lvl and (outcome == "kill" or outcome == "lost" or outcome == "died" or outcome == "timeout") then
		self.Stats.vicodds = Logic.noteVicOdds(type(self.Stats.vicodds) == "table" and self.Stats.vicodds or {}, take.lvl,
			take.gifted, outcome == "kill")
	end
	self.Stats.s.takes = takes
	if take and take.pair and take.pairTargetId then
		Backend:PairRelease(take.pairTargetId, outcome == "kill" and "done" or outcome)
	end
	self.Take = nil
end

-- Called once after arriving in a server: picks up the report taken before the teleport, if any.
function App:ArriveTake()
	local take = self.Stats.take
	self.Stats.take = nil
	self.ArrivalLock = nil
	self.ForceNextReport = false
	if type(take) ~= "table" or type(take.job) ~= "string" or (take.room and take.room ~= self.Config.room) then
		if type(take) == "table" and take.pair and take.pairTargetId then
			Backend:PairRelease(take.pairTargetId, "arrival-invalid")
		end
		return
	end
	if take.job ~= self.Job then
		if take.pair and take.pairTargetId then Backend:PairRelease(take.pairTargetId, "joinfail") end
		self:NoteTake("joinfail")
		return
	end
	local age = tonumber(take.reported) and math.clamp(os.time() - take.reported, 0, 3600) or nil
	self.Take = {
		kind = take.kind, arrived = os.clock(), age = age,
		lvl = tonumber(take.lvl), gifted = take.gifted == true, field = take.field,
		job = take.job, pair = take.pair == true, pairTargetId = take.pairTargetId,
		pairPartnerUserId = tonumber(take.pairPartnerUserId),
	}
	self.PairTargetId = self.Take.pair and self.Take.pairTargetId or nil
	-- Hop decision to arrival (plan target: under 12 s median), summed as hopsum / hops.
	if tonumber(take.sent) then
		local takes = type(self.Stats.s.takes) == "table" and self.Stats.s.takes or {}
		takes.hopsum = Logic.number(takes.hopsum, 0, 0) + math.clamp(os.time() - take.sent, 0, 300)
		takes.hops = Logic.number(takes.hops, 0, 0) + 1
		self.Stats.s.takes = takes
	end
end

-- Before a fight: returns a function to call after it, which records kill or lost for a taken report.
function App:TakeFight(target)
	local take = self.Take
	if not take or not target or target.kind ~= take.kind then
		return function() end
	end
	local key = TAKE_PROGRESS[take.kind]
	local before = Logic.number(self.Stats.s[key], 0, 0)
	local _, fighter = self:Character()
	local started = os.clock()
	return function()
		if self.Take == take then
			local _, now = self:Character()
			local won = Logic.number(self.Stats.s[key], 0, 0) > before
			local outcome = won and "kill" or (fighter and now ~= fighter) and "died"
				or os.clock() - started >= TAKE_TIMEOUT_SECONDS and "timeout" or "lost"
			local stages = self.ViciousStages
			if outcome == "kill" and take.kind == "vic" and stages and stages.at >= started then
				-- Seconds per Vicious kill by stage, summed (readysum: arrival to the fight, walksum, fightsum, rewardsum:
				-- the Stinger wait) over `staged` kills. With hopsum they show where each kill's minute goes.
				local takes = type(self.Stats.s.takes) == "table" and self.Stats.s.takes or {}
				local function add(key, seconds)
					takes[key] = Logic.number(takes[key], 0, 0) + math.floor(math.max(0, seconds) + 0.5)
				end
				add("readysum", started - take.arrived)
				add("walksum", stages.walk)
				add("fightsum", stages.fight)
				add("rewardsum", stages.reward)
				takes.staged = Logic.number(takes.staged, 0, 0) + 1
				self.Stats.s.takes = takes
			end
			self:NoteTake(outcome)
		end
	end
end

-- Each loop pass: a taken report whose target never showed up within TAKE_GONE_SECONDS is gone.
function App:CheckTakeGone()
	local take = self.Take
	if take and os.clock() - take.arrived >= TAKE_GONE_SECONDS and self.ActiveTask == nil then
		self:NoteTake("gone")
	end
end

-- Work already started finishes before anything new (v3 priority 1): a hop under way, a Robo Bear
-- challenge we started, pending loot, the sprout being farmed. Returns how long to wait before the next
-- loop pass while such work remains, or nil when there is none.
function App:PendingWorkPause(generation)
	if self.Hopping then
		return 0.25
	end
	local urgentEvent = self.Config.room ~= "" and Backend:NextEvent() or nil
	local protectingSproutLoot = self.PendingSproutLoot ~= nil
	if urgentEvent and Logic.isStarPriorityTarget(self.Config, urgentEvent.kind, urgentEvent) and not protectingSproutLoot then
		self:SetStatus("Yielding pending loot to star-priority " .. (urgentEvent.kind == "vic" and "Gifted Vicious Bee" or "Supreme Sprout"))
		return nil -- star reports can pre-empt ordinary loot, but never drops from a sprout already popped
	elseif protectingSproutLoot and urgentEvent and Logic.isStarPriorityTarget(self.Config, urgentEvent.kind, urgentEvent) then
		self:SetStatus("Collecting popped sprout loot before switching to star-priority target")
	end
	-- Pending loot is one sub-task with its own limit (SUBTASK_BUDGETS.loot), however many passes it takes.
	local looting = self.PendingEventLoot or self.PendingSproutLoot or self.PendingBossLoot
		or (self.Config.planters and self.PendingPlanterLoot)
	if looting and self.SubTask == nil then
		self.SubTask = "loot"
	elseif not looting and self.SubTask == "loot" then
		self.SubTask = nil
	end
	if self.BlessingOwnChallenge and not self:RefreshBalloonBlessing(generation) then
		return 0.5
	end
	-- Sprout drops are time-sensitive and are the reason for this protection: collect them before
	-- event loot or any queued report can cause a server change.
	if self.PendingSproutLoot and not self:FinishSproutLoot(generation) then
		return 0.5
	end
	if self.PendingEventLoot and not self:FinishEventLoot(generation) then
		return 0.5
	end
	if self.ActiveSprout then
		local active = self.ActiveSprout
		self:TrackMode("sprouts")
		self:FarmSprout(active.object, active.field, active.kind, generation)
		return 0.1
	end
	if self.PendingBossLoot then
		self:TrackMode("bosses")
		if not self:FinishBossLoot(generation) then
			return 0.5
		end
	end
	if self.Config.planters and self.PendingPlanterLoot and not self:FinishPlanterLoot(generation) then
		return 0.5
	end
	return nil
end

-- Fights a target in this server and records the outcome of a searcher report taken for it.
function App:FightTarget(target, generation)
	self:TrackMode(({ vic = "vichop", spr = "sprouts", wnd = "windy", mon = "mondo" })[target.kind])
	self.CurrentField = target.field.Name
	self:AnnounceTarget(target)
	self.ActiveTask = target.kind
	local recordTake = self:TakeFight(target)
	self.ActiveTarget = target
	if target.kind == "vic" then
		local ok, failure = xpcall(function()
			self:FightVicious(target.object, target.field, target.level, target.gifted, generation, target.thorn)
		end, debug.traceback)
		-- Always clear the combat/deferral marker, including when a movement or game call errors.
		self.ViciousCombatStarted = nil
		self.StarDeferredForVicious = nil
		if not ok then
			error(failure, 0)
		end
	elseif target.kind == "spr" then
		self:FarmSprout(target.object, target.field, target.rarity, generation)
	elseif target.kind == "wnd" then
		self:FightWindy(target.object, target.field, target.level, generation)
	else
		self:FightMondo(target.object, target.field, generation)
	end
	self.ActiveTask, self.ActiveTarget = nil, nil
	if self.ArrivalLock and self.ArrivalLock.object == target.object then
		self.ArrivalLock = nil
	end
	recordTake()
end

-- Hops to a searcher's report. Records how long reports waited in this server before the main left for
-- one (plan target: under 30 s), from the first loop pass that saw a matching report to this hop.
function App:TakeReport(event, generation)
	-- A Vicious find can be shared by two main accounts through the private pair-key channel.
	if event.kind == "vic" and Backend:PairEnabled() then
		if event.pair == true then
			Backend:PairAccept(event)
		else
			event = Backend:PairSendIntent(event)
		end
	end
	-- A searcher holding a slot in a full server leaves when it sees our take message.
	self.ForceNextReport = false
	self.HopHold = event.hold == true
	self.Stats.take = { job = event.job, kind = event.kind, reported = event.last, sent = os.time(), room = self.Config.room,
		lvl = event.lvl, gifted = event.gifted or nil, field = event.field,
		pair = event.pair == true or nil, pairTargetId = event.pairTargetId, pairPartnerUserId = event.pairPartnerUserId }
	if self.ReportWaitingSince then
		local takes = type(self.Stats.s.takes) == "table" and self.Stats.s.takes or {}
		takes.waitsum = Logic.number(takes.waitsum, 0, 0) + math.floor(os.clock() - self.ReportWaitingSince + 0.5)
		takes.waits = Logic.number(takes.waits, 0, 0) + 1
		self.Stats.s.takes = takes
		self.ReportWaitingSince = nil
	end
	self:Hop(generation, event.job)
	-- Still here: the hop was put off or failed (a failed join is counted inside Hop).
	if event.pair and event.pairTargetId and game.JobId == self.Job then
		Backend:PairRelease(event.pairTargetId, "hop-not-started")
	end
	self.Stats.take = nil
	self.HopHold = nil
end

-- Nothing to do here and no report: wait for searchers, or look in another server.
function App:WaitOrHopAlone(generation)
	local usesSearchers = self.Config.donthop and not self.Config.nobackend
	if usesSearchers and (Backend:SearchersActive() or os.clock() - self.ServerArrived < 15) then
		self:SetStatus("Waiting for searcher reports")
	elseif #self:EnabledModes() > 0 and os.clock() - self.ServerArrived >= 2 then
		-- With "No hop" on but no searcher checking in for 2 minutes (not running, wrong room
		-- key), waiting would never find anything: look in other servers until searchers return.
		self:SetStatus(
			usesSearchers and "No searchers are reporting. Looking in another server myself"
				or "No matching target. Looking in another server"
		)
		-- A Main marks the server as seen in its lease request; a Solo account still posts it.
		if not usesSearchers and not self.Config.nobackend then
			task.spawn(function()
				pcall(Backend.Publish, Backend, { t = "seen", job = self.Job, by = Player.Name })
			end)
		end
		self:Hop(generation, nil, usesSearchers)
	else
		self:SetStatus("Waiting for " .. self:ModeLabel())
	end
end

-- After the hive is claimed, verify the exact reported Vicious Bee in this server.
-- A low-health or missing target is recorded as rejected so the scheduler can take the next searcher report.
function App:ValidateArrivedVicious(generation)
	local take = self.Take
	if not take or take.kind ~= "vic" then
		return true
	end
	local deadline = os.clock() + VICIOUS_ARRIVAL_FIND_SECONDS
	local monster, field, level, gifted, humanoid
	repeat
		if not self:IsRunning(generation) then
			return false
		end
		monster, field, level, gifted, humanoid = self:FindReportedVicious(take)
		local healthReady = humanoid and humanoid.Health > 0
		local maxHealthReady = self.Config.vicHealthCheck ~= true or (humanoid and humanoid.MaxHealth > 0)
		if monster and healthReady and maxHealthReady then
			break
		end
		task.wait(0.2)
	until os.clock() >= deadline

	if not monster or not humanoid or not monster.Parent or humanoid.Health <= 0 then
		self.ForceNextReport = true
		self.Room.skipped = self.Room.skipped or {}
		self.Room.skipped[self.Job] = os.time()
		self:SetStatus("Reported Vicious Bee is not alive here; checking the next report")
		self:Log(("Rejected Vicious report: level %s%s was not found alive after the hive claim"):format(
			tostring(take.lvl or "?"), take.gifted and " gifted" or ""))
		self:NoteTake("gone")
		return false
	end

	local healthPercent
	if humanoid.MaxHealth > 0 then
		healthPercent = math.clamp(humanoid.Health / humanoid.MaxHealth * 100, 0, 100)
	end
	if self.Config.vicHealthCheck == true then
		local threshold = Logic.number(self.Config.vicMinHealthPercent, 50, 0, 100)
		if healthPercent == nil or healthPercent <= threshold then
			self.Completed[monster] = true
			self.ForceNextReport = true
			self.Room.skipped = self.Room.skipped or {}
			self.Room.skipped[self.Job] = os.time()
			self:SetStatus(("Skipping level %d Vicious Bee (%.0f%% health; minimum %.0f%%)"):format(
				level, healthPercent or 0, threshold))
			self:Log(("Rejected Vicious report: level %d%s had %.0f%% health (required above %.0f%%)"):format(
				level, gifted and " gifted" or "", healthPercent or 0, threshold))
			self:NoteTake("lowhealth")
			return false
		end
	end

	self.ArrivalLock = {
		object = monster, field = field, level = level, gifted = gifted,
		job = self.Job, acceptedAt = os.clock(), healthPercent = healthPercent,
	}
	self.ForceNextReport = false
	self:SetStatus(("Accepted level %d Vicious Bee (%s health)"):format(level, healthPercent and ("%.0f%%"):format(healthPercent) or "check disabled"))
	self:Log(("Accepted reported Vicious Bee: level %d%s%s"):format(
		level, gifted and " gifted" or "", healthPercent and (" at %.0f%% health"):format(healthPercent) or ""))
	return true
end

-- Steps every run starts with in a new server: wait for the game data, pick up a report taken before the
-- teleport, and leave at once if matchmaking put us back somewhere just visited. False when the data never came.
function App:ArriveRun(generation)
	if not self:WaitGameData(generation) then
		return false
	end
	self:ArriveTake()
	if self.RepeatArrival then
		self.RepeatArrival = false
		self:BounceRepeat(generation)
	end
	-- Claim an available hive as soon as the map and character are ready. Previously an idle
	-- Main could sit in WaitOrHopAlone's 15 s searcher grace period without claiming its slot.
	if self:IsRunning(generation) and not self.Hopping and not self:OwnHive() then
		self:SetStatus("Claiming hive on arrival")
		if not self:ClaimHive(generation) and self:IsRunning(generation) then
			self:Log("No hive was claimed on arrival; the scheduler will retry when a target needs one")
		end
	end
	if self:IsRunning(generation) and not self.Hopping and self:OwnHive()
		and self.Take and self.Take.kind == "vic" then
		self:ValidateArrivedVicious(generation)
	end
	return true
end

-- The farm loop (PLAN.md "Main v3 scheduler"): one task at a time, picked by Logic.pickTask, each in its own
-- thread so the watchdog can cancel it and clean up without restarting the whole loop.
local RECORDED_TASKS = { loot = true, sprout = true, fight = true, chores = true, bosses = true, report = true }
local TASK_RECORD_SECONDS = 600

-- What the scheduler sees right now (the inputs of Logic.pickTask), plus the target and report it saw.
-- R9: seconds run and seconds spent waiting for searcher reports, for the dashboard's searcher advice.
function App:CountRunTime()
	local now = os.clock()
	local elapsed = math.min(now - (self.RunClockAt or now), 5)
	self.RunClockAt = now
	if elapsed <= 0 then
		return
	end
	local idle = self.Status == "Waiting for searcher reports"
	self.RunCarry = (self.RunCarry or 0) + elapsed
	self.IdleCarry = (self.IdleCarry or 0) + (idle and elapsed or 0)
	if self.RunCarry >= 1 then
		local takes = type(self.Stats.s.takes) == "table" and self.Stats.s.takes or {}
		local run, waited = math.floor(self.RunCarry), math.floor(self.IdleCarry)
		takes.runsum = Logic.number(takes.runsum, 0, 0) + run
		takes.idlesum = Logic.number(takes.idlesum, 0, 0) + waited
		self.RunCarry, self.IdleCarry = self.RunCarry - run, self.IdleCarry - waited
		self.Stats.s.takes = takes
	end
end

function App:SchedulerState(ran)
	self:CountRunTime()
	if os.clock() >= (self.NextStingerCheck or 0) then
		self.NextStingerCheck = os.clock() + 5
		self:ReconcileStingers()
	end
	if os.clock() >= (self.NextPerformancePrune or 0) then
		self.NextPerformancePrune = os.clock() + 60
		pcall(self.PrunePerformance, self)
		pcall(self.PruneObjectMaps, self)
	end
	local target = not self.Hopping and not self.ForceNextReport and self:FindTarget() or nil
	local event = not self.Hopping and self.Config.room ~= "" and Backend:NextEvent() or nil
	-- Once a reported Vicious has passed the arrival/health check, finish that fight before
	-- considering numeric reports. The separate star interrupt path remains active in combat.
	if self.ArrivalLock and event and not Logic.isStarPriorityTarget(self.Config, event.kind, event) then
		event = nil
	end
	local targetPriority = target and Logic.targetPriority(self.Config, target.kind, target) or 0
	local activeSproutPriority = self.ActiveSprout and Logic.targetPriority(self.Config, "spr", { rarity = self.ActiveSprout.kind }) or 0
	-- A paired Vicious report is a coordination commitment: after the current protected task
	-- finishes, it outranks ordinary local targets so the partner does not drift to another bee.
	-- Explicit star targets retain their higher 1,000,000 priority.
	local eventPriority = event and (event.pair == true and 999999 or Logic.targetPriority(self.Config, event.kind, event)) or 0
	local eventStar = event ~= nil and Logic.isStarPriorityTarget(self.Config, event.kind, event)
	if event and not self.ReportWaitingSince then
		self.ReportWaitingSince = os.clock()
	elseif not event and not target then
		self.ReportWaitingSince = nil
	end
	local now = os.time()
	local last = Logic.number(self.Stats.lastRoutineCheck, now, 0, now)
	self.Stats.lastRoutineCheck = last
	local looting = self.PendingEventLoot or self.PendingSproutLoot or self.PendingBossLoot
		or (self.Config.planters and self.PendingPlanterLoot)
	if not looting and self.SubTask == "loot" then
		self.SubTask = nil -- loot finished: its limit stops counting (the loot task itself only runs while some is left)
	end
	local loot = self.BlessingOwnChallenge or looting
	return {
		hopping = self.Hopping, loot = loot ~= nil and loot ~= false,
		sproutLoot = self.PendingSproutLoot ~= nil, sprout = self.ActiveSprout ~= nil,
		target = target and target.kind, targetPriority = targetPriority, activeSproutPriority = activeSproutPriority,
		ownHive = target ~= nil and self:OwnHive(),
		looking = self.Take ~= nil and os.clock() - self.Take.arrived < TAKE_LOOK_SECONDS,
		event = event and event.kind, eventPriority = eventPriority, eventStar = eventStar,
		forceReport = self.ForceNextReport == true,
		routineDue = now - last >= ROUTINE_INTERVAL or self:PlanterGlitterDue(),
		choresRan = ran.chores, bossesRan = ran.bosses, targetInfo = target, eventInfo = event,
	}
end

-- Runs one picked task in its own thread and waits for it. Returns how long to wait before the next pick.
function App:RunPicked(kind, state, generation, ran)
	if kind == "wait" then
		return 0.25
	elseif kind == "look" then
		self:SetStatus("Looking for the reported " .. (TAKE_LABELS[self.Take.kind] or "target"))
		return 0.5
	end
	local pause = 0.5
	self:RunTask(kind, generation, function()
		if kind == "loot" or kind == "sprout" then
			pause = self:PendingWorkPause(generation) or 0
		elseif kind == "claim" then
			if self:ClaimHive(generation) then
				if self.Take and self.Take.kind == "vic" and not self.ArrivalLock then
					self:ValidateArrivedVicious(generation)
				end
				pause = 0
			elseif self:IsRunning(generation) then
				if self.Take and self.Take.pair then Backend:PairRelease(self.Take.pairTargetId, "no-hive") end
				self:SetStatus("Found a target but no hive is available")
				self:Hop(generation, nil, nil, true)
				pause = 2
			end
		elseif kind == "chores" then
			ran.chores = self:RunMaintenance(generation, state.event == nil) or nil
			pause = ran.chores and 0 or 0.5
		elseif kind == "bosses" then
			self.ActiveTask = "bosses"
			self:TrackMode("bosses")
			ran.bosses = self:ManageBosses(generation, function()
				return self.Config.room ~= "" and Backend:NextEvent() ~= nil
			end) ~= false or nil
			self.ActiveTask = nil
			self:TrackMode(self:EffectiveMode())
			pause = ran.bosses and 0 or 0.5
		elseif kind == "fight" then
			self:FightTarget(state.targetInfo, generation)
		elseif kind == "report" then
			self:TakeReport(state.eventInfo, generation)
		else
			self:CheckTakeGone()
			self:WaitOrHopAlone(generation)
		end
	end)
	if kind == "fight" or kind == "report" or kind == "idle" then
		ran.chores, ran.bosses = nil, nil -- the next round gives chores and bosses their turn again
	end
	return pause
end

-- One task in its own thread (stage 2), with a small saved record of it (stage 3) so a reload in the same server
-- knows what was running. Waits until the task ends, the watchdog cancels it, or the run stops. An error in the
-- task is raised again here, so the run's error recovery sees it as before.
function App:RunTask(kind, generation, work)
	local record = RECORDED_TASKS[kind] and { kind = kind, job = self.Job, at = os.time() } or nil
	if record then
		self.Stats.task = record
	end
	local done, failure = false, nil
	local thread = task.spawn(function()
		-- Registered before the work's first yield: a hop inside it must already see itself as the task (App:Hop).
		self.TaskThread, self.TaskKind = coroutine.running(), kind
		local ok, message = xpcall(work, debug.traceback)
		failure, done = not ok and message or nil, true
	end)
	while not done and self.TaskThread == thread and self:IsRunning(generation) do
		task.wait(0.1)
	end
	if self.TaskThread == thread then
		self.TaskThread, self.TaskKind = nil, nil
	end
	if not done then
		pcall(task.cancel, thread)
	end
	if record and self.Stats.task == record then
		self.Stats.task = nil
	end
	if failure then
		error(failure, 0)
	end
end

-- Cancels the running task's thread and undoes what it may have left behind: movement, the platform or boss ramp,
-- conversion, walk speed, a hop in progress. The scheduler then picks the next task; nothing restarts.
function App:CancelTask(kind)
	local thread = self.TaskThread
	self.TaskThread, self.TaskKind = nil, nil
	if thread and thread ~= coroutine.running() then
		pcall(task.cancel, thread)
	end
	self.ActiveTask, self.ActiveTarget, self.SubTask, self.DiggingSprout = nil, nil, nil, nil
	self.ArrivalLock = nil
	self.ForceNextReport = false
	self.BlessingBusy = false -- set only while the blessing step runs; left set, every later hop would wait for it
	self:CancelMovement()
	if self.Converting then
		self:StopConversion()
	end
	local _, humanoid = self:Character()
	self:ApplyWalkSpeed(humanoid)
	if kind == "hop" or self.Hopping then
		self.Hopping, self.HopHold = false, nil
		self.Stats.take = nil -- the report this hop was for: we never left, so the next server must not count it
		pcall(Services.TeleportService.TeleportCancel, Services.TeleportService)
	end
	self.Stats.task = nil
end

-- Stage 3: a reload in the same server (update, previous-build fallback) finds the record of the task that was
-- running. A live target or pending work is picked again by the scheduler, so the record only explains the restart
-- and is dropped; one from another server or older than 10 minutes is dropped silently.
function App:ResumeTaskRecord()
	local record = self.Stats.task
	self.Stats.task = nil
	if type(record) == "table" and record.job == self.Job and type(record.at) == "number"
		and os.time() - record.at >= 0 and os.time() - record.at < TASK_RECORD_SECONDS then
		self:Log(("Reloaded during %s; picking up where it left off"):format(tostring(record.kind)))
	end
end

function App:RunScheduled(generation)
	if not self:ArriveRun(generation) then
		return
	end
	-- Do one planter/harvest/plant scan immediately after the first successful execution in this
	-- server. The regular maintenance cadence and five-second NextPlanterCheck gate remain unchanged.
	if self.Config.planters or self.Config.pl.glitterExisting == true then
		self.NextPlanterCheck = 0
		self.ActiveTask = "planters"
		local function reportReady()
			return self.Config.room ~= "" and Backend:NextEvent() ~= nil
		end
		local ok, result = xpcall(self.ManagePlanters, debug.traceback, self, generation, reportReady)
		self.ActiveTask = nil
		if not ok then
			self:Log("Initial planter pass failed: " .. tostring(result))
			self:PlanterProblem("Initial planter pass failed; retrying on the normal schedule")
		end
	end
	self:ResumeTaskRecord()
	local ran = {}
	while self:IsRunning(generation) do
		self:ApplyPendingRoom()
		self:TrackMode(self:EffectiveMode())
		local state = self:SchedulerState(ran)
		local pause = self:RunPicked(Logic.pickTask(state), state, generation, ran)
		if pause > 0 then
			task.wait(pause)
		end
	end
end

function App:ResumeSavedRun(timestamp)
	if timestamp > 0 then
		if not self.Config.autoresume then
			self:Log("Saved run paused because auto-resume is disabled")
		elseif os.time() - timestamp >= 900 then
			self:Log("Saved run paused because its resume marker expired")
		else
			return self:Start()
		end
	else
		local stop = self.Stats.lastStop
		if type(stop) == "table" and type(stop.at) == "number" and type(stop.cause) == "string" then
			local age = os.time() - stop.at
			if age >= 0 and age < 900 then
				self:Log(("Last stop (%ds ago): %s"):format(age, stop.cause:sub(1, 160)))
			end
		end
	end
	return false
end

function App:Start()
	if self.Running or not self:OwnsClient() then
		return false
	end
	self:EnsureSession()
	self.Running, self.Hopping = true, false
	self.Generation += 1
	self.ActiveClock, self.ServerArrived = os.clock(), os.clock()
	self.ActiveMode = self:EffectiveMode()
	local generation = self.Generation
	self:SetStatus("Starting " .. self:ModeLabel())
	self:Save()
	self:RefreshControls()
	self.FarmWorker = task.spawn(function()
		while self:IsRunning(generation) do
			local ok, message = xpcall(self.RunScheduled, debug.traceback, self, generation)
			if not self:IsRunning(generation) then
				break
			end
			self:CancelMovement()
				if not ok then
				self.ActiveTask, self.DiggingSprout = nil, nil
				self:SetStatus("Recovering from an error")
				self:Log(message)
				self:Write(self.Prefix .. ".error.txt", self:DiagnosticText(message), true)
			end
			task.wait(5)
		end
	end)
	task.spawn(function()
		self:Watchdog(generation)
	end)
	return true
end

-- Longest time each task may run before it is cancelled (v3 plan: hard budgets). A sprout keeps its
-- own 20-minute give-up rule, so its budget sits just above it. Vicious and Mondo get 10 minutes (2.15.13):
-- travel, a high-level fight and the loot used to run past 300 / 420 s and be cut off mid-fight; a real stall
-- is still caught by NO_PROGRESS_SECONDS.
local TASK_BUDGETS = {
	vic = 600, wnd = 900, mon = 600, spr = SPROUT_GIVE_UP_SECONDS + 120,
	bosses = 900, planters = 300, conversion = 600,
}
-- Steps inside or between tasks with their own limit (self.SubTask): collecting pending loot, and getting Baby Love
-- before a boss. Loot is 300 s: each loot retries 3 times and a sprout pickup window can run 55 s (2.15.13), so
-- this catches a hang, not slow loot.
-- Baby Love farms for at most 120 s after reaching its field, so 150 s leaves time to walk there.
local SUBTASK_BUDGETS = { loot = 300, babylove = 150 }

-- The last problem, with the log lines before it, for the dashboard card ("Last problem"), so users
-- never need to describe what happened. Log lines are already scrubbed of keys by App:Log.
function App:NoteIssue(text)
	self:Log(text)
	local lines = {}
	for index = 1, math.min(12, #(self.Logs or {})) do
		lines[index] = self.Logs[index]:sub(1, 200)
	end
	self.Stats.issue = { at = os.time(), text = self:DiagnosticText(text):sub(1, 200), log = lines }
end

-- Cancels a task that ran over its budget: drops its target and pending loot so it is not picked again, then
-- cancels the task's thread and cleans up after it.
function App:CancelStuckTask(kind, seconds, why)
	self.Stats.s.cancels = Logic.number(self.Stats.s.cancels, 0, 0) + 1
	self:NoteIssue(("Gave up on %s after %d s (%s)"):format(kind, math.floor(seconds), why or "over its time limit"))
	local target = self.ActiveTarget
	if target and target.object then
		self.Completed[target.object] = true
	end
	if kind == "spr" then
		if self.ActiveSprout and self.ActiveSprout.object then
			self.Completed[self.ActiveSprout.object] = true
		end
		self.ActiveSprout, self.PendingSproutLoot = nil, nil
	elseif kind == "wnd" or kind == "mon" then
		self.PendingEventLoot = nil
	elseif kind == "bosses" then
		self.PendingBossLoot = nil
		self:BackoffFail("bosses")
	elseif kind == "planters" then
		self.PendingPlanterLoot = nil
		self:BackoffFail("planters")
	elseif kind == "conversion" then
		self:BackoffFail("conversion")
	elseif kind == "loot" then
		local sprout = self.PendingSproutLoot
		if sprout and sprout.object then
			self.Completed[sprout.object] = true
		end
		self.PendingSproutLoot, self.PendingEventLoot, self.PendingBossLoot, self.PendingPlanterLoot = nil, nil, nil, nil
	elseif kind == "babylove" then
		self:BackoffFail("bosses")
	end
	if self.Take and kind ~= "hop" then
		self:NoteTake("timeout")
	end
	self.ActiveTarget, self.SubTask = nil, nil
	self:CancelTask(kind) -- just this task: the loop picks the next one
end

-- Longest a task may go without any sign of progress before it is cancelled (v3 scheduler stage 1).
-- Bosses are left to their budget: waiting for a spawn or a Baby Love prep looks idle. Windy gets 180 s:
-- waiting at its cloud for the bee to appear is still with no target health to watch.
local NO_PROGRESS_SECONDS = { vic = 90, wnd = 180, mon = 90, spr = 120, planters = 60, conversion = 90 }

-- A short text that changes whenever the current task does something: the character moved 5 studs,
-- the target lost or regained health, pollen or honey changed. Equal texts mean no progress.
function App:ProgressSignature()
	local _, _, root = self:Character()
	local position = root and root.Position
	local core = Player:FindFirstChild("CoreStats")
	local pollen = core and core:FindFirstChild("Pollen")
	local honey = core and core:FindFirstChild("Honey")
	local target = self.ActiveTarget or self.ActiveSprout
	local object = type(target) == "table" and target.object
	local humanoid = typeof(object) == "Instance" and object:FindFirstChildOfClass("Humanoid")
	return ("%s|%s|%s|%s|%s|%s"):format(
		position and math.floor(position.X / 5) or "-",
		position and math.floor(position.Y / 5) or "-",
		position and math.floor(position.Z / 5) or "-",
		pollen and pollen.Value or "-",
		honey and honey.Value or "-",
		humanoid and math.floor(humanoid.Health) or "-"
	)
end

-- Report once per minute when a task and its work counters stay unchanged for five minutes, and
-- cancel a task that runs over its budget or shows no progress for its NO_PROGRESS_SECONDS.
local STUCK_SECONDS = 300
function App:Watchdog(generation)
	local previousKey, previousProgress, since = nil, nil, os.clock()
	local signature = nil
	local watch = { taskSince = os.clock(), movedAt = os.clock(), subSince = os.clock(), hopSince = os.clock() }
	while self:IsRunning(generation) do
		task.wait(10)
		if not self:IsRunning(generation) then
			break
		end
		local now = os.clock()
		if self.ActiveTask ~= watch.task then
			watch.task, watch.taskSince, watch.movedAt = self.ActiveTask, now, now
		end
		if self.SubTask ~= watch.sub then
			watch.sub, watch.subSince = self.SubTask, now
		end
		if (self.Hopping == true) ~= (watch.hopping == true) then
			watch.hopping, watch.hopSince = self.Hopping == true, now
		end
		local current = self:ProgressSignature()
		if current ~= signature or self.Hopping then
			signature, watch.movedAt = current, now
		end
		local overKind, seconds, why = self:OverLimit(watch, now)
		if overKind then
			self:CancelStuckTask(overKind, seconds, why)
			watch.task, watch.sub, watch.hopping = nil, nil, nil
		end
		local session = self.Stats and self.Stats.s or {}
		local progress = (session.kills or 0) + (session.sprouts or 0) + (session.tokens or 0)
			+ (session.windy or 0) + (session.mondo or 0) + (session.planters or 0)
		local key = ("%s|%s|%s"):format(tostring(self.Status), tostring(self.ActiveTask), tostring(self.Job))
		now = os.clock()
		local waiting = self.ActiveTask == nil and self.Status == "Waiting for searcher reports"
		if waiting or key ~= previousKey or progress ~= previousProgress then
			previousKey, previousProgress, since, self.Stuck = key, progress, now, nil
		elseif now - since >= STUCK_SECONDS then
			local minutes = math.floor((now - since) / 60)
			if self.Stuck ~= minutes then
				self.Stuck = minutes
				local line = ("Stuck in \"%s\" (task %s) for %d min"):format(tostring(self.Status), tostring(self.ActiveTask), minutes)
				if minutes == math.floor(STUCK_SECONDS / 60) then
					self:NoteIssue(line)
				else
					self:Log(line)
				end
			end
		end
	end
	if self.Generation == generation or not self.Running then
		self.Stuck = nil
	end
end

-- The first limit the watched work is over, as kind, seconds and reason; nil when none. While hopping only the hop
-- limit applies (from the measured hop time, Logic.hopLimit); otherwise the task's budget, its no-progress limit,
-- then the sub-task's budget.
function App:OverLimit(watch, now)
	if watch.hopping then
		local takes = type(self.Stats.s.takes) == "table" and self.Stats.s.takes or {}
		local limit = Logic.hopLimit(takes.hopsum, takes.hops)
		if now - watch.hopSince > limit then
			return "hop", now - watch.hopSince, ("hop over its %d s limit"):format(limit)
		end
		return nil
	end
	local budget = watch.task and TASK_BUDGETS[watch.task]
	if budget and now - watch.taskSince > budget then
		return watch.task, now - watch.taskSince
	end
	local idleLimit = watch.task and NO_PROGRESS_SECONDS[watch.task]
	if idleLimit and now - watch.movedAt > idleLimit then
		return watch.task, now - watch.taskSince, ("no progress for %d s"):format(idleLimit)
	end
	local subBudget = watch.sub and SUBTASK_BUDGETS[watch.sub]
	if subBudget and now - watch.subSince > subBudget then
		return watch.sub, now - watch.subSince
	end
	return nil
end

function App:Stop(reason)
	if not self.Config then
		return
	end
	if self.Running then
		local cause = self:DiagnosticText(reason or "stop requested without a reason"):sub(1, 160)
		self.Stats.lastStop = { at = os.time(), cause = cause }
		self:Log("Stopping: " .. cause)
	end
	self:Save()
	self.Running, self.Hopping, self.Stuck = false, false, nil
	self.DiggingSprout = nil
	self.Generation += 1
	self:CancelMovement()
	local _, humanoid = self:Character()
	self:ApplyWalkSpeed(humanoid)
	if self.Converting then
		self:StopConversion()
	end
	if self.FarmWorker and self.FarmWorker ~= coroutine.running() then
		pcall(task.cancel, self.FarmWorker)
	end
	if self.TaskThread and self.TaskThread ~= coroutine.running() then
		pcall(task.cancel, self.TaskThread) -- the scheduler's task runs in its own thread
	end
	self.FarmWorker, self.TaskThread, self.TaskKind, self.SubTask = nil, nil, nil, nil
	self.ActiveTask, self.BlessingBusy = nil, false
	pcall(Services.TeleportService.TeleportCancel, Services.TeleportService)
	self:Save()
	self:SetStatus("Stopped")
	self:RefreshControls()
end

function App:Unload(reason)
	if not self.Alive then
		return
	end
	local stopped, stopError = pcall(self.Stop, self, reason or "instance unloaded")
	self.Running, self.Hopping, self.Alive = false, false, false
	self.Generation += 1
	if not stopped then
		pcall(self.Log, self, "Unload cleanup: " .. tostring(stopError))
	end
	for _, connection in ipairs(self.Connections) do
		pcall(connection.Disconnect, connection)
	end
	if self.FarmWorker and self.FarmWorker ~= coroutine.running() then
		pcall(task.cancel, self.FarmWorker)
	end
	self.FarmWorker = nil
	for _, worker in ipairs(self.Workers) do
		if worker ~= coroutine.running() then
			pcall(task.cancel, worker)
		end
	end
	table.clear(self.HttpWorkers) -- requests in flight finish on their own (App:HTTP); cancelling them crashes some executors
	if self.PartAdded then
		pcall(self.PartAdded.Disconnect, self.PartAdded)
	end
	if self.PartRemoved then
		pcall(self.PartRemoved.Disconnect, self.PartRemoved)
	end
	pcall(self.CancelMovement, self)
	pcall(self.RestorePerformance, self)
	pcall(self.RestoreWalkMass, self)
	local _, humanoid = self:Character()
	pcall(self.ApplyWalkSpeed, self, humanoid)
	if self.UI and self.UI.Gui then
		pcall(self.UI.Gui.Destroy, self.UI.Gui)
	end
	if Environment.BubbleHop == self then
		Environment.BubbleHop = nil
		Environment._bhkill, Environment._bhrescue = nil, nil
	end
end

-- Debug snapshot for agents and tools: getgenv().BubbleHop:Inspect() over MCP. Not called by the script.
function App:Inspect()
	local _, humanoid, root = self:Character()
	local planters, planterSupport = self:OwnedPlanters()
	return {
		version = self.Version,
		running = self.Running,
		generation = self.Generation,
		status = self.Status,
		job = self.Job,
		bees = self:BeeCount(),
		hive = self:OwnHive() ~= nil,
		position = root and tostring(root.Position),
		health = humanoid and humanoid.Health,
		stingers = self:Inventory().Stinger,
		kills = self.Stats.s.kills,
		gained = self.Stats.s.stingers,
		bootReady = self.BootReady,
		queue = QueueTeleport ~= nil,
		planters = #planters,
		planterSupport = planterSupport,
		backendRole = Backend:Role(),
		dashboardEnabled = self.Config.dashboard,
		relayEnabled = self.Config.room ~= "",
	}
end

function App:CharacterParts(character)
	if self.PartCharacter ~= character then
		self:RestoreWalkMass()
		if self.PartAdded then
			self.PartAdded:Disconnect()
		end
		if self.PartRemoved then
			self.PartRemoved:Disconnect()
		end
		local parts = {}
		self.PartCharacter, self.Parts = character, parts
		local function add(part)
			if part:IsA("BasePart") then
				parts[part] = true
			end
		end
		for _, part in ipairs(character:GetDescendants()) do
			add(part)
		end
		self.PartAdded = character.DescendantAdded:Connect(add)
		self.PartRemoved = character.DescendantRemoving:Connect(function(part)
			self:RestoreWalkMass(part)
			parts[part] = nil
			if self.Collision[part] ~= nil then
				part.CanCollide = self.Collision[part]
				self.Collision[part] = nil
			end
		end)
	end
	return self.Parts
end

function App:RestoreWalkMass(part)
	for object, state in pairs(self.WalkMassChanges or {}) do
		if not part or part == object then
			pcall(function()
				if object.CustomPhysicalProperties == state.applied then
					object.CustomPhysicalProperties = state.original
				end
			end)
			self.WalkMassChanges[object] = nil
		end
	end
end

function App:ApplyWalkMass(character, enabled)
	-- Preserve the avatar's normal physical properties.
	self:RestoreWalkMass()
end

function App:ApplyWalkSpeed(humanoid)
	-- WalkSpeed is left under the game's control, including legitimate buffs/status effects.
	self:RestoreWalkMass()
	if self.SpeedHumanoid and self.SpeedHumanoid ~= humanoid and self.BaseWalkSpeed then
		local previous = self.SpeedHumanoid
		if previous.Parent and previous.Health > 0 and self.AppliedWalkSpeed
			and math.abs(previous.WalkSpeed - self.AppliedWalkSpeed) <= 0.01 then
			previous.WalkSpeed = self.BaseWalkSpeed
		end
	end
	if self.SpeedHumanoid == humanoid and humanoid and self.BaseWalkSpeed and self.AppliedWalkSpeed
		and math.abs(humanoid.WalkSpeed - self.AppliedWalkSpeed) <= 0.01 then
		humanoid.WalkSpeed = self.BaseWalkSpeed
	end
	self.SpeedHumanoid, self.BaseWalkSpeed, self.AppliedWalkSpeed = nil, nil, nil
end

-- Background loops: the sprout collector, UI and save, room polls, heartbeat, dashboard polls.
function App:StartWorkers()
	table.insert(
		self.Workers,
		task.spawn(function()
			while self:OwnsClient() do
				if self.Running and not self.Hopping and not self.Converting and self.DiggingSprout then
					local ok, message = pcall(self.Dig, self)
					if not ok then
						self:Log("Collector failed " .. tostring(message))
					end
				end
				task.wait(self.Config.clickrate)
			end
		end)
	)
	table.insert(
		self.Workers,
		task.spawn(function()
			local nextExistingScan = 0
			while self:OwnsClient() do
				local ok, message = pcall(function()
					self:UpdateUI()
					if os.clock() - self.LastSave >= 10 then
						self:Save()
					end
					if self.Running then
						-- Re-scan existing planters until the owned-planter table is available, then keep
						-- the queue synchronized without moving the character from this background worker.
						if self.Config.pl.glitterExisting == true and os.clock() >= nextExistingScan then
							self:ScanExistingPlantersForGlitter()
							nextExistingScan = os.clock() + 5
						end
						-- The scheduler only starts the Glitter task when a safe chores turn is available.
						-- Resetting the routine marker at cooldown expiry avoids waiting for the normal 10-minute turn.
						if self:PlanterGlitterPending() and self:GlitterCooldownRemaining() <= 0 then
							self.Stats.lastRoutineCheck = 0
						end
						self:MaybeSendPlanterStatusWebhook()
					end
				end)
				if not ok then
					self:Log("UI/planter monitor failed " .. tostring(message))
				end
				task.wait(1)
			end
		end)
	)
	table.insert(
		self.Workers,
		task.spawn(function()
			while self:OwnsClient() do
				local ok, message = pcall(Backend.PollRoom, Backend)
				if not ok then
					self:Log("Room adapter failed " .. tostring(message))
				end
				task.wait(0.25)
			end
		end)
	)
	table.insert(
		self.Workers,
		task.spawn(Backend.HeartbeatLoop, Backend)
	)
	table.insert(
		self.Workers,
		task.spawn(function()
			while self:OwnsClient() do
				local ok, message = pcall(Backend.PollPair, Backend)
				if not ok then self:Log("Pair adapter failed " .. tostring(message)) end
				task.wait(0.25)
			end
		end)
	)
	table.insert(
		self.Workers,
		task.spawn(Backend.PairHeartbeatLoop, Backend)
	)
	table.insert(
		self.Workers,
		task.spawn(function()
			while self:OwnsClient() do
				local ok, message = pcall(function()
					Backend:PollDashboard()
					if self.Running then
						self:Report(true)
					end
				end)
				if not ok then
					self:Log("Dashboard adapter failed " .. tostring(message))
				end
				task.wait(1)
			end
		end)
	)
end

function App:Maintenance()
	self:Connect(Services.RunService.PreSimulation, function()
		local character, humanoid = self:Character()
		if not character then
			return
		end
		-- Character collision stays enabled so movement obeys normal game physics.
		self:ApplyWalkSpeed(humanoid)
	end)
	self:Connect(Player.CharacterAdded, function(character)
		self.SprinklerField = nil
		self.SpeedHumanoid, self.BaseWalkSpeed, self.AppliedWalkSpeed = nil, nil, nil
		self:CharacterParts(character)
	end)
	self:Connect(Player.Idled, function()
		pcall(function()
			Services.VirtualUser:CaptureController()
			Services.VirtualUser:ClickButton2(Vector2.zero)
		end)
	end)
	self:Connect(Player.OnTeleport, function(state, placeId)
		if not self.Hopping or placeId ~= PLACE_ID then
			return
		end
		if state == Enum.TeleportState.InProgress then
			self.TeleportInProgress = true
		elseif state == Enum.TeleportState.Failed then
			self.TeleportFailed = true
		end
	end)
	self:Connect(Services.TeleportService.TeleportInitFailed, function(player, result, message)
		if player == Player and self.Hopping then
			self.TeleportFailed = true
			self.TeleportFull = self.TeleportFull or Logic.serverFull(result, message)
			self:Log("Teleport failed " .. tostring(message))
		end
	end)
	pcall(function()
		self:Connect(Services.GuiService.ErrorMessageChanged, function(message)
			if
				self.Running
				and message
				and message ~= ""
				and not self.Hopping
				and not Logic.serverFull(nil, message)
			then
				task.spawn(function()
					self:Hop(self.Generation, nil, true)
				end)
			end
		end)
	end)
	-- Visual settings watch only the folders they cover (App:StartVisualWatchers), never every new object in the map.
	local playerGui = Player:FindFirstChild("PlayerGui")
	if playerGui then
		self:Connect(playerGui.ChildAdded, function(object)
			if self.Config.hidegameui and object.Name == "ScreenGui" then
				task.defer(self.SetVisual, self, object, "Enabled", false, true)
			end
		end)
	end

	self:StartWorkers()
end

-- Replace an older instance only after all definitions have loaded successfully.
local resumeBeforeReplacement = tonumber(App:Read(App.Prefix .. ".run", "0", true)) or 0
if Environment.BubbleHop and type(Environment.BubbleHop.Unload) == "function" then
	pcall(Environment.BubbleHop.Unload, Environment.BubbleHop, "instance replaced")
elseif type(Environment._bhkill) == "function" then
	pcall(Environment._bhkill)
end
if Environment.BubbleHopSearcher and type(Environment.BubbleHopSearcher.Stop) == "function" then
	pcall(Environment.BubbleHopSearcher.Stop, Environment.BubbleHopSearcher)
end
Environment.BubbleHop = App
Environment._bhpremium = true
Environment._bhjob = game.JobId
Environment._bhkill = function()
	App:Unload()
end
Environment._bhrescue = function()
	if not App.Running then
		return false
	end
	task.spawn(function()
		App:Hop(App.Generation, nil, true)
	end)
	return true
end
if Environment.queue == nil then
	Environment.queue = true
end

local loaded, loadError = xpcall(function()
	App.StartupReady = false
	App.StartupStage = "settings"
	App:Load()
	App.ResumeTimestamp = resumeBeforeReplacement
	App.StartupStage = "game data"
	if not App:WaitGameStarted() then
		App:Log("The game did not finish loading in 2 minutes; starting anyway")
	end
	local cacheModule = Storage:WaitForChild("ClientStatCache", 30)
	assert(cacheModule, "ClientStatCache is unavailable")
	App.StatCache = require(cacheModule)
	pcall(function()
		App.LocalPlanters = require(Storage.LocalPlanters)
		App.EggTypes = require(Storage.EggTypes).GetTypes()
		App.PlanterTypes = require(Storage.PlanterTypes).GetTypes()
	end)
	App.StartupStage = "capabilities"
	App.MissingCapabilities = Logic.missingCapabilities({
		writefile = writefile, readfile = readfile, isfile = isfile, request = ExecutorRequest,
		queueteleport = QueueTeleport, getupvalues = debug.getupvalues,
	})
	for _, item in ipairs(App.MissingCapabilities) do
		App:Log("Your executor has no " .. item.name .. ": " .. item.effect)
	end
	App.StartupStage = "reload loader"
	App.BootReady = App:EnsureBoot()
	App.StartupStage = "interface"
	UI:Build()
	App.StartupStage = "maintenance"
	App:Maintenance()
	App.StartupStage = "performance"
	local performanceOK, performanceError = pcall(App.ApplyPerformance, App)
	if not performanceOK then
		App:Log("Performance settings skipped: " .. tostring(performanceError))
	end
	App.StartupReady = true
	App.StartupStage = "ready"
	Environment._bhStartupError = nil
	App:Log("BubbleHop " .. App.Version .. " ready")
	App:ResumeSavedRun(App.ResumeTimestamp)
end, debug.traceback)

if not loaded then
	if App.StartupStage == "interface" and App.UIStage then
		App.StartupStage ..= " (" .. App.UIStage .. ")"
	end
	Environment._bhStartupError = { stage = App.StartupStage, message = tostring(loadError) }
	App:Write(App.Prefix .. ".startup-error.txt", App.StartupStage .. "\n" .. tostring(loadError), true)
	warn("[BubbleHop] startup failed at " .. App.StartupStage .. ": " .. tostring(loadError))
	App:Notify("Startup failed. See executor console.")
	local resume = App.Config and App.Config.autoresume and App.ResumeTimestamp
	pcall(App.Unload, App, "startup failed")
	if resume and resume > 0 and os.time() - resume < 900 then
		App:Write(App.Prefix .. ".run", resume, true)
		if App.StartupStage == "game data" then
			pcall(App.RejoinFailedStartup, App)
		end
	end
end

return App
