local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local TeleportService = game:GetService("TeleportService")
local PathfindingService = game:GetService("PathfindingService")
local CoreGui = game:GetService("CoreGui")
local HttpService = game:GetService("HttpService")

local Player = Players.LocalPlayer
local Remotes = ReplicatedStorage:WaitForChild("Events", 15)

-- Configuration for the Main script using your shared Room Key
getgenv().room_key = "bh_588365383_25d694b5723a498a9a214681"
local RELAY = "https://relay.bubblevichop.party"
local CLIENT_KEY = "d4cc699732f9386de040210884beeec0f9cf54c44e421e39b351fa8c0da7abf0"

getgenv().HiveBotState = getgenv().HiveBotState or {
	Generation = 0,
	Running = true,
}

local State = getgenv().HiveBotState
State.Generation += 1
State.Running = true

local App = {
	Generation = State.Generation,
	StatusText = "Initializing...",
	LastCursor = "2m",
	Config = {
		ClaimRetries = 3,
		ClaimRetryDelay = 0.35,
		LoopInterval = 1.0,
		WaypointTimeout = 6,
		ArrivalDistance = 5,
		DefaultPlaceId = game.PlaceId,
	},
}

function App:IsRunning(gen)
	return State.Running and State.Generation == (gen or self.Generation)
end

function App:SetStatus(msg)
	self.StatusText = tostring(msg)
	print("[HiveBot] " .. self.StatusText)
	if self.UI and self.UI.StatusLabel then
		self.UI.StatusLabel.Text = "Status: " .. self.StatusText
	end
	if self.UI and self.UI.HiveLabel then
		local owned = self:OwnHive()
		self.UI.HiveLabel.Text = "Hive: " .. (owned and owned.Name or "None")
	end
end

function App:BuildUI()
	local parentGui = Player:FindFirstChildOfClass("PlayerGui")
	pcall(function()
		if CoreGui and CoreGui:FindFirstChild("HiveBotUI") then
			CoreGui.HiveBotUI:Destroy()
		end
	end)
	if parentGui and parentGui:FindFirstChild("HiveBotUI") then
		parentGui.HiveBotUI:Destroy()
	end

	local screenGui = Instance.new("ScreenGui")
	screenGui.Name = "HiveBotUI"
	screenGui.ResetOnSpawn = false
	screenGui.ZIndexBehavior = Enum.ZIndexBehavior.Sibling

	local targetParent = parentGui
	if not targetParent then
		pcall(function()
			targetParent = CoreGui
		end)
	end
	screenGui.Parent = targetParent

	local frame = Instance.new("Frame")
	frame.Name = "MainFrame"
	frame.Size = UDim2.fromOffset(270, 165)
	frame.Position = UDim2.fromOffset(20, 120)
	frame.BackgroundColor3 = Color3.fromRGB(24, 26, 32)
	frame.BorderSizePixel = 0
	frame.Active = true
	frame.Draggable = true
	frame.Parent = screenGui

	local corner = Instance.new("UICorner")
	corner.CornerRadius = UDim.new(0, 8)
	corner.Parent = frame

	local title = Instance.new("TextLabel")
	title.Size = UDim2.new(1, -16, 0, 26)
	title.Position = UDim2.fromOffset(8, 6)
	title.BackgroundTransparency = 1
	title.Text = "Advanced Pathfinding & Vicious Killer"
	title.TextColor3 = Color3.fromRGB(240, 244, 248)
	title.TextSize = 14
	title.Font = Enum.Font.GothamBold
	title.TextXAlignment = Enum.TextXAlignment.Left
	title.Parent = frame

	local hiveLabel = Instance.new("TextLabel")
	hiveLabel.Size = UDim2.new(1, -16, 0, 20)
	hiveLabel.Position = UDim2.fromOffset(8, 34)
	hiveLabel.BackgroundTransparency = 1
	hiveLabel.Text = "Hive: None"
	hiveLabel.TextColor3 = Color3.fromRGB(150, 220, 170)
	hiveLabel.TextSize = 12
	hiveLabel.Font = Enum.Font.Gotham
	hiveLabel.TextXAlignment = Enum.TextXAlignment.Left
	hiveLabel.Parent = frame

	local statusLabel = Instance.new("TextLabel")
	statusLabel.Size = UDim2.new(1, -16, 0, 36)
	statusLabel.Position = UDim2.fromOffset(8, 54)
	statusLabel.BackgroundTransparency = 1
	statusLabel.Text = "Status: " .. self.StatusText
	statusLabel.TextColor3 = Color3.fromRGB(200, 206, 214)
	statusLabel.TextSize = 12
	statusLabel.Font = Enum.Font.Gotham
	statusLabel.TextWrapped = true
	statusLabel.TextXAlignment = Enum.TextXAlignment.Left
	statusLabel.TextYAlignment = Enum.TextYAlignment.Top
	statusLabel.Parent = frame

	local function makeButton(text, xOffset, color)
		local btn = Instance.new("TextButton")
		btn.Size = UDim2.fromOffset(78, 28)
		btn.Position = UDim2.fromOffset(xOffset, 124)
		btn.BackgroundColor3 = color
		btn.BorderSizePixel = 0
		btn.Text = text
		btn.TextColor3 = Color3.fromRGB(255, 255, 255)
		btn.TextSize = 12
		btn.Font = Enum.Font.GothamBold
		btn.Parent = frame

		local btnCorner = Instance.new("UICorner")
		btnCorner.CornerRadius = UDim.new(0, 6)
		btnCorner.Parent = btn
		return btn
	end

	local claimBtn = makeButton("Claim", 8, Color3.fromRGB(46, 125, 50))
	local toggleBtn = makeButton("Pause", 96, Color3.fromRGB(65, 90, 140))
	local rejoinBtn = makeButton("Rejoin", 184, Color3.fromRGB(160, 65, 65))

	claimBtn.MouseButton1Click:Connect(function()
		task.spawn(function()
			self:ClaimHive(self.Generation)
		end)
	end)

	toggleBtn.MouseButton1Click:Connect(function()
		State.Running = not State.Running
		toggleBtn.Text = State.Running and "Pause" or "Resume"
		self:SetStatus(State.Running and "Resumed" or "Paused")
	end)

	rejoinBtn.MouseButton1Click:Connect(function()
		task.spawn(function()
			self:JoinServer(self.Config.DefaultPlaceId)
		end)
	end)

	self.UI = {
		Gui = screenGui,
		HiveLabel = hiveLabel,
		StatusLabel = statusLabel,
		ToggleButton = toggleBtn,
	}
