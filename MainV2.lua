if getgenv and getgenv().__VIC_BH_MAIN_LOADED then
	return
end
if getgenv then
	getgenv().__VIC_BH_MAIN_LOADED = true
end

if not game:IsLoaded() then
	game.Loaded:Wait()
end

local Players = game:GetService("Players")
local HttpService = game:GetService("HttpService")
local TeleportService = game:GetService("TeleportService")
local PathfindingService = game:GetService("PathfindingService")
local CoreGui = game:GetService("CoreGui")
local Workspace = game:GetService("Workspace")

local Player = Players.LocalPlayer
while not Player do
	task.wait(0.2)
	Player = Players.LocalPlayer
end

local CONFIG = {
	RoomKey = "bh_588365383_25d694b5723a498a9a214681",
	Relay = "https://relay.bubblevichop.party",
	ClientKey = "d4cc699732f9386de040210884beeec0f9cf54c44e421e39b351fa8c0da7abf0",
	PlaceId = 1537690962,
	PollInterval = 4,
	MaxFindingAge = 240,
	OrbitRadius = 18,
	SinceWindow = "2m"
}

local Request = request or http_request or (syn and syn.request)
local Queue = queue_on_teleport or queueonteleport or (syn and syn.queue_on_teleport)

local function deriveTopic(room)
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

local TOPIC = deriveTopic(CONFIG.RoomKey)

local state = {
	enabled = true,
	status = "Starting...",
	polls = 0,
	hops = 0,
	lastJob = "None",
	lastField = "-",
	cursor = nil,
	candidates = {},
	goneKeys = {},
	takenJobs = {}
}

local gui = {}

local function logMsg(text, isWarn)
	local stamped = string.format("[%s] %s", os.date("%H:%M:%S"), tostring(text))
	if isWarn then
		warn("[VicMain] " .. stamped)
	else
		print("[VicMain] " .. stamped)
	end

	if gui.Log then
		local merged = gui.Log.Text == "" and stamped or (gui.Log.Text .. "\n" .. stamped)
		local lines = {}
		for l in string.gmatch(merged, "[^\n]+") do
			table.insert(lines, l)
		end
		while #lines > 13 do
			table.remove(lines, 1)
		end
		gui.Log.Text = table.concat(lines, "\n")
	end
end

local function setStatus(text)
	state.status = text
	if gui.Status then
		gui.Status.Text = "Status: " .. text
	end
end

local function updateStats()
	if gui.Stats then
		gui.Stats.Text = string.format(
			"Polls: %d | Hops: %d | Field: %s | Job: %s",
			state.polls,
			state.hops,
			state.lastField,
			string.sub(tostring(state.lastJob), 1, 8)
		)
	end
end

