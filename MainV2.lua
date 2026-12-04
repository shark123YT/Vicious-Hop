local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local TeleportService = game:GetService("TeleportService")
local PathfindingService = game:GetService("PathfindingService")
local CoreGui = game:GetService("CoreGui")

local Player = Players.LocalPlayer
local Remotes = ReplicatedStorage:WaitForChild("Events", 15)

local queueTeleport =
	(syn and syn.queue_on_teleport)
	or queue_on_teleport
	or (fluxus and fluxus.queue_on_teleport)
	or (krnl and krnl.queue_on_teleport)

getgenv().HiveBotState = getgenv().HiveBotState or {
	Generation = 0,
	Running = true,
	QueuedForTeleport = false,
}

local State = getgenv().HiveBotState
State.Generation += 1
State.Running = true
State.QueuedForTeleport = false

local App = {
	Generation = State.Generation,
	StatusText = "Initializing...",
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
	title.Text = "Hive Walker & Joiner (Gen " .. tostring(self.Generation) .. ")"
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

function App:GetReloadPayload()
	if getgenv().HiveBotSource and type(getgenv().HiveBotSource) == "string" then
		return getgenv().HiveBotSource
	end
	if getgenv().HiveBotReloadUrl and type(getgenv().HiveBotReloadUrl) == "string" then
		return [[
			task.wait(1)
			loadstring(game:HttpGet(]] .. string.format("%q", getgenv().HiveBotReloadUrl) .. [[))()
		]]
	end
	return nil
end

function App:QueueBeforeTeleport()
	if State.QueuedForTeleport or not queueTeleport then
		return false
	end
	local payload = self:GetReloadPayload()
	if not payload then
		self:SetStatus("No HiveBotSource or HiveBotReloadUrl set for rejoin")
		return false
	end
	local ok = pcall(queueTeleport, payload)
	if ok then
		State.QueuedForTeleport = true
	end
	return ok
end

function App:JoinServer(placeId, jobId)
	local targetPlaceId = placeId or self.Config.DefaultPlaceId or game.PlaceId
	self:SetStatus("Preparing server join...")
	self:QueueBeforeTeleport()

	local ok, err = pcall(function()
		if jobId and jobId ~= "" then
			TeleportService:TeleportToPlaceInstance(targetPlaceId, jobId, Player)
		else
			TeleportService:Teleport(targetPlaceId, Player)
		end
	end)

	if not ok then
		State.QueuedForTeleport = false
		self:SetStatus("Teleport failed: " .. tostring(err))
	end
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

function App:WalkToPosition(goalPos, gen)
	local char = Player.Character or Player.CharacterAdded:Wait()
	local humanoid = char and char:FindFirstChildOfClass("Humanoid")
	local hrp = char and char:FindFirstChild("HumanoidRootPart")
	if not humanoid or not hrp then
		return false
	end

	local path = PathfindingService:CreatePath({
		AgentRadius = 2.5,
		AgentHeight = 5,
		AgentCanJump = true,
	})

	local computed = pcall(function()
		path:ComputeAsync(hrp.Position, goalPos)
	end)

	if computed and path.Status == Enum.PathStatus.Success then
		local waypoints = path:GetWaypoints()
		for _, wp in ipairs(waypoints) do
			if not self:IsRunning(gen) then
				return false
			end
			if wp.Action == Enum.PathWaypointAction.Jump then
				humanoid.Jump = true
			end
			humanoid:MoveTo(wp.Position)

			local reached = false
			local conn
			conn = humanoid.MoveToFinished:Connect(function(ok)
				reached = ok
				if conn then
					conn:Disconnect()
				end
			end)

			local t0 = os.clock()
			while not reached and (os.clock() - t0) < self.Config.WaypointTimeout and self:IsRunning(gen) do
				if (hrp.Position - wp.Position).Magnitude <= self.Config.ArrivalDistance then
					reached = true
					break
				end
				task.wait(0.05)
			end
			if conn then
				conn:Disconnect()
			end
		end
	else
		-- Fallback direct walk (no CFrame teleport)
		humanoid:MoveTo(goalPos)
		local t0 = os.clock()
		while (os.clock() - t0) < self.Config.WaypointTimeout and self:IsRunning(gen) do
			if (hrp.Position - goalPos).Magnitude <= self.Config.ArrivalDistance then
				break
			end
			task.wait(0.1)
		end
	end

	return (hrp.Position - goalPos).Magnitude <= (self.Config.ArrivalDistance + 3)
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

		for _, platContainer in ipairs(platformsFolder:GetChildren()) do
			if not self:IsRunning(gen) then
				return false
			end

			local owner = platContainer:FindFirstChild("PlayerRef")
			local hiveRef = platContainer:FindFirstChild("Hive")
			local hiveModel = hiveRef and hiveRef:IsA("ObjectValue") and hiveRef.Value or platContainer:FindFirstChild("Hive")
			local hiveId = hiveModel and hiveModel:FindFirstChild("HiveID")
			local goalPos = self:GetSlotTargetPosition(platContainer)

			if owner and owner:IsA("ObjectValue") and owner.Value == nil and goalPos and hiveId then
				self:SetStatus("Walking to hive #" .. tostring(hiveId.Value) .. "...")
				self:WalkToPosition(goalPos, gen)

				for _ = 1, 3 do
					if not self:IsRunning(gen) then
						return false
					end
					self:FireClaimRemote(hiveId.Value)
					task.wait(self.Config.ClaimRetryDelay)
					if self:OwnHive() then
						self:SetStatus("Claimed hive #" .. tostring(hiveId.Value))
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

function App:MainLoop()
	local gen = self.Generation
	self:BuildUI()

	if not self:WaitGameData(gen) then
		self:SetStatus("Timed out waiting for game data")
		return
	end

	self:SetStatus("Loaded; checking hive...")
	self:ClaimHive(gen)

	while self:IsRunning(gen) do
		if not self:OwnHive() then
			self:SetStatus("No hive owned; pathfinding to slot...")
			self:ClaimHive(gen)
		else
			self:SetStatus("Active and holding hive")
		end
		task.wait(self.Config.LoopInterval)
	end
end

task.spawn(function()
	App:MainLoop()
end)