end

function App:JoinServer(placeId, jobId)
	local targetPlaceId = placeId or self.Config.DefaultPlaceId or game.PlaceId
	self:SetStatus("Teleporting to job: " .. tostring(jobId))

	pcall(function()
		if jobId and jobId ~= "" then
			TeleportService:TeleportToPlaceInstance(targetPlaceId, jobId, Player)
		else
			TeleportService:Teleport(targetPlaceId, Player)
		end
	end)
end

function App:WaitGameData(gen)
	local deadline = os.clock() + 30
	while os.clock() < deadline and self:IsRunning(gen) do
		local hasCore = Player:FindFirstChild("CoreStats") or Player:FindFirstChild("Stats")
		local hasHoneycomb = Player:FindFirstChild("Honeycomb")
		if workspace:FindFirstChild("HivePlatforms") and (hasCore or hasHoneycomb) then
			return true
		end
		task.wait(0.25)
	end
	return workspace:FindFirstChild("HivePlatforms") ~= nil
end

function App:OwnHive()
	local platformsFolder = workspace:FindFirstChild("HivePlatforms")
	if not platformsFolder then
		return nil
	end
	for _, platContainer in ipairs(platformsFolder:GetChildren()) do
		local playerRef = platContainer:FindFirstChild("PlayerRef")
		if playerRef and playerRef:IsA("ObjectValue") and playerRef.Value == Player then
			return platContainer
		end
	end
	return nil
end

function App:GetSlotTargetPosition(platContainer)
	local platform = platContainer:FindFirstChild("Platform")
	if platform and platform:IsA("BasePart") then
		return platform.Position + Vector3.new(0, 2, 0)
	end
	local hiveRef = platContainer:FindFirstChild("Hive")
	local hiveModel = hiveRef and hiveRef:IsA("ObjectValue") and hiveRef.Value or platContainer:FindFirstChild("Hive")
	if hiveModel and hiveModel:IsA("Model") then
		local primary = hiveModel.PrimaryPart or hiveModel:FindFirstChildWhichIsA("BasePart", true)
		if primary then
			return primary.Position + Vector3.new(0, 2, 0)
		end
	end
	return nil