local function buildGui()
	local sg = Instance.new("ScreenGui")
	sg.Name = "VicBhMainGui"
	sg.ResetOnSpawn = false

	local attached = false
	if gethui then
		attached = pcall(function()
			local old = gethui():FindFirstChild("VicBhMainGui")
			if old then old:Destroy() end
			sg.Parent = gethui()
		end) and sg.Parent ~= nil
	end
	if not attached then
		attached = pcall(function()
			local old = CoreGui:FindFirstChild("VicBhMainGui")
			if old then old:Destroy() end
			sg.Parent = CoreGui
		end) and sg.Parent ~= nil
	end
	if not attached then
		local pGui = Player:WaitForChild("PlayerGui", 10)
		if pGui then
			local old = pGui:FindFirstChild("VicBhMainGui")
			if old then old:Destroy() end
			sg.Parent = pGui
			attached = sg.Parent ~= nil
		end
	end
	if not attached then return end

	local frame = Instance.new("Frame")
	frame.Size = UDim2.new(0, 370, 0, 230)
	frame.Position = UDim2.new(0, 16, 0.5, -115)
	frame.BackgroundColor3 = Color3.fromRGB(22, 24, 30)
	frame.BorderSizePixel = 0
	frame.Active = true
	frame.Draggable = true
	frame.Parent = sg
	Instance.new("UICorner", frame).CornerRadius = UDim.new(0, 8)

	local title = Instance.new("TextLabel")
	title.Size = UDim2.new(1, -105, 0, 26)
	title.Position = UDim2.new(0, 10, 0, 6)
	title.BackgroundTransparency = 1
	title.Text = "Vicious Hopper Main"
	title.TextColor3 = Color3.fromRGB(245, 247, 250)
	title.Font = Enum.Font.GothamBold
	title.TextSize = 14
	title.TextXAlignment = Enum.TextXAlignment.Left
	title.Parent = frame

	local btn = Instance.new("TextButton")
	btn.Size = UDim2.new(0, 84, 0, 24)
	btn.Position = UDim2.new(1, -94, 0, 8)
	btn.BackgroundColor3 = Color3.fromRGB(46, 160, 67)
	btn.Text = "ACTIVE"
	btn.TextColor3 = Color3.new(1, 1, 1)
	btn.Font = Enum.Font.GothamBold
	btn.TextSize = 11
	btn.Parent = frame
	Instance.new("UICorner", btn).CornerRadius = UDim.new(0, 6)

	local statusLbl = Instance.new("TextLabel")
	statusLbl.Size = UDim2.new(1, -20, 0, 18)
	statusLbl.Position = UDim2.new(0, 10, 0, 35)
	statusLbl.BackgroundTransparency = 1
	statusLbl.Text = "Status: " .. state.status
	statusLbl.TextColor3 = Color3.fromRGB(125, 205, 255)
	statusLbl.Font = Enum.Font.GothamSemibold
	statusLbl.TextSize = 12
	statusLbl.TextXAlignment = Enum.TextXAlignment.Left
	statusLbl.TextTruncate = Enum.TextTruncate.AtEnd
	statusLbl.Parent = frame

	local statsLbl = Instance.new("TextLabel")
	statsLbl.Size = UDim2.new(1, -20, 0, 18)
	statsLbl.Position = UDim2.new(0, 10, 0, 54)
	statsLbl.BackgroundTransparency = 1
	statsLbl.TextColor3 = Color3.fromRGB(180, 185, 195)
	statsLbl.Font = Enum.Font.Code
	statsLbl.TextSize = 11
	statsLbl.TextXAlignment = Enum.TextXAlignment.Left
	statsLbl.TextTruncate = Enum.TextTruncate.AtEnd
	statsLbl.Parent = frame

	local logLbl = Instance.new("TextLabel")
	logLbl.Size = UDim2.new(1, -20, 1, -82)
	logLbl.Position = UDim2.new(0, 10, 0, 76)
	logLbl.BackgroundColor3 = Color3.fromRGB(14, 16, 20)
	logLbl.BorderSizePixel = 0
	logLbl.Text = ""
	logLbl.TextColor3 = Color3.fromRGB(215, 220, 230)
	logLbl.Font = Enum.Font.Code
	logLbl.TextSize = 11
	logLbl.TextXAlignment = Enum.TextXAlignment.Left
	logLbl.TextYAlignment = Enum.TextYAlignment.Top
	logLbl.TextWrapped = true
	logLbl.Parent = frame
	Instance.new("UICorner", logLbl).CornerRadius = UDim.new(0, 6)

	btn.MouseButton1Click:Connect(function()
		state.enabled = not state.enabled
		if state.enabled then
			btn.Text = "ACTIVE"
			btn.BackgroundColor3 = Color3.fromRGB(46, 160, 67)
			setStatus("Resumed")
			logMsg("Main loop enabled.")
		else
			btn.Text = "PAUSED"
			btn.BackgroundColor3 = Color3.fromRGB(180, 60, 60)
			setStatus("Paused")
			logMsg("Main loop paused.")
		end
	end)

	gui.Status = statusLbl
	gui.Stats = statsLbl
	gui.Log = logLbl
	updateStats()
end

buildGui()
logMsg("Topic: " .. TOPIC .. " | Job: " .. string.sub(tostring(game.JobId), 1, 8))

local function httpGet(url)
	if Request then
		local ok, res = pcall(Request, {
			Url = url,
			Method = "GET",
			Headers = { ["X-BubbleHop-Client"] = CONFIG.ClientKey }
		})
		if not ok or type(res) ~= "table" then
			return false, tostring(res)
		end
		if res.StatusCode and (res.StatusCode < 200 or res.StatusCode >= 300) then
			return false, "HTTP " .. tostring(res.StatusCode)
		end
		return true, tostring(res.Body or "")
	end

	local ok, body = pcall(function()
		return game:HttpGet(url)
	end)
	return ok, tostring(body or "")
end

local function httpPost(url, payload)
	local body = HttpService:JSONEncode(payload)
	if Request then
		pcall(Request, {
			Url = url,
			Method = "POST",
			Headers = {
				["Content-Type"] = "text/plain",
				["X-BubbleHop-Client"] = CONFIG.ClientKey
			},
			Body = body
		})
	else
		pcall(function()
			HttpService:PostAsync(url, body, Enum.HttpContentType.ApplicationJson)
		end)
	end
end

