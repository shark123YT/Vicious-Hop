-- Gumdrops Relay + BubbleHop Atlas field positioning (Pepper J/K/C/G routes preserved)
-- Run this same script on each account. The shared ON/OFF state controls Gumdrops and Oil.
-- Both consumables are gated to the account's assigned spot; navigation runs independently.

local Env = (getgenv and getgenv()) or _G

-- Bee Swarm Simulator
if game.PlaceId ~= 1537690962 then
    warn("Gumdrops Relay: this script is for Bee Swarm Simulator only.")
    return
end

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Http = game:GetService("HttpService")
local RunService = game:GetService("RunService")
local PathfindingService = game:GetService("PathfindingService")
local Player = Players.LocalPlayer
if not Player then
    return
end
local VirtualUser = game:GetService("VirtualUser")
local TeleportService = game:GetService("TeleportService")

-- Per-account performance config. The executor file is created on first run,
-- then updated whenever a performance option changes and loaded on every rejoin.
local PERFORMANCE_DEFAULTS = {
    antialag = false,
    hidetokens = false,
    honeytokens = false,
    hideparticles = false,
    hidebees = false,
    hidescenery = false,
    hideballoons = false,
    destroytextures = false,
    destroydecor = false,
    hide3d = false,
    hideactors = false,
    hidegameui = false,
}

-- Keep the config in the executor's root so readfile/writefile are sufficient.
-- Each account gets its own file and therefore its own saved performance profile.
local CONFIG_PATH = "GumdropsRelay_performance_" .. tostring(Player.UserId) .. ".json"
local function executorFunction(name)
    local fn = Env[name]
    if type(fn) ~= "function" then
        fn = _G[name]
    end
    return type(fn) == "function" and fn or nil
end

local readConfigFile = executorFunction("readfile")
local writeConfigFile = executorFunction("writefile")
local isConfigFile = executorFunction("isfile")
local configPersistenceAvailable = type(writeConfigFile) == "function"
    and type(readConfigFile) == "function"

-- Field selection is saved separately per account, so each alt remembers its field on rejoin.
local FIELD_CONFIG_PATH = "GumdropsRelay_field_" .. tostring(Player.UserId) .. ".txt"
local function saveFieldSelection(fieldName)
    if type(writeConfigFile) ~= "function" then
        return false
    end
    if fieldName ~= "Spider Field" and fieldName ~= "Pepper Patch" then
        return false
    end
    return pcall(writeConfigFile, FIELD_CONFIG_PATH, fieldName)
end

local function loadFieldSelection()
    if type(readConfigFile) == "function" then
        local ok, value = pcall(readConfigFile, FIELD_CONFIG_PATH)
        if ok and (value == "Spider Field" or value == "Pepper Patch") then
            return value, true
        end
    end
    local saved = saveFieldSelection("Spider Field")
    return "Spider Field", saved
end

local LOADED_FIELD_SELECTION = loadFieldSelection()

local function clonePerformanceConfig(source)
    local clean = {}
    local candidate = type(source) == "table" and source.performance or nil
    if type(candidate) ~= "table" then
        candidate = source
    end
    for key, defaultValue in pairs(PERFORMANCE_DEFAULTS) do
        local value = type(candidate) == "table" and candidate[key] or nil
        clean[key] = type(value) == "boolean" and value or defaultValue
    end
    return clean
end

local function ensureConfigFolder()
    -- No folder is required; the config is stored as a single root-level file.
    return configPersistenceAvailable
end

local function savePerformanceConfig(values)
    if not configPersistenceAvailable then
        return false
    end
    local folderOk = ensureConfigFolder()
    if not folderOk then
        return false
    end
    local payload = Http:JSONEncode({
        version = 1,
        userId = Player.UserId,
        performance = clonePerformanceConfig(values),
    })
    local ok = pcall(writeConfigFile, CONFIG_PATH, payload)
    return ok
end

local function loadPerformanceConfig()
    local folderOk = ensureConfigFolder()
    if not folderOk then
        return clonePerformanceConfig(PERFORMANCE_DEFAULTS), false
    end

    local exists = false
    if type(isConfigFile) == "function" then
        local checkOk, result = pcall(isConfigFile, CONFIG_PATH)
        if checkOk then
            exists = result == true
        else
            exists = pcall(readConfigFile, CONFIG_PATH)
        end
    else
        exists = pcall(readConfigFile, CONFIG_PATH)
    end

    if exists then
        local readOk, raw = pcall(readConfigFile, CONFIG_PATH)
        if readOk and type(raw) == "string" then
            local decodeOk, decoded = pcall(Http.JSONDecode, Http, raw)
            if decodeOk and type(decoded) == "table" then
                return clonePerformanceConfig(decoded), true
            end
        end
        -- Do not overwrite an existing but unreadable/invalid config file.
        return clonePerformanceConfig(PERFORMANCE_DEFAULTS), false
    end

    local defaults = clonePerformanceConfig(PERFORMANCE_DEFAULTS)
    local saved = savePerformanceConfig(defaults)
    return defaults, saved
end

local LOADED_PERFORMANCE_CONFIG, CONFIG_LOADED_OK = loadPerformanceConfig()

-- ==========================================
-- ASSIGN EACH ACCOUNT'S USER ID TO A SPOT
-- ClaimHive = true: claim/find a hive first, then go to Position.
-- ClaimHive = false: skip hive claiming and go straight to Position.
-- Replace the zero IDs with the other account IDs.
-- Four supplied positions are retained; add another row if you assign a fifth account.
-- ==========================================
local ASSIGNED_POSITIONS = {
    -- Position = Spider Field. PepperPosition = Pepper Patch.
    -- Pepper coordinates are assigned one per account in this table; their order can be swapped freely.
    { UserId = 3897404827, Position = Vector3.new(-74, 20.00, 10), PepperPosition = Vector3.new(-502, 121.452, 558), ClaimHive = true },
    { UserId = 7479388132, Position = Vector3.new(-18, 20.00, 10), PepperPosition = Vector3.new(-470, 121.452, 558), ClaimHive = true },
    { UserId = 8427283733, Position = Vector3.new(-18, 20.00, -38), PepperPosition = Vector3.new(-470, 121.452, 506), ClaimHive = true },
    { UserId = 8594559634, Position = Vector3.new(-74, 20.00, -38), PepperPosition = Vector3.new(-506, 121.452, 510), ClaimHive = true },
}

-- Only these configured accounts can change the shared Gumdrops state.
local ASSIGNED_USER_ID_SET = {}
for _, entry in ipairs(ASSIGNED_POSITIONS) do
    local userId = tonumber(entry.UserId)
    if userId and userId > 0 then
        ASSIGNED_USER_ID_SET[userId] = true
    end
end

-- true = copy this account's own UserId; false = copy the closest other player's UserId.
local COPY_MY_OWN_USER_ID = true

-- Navigation tuning. Final X/Z arrival radius is intentionally tight to prevent circling.
local ARRIVAL_RADIUS = 1.0
local WAYPOINT_RADIUS = 2.25
local NAV_RETRIES = 3
local STUCK_SECONDS = 2.0
local RECOVERY_RADIUS = 1.75
local RECOVERY_HEIGHT_TOLERANCE = 8.0
local RECOVERY_CONFIRM_SECONDS = 1.75
local RECOVERY_RETRY_SECONDS = 5.0
local AUTO_REJOIN_ENABLED = true

-- Uses the room key already set by your BubbleHop/Searcher environment.
-- If that environment is not loaded, set getgenv().room_key to the same key on every account.
local ROOM_KEY = "1234"
local RELAY_READY = type(ROOM_KEY) == "string"
    and ROOM_KEY ~= ""
    and ROOM_KEY ~= "PASTE_MAIN_ROOM_KEY"

-- Reuse the relay credentials and endpoints from the supplied BubbleHop scripts.
local CLIENT_KEY = "d4cc699732f9386de040210884beeec0f9cf54c44e421e39b351fa8c0da7abf0"
local RELAY = "https://relay.bubblevichop.party"
local INTERVAL_MS = 2010
local HEARTBEAT_SECONDS = 15
local RELAY_POLL_SECONDS = 1.5
local Request = request or http_request or (syn and syn.request) or (http and http.request)
if not Request then
    RELAY_READY = false
    warn("Gumdrops Relay: executor HTTP requests are unavailable; navigation will still run, but relay control is local only.")
elseif not RELAY_READY then
    warn("Gumdrops Relay: room_key is missing; navigation will still run, but Gumdrops ON/OFF will only affect this account.")
end

-- Stop a previous copy cleanly if the script is re-executed.
local previous = Env.GumdropsRelay
if type(previous) == "table" and type(previous.shutdown) == "function" then
    pcall(previous.shutdown)
end

local State = {
    alive = true,
    running = false,
    selectedField = LOADED_FIELD_SELECTION,
    runId = nil,
    startAt = nil,
    loopVersion = 0,
    cursor = nil,
    shortPollUntil = 0,
    gui = nil,
    navigationGeneration = 0,
    navigationBusy = false,
    positionEstablished = false,
    recoveryOutsideSince = nil,
    recoveryLastAttempt = 0,
    rejoinLoopActive = false,
    rejoinAttemptInFlight = false,
    rejoinAttemptAt = 0,
    rejoinPromptConnection = nil,
    teleportInitFailedConnection = nil,
    playerTeleportConnection = nil,
    outputLines = {},
    relayOnline = false,
    relaySawRemoteState = false,
    relaySynced = false,
    relaySyncStartedAt = os.clock(),
    relayLastHeartbeat = 0,
    relayOwnerUserId = nil,
    relayLastAppliedSentMs = 0,
    relayUserChanged = false,
    inPosition = false,
    oilCountdown = nil,
    oilLastClock = nil,
    oilSyncNeeded = true,
    performance = {
        antialag = false,
        hidetokens = false,
        honeytokens = false,
        hideparticles = false,
        hidebees = false,
        hidescenery = false,
        hideballoons = false,
        destroytextures = false,
        destroydecor = false,
        hide3d = false,
        hideactors = false,
        hidegameui = false,
    },
}
local OutputLabel
local GumStatusLabel
local RelayStatusLabel
local PositionGateLabel
local OilStatusLabel
local ConfigStatusLabel
local isPlayerAtAssignedPosition
local assignedPositionDistance

-- Reuse BubbleHop's original Player.Idled anti-idle handler.
State.antiAfkConnection = Player.Idled:Connect(function()
    pcall(function()
        VirtualUser:CaptureController()
        VirtualUser:ClickButton2(Vector2.zero)
    end)
end)

local function addOutput(message)
    local stamp = os.date("%H:%M:%S")
    local line = ("[%s] %s"):format(stamp, tostring(message))
    table.insert(State.outputLines, 1, line)
    while #State.outputLines > 5 do
        table.remove(State.outputLines)
    end
    if OutputLabel and OutputLabel.Parent then
        OutputLabel.Text = table.concat(State.outputLines, "\n")
    end
end

-- Best-effort reconnect: Roblox displays an ErrorPrompt after many disconnects.
-- The executor must auto-execute this script after joining for the automation to resume.
local function requestAutoRejoin(reason)
    if not AUTO_REJOIN_ENABLED or not State.alive or State.rejoinLoopActive then
        return
    end

    State.rejoinLoopActive = true
    addOutput("Connection error detected; auto-rejoin started")
    warn("Gumdrops Relay: auto-rejoin triggered by " .. tostring(reason))

    task.spawn(function()
        task.wait(2)
        while State.alive and Player.Parent and State.rejoinLoopActive do
            local now = os.clock()
            if not State.rejoinAttemptInFlight
                or now - State.rejoinAttemptAt >= 25 then
                State.rejoinAttemptInFlight = true
                State.rejoinAttemptAt = now

                local ok, err = pcall(function()
                    TeleportService:Teleport(game.PlaceId, Player)
                end)

                if ok then
                    addOutput("Rejoin request sent; waiting for Roblox")
                else
                    State.rejoinAttemptInFlight = false
                    warn("Gumdrops Relay: rejoin attempt failed: " .. tostring(err))
                    addOutput("Rejoin request failed; retrying")
                end
            end
            task.wait(3)
        end
    end)
end

State.teleportInitFailedConnection = TeleportService.TeleportInitFailed:Connect(function(failedPlayer, result, errorMessage)
    if failedPlayer == Player and State.rejoinLoopActive then
        State.rejoinAttemptInFlight = false
        addOutput("Teleport failed; auto-rejoin will retry")
        warn("Gumdrops Relay: teleport failed: " .. tostring(result) .. " " .. tostring(errorMessage))
    end
end)

State.playerTeleportConnection = Player.OnTeleport:Connect(function(teleportState)
    if not State.rejoinLoopActive then
        return
    end
    if teleportState == Enum.TeleportState.Started then
        State.rejoinAttemptInFlight = true
        State.rejoinAttemptAt = os.clock()
    elseif teleportState == Enum.TeleportState.Failed then
        State.rejoinAttemptInFlight = false
        addOutput("Roblox teleport failed; retrying rejoin")
    elseif teleportState == Enum.TeleportState.Completed then
        State.rejoinLoopActive = false
    end
end)

