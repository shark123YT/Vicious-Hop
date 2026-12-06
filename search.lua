getgenv()._bhSearcherRelease = "1.28"
if game.PlaceId ~= 1537690962 then
	return
end
-- Wait for the game to load, but not forever: a join stuck loading still scans what it can and hops.
do
	local started = os.clock()
	while not game:IsLoaded() and os.clock() - started < 60 do
		task.wait(0.5)
	end
end
local Env = getgenv and getgenv() or _G
if type(Env.room_key) ~= "string" or Env.room_key == "" or Env.room_key == "PASTE_MAIN_ROOM_KEY" then
	Env.room_key = "bh_588365383_25d694b5723a498a9a214681"
end
Env.webhook = "" -- Keep the previously exposed webhook disabled.
local Players = game:GetService("Players")
local Http = game:GetService("HttpService")
local Teleport = game:GetService("TeleportService")
local Player = Players.LocalPlayer
while not Player do
	task.wait()
	Player = Players.LocalPlayer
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
local Request = request or http_request or (syn and syn.request)
local Queue = queue_on_teleport or queueonteleport or (syn and syn.queue_on_teleport)
local CLIENT_KEY = "d4cc699732f9386de040210884beeec0f9cf54c44e421e39b351fa8c0da7abf0"
local RELAY = "https://relay.bubblevichop.party"
local URL = "https://raw.githubusercontent.com/shark123YT/Vicious-Hop/main/search.lua"
local VERSION = "1.28"
local SOURCE = "BubbleHop/searcher_source.lua"
local PREFIX = "BubbleHop/searcher-" .. Player.UserId
local FINDING_TTL = 240
local PENDING_LIMIT = 64
local SCAN_FALLBACK_SECONDS = 1.5
local HOLD_SECONDS = 45
local ROOM_SEEN_SECONDS = 1800
local POLL_SECONDS = 10 -- room polls while searching; the backend tracks scanned servers now
local HOLD_CHECK_SECONDS = 3 -- R4: while holding, re-scan this often; a target missing on two checks in a row is reported gone
local HOLD_POLL_SECONDS = 1 -- room polls while holding a slot, so the main's "take" is seen fast
local HEARTBEAT_SECONDS = 30 -- default heartbeat interval; the backend can ask for another with "n"
local HEARTBEAT_FLOOR, HEARTBEAT_CEILING = 15, 120 -- limits on that "n"; 15 is what a watched dashboard asks for (30 on an older backend)
local HEARTBEAT_FOLD_SECONDS = 15 -- a heartbeat due within this long rides in the next lease request
local FOLD_RETRY_SECONDS = 300 -- a lease reply without "hb": the backend predates it, so ask separately for a while
local BATCH_SIZE, BATCH_HOLD_LIMIT = 5, 600 -- servers asked for in one lease, and the longest hold believed
local VISITED_LIMIT, FAILED_LIMIT = 8, 5 -- scanned and unreachable servers reported in the next lease request
local PENDING_FLUSH_SECONDS = 45 -- a finding waits at most this long for a lease request to carry it
local HERE_SECONDS = 60 -- "here" presence is posted at most this often
local REPEAT_WINDOW, REPEAT_BOUNCES = 900, 3 -- matchmaking back into a server visited this recently is hopped out of, this often per 10 min
local HTTP_ATTEMPTS, HTTP_FAIL_LIMIT, HTTP_PAUSE_SECONDS = 2, 5, 60 -- retries, and the pause after failures in a row
local Searcher = {
	Alive = true,
	Running = true,
	Findings = {},
	Pending = {},
	Notified = {},
	Connections = {},
	ScanWatches = {},
	Status = "Starting",
	NextHeartbeat = 0,
	NextPoll = 0,
	Taken = {},
	RoomSeen = {},
}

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

function Searcher:Active()
	return self.Alive and Env.BubbleHopSearcher == self
end

function Searcher:Read(path, fallback)
	if not (isfile and readfile) then
		return fallback
	end
	local ok, value = pcall(function()
		return isfile(path) and Http:JSONDecode(readfile(path)) or fallback
	end)
	return ok and value or fallback
end

function Searcher:Save(path, value)
	local ok = pcall(function()
		writefile(path, Http:JSONEncode(value))
	end)
	return ok
end

local function hostOf(url)
	return tostring(url):match("^%a+://([^/?#]+)") or ""
end

-- Failures in a row are counted per host and kept in the session: the searcher reloads in every server.
function Searcher:HostPaused(host)
	local entry = type(self.Session.breaker) == "table" and self.Session.breaker[host]
	local now = os.time()
	return type(entry) == "table" and type(entry.off) == "number" and entry.off > now and entry.off <= now + HTTP_PAUSE_SECONDS
end

function Searcher:HostOutcome(host, good)
	local all = self.Session.breaker
	if good then
		if type(all) == "table" then
			all[host] = nil
		end
		return
	end
	if type(all) ~= "table" then
		all = {}
		self.Session.breaker = all
	end
	local entry = type(all[host]) == "table" and all[host] or { n = 0 }
	entry.n = (tonumber(entry.n) or 0) + 1
	if entry.n >= HTTP_FAIL_LIMIT then
		entry.off = os.time() + HTTP_PAUSE_SECONDS
	end
	all[host] = entry
end

-- One request attempt: the response (nil when it failed or timed out) and whether it finished at all.
function Searcher:Attempt(options, timeout, untilClock)
	local done, ok, response = false, false, nil
	task.spawn(function()
		ok, response = pcall(Request, options)
		done = true
	end)
	local deadline = math.min(os.clock() + timeout, untilClock)
	while not done and self:Active() and os.clock() < deadline do
		task.wait(0.05)
	end
	if not done then
		-- A timed-out request is left to finish on its own, never cancelled: the executor resumes the request's thread when
		-- the response arrives, and resuming a cancelled thread logs "cannot resume dead coroutine" (and crashed some
		-- executors after a few minutes of timeouts).
		return nil, false
	end
	return ok and response or nil, true
end

-- A retry waits 0.5 to 1.5 times the pause, so searchers that failed together do not retry together.
-- A server's own Retry-After is never undercut.
local function retryPause(base, honoured, untilClock)
	local factor = honoured and 1 + math.random() * 0.5 or 0.5 + math.random()
	return math.min(math.clamp(base, 0.5, 15) * factor, untilClock - os.clock())
end

-- At most two attempts. A 429 is returned as it is, never retried; Retry-After counts only on a 5xx. After five failed
-- calls in a row to a host nothing is sent to it for a minute, except the lease request (exempt).
function Searcher:HTTP(options, attempts, untilClock, attemptTimeout, exempt)
	local host = hostOf(options.Url)
	if not exempt and self:HostPaused(host) then
		return nil
	end
	attempts, untilClock = math.min(attempts or 1, HTTP_ATTEMPTS), untilClock or math.huge
	local tried, result = false, nil
	for attempt = 1, attempts do
		if not self:Active() or os.clock() >= untilClock then
			break
		end
		tried = true
		local response, done = self:Attempt(options, attempt < attempts and attemptTimeout or 8, untilClock)
		if not self:Active() then
			return nil
		end
		local status = type(response) == "table" and response.StatusCode
		if type(status) == "number" and status < 500 then
			result = response
			break
		end
		local after = type(status) == "number" and tonumber((response.Headers or {})["Retry-After"]) or nil
		local pause = retryPause(after or (attemptTimeout and not done and 0.5 or attempt), after ~= nil, untilClock)
		if attempt < attempts and pause > 0 then
			task.wait(pause)
		end
	end
	if tried then
		self:HostOutcome(host, result ~= nil and result.StatusCode ~= 429)
	end
	return result
end

function Searcher:Topic(room)
	if #room <= 48 and room:match("^[%w_%-]+$") then
		return "nh_" .. room
	end
	local first, second = 5381, 52711
	for i = 1, #room do
		local byte = room:byte(i)
		first = (first * 33 + byte) % 4294967296
		second = (second * 31 + byte) % 4294967296
	end
	return ("nh_%08x%08x"):format(first, second)
end

function Searcher:Publish(message, deadline)
	local response = self:HTTP({
		Url = RELAY .. "/" .. self:Topic(self.Room),
		Method = "POST",
		Headers = { ["Content-Type"] = "text/plain", ["X-BubbleHop-Client"] = CLIENT_KEY },
		Body = Http:JSONEncode(message),
	}, 2, deadline)
	return response and response.StatusCode >= 200 and response.StatusCode < 300 or false
end

