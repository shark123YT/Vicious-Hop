local Players = game:GetService("Players")
local HttpService = game:GetService("HttpService")
local TeleportService = game:GetService("TeleportService")
local CoreGui = game:GetService("CoreGui")
local Workspace = game:GetService("Workspace")

local CONFIG = {
    RoomKey = "bh_588365383_25d694b5723a498a9a214681",
    RelayUrl = "[http://127.0.0.1:8787](http://127.0.0.1:8787)", -- Must match Searcher RelayUrl
    PlaceId = game.PlaceId,
    PollInterval = 6,
    MaxReportAge = 180,
    OrbitRadius = 18
}

local Player = Players.LocalPlayer
local function getRoomId(key)
    local h1, h2 = 5381, 52711
    for i = 1, #key do
        local b = string.byte(key, i)
        h1 = ((h1 * 33) + b) % 2147483647
        h2 = ((h2 * 31) + b) % 2147483647
    end
    return string.format("vic_room_%x_%x", h1, h2)
end

local ROOM_ID = getRoomId(CONFIG.RoomKey)
local state = {
    enabled = true,
    status = "Idle",
    polls = 0,
    hops = 0,
    lastJob = "None",
    takenJobs = {},
    backoffUntil = 0
}

local gui = {}

local function logLine(text, isWarn)
    local stamped = string.format("[%s] %s", os.date("%H:%M:%S"), tostring(text))
    if isWarn then warn(stamped) else print(stamped) end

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
            "Room: %s | Polls: %d | Hops: %d | Job: %s",
            ROOM_ID,
            state.polls,
            state.hops,
            string.sub(tostring(state.lastJob), 1, 10)
        )
    end
end

local function buildGui()
    local parent = CoreGui
    if not pcall(function() return parent:FindFirstChildOfClass("Folder") end) then
        parent = Player:WaitForChild("PlayerGui")
    end
    local existing = parent:FindFirstChild("VicRoomMainGui")
    if existing then existing:Destroy() end

    local sg = Instance.new("ScreenGui")
    sg.Name = "VicRoomMainGui"
    sg.ResetOnSpawn = false
    sg.Parent = parent

    local frame = Instance.new("Frame")
    frame.Size = UDim2.new(0, 365, 0, 230)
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
    title.Text = "Vicious Room Main"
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
            logLine("Enabled by user.")
        else
            btn.Text = "PAUSED"
            btn.BackgroundColor3 = Color3.fromRGB(180, 60, 60)
            setStatus("Paused")
            logLine("Paused by user.")
        end
    end)

    gui.Status = statusLbl
    gui.Stats = statsLbl
    gui.Log = logLbl
    updateStats()
end

buildGui()
logLine("Listening on room: " .. ROOM_ID)

local function getChar()
    local char = Player.Character or Player.CharacterAdded:Wait()
    return char, char:WaitForChild("Humanoid"), char:WaitForChild("HumanoidRootPart")
end

local function moveGround(pos)
    if not state.enabled then return end
    local _, hum, _ = getChar()
    hum:MoveTo(pos)
    hum.MoveToFinished:Wait(1.5)
end

local function findVicious()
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

local function fightOnGround()
    logLine("Vicious Bee present here. Starting ground combat.")
    while state.enabled do
        local pos, spawned = findVicious()
        if not pos then
            logLine("Vicious Bee cleared.")
            break
        end

        if not spawned then
            setStatus("Walking to stinger")
            moveGround(pos)
            task.wait(0.4)
        else
            setStatus("Orbiting Vicious Bee")
            local angle = os.clock() * 2.2
            local orbit = pos + Vector3.new(math.cos(angle) * CONFIG.OrbitRadius, 0, math.sin(angle) * CONFIG.OrbitRadius)
            moveGround(orbit)
        end

        local collectibles = Workspace:FindFirstChild("Collectibles")
        if collectibles then
            for _, token in ipairs(collectibles:GetChildren()) do
                if not state.enabled then break end
                if token:IsA("BasePart") and token.Transparency < 0.5 then
                    local _, _, root = getChar()
                    if (token.Position - root.Position).Magnitude < 30 then
                        moveGround(token.Position)
                    end
                end
            end
        end

        task.wait(0.15)
    end