end

-- Robust Pathfinding with anti-stuck, jump logic, and waypoint iteration
function App:WalkToPosition(goalPos, gen)
	local char = Player.Character or Player.CharacterAdded:Wait()
	local humanoid = char and char:FindFirstChildOfClass("Humanoid")
	local hrp = char and char:FindFirstChild("HumanoidRootPart")
	if not humanoid or not hrp then
		return false
	end

	local path = PathfindingService:CreatePath({
		AgentRadius = 2.0,
		AgentHeight = 5,
		AgentCanJump = true,
		WaypointSpacing = 4,
	})

	local computed = pcall(function()
		path:ComputeAsync(hrp.Position, goalPos)
	end)

	if computed and path.Status == Enum.PathStatus.Success then
		local waypoints = path:GetWaypoints()
		for index, wp in ipairs(waypoints) do
			if not self:IsRunning(gen) then
				return false
			end

			if wp.Action == Enum.PathWaypointAction.Jump then
				humanoid.Jump = true
			end

			humanoid:MoveTo(wp.Position)

			local reached = false
			local connection
			connection = humanoid.MoveToFinished:Connect(function(success)
				reached = true
				if connection then
					connection:Disconnect()
				end
			end)

			local startTime = os.clock()
			while not reached and (os.clock() - startTime) < self.Config.WaypointTimeout and self:IsRunning(gen) do
				if (hrp.Position - wp.Position).Magnitude <= self.Config.ArrivalDistance then
					reached = true
					break
				end
				-- Anti-stuck check: if stuck vertically or horizontally, force a jump
				if humanoid.MoveDirection.Magnitude > 0 and hrp.Velocity.Magnitude < 2 then
					humanoid.Jump = true
				end
				task.wait(0.05)
			end

			if connection then
				connection:Disconnect()
			end
		end
	else
		-- Fallback direct movement with anti-stuck jumping
		humanoid:MoveTo(goalPos)
		local startTime = os.clock()
		while (os.clock() - startTime) < self.Config.WaypointTimeout and self:IsRunning(gen) do
			if (hrp.Position - goalPos).Magnitude <= self.Config.ArrivalDistance then
				break
			end
			if hrp.Velocity.Magnitude < 2 then
				humanoid.Jump = true
			end
			task.wait(0.1)
		end
	end

	return (hrp.Position - goalPos).Magnitude <= (self.Config.ArrivalDistance + 5)
end

function App:FireClaimRemote(hiveId)
	if not Remotes then
		return false
	end
	local claimRemote = Remotes:FindFirstChild("ClaimHive", true)
	if claimRemote and claimRemote:IsA("RemoteEvent") then
		claimRemote:FireServer(hiveId)
		return true
	end
	if claimRemote and claimRemote:IsA("RemoteFunction") then
		pcall(function()
			claimRemote:InvokeServer(hiveId)
		end)
		return true
	end
	return false
end

function App:ClaimHive(gen)
	gen = gen or self.Generation
	if self:OwnHive() then
		self:SetStatus("Already owns a hive")
		return true
	end

	local platformsFolder = workspace:FindFirstChild("HivePlatforms")
	if not platformsFolder then
		self:SetStatus("HivePlatforms not found")
		return false
	end

	for attempt = 1, self.Config.ClaimRetries do
		if not self:IsRunning(gen) then
			return false
		end
		if self:OwnHive() then
			self:SetStatus("Hive claimed")
			return true
		end

		local platforms = platformsFolder:GetChildren()
		for _, platContainer in ipairs(platforms) do
			if not self:IsRunning(gen) then
				return false
			end

			local owner = platContainer:FindFirstChild("PlayerRef")
			local hiveRef = platContainer:FindFirstChild("Hive")
			local hiveModel = hiveRef and hiveRef:IsA("ObjectValue") and hiveRef.Value or platContainer:FindFirstChild("Hive")
			local hiveId = hiveModel and hiveModel:FindFirstChild("HiveID")
			local goalPos = self:GetSlotTargetPosition(platContainer)

			if owner and owner:IsA("ObjectValue") and owner.Value == nil and goalPos and hiveId then
				self:SetStatus("Pathfinding to hive slot...")
				self:WalkToPosition(goalPos, gen)

				for _ = 1, 3 do
					if not self:IsRunning(gen) then
						return false
					end
					self:FireClaimRemote(hiveId.Value)
					task.wait(self.Config.ClaimRetryDelay)
					if self:OwnHive() then
						self:SetStatus("Claimed hive slot")
						return true
					end
				end
			end
		end

		task.wait(0.4)
	end

	self:SetStatus("Could not claim a hive")
	return self:OwnHive() ~= nil
