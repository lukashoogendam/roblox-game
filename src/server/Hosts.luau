--!strict
-- Who may pick the game mode ("host" / scheidsrechter). A player is a host when they are:
--   * the private-server owner (game.PrivateServerOwnerId), on a private server
--   * the place creator (game.CreatorId, user-owned places)
--   * listed in Personal.hosts (ServerStorage.Build.Personal, gitignored, optional)
--   * anyone at all while testing in Studio
-- If none of them is in the server, the player who has been here longest is the host.
-- Hosts get the IsHost attribute (replicated, used by the UI) and the Scheidsrechtersfluitje tool, which is
-- handed out again on every spawn and moved when the host changes.

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local ServerStorage = game:GetService("ServerStorage")

local ModeShared = require(ReplicatedStorage.Shared.ModeShared)

local Hosts = {}

local joinedAt: { [Player]: number } = {}
local listed: { [number]: boolean } = {}
local changedEvent = Instance.new("BindableEvent")
Hosts.changed = changedEvent.Event -- fires after the host set changed

local function loadPersonalHosts()
	local build = ServerStorage:FindFirstChild("Build")
	local mod = build and build:FindFirstChild("Personal")
	if not mod or not mod:IsA("ModuleScript") then
		return
	end
	local ok, personal = pcall(require, mod)
	if ok and type(personal) == "table" and type((personal :: any).hosts) == "table" then
		for _, id in (personal :: any).hosts do
			if type(id) == "number" then
				listed[id] = true
			end
		end
	end
end

local function authorised(p: Player): boolean
	if RunService:IsStudio() then
		return true
	end
	if game.PrivateServerId ~= "" and game.PrivateServerOwnerId ~= 0 and p.UserId == game.PrivateServerOwnerId then
		return true
	end
	if game.CreatorType == Enum.CreatorType.User and p.UserId == game.CreatorId then
		return true
	end
	return listed[p.UserId] == true
end

-- the whistle: a small chrome whistle on a red cord
local function makeWhistle(): Tool
	local tool = Instance.new("Tool")
	tool.Name = ModeShared.WHISTLE_NAME
	tool.ToolTip = "Kies een spel of fluit het af"
	tool.CanBeDropped = false
	tool.RequiresHandle = true
	tool.GripPos = Vector3.new(0, -0.15, 0)
	local handle = Instance.new("Part")
	handle.Name = "Handle"
	handle.Size = Vector3.new(0.5, 0.35, 0.8)
	handle.Color = Color3.fromRGB(210, 214, 220)
	handle.Material = Enum.Material.Metal
	handle.Reflectance = 0.2
	handle.CanCollide = false
	handle.Massless = true
	handle.Parent = tool
	local mouth = Instance.new("Part")
	mouth.Name = "Mouthpiece"
	mouth.Size = Vector3.new(0.22, 0.18, 0.4)
	mouth.Color = Color3.fromRGB(30, 30, 34)
	mouth.CanCollide = false
	mouth.Massless = true
	mouth.CFrame = handle.CFrame * CFrame.new(0, 0.05, -0.55)
	mouth.Parent = tool
	local cord = Instance.new("Part")
	cord.Name = "Cord"
	cord.Size = Vector3.new(0.08, 0.08, 0.9)
	cord.Color = ModeShared.COLORS.red
	cord.Material = Enum.Material.Fabric
	cord.CanCollide = false
	cord.Massless = true
	cord.CFrame = handle.CFrame * CFrame.new(0, -0.1, 0.8)
	cord.Parent = tool
	for _, piece in { mouth, cord } do
		local weld = Instance.new("WeldConstraint")
		weld.Part0 = handle
		weld.Part1 = piece
		weld.Parent = handle
	end
	return tool
end

local function hasWhistle(p: Player): Tool?
	for _, where in { p:FindFirstChildOfClass("Backpack"), p.Character } do
		local t = where and where:FindFirstChild(ModeShared.WHISTLE_NAME)
		if t and t:IsA("Tool") then
			return t
		end
	end
	return nil
end

local function syncWhistle(p: Player)
	local isHost = p:GetAttribute("IsHost") == true
	local tool = hasWhistle(p)
	if isHost and not tool then
		local bp = p:FindFirstChildOfClass("Backpack")
		if bp and p.Character then
			makeWhistle().Parent = bp
		end
	elseif not isHost and tool then
		tool:Destroy()
	end
end

local function recompute(leaving: Player?)
	local players = Players:GetPlayers()
	local idx = leaving and table.find(players, leaving)
	if idx then
		table.remove(players, idx)
	end
	local hosts: { [Player]: boolean } = {}
	local any = false
	for _, p in players do
		if authorised(p) then
			hosts[p] = true
			any = true
		end
	end
	if not any then
		local oldest: Player? = nil
		for _, p in players do
			if not oldest or (joinedAt[p] or math.huge) < (joinedAt[oldest] or math.huge) then
				oldest = p
			end
		end
		if oldest then
			hosts[oldest] = true
		end
	end
	local changed = false
	for _, p in players do
		local now = hosts[p] == true
		if (p:GetAttribute("IsHost") == true) ~= now then
			p:SetAttribute("IsHost", now)
			changed = true
		end
		syncWhistle(p)
	end
	if changed then
		changedEvent:Fire()
	end
end

function Hosts.isHost(p: Player): boolean
	return p:GetAttribute("IsHost") == true
end

-- any host currently in the server (for messages like "de scheidsrechter kiest")
function Hosts.list(): { Player }
	local out = {}
	for _, p in Players:GetPlayers() do
		if Hosts.isHost(p) then
			table.insert(out, p)
		end
	end
	return out
end

local function onPlayerAdded(p: Player)
	joinedAt[p] = joinedAt[p] or os.clock()
	p.CharacterAdded:Connect(function()
		task.defer(syncWhistle, p) -- the Backpack is refilled after CharacterAdded
	end)
	recompute()
end

function Hosts.Start()
	loadPersonalHosts()
	Players.PlayerAdded:Connect(onPlayerAdded)
	Players.PlayerRemoving:Connect(function(p)
		joinedAt[p] = nil
		recompute(p)
	end)
	for _, p in Players:GetPlayers() do
		onPlayerAdded(p)
	end
end

return Hosts
