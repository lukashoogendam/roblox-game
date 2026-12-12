--!strict
-- Kerstwinkel: the Cadeautjesjacht upgrade shop and its saved levels.
--   * levels live in their own DataStore next to the coins, key "User_<UserId>" (RTBF-friendly, userIds passed)
--   * saves merge with UpdateAsync: the record with more Kerststerren wins, otherwise each level keeps its maximum,
--     so a stale server or a failed load can never take an upgrade away
--   * buying is server-authoritative: price from Shared.PresentShared, coins through Economy.spend
--   * effects: walk speed is applied here; sack size, magnet and reindeer are read by Server.Presents
-- Levels are mirrored to player attributes (see PresentShared) for the client UI.
--
-- API (server):
--   Upgrades.level(player, id) -> number         Upgrades.stars(player) -> number
--   Upgrades.changed  RBXScriptSignal (player, id)  -- id = upgrade id or "sterren"

local DataStoreService = game:GetService("DataStoreService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local Workspace = game:GetService("Workspace")

local Economy = require(script.Parent.Economy)
local Remotes = require(script.Parent.Remotes)
local PresentShared = require(ReplicatedStorage.Shared.PresentShared)

local Upgrades = {}

local STORE_NAME = "SVC08_Kerstwinkel_v1"
local KEY_PREFIX = "User_"
local AUTOSAVE = 60
local SAVE_SOON = 7 -- seconds after a purchase (data store keys take one write per ~6 s)
local RETRIES = 3

type Levels = { [string]: number }
type Record = {
	levels: Levels,
	stars: number,
	loaded: boolean,
	dirty: boolean,
	saving: boolean,
	saveQueued: boolean,
}

local records: { [Player]: Record } = {}
local store: DataStore? = nil
local persist = true
local lastRequest: { [Player]: number } = {}
local changedEvent = Instance.new("BindableEvent")
Upgrades.changed = changedEvent.Event

local tellEvent: RemoteEvent
local presentEvent: RemoteEvent

local function tell(p: Player, text: string)
	if p.Parent then
		tellEvent:FireClient(p, "tell", { text = text })
	end
end

-- ── persistence ───────────────────────────────────────────────────────────

local function noApiAccess(err: any): boolean
	local msg = tostring(err)
	return string.find(msg, "StudioAccessToApisNotAllowed", 1, true) ~= nil
		or string.find(msg, "403", 1, true) ~= nil
		or string.find(msg, "must publish", 1, true) ~= nil
end

local function goMemoryOnly(err: any)
	if persist then
		persist = false
		warn("Upgrades: DataStore not available (" .. tostring(err) .. "); upgrades are kept in memory this session")
	end
end

local function attempt<T>(what: string, fn: () -> T): (boolean, T?)
	for i = 1, RETRIES do
		local ok, res = pcall(fn)
		if ok then
			return true, res
		end
		if noApiAccess(res) then
			goMemoryOnly(res)
			return false, nil
		end
		warn(string.format("Upgrades: %s failed (try %d/%d): %s", what, i, RETRIES, tostring(res)))
		if i < RETRIES then
			task.wait(2 ^ i)
		end
	end
	return false, nil
end

local function clampLevel(id: string, v: any): number
	local u = PresentShared.upgrade(id)
	local n = math.floor(tonumber(v) or 0)
	return if u then math.clamp(n, 0, u.max) else 0
end

local function mirror(p: Player, rec: Record)
	for _, u in PresentShared.UPGRADES do
		p:SetAttribute("Upg_" .. u.id, rec.levels[u.id] or 0)
	end
	p:SetAttribute("Kerststerren", rec.stars)
	p:SetAttribute("KerstwinkelGeladen", rec.loaded)
end

local function save(p: Player)
	local rec = records[p]
	local ds = store
	if not rec or not persist or not ds or not rec.dirty then
		return
	end
	while rec.saving do
		task.wait(0.2)
	end
	if not rec.dirty then
		return
	end
	rec.saving = true
	rec.dirty = false
	local userId = p.UserId
	local mine = table.clone(rec.levels)
	local myStars = rec.stars
	local ok = attempt("save " .. userId, function()
		return ds:UpdateAsync(KEY_PREFIX .. userId, function(old: any)
			local data = if type(old) == "table" then old else {}
			local oldStars = math.max(0, math.floor(tonumber(data.sterren) or 0))
			local levels = if type(data.levels) == "table" then data.levels else {}
			local out: Levels = {}
			if myStars > oldStars then
				out = mine -- a rebirth happened here: its (reset) levels are the truth
			elseif myStars == oldStars then
				for _, u in PresentShared.UPGRADES do
					out[u.id] = math.max(clampLevel(u.id, levels[u.id]), mine[u.id] or 0)
				end
			else
				return nil -- the store is ahead of this server (rebirth elsewhere): leave it alone
			end
			data.levels = out
			data.sterren = math.max(oldStars, myStars)
			data.updated = os.time()
			return data, { userId }
		end)
	end)
	if not ok then
		rec.dirty = true -- try again next autosave
	end
	rec.saving = false
end

local function scheduleSave(p: Player)
	local rec = records[p]
	if not rec or rec.saveQueued then
		return
	end
	rec.saveQueued = true
	task.delay(SAVE_SOON, function()
		rec.saveQueued = false
		if records[p] == rec then
			save(p)
		end
	end)
end

local function load(p: Player, rec: Record)
	local ds = store
	if persist and ds then
		local ok, data = attempt("load " .. p.UserId, function()
			return ds:GetAsync(KEY_PREFIX .. p.UserId)
		end)
		if ok and type(data) == "table" then
			local d = data :: any
			local levels = if type(d.levels) == "table" then d.levels else {}
			for _, u in PresentShared.UPGRADES do
				-- keep anything bought while the load was still running
				rec.levels[u.id] = math.max(rec.levels[u.id] or 0, clampLevel(u.id, levels[u.id]))
			end
			rec.stars = math.max(rec.stars, math.clamp(math.floor(tonumber(d.sterren) or 0), 0, 100))
		end
		-- on failure we keep level 0 and still allow play; max-merge on save keeps the stored levels safe
	end
	rec.loaded = true
	if records[p] == rec then
		mirror(p, rec)
		for _, u in PresentShared.UPGRADES do
			changedEvent:Fire(p, u.id)
		end
		changedEvent:Fire(p, "sterren")
	end
end

-- ── effects ───────────────────────────────────────────────────────────────

local function applySpeed(p: Player)
	local char = p.Character
	local hum = char and char:FindFirstChildOfClass("Humanoid")
	if hum then
		hum.WalkSpeed = PresentShared.walkSpeed(Upgrades.level(p, "snel"))
	end
end

-- ── shop requests ─────────────────────────────────────────────────────────

local function nearShop(p: Player): boolean
	local map = Workspace:FindFirstChild("ClubMap")
	local shop = map and map:FindFirstChild(PresentShared.SHOP_NAME)
	local point = shop and shop:FindFirstChild(PresentShared.PROMPT_POINT)
	local char = p.Character
	local hrp = char and char:FindFirstChild("HumanoidRootPart")
	if not (point and point:IsA("BasePart") and hrp and hrp:IsA("BasePart")) then
		return false
	end
	return (hrp.Position - point.Position).Magnitude <= PresentShared.SHOP_RANGE + 8
end

local function buy(p: Player, id: string)
	local rec = records[p]
	local u = PresentShared.upgrade(id)
	if not rec or not u then
		return
	end
	if not rec.loaded then
		tell(p, "Even geduld, je spullen worden nog geladen...")
		return
	end
	local level = rec.levels[id] or 0
	local price = PresentShared.price(u, level)
	if not price then
		tell(p, u.name .. " is al helemaal vol geüpgraded! ⭐")
		return
	end
	local ok = Economy.spend(p, price, "Kerstwinkel: " .. u.name)
	if not ok then
		tell(p, string.format("Je hebt nog %d munten nodig. Ga cadeautjes zoeken!", price - Economy.get(p)))
		return
	end
	rec.levels[id] = level + 1
	rec.dirty = true
	mirror(p, rec)
	scheduleSave(p)
	changedEvent:Fire(p, id)
	presentEvent:FireClient(p, "bought", { id = id, level = level + 1 })
	if id == "rendier" and level == 0 then
		tell(p, "Hoera! Rendier Rudolf helpt je nu cadeautjes zoeken! 🦌")
	else
		tell(p, string.format("%s %s: nu %s!", u.icon, u.name, u.effect(level + 1)))
	end
end

local function rebirth(p: Player)
	local rec = records[p]
	if not rec or not rec.loaded then
		return
	end
	local price = PresentShared.rebirthPrice(rec.stars)
	if not price then
		tell(p, "Je hebt alle Kerststerren al! Jij bent de echte Kerstkampioen! 🌟")
		return
	end
	local ok = Economy.spend(p, price, "Kerstster")
	if not ok then
		tell(p, string.format("Een Kerstster kost %d munten. Nog even sparen!", price))
		return
	end
	rec.stars += 1
	for _, u in PresentShared.UPGRADES do
		rec.levels[u.id] = 0
	end
	rec.dirty = true
	mirror(p, rec)
	scheduleSave(p)
	for _, u in PresentShared.UPGRADES do
		changedEvent:Fire(p, u.id)
	end
	changedEvent:Fire(p, "sterren")
	presentEvent:FireClient(p, "rebirth", { stars = rec.stars })
	tell(
		p,
		string.format(
			"🌟 Kerstster %d! Elk cadeautje is nu %d%% meer waard.",
			rec.stars,
			math.floor((PresentShared.multiplier(rec.stars) - 1) * 100 + 0.5)
		)
	)
end

local function onRequest(p: Player, action: any, arg: any)
	if type(action) ~= "string" then
		return
	end
	local now = os.clock()
	if now - (lastRequest[p] or 0) < 0.25 then
		return
	end
	lastRequest[p] = now
	if not nearShop(p) then
		tell(p, "Loop naar de Kerstwinkel bij de kerstboom om te winkelen.")
		return
	end
	if action == "buy" and type(arg) == "string" then
		buy(p, arg)
	elseif action == "rebirth" then
		rebirth(p)
	end
end

-- ── public ────────────────────────────────────────────────────────────────

function Upgrades.level(p: Player, id: string): number
	local rec = records[p]
	return if rec then rec.levels[id] or 0 else 0
end

function Upgrades.stars(p: Player): number
	local rec = records[p]
	return if rec then rec.stars else 0
end

local function onPlayerAdded(p: Player)
	if records[p] then
		return
	end
	local rec: Record = { levels = {}, stars = 0, loaded = false, dirty = false, saving = false, saveQueued = false }
	records[p] = rec
	mirror(p, rec)
	p.CharacterAdded:Connect(function(char)
		local hum = char:WaitForChild("Humanoid", 10)
		if hum and records[p] then
			applySpeed(p)
		end
	end)
	if p.Character then
		applySpeed(p)
	end
	task.spawn(load, p, rec)
end

local function setupPrompt()
	task.spawn(function()
		local map = Workspace:WaitForChild("ClubMap", 30)
		local shop = map and map:WaitForChild(PresentShared.SHOP_NAME, 30)
		local point = shop and shop:WaitForChild(PresentShared.PROMPT_POINT, 30)
		if not (point and point:IsA("BasePart")) then
			warn("Upgrades: Kerstwinkel not found in ClubMap; rebuild the map")
			return
		end
		local prompt = Instance.new("ProximityPrompt")
		prompt.Name = "KerstwinkelPrompt"
		prompt.ActionText = "Winkelen"
		prompt.ObjectText = "🎄 Kerstwinkel"
		prompt.MaxActivationDistance = 14
		prompt.RequiresLineOfSight = false
		prompt.HoldDuration = 0
		prompt.Parent = point
	end)
end

function Upgrades.Start()
	tellEvent = Remotes.event("ModeEvent")
	presentEvent = Remotes.event(PresentShared.EVENT)
	local request = Remotes.event(PresentShared.REQUEST)

	local ok, res = pcall(function()
		return DataStoreService:GetDataStore(STORE_NAME)
	end)
	if ok then
		store = res
	else
		goMemoryOnly(res)
	end
	if RunService:IsStudio() and game.PlaceId == 0 then
		goMemoryOnly("unpublished place")
	end

	changedEvent.Event:Connect(function(p: Player, id: string)
		if id == "snel" then
			applySpeed(p)
		end
	end)

	request.OnServerEvent:Connect(onRequest)
	Players.PlayerAdded:Connect(onPlayerAdded)
	Players.PlayerRemoving:Connect(function(p)
		lastRequest[p] = nil
		save(p)
		records[p] = nil
	end)
	for _, p in Players:GetPlayers() do
		onPlayerAdded(p)
	end
	setupPrompt()

	task.spawn(function()
		while true do
			task.wait(AUTOSAVE)
			for p in records do
				task.spawn(save, p)
			end
		end
	end)

	game:BindToClose(function()
		local left = 0
		for p in records do
			left += 1
			task.spawn(function()
				save(p)
				left -= 1
			end)
		end
		local deadline = os.clock() + 25
		while left > 0 and os.clock() < deadline do
			task.wait(0.1)
		end
	end)
end

return Upgrades