local function getCharacter()
	local char = Player.Character or Player.CharacterAdded:Wait()
	return char, char:WaitForChild("Humanoid"), char:WaitForChild("HumanoidRootPart")
end

getCharacter()

local function pathfindGroundTo(targetPos)
	if not state.enabled or not targetPos then return end
	local _, hum, root = getCharacter()
	if (root.Position - targetPos).Magnitude < 5 then
		hum:MoveTo(targetPos)
		return
	end

	local path = PathfindingService:CreatePath({
		AgentRadius = 2.5,
		AgentHeight = 5.5,
		AgentCanJump = true,
		AgentCanClimb = true
	})

	local ok = pcall(function()
		path:ComputeAsync(root.Position, targetPos)
	end)

	if ok and path.Status == Enum.PathStatus.Success then
		local waypoints = path:GetWaypoints()
		for i = 2, #waypoints do
			if not state.enabled then break end
			local wp = waypoints[i]
			if wp.Action == Enum.PathWaypointAction.Jump then
				hum.Jump = true
			end
			hum:MoveTo(wp.Position)
			local reached = hum.MoveToFinished:Wait(2.5)
			if not reached then
				hum:MoveTo(wp.Position)
				hum.MoveToFinished:Wait(1.2)
			end
		end
	else
		hum:MoveTo(targetPos)
		hum.MoveToFinished:Wait(2)
	end
end

local function getFieldPosition(fieldName)
	if type(fieldName) ~= "string" then return nil end
	local zones = Workspace:FindFirstChild("FlowerZones")
	if zones then
		local zone = zones:FindFirstChild(fieldName)
		if zone and zone:IsA("BasePart") then
			return zone.Position + Vector3.new(0, 2, 0)
		end
	end
	return nil
end

local function findViciousInServer()
	local monsters = Workspace:FindFirstChild("Monsters")
	if monsters then
		for _, mob in ipairs(monsters:GetChildren()) do
			if string.find(mob.Name, "Vicious Bee", 1, true) then
				local hrp = mob:FindFirstChild("HumanoidRootPart") or mob:FindFirstChildWhichIsA("BasePart")
				if hrp then
					return hrp.Position, true
				end
			end
		end
	end

	local particles = Workspace:FindFirstChild("Particles")
	local thorns = particles and particles:FindFirstChild("WTs")
	if thorns then
		for _, obj in ipairs(thorns:GetChildren()) do
			if obj.Name == "WaitingThorn" and obj:IsA("BasePart") then
				return obj.Position, false
			end
		end
	end

	return nil, false
end

local function fightViciousOnGround(reportedField)
	logMsg("Vicious target found. Pathfinding on ground...")
	local walkedToField = false

	while state.enabled do
		local pos, spawned = findViciousInServer()
		if not pos then
			if not walkedToField and reportedField then
				local fPos = getFieldPosition(reportedField)
				if fPos then
					setStatus("Pathfinding to " .. reportedField)
					pathfindGroundTo(fPos)
					walkedToField = true
					task.wait(0.5)
					continue
				end
			end
			logMsg("No Vicious target left in server.")
			break
		end

		if not spawned then
			setStatus("Walking to WaitingThorn")
			pathfindGroundTo(pos)
			task.wait(0.4)
		else
			setStatus("Pathfinding & orbiting Vicious")
			local angle = os.clock() * 2.1
			local orbitTarget = pos + Vector3.new(
				math.cos(angle) * CONFIG.OrbitRadius,
				0,
				math.sin(angle) * CONFIG.OrbitRadius
			)
			pathfindGroundTo(orbitTarget)
		end

		local collectibles = Workspace:FindFirstChild("Collectibles")
		if collectibles then
			for _, token in ipairs(collectibles:GetChildren()) do
				if not state.enabled then break end
				if token:IsA("BasePart") and token.Transparency < 0.5 then
					local _, _, root = getCharacter()
					if (token.Position - root.Position).Magnitude < 28 then
						pathfindGroundTo(token.Position)
					end
				end
			end
		end

		task.wait(0.15)
	end
end

