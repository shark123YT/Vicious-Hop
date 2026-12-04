-- BubbleHop Vicious hazard inspector (MOBILE-FRIENDLY, READ-ONLY)
-- Run this from the executor while a Vicious Bee fight is active.
-- Findings appear in an on-screen panel; no Developer Console is required.
-- This script does not move your character, fire remotes, modify game objects, or send network requests.

local WATCH_SECONDS = 90
local MAX_LOGS = 300
local Players = game:GetService("Players")
local Workspace = game:GetService("Workspace")
local TextService = game:GetService("TextService")
local LocalPlayer = Players.LocalPlayer

if not LocalPlayer then
    warn("[BH HazardScan] LocalPlayer was not available.")
    return
end

local patterns = {
    "warning", "disk", "circle", "spike", "thorn", "danger",
    "needle", "impale", "attack", "red", "vicious"
}

local seen = setmetatable({}, { __mode = "k" })
local lines = {}
local printed = 0
local started = os.clock()
local connections = {}
local stopped = false
local gui
local statusLabel
local outputBox
local scrollFrame
local stopButton

local function pathOf(instance)
    local ok, value = pcall(function()
        return instance:GetFullName()
    end)
    return ok and value or instance.Name
end

local function isRed(color)
    return color.R >= 0.62 and color.G <= 0.42 and color.B <= 0.42
        and color.R > color.G * 1.35 and color.R > color.B * 1.35
end

local function hasHazardName(instance)
    local name = string.lower(instance.Name)
    for _, pattern in ipairs(patterns) do
        if string.find(name, pattern, 1, true) then
            return true
        end
    end
    return false
end

local function positionOf(instance)
    local ok, position = pcall(function()
        if instance:IsA("BasePart") then
            return instance.Position
        elseif instance:IsA("Model") then
            return instance:GetPivot().Position
        end
        local parent = instance.Parent
        if parent and parent:IsA("BasePart") then
            return parent.Position
        elseif parent and parent:IsA("Model") then
            return parent:GetPivot().Position
        end
        return nil
    end)
    if ok and position then
        return string.format("(%.1f, %.1f, %.1f)", position.X, position.Y, position.Z)
    end
    return "n/a"
end

