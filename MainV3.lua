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