task.spawn(function()
    local connected = pcall(function()
        local coreGui = game:GetService("CoreGui")
        local promptGui = coreGui:WaitForChild("RobloxPromptGui", 20)
        local overlay = promptGui and promptGui:WaitForChild("promptOverlay", 20)
        if not overlay then
            return
        end

        local function inspectPrompt(child)
            if child and child.Name == "ErrorPrompt" then
                requestAutoRejoin("Roblox ErrorPrompt")
            end
        end

        State.rejoinPromptConnection = overlay.ChildAdded:Connect(inspectPrompt)
        for _, child in ipairs(overlay:GetChildren()) do
            inspectPrompt(child)
        end
    end)
    if not connected and State.alive then
        addOutput("Auto-rejoin prompt detection unavailable in this executor")
    end
end)

Env.GumdropsRelay = State

local function topicFor(room)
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

local TOPIC = RELAY_READY and topicFor(ROOM_KEY) or nil

local function httpCall(options, timeout)
    if not RELAY_READY or not Request then
        return nil, "HTTP request function unavailable"
    end
    local completed, succeeded, response = false, false, nil
    task.spawn(function()
        succeeded, response = pcall(Request, options)
        completed = true
    end)

    local deadline = os.clock() + (timeout or 6)
    while not completed and State.alive and os.clock() < deadline do
        task.wait(0.05)
    end

    if not completed then
        return nil, "request timed out"
    end
    if not succeeded then
        return nil, tostring(response)
    end
    if type(response) ~= "table" then
        return nil, "executor returned an invalid HTTP response"
    end
    return response
end

local function responseCode(response)
    return response and tonumber(response.StatusCode or response.Status)
end

-- Mirror the original BubbleHop relay behaviour: retry once for transport failures
-- and server errors, but do not retry permanent client errors or rate limits.
local function relayRequest(path, payload, timeout, attempts)
    if not RELAY_READY then
        return nil, "room key is unavailable"
    end

    local headers = {
        ["X-BubbleHop-Client"] = CLIENT_KEY,
    }
    if payload then
        headers["Content-Type"] = "text/plain"
    end
    local options = {
        Url = RELAY .. path,
        Method = payload and "POST" or "GET",
        Headers = headers,
        Body = payload and Http:JSONEncode(payload) or nil,
    }

    local limit = math.clamp(math.floor(tonumber(attempts) or 1), 1, 2)
    local lastResponse, lastError
    for attempt = 1, limit do
        local response, requestError = httpCall(options, timeout or 6)
        local code = responseCode(response)
        lastResponse, lastError = response, requestError

        if response and code and (code < 500 or attempt == limit) then
            if code >= 200 and code < 300 then
                return response, nil
            end
            return response, "HTTP " .. tostring(code)
        end
        if attempt < limit and State.alive then
            task.wait(0.75)
        end
    end
    return lastResponse, lastError or "no HTTP response after retry"
end

local function publish(message)
    if not RELAY_READY then
        return false, nil, "", "room key is unavailable"
    end
    local response, requestError = relayRequest("/" .. TOPIC, message, 8, 2)
    local code = responseCode(response)
    local body = response and type(response.Body) == "string" and response.Body or ""
    local ok = code ~= nil and code >= 200 and code < 300
    return ok, code, body, requestError
end

local Button
local function refreshButton()
    if not Button then
        return
    end
    Button.Text = State.running and "GUMDROPS  •  ON" or "GUMDROPS  •  OFF"
    Button.BackgroundColor3 = State.running and Color3.fromRGB(39, 139, 91) or Color3.fromRGB(139, 67, 72)
    if GumStatusLabel and GumStatusLabel.Parent then
        GumStatusLabel.Text = State.running and "Active on this account" or "Stopped on this account"
    end
end

-- Resolve the active-item remote when it is needed instead of caching a possibly
-- missing reference at startup. On slower joins, Events/PlayerActivesCommand can
-- replicate after the script has already started.
local function getPlayerActivesRemote(timeout)
    timeout = tonumber(timeout) or 5
    local eventsFolder = ReplicatedStorage:FindFirstChild("Events")
    if not eventsFolder then
        eventsFolder = ReplicatedStorage:WaitForChild("Events", timeout)
    end
    if not eventsFolder then
        return nil, "ReplicatedStorage.Events did not replicate"
    end

    local remote = eventsFolder:FindFirstChild("PlayerActivesCommand")
    if not remote then
        remote = eventsFolder:WaitForChild("PlayerActivesCommand", timeout)
    end
    if not remote then
        return nil, "Events.PlayerActivesCommand did not replicate"
    end
    if not remote:IsA("RemoteEvent") and not remote:IsA("RemoteFunction") then
        return nil, "PlayerActivesCommand has an unexpected class: " .. remote.ClassName
    end
    return remote
end

local function firePlayerActive(itemName)
    local remote, lookupError = getPlayerActivesRemote(5)
    if not remote then
        return false, lookupError
    end
    local ok, err = pcall(function()
        local payload = { Name = itemName }
        if remote:IsA("RemoteFunction") then
            remote:InvokeServer(payload)
        else
            remote:FireServer(payload)
        end
    end)
    if not ok then
        return false, tostring(err)
    end
    return true
end

local function useSprinklerBuilder()
    local ok, err = firePlayerActive("Sprinkler Builder")
    if ok then
        addOutput("Sprinkler Builder activation sent after arrival")
    else
        warn("Gumdrops Relay: Sprinkler Builder activation failed: " .. tostring(err))
        addOutput("Sprinkler Builder failed: " .. tostring(err):sub(1, 75))
    end
end

local function setRunning(enabled, runId, startAt)
    if type(enabled) ~= "boolean" then
        return
    end

    local previousRunId = State.runId
    if type(runId) == "string" and #runId > 0 and #runId <= 80 then
        State.runId = runId
    end
    if enabled then
        if type(startAt) == "number" and startAt > 0 then
            State.startAt = startAt
        elseif not State.startAt then
            State.startAt = DateTime.now().UnixTimestampMillis + 3000
        end
    else
        State.startAt = nil
    end

    local newRun = enabled and State.running and previousRunId ~= State.runId
    if State.running == enabled and not newRun then
        refreshButton()
        return
    end

    local stateChanged = State.running ~= enabled
    State.running = enabled
    State.oilSyncNeeded = true
    State.loopVersion += 1
    local thisLoop = State.loopVersion
    refreshButton()
    if stateChanged then
        addOutput(enabled and "Gumdrops loop enabled" or "Gumdrops loop disabled")
    end

    if enabled then
        task.spawn(function()
            local nextTick = State.startAt or (DateTime.now().UnixTimestampMillis + 3000)
            local now = DateTime.now().UnixTimestampMillis
            if nextTick <= now then
                local missed = math.floor((now - nextTick) / INTERVAL_MS) + 1
                nextTick += missed * INTERVAL_MS
            end

            while State.alive and State.running and State.loopVersion == thisLoop do
                local waitMs = nextTick - DateTime.now().UnixTimestampMillis
                if waitMs > 0 then
                    task.wait(waitMs / 1000)
                end
                if not State.alive or not State.running or State.loopVersion ~= thisLoop then
                    break
                end

                if State.inPosition and isPlayerAtAssignedPosition and isPlayerAtAssignedPosition() then
                    local ok, err = firePlayerActive("Gumdrops")
                    if not ok then
                        local now = os.clock()
                        if now - (State.lastGumdropsRemoteErrorAt or 0) >= 15 then
                            State.lastGumdropsRemoteErrorAt = now
                            warn("Gumdrops Relay: activation failed: " .. tostring(err))
                            addOutput("Gumdrops remote error: " .. tostring(err):sub(1, 75))
                        end
                    end
                else
                    local now = os.clock()
                    if now - (State.lastGumdropsGateLogAt or 0) >= 15 then
                        State.lastGumdropsGateLogAt = now
                        local distance = assignedPositionDistance()
                        addOutput("Gumdrops paused by position gate" .. (distance and (" (" .. string.format("%.1f", distance) .. " studs away)") or ""))
                    end
                end

                nextTick += INTERVAL_MS
                local currentMs = DateTime.now().UnixTimestampMillis
                if nextTick <= currentMs then
                    local missed = math.floor((currentMs - nextTick) / INTERVAL_MS) + 1
                    nextTick += missed * INTERVAL_MS
                end
            end
        end)
    end
end

local function newRunId()
    return Http:GenerateGUID(false)
end

local function nextRelayTimestamp()
    local now = DateTime.now().UnixTimestampMillis
    local previousSent = tonumber(State.relayLastAppliedSentMs) or 0
    local sent = math.max(now, previousSent + 1)
    State.relayLastAppliedSentMs = sent
    State.relayOwnerUserId = Player.UserId
    State.relayLastHeartbeat = os.clock()
    return sent
end

local function presencePayload(enabled, sent)
    return {
        t = "here",
        name = Player.Name,
        role = "Alt",
        mode = enabled and "vichop" or "sprouts",
        job = game.JobId,
        userId = Player.UserId,
        sent = sent,
    }
end

local function publishSharedState(enabled, context, sent)
    sent = tonumber(sent) or nextRelayTimestamp()
    local lastApplied = tonumber(State.relayLastAppliedSentMs) or 0
    if sent < lastApplied then
        -- A newer account toggle arrived while this publish was queued; do not resurrect stale state.
        return false
    end
    if sent > lastApplied then
        State.relayLastAppliedSentMs = sent
    end
    State.relayOwnerUserId = Player.UserId
    local ok, code, body, requestError = publish(presencePayload(enabled, sent))
    if not ok then
        local detail = code and ("HTTP " .. tostring(code)) or tostring(requestError or "no response")
        if body ~= "" then
            detail ..= " - " .. body:gsub("[%r%n]+", " "):sub(1, 100)
        end
        warn("Gumdrops Relay: " .. tostring(context or "state publish") .. " failed: " .. detail)
        addOutput("Relay publish failed: " .. detail:sub(1, 115))
        return false
    end
    if context == "toggle" then
        addOutput("Shared Gumdrops state sent to relay")
    end
    return true
end

local function toggleFromButton()
    local desired = not State.running
    State.relayUserChanged = true
    local sent = nextRelayTimestamp()
    local runId = newRunId()
    local startAt = desired and (DateTime.now().UnixTimestampMillis + 3000) or nil

    setRunning(desired, runId, startAt)

    if RELAY_READY then
        task.spawn(function()
            publishSharedState(desired, "toggle", sent)
        end)
    end
end

-- ==========================================
-- ATLAS WALKING GRAPH FROM THE SUPPLIED MAIN.LUA
-- This is the same compacted walking map used by BubbleHop's AtlasWalk route planner.
-- The hive-area routes here use regular walk edges, not flight/tween/teleport movement.
-- ==========================================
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