end

function App:GetViciousBee()
	local monsters = workspace:FindFirstChild("Monsters")
	if not monsters then return nil end
	for _, monster in ipairs(monsters:GetChildren()) do
		if monster.Name:find("Vicious Bee", 1, true) then
			local humanoid = monster:FindFirstChildOfClass("Humanoid")
			if humanoid and humanoid.Health > 0 then
				return monster
			end
		end
	end
	return nil
end

-- Advanced pathfinding movement toward the Vicious Bee instead of instant CFrame snapping
function App:AttackViciousBee(vicious)
	self:SetStatus("Navigating to Vicious Bee...")
	while vicious and vicious.Parent and self:IsRunning() do
		local humanoid = vicious:FindFirstChildOfClass("Humanoid")
		if not humanoid or humanoid.Health <= 0 then break end

		local vicHrp = vicious:FindFirstChild("HumanoidRootPart") or vicious:FindFirstChildWhichIsA("BasePart")
		if vicHrp then
			-- Walk using pathfinding towards the target position
			self:WalkToPosition(vicHrp.Position + Vector3.new(0, 2, 0), self.Generation)
		end
		task.wait(0.5)
	end
	self:SetStatus("Vicious Bee defeated!")
end

function App:GetTopic(room)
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

function App:PollAltFindings()
	local req = request or http_request or (syn and syn.request)
	if not req then return nil end
	
	local topic = self:GetTopic(getgenv().room_key)
	local url = RELAY .. "/" .. topic .. "/json?poll=1&since=" .. HttpService:UrlEncode(self.LastCursor)
	
	local success, res = pcall(function()
		return req({
			Url = url,
			Method = "GET",
			Headers = { ["X-BubbleHop-Client"] = CLIENT_KEY }
		})
	end)

	if success and res and res.StatusCode == 200 then
		for line in res.Body:gmatch("[^\r\n]+") do
			local ok, envelope = pcall(HttpService.JSONDecode, HttpService, line)
			if ok and type(envelope) == "table" and type(envelope.id) == "string" then
				self.LastCursor = envelope.id
				if type(envelope.message) == "string" then
					local decoded, message = pcall(HttpService.JSONDecode, HttpService, envelope.message)
					if decoded and type(message) == "table" then
						if message.t == "vic" and message.job and message.job ~= game.JobId then
							return message.job
						end
					end
				end
			end
		end
	end
	return nil
end

function App:MainLoop()
	local gen = self.Generation
	self:BuildUI()

	if not self:WaitGameData(gen) then
		self:SetStatus("Timed out waiting for game data")
		return
	end

	self:SetStatus("Claiming hive...")
	self:ClaimHive(gen)

	while self:IsRunning(gen) do
		-- Strict lock: If a Vicious Bee exists in the current server, pathfind and defeat it without polling/teleporting
		local vicious = self:GetViciousBee()
		if vicious then
			self:SetStatus("Vicious Bee active! Locking focus to defeat it...")
			while self:GetViciousBee() and self:IsRunning(gen) do
				self:AttackViciousBee(vicious)
				task.wait(0.5)
			end
			self:SetStatus("Vicious Bee defeated! Resuming scanning...")
		else
			-- Only check alt findings if no Vicious Bee is present
			self:SetStatus("Checking alt signals from relay...")
			local targetJob = self:PollAltFindings()
			if targetJob then
				self:SetStatus("Target server found! Joining...")
				self:JoinServer(game.PlaceId, targetJob)
				task.wait(10)
			end
		end

		if not self:OwnHive() then
			self:SetStatus("Claiming hive slot...")
			self:ClaimHive(gen)
		end
		
		task.wait(1.0)
	end
end

task.spawn(function()
	App:MainLoop()
end)
