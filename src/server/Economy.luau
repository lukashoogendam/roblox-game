--!strict
-- SVC-munten: a per-player coin balance, saved in a DataStore under "User_<UserId>" (RTBF-friendly key).
-- Saves are deltas merged with UpdateAsync, so a failed load or a second server can never wipe coins.
-- Autosave every AUTOSAVE seconds, on leave and on shutdown, each with retries. In Studio without API
-- access the store is unreachable and coins live in memory only for the session.
--
-- API for game modes / shops (server only):
--   Economy.add(player, n, reason?)    -> new balance      (+N popup on the player's HUD)
--   Economy.get(player)                -> balance
--   Economy.spend(player, n, reason?)  -> (ok, balance)    (refuses when the player cannot afford it)
--   Economy.changed                    RBXScriptSignal (player, balance, delta, reason)
-- Shown in leaderstats.Munten (also read by the client HUD).

local DataStoreService = game:GetService("DataStoreService")
local Players = game:GetService("Players")
local RunService = game:GetService("RunService")

local Remotes = require(script.Parent.Remotes)

local Economy = {}

local STORE_NAME = "SVC08_Munten_v1"
local KEY_PREFIX = "User_"
local AUTOSAVE = 60
local RETRIES = 3

type Record = {
	base: number, -- balance in the store at the last load/save
	pending: number, -- change not yet saved
	loaded: boolean,
	saving: boolean,
	stat: IntValue,
}

local records: { [Player]: Record } = {}
local store: DataStore? = nil
local persist = true
local changedEvent = Instance.new("BindableEvent")
Economy.changed = changedEvent.Event

local popup = Remotes.event("CoinPopup")

local function noApiAccess(err: any): boolean
	local msg = tostring(err)
	return string.find(msg, "StudioAccessToApisNotAllowed", 1, true) ~= nil
		or string.find(msg, "403", 1, true) ~= nil
		or string.find(msg, "must publish", 1, true) ~= nil
end

local function goMemoryOnly(err: any)
	if persist then
		persist = false
		warn("Economy: DataStore not available (" .. tostring(err) .. "); coins are kept in memory this session")
	end
end

-- pcall with retries and back-off; stops early when the place has no API access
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
		warn(string.format("Economy: %s failed (try %d/%d): %s", what, i, RETRIES, tostring(res)))
		if i < RETRIES then
			task.wait(2 ^ i)
		end
	end
	return false, nil
end

local function balanceOf(rec: Record): number
	return math.max(0, rec.base + rec.pending)
end

local function refresh(_player: Player, rec: Record)
	rec.stat.Value = balanceOf(rec)
end

local function save(player: Player)
	local rec = records[player]
	local ds = store
	if not rec or not persist or not ds or rec.pending == 0 then
		return
	end
	while rec.saving do
		task.wait(0.2)
	end
	local delta = rec.pending
	if delta == 0 then
		return
	end
	rec.saving = true
	local userId = player.UserId
	local newBase: number? = nil
	local ok = attempt("save " .. userId, function()
		return ds:UpdateAsync(KEY_PREFIX .. userId, function(old: any)
			local data = if type(old) == "table" then old else {}
			local coins = math.max(0, (tonumber(data.coins) or 0) + delta)
			data.coins = coins
			data.updated = os.time()
			newBase = coins
			return data, { userId }
		end)
	end)
	if ok and newBase then
		rec.pending -= delta
		rec.base = newBase -- the stored balance now includes the delta
		if not rec.loaded then
			rec.loaded = true -- the store's answer is the real balance
		end
		refresh(player, rec)
	end
	rec.saving = false
end

local function load(player: Player, rec: Record)
	local ds = store
	if not persist or not ds then
		rec.loaded = true
		return
	end
	local ok, data = attempt("load " .. player.UserId, function()
		return ds:GetAsync(KEY_PREFIX .. player.UserId)
	end)
	if ok then
		local coins = if type(data) == "table" then tonumber((data :: any).coins) else nil
		rec.base = coins or 0
		rec.loaded = true
	end
	-- on failure: keep base 0 and only save deltas (merged on top of whatever is stored)
	if records[player] == rec then
		refresh(player, rec)
	end
end

local function onPlayerAdded(player: Player)
	if records[player] then
		return
	end
	local stats = player:FindFirstChild("leaderstats")
	if not stats then
		stats = Instance.new("Folder")
		stats.Name = "leaderstats"
		stats.Parent = player
	end
	local stat = Instance.new("IntValue")
	stat.Name = "Munten"
	stat.Value = 0
	stat.Parent = stats
	local rec: Record = { base = 0, pending = 0, loaded = false, saving = false, stat = stat }
	records[player] = rec
	task.spawn(load, player, rec)
end

local function onPlayerRemoving(player: Player)
	save(player)
	records[player] = nil
end

function Economy.get(player: Player): number
	local rec = records[player]
	return if rec then balanceOf(rec) else 0
end

function Economy.add(player: Player, n: number, reason: string?): number
	local rec = records[player]
	local amount = math.floor(tonumber(n) or 0)
	if not rec or amount <= 0 then
		return Economy.get(player)
	end
	rec.pending += amount
	refresh(player, rec)
	popup:FireClient(player, amount, reason or "")
	local bal = balanceOf(rec)
	changedEvent:Fire(player, bal, amount, reason or "")
	return bal
end

-- shop stub: take coins if the player has enough
function Economy.spend(player: Player, n: number, reason: string?): (boolean, number)
	local rec = records[player]
	local amount = math.floor(tonumber(n) or 0)
	if not rec or amount <= 0 or balanceOf(rec) < amount then
		return false, Economy.get(player)
	end
	rec.pending -= amount
	refresh(player, rec)
	local bal = balanceOf(rec)
	changedEvent:Fire(player, bal, -amount, reason or "")
	return true, bal
end

function Economy.Start()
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

	Players.PlayerAdded:Connect(onPlayerAdded)
	Players.PlayerRemoving:Connect(onPlayerRemoving)
	for _, p in Players:GetPlayers() do
		onPlayerAdded(p)
	end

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

return Economy