-- Atlas 1.2 walking graph. Keep the route marks from the original BubbleHop graph:
-- J/K are deliberate jumps, G is the 35-bee gate, and C is the Pepper approach jump.
-- The previous lightweight parser discarded those marks, which disconnected Pepper Patch.
local function buildWalkGraph(mapText)
    local nodes, grid = {}, {}
    local id, x, y, z, previous = 0, 0, 0, 0, nil

    local function getNode(key)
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
        if not dx or not dy or not dz then
            return
        end
        x, y, z = x + tonumber(dx), y + tonumber(dy), z + tonumber(dz)
        local entry = getNode(id)
        entry.point = Vector3.new(x, y, z)

        for offset, mark in links:gmatch("(%-?%d+)(%a?)") do
            local peer = id + tonumber(offset)
            if mark == "" then
                entry.edges[peer] = ""
                getNode(peer).edges[id] = ""
            else
                -- O is an ordinary one-way walking edge in the original Atlas graph.
                entry.edges[peer] = mark == "O" and "" or mark
            end
        end

        local key = math.floor(x / 48) .. ":" .. math.floor(z / 48)
        local bucket = grid[key] or {}
        bucket[#bucket + 1] = id
        grid[key] = bucket
    end

    for row in mapText:gmatch("[^\r\n]+") do
        local repeats = row:match("^%*(%d+)$")
        if repeats then
            for _ = 1, tonumber(repeats) do
                if previous then
                    read(previous)
                end
            end
        else
            read(row)
            previous = row
        end
    end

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

local WalkGraph = buildWalkGraph(ATLAS_MAP)

local function atlasNearby(graph, position, radius)
    local found = {}
    local cx, cz = math.floor(position.X / 48), math.floor(position.Z / 48)
    local reach = math.ceil(radius / 48)
    for dx = -reach, reach do
        for dz = -reach, reach do
            local bucket = graph.grid[(cx + dx) .. ":" .. (cz + dz)] or {}
            for _, nodeId in ipairs(bucket) do
                local node = graph.nodes[nodeId]
                local distance = (node.point - position).Magnitude
                if distance <= radius then
                    found[#found + 1] = { id = nodeId, cost = distance }
                end
            end
        end
    end
    table.sort(found, function(a, b)
        return a.cost < b.cost
    end)
    return found
end

local function heapPush(heap, item)
    local index = #heap + 1
    while index > 1 do
        local parent = math.floor(index / 2)
        if heap[parent].priority <= item.priority then
            break
        end
        heap[index] = heap[parent]
        index = parent
    end
    heap[index] = item
end

local function heapPop(heap)
    local first = heap[1]
    local last = table.remove(heap)
    if #heap > 0 then
        local index = 1
        while true do
            local left = index * 2
            local right = left + 1
            if left > #heap then
                break
            end
            local child = left
            if right <= #heap and heap[right].priority < heap[left].priority then
                child = right
            end
            if heap[child].priority >= last.priority then
                break
            end
            heap[index] = heap[child]
            index = child
        end
        heap[index] = last
    end
    return first
end

-- Use Bee Swarm's own ClientStatCache for the 35-bee gate check, as BubbleHop does.
local beeStatCache
local function getBeeCount()
    if not beeStatCache then
        local moduleScript = ReplicatedStorage:FindFirstChild("ClientStatCache")
            or ReplicatedStorage:WaitForChild("ClientStatCache", 12)
        if moduleScript then
            local ok, module = pcall(require, moduleScript)
            if ok and type(module) == "table" then
                beeStatCache = module
            end
        end
    end
    if not beeStatCache then
        return nil
    end
    local ok, stats = pcall(function()
        return beeStatCache:Get()
    end)
    if not ok or type(stats) ~= "table" or type(stats.Honeycomb) ~= "table" then
        return nil
    end
    local count = 0
    for _, row in pairs(stats.Honeycomb) do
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

-- BubbleHop's Atlas A* planner, retaining the gate and jump edge semantics.
local function atlasPlan(graph, starts, goal, target, rejected, bees)
    local nodes = graph.nodes
    local goalPoint = nodes[goal] and nodes[goal].point
    if not goalPoint or #starts == 0 then
        return nil
    end

    local heap = {}
    local distances, previous, marks, closed = {}, {}, {}, {}
    for _, start in ipairs(starts) do
        if nodes[start.id] and start.cost < (distances[start.id] or math.huge) then
            distances[start.id] = start.cost
            heapPush(heap, { id = start.id, priority = start.cost })
        end
    end

    while #heap > 0 do
        local current = heapPop(heap)
        local id = current.id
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
                    and mark ~= "X" and mark ~= "E" and mark ~= "F" and mark ~= "H" then
                    local step = (node.point - point).Magnitude + ((mark == "" or mark == "G") and 0 or 4)
                    local cost = distances[id] + step
                    if cost < (distances[peer] or math.huge) then
                        distances[peer], previous[peer], marks[peer] = cost, id, mark
                        heapPush(heap, { id = peer, priority = cost })
                    end
                end
            end
        end
    end
    return nil
end

local AtlasRay
local function atlasRoute(fromPosition, targetPosition, rejected)
    if not AtlasRay then
        local include = {}
        for _, name in ipairs({ "Map", "Decorations", "Gates", "Leaderboards" }) do
            local folder = workspace:FindFirstChild(name)
            if folder then
                include[#include + 1] = folder
            end
        end
        AtlasRay = RaycastParams.new()
        AtlasRay.FilterType = Enum.RaycastFilterType.Include
        AtlasRay.FilterDescendantsInstances = include
    end

    local starts, nearest, checked = {}, nil, 0
    for _, entry in ipairs(atlasNearby(WalkGraph, fromPosition, 100)) do
        if not rejected[entry.id] then
            nearest = nearest or entry
            checked += 1
            local point = WalkGraph.nodes[entry.id].point
            local obstructed = #AtlasRay.FilterDescendantsInstances > 0
                and workspace:Raycast(fromPosition, point - fromPosition, AtlasRay) ~= nil
            if not obstructed then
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
        goal = atlasNearby(WalkGraph, targetPosition, radius)[1]
        if goal then
            break
        end
    end
    if not goal then
        return nil, "No Atlas nodes are near the selected destination"
    end

    local bees = getBeeCount()
    if bees == nil then
        -- The field's own gate still enforces access; do not fail navigation solely because
        -- this executor could not read the client stat cache during startup.
        bees = 35
        if not State.beeCountWarningShown then
            State.beeCountWarningShown = true
            addOutput("Bee count unavailable; attempting Pepper route through the 35-bee gate")
        end
    elseif State.selectedField == "Pepper Patch" and bees < 35 then
        return nil, ("Pepper Patch requires 35 bees; this account has %d"):format(bees)
    end

    local route = atlasPlan(WalkGraph, starts, goal.id, targetPosition, rejected, bees)
    if not route and State.selectedField == "Pepper Patch" and bees < 35 then
        return nil, ("Pepper Patch requires 35 bees; this account has %d"):format(bees)
    end
    return route
end

local function getAssignedEntry()
    local myId = tonumber(Player.UserId)
    for _, entry in ipairs(ASSIGNED_POSITIONS) do
        if tonumber(entry.UserId) == myId then
            return entry
        end
    end
    return nil
end

local function getAssignedPosition()
    local entry = getAssignedEntry()
    if not entry then
        return nil
    end
    if State.selectedField == "Pepper Patch" then
        return entry.PepperPosition or entry.Position
    end
    return entry.Position
end

local function shouldClaimHive()
    local entry = getAssignedEntry()
    return entry ~= nil and entry.ClaimHive == true
end

local function flatOffset(rootPosition, targetPosition)
    return Vector3.new(targetPosition.X - rootPosition.X, 0, targetPosition.Z - rootPosition.Z)
end

assignedPositionDistance = function()
    local target = getAssignedPosition()
    local character = Player.Character
    local root = character and character:FindFirstChild("HumanoidRootPart")
    if not target or not root then
        return nil
    end
    return flatOffset(root.Position, target).Magnitude
end

-- The original BubbleHop source checks BuffTile.GetBuffInfo("Oil") before using Oil.
-- This avoids consuming another Oil while the 10-minute buff is already active.
local OIL_SECONDS = 610
local oilBuffModule
local function getOilBuffRemaining()
    local ok, started = pcall(function()
        if not oilBuffModule then
            local guiFolder = ReplicatedStorage:FindFirstChild("Gui")
            local tileFolder = guiFolder and guiFolder:FindFirstChild("TileDisplay")
            local moduleScript = tileFolder and tileFolder:FindFirstChild("BuffTile")
            if not moduleScript then
                error("BuffTile module unavailable")
            end
            oilBuffModule = require(moduleScript)
        end
        return oilBuffModule.GetBuffInfo("Oil")
    end)
    if not ok then
        return nil
    end
    if type(started) ~= "number" then
        return 0
    end
    return math.max(0, OIL_SECONDS - (os.time() - started))
end

isPlayerAtAssignedPosition = function()
    local target = getAssignedPosition()
    local character = Player.Character
    local root = character and character:FindFirstChild("HumanoidRootPart")
    if not target or not root then
        return false
    end
    -- Match navigation's final X/Z radius. Y is deliberately ignored because the
    -- avatar root can sit slightly above/below the coordinate while standing there.
    return flatOffset(root.Position, target).Magnitude <= ARRIVAL_RADIUS
end

local function navigationActive(generation, character)
    return State.alive
        and State.navigationGeneration == generation
        and Player.Character == character
end

local NavigationStatus
local NavPageStatus
local function setNavigationStatus(message)
    message = tostring(message)
    if NavigationStatus and NavigationStatus.Parent then
        NavigationStatus.Text = "NAV  •  " .. message
    end
    if NavPageStatus and NavPageStatus.Parent then
        NavPageStatus.Text = message
    end
    if State.lastNavigationStatus ~= message then
        State.lastNavigationStatus = message
        addOutput("Navigation: " .. message)
    end
end

-- Atlas-style steering: keep applying a world-space walk direction until the waypoint is reached.
-- Only X/Z distance is used for the 1-stud final radius because the character root sits above the floor.
local function walkToPoint(targetPosition, generation, character, tolerance)
    local movementFrame = RunService.PreRender or RunService.Heartbeat
    local humanoid = character and character:FindFirstChildOfClass("Humanoid")
    local root = character and character:FindFirstChild("HumanoidRootPart")
    if not humanoid or not root or humanoid.Health <= 0 then
        return false
    end

    tolerance = tolerance or WAYPOINT_RADIUS
    local initialDistance = flatOffset(root.Position, targetPosition).Magnitude
    if initialDistance <= tolerance then
        humanoid:Move(Vector3.zero, false)
        return true
    end

    local started = os.clock()
    local timeout = math.clamp(initialDistance / math.max(12, humanoid.WalkSpeed) * 2 + 6, 8, 30)
    local lastSample, lastPosition, lastProgress = os.clock(), root.Position, os.clock()

    while navigationActive(generation, character) and humanoid.Health > 0 and root.Parent do
        local offset = flatOffset(root.Position, targetPosition)
        local distance = offset.Magnitude
        if distance <= tolerance then
            humanoid:Move(Vector3.zero, false)
            return true
        end

        humanoid:Move(offset.Unit, false)
        movementFrame:Wait()
        local now = os.clock()
        if now - lastSample >= 0.25 then
            local moved = (root.Position - lastPosition).Magnitude
            if moved > 0.12 then
                lastProgress = now
            elseif now - lastProgress >= STUCK_SECONDS then
                humanoid:Move(Vector3.zero, false)
                return false
            end
            lastPosition, lastSample = root.Position, now
        end
        if now - started > timeout then
            humanoid:Move(Vector3.zero, false)
            return false
        end
    end

    if humanoid.Parent then
        humanoid:Move(Vector3.zero, false)
    end
    return false
end

-- BubbleHop Atlas movement step, including the deliberate J/K jump timing used on the
-- final elevated approach into Pepper Patch. Returns nil and the failed edge to re-plan it.
local function atlasWalkStep(move, route, index, point, mark)
    local humanoid, root, frame, alive, flat = move.humanoid, move.root, move.frame, move.alive, move.flat
    local land, pause = move.land, move.pause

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
            return nil
        end

        local direction
        local previousStep = route[index - 1]
        if previousStep and previousStep.point then
            local edge = Vector3.new(point.X - previousStep.point.X, 0, point.Z - previousStep.point.Z)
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

        if not alive() then
            return false
        end
        humanoid:Move(direction, false)
        frame:Wait()
        if not alive() then
            humanoid:Move(Vector3.zero, false)
            return false
        end
        if humanoid.FloorMaterial ~= Enum.Material.Air then
            humanoid.Jump = true
            frame:Wait()
            humanoid.Jump = false
        end

        local started = os.clock()
        local distance = flat(point).Magnitude
        local limit = started + math.clamp(distance / math.max(12, humanoid.WalkSpeed) * 2.5 + 2, 3, 8)
        local bestDistance, lastProgress = distance, started
        while alive() and flat(point).Magnitude > 3.5 and os.clock() < limit do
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

local function followAtlasPlan(route, generation, character, deadline)
    local humanoid = character and character:FindFirstChildOfClass("Humanoid")
    local root = character and character:FindFirstChild("HumanoidRootPart")
    if not humanoid or not root then
        return false
    end
    local frame = RunService.PreRender or RunService.Heartbeat
    local function alive()
        return navigationActive(generation, character)
            and root.Parent ~= nil
            and humanoid.Health > 0
            and os.clock() < deadline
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
    local function steer(point, seconds, jumpWhenOff)
        local limit = os.clock() + seconds
        local wasAirborne, jumpedThisGrounding = airborne(), false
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
                    wasAirborne, jumpedThisGrounding = false, false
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
    local function glide(target, seconds)
        steer(target, seconds)
        if not alive() then
            return false
        end
        humanoid.Jump = true
        return land()
    end

    local move = {
        humanoid = humanoid, root = root, frame = frame, alive = alive, flat = flat,
        land = land, pause = pause, steer = steer, glide = glide,
    }

    for index, step in ipairs(route) do
        if not alive() then
            humanoid:Move(Vector3.zero, false)
            return false
        end
        local mark, point = step.mark, step.point
        local key = step.from and (step.from .. ":" .. step.id) or step.id
        if mark == "X" or mark == "E" or mark == "F" or mark == "H" or mark == "S" then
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
                local offset = flat(landing)
                if offset.Magnitude > 0.1 then
                    humanoid.Jump = true
                    humanoid:Move(offset.Unit, false)
                end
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
            local ok = atlasWalkStep(move, route, index, point, mark)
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

local function followAtlasRoute(targetPosition, generation, character)
    local deadline = os.clock() + 150
    local rejected = {}
    for _ = 1, 5 do
        if not navigationActive(generation, character) then
            return false
        end
        local root = character and character:FindFirstChild("HumanoidRootPart")
        if not root then
            return false
        end
        local route, routeError = atlasRoute(root.Position, targetPosition, rejected)
        if not route then
            return false, routeError or "Atlas could not find a route to this destination"
        end
        local arrived, blocked = followAtlasPlan(route, generation, character, deadline)
        if arrived ~= nil then
            if not arrived then
                return false, "Atlas route was interrupted"
            end
            -- Atlas nodes are close to the destination; finish to the exact assigned X/Z.
            if walkToPoint(targetPosition, generation, character, ARRIVAL_RADIUS) then
                return true
            end
            return false, "Atlas reached the final node but could not settle at the exact coordinates"
        end
        if blocked then
            rejected[blocked] = true
        else
            return false, "Atlas movement step failed without a re-plannable edge"
        end
    end
    return false, "Atlas could not find an alternate route after repeated blocked steps"
end

-- Roblox PathfindingService remains a fallback for short hive approaches if Atlas has no usable route.
local function followRobloxPath(targetPosition, generation, character)
    local humanoid = character and character:FindFirstChildOfClass("Humanoid")
    local root = character and character:FindFirstChild("HumanoidRootPart")
    if not humanoid or not root then
        return false
    end

    local path = PathfindingService:CreatePath({
        AgentRadius = 2,
        AgentHeight = 5,
        AgentCanJump = true,
        AgentCanClimb = false,
        WaypointSpacing = 4,
    })
    local computed = pcall(function()
        path:ComputeAsync(root.Position, targetPosition)
    end)
    if not computed or path.Status ~= Enum.PathStatus.Success then
        return false
    end

    for _, waypoint in ipairs(path:GetWaypoints()) do
        if not navigationActive(generation, character) then
            return false
        end
        if waypoint.Action == Enum.PathWaypointAction.Jump then
            humanoid.Jump = true
        end
        local target = waypoint.Position
        local deadline = os.clock() + 12
        local lastIssued = 0
        while navigationActive(generation, character) and humanoid.Health > 0 and root.Parent do
            if flatOffset(root.Position, target).Magnitude <= WAYPOINT_RADIUS then
                break
            end
            if os.clock() - lastIssued >= 1.5 then
                humanoid:MoveTo(target)
                lastIssued = os.clock()
            end
            if os.clock() >= deadline then
                return false
            end
            task.wait(0.1)
        end
    end
    return walkToPoint(targetPosition, generation, character, ARRIVAL_RADIUS)
end

local function navigateTo(targetPosition, generation, character, label)
    setNavigationStatus(label or "Walking")
    local lastError
    for attempt = 1, NAV_RETRIES do
        if not navigationActive(generation, character) then
            return false
        end
        local reached, reason = followAtlasRoute(targetPosition, generation, character)
        if reached then
            return true
        end
        lastError = reason or lastError
        if reason and tostring(reason):find("requires 35 bees", 1, true) then
            setNavigationStatus(tostring(reason))
            return false
        end
        task.wait(0.2)
    end

    if not navigationActive(generation, character) then
        return false
    end
    if lastError then
        setNavigationStatus((label or "Walking") .. " (Atlas: " .. tostring(lastError):sub(1, 65) .. ")")
    else
        setNavigationStatus((label or "Walking") .. " (pathfinding fallback)")
    end
    return followRobloxPath(targetPosition, generation, character)
end

local function ownHive()
    local platforms = workspace:FindFirstChild("HivePlatforms")
    for _, hive in ipairs(platforms and platforms:GetChildren() or {}) do
        local owner = hive:FindFirstChild("PlayerRef")
        if owner and owner.Value == Player then
            return hive
        end
    end
    return nil
end

local function callClaimHive(hiveId)
    local events = ReplicatedStorage:FindFirstChild("Events")
    if not events then
        events = ReplicatedStorage:WaitForChild("Events", 5)
    end
    local remote = events and events:FindFirstChild("ClaimHive")
    if events and not remote then
        remote = events:WaitForChild("ClaimHive", 5)
    end
    if not remote then
        return false, "Events.ClaimHive did not replicate"
    end
    local ok, err = pcall(function()
        if remote:IsA("RemoteFunction") then
            remote:InvokeServer(hiveId)
        else
            remote:FireServer(hiveId)
        end
    end)
    if not ok then
        return false, tostring(err)
    end
    return true, nil
end

local function claimOrFindOwnHive(generation, character)
    local platforms = workspace:WaitForChild("HivePlatforms", 30)
    if not platforms then
        return nil
    end

    local hive = ownHive()
    if hive then
        return hive
    end

    setNavigationStatus("Finding an available hive")
    for attempt = 1, 4 do
        if not navigationActive(generation, character) then
            return nil
        end
        for _, candidate in ipairs(platforms:GetChildren()) do
            if not navigationActive(generation, character) then
                return nil
            end

            local owner = candidate:FindFirstChild("PlayerRef")
            local hiveReference = candidate:FindFirstChild("Hive")
            local platform = candidate:FindFirstChild("Platform")
            local hiveObject = hiveReference and hiveReference.Value
            local id = hiveObject and hiveObject:FindFirstChild("HiveID")

            if owner and not owner.Value and platform and platform:IsA("BasePart") and id then
                local approach = platform.Position + Vector3.new(0, 2, 6)
                if navigateTo(approach, generation, character, "Walking to hive") then
                    for _ = 1, 3 do
                        if not navigationActive(generation, character) then
                            return nil
                        end
                        local claimSent, claimError = callClaimHive(id.Value)
                        if not claimSent then
                            local now = os.clock()
                            if now - (State.lastClaimRemoteErrorAt or 0) >= 10 then
                                State.lastClaimRemoteErrorAt = now
                                addOutput("ClaimHive remote error: " .. tostring(claimError):sub(1, 75))
                            end
                        end
                        task.wait(0.3)
                        hive = ownHive()
                        if hive then
                            return hive
                        end
                    end
                end
            end
        end
        task.wait(0.5)
        hive = ownHive()
        if hive then
            return hive
        end
    end

    return ownHive()
end

local function getUserIdToCopy()
    if COPY_MY_OWN_USER_ID then
        return Player.UserId
    end

    local myRoot = Player.Character and Player.Character:FindFirstChild("HumanoidRootPart")
    if not myRoot then
        return Player.UserId
    end

    local closestId, closestDistance = nil, math.huge
    for _, other in ipairs(Players:GetPlayers()) do
        if other ~= Player and other.Character then
            local root = other.Character:FindFirstChild("HumanoidRootPart")
            if root then
                local distance = (root.Position - myRoot.Position).Magnitude
                if distance < closestDistance then
                    closestDistance = distance
                    closestId = other.UserId
                end
            end
        end
    end
    return closestId or Player.UserId
end

local function copyToClipboard(text)
    local clipFn = (getgenv and getgenv().setclipboard) or setclipboard
    if type(clipFn) == "function" then
        return pcall(clipFn, text)
    end
    return false
end

-- ============================================================================
-- LOCAL PERFORMANCE OPTIONS (based on the exact feature set in the supplied BubbleHop main.lua)
-- Reversible visuals are restored when switched off. Destructive cleanup is local
-- to this client and remains applied until the account rejoins the server.
-- ============================================================================
local PerformanceWatchers = {}
local PerformanceVisuals = {}
local PerformanceEffects = {
    ParticleEmitter = true,
    Trail = true,
    Beam = true,
    Smoke = true,
    Fire = true,
    Sparkles = true,
}
local HONEY_TOKEN_ICON = "1472135114"

local function watchPerformanceFeature(key, signal, callback)
    if not signal then
        return
    end
    PerformanceWatchers[key] = PerformanceWatchers[key] or {}
    local connection = signal:Connect(function(...)
        local ok, err = pcall(callback, ...)
        if not ok then
            addOutput(key .. " watcher error: " .. tostring(err):sub(1, 80))
        end
    end)
    table.insert(PerformanceWatchers[key], connection)
end

local function stopPerformanceWatchers(key)
    for _, connection in ipairs(PerformanceWatchers[key] or {}) do
        pcall(function()
            connection:Disconnect()
        end)
    end
    PerformanceWatchers[key] = {}
end

local function stopAllPerformanceWatchers()
    for key in pairs(PerformanceWatchers) do
        stopPerformanceWatchers(key)
    end
end

local function visualGroup(key)
    local group = PerformanceVisuals[key]
    if not group then
        group = { changes = {}, targets = {}, connections = {}, writing = false }
        PerformanceVisuals[key] = group
    end
    return group
end

local function setPerformanceVisual(key, object, property, value)
    if not object then
        return
    end
    local ok, original = pcall(function()
        return object[property]
    end)
    if not ok then
        return
    end

    local group = visualGroup(key)
    local properties = group.changes[object]
    if not properties then
        properties = {}
        group.changes[object] = properties
    end
    if properties[property] == nil then
        properties[property] = original
    end

    local targets = group.targets[object]
    if not targets then
        targets = {}
        group.targets[object] = targets
    end
    targets[property] = value

    if typeof(object) == "Instance" then
        local objectConnections = group.connections[object]
        if not objectConnections then
            objectConnections = {}
            group.connections[object] = objectConnections
        end
        if not objectConnections[property] then
            pcall(function()
                objectConnections[property] = object:GetPropertyChangedSignal(property):Connect(function()
                    if group.writing then
                        return
                    end
                    local desired = group.targets[object] and group.targets[object][property]
                    if desired == nil then
                        return
                    end
                    local readOK, current = pcall(function()
                        return object[property]
                    end)
                    if readOK and current ~= desired then
                        if group.changes[object] then
                            group.changes[object][property] = current
                        end
                        group.writing = true
                        pcall(function()
                            object[property] = desired
                        end)
                        group.writing = false
                    end
                end)
            end)
        end
    end

    group.writing = true
    pcall(function()
        if object[property] ~= value then
            object[property] = value
        end
    end)
    group.writing = false
end

local function restorePerformanceVisuals(key)
    local group = PerformanceVisuals[key]
    if not group then
        return
    end
    for _, objectConnections in pairs(group.connections) do
        for _, connection in pairs(objectConnections) do
            pcall(function()
                connection:Disconnect()
            end)
        end
    end
    for object, properties in pairs(group.changes) do
        for property, original in pairs(properties) do
            pcall(function()
                object[property] = original
            end)
        end
    end
    PerformanceVisuals[key] = nil
end

local function eachDescendant(folder, callback, key)
    if not folder then
        return
    end
    for _, object in ipairs(folder:GetDescendants()) do
        pcall(callback, object)
    end
    watchPerformanceFeature(key, folder.DescendantAdded, callback)
end

local function hideVisualObject(key, object)
    if object:IsA("BasePart") then
        setPerformanceVisual(key, object, "LocalTransparencyModifier", 1)
    elseif object:IsA("Decal") or object:IsA("Texture") then
        setPerformanceVisual(key, object, "Transparency", 1)
    elseif PerformanceEffects[object.ClassName] then
        setPerformanceVisual(key, object, "Enabled", false)
    end
end

local function clearChildrenLocally(folder, key)
    if not folder then
        return 0
    end
    local count = #folder:GetChildren()
    pcall(function()
        folder:ClearAllChildren()
    end)
    watchPerformanceFeature(key, folder.ChildAdded, function(child)
        RunService.Heartbeat:Wait()
        if child.Parent == folder then
            pcall(function()
                child:Destroy()
            end)
        end
    end)
    return count
end

local function destroyNamed(parent, name)
    local object = parent and parent:FindFirstChild(name)
    if object then
        pcall(function()
            object:Destroy()
        end)
        return 1
    end
    return 0
end

-- Exact named cleanup lists from BubbleHop main.txt.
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
local MISC_DECORATIONS = { Bamboo = true, Bush = true, Mushroom = true }

local function destroyDecorations()
    local count = 0
    for _, name in ipairs(DESTROY_WORKSPACE) do
        count += destroyNamed(workspace, name)
    end
    count += destroyNamed(workspace:FindFirstChild("Map"), "Fences")
    count += destroyNamed(workspace:FindFirstChild("HiveDeco"), "HiveModels")

    local decorations = workspace:FindFirstChild("Decorations")
    if decorations then
        local misc = decorations:FindFirstChild("Misc")
        for _, child in ipairs(misc and misc:GetChildren() or {}) do
            if MISC_DECORATIONS[child.Name] or child.Name:find("Blue Flower", 1, true) then
                pcall(function() child:Destroy() end)
                count += 1
            end
        end
        for _, name in ipairs(DESTROY_DECORATIONS) do
            count += destroyNamed(decorations, name)
        end
        for _, child in ipairs(decorations:GetChildren()) do
            local name = child.Name
            local matched = name == "ShopWord"
            for _, pattern in ipairs(DECORATION_PATTERNS) do
                matched = matched or name:find(pattern, 1, true) ~= nil
            end
            if matched then
                pcall(function() child:Destroy() end)
                count += 1
            end
        end
    end

    for _, child in ipairs(workspace:GetChildren()) do
        if child:IsA("BasePart") and child.CollisionGroup == "BoostBallBarrier" then
            pcall(function() child:Destroy() end)
            count += 1
        end
    end

    -- BubbleHop's original route graph removes the three Treat Booth nodes
    -- when that decoration set is destroyed, so the walker cannot route through
    -- the removed booth footprint.
    local removedNodes = { 3263, 3264, 3265 }
    for _, nodeId in ipairs(removedNodes) do
        local node = WalkGraph.nodes[nodeId]
        if node then
            for peer in pairs(node.edges) do
                local other = WalkGraph.nodes[peer]
                if other then other.edges[nodeId] = nil end
            end
            WalkGraph.nodes[nodeId] = nil
        end
    end
    for _, node in pairs(WalkGraph.nodes) do
        for _, nodeId in ipairs(removedNodes) do
            node.edges[nodeId] = nil
        end
    end
    for _, bucket in pairs(WalkGraph.grid) do
        for index = #bucket, 1, -1 do
            if table.find(removedNodes, bucket[index]) then
                table.remove(bucket, index)
            end
        end
    end
    return count
end

local function applyAntiLag(enabled)
    stopPerformanceWatchers("antialag")
    if not enabled then
        restorePerformanceVisuals("antialag")
        return
    end

    pcall(function()
        setPerformanceVisual("antialag", settings().Rendering, "QualityLevel", Enum.QualityLevel.Level01)
    end)
    local Lighting = game:GetService("Lighting")
    for property, value in pairs({ GlobalShadows = false, FogStart = 100000, FogEnd = 100000, Brightness = 0 }) do
        setPerformanceVisual("antialag", Lighting, property, value)
    end
    local terrain = workspace:FindFirstChildOfClass("Terrain")
    for property, value in pairs({ WaterWaveSize = 0, WaterWaveSpeed = 0, WaterReflectance = 0, WaterTransparency = 0 }) do
        setPerformanceVisual("antialag", terrain, property, value)
    end
    local function disablePostEffect(effect)
        if effect:IsA("PostEffect") then
            setPerformanceVisual("antialag", effect, "Enabled", false)
        end
    end
    for _, effect in ipairs(Lighting:GetChildren()) do
        disablePostEffect(effect)
    end
    watchPerformanceFeature("antialag", Lighting.ChildAdded, disablePostEffect)
end

local function tokenIcon(token)
    local decal = token and token:FindFirstChildWhichIsA("Decal", true)
    return decal and tostring(decal.Texture):match("%d+") or ""
end

local function applyHideTokens(enabled)
    stopPerformanceWatchers("hidetokens")
    if not enabled then
        restorePerformanceVisuals("hidetokens")
        return
    end

    local function attach(folder)
        if not folder then
            return
        end
        local function hideToken(token)
            task.wait() -- allow the icon/decal to arrive before reading the token icon
            if not token.Parent then
                return
            end
            if State.performance.honeytokens and tokenIcon(token) ~= HONEY_TOKEN_ICON then
                return
            end
            hideVisualObject("hidetokens", token)
            for _, object in ipairs(token:GetDescendants()) do
                hideVisualObject("hidetokens", object)
            end
        end
        for _, token in ipairs(folder:GetChildren()) do
            task.spawn(hideToken, token)
        end
        watchPerformanceFeature("hidetokens", folder.ChildAdded, hideToken)
    end

    for _, folderName in ipairs({ "Collectibles", "TreasureCollectibles" }) do
        local folder = workspace:FindFirstChild(folderName)
        if folder then
            attach(folder)
        else
            watchPerformanceFeature("hidetokens", workspace.ChildAdded, function(child)
                if child.Name == folderName then
                    attach(child)
                end
            end)
        end
    end
end

local function applyHideBees(enabled)
    stopPerformanceWatchers("hidebees")
    if not enabled then
        return -- already cleared local bee models cannot be reconstructed before rejoining
    end
    local function attach(folder)
        if folder then
            local count = clearChildrenLocally(folder, "hidebees")
            addOutput(("Hide Bees removed %d local bee models"):format(count))
        end
    end
    local folder = workspace:FindFirstChild("Bees")
    if folder then
        attach(folder)
    else
        watchPerformanceFeature("hidebees", workspace.ChildAdded, function(child)
            if child.Name == "Bees" then attach(child) end
        end)
    end
end

local function applyHideParticles(enabled)
    stopPerformanceWatchers("hideparticles")
    if not enabled then
        restorePerformanceVisuals("hideparticles")
        return
    end

    local function hideFolder(folder)
        eachDescendant(folder, function(object)
            hideVisualObject("hideparticles", object)
        end, "hideparticles")
    end
    local function attachParticles(child)
        if child.Name == "Particles" then hideFolder(child) end
        if child.Name == "PlayerFlames" then clearChildrenLocally(child, "hideparticles") end
        if child.Name == "Bees" and not State.performance.hidebees then
            eachDescendant(child, function(object)
                if PerformanceEffects[object.ClassName] then
                    pcall(function() object:Destroy() end)
                end
            end, "hideparticles")
        end
    end
    local particles = workspace:FindFirstChild("Particles")
    if particles then hideFolder(particles) end
    local flames = workspace:FindFirstChild("PlayerFlames")
    if flames then clearChildrenLocally(flames, "hideparticles") end
    local bees = workspace:FindFirstChild("Bees")
    if bees and not State.performance.hidebees then
        eachDescendant(bees, function(object)
            if PerformanceEffects[object.ClassName] then
                pcall(function() object:Destroy() end)
            end
        end, "hideparticles")
    end
    for _, folderName in ipairs({ "Collectibles", "TreasureCollectibles" }) do
        local folder = workspace:FindFirstChild(folderName)
        if folder then
            eachDescendant(folder, function(object)
                if PerformanceEffects[object.ClassName] then
                    setPerformanceVisual("hideparticles", object, "Enabled", false)
                end
            end, "hideparticles")
        end
    end
    watchPerformanceFeature("hideparticles", workspace.ChildAdded, attachParticles)
end

local function applyHideActors(enabled)
    stopPerformanceWatchers("hideactors")
    if not enabled then
        return -- destroyed characters are not reconstructed until those players respawn
    end
    local function dropCharacter(character)
        RunService.Heartbeat:Wait()
        if character and character.Parent then
            pcall(function() character:Destroy() end)
        end
    end
    local function watchPlayer(other)
        if other == Player then return end
        if other.Character then task.spawn(dropCharacter, other.Character) end
        watchPerformanceFeature("hideactors", other.CharacterAdded, dropCharacter)
    end
    for _, other in ipairs(Players:GetPlayers()) do
        watchPlayer(other)
    end
    watchPerformanceFeature("hideactors", Players.PlayerAdded, watchPlayer)
end

local function applyHideFlowers(enabled)
    stopPerformanceWatchers("hidescenery")
    if not enabled then return end
    local folder = workspace:FindFirstChild("Flowers")
    if folder then
        pcall(function() folder:Destroy() end)
    end
    watchPerformanceFeature("hidescenery", workspace.ChildAdded, function(child)
        if child.Name == "Flowers" then
            pcall(function() child:Destroy() end)
        end
    end)
end

local function applyHideBalloons(enabled)
    stopPerformanceWatchers("hideballoons")
    if not enabled then return end
    local function removeFieldBalloons(folder)
        destroyNamed(folder, "FieldBalloons")
        watchPerformanceFeature("hideballoons", folder.ChildAdded, function(child)
            if child.Name == "FieldBalloons" then
                pcall(function() child:Destroy() end)
            end
        end)
    end
    local balloons = workspace:FindFirstChild("Balloons")
    if balloons then
        removeFieldBalloons(balloons)
    else
        watchPerformanceFeature("hideballoons", workspace.ChildAdded, function(child)
            if child.Name == "Balloons" then removeFieldBalloons(child) end
        end)
    end
end

local function keepMapObject(object, keepFolders)
    for _, folder in ipairs(keepFolders) do
        if object:IsDescendantOf(folder) then
            return true
        end
    end
    local model = object:FindFirstAncestorOfClass("Model")
    return model ~= nil and Players:GetPlayerFromCharacter(model) ~= nil
end

local function applyDestroyTextures(enabled)
    if not enabled or State.performance.destroytextures then return end
    State.performance.destroytextures = true
    State.performanceSweep = (State.performanceSweep or 0) + 1
    local sweep = State.performanceSweep
    task.spawn(function()
        local keepFolders = {}
        for _, name in ipairs({ "Collectibles", "TreasureCollectibles", "Particles", "Toys", "Planters", "Sprouts", "Bees", "NPCBees", "Monsters", "Gadgets" }) do
            local folder = workspace:FindFirstChild(name)
            if folder then keepFolders[#keepFolders + 1] = folder end
        end
        local started, visited, removed = os.clock(), 0, 0
        for _, object in ipairs(workspace:GetDescendants()) do
            if visited % 25 == 0 and os.clock() - started >= 0.004 then
                task.wait()
                started = os.clock()
                if not State.alive or State.performanceSweep ~= sweep then return end
            end
            visited += 1
            if object.Parent and not keepMapObject(object, keepFolders) then
                local ok = pcall(function()
                    if object:IsA("BasePart") then
                        if object.CollisionGroup == "BoostBallBarrier" then
                            object:Destroy()
                            removed += 1
                        else
                            object.Material = Enum.Material.Plastic
                            object.Reflectance = 0
                        end
                    elseif object:IsA("Decal") or object:IsA("Texture") then
                        object:Destroy()
                        removed += 1
                    elseif object:IsA("ParticleEmitter") and object.Name ~= "PuffshroomSpores" then
                        object:Destroy()
                        removed += 1
                    end
                end)
                if not ok then
                    -- An unsupported property/class is ignored; the sweep continues.
                end
            end
        end
        addOutput(("Destroy Textures processed %d objects; removed %d visuals"):format(visited, removed))
    end)
end

local function applyHide3D(enabled)
    pcall(function()
        RunService:Set3dRenderingEnabled(not enabled)
    end)
end

local function applyHideGameUI(enabled)
    stopPerformanceWatchers("hidegameui")
    if not enabled then
        restorePerformanceVisuals("hidegameui")
        return
    end
    local gui = Player:FindFirstChild("PlayerGui")
    local function hideGameGui(child)
        if child.Name == "ScreenGui" and child ~= Gui then
            setPerformanceVisual("hidegameui", child, "Enabled", false)
        end
    end
    hideGameGui(gui and gui:FindFirstChild("ScreenGui"))
    if gui then
        watchPerformanceFeature("hidegameui", gui.ChildAdded, hideGameGui)
    end
end

local function applyPerformanceFeature(key, enabled)
    if key == "destroydecor" then
        if enabled and not State.performance.destroydecor then
            State.performance.destroydecor = true
            local ok, count = pcall(destroyDecorations)
            if ok then
                addOutput(("Destroy Decorations removed %d local objects; rejoin restores them"):format(count))
            else
                addOutput("Destroy Decorations failed: " .. tostring(count):sub(1, 90))
            end
        end
        savePerformanceConfig(State.performance)
        return
    elseif key == "destroytextures" then
        applyDestroyTextures(enabled)
        savePerformanceConfig(State.performance)
        return
    elseif key == "hidescenery" then
        if enabled and not State.performance.hidescenery then
            State.performance.hidescenery = true
            applyHideFlowers(true)
            addOutput("Hide Flowers applied; rejoin restores them")
        end
        savePerformanceConfig(State.performance)
        return
    elseif key == "hideballoons" then
        if enabled and not State.performance.hideballoons then
            State.performance.hideballoons = true
            applyHideBalloons(true)
            addOutput("Destroy Balloons applied; rejoin restores them")
        end
        savePerformanceConfig(State.performance)
        return
    elseif key == "hidebees" then
        if enabled and not State.performance.hidebees then
            State.performance.hidebees = true
            applyHideBees(true)
        end
        savePerformanceConfig(State.performance)
        return
    elseif key == "hideactors" then
        if enabled and not State.performance.hideactors then
            State.performance.hideactors = true
            applyHideActors(true)
            addOutput("Hide Other Players applied; their local characters return after rejoin/respawn")
        end
        savePerformanceConfig(State.performance)
        return
    end

    State.performance[key] = enabled
    if key == "antialag" then
        applyAntiLag(enabled)
    elseif key == "hidetokens" then
        applyHideTokens(enabled)
    elseif key == "honeytokens" then
        if State.performance.hidetokens then
            -- Rebuild the recorded visuals so tokens hidden under the previous mode
            -- are restored before applying the new honey-only/all-token selection.
            restorePerformanceVisuals("hidetokens")
            applyHideTokens(true)
        end
    elseif key == "hideparticles" then
        applyHideParticles(enabled)
    elseif key == "hide3d" then
        applyHide3D(enabled)
    elseif key == "hidegameui" then
        applyHideGameUI(enabled)
    end
    addOutput(key .. (enabled and " enabled" or " disabled"))
    savePerformanceConfig(State.performance)
end

local function cleanupPerformance()
    State.performanceSweep = (State.performanceSweep or 0) + 1
    stopAllPerformanceWatchers()
    for key in pairs(PerformanceVisuals) do
        restorePerformanceVisuals(key)
    end
    pcall(function() RunService:Set3dRenderingEnabled(true) end)
end

-- ============================================================================
-- UI: clean window with Dashboard / Navigation / Performance / Settings tabs
-- and a persistent compact output feed.
-- ============================================================================
local PlayerGui = Player:WaitForChild("PlayerGui")
local oldGui = PlayerGui:FindFirstChild("GumdropsRelayGui")
if oldGui then
    oldGui:Destroy()
end

local Gui = Instance.new("ScreenGui")
Gui.Name = "GumdropsRelayGui"
Gui.ResetOnSpawn = false
Gui.IgnoreGuiInset = false
Gui.DisplayOrder = 20
Gui.Parent = PlayerGui
State.gui = Gui

local COLORS = {
    background = Color3.fromRGB(17, 19, 25),
    surface = Color3.fromRGB(25, 28, 36),
    surface2 = Color3.fromRGB(31, 35, 45),
    stroke = Color3.fromRGB(54, 60, 74),
    text = Color3.fromRGB(238, 241, 247),
    muted = Color3.fromRGB(151, 160, 177),
    accent = Color3.fromRGB(83, 133, 230),
    green = Color3.fromRGB(39, 139, 91),
    red = Color3.fromRGB(139, 67, 72),
}

local function make(className, parent, properties)
    local object = Instance.new(className)
    for key, value in pairs(properties or {}) do
        object[key] = value
    end
    object.Parent = parent
    return object
end

local function round(object, radius)
    make("UICorner", object, { CornerRadius = UDim.new(0, radius or 8) })
end

local function outline(object, color)
    make("UIStroke", object, { Color = color or COLORS.stroke, Thickness = 1, Transparency = 0.15 })
end

local function label(parent, text, size, position, fontSize, color, bold)
    return make("TextLabel", parent, {
        BackgroundTransparency = 1,
        Size = size,
        Position = position,
        Font = bold and Enum.Font.GothamBold or Enum.Font.Gotham,
        Text = text,
        TextSize = fontSize or 13,
        TextColor3 = color or COLORS.text,
        TextXAlignment = Enum.TextXAlignment.Left,
        TextYAlignment = Enum.TextYAlignment.Center,
        TextWrapped = true,
    })
end

local function uiButton(parent, name, text, size, position, color)
    local button = make("TextButton", parent, {
        Name = name,
        Size = size,
        Position = position,
        BackgroundColor3 = color or COLORS.surface2,
        BorderSizePixel = 0,
        AutoButtonColor = true,
        Font = Enum.Font.GothamBold,
        Text = text,
        TextSize = 12,
        TextColor3 = COLORS.text,
    })
    round(button, 7)
    return button
end

local Main = make("Frame", Gui, {
    Name = "MainWindow",
    AnchorPoint = Vector2.new(0.5, 0.5),
    Position = UDim2.fromScale(0.5, 0.5),
    Size = UDim2.fromOffset(590, 445),
    BackgroundColor3 = COLORS.background,
    BorderSizePixel = 0,
})
round(Main, 12)
outline(Main, COLORS.stroke)

local Header = make("Frame", Main, {
    Name = "Header",
    Size = UDim2.new(1, 0, 0, 48),
    BackgroundColor3 = COLORS.surface,
    BorderSizePixel = 0,
})
round(Header, 12)
make("Frame", Header, {
    Position = UDim2.new(0, 0, 1, -12),
    Size = UDim2.new(1, 0, 0, 12),
    BackgroundColor3 = COLORS.surface,
    BorderSizePixel = 0,
})
label(Header, "GUMDROPS RELAY", UDim2.new(1, -120, 0, 21), UDim2.fromOffset(16, 5), 15, COLORS.text, true)
label(Header, (Player.Name .. "  •  " .. tostring(Player.UserId)), UDim2.new(1, -130, 0, 16), UDim2.fromOffset(16, 27), 10, COLORS.muted, false)

local Minimize = uiButton(Header, "Minimize", "—", UDim2.fromOffset(28, 26), UDim2.new(1, -76, 0, 11), COLORS.surface2)
local Close = uiButton(Header, "Close", "×", UDim2.fromOffset(28, 26), UDim2.new(1, -40, 0, 11), COLORS.surface2)

local TabBar = make("Frame", Main, {
    Name = "TabBar",
    Position = UDim2.fromOffset(12, 56),
    Size = UDim2.new(1, -24, 0, 34),
    BackgroundTransparency = 1,
})
local TabNames = { "Dashboard", "Navigation", "Performance", "Settings" }
local Pages = {}
local TabButtons = {}
local ActiveTab = "Dashboard"

local PageHost = make("Frame", Main, {
    Name = "PageHost",
    Position = UDim2.fromOffset(12, 96),
    Size = UDim2.new(1, -24, 0, 252),
    BackgroundTransparency = 1,
})

for index, tabName in ipairs(TabNames) do
    local width = (TabBar.AbsoluteSize.X > 0 and TabBar.AbsoluteSize.X or 566) / #TabNames
    local button = uiButton(TabBar, tabName .. "Tab", tabName, UDim2.new(0, 132, 1, 0), UDim2.new(0, (index - 1) * 138, 0, 0), COLORS.surface2)
    button.Size = UDim2.new(0.25, -5, 1, 0)
    button.Position = UDim2.new((index - 1) * 0.25, (index - 1) * 2, 0, 0)
    TabButtons[tabName] = button
    Pages[tabName] = make("Frame", PageHost, {
        Name = tabName .. "Page",
        Size = UDim2.fromScale(1, 1),
        BackgroundTransparency = 1,
        Visible = tabName == ActiveTab,
    })
end

local function showTab(name)
    ActiveTab = name
    for tabName, page in pairs(Pages) do
        page.Visible = tabName == name
        local button = TabButtons[tabName]
        button.BackgroundColor3 = tabName == name and COLORS.accent or COLORS.surface2
    end
end
for tabName, button in pairs(TabButtons) do
    button.Activated:Connect(function()
        showTab(tabName)
    end)
end
showTab(ActiveTab)

-- Dashboard page
local Dashboard = Pages.Dashboard
local GumCard = make("Frame", Dashboard, {
    Position = UDim2.fromOffset(0, 0),
    Size = UDim2.new(1, 0, 0, 94),
    BackgroundColor3 = COLORS.surface,
    BorderSizePixel = 0,
})
round(GumCard, 9)
label(GumCard, "Gumdrops automation", UDim2.new(1, -190, 0, 22), UDim2.fromOffset(14, 9), 14, COLORS.text, true)
GumStatusLabel = label(GumCard, "Stopped on this account", UDim2.new(1, -190, 0, 18), UDim2.fromOffset(14, 34), 11, COLORS.muted, false)
label(GumCard, "One activation every 2010 ms", UDim2.new(1, -190, 0, 18), UDim2.fromOffset(14, 59), 11, COLORS.muted, false)
Button = uiButton(GumCard, "GumdropsToggle", "GUMDROPS  •  OFF", UDim2.fromOffset(158, 48), UDim2.new(1, -172, 0.5, -24), COLORS.red)
Button.TextSize = 14

local NavCard = make("Frame", Dashboard, {
    Position = UDim2.fromOffset(0, 103),
    Size = UDim2.new(0.5, -5, 0, 62),
    BackgroundColor3 = COLORS.surface,
    BorderSizePixel = 0,
})
round(NavCard, 9)
label(NavCard, "POSITIONING", UDim2.new(1, -14, 0, 18), UDim2.fromOffset(12, 6), 10, COLORS.muted, true)
NavigationStatus = label(NavCard, "NAV  •  Starting", UDim2.new(1, -20, 0, 29), UDim2.fromOffset(12, 25), 11, COLORS.text, true)

local RelayCard = make("Frame", Dashboard, {
    Position = UDim2.new(0.5, 5, 0, 103),
    Size = UDim2.new(0.5, -5, 0, 62),
    BackgroundColor3 = COLORS.surface,
    BorderSizePixel = 0,
})
round(RelayCard, 9)
label(RelayCard, "RELAY CONTROL", UDim2.new(1, -14, 0, 18), UDim2.fromOffset(12, 6), 10, COLORS.muted, true)
RelayStatusLabel = label(RelayCard, RELAY_READY and "Room key loaded" or "Local-only mode", UDim2.new(1, -20, 0, 29), UDim2.fromOffset(12, 25), 11, RELAY_READY and COLORS.green or COLORS.muted, true)

local quickNav = uiButton(Dashboard, "QuickNavigate", "Go To Assigned Spot", UDim2.new(0.5, -5, 0, 34), UDim2.fromOffset(0, 174), COLORS.accent)
local quickCopy = uiButton(Dashboard, "QuickCopy", "Copy UserId", UDim2.new(0.5, -5, 0, 34), UDim2.new(0.5, 5, 0, 174), COLORS.surface2)
PositionGateLabel = label(Dashboard, "POSITION GATE  •  Waiting for assigned spot", UDim2.new(1, 0, 0, 18), UDim2.fromOffset(0, 214), 10, COLORS.muted, true)
OilStatusLabel = label(Dashboard, "OIL  •  Waiting for ON + position", UDim2.new(1, 0, 0, 18), UDim2.fromOffset(0, 233), 10, COLORS.muted, false)

-- Navigation page
local NavigationPage = Pages.Navigation
local function coordinateText(position)
    if not position then
        return "No position assigned to this UserId"
    end
    return ("X  %.3f     Y  %.3f     Z  %.3f"):format(position.X, position.Y, position.Z)
end
label(NavigationPage, "ASSIGNED ACCOUNT", UDim2.new(1, 0, 0, 18), UDim2.fromOffset(0, 8), 10, COLORS.muted, true)
label(NavigationPage, tostring(Player.UserId), UDim2.new(1, 0, 0, 25), UDim2.fromOffset(0, 27), 15, COLORS.text, true)
label(NavigationPage, "TARGET COORDINATES", UDim2.new(1, 0, 0, 18), UDim2.fromOffset(0, 62), 10, COLORS.muted, true)
local AssignedCoordinatesLabel = label(NavigationPage, coordinateText(getAssignedPosition()), UDim2.new(1, 0, 0, 24), UDim2.fromOffset(0, 81), 12, COLORS.text, true)
local SelectedFieldLabel = label(NavigationPage, "FIELD: " .. State.selectedField, UDim2.new(1, 0, 0, 18), UDim2.fromOffset(0, 108), 10, COLORS.accent, true)
NavPageStatus = label(NavigationPage, "Waiting for navigation...", UDim2.new(1, 0, 0, 26), UDim2.fromOffset(0, 129), 11, COLORS.muted, false)
local FieldSelectButton = uiButton(NavigationPage, "FieldSelect", State.selectedField == "Spider Field" and "SWITCH TO PEPPER PATCH" or "SWITCH TO SPIDER FIELD", UDim2.fromOffset(210, 32), UDim2.fromOffset(0, 162), COLORS.surface2)
local tpButton = uiButton(NavigationPage, "TPNow", "Re-route to Spot", UDim2.fromOffset(170, 34), UDim2.fromOffset(0, 207), COLORS.accent)
local copyButton = uiButton(NavigationPage, "CopyUserId", "Copy UserId", UDim2.fromOffset(130, 34), UDim2.fromOffset(180, 207), COLORS.surface2)

local function refreshFieldSelectionUI()
    SelectedFieldLabel.Text = "FIELD: " .. State.selectedField
    AssignedCoordinatesLabel.Text = coordinateText(getAssignedPosition())
    FieldSelectButton.Text = State.selectedField == "Spider Field" and "SWITCH TO PEPPER PATCH" or "SWITCH TO SPIDER FIELD"
    FieldSelectButton.BackgroundColor3 = State.selectedField == "Pepper Patch" and COLORS.accent or COLORS.surface2
end
refreshFieldSelectionUI()

-- Performance page
local PerformancePage = Pages.Performance
label(PerformancePage, "CLIENT-SIDE VISUAL OPTIMIZATION", UDim2.new(1, 0, 0, 19), UDim2.fromOffset(0, 0), 10, COLORS.muted, true)
label(PerformancePage, "Some cleanup is destructive until you rejoin the server.", UDim2.new(1, 0, 0, 18), UDim2.fromOffset(0, 18), 10, COLORS.muted, false)

local PerformanceToggleRefresh = {}

local function makePerformanceToggle(index, key, title, description, oneWay)
    local column = (index - 1) % 2
    local rowIndex = math.floor((index - 1) / 2)
    local x = column == 0 and UDim2.new(0, 0, 0, 0) or UDim2.new(0.5, 4, 0, 0)
    local row = make("Frame", PerformancePage, {
        Name = key .. "Row",
        Position = UDim2.new(x.X.Scale, x.X.Offset, 0, 41 + rowIndex * 34),
        Size = UDim2.new(0.5, -5, 0, 31),
        BackgroundColor3 = COLORS.surface,
        BorderSizePixel = 0,
    })
    round(row, 6)
    label(row, title, UDim2.new(1, -70, 0, 15), UDim2.fromOffset(7, 1), 9, COLORS.text, true)
    label(row, description, UDim2.new(1, -70, 0, 13), UDim2.fromOffset(7, 16), 7, COLORS.muted, false)
    local toggle = uiButton(row, key .. "Toggle", "OFF", UDim2.fromOffset(58, 23), UDim2.new(1, -64, 0.5, -11.5), COLORS.red)
    toggle.TextSize = 9
    local function refresh()
        local active = State.performance[key] == true
        toggle.Text = oneWay and active and "APPLIED" or (active and "ON" or "OFF")
        toggle.BackgroundColor3 = active and COLORS.green or COLORS.red
        toggle.AutoButtonColor = not (oneWay and active)
    end
    PerformanceToggleRefresh[key] = refresh
    toggle.Activated:Connect(function()
        if oneWay and State.performance[key] then
            return
        end
        applyPerformanceFeature(key, not State.performance[key])
        refresh()
    end)
    refresh()
end

local PerformanceOptions = {
    { "antialag", "Anti Lag", "Quality, lighting, water and post FX", false },
    { "hidetokens", "Hide Tokens", "Hide token visuals locally", false },
    { "honeytokens", "Honey Tokens Only", "Limit Hide Tokens to honey", false },
    { "hideparticles", "Hide Particles", "Hide particle and flame effects", true },
    { "hidebees", "Hide Bees", "Clear local bee models", true },
    { "hideactors", "Hide Other Players", "Remove other local characters", true },
    { "hidescenery", "Hide Flowers", "Remove the Flowers folder", true },
    { "hideballoons", "Destroy Balloons", "Remove field balloon models", true },
    { "destroytextures", "Destroy Textures", "Flatten map textures and materials", true },
    { "destroydecor", "Destroy Decorations", "Remove original BubbleHop decor list", true },
    { "hide3d", "Disable 3D", "Turn off 3D rendering", false },
    { "hidegameui", "Hide BSS UI", "Hide the game's ScreenGui", false },
}
for index, option in ipairs(PerformanceOptions) do
    makePerformanceToggle(index, option[1], option[2], option[3], option[4])
end

-- Apply this account's saved settings after all performance handlers and toggles exist.
for _, option in ipairs(PerformanceOptions) do
    local key = option[1]
    if LOADED_PERFORMANCE_CONFIG[key] == true then
        applyPerformanceFeature(key, true)
    end
    if PerformanceToggleRefresh[key] then
        PerformanceToggleRefresh[key]()
    end
end
savePerformanceConfig(State.performance)

-- Settings page
local SettingsPage = Pages.Settings
label(SettingsPage, "ACCOUNT", UDim2.new(1, 0, 0, 16), UDim2.fromOffset(0, 2), 10, COLORS.muted, true)
label(SettingsPage, Player.Name .. "  /  " .. tostring(Player.UserId), UDim2.new(1, 0, 0, 22), UDim2.fromOffset(0, 18), 13, COLORS.text, true)
label(SettingsPage, "RELAY", UDim2.new(1, 0, 0, 16), UDim2.fromOffset(0, 47), 10, COLORS.muted, true)
label(SettingsPage, RELAY_READY and "Shared room key detected from getgenv().room_key" or "Missing room_key: ON/OFF will be local to this account", UDim2.new(1, 0, 0, 32), UDim2.fromOffset(0, 64), 10, RELAY_READY and COLORS.green or COLORS.muted, false)
label(SettingsPage, "TIMING", UDim2.new(1, 0, 0, 16), UDim2.fromOffset(0, 100), 10, COLORS.muted, true)
label(SettingsPage, "Gumdrops: 2010 ms  •  Oil: 10 min  •  Heartbeat: 15 s", UDim2.new(1, 0, 0, 18), UDim2.fromOffset(0, 117), 10, COLORS.text, false)
label(SettingsPage, "Sprinkler: once on arrival  •  Recovery: auto  •  Rejoin: best effort", UDim2.new(1, 0, 0, 18), UDim2.fromOffset(0, 135), 9, COLORS.text, false)
label(SettingsPage, "PERFORMANCE CONFIG  •  AUTO-SAVED PER USERID", UDim2.new(1, 0, 0, 16), UDim2.fromOffset(0, 153), 10, COLORS.muted, true)
local ConfigInput = make("TextBox", SettingsPage, {
    Name = "PerformanceConfigText",
    Position = UDim2.fromOffset(0, 171),
    Size = UDim2.new(1, 0, 0, 28),
    BackgroundColor3 = COLORS.surface,
    BorderSizePixel = 0,
    ClearTextOnFocus = false,
    Font = Enum.Font.Code,
    TextSize = 9,
    TextColor3 = COLORS.text,
    PlaceholderColor3 = COLORS.muted,
    PlaceholderText = "Paste a copied config here, or use Paste Config",
    Text = "",
    TextXAlignment = Enum.TextXAlignment.Left,
})
round(ConfigInput, 6)
local CopyConfigButton = uiButton(SettingsPage, "CopyPerformanceConfig", "COPY CONFIG", UDim2.new(0.5, -4, 0, 28), UDim2.fromOffset(0, 203), COLORS.accent)
local LoadConfigButton = uiButton(SettingsPage, "LoadPerformanceConfig", "PASTE / LOAD", UDim2.new(0.5, -4, 0, 28), UDim2.new(0.5, 4, 0, 203), COLORS.surface2)
ConfigStatusLabel = label(SettingsPage,
    CONFIG_LOADED_OK and "Saved config loaded; changes save automatically" or "Config file unavailable; check executor file APIs",
    UDim2.new(1, 0, 0, 17), UDim2.fromOffset(0, 234), 9,
    CONFIG_LOADED_OK and COLORS.green or COLORS.muted, false)

local function performanceConfigText()
    return Http:JSONEncode({ version = 1, performance = clonePerformanceConfig(State.performance) })
end

local function readClipboardText()
    local getter = executorFunction("getclipboard") or executorFunction("readclipboard")
    if type(getter) ~= "function" then
        return nil
    end
    local ok, value = pcall(getter)
    return ok and type(value) == "string" and value or nil
end

CopyConfigButton.Activated:Connect(function()
    local payload = performanceConfigText()
    ConfigInput.Text = payload
    local copied = copyToClipboard(payload)
    if copied then
        ConfigStatusLabel.Text = "Copied. On the alt, paste into this box and press PASTE / LOAD."
        ConfigStatusLabel.TextColor3 = COLORS.green
    else
        ConfigStatusLabel.Text = "Config shown in the box; copy its text manually."
        ConfigStatusLabel.TextColor3 = COLORS.muted
    end
end)

LoadConfigButton.Activated:Connect(function()
    local raw = ConfigInput.Text
    if type(raw) ~= "string" or raw == "" then
        raw = readClipboardText()
    end
    if type(raw) ~= "string" or raw == "" then
        ConfigStatusLabel.Text = "Paste config text into the box first."
        ConfigStatusLabel.TextColor3 = COLORS.red
        return
    end

    local decodeOk, decoded = pcall(Http.JSONDecode, Http, raw)
    if not decodeOk or type(decoded) ~= "table" then
        ConfigStatusLabel.Text = "Invalid config text; copy it again from the other account."
        ConfigStatusLabel.TextColor3 = COLORS.red
        return
    end

    local imported = clonePerformanceConfig(decoded)
    local oneWaySkipped = false
    for _, option in ipairs(PerformanceOptions) do
        local key, oneWay = option[1], option[4]
        local wanted = imported[key] == true
        local current = State.performance[key] == true
        if wanted ~= current then
            if oneWay and not wanted and current then
                oneWaySkipped = true
            else
                applyPerformanceFeature(key, wanted)
            end
        end
        if PerformanceToggleRefresh[key] then
            PerformanceToggleRefresh[key]()
        end
    end

    local saved = savePerformanceConfig(State.performance)
    if oneWaySkipped then
        ConfigStatusLabel.Text = saved and "Loaded; one-way cleanup needs a rejoin to turn off." or "Loaded, but auto-save is unavailable."
        ConfigStatusLabel.TextColor3 = COLORS.muted
    elseif saved then
        ConfigStatusLabel.Text = "Config loaded and saved for this UserId."
        ConfigStatusLabel.TextColor3 = COLORS.green
    else
        ConfigStatusLabel.Text = "Config loaded for this session; executor file saving unavailable."
        ConfigStatusLabel.TextColor3 = COLORS.muted
    end
end)

-- Persistent compact output panel
local OutputCard = make("Frame", Main, {
    Name = "OutputPanel",
    Position = UDim2.fromOffset(12, 350),
    Size = UDim2.new(1, -24, 0, 82),
    BackgroundColor3 = Color3.fromRGB(12, 14, 19),
    BorderSizePixel = 0,
})
round(OutputCard, 8)
label(OutputCard, "OUTPUT", UDim2.new(1, -20, 0, 17), UDim2.fromOffset(10, 5), 9, COLORS.muted, true)
OutputLabel = label(OutputCard, "Ready. Navigation runs independently of Gumdrops.", UDim2.new(1, -20, 1, -27), UDim2.fromOffset(10, 22), 9, Color3.fromRGB(192, 202, 217), false)
OutputLabel.TextYAlignment = Enum.TextYAlignment.Top
OutputLabel.Font = Enum.Font.Code
OutputLabel.TextWrapped = false
OutputLabel.TextTruncate = Enum.TextTruncate.AtEnd
if #State.outputLines > 0 then
    OutputLabel.Text = table.concat(State.outputLines, "\n")
end

local Reopen = uiButton(Gui, "Reopen", "OPEN RELAY", UDim2.fromOffset(112, 30), UDim2.new(1, -128, 1, -48), COLORS.accent)
Reopen.Visible = false

local function setWindowVisible(visible)
    Main.Visible = visible
    Reopen.Visible = not visible
end
Minimize.Activated:Connect(function()
    setWindowVisible(false)
end)
Close.Activated:Connect(function()
    setWindowVisible(false)
end)
Reopen.Activated:Connect(function()
    setWindowVisible(true)
end)

-- Drag window from header (mouse or touch).
local UserInputService = game:GetService("UserInputService")
local dragging, dragInput, dragStart, startPosition
Header.InputBegan:Connect(function(input)
    if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then
        dragging = true
        dragStart = input.Position
        startPosition = Main.Position
        input.Changed:Connect(function()
            if input.UserInputState == Enum.UserInputState.End then
                dragging = false
            end
        end)
    end
end)
Header.InputChanged:Connect(function(input)
    if input.UserInputType == Enum.UserInputType.MouseMovement or input.UserInputType == Enum.UserInputType.Touch then
        dragInput = input
    end
end)
State.dragConnection = UserInputService.InputChanged:Connect(function(input)
    if dragging and input == dragInput then
        local delta = input.Position - dragStart
        Main.Position = UDim2.new(startPosition.X.Scale, startPosition.X.Offset + delta.X,
            startPosition.Y.Scale, startPosition.Y.Offset + delta.Y)
    end
end)

Button.Activated:Connect(toggleFromButton)
refreshButton()
if not RELAY_READY then
    addOutput("Relay key missing; only local Gumdrops control is available")
else
    addOutput("Relay room key loaded")
end

local function runNavigation(skipHive)
    skipHive = (skipHive == true)
    tpButton.Text = "Re-routing..."
    State.navigationBusy = true
    State.navigationGeneration += 1
    local gen = State.navigationGeneration
    task.spawn(function()
        local ok, err = pcall(function()
            local character = Player.Character or Player.CharacterAdded:Wait()
            character:WaitForChild("HumanoidRootPart", 15)
            if not navigationActive(gen, character) then
                return
            end
            local target = getAssignedPosition()
            if target then
                if not skipHive and shouldClaimHive() then
                    local hive = claimOrFindOwnHive(gen, character)
                    if not navigationActive(gen, character) then
                        return
                    end
                    -- claimOrFindOwnHive() already walks to and claims an unowned hive.
                    -- If a hive was already owned, continue directly to the selected field.
                elseif skipHive then
                    addOutput("Recovery navigation: skipping hive claim")
                else
                    addOutput("Hive claiming disabled for this account; going directly to coordinates")
                end

                if not navigationActive(gen, character) then
                    return
                end
                local reached = navigateTo(target, gen, character, "Walking to assigned spot")
                setNavigationStatus(reached and "At assigned spot" or "Could not reach spot")
                if reached then
                    State.positionEstablished = true
                    State.recoveryOutsideSince = nil

                    -- Let server-side character position and physics settle before placing.
                    task.wait(2)
                    if not navigationActive(gen, character) then
                        return
                    end
                    if isPlayerAtAssignedPosition() then
                        useSprinklerBuilder()
                    else
                        addOutput("Sprinkler Builder delayed: position changed during arrival; recovery will correct it")
                    end
                end
            else
                setNavigationStatus("No spot for UserId " .. tostring(Player.UserId))
            end
        end)
        if not ok then
            setNavigationStatus("ERROR: " .. tostring(err):sub(1, 90))
        end
        if State.navigationGeneration == gen then
            State.navigationBusy = false
        end
        if tpButton and tpButton.Parent then
            tpButton.Text = "Re-route to Spot"
        end
    end)
end

quickNav.Activated:Connect(runNavigation)
tpButton.Activated:Connect(runNavigation)

FieldSelectButton.Activated:Connect(function()
    local nextField = State.selectedField == "Spider Field" and "Pepper Patch" or "Spider Field"
    State.selectedField = nextField
    local saved = saveFieldSelection(nextField)
    State.inPosition = false
    State.oilSyncNeeded = true
    State.recoveryOutsideSince = nil
    refreshFieldSelectionUI()
    addOutput("Destination changed to " .. nextField .. (saved and " (saved for this UserId)" or " (session only; file saving unavailable)"))
    -- A field switch performs the normal hive check first, then walks to the new field.
    -- claimOrFindOwnHive() returns the current hive immediately if this account already owns one.
    runNavigation(false)
end)

local function scheduleNavigation(reason, skipHive)
    if reason == "respawn" then
        addOutput("Character respawned; returning directly to assigned coordinates")
    end
    runNavigation(skipHive == true)
end

local function copyAccountId()
    local idString = tostring(getUserIdToCopy())
    local ok = copyToClipboard(idString)
    addOutput("UserId " .. idString .. (ok and " copied" or " (clipboard unavailable)"))
    copyButton.Text = ok and "Copied!" or "Copy UserId"
    task.delay(1.5, function()
        if copyButton and copyButton.Parent then
            copyButton.Text = "Copy UserId"
        end
    end)
end
quickCopy.Activated:Connect(copyAccountId)
copyButton.Activated:Connect(copyAccountId)

local CharacterAddedConnection = Player.CharacterAdded:Connect(function(character)
    task.spawn(function()
        character:WaitForChild("HumanoidRootPart", 20)
        if State.alive and Player.Character == character then
            task.wait(0.4)
            scheduleNavigation("respawn", true)
        end
    end)
end)

-- Position gate monitor: both consumables are restricted to the assigned X/Z spot.
task.spawn(function()
    while State.alive do
        local nowAtPosition = isPlayerAtAssignedPosition()

        -- Once the destination has been reached, correct physics knockback/drifting
        -- without trying to claim a hive again. A short debounce avoids reacting to
        -- one-frame physics jitter; vertical falls are also detected.
        if State.positionEstablished and not State.navigationBusy then
            local target = getAssignedPosition()
            local character = Player.Character
            local humanoid = character and character:FindFirstChildOfClass("Humanoid")
            local root = character and character:FindFirstChild("HumanoidRootPart")
            if target and humanoid and humanoid.Health > 0 and root then
                local horizontalDistance = flatOffset(root.Position, target).Magnitude
                local verticalDistance = math.abs(root.Position.Y - target.Y)
                local displaced = horizontalDistance > RECOVERY_RADIUS
                    or verticalDistance > RECOVERY_HEIGHT_TOLERANCE
                if displaced then
                    State.recoveryOutsideSince = State.recoveryOutsideSince or os.clock()
                    if os.clock() - State.recoveryOutsideSince >= RECOVERY_CONFIRM_SECONDS
                        and os.clock() - State.recoveryLastAttempt >= RECOVERY_RETRY_SECONDS then
                        State.recoveryLastAttempt = os.clock()
                        State.recoveryOutsideSince = nil
                        addOutput("Unexpected movement detected; returning to assigned spot")
                        runNavigation(true)
                    end
                else
                    State.recoveryOutsideSince = nil
                end
            else
                State.recoveryOutsideSince = nil
            end
        else
            State.recoveryOutsideSince = nil
        end

        if nowAtPosition ~= State.inPosition then
            State.inPosition = nowAtPosition
            if nowAtPosition then
                addOutput("Assigned spot reached; consumables unlocked")
            else
                addOutput("Outside assigned spot; Gumdrops and Oil paused")
            end
        end
        if PositionGateLabel and PositionGateLabel.Parent then
            local distance = assignedPositionDistance()
            PositionGateLabel.Text = State.inPosition
                and "POSITION GATE  •  IN POSITION — consumables enabled"
                or ("POSITION GATE  •  OUTSIDE SPOT — " .. (distance and (string.format("%.1f studs away", distance) .. " — consumables paused") or "waiting for character"))
            PositionGateLabel.TextColor3 = State.inPosition and COLORS.green or COLORS.muted
        end
        if OilStatusLabel and OilStatusLabel.Parent then
            if not State.running then
                OilStatusLabel.Text = "OIL  •  OFF — waiting for Gumdrops ON"
            elseif not State.inPosition then
                OilStatusLabel.Text = "OIL  •  Paused until assigned position"
            elseif type(State.oilCountdown) == "number" then
                OilStatusLabel.Text = ("OIL  •  next check in %d:%02d"):format(
                    math.floor(math.max(0, State.oilCountdown) / 60),
                    math.floor(math.max(0, State.oilCountdown) % 60)
                )
            else
                OilStatusLabel.Text = "OIL  •  Checking current buff"
            end
            OilStatusLabel.TextColor3 = State.running and State.inPosition and COLORS.green or COLORS.muted
        end
        task.wait(0.25)
    end
end)

-- Oil shares the Gumdrops ON/OFF state, but has its own 10-minute cadence.
-- Its countdown advances only while ON and physically at the assigned position.
-- When possible, BuffTile is queried first so an already-active Oil buff is not wasted.
task.spawn(function()
    local lastClock = os.clock()
    local wasEligible = false
    while State.alive do
        local now = os.clock()
        local eligible = State.running and State.inPosition
            and isPlayerAtAssignedPosition and isPlayerAtAssignedPosition()
        if eligible then
            if not wasEligible or State.oilSyncNeeded then
                local remaining = getOilBuffRemaining()
                if remaining ~= nil then
                    State.oilCountdown = remaining
                elseif State.oilCountdown == nil then
                    State.oilCountdown = 0
                end
                State.oilSyncNeeded = false
            else
                State.oilCountdown = (State.oilCountdown or 0) - math.max(0, now - lastClock)
            end

            if (State.oilCountdown or 0) <= 0 then
                local remaining = getOilBuffRemaining()
                if remaining ~= nil and remaining > 1 then
                    State.oilCountdown = remaining
                else
                    local ok, err = firePlayerActive("Oil")
                    if ok then
                        State.oilCountdown = OIL_SECONDS
                        addOutput("Oil activation sent (10-minute timer started)")
                    else
                        State.oilCountdown = 15
                        addOutput("Oil activation failed; retrying in 15 s: " .. tostring(err):sub(1, 75))
                    end
                end
            end
        end
        wasEligible = eligible
        lastClock = now
        task.wait(0.5)
    end
end)

-- Relay listener: only configured accounts can control the shared state.
-- Timestamp ordering prevents an old OFF/ON heartbeat from overriding a newer button press.
local function handleEnvelope(envelope)
    if type(envelope) ~= "table"
        or (envelope.event ~= nil and envelope.event ~= "message")
        or type(envelope.id) ~= "string"
        or type(envelope.message) ~= "string" then
        return
    end

    local decoded, message = pcall(Http.JSONDecode, Http, envelope.message)
    if not decoded or type(message) ~= "table" or message.t ~= "here" then
        return
    end
    if message.role ~= "Alt" then
        return
    end

    local senderUserId = tonumber(message.userId)
    local sent = tonumber(message.sent)
    if not senderUserId or not ASSIGNED_USER_ID_SET[senderUserId] or not sent then
        return
    end
    if sent <= (tonumber(State.relayLastAppliedSentMs) or 0) then
        return
    end

    local enabled
    if message.mode == "vichop" then
        enabled = true
    elseif message.mode == "sprouts" then
        enabled = false
    else
        return
    end

    State.relayLastAppliedSentMs = sent
    State.relayOwnerUserId = senderUserId
    State.relaySawRemoteState = true
    State.relaySynced = true
    if State.running ~= enabled then
        setRunning(enabled, nil, nil)
        addOutput("Shared Gumdrops state received: " .. (enabled and "ON" or "OFF") .. " from " .. tostring(message.name or senderUserId))
    end
    if RelayStatusLabel and RelayStatusLabel.Parent then
        RelayStatusLabel.Text = "Connected; synced from " .. tostring(message.name or senderUserId)
        RelayStatusLabel.TextColor3 = COLORS.green
    end
end

local function pollOnce()
    local since = Http:UrlEncode(State.cursor or "2m")
    local path = "/" .. TOPIC .. "/json?poll=1&since=" .. since
    local response = relayRequest(path, nil, 6)
    local code = responseCode(response)

    if code ~= 200 or type(response and response.Body) ~= "string" then
        if State.relayOnline then
            State.relayOnline = false
            if RelayStatusLabel and RelayStatusLabel.Parent then
                RelayStatusLabel.Text = "Relay temporarily unavailable"
                RelayStatusLabel.TextColor3 = COLORS.red
            end
            addOutput("Relay connection lost; retrying")
        end
        return false
    end

    if not State.relayOnline then
        State.relayOnline = true
        if RelayStatusLabel and RelayStatusLabel.Parent then
            RelayStatusLabel.Text = "Connected to shared room"
            RelayStatusLabel.TextColor3 = COLORS.green
        end
        addOutput("Relay connected")
    end

    local lineCount = 0
    for line in response.Body:gmatch("[^\r\n]+") do
        lineCount += 1
        if lineCount > 256 then
            break
        end
        local ok, envelope = pcall(Http.JSONDecode, Http, line)
        if ok and type(envelope) == "table" and type(envelope.id) == "string" then
            State.cursor = envelope.id
            handleEnvelope(envelope)
        end
    end
    return true
end

if RELAY_READY then
    -- Keep the same simple polling cadence as the working relay diagnostic.
    task.spawn(function()
        while State.alive do
            local ok = pollOnce()
            task.wait(ok and RELAY_POLL_SECONDS or 2)
        end
    end)

    -- Never publish a startup OFF state: simultaneous alts would overwrite the user's
    -- first ON command. The first valid recent state message elects its sender as owner.
    -- Only that owner publishes heartbeats, so idle alts cannot keep broadcasting stale OFF.
    task.spawn(function()
        while State.alive do
            local now = os.clock()
            if not State.relaySynced and now - State.relaySyncStartedAt >= 3 then
                State.relaySynced = true
                if not State.relaySawRemoteState then
                    addOutput("Relay ready; waiting for a shared Gumdrops toggle")
                end
            end

            if State.relaySynced
                and State.relayOwnerUserId == Player.UserId
                and now - State.relayLastHeartbeat >= HEARTBEAT_SECONDS then
                local currentState = State.running
                local sent = nextRelayTimestamp()
                task.spawn(function()
                    publishSharedState(currentState, "heartbeat", sent)
                end)
            end
            task.wait(0.5)
        end
    end)
end

State.shutdown = function()
    State.alive = false
    cleanupPerformance()
    State.running = false
    State.inPosition = false
    State.loopVersion += 1
    State.navigationGeneration += 1
    State.navigationBusy = false
    State.rejoinLoopActive = false
    if State.rejoinPromptConnection then
        pcall(function()
            State.rejoinPromptConnection:Disconnect()
        end)
    end
    if State.teleportInitFailedConnection then
        pcall(function()
            State.teleportInitFailedConnection:Disconnect()
        end)
    end
    if State.playerTeleportConnection then
        pcall(function()
            State.playerTeleportConnection:Disconnect()
        end)
    end
    if CharacterAddedConnection then
        pcall(function()
            CharacterAddedConnection:Disconnect()
        end)
    end
    if State.antiAfkConnection then
        pcall(function()
            State.antiAfkConnection:Disconnect()
        end)
    end
    if State.dragConnection then
        pcall(function()
            State.dragConnection:Disconnect()
        end)
    end
    if State.gui then
        pcall(function()
            State.gui:Destroy()
        end)
    end
end

-- Initial positioning starts as soon as the UI and navigation controls are ready.
addOutput("UI ready; active-item remote is resolved on demand; consumables require Gumdrops ON + position")
scheduleNavigation("startup")
