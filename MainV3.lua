getgenv()._bhMainRelease = "2.15.26"
-- BubbleHop readable rebuild, based on the supplied BubbleHop, Vic Hop, and Atlas sources.
-- All in-world player movement is routed through Roblox PathfindingService.
-- Server changes still use Roblox TeleportService; this is separate from character navigation.
-- No key system, external UI loader, generated dispatch loops, or developer telemetry.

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
local SOURCE_MARKER = "BUBBLEHOP_READABLE_BUILD_2"
local ScriptOrigin = debug.info(1, "s")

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
