if getgenv and getgenv().__VIC_ALT_HOPPER_LOADED then
    return
end
if getgenv then
    getgenv().__VIC_ALT_HOPPER_LOADED = true
end

if not game:IsLoaded() then
    game.Loaded:Wait()
end

local Players = game:GetService("Players")
local HttpService = game:GetService("HttpService")
local TeleportService = game:GetService("TeleportService")
local CoreGui = game:GetService("CoreGui")
local Workspace = game:GetService("Workspace")

local Player = Players.LocalPlayer
while not Player do
    task.wait(0.2)
    Player = Players.LocalPlayer
end

local CONFIG = {
    Key = "bh_588365383_25d694b5723a498a9a214681",
    RelayBaseUrl = "https://ntfy.sh",
    PlaceId = game.PlaceId,
    MaxReportAge = 180,
    OrbitRadius = 18
}

local SCRIPT_SOURCE = [[
local Players = game:GetService("Players")
local HttpService = game:GetService("HttpService")
local TeleportService = game:GetService("TeleportService")
local CoreGui = game:GetService("CoreGui")
local Workspace = game:GetService("Workspace")

local CONFIG = {
    Key = "bh_588365383_25d694b5723a498a9a214681",
    RelayBaseUrl = "https://ntfy.sh",
    PlaceId = game.PlaceId,
    MaxReportAge = 180,
    OrbitRadius = 18
}

local Player = Players.LocalPlayer
local state = {
    enabled = true,
    status = "Starting...",
    lastJobId = "None",
    polls = 0,
    hopAttempts = 0
}

local function getTopic(key)
    local h1, h2 = 5381, 52711
    for i = 1, #key do
        local b = string.byte(key, i)
        h1 = ((h1 * 33) + b) % 2147483647
        h2 = ((h2 * 31) + b) % 2147483647
    end
    return string.format("vic_%x_%x", h1, h2)
end

local TOPIC = getTopic(CONFIG.Key)
local guiRefs = {}

local function logMsg(msg, isWarn)
    local line = string.format("[%s] %s", os.date("%H:%M:%S"), tostring(msg))
    if isWarn then
        warn(line)
    else
        print(line)
    end

    if guiRefs.LogBox then
        local prev = guiRefs.LogBox.Text
        local combined = prev == "" and line or (prev .. "\n" .. line)
        local lines = {}
        for l in string.gmatch(combined, "[^\n]+") do
            table.insert(lines, l)
        end
        while #lines > 14 do
            table.remove(lines, 1)
        end
        guiRefs.LogBox.Text = table.concat(lines, "\n")
    end
end

local function setStatus(text)
    state.status = text
    if guiRefs.StatusLabel then
        guiRefs.StatusLabel.Text = "Status: " .. text
    end
end

local function refreshStats()
    if guiRefs.StatsLabel then
        guiRefs.StatsLabel.Text = string.format(
            "Topic: %s | Polls: %d | Hops: %d | Last Job: %s",
            TOPIC,
            state.polls,
            state.hopAttempts,
            string.sub(tostring(state.lastJobId), 1, 12)
        )
    end
end

local function createGui()
    local parentGui
    pcall(function()
        parentGui = CoreGui
    end)
    if not parentGui or not pcall(function() return parentGui:FindFirstChildOfClass("Folder") end) then
        parentGui = Player:WaitForChild("PlayerGui")
    end

    local old = parentGui:FindFirstChild("VicAltHopGui")
    if old then
        old:Destroy()
    end

    local screenGui = Instance.new("ScreenGui")
    screenGui.Name = "VicAltHopGui"
    screenGui.ResetOnSpawn = false
    screenGui.Parent = parentGui

    local frame = Instance.new("Frame")
    frame.Size = UDim2.new(0, 360, 0, 230)
    frame.Position = UDim2.new(0, 16, 0.5, -115)
    frame.BackgroundColor3 = Color3.fromRGB(24, 26, 32)
    frame.BorderSizePixel = 0
    frame.Active = true
    frame.Draggable = true
    frame.Parent = screenGui

    local corner = Instance.new("UICorner")
    corner.CornerRadius = UDim.new(0, 8)
    corner.Parent = frame

    local title = Instance.new("TextLabel")
    title.Size = UDim2.new(1, -110, 0, 28)
    title.Position = UDim2.new(0, 10, 0, 6)
    title.BackgroundTransparency = 1
    title.Text = "Vicious Alt Hopper"
    title.TextColor3 = Color3.fromRGB(245, 247, 250)
    title.Font = Enum.Font.GothamBold
    title.TextSize = 14
    title.TextXAlignment = Enum.TextXAlignment.Left
    title.Parent = frame

    local toggleBtn = Instance.new("TextButton")
    toggleBtn.Size = UDim2.new(0, 88, 0, 24)
    toggleBtn.Position = UDim2.new(1, -98, 0, 8)
    toggleBtn.BackgroundColor3 = Color3.fromRGB(46, 160, 67)
    toggleBtn.Text = "ACTIVE"
    toggleBtn.TextColor3 = Color3.new(1, 1, 1)
    toggleBtn.Font = Enum.Font.GothamBold
    toggleBtn.TextSize = 11
    toggleBtn.Parent = frame

    local tCorner = Instance.new("UICorner")
    tCorner.CornerRadius = UDim.new(0, 6)
    tCorner.Parent = toggleBtn

    local statusLabel = Instance.new("TextLabel")
    statusLabel.Size = UDim2.new(1, -20, 0, 20)
    statusLabel.Position = UDim2.new(0, 10, 0, 36)
    statusLabel.BackgroundTransparency = 1
    statusLabel.Text = "Status: " .. state.status
    statusLabel.TextColor3 = Color3.fromRGB(130, 200, 255)
    statusLabel.Font = Enum.Font.GothamSemibold
    statusLabel.TextSize = 12
    statusLabel.TextXAlignment = Enum.TextXAlignment.Left
    statusLabel.TextTruncate = Enum.TextTruncate.AtEnd
    statusLabel.Parent = frame

    local statsLabel = Instance.new("TextLabel")
    statsLabel.Size = UDim2.new(1, -20, 0, 18)
    statsLabel.Position = UDim2.new(0, 10, 0, 56)
    statsLabel.BackgroundTransparency = 1
    statsLabel.TextColor3 = Color3.fromRGB(180, 186, 198)
    statsLabel.Font = Enum.Font.Code
    statsLabel.TextSize = 11
    statsLabel.TextXAlignment = Enum.TextXAlignment.Left
    statsLabel.TextTruncate = Enum.TextTruncate.AtEnd
    statsLabel.Parent = frame

    local logBox = Instance.new("TextLabel")
    logBox.Size = UDim2.new(1, -20, 1, -84)
    logBox.Position = UDim2.new(0, 10, 0, 78)
    logBox.BackgroundColor3 = Color3.fromRGB(15, 17, 22)
    logBox.BorderSizePixel = 0
    logBox.Text = ""
    logBox.TextColor3 = Color3.fromRGB(215, 220, 230)
    logBox.Font = Enum.Font.Code
    logBox.TextSize = 11
    logBox.TextXAlignment = Enum.TextXAlignment.Left
    logBox.TextYAlignment = Enum.TextYAlignment.Top
    logBox.TextWrapped = true
    logBox.Parent = frame

    local lCorner = Instance.new("UICorner")
    lCorner.CornerRadius = UDim.new(0, 6)
    lCorner.Parent = logBox

    toggleBtn.MouseButton1Click:Connect(function()
        state.enabled = not state.enabled
        if state.enabled then
            toggleBtn.Text = "ACTIVE"
            toggleBtn.BackgroundColor3 = Color3.fromRGB(46, 160, 67)
            setStatus("Resumed")
            logMsg("Loop enabled by user.")
        else
            toggleBtn.Text = "PAUSED"
            toggleBtn.BackgroundColor3 = Color3.fromRGB(180, 60, 60)
            setStatus("Paused")
            logMsg("Loop paused by user.")
        end
    end)

    guiRefs.StatusLabel = statusLabel
    guiRefs.StatsLabel = statsLabel
    guiRefs.LogBox = logBox
    refreshStats()
end

createGui()
logMsg("Initialized topic: " .. TOPIC)

local function getCharacter()
    local char = Player.Character or Player.CharacterAdded:Wait()
    return char, char:WaitForChild("Humanoid"), char:WaitForChild("HumanoidRootPart")
end

getCharacter()

local function moveGroundTo(pos)
    if not state.enabled then return end
    local _, hum, _ = getCharacter()
    hum:MoveTo(pos)
    hum.MoveToFinished:Wait(1.5)
end

local function findViciousTarget()
    local monsters = Workspace:FindFirstChild("Monsters")
    if monsters then
        for _, mob in ipairs(monsters:GetChildren()) do
            if string.find(mob.Name, "Vicious Bee") and mob:FindFirstChild("HumanoidRootPart") then
                return mob.HumanoidRootPart.Position, true
            end
        end
    end

    local particles = Workspace:FindFirstChild("Particles")
    if particles then
        for _, obj in ipairs(particles:GetChildren()) do
            if obj.Name == "Vicious" and obj:IsA("BasePart") then
                return obj.Position, false
            end
        end
    end

    return nil, false
end

local function fightVicious()
    logMsg("Vicious Bee detected in current server. Starting ground fight.")
    while state.enabled do
        local pos, spawned = findViciousTarget()
        if not pos then
            logMsg("Vicious Bee gone or defeated.")
            break
        end

        if not spawned then
            setStatus("Walking to Vicious stinger")
            moveGroundTo(pos)
            task.wait(0.4)
        else
            setStatus("Orbiting Vicious Bee")
            local angle = os.clock() * 2.2
            local orbitPos = pos + Vector3.new(
                math.cos(angle) * CONFIG.OrbitRadius,
                0,
                math.sin(angle) * CONFIG.OrbitRadius
            )
            moveGroundTo(orbitPos)
        end

        local collectibles = Workspace:FindFirstChild("Collectibles")
        if collectibles then
            for _, token in ipairs(collectibles:GetChildren()) do
                if not state.enabled then break end
                if token:IsA("BasePart") and token.Transparency < 0.5 then
                    local _, _, root = getCharacter()
                    if (token.Position - root.Position).Magnitude < 30 then
                        moveGroundTo(token.Position)
                    end
                end
            end
        end

        task.wait(0.15)
    end
end

local function parseServerReport(rawLine)
    local ok, data = pcall(function()
        return HttpService:JSONDecode(rawLine)
    end)
    if not ok or type(data) ~= "table" then return nil end

    if type(data.message) == "string" then
        local okInner, inner = pcall(function()
            return HttpService:JSONDecode(data.message)
        end)
        if okInner and type(inner) == "table" then
            data = inner
        end
    end

    local jobId = data.jobId or data.job or data.serverId
    local ts = tonumber(data.timestamp) or os.time()
    if type(jobId) == "string" and #jobId >= 10 and (os.time() - ts) <= CONFIG.MaxReportAge then
        return jobId
    end
    return nil
end

local function pollRelayForServer()
    state.polls += 1
    refreshStats()

    local url = string.format("%s/%s/json?poll=1&since=5m", CONFIG.RelayBaseUrl, TOPIC)
    local ok, res = pcall(function()
        return game:HttpGet(url)
    end)

    if not ok then
        logMsg("HttpGet failed: " .. tostring(res), true)
        return nil
    end

    if type(res) ~= "string" or res == "" then
        return nil
    end

    local latestJobId = nil
    for line in string.gmatch(res, "[^\r\n]+") do
        local jobId = parseServerReport(line)
        if jobId and jobId ~= game.JobId then
            latestJobId = jobId
        end
    end

    return latestJobId
end

local function queueNextServerRun()
    local queueFn = queue_on_teleport
        or queueonteleport
        or (syn and syn.queue_on_teleport)
        or (fluxus and fluxus.queue_on_teleport)
        or (krnl and krnl.queue_on_teleport)

    if not queueFn then
        logMsg("Warning: queue_on_teleport not found; put script in autoexec if it stops on hop.", true)
        return
    end

    local wrapped = [[
        if getgenv then
            getgenv().__VIC_ALT_HOPPER_LOADED = false
        end
        if not game:IsLoaded() then
            game.Loaded:Wait()
        end
        task.wait(1.5)
    ]] .. SCRIPT_SOURCE

    local qOk, qErr = pcall(function()
        queueFn(wrapped)
    end)
    if not qOk then
        logMsg("Queue failed: " .. tostring(qErr), true)
    end
end

task.spawn(function()
    while true do
        if state.enabled then
            if findViciousTarget() then
                fightVicious()
            else
                setStatus("Polling alts on " .. TOPIC)
                local targetJobId = pollRelayForServer()
                if targetJobId then
                    state.lastJobId = targetJobId
                    state.hopAttempts += 1
                    refreshStats()
                    setStatus("Teleporting to " .. string.sub(targetJobId, 1, 8) .. "...")
                    logMsg("Found alt server JobId: " .. targetJobId .. " -> Teleporting")

                    queueNextServerRun()
                    local tpOk, tpErr = pcall(function()
                        TeleportService:TeleportToPlaceInstance(CONFIG.PlaceId, targetJobId, Player)
                    end)
                    if not tpOk then
                        logMsg("Teleport error: " .. tostring(tpErr), true)
                    end
                    task.wait(4)
                end
            end
        end
        task.wait(15)
    end
end)
]]

local loader, loadErr = loadstring(SCRIPT_SOURCE)
if loader then
    loader()
else
    warn("[VicAltHopper] Failed to compile script:", tostring(loadErr))
end