local function pollRelay()
	state.polls += 1
	updateStats()

	local sinceParam = state.cursor and HttpService:UrlEncode(state.cursor) or CONFIG.SinceWindow
	local url = string.format("%s/%s/json?poll=1&since=%s", CONFIG.Relay, TOPIC, sinceParam)
	local ok, body = httpGet(url)
	if not ok then
		logMsg("Poll failed: " .. body, true)
		return
	end

	local now = os.time()
	for line in string.gmatch(body, "[^\r\n]+") do
		local dOk, env = pcall(function()
			return HttpService:JSONDecode(line)
		end)
		if dOk and type(env) == "table" and type(env.message) == "string" then
			if type(env.id) == "string" then
				state.cursor = env.id
			end
			local mOk, msg = pcall(function()
				return HttpService:JSONDecode(env.message)
			end)
			if mOk and type(msg) == "table" and type(msg.job) == "string" and #msg.job >= 10 then
				if msg.t == "vic" then
					local key = msg.job .. ":" .. tostring(msg.field or "")
					state.goneKeys[key] = nil
					if not state.takenJobs[msg.job] then
						state.candidates[msg.job] = {
							job = msg.job,
							field = tostring(msg.field or "Unknown"),
							lvl = tonumber(msg.lvl) or 0,
							seenAt = now
						}
					end
				elseif msg.t == "gone" then
					local key = msg.job .. ":" .. tostring(msg.field or "")
					state.goneKeys[key] = now
					if state.candidates[msg.job] and state.candidates[msg.job].field == tostring(msg.field or "") then
						state.candidates[msg.job] = nil
					end
				elseif msg.t == "take" then
					state.takenJobs[msg.job] = now
					state.candidates[msg.job] = nil
				end
			end
		end
	end

	for jobId, cand in pairs(state.candidates) do
		if now - cand.seenAt > CONFIG.MaxFindingAge or state.takenJobs[jobId] then
			state.candidates[jobId] = nil
		end
	end
	for jobId, at in pairs(state.takenJobs) do
		if now - at > 600 then
			state.takenJobs[jobId] = nil
		end
	end
	for k, at in pairs(state.goneKeys) do
		if now - at > 120 then
			state.goneKeys[k] = nil
		end
	end
end

local function pickCandidate()
	local best = nil
	for jobId, cand in pairs(state.candidates) do
		local key = jobId .. ":" .. cand.field
		if jobId ~= game.JobId and not state.takenJobs[jobId] and not state.goneKeys[key] then
			if not best or cand.seenAt > best.seenAt then
				best = cand
			end
		end
	end
	return best
end

local function queueSelfForHop()
	if not Queue then
		logMsg("No queue_on_teleport found; put script in autoexec to persist.", true)
		return
	end

	local selfCode
	pcall(function()
		if debug and debug.info then
			local src = debug.info(1, "s")
			if type(src) == "string" and src:sub(1, 1) == "@" and readfile and isfile then
				local path = src:sub(2)
				if isfile(path) then
					selfCode = readfile(path)
				end
			end
		end
	end)

	if not selfCode and getscriptbytecode and decompile then
		pcall(function()
			local fn = (getfenv and getfenv(1) and getfenv(1).script)
			if fn then
				selfCode = decompile(fn)
			end
		end)
	end

	if type(selfCode) == "string" and #selfCode > 200 then
		pcall(function()
			Queue([[
				if getgenv then
					getgenv().__VIC_BH_MAIN_LOADED = false
				end
				if not game:IsLoaded() then
					game.Loaded:Wait()
				end
				task.wait(1.5)
			]] .. "\n" .. selfCode)
		end)
	else
		pcall(function()
			Queue([[
				if getgenv then
					getgenv().__VIC_BH_MAIN_LOADED = false
				end
			]])
		end)
		logMsg("Note: save script to autoexec if it does not auto-run after hop.", true)
	end
end

task.spawn(function()
	while true do
		if state.enabled then
			local pos = findViciousInServer()
			if pos then
				fightViciousOnGround(state.lastField)
			else
				setStatus("Polling " .. TOPIC)
				pollRelay()
				local cand = pickCandidate()
				if cand then
					state.takenJobs[cand.job] = os.time()
					state.candidates[cand.job] = nil
					state.lastJob = cand.job
					state.lastField = cand.field
					state.hops += 1
					updateStats()

					setStatus("Claiming & hopping to " .. cand.field)
					logMsg("Hopping to " .. cand.field .. " (" .. string.sub(cand.job, 1, 8) .. ")")

					httpPost(CONFIG.Relay .. "/" .. TOPIC, {
						t = "take",
						job = cand.job,
						by = Player.Name
					})

					queueSelfForHop()
					local tpOk, tpErr = pcall(function()
						TeleportService:TeleportToPlaceInstance(CONFIG.PlaceId, cand.job, Player)
					end)
					if not tpOk then
						logMsg("Teleport error: " .. tostring(tpErr), true)
					end
					task.wait(5)
				end
			end
		end
		task.wait(CONFIG.PollInterval)
	end
end)