local function refreshOutput()
    if not outputBox or not scrollFrame then
        return
    end
    local content = table.concat(lines, "\n")
    outputBox.Text = content

    local width = math.max(120, scrollFrame.AbsoluteSize.X - 20)
    local ok, bounds = pcall(function()
        return TextService:GetTextSize(content .. "\n ", outputBox.TextSize, outputBox.Font,
            Vector2.new(width, 100000))
    end)
    local height = ok and bounds.Y + 18 or math.max(180, (#lines * 18))
    outputBox.Size = UDim2.new(1, -12, 0, math.max(scrollFrame.AbsoluteSize.Y, height))
    scrollFrame.CanvasSize = UDim2.new(0, 0, 0, math.max(scrollFrame.AbsoluteSize.Y, height))
    task.defer(function()
        if scrollFrame then
            scrollFrame.CanvasPosition = Vector2.new(0, math.max(0, scrollFrame.AbsoluteCanvasSize.Y))
        end
    end)
end

local function addLine(message)
    lines[#lines + 1] = tostring(message)
    while #lines > MAX_LOGS do
        table.remove(lines, 1)
    end
    refreshOutput()
end

local function make(className, properties, parent)
    local object = Instance.new(className)
    for key, value in pairs(properties) do
        object[key] = value
    end
    object.Parent = parent
    return object
end

local function stopScan(reason)
    if stopped then
        return
    end
    stopped = true
    for _, connection in ipairs(connections) do
        pcall(function()
            connection:Disconnect()
        end)
    end
    connections = {}
    if statusLabel then
        statusLabel.Text = reason or "Stopped"
    end
    if stopButton then
        stopButton.Text = "Stopped"
        stopButton.Active = false
    end
end

-- Build a compact panel sized for phone screens.
do
    local playerGui = LocalPlayer:FindFirstChildOfClass("PlayerGui")
    if not playerGui then
        playerGui = LocalPlayer:WaitForChild("PlayerGui", 10)
    end
    if not playerGui then
        warn("[BH HazardScan] Could not find PlayerGui.")
        return
    end

    local old = playerGui:FindFirstChild("BHHazardInspectorMobile")
    if old then
        old:Destroy()
    end

    gui = make("ScreenGui", {
        Name = "BHHazardInspectorMobile",
        ResetOnSpawn = false,
        IgnoreGuiInset = true,
        DisplayOrder = 99999,
        ZIndexBehavior = Enum.ZIndexBehavior.Sibling,
    }, playerGui)

    local panel = make("Frame", {
        Name = "Panel",
        AnchorPoint = Vector2.new(0.5, 0.5),
        Position = UDim2.fromScale(0.5, 0.5),
        Size = UDim2.new(0.94, 0, 0.78, 0),
        BackgroundColor3 = Color3.fromRGB(25, 27, 33),
        BorderSizePixel = 0,
    }, gui)
    make("UICorner", { CornerRadius = UDim.new(0, 10) }, panel)
    make("UISizeConstraint", { MinSize = Vector2.new(280, 300), MaxSize = Vector2.new(620, 720) }, panel)

    local header = make("Frame", {
        Name = "Header", Size = UDim2.new(1, 0, 0, 44),
        BackgroundColor3 = Color3.fromRGB(39, 43, 53), BorderSizePixel = 0,
    }, panel)
    make("UICorner", { CornerRadius = UDim.new(0, 10) }, header)

    make("TextLabel", {
        Name = "Title", BackgroundTransparency = 1,
        Position = UDim2.new(0, 12, 0, 0), Size = UDim2.new(0.52, 0, 1, 0),
        Font = Enum.Font.GothamBold, Text = "Vicious Hazard Inspector",
        TextColor3 = Color3.fromRGB(245, 246, 250), TextSize = 15,
        TextXAlignment = Enum.TextXAlignment.Left,
    }, header)

    local function button(name, text, position, size, color)
        local b = make("TextButton", {
            Name = name, Position = position, Size = size,
            BackgroundColor3 = color, BorderSizePixel = 0,
            Font = Enum.Font.GothamBold, Text = text,
            TextColor3 = Color3.fromRGB(255, 255, 255), TextSize = 12,
            AutoButtonColor = true,
        }, header)
        make("UICorner", { CornerRadius = UDim.new(0, 6) }, b)
        return b
    end

    local copyButton = button("Copy", "COPY", UDim2.new(1, -158, 0, 8), UDim2.new(0, 58, 0, 28), Color3.fromRGB(48, 112, 82))
    stopButton = button("Stop", "STOP", UDim2.new(1, -94, 0, 8), UDim2.new(0, 48, 0, 28), Color3.fromRGB(145, 88, 42))
    local closeButton = button("Close", "X", UDim2.new(1, -40, 0, 8), UDim2.new(0, 32, 0, 28), Color3.fromRGB(130, 55, 60))

    statusLabel = make("TextLabel", {
        Name = "Status", BackgroundTransparency = 1,
        Position = UDim2.new(0, 12, 0, 48), Size = UDim2.new(1, -24, 0, 24),
        Font = Enum.Font.Gotham, Text = "Starting scan...",
        TextColor3 = Color3.fromRGB(190, 199, 215), TextSize = 12,
        TextXAlignment = Enum.TextXAlignment.Left,
    }, panel)

    scrollFrame = make("ScrollingFrame", {
        Name = "OutputScroll", Position = UDim2.new(0, 10, 0, 76),
        Size = UDim2.new(1, -20, 1, -86),
        BackgroundColor3 = Color3.fromRGB(14, 16, 20), BorderSizePixel = 0,
        ScrollBarThickness = 8, ScrollBarImageColor3 = Color3.fromRGB(120, 130, 150),
        CanvasSize = UDim2.new(0, 0, 0, 0), AutomaticCanvasSize = Enum.AutomaticSize.None,
    }, panel)
    make("UICorner", { CornerRadius = UDim.new(0, 7) }, scrollFrame)

    outputBox = make("TextBox", {
        Name = "Output", Position = UDim2.new(0, 8, 0, 8),
        Size = UDim2.new(1, -12, 1, -16),
        BackgroundTransparency = 1, BorderSizePixel = 0,
        ClearTextOnFocus = false, MultiLine = true, TextEditable = false,
        TextWrapped = true, TextXAlignment = Enum.TextXAlignment.Left,
        TextYAlignment = Enum.TextYAlignment.Top,
        Font = Enum.Font.Code, TextSize = 12,
        TextColor3 = Color3.fromRGB(220, 226, 236),
        Text = "Starting scan...",
    }, scrollFrame)

    copyButton.Activated:Connect(function()
        local content = table.concat(lines, "\n")
        local copied = false
        local candidates = {}
        if type(setclipboard) == "function" then candidates[#candidates + 1] = setclipboard end
        if type(toclipboard) == "function" then candidates[#candidates + 1] = toclipboard end
        if syn and type(syn.write_clipboard) == "function" then candidates[#candidates + 1] = syn.write_clipboard end
        for _, fn in ipairs(candidates) do
            local ok = pcall(fn, content)
            if ok then copied = true break end
        end
        if copied then
            statusLabel.Text = "Copied. Paste the report into your chat."
        else
            statusLabel.Text = "Clipboard unavailable: long-press the text below to select/copy."
            outputBox.TextEditable = true
        end
    end)

    stopButton.Activated:Connect(function()
        stopScan("Stopped by user")
    end)

    closeButton.Activated:Connect(function()
        stopScan("Closed")
        gui:Destroy()
        gui = nil
        outputBox = nil
        scrollFrame = nil
        statusLabel = nil
    end)
end

local function describe(instance, reason)
    if stopped or not instance or seen[instance] or printed >= MAX_LOGS then
        return
    end

    local named = hasHazardName(instance)
    local isPart = instance:IsA("BasePart")
    local red = false
    if isPart then
        local ok, value = pcall(function()
            return isRed(instance.Color)
        end)
        red = ok and value
    end

    if not named and not red then
        return
    end

    seen[instance] = true
    printed += 1

    local details = ""
    if isPart then
        local ok, value = pcall(function()
            return string.format(
                " size=(%.1f, %.1f, %.1f) color=(%.2f, %.2f, %.2f) material=%s transparency=%.2f shape=%s",
                instance.Size.X, instance.Size.Y, instance.Size.Z,
                instance.Color.R, instance.Color.G, instance.Color.B,
                tostring(instance.Material), instance.Transparency,
                instance:IsA("Part") and tostring(instance.Shape) or instance.ClassName
            )
        end)
        details = ok and value or " properties=n/a"
    end

    local line = string.format(
        "[%03d] %s | name=%q | class=%s | path=%s | pos=%s%s",
        printed, reason, instance.Name, instance.ClassName, pathOf(instance), positionOf(instance), details
    )
    addLine(line)
    if statusLabel then
        statusLabel.Text = string.format("Scanning... %d candidate objects / %d seconds", printed, math.floor(os.clock() - started))
    end
end

addLine("[BH HazardScan] Started. Keep this panel open during the red-circle and spike attacks.")
addLine("[BH HazardScan] Watching workspace for " .. WATCH_SECONDS .. " seconds. Use COPY when finished.")

-- Snapshot existing effects, then watch all newly-created descendants. Some attacks last only briefly.
for _, folderName in ipairs({ "Particles", "Monsters", "Effects" }) do
    if stopped then break end
    local folder = Workspace:FindFirstChild(folderName)
    if folder then
        for _, instance in ipairs(folder:GetDescendants()) do
            describe(instance, "EXISTING")
            if printed >= MAX_LOGS then break end
        end
    end
end

connections[#connections + 1] = Workspace.DescendantAdded:Connect(function(instance)
    describe(instance, "ADDED")
    task.defer(function()
        if not stopped and instance.Parent then
            describe(instance, "ADDED/DEFERRED")
        end
    end)
end)

-- Poll Particles as well, in case the game changes a name or adds descendants after parenting.
task.spawn(function()
    while not stopped and os.clock() - started < WATCH_SECONDS and printed < MAX_LOGS do
        local particles = Workspace:FindFirstChild("Particles")
        if particles then
            for _, instance in ipairs(particles:GetDescendants()) do
                describe(instance, "POLL")
                if printed >= MAX_LOGS then break end
            end
        end
        task.wait(0.25)
    end
end)

-- Update remaining time without printing to the console.
task.spawn(function()
    while not stopped and os.clock() - started < WATCH_SECONDS and printed < MAX_LOGS do
        if statusLabel then
            local remaining = math.max(0, math.ceil(WATCH_SECONDS - (os.clock() - started)))
            statusLabel.Text = string.format("Scanning... %d objects | %ds remaining", printed, remaining)
        end
        task.wait(1)
    end
    if not stopped then
        addLine(string.format("[BH HazardScan] Finished. Captured %d candidate objects in %.1f seconds.", printed, os.clock() - started))
        stopScan("Finished. Tap COPY and paste the report here.")
    end
end)