-- Pair private dashboard counters with the saved room settings without putting the
-- room key in another file. A partially saved pair starts fresh on the next load.
function Searcher:BindReportRoom(saved)
	local session = self.Session
	local sameRoom = type(saved) == "table" and saved.room_key == self.Room
	if not sameRoom then
		session.sproutPolicy, session.sproutPollAt = nil, nil
	end
	local oldScope = sameRoom and saved.reportScope or nil
	local valid = type(oldScope) == "string" and #oldScope > 0 and #oldScope <= 80
	local legacy = sameRoom and saved.reportScope == nil and session.reportScope == nil
	if not legacy and not (valid and session.reportScope == oldScope) then
		session.id, session.commands, session.ack = nil, nil, nil
	end
	session.reportScope = valid and oldScope or Http:GenerateGUID(false)
end

-- These fields describe observed activity only. Dashboard receipts and network state
-- belong to the account and are kept when a new reporting session begins.
function Searcher:RestoreActivity()
	local session, now = self.Session, os.time()
	local last = tonumber(session.lastActive) or tonumber(session.beat) or tonumber(session.started)
	if type(session.id) ~= "string" or session.id == "" or type(session.started) ~= "number"
		or not last or last > now + 60 or now - last >= 3600 then
		session.id, session.started, session.lastActive = Http:GenerateGUID(false), now, now
		session.uptime, session.scan, session.scanVisit = 0, {}, nil
	end
	local function count(value)
		return type(value) == "number" and value >= 0 and value < math.huge and value or 0
	end
	session.uptime = count(session.uptime)
	if type(session.scan) ~= "table" then
		session.scan = {}
	end
	for _, key in ipairs({ "servers", "finds", "handoffs" }) do
		session.scan[key] = math.floor(count(session.scan[key]))
	end
	session.lastActive = math.min(now, tonumber(session.lastActive) or last or now)
	self.StartedClock = os.clock()
end

function Searcher:CheckpointActivity()
	local now = os.clock()
	if self.Running then
		self.Session.uptime += math.max(0, now - self.StartedClock)
		self.Session.lastActive = os.time()
	end
	self.StartedClock = now
end

function Searcher:CountVisit(job, found, handedOff)
	local session = self.Session
	local visit = session.scanVisit
	if type(visit) ~= "table" or visit.job ~= job then
		visit = { job = job }
		session.scanVisit = visit
		session.scan.servers += 1
	end
	if found and not visit.found then
		visit.found = true
		session.scan.finds += 1
	end
	if handedOff and not visit.handedOff then
		visit.handedOff = true
		session.scan.handoffs += 1
	end
end

-- The dashboard status table, sent by the heartbeat and folded into the lease request.
function Searcher:HeartbeatStatus()
	self:CheckpointActivity()
	return {
		on = self.Running,
		status = self.Status,
		mode = "vichop",
		players = #Players:GetPlayers(),
		job = game.JobId,
		room = self.Room,
		ver = "searcher-" .. VERSION,
		started = self.Session.started,
		sid = self.Session.id,
		uptime = self.Session.uptime,
		hasHook = self.Webhook ~= "",
		cfg = { role = "alt" },
		scan = self.Session.scan,
		sent = DateTime.now().UnixTimestampMillis,
	}
end

-- True while a lease request is about to be sent anyway, so a heartbeat that is only a little overdue can ride in it.
function Searcher:LeaseSoon()
	local session, now = self.Session, os.time()
	return os.clock() - self.NextHeartbeat < HEARTBEAT_FOLD_SECONDS
		and self.Running
		and now >= (tonumber(session.leaseRetry) or 0)
		and now >= (tonumber(session.foldRetry) or 0)
		and (self:PendingFlushDue() or not self:BatchLive())
end

function Searcher:Heartbeat(force)
	if not force and (os.clock() < self.NextHeartbeat or self:LeaseSoon()) then
		return
	end
	self.NextHeartbeat = os.clock() + (self.Session.beatEvery or HEARTBEAT_SECONDS)
	local response = self:HTTP({
		Url = RELAY .. "/h/searcher?name=" .. Http:UrlEncode(Player.Name),
		Method = "POST",
		Headers = { ["Content-Type"] = "application/json", ["X-BubbleHop-Client"] = CLIENT_KEY },
		Body = Http:JSONEncode({ room_key = self.Room, ack = self.Acknowledged or {}, st = self:HeartbeatStatus() }),
	}, 2, os.clock() + 2)
	if not response or response.StatusCode ~= 200 or not self:Active() then
		return
	end
	local ok, body = pcall(Http.JSONDecode, Http, response.Body)
	if ok and type(body) == "table" then
		self:ApplyHeartbeat(body)
	end
end