end

local function postTake(jobId)
    local endpoint = string.format("%s/%s", CONFIG.RelayUrl, ROOM_ID)
    local body = HttpService:JSONEncode({
        type = "take",
        job = jobId,
        ts = os.time()
    })
    pcall(function()
        if syn and syn.request then
            syn.request({ Url = endpoint, Method = "POST", Headers = { ["Content-Type"] = "application/json" }, Body = body })
        elseif http and http.request then
            http.request({ Url = endpoint, Method = "POST", Headers = { ["Content-Type"] = "application/json" }, Body = body })
        elseif request then
            request({ Url = endpoint, Method = "POST", Headers = { ["Content-Type"] = "application/json" }, Body = body })
        else
            HttpService:PostAsync(endpoint, body, Enum.HttpContentType.ApplicationJson)
        end
    end)
end

local function pollRoom()
    if os.clock() < state.backoffUntil then
        setStatus("Backing off (" .. math.ceil(state.backoffUntil - os.clock()) .. "s)")
        return nil
    end

    state.polls += 1
    updateStats()

    local url = string.format("%s/%s", CONFIG.RelayUrl, ROOM_ID)
    local ok, res = pcall(function()
        return game:HttpGet(url)
    end)

    if not ok then
        local errStr = tostring(res)
        if string.find(errStr, "429") then
            state.backoffUntil = os.clock() + 30
            logLine("Relay rate-limited (429). Backing off 30s.", true)
        else
            logLine("Poll error: " .. errStr, true)
        end
        return nil
    end

    if type(res) ~= "string" or res == "" then
        return nil
    end

    local takenSet = {}
    local candidates = {}

    for line in string.gmatch(res, "[^\r\n]+") do
        local dOk, env = pcall(function()
            return HttpService:JSONDecode(line)
        end)
        if dOk and type(env) == "table" then
            if type(env.message) == "string" then
                local iOk, inner = pcall(function() return HttpService:JSONDecode(env.message) end)
                if iOk and type(inner) == "table" then env = inner end
            end

            if env.type == "take" and type(env.job) == "string" then
                takenSet[env.job] = true
            elseif env.type == "vic" and type(env.job) == "string" and #env.job >= 10 then
                local age = os.time() - (tonumber(env.ts) or os.time())
                if age <= CONFIG.MaxReportAge then
                    table.insert(candidates, env)
                end
            end
        end
    end

    for i = #candidates, 1, -1 do
        local c = candidates[i]
        if c.job ~= game.JobId and not takenSet[c.job] and not state.takenJobs[c.job] then
            return c.job
        end
    end

    return nil
end

task.spawn(function()
    while true do
        if state.enabled then
            if findVicious() then
                fightOnGround()
            else
                if os.clock() >= state.backoffUntil then
                    setStatus("Polling room " .. ROOM_ID)
                end
                local jobId = pollRoom()
                if jobId then
                    state.takenJobs[jobId] = true
                    state.lastJob = jobId
                    state.hops += 1
                    updateStats()
                    setStatus("Claiming & hopping to " .. string.sub(jobId, 1, 8))
                    logLine("Claiming Vicious server JobId: " .. jobId)
                    postTake(jobId)

                    local tpOk, tpErr = pcall(function()
                        TeleportService:TeleportToPlaceInstance(CONFIG.PlaceId, jobId, Player)
                    end)
                    if not tpOk then
                        logLine("Teleport failed: " .. tostring(tpErr), true)
                    end
                    task.wait(5)
                end
            end
        end
        task.wait(CONFIG.PollInterval)
    end
end)