-- The backend's answer to a heartbeat, whether it came from /h/searcher or inside a lease reply ("hb").
function Searcher:ApplyHeartbeat(body)
	-- Follow the backend's pace, and remember it across servers (the searcher reloads each hop).
	-- An older backend says 15 to every searcher, so the 15 s floor applies only once a lease reply showed the new backend.
	local floor = self.Session.paced and HEARTBEAT_FLOOR or HEARTBEAT_SECONDS
	local every = math.clamp(tonumber(body.n) or HEARTBEAT_SECONDS, floor, HEARTBEAT_CEILING)
	self.Session.beat, self.Session.beatEvery = os.time(), every
	self.NextHeartbeat = os.clock() + every
	self.Acknowledged = {}
	for _, command in ipairs(type(body.c) == "table" and body.c or {}) do
		if type(command.id) == "string" then
			self.Acknowledged[#self.Acknowledged + 1] = command.id
			self.Commands = self.Commands or {}
			if not self.Commands[command.id] then
				self.Commands[command.id] = os.time()
				if command.a == "stop" then
					self:CheckpointActivity()
					self.Running = false
					self.Status = "Stopped"
				elseif command.a == "start" or command.a == "restart" then
					if not self.Running then
						self:RestoreActivity()
					end
					self.Running = true
				elseif command.a == "hop" then
					self.ForceHop = true
				elseif command.a == "rejoin" then
					self.ForceHop = game.JobId
				elseif command.a == "update" then
					self.UpdateRequested = true
				end
			end
		end
	end
	self.Session.commands, self.Session.ack = self.Commands, self.Acknowledged
	self:Save(PREFIX .. ".session.json", self.Session)
end

-- Posts presence at most once a minute; the timer is in the session because the searcher reloads in every server.
function Searcher:PostHere()
	local now, last = os.time(), tonumber(self.Session.hereAt)
	if not self.Running or (last and last <= now and now - last < HERE_SECONDS) then
		return
	end
	self.Session.hereAt = now
	self:Publish({ t = "here", name = Player.Name, role = "Alt", mode = "vichop", job = game.JobId }, os.clock() + 1)
end

-- The sprout rarities the room's Mains take, from their "here" check-ins (one a minute). Kept per Main: with
-- two Mains in a room a sprout either of them takes is allowed. The age is counted on this device from when the
-- check-in was read, so a phone clock that is off no longer throws the filter away (the relay time only orders
-- check-ins). A Main's settings rarely change, so a check-in counts for 15 minutes; with none, every sprout is
-- allowed, as before the filter existed.
local SPROUT_POLICY_SECONDS = 900

function Searcher:SproutEnabled(rarity)
	local policy = self.Session and self.Session.sproutPolicy
	if type(policy) ~= "table" or policy.room ~= self.Room or type(policy.mains) ~= "table" then
		return true
	end
	local now, known = os.time(), false
	for _, main in pairs(policy.mains) do
		local age = type(main) == "table" and type(main.at) == "number" and now - main.at
		if age and age >= -30 and age < SPROUT_POLICY_SECONDS and type(main.allowed) == "table" then
			known = true
			if main.allowed[rarity] == true then
				return true
			end
		end
	end
	return not known
end

function Searcher:ReadSproutPolicy(message, timestamp)
	if type(timestamp) ~= "number" or type(message.s) ~= "table" or type(message.s.sprouts) ~= "table" then
		return
	end
	local name = type(message.name) == "string" and #message.name <= 32 and message.name or "?"
	local policy = self.Session.sproutPolicy
	if type(policy) ~= "table" or policy.room ~= self.Room or type(policy.mains) ~= "table" then
		policy = { room = self.Room, mains = {} }
	end
	local previous = policy.mains[name]
	if type(previous) == "table" and type(previous.sent) == "number" and timestamp < previous.sent then
		return
	end
	local allowed = {}
	for _, rarity in ipairs(message.s.sprouts) do
		if type(rarity) == "string" and #rarity <= 16 then
			allowed[rarity] = true
		end
	end
	local now = os.time()
	policy.mains[name] = { at = now, sent = timestamp, allowed = allowed }
	for key, main in pairs(policy.mains) do
		if type(main) ~= "table" or type(main.at) ~= "number" or now - main.at >= SPROUT_POLICY_SECONDS then
			policy.mains[key] = nil
		end
	end
	self.Session.sproutPolicy = policy
end

-- Reads the room so the searcher sees the main's take messages and servers other searchers checked.
function Searcher:PollRoom(force, holdDeadline)
	if not force and (os.clock() < self.NextPoll or self.Session.lease) then
		return
	end
	self.NextPoll = os.clock() + POLL_SECONDS
	local nowClock = os.clock()
	local wait = holdDeadline and nowClock >= (self.ShortPollUntil or 0)
		and math.clamp(math.floor(holdDeadline - nowClock - 1), 0, 4) or 0
	local requestDeadline = math.min(nowClock + (wait > 0 and wait + 1.5 or 3), holdDeadline or math.huge)
	local response = self:HTTP({
		Url = RELAY .. "/" .. self:Topic(self.Room) .. "/json?poll=1&since=" .. Http:UrlEncode(self.RoomCursor or "2m")
			.. (wait > 0 and "&wait=" .. wait or ""),
		Method = "GET",
		Headers = { ["X-BubbleHop-Client"] = CLIENT_KEY },
	}, 1, requestDeadline)
	if wait > 0 and (not response or response.StatusCode == 400 or response.StatusCode == 422) then
		self.ShortPollUntil = os.clock() + 60
	end
	if not response or response.StatusCode ~= 200 or type(response.Body) ~= "string" then
		return
	end
	local now = os.time()
	for line in response.Body:gmatch("[^\r\n]+") do
		local ok, envelope = pcall(Http.JSONDecode, Http, line)
		if ok and type(envelope) == "table" and type(envelope.id) == "string" and type(envelope.message) == "string" then
			self.RoomCursor = envelope.id
			local decoded, message = pcall(Http.JSONDecode, Http, envelope.message)
			if decoded and type(message) == "table" and type(message.job) == "string" and #message.job <= 64 then
				if message.t == "here" and (message.role == "Main" or message.role == "Solo") then
					self:ReadSproutPolicy(message, envelope.time)
				elseif message.t == "take" then
					self.Taken[message.job] = now
				elseif message.t == "seen" and message.by ~= Player.Name then
					self.RoomSeen[message.job] = now
				end
			end
		end
	end
	for job, at in pairs(self.RoomSeen) do
		if now - at > ROOM_SEEN_SECONDS then
			self.RoomSeen[job] = nil
		end
	end
	for job, at in pairs(self.Taken) do
		if now - at > 600 then
			self.Taken[job] = nil
		end
	end
end

-- Pollen left on a sprout, from the counter above it.
function Searcher:SproutPollen(sprout)
	local gui = sprout:FindFirstChild("GuiPos")
	gui = gui and gui:FindFirstChild("Gui")
	local frame = gui and gui:FindFirstChild("Frame")
	local label = frame and frame:FindFirstChildWhichIsA("TextLabel")
	return label and tonumber((label.Text:gsub("%D", ""))) or nil
end

local function patchGuiBoot(source)
	if type(source) ~= "string" then
		return source
	end
	local needle = 'loadstring(readfile("BubbleHop/searcher_boot.lua"))()'
	local replacement = needle .. '; task.spawn(function() pcall(function() assert(loadstring(readfile("BubbleHop/searcher_gui.lua")))() end) end)'
	local first, last = source:find(needle, 1, true)
	if first then
		return source:sub(1, first - 1) .. replacement .. source:sub(last + 1)
	end
	return source
end

-- Downloads the latest searcher release and runs it in place of this one.
function Searcher:Update()
	local response = self:HTTP({ Url = URL .. "?t=" .. os.time(), Method = "GET", Headers = { ["Cache-Control"] = "no-cache" } }, 2)
	local source = response and response.StatusCode == 200 and patchGuiBoot(response.Body)
	local stamp = ('getgenv()._bhSearcherRelease = "%s"'):format(VERSION)
	if type(source) ~= "string" or #source < 5000 or source:sub(1, #stamp) ~= stamp then
		return false
	end
	local chunk = loadstring(source)
	if type(chunk) == "function" then
		local ok, current = pcall(readfile, SOURCE)
		self:KeepPrevious(ok and current or nil, source)
	end
	if type(chunk) ~= "function" or not pcall(writefile, SOURCE, source) then
		return false
	end
	Env.room_key, Env.webhook = self.Room, self.Webhook
	task.spawn(chunk)
	return true
end

function Searcher:Position(object)
	if object:IsA("BasePart") then
		return object.Position
	end
	local root = object:FindFirstChild("HumanoidRootPart")
		or object:FindFirstChild("Plane")
		or object:FindFirstChildWhichIsA("BasePart", true)
	return root and root.Position
end

function Searcher:Field(position, nearest)
	if not position or not self.Fields then
		return nil
	end
	local best, distance
	for _, field in ipairs(self.Fields:GetChildren()) do
		if field:IsA("BasePart") then
			local p = field.CFrame:PointToObjectSpace(position)
			local inside = math.abs(p.X) <= field.Size.X / 2 + 3 and math.abs(p.Z) <= field.Size.Z / 2 + 3
			local d = p.X * p.X + p.Z * p.Z
			if (inside or nearest) and (not distance or d < distance) then
				best, distance = field, d
			end
		end
	end
	return best
end

function Searcher:SproutType(sprout)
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

function Searcher:Scan()
	local found, keys = {}, {}
	local function add(kind, object, extra)
		local field = self:Field(self:Position(object), kind ~= "spr")
		if not field then
			return
		end
		local key = kind .. ":" .. field.Name
		if keys[key] then
			return
		end
		keys[key] = true
		local result = extra or {}
		result.t, result.job, result.field, result.by = kind, game.JobId, field.Name, Player.Name
		result.players = #Players:GetPlayers()
		local clock = game:GetService("Lighting").ClockTime
		result.night = clock >= 18 or clock < 6
		-- In a full server the searcher holds its slot until the main takes it.
		result.hold = result.players >= Players.MaxPlayers or nil
		result.key = key
		found[#found + 1] = result
	end
	local sprouts = workspace:FindFirstChild("Sprouts")
	for _, object in ipairs(sprouts and sprouts:GetChildren() or {}) do
		if object.Name == "Sprout" and object:IsA("BasePart") then
			local rarity = self:SproutType(object)
			if self:SproutEnabled(rarity) then
				add("spr", object, { rarity = rarity, pollen = self:SproutPollen(object) })
			end
		end
	end
	local monsters = workspace:FindFirstChild("Monsters")
	for _, object in ipairs(monsters and monsters:GetChildren() or {}) do
		local humanoid = object:FindFirstChildOfClass("Humanoid")
		if not humanoid or humanoid.Health > 0 then
			local level = object:FindFirstChild("Level")
			local data = { lvl = tonumber(level and level.Value) or tonumber(object.Name:match("%d+")) or 0 }
			if object.Name:find("Vicious Bee", 1, true) and humanoid then
				data.gifted = object.Name:find("Gifted", 1, true) ~= nil
				add("vic", object, data)
			elseif object.Name:find("Windy Bee", 1, true) then
				add("wnd", object, data)
			elseif object.Name:find("Mondo Chick", 1, true) and humanoid then
				add("mon", object, data)
			end
		end
	end
	-- A dormant Vicious Bee is only marked by its Waiting Thorn until someone enters the field.
	local particles = workspace:FindFirstChild("Particles")
	local thorns = particles and particles:FindFirstChild("WTs")
	for _, object in ipairs(thorns and thorns:GetChildren() or {}) do
		if object.Name == "WaitingThorn" and object:IsA("BasePart") then
			add("vic", object, { lvl = 0, gifted = false })
		end
	end
	local npcs = workspace:FindFirstChild("NPCBees")
	for _, object in ipairs(npcs and npcs:GetChildren() or {}) do
		if object.Name:find("Windy", 1, true) then
			local level = object:FindFirstChild("Level")
			add("wnd", object, { lvl = tonumber(level and level.Value) or tonumber(object.Name:match("%d+")) or 0 })
		end
	end
	return found
end

function Searcher:Notify(findings, deadline)
	local url = discordWebhook(self.Webhook)
	if not url or url == "" or self.Notified[game.JobId] or #findings == 0 then
		return
	end
	local order = { wnd = 1, vic = 2, spr = 3, mon = 4 }
	local sorted = {}
	for _, finding in ipairs(findings) do
		if finding.job == game.JobId and order[finding.t] and (finding.t ~= "spr" or self:SproutEnabled(finding.rarity)) then
			sorted[#sorted + 1] = finding
		end
	end
	if #sorted == 0 then
		return
	end
	table.sort(sorted, function(a, b)
		return order[a.t] < order[b.t] or (a.t == b.t and a.field < b.field)
	end)
	local lines = {}
	for _, finding in ipairs(sorted) do
		local label = ({ wnd = "🌪️ **Windy Bee**", vic = "🐝 **Vicious Bee**", mon = "🐤 **Mondo Chick**" })[finding.t]
		if finding.t == "spr" then
			label = "🌱 **" .. finding.rarity .. " Sprout**"
		end
		if finding.t ~= "spr" and (tonumber(finding.lvl) or 0) > 0 then
			label ..= " (Lvl " .. math.floor(finding.lvl) .. ")"
		end
		if finding.t == "spr" and tonumber(finding.pollen) then
			label ..= " (" .. tostring(math.floor(finding.pollen)):reverse():gsub("(%d%d%d)", "%1,"):reverse():gsub("^,", "") .. " pollen left)"
		end
		if finding.gifted then
			if finding.t == "vic" then
				label = label:gsub("Vicious Bee", "Gifted Vicious Bee")
			end
		end
		lines[#lines + 1] = label .. " — " .. finding.field
	end
	local join = "https://www.roblox.com/games/start?placeId=" .. game.PlaceId .. "&gameInstanceId=" .. game.JobId
	local response = self:HTTP({
		Url = url,
		Method = "POST",
		Headers = { ["Content-Type"] = "application/json" },
		Body = Http:JSONEncode({
			username = "BubbleHop",
			avatar_url = "https://dashboard.bubblevichop.party/icon.png",
			allowed_mentions = { parse = {} },
			embeds = {
				{
					title = "Server Found",
					color = 7241983,
					description = table.concat(lines, "\n"),
					fields = {
						{
							name = "👥 Server",
							value = #Players:GetPlayers() .. "/" .. Players.MaxPlayers .. " players · "
								.. ((game:GetService("Lighting").ClockTime >= 18 or game:GetService("Lighting").ClockTime < 6) and "Night" or "Day"),
							inline = true,
						},
						{ name = "🔗 Join", value = "[Join server](" .. join .. ")", inline = true },
					},
					footer = { text = "BubbleHop • " .. Player.Name },
					timestamp = os.date("!%Y-%m-%dT%H:%M:%SZ"),
				},
			},
		}),
	}, 2, deadline)
	if response and response.StatusCode >= 200 and response.StatusCode < 300 then
		self.Notified[game.JobId] = true
	end
end

function Searcher:WatchScanFolder(key, folder, watchDescendants)
	local previous = self.ScanWatches[key]
	if (previous and previous.folder or nil) == folder then
		return
	end
	if previous then
		for _, connection in ipairs(previous.connections) do
			connection:Disconnect()
		end
		self.ScanWatches[key] = nil
	end
	self.ScanDirty = true
	if not folder then
		return
	end
	local function markDirty()
		self.ScanDirty = true
	end
	local connections = {
		folder.ChildAdded:Connect(markDirty),
		folder.ChildRemoved:Connect(markDirty),
	}
	if watchDescendants then
		-- A streamed model can arrive before its position, level, or humanoid.
		connections[#connections + 1] = folder.DescendantAdded:Connect(markDirty)
	end
	self.ScanWatches[key] = { folder = folder, connections = connections }
end

function Searcher:ScanIfNeeded(force)
	local particles = workspace:FindFirstChild("Particles")
	self.Fields = workspace:FindFirstChild("FlowerZones")
	self:WatchScanFolder("fields", self.Fields)
	self:WatchScanFolder("sprouts", workspace:FindFirstChild("Sprouts"))
	self:WatchScanFolder("monsters", workspace:FindFirstChild("Monsters"), true)
	self:WatchScanFolder("thorns", particles and particles:FindFirstChild("WTs"))
	self:WatchScanFolder("npcs", workspace:FindFirstChild("NPCBees"), true)
	local now = os.clock()
	if not force and not self.ScanDirty and now < (self.NextFullScan or 0) then
		return false
	end
	self.ScanDirty = false
	self.NextFullScan = now + SCAN_FALLBACK_SECONDS
	self:CaptureFindings()
	return true
end

function Searcher:CaptureFindings()
	local now = os.time()
	for key, entry in pairs(self.Findings) do
		entry.current = false
		if now - entry.lastSeen >= FINDING_TTL then
			self.Findings[key] = nil
		end
	end
	for _, finding in ipairs(self:Scan()) do
		local key = finding.key
		local entry = self.Findings[key]
		if entry and entry.finding.rarity == finding.rarity then
			entry.lastSeen, entry.current = now, true
		else
			finding.key = nil
			finding.rid = Http:GenerateGUID(false)
			entry = { finding = finding, lastSeen = now, since = now, current = true }
			self.Findings[key] = entry
			self.Pending[#self.Pending + 1] = entry
		end
	end
end

-- A Vicious, Windy or Mondo in this server is reported the moment it is seen instead of after the
-- 3-second settle, so the main can start moving sooner. Sprouts wait for the normal report.
function Searcher:ReportUrgent(deadline)
	for _, entry in ipairs(self.Pending) do
		local finding = entry.finding
		if finding.job == game.JobId and finding.t ~= "spr" then
			self:ReportAll(deadline)
			return true
		end
	end
	return false
end

function Searcher:LoadPending()
	local saved = self:Read(PREFIX .. ".pending.json", {})
	if type(saved) ~= "table" or saved.room ~= self.Room or type(saved.entries) ~= "table" then
		return
	end
	for index = math.max(1, #saved.entries - PENDING_LIMIT + 1), #saved.entries do
		local entry = saved.entries[index]
		local message = type(entry) == "table" and entry.finding
		if
			type(message) == "table"
			and type(message.rid) == "string"
			and type(message.job) == "string"
			and type(entry.lastSeen) == "number"
			and os.time() - entry.lastSeen < FINDING_TTL
		then
			self.Pending[#self.Pending + 1] = entry
		end
	end
	-- Keep the relay request ID if a scout reloads or revisits the same job.
	for _, entry in ipairs(self.Pending) do
		local message = entry.finding
		if message.job == game.JobId and type(message.t) == "string" and type(message.field) == "string" then
			self.Findings[message.t .. ":" .. message.field] = entry
		end
	end
end

function Searcher:SavePending()
	self:Save(PREFIX .. ".pending.json", { room = self.Room, entries = self.Pending })
end

function Searcher:ReportAll(deadline)
	if #self.Pending == 0 then
		return
	end
	-- Prioritize this server's finds, and save failed sends for a later server.
	for index = #self.Pending, 1, -1 do
		local entry = self.Pending[index]
		if index <= #self.Pending - PENDING_LIMIT or os.time() - entry.lastSeen >= FINDING_TTL
			or (entry.finding.t == "spr" and ((entry.finding.job == game.JobId and entry.current == false)
				or not self:SproutEnabled(entry.finding.rarity))) then
			table.remove(self.Pending, index)
		elseif os.clock() < deadline and self:Publish(entry.finding, deadline) then
			table.remove(self.Pending, index)
		end
	end
	self:SavePending()
end

-- Small monitor reloaded by the teleport bootstrap after each server transfer.
local SEARCHER_GUI_SOURCE = [=[
local Env = (type(getgenv) == "function" and getgenv()) or _G
local Players = game:GetService("Players")
local Player = Players.LocalPlayer
for _ = 1, 40 do
    if Player and Env.BubbleHopSearcher then break end
    task.wait(0.25)
    Player = Players.LocalPlayer
end
local Searcher = Env.BubbleHopSearcher
if not Player or type(Searcher) ~= "table" then return end
local playerGui = Player:WaitForChild("PlayerGui", 15)
if not playerGui then return end
local previous = playerGui:FindFirstChild("BubbleHopSearcherStatus")
if previous then previous:Destroy() end
local screen = Instance.new("ScreenGui")
screen.Name = "BubbleHopSearcherStatus"
screen.ResetOnSpawn = false
screen.IgnoreGuiInset = true
screen.DisplayOrder = 9998
local viewport = workspace.CurrentCamera and workspace.CurrentCamera.ViewportSize
local width = viewport and math.max(220, math.min(258, viewport.X - 20)) or 248
local panel = Instance.new("Frame")
panel.Name = "Panel"
panel.AnchorPoint = Vector2.new(1, 0)
panel.Position = UDim2.new(1, -10, 0, 42)
panel.Size = UDim2.fromOffset(width, 116)
panel.BackgroundColor3 = Color3.fromRGB(20, 23, 30)
panel.BackgroundTransparency = 0.08
panel.BorderSizePixel = 0
panel.Parent = screen
local corner = Instance.new("UICorner")
corner.CornerRadius = UDim.new(0, 8)
corner.Parent = panel
local stroke = Instance.new("UIStroke")
stroke.Color = Color3.fromRGB(90, 105, 130)
stroke.Transparency = 0.3
stroke.Thickness = 1
stroke.Parent = panel
local title = Instance.new("TextLabel")
title.BackgroundTransparency = 1
title.Position = UDim2.fromOffset(10, 6)
title.Size = UDim2.new(1, -20, 0, 18)
title.Font = Enum.Font.GothamBold
title.Text = "BubbleHop · Searcher"
title.TextColor3 = Color3.fromRGB(235, 239, 247)
title.TextSize = 12
title.TextXAlignment = Enum.TextXAlignment.Left
title.Parent = panel
local details = Instance.new("TextLabel")
details.Name = "Details"
details.BackgroundTransparency = 1
details.Position = UDim2.fromOffset(10, 28)
details.Size = UDim2.new(1, -20, 1, -34)
details.Font = Enum.Font.Code
details.Text = "Starting..."
details.TextColor3 = Color3.fromRGB(205, 214, 228)
details.TextSize = 10
details.TextWrapped = true
details.TextXAlignment = Enum.TextXAlignment.Left
details.TextYAlignment = Enum.TextYAlignment.Top
details.Parent = panel
screen.Parent = playerGui
task.spawn(function()
    while screen.Parent and Env.BubbleHopSearcher == Searcher do
        local session = Searcher.Session
        local scan = type(session) == "table" and type(session.scan) == "table" and session.scan or {}
        local scanned = tonumber(scan.servers) or 0
        local pending = type(Searcher.Pending) == "table" and #Searcher.Pending or 0
        local status = tostring(Searcher.Status or "Starting"):gsub("[%c]", " ")
        local lastError = tostring(Searcher.LastError or "none"):gsub("[%c]", " ")
        if #status > 90 then status = status:sub(1, 87) .. "..." end
        if #lastError > 70 then lastError = lastError:sub(1, 67) .. "..." end
        details.Text = "Status: " .. status
            .. "\nScanned: " .. tostring(scanned) .. "   Pending: " .. tostring(pending)
            .. "\nJob: " .. tostring(game.JobId):sub(1, 12)
            .. "\nLast error: " .. lastError
        task.wait(1)
    end
end)
]=]

-- Keeps the build being replaced as searcher_source.prev.lua; the boot runs it if the new one fails.
function Searcher:KeepPrevious(current, newSource)
	if type(current) == "string" and #current >= 5000 and current ~= newSource then
		pcall(writefile, "BubbleHop/searcher_source.prev.lua", current)
	end
end

function Searcher:CacheBoot()
	local stamped = Env and Env._bhSearcherRelease == VERSION
	local stamp = ("getgenv()._bhSearcherRelease = %q\n"):format(VERSION or "")
	local function valid(value)
		if type(value) ~= "string" or #value < 5000 or (stamped and value:sub(1, #stamp) ~= stamp) then
			return false
		end
		local ok, fn = pcall(loadstring, value)
		return ok and type(fn) == "function"
	end
	local ok, cached = pcall(readfile, SOURCE)
	cached = ok and cached or nil
	local localBoot = Env and Env._bhSearcherBootJob and Env._bhSearcherBootJob == game.JobId
	local source
	-- Started by the reload boot from this very file in this server: it already compiled and runs, so checking it
	-- again (a full compile) and rewriting it on every server only slowed each hop.
	local running = localBoot and type(cached) == "string" and #cached >= 5000
		and (not stamped or cached:sub(1, #stamp) == stamp)
	if running then
		source = cached
	elseif (localBoot or stamped) and valid(cached) then
		source = cached
	else
		local response = self:HTTP({ Url = URL, Method = "GET", Headers = { ["Cache-Control"] = "no-cache" } }, 2)
		source = response and response.StatusCode == 200 and patchGuiBoot(response.Body)
		if not valid(source) then
			source = cached
		end
	end
	if not running and not valid(source) then
		return false
	end
	local bootstrap =
		'local w=os.clock() while not game:IsLoaded() and os.clock()-w<60 do task.wait(0.5) end local h=game:GetService("HttpService") local p=game:GetService("Players").LocalPlayer while not p do task.wait() p=game:GetService("Players").LocalPlayer end local c=h:JSONDecode(readfile("BubbleHop/searcher-"..p.UserId..".json")) getgenv().room_key=c.room_key getgenv().webhook=c.webhook local e=getgenv() e._bhSearcherBootJob=game.JobId local ok,err=pcall(function() assert(loadstring(readfile("BubbleHop/searcher_source.lua")))() end) if not ok and isfile and isfile("BubbleHop/searcher_source.prev.lua") then warn("[BubbleHop Searcher] new build did not start; running the previous one "..tostring(err)) ok,err=pcall(function() assert(loadstring(readfile("BubbleHop/searcher_source.prev.lua")))() end) end e._bhSearcherBootJob=nil if not ok then error(err) end'
	local saved = pcall(function()
		if source ~= cached then
			self:KeepPrevious(cached, source)
			writefile(SOURCE, source)
		end
		local okGui, currentGui = pcall(readfile, "BubbleHop/searcher_gui.lua")
		if not okGui or currentGui ~= SEARCHER_GUI_SOURCE then
			writefile("BubbleHop/searcher_gui.lua", SEARCHER_GUI_SOURCE)
		end
		local okBoot, current = pcall(readfile, "BubbleHop/searcher_boot.lua")
		if not okBoot or current ~= bootstrap then
			writefile("BubbleHop/searcher_boot.lua", bootstrap)
		end
	end)
	return saved
end

-- One page of Roblox's public server list as compact rows for the backend.
function Searcher:FetchServerPage(cursor, deadline, managed)
	local url = ("https://games.roblox.com/v1/games/%d/servers/Public?sortOrder=Asc&excludeFullGames=true&limit=100"):format(
		game.PlaceId
	)
	if type(cursor) == "string" and cursor ~= "" then
		url ..= "&cursor=" .. Http:UrlEncode(cursor)
	end
	local response = self:HTTP({ Url = url, Method = "GET" }, managed and 1 or 2, deadline)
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

-- Ask the backend for the next server: one no other account is in or heading to, not scanned
-- recently by this room, emptier and older first. Telling it we finished this server marks it
-- scanned for the whole room. Returns nil when the backend cannot help.
function Searcher:LeaseFindings()
	if self.Session.batchRetryUntil and os.time() < self.Session.batchRetryUntil then
		return nil
	end
	local findings, now = {}, os.time()
	for index = #self.Pending, 1, -1 do
		local entry = self.Pending[index]
		if now - entry.lastSeen < FINDING_TTL
			and (entry.finding.t ~= "spr" or ((entry.finding.job ~= game.JobId or entry.current ~= false)
				and self:SproutEnabled(entry.finding.rarity))) then
			findings[#findings + 1] = entry.finding
			if #findings == 8 then
				break
			end
		end
	end
	return #findings > 0 and findings or nil
end

function Searcher:AcceptLeaseReports(reported)
	if type(reported) ~= "table" then
		self.Session.batchRetryUntil = os.time() + 300
		return
	end
	local accepted = {}
	local count = #self.Pending
	for _, rid in ipairs(reported) do
		if type(rid) == "string" then
			accepted[rid] = true
		end
	end
	for index = #self.Pending, 1, -1 do
		if accepted[self.Pending[index].finding.rid] then
			table.remove(self.Pending, index)
		end
	end
	if #self.Pending ~= count then
		self:SavePending()
	end
end

function Searcher:ClockObservation()
	local lighting = game:GetService("Lighting").ClockTime
	if type(lighting) ~= "number" or not (lighting >= 0 and lighting < 24) then
		return nil
	end
	local timer = workspace:FindFirstChild("ServerTime")
	local seconds = timer and timer:IsA("NumberValue") and timer.Value
	return {
		lighting = lighting,
		serverSeconds = type(seconds) == "number" and seconds >= 0 and seconds <= 1e9 and seconds or nil,
	}
end

-- True when a finding must not wait for the next batch hop: a Vicious, Windy or Mondo that could not be published, or a
-- finding (a sprout) pending for 45 s. The lease request carries it.
function Searcher:PendingFlushDue()
	local now = os.time()
	for _, entry in ipairs(self.Pending) do
		if now - entry.lastSeen < FINDING_TTL and (entry.finding.t ~= "spr" or now - (entry.since or entry.lastSeen) >= PENDING_FLUSH_SECONDS) then
			return true
		end
	end
	return false
end

-- Keeps the newest few ids of a saved list (scanned or unreachable servers), without repeats.
function Searcher:Remember(key, job, limit)
	local list = type(self.Session[key]) == "table" and self.Session[key] or {}
	self.Session[key] = list
	for _, known in ipairs(list) do
		if known == job then
			return
		end
	end
	list[#list + 1] = job
	if #list > limit then
		table.remove(list, 1)
	end
end

-- A scanned server joins the next lease's visited list, with the lighting clock seen there so the backend's night map
-- (PLAN.md R3) hears about every scan, not only the server the lease is asked from.
function Searcher:RememberVisit()
	self:Remember("visited", game.JobId, VISITED_LIMIT)
	local observation = self:ClockObservation()
	local clocks = type(self.Session.visitedClock) == "table" and self.Session.visitedClock or {}
	clocks[game.JobId] = observation and observation.lighting or nil
	self.Session.visitedClock = clocks
end

-- Servers scanned and servers that could not be reached since the last lease request, for the backend.
-- One failed server goes as a plain id, the form older backends read. The third result is the lighting clock seen in
-- each visited server, in the same order (false where none was read).
function Searcher:LeaseLists()
	local function recent(key, limit)
		local list, out = type(self.Session[key]) == "table" and self.Session[key] or {}, {}
		for index = math.max(1, #list - limit + 1), #list do
			if type(list[index]) == "string" and #list[index] == 36 then
				out[#out + 1] = list[index]
			end
		end
		return out
	end
	local visited, failed = recent("visited", VISITED_LIMIT), recent("failed", FAILED_LIMIT)
	local seen = type(self.Session.visitedClock) == "table" and self.Session.visitedClock or {}
	local clocks, any = {}, false
	for index, job in ipairs(visited) do
		local lighting = seen[job]
		clocks[index] = type(lighting) == "number" and lighting or false
		any = any or clocks[index] ~= false
	end
	return #visited > 0 and visited or nil, #failed > 1 and failed or failed[1], any and clocks or nil
end

function Searcher:BatchLive()
	local batch = self.Session.batch
	return type(batch) == "table" and type(batch.jobs) == "table" and #batch.jobs > 0 and os.time() < (tonumber(batch.expires) or 0)
end

-- The next server of the saved batch, with no request. Nothing is taken once the reservation has expired.
function Searcher:TakeBatchServer()
	if not self:BatchLive() then
		self.Session.batch = nil
		return nil
	end
	local jobs = self.Session.batch.jobs
	while #jobs > 0 do
		local job = table.remove(jobs, 1)
		if type(job) == "string" and #job == 36 and job ~= game.JobId then
			self.Session.batch = #jobs > 0 and self.Session.batch or nil
			return job
		end
	end
	self.Session.batch = nil
	return nil
end

-- Keeps the rest of a reply's reserved servers. A reply without "jobs" (an older backend) or without a usable
-- holdSeconds keeps nothing, so every hop asks again exactly as before.
function Searcher:StoreBatch(answer)
	local hold, rest = tonumber(answer.holdSeconds), {}
	for _, job in ipairs(type(answer.jobs) == "table" and hold and hold > 0 and answer.jobs or {}) do
		if type(job) == "string" and #job == 36 and job ~= answer.job and job ~= game.JobId and #rest < BATCH_SIZE - 1 then
			rest[#rest + 1] = job
		end
	end
	self.Session.batch = #rest > 0 and { jobs = rest, expires = os.time() + math.min(hold, BATCH_HOLD_LIMIT) } or nil
end

-- The dashboard status and acknowledgements, when the heartbeat is due or due within 15 s.
function Searcher:FoldHeartbeat()
	if os.clock() < self.NextHeartbeat - HEARTBEAT_FOLD_SECONDS or os.time() < (tonumber(self.Session.foldRetry) or 0) then
		return nil
	end
	return { st = self:HeartbeatStatus(), ack = self.Acknowledged or {} }
end

-- A reply to a request that carried the status counts as the heartbeat. Without "hb" the backend predates it
-- (or rate limited it), so the separate heartbeat is used for a while.
function Searcher:LeaseHeartbeat(body)
	if type(body.hb) == "table" then
		self.Session.foldRetry = nil
		self:ApplyHeartbeat(body.hb)
	else
		self.Session.foldRetry = os.time() + FOLD_RETRY_SECONDS
	end
end

function Searcher:LeaseServer(deadline)
	-- Saved in the session because the searcher reloads in every server.
	if os.time() < (tonumber(self.Session.leaseRetry) or 0) then
		return nil
	end
	local visited, failed, visitedClock = self:LeaseLists()
	local function ask(page, first, fetchToken)
		local fields = { room = self.Room, job = game.JobId, scanned = true, failed = failed, visited = visited, visitedClock = visitedClock, batch = BATCH_SIZE, maxp = 6,
			list = page, coordinateFetch = true, fetchToken = fetchToken, requestId = Http:GenerateGUID(false) }
		for key, value in pairs(first or {}) do
			fields[key] = value
		end
		local response = self:HTTP({
			Url = RELAY .. "/h/hop?name=" .. Http:UrlEncode(Player.Name),
			Method = "POST",
			Headers = { ["Content-Type"] = "text/plain", ["X-BubbleHop-Client"] = CLIENT_KEY },
			Body = Http:JSONEncode(fields),
		}, self.Session.hopRetry and 2 or 1, deadline, self.Session.hopRetry and 1.5 or nil, true)
		if not response or response.StatusCode ~= 200 then
			-- Managed clients keep the matchmaking fallback through brief relay outages.
			local retry = self.Session.managedFetch and 15 or 300
			self.Session.lease, self.Session.leaseRetry = false, os.time() + retry
			return nil
		end
		local ok, body = pcall(Http.JSONDecode, Http, response.Body)
		if not ok or type(body) ~= "table" then
			return nil
		end
		-- The backend has these now, and has released the servers it reserved for the last request.
		self.Session.visited, self.Session.failed, self.Session.batch, self.Session.visitedClock = nil, nil, nil, nil
		if body.jobs ~= nil or body.hb ~= nil then
			self.Session.paced = true
		elseif type(body.job) == "string" then
			self.Session.paced = nil -- a legacy reply: the backend predates the watched/unwatched pace
		end
		if fields.st then
			self:LeaseHeartbeat(body)
		end
		self.Session.hopRetry = body.hopRetry == true
		return body
	end
	local findings = self:LeaseFindings()
	local first = self:FoldHeartbeat() or {}
	first.findings, first.clock = findings, self:ClockObservation()
	local answer = ask(nil, first)
	if answer and findings then
		self:AcceptLeaseReports(answer.reported)
	end
	if answer then
		self.Session.managedFetch = answer.managedFetch == true
	end
	if answer and answer.fetch ~= nil then
		local managed = self.Session.managedFetch
		if not managed or type(answer.fetchToken) == "string" then
			local page = self:FetchServerPage(answer.fetch, deadline, managed)
			if page or not managed then
				answer = ask(page or { servers = {} }, nil, answer.fetchToken)
			end
		end
	end
	local job = answer and answer.job
	if type(job) == "string" and #job == 36 and job ~= game.JobId then
		self.Session.lease = true
		self:StoreBatch(answer)
		return job
	end
	return nil
end

-- Returns the server to hop to, and true when it came from the saved batch with no request.
function Searcher:PickServer()
	local due = self:PendingFlushDue()
	local batched = not due and self:TakeBatchServer()
	if batched then
		return batched, true
	end
	local leased = self:LeaseServer(os.clock() + 4)
	-- A request that failed leaves the reserved servers usable.
	local kept = not leased and due and self:TakeBatchServer()
	if kept then
		return kept, true
	end
	if leased or self.Session.managedFetch then
		-- Without a grant, let Roblox matchmaking pick a server instead of fetching a list.
		return leased
	end
	-- Fallback picker: our own walk through Roblox's list, using the same page fetch as the lease.
	local cursor, fallback, oldest
	local deadline = os.clock() + 4
	for _ = 1, 3 do
		if os.clock() >= deadline then
			break
		end
		local page = self:FetchServerPage(cursor, deadline)
		if not page then
			break
		end
		local candidates = {}
		for _, row in ipairs(page.servers) do
			local id, playing, maximum = row[1], row[2], row[3]
			if id ~= game.JobId and playing < maximum then
				local lastSeen = math.max(tonumber(self.Seen[id]) or 0, tonumber(self.RoomSeen[id]) or 0)
				if os.time() - lastSeen >= 1800 then
					candidates[#candidates + 1] = id
				elseif not oldest or lastSeen < oldest then
					fallback, oldest = id, lastSeen
				end
			end
		end
		if #candidates > 0 then
			return candidates[math.random(#candidates)]
		end
		cursor = page.next
		if not cursor then
			break
		end
	end
	return fallback
end

function Searcher:Hop(destination, findings, notifiedWhileHolding)
	if not self:Active() or not self.Running then
		return
	end
	local queued, queueResult = pcall(Queue, 'loadstring(readfile("BubbleHop/searcher_boot.lua"))(); task.spawn(function() pcall(function() assert(loadstring(readfile("BubbleHop/searcher_gui.lua")))() end) end)')
	if not queued or queueResult == false then
		self:ReportAll(os.clock() + 2)
		self.Status = "Teleport queue unavailable: " .. tostring(queueResult)
		self.LastError = self.Status
		self.Running = false
		return
	end
	local target, fromBatch = destination, nil
	if type(destination) ~= "string" then
		target, fromBatch = self:PickServer()
	end
	if not self:Active() or not self.Running then
		return
	end
	-- A hop that needed no lease request leaves sprouts for the next one, which carries them within 45 s.
	if #self.Pending > 0 then
		if fromBatch and not self:PendingFlushDue() then
			self:SavePending()
		else
			self:ReportAll(os.clock() + 2)
		end
	end
	local deadline = os.clock() + 2
	if not self.Session.lease then
		self:Publish({ t = "seen", job = game.JobId, by = Player.Name }, deadline)
	end
	if not notifiedWhileHolding then
		self:Notify(findings, deadline)
	end
	if not self:Active() or not self.Running then
		return
	end

	-- A successful pcall only means Roblox accepted the request. The transfer can still fail asynchronously.
	local function attemptTeleport(jobId)
		self.TeleportFailed, self.TeleportFailure = false, nil
		local called, callError = pcall(function()
			if jobId then
				Teleport:TeleportToPlaceInstance(game.PlaceId, jobId, Player)
			else
				Teleport:Teleport(game.PlaceId, Player)
			end
		end)
		if not called then
			return false, tostring(callError)
		end
		local teleportDeadline = os.clock() + 12
		while self:Active() and self.Running and not self.TeleportFailed and os.clock() < teleportDeadline do
			task.wait(0.25)
		end
		if not self:Active() or not self.Running then
			return true
		end
		if self.TeleportFailed then
			return false, self.TeleportFailure or "TeleportInitFailed"
		end
		return false, "No server transfer started within 12 seconds"
	end

	self:CheckpointActivity()
	if target then
		self.Seen[target] = os.time()
		self:Save(PREFIX .. ".seen.json", self.Seen)
	end
	self.Session.matchmade = nil
	if not target then
		self.Session.matchmade = os.time()
	end
	self:Save(PREFIX .. ".session.json", self.Session)
	self.Status = target and "Hopping to selected server" or "Hopping via Roblox matchmaking"
	local ok, failure = attemptTeleport(target)

	-- If the selected server (including a rejoin to this same JobId) rejects the transfer,
	-- mark it failed and try Roblox matchmaking rather than remaining stuck here.
	if not ok and target and self:Active() and self.Running then
		self:Remember("failed", target, FAILED_LIMIT)
		self.Session.matchmade = os.time()
		self:Save(PREFIX .. ".session.json", self.Session)
		self.Status = "Selected server failed; trying matchmaking: " .. tostring(failure):sub(1, 100)
		self.LastError = tostring(failure):sub(1, 180)
		task.wait(1.5)
		if self:Active() and self.Running then
			local fallbackOK, fallbackFailure = attemptTeleport(nil)
			if not fallbackOK and self:Active() and self.Running then
				self.Status = "Matchmaking teleport failed: " .. tostring(fallbackFailure):sub(1, 100)
				self.LastError = tostring(fallbackFailure):sub(1, 180)
				task.wait(3)
			end
		end
	elseif not ok and self:Active() and self.Running then
		self.Status = "Matchmaking teleport failed: " .. tostring(failure):sub(1, 100)
		self.LastError = tostring(failure):sub(1, 180)
		task.wait(3)
	end
end

function Searcher:Stop()
	if self:Active() and self.Session and self.StartedClock then
		self:CheckpointActivity()
		self:Save(PREFIX .. ".session.json", self.Session)
	end
	self.Alive, self.Running = false, false
	for key in pairs(self.ScanWatches) do
		self:WatchScanFolder(key, nil)
	end
	for _, connection in ipairs(self.Connections) do
		connection:Disconnect()
	end
end

-- Roblox matchmaking (used when no server could be leased or listed) can put the searcher back in a server it was
-- just in, which it already scanned. True when it should leave at once without scanning: the hop that brought it here
-- was matchmade in the last 3 minutes, it was here within REPEAT_WINDOW before that, and it has not already bounced
-- REPEAT_BOUNCES times in 10 minutes.
function Searcher:RepeatArrival(previousVisit)
	local session, now = self.Session, os.time()
	local matchmade, previous = tonumber(session.matchmade), tonumber(previousVisit)
	session.matchmade = nil
	if not (matchmade and previous and now - matchmade >= 0 and now - matchmade < 180 and previous <= matchmade and now - previous < REPEAT_WINDOW) then
		return false
	end
	local bounces = type(session.bounces) == "table" and session.bounces or {}
	local count = now - (tonumber(bounces.at) or 0) < 600 and (tonumber(bounces.n) or 0) or 0
	if count >= REPEAT_BOUNCES then
		return false
	end
	session.bounces = { n = count + 1, at = now }
	return true
end

-- What the dashboard and the room hear from this searcher while it works: the heartbeat and presence, each when due.
function Searcher:Pulse()
	self:Heartbeat()
	self:PostHere()
end

-- R4: one step of holding a full server's slot. Besides the usual pulse, re-scan every HOLD_CHECK_SECONDS; a reported
-- target missing on two checks in a row (a dormant Vicious's thorn vanishes a moment before the bee appears) is posted
-- to the room as "gone", so the Main drops it instead of hopping to an empty server. True once every finding is gone.
function Searcher:HoldPulse(findings)
	self:Pulse()
	if self.HoldFindings ~= findings then
		self.HoldFindings, self.HoldMissing, self.NextHoldCheck = findings, {}, os.clock() + HOLD_CHECK_SECONDS
	end
	if os.clock() < self.NextHoldCheck then
		return false
	end
	self.NextHoldCheck = os.clock() + HOLD_CHECK_SECONDS
	local present, gone = {}, 0
	for _, finding in ipairs(self:Scan()) do
		present[finding.key] = true
	end
	for _, finding in ipairs(findings) do
		local key = tostring(finding.t) .. ":" .. tostring(finding.field) -- the Scan key; stored findings drop it
		local misses = self.HoldMissing[key] or 0
		if present[key] then
			self.HoldMissing[key] = 0
		elseif misses >= 2 then
			gone += 1
		else
			self.HoldMissing[key] = misses + 1
			if misses + 1 == 2 then
				gone += 1
				pcall(self.Publish, self, { t = "gone", job = finding.job, field = finding.field, kind = finding.t, by = Player.Name }, os.clock() + 2)
			end
		end
	end
	return #findings > 0 and gone == #findings
end

function Searcher:RefreshSproutPolicy()
	local sprouts = workspace:FindFirstChild("Sprouts")
	local now, last = os.time(), self.Session.sproutPollAt
	if sprouts and sprouts:FindFirstChild("Sprout") and (type(last) ~= "number" or now - last >= 60 or last > now) then
		self.Session.sproutPollAt = now
		self:PollRoom(true, os.clock() + 1.25)
	end
end

function Searcher:CurrentFindings()
	local findings, held = {}, false
	for _, entry in pairs(self.Findings) do
		local finding = entry.finding
		if finding.job == game.JobId and entry.current ~= false and (finding.t ~= "spr" or self:SproutEnabled(finding.rarity)) then
			findings[#findings + 1] = finding
			held = held or finding.hold == true
		end
	end
	return findings, held
end

function Searcher:Run()
	self:PostHere()
	-- Carry the heartbeat timer across servers instead of sending one on every arrival.
	local due = (self.Session.beat or 0) + (self.Session.beatEvery or HEARTBEAT_SECONDS) - os.time()
	self.NextHeartbeat = os.clock() + math.max(0, due)
	self:Heartbeat()
	local started, readyDeadline = nil, os.clock() + 10
	while self:Active() do
		self:Pulse()
		self:PollRoom()
		if self.UpdateRequested then
			self.UpdateRequested = false
			self.Status = "Updating"
			if self:Update() then
				return
			end
		end
		local now = os.clock()
		if not self.Running then
			self.Status = "Stopped"
			started = nil
		elseif
			not started
			and now < readyDeadline
			and not (
				workspace:FindFirstChild("FlowerZones")
				and workspace:FindFirstChild("Monsters")
				and workspace:FindFirstChild("Sprouts")
			)
		then
			self.Status = "Waiting for world objects"
		else
			local firstScan = started == nil
			started = started or now
			self.Status = "Searching"
			local settled = now - started >= 3
			if settled then self:RefreshSproutPolicy() end
			self:ScanIfNeeded(firstScan or settled)
			self:ReportUrgent(os.clock() + 2)
			if settled then
				local findings, held = self:CurrentFindings()
				self:CountVisit(game.JobId, #findings > 0, false)
				self:RememberVisit()
				-- Keep the slot in a full server until the main says it is coming, then leave to free it.
				local holding = held and self.Running and not self.ForceHop
				if holding then
					self:ReportAll(os.clock() + 2)
					self:Notify(findings, os.clock() + 2)
					self.Status = "Holding a slot for the main"
					local limit = os.clock() + HOLD_SECONDS
					local nextHoldPoll = 0
					while self:Active() and self.Running and os.clock() < limit and not self.Taken[game.JobId] and not self.ForceHop do
						if self:HoldPulse(findings) then break end
						if self.Running and not self.ForceHop and os.clock() >= nextHoldPoll then
							nextHoldPoll = os.clock() + HOLD_POLL_SECONDS
							self:PollRoom(true, limit)
						end
						task.wait(0.25)
					end
					if self.Taken[game.JobId] then
						self:CountVisit(game.JobId, true, true)
					end
				end
				local destination = self.ForceHop
				self.ForceHop = nil
				if self.Running then
					self:Hop(destination, findings, holding)
				end
				started = nil
			end
		end
		task.wait(0.5)
	end
end

assert(
	Request and Queue and writefile and readfile and isfile,
	"BubbleHop Searcher requires HTTP, files and teleport queue support"
)
local room = Env.room_key or room_key
assert(type(room) == "string", "Set room_key before loading the searcher")
room = room:match("^%s*(.-)%s*$")
assert(#room > 0 and #room <= 128, "room_key must contain 1 to 128 characters")
local hook = discordWebhook(Env.webhook or webhook or "")
assert(hook ~= nil, "Set webhook to a Discord webhook URL or an empty string")
if makefolder and isfolder and not isfolder("BubbleHop") then
	makefolder("BubbleHop")
end
if Env.BubbleHopSearcher then
	Env.BubbleHopSearcher:Stop()
end
if Env.BubbleHop and type(Env.BubbleHop.Unload) == "function" then
	Env.BubbleHop:Unload()
end
Searcher.Room, Searcher.Webhook = room, hook
Env.BubbleHopSearcher = Searcher
Searcher.Fields = workspace:WaitForChild("FlowerZones", 20)
assert(Searcher.Fields, "Flower zones have not loaded")
Searcher.Session = Searcher:Read(PREFIX .. ".session.json", {})
if type(Searcher.Session) ~= "table" then
	Searcher.Session = {}
end
Searcher:BindReportRoom(Searcher:Read(PREFIX .. ".json", {}))
Searcher:RestoreActivity()
Searcher.Commands = type(Searcher.Session.commands) == "table" and Searcher.Session.commands or {}
Searcher.Acknowledged = type(Searcher.Session.ack) == "table" and Searcher.Session.ack or {}
for id, at in pairs(Searcher.Commands) do
	if type(at) ~= "number" or os.time() - at > 86400 then
		Searcher.Commands[id] = nil
	end
end
Searcher.Seen = Searcher:Read(PREFIX .. ".seen.json", {})
if type(Searcher.Seen) ~= "table" then
	Searcher.Seen = {}
end
for job, at in pairs(Searcher.Seen) do
	if type(at) ~= "number" or os.time() - at > 1800 then
		Searcher.Seen[job] = nil
	end
end
local previousVisit = Searcher.Seen[game.JobId]
local bounce = Searcher:RepeatArrival(previousVisit)
Searcher.Seen[game.JobId] = os.time()
Searcher:LoadPending()
assert(
	Searcher:Save(PREFIX .. ".session.json", Searcher.Session)
		and Searcher:Save(PREFIX .. ".json", { room_key = room, webhook = hook, reportScope = Searcher.Session.reportScope }),
	"Could not save searcher settings"
)
assert(Searcher:CacheBoot(), "Could not cache the full searcher script for hopping")
Searcher.Connections[#Searcher.Connections + 1] = Teleport.TeleportInitFailed:Connect(function(player, result, errorMessage)
	if player == Player then
		Searcher.TeleportFailed = true
		Searcher.TeleportFailure = tostring(result or "Teleport failed") .. ": " .. tostring(errorMessage or "No error message")
	end
end)

-- Compact mobile panel. It only reads existing state once per second; it performs no scans or HTTP requests.
do
	local playerGui = Player:WaitForChild("PlayerGui", 15)
	if playerGui then
		local previous = playerGui:FindFirstChild("BubbleHopSearcherStatus")
		if previous then previous:Destroy() end

		local screen = Instance.new("ScreenGui")
		screen.Name = "BubbleHopSearcherStatus"
		screen.ResetOnSpawn = false
		screen.IgnoreGuiInset = true
		screen.DisplayOrder = 9998

		local viewport = workspace.CurrentCamera and workspace.CurrentCamera.ViewportSize
		local width = viewport and math.max(220, math.min(258, viewport.X - 20)) or 248

		local panel = Instance.new("Frame")
		panel.Name = "Panel"
		panel.AnchorPoint = Vector2.new(1, 0)
		panel.Position = UDim2.new(1, -10, 0, 42)
		panel.Size = UDim2.fromOffset(width, 116)
		panel.BackgroundColor3 = Color3.fromRGB(20, 23, 30)
		panel.BackgroundTransparency = 0.08
		panel.BorderSizePixel = 0
		panel.Parent = screen

		local corner = Instance.new("UICorner")
		corner.CornerRadius = UDim.new(0, 8)
		corner.Parent = panel

		local stroke = Instance.new("UIStroke")
		stroke.Color = Color3.fromRGB(90, 105, 130)
		stroke.Transparency = 0.3
		stroke.Thickness = 1
		stroke.Parent = panel

		local title = Instance.new("TextLabel")
		title.BackgroundTransparency = 1
		title.Position = UDim2.fromOffset(10, 6)
		title.Size = UDim2.new(1, -20, 0, 18)
		title.Font = Enum.Font.GothamBold
		title.Text = "BubbleHop · Searcher"
		title.TextColor3 = Color3.fromRGB(235, 239, 247)
		title.TextSize = 12
		title.TextXAlignment = Enum.TextXAlignment.Left
		title.Parent = panel

		local details = Instance.new("TextLabel")
		details.Name = "Details"
		details.BackgroundTransparency = 1
		details.Position = UDim2.fromOffset(10, 28)
		details.Size = UDim2.new(1, -20, 1, -34)
		details.Font = Enum.Font.Code
		details.Text = "Starting..."
		details.TextColor3 = Color3.fromRGB(205, 214, 228)
		details.TextSize = 10
		details.TextWrapped = true
		details.TextXAlignment = Enum.TextXAlignment.Left
		details.TextYAlignment = Enum.TextYAlignment.Top
		details.Parent = panel

		screen.Parent = playerGui
		Searcher.StatusGui = screen

		task.spawn(function()
			while screen.Parent and Searcher:Active() do
				local session = Searcher.Session
				local scan = type(session) == "table" and type(session.scan) == "table" and session.scan or {}
				local scanned = tonumber(scan.servers) or 0
				local pending = type(Searcher.Pending) == "table" and #Searcher.Pending or 0
				local status = tostring(Searcher.Status or "Starting"):gsub("[%c]", " ")
				local lastError = tostring(Searcher.LastError or "none"):gsub("[%c]", " ")
				if #status > 90 then status = status:sub(1, 87) .. "..." end
				if #lastError > 70 then lastError = lastError:sub(1, 67) .. "..." end
				details.Text = "Status: " .. status
					.. "\nScanned: " .. tostring(scanned) .. "   Pending: " .. tostring(pending)
					.. "\nJob: " .. tostring(game.JobId):sub(1, 12)
					.. "\nLast error: " .. lastError
				task.wait(1)
			end
		end)
	end
end

task.spawn(function()
	if bounce and Searcher.Running then
		Searcher.Status = "Back in a server it just scanned. Hopping again"
		pcall(Searcher.Hop, Searcher, nil, {})
	end
	while Searcher:Active() do
		local ok, message = pcall(Searcher.Run, Searcher)
		if not ok then
			local diagnostic = safeDiagnostic(message, CLIENT_KEY, Searcher.Webhook, Searcher.Room)
			Searcher.LastError = diagnostic:sub(1, 180)
			Searcher.Status = "Error: " .. diagnostic:sub(1, 90)
			warn("[BubbleHop Searcher] " .. diagnostic:sub(1, 1000))
			task.wait(3)
		end
	end
end)
