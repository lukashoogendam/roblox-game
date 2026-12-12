--!strict
-- SVC Obby free-play progress, saved per player in its own DataStore under "User_<UserId>" (RTBF-friendly key,
-- userIds passed on every write), next to Economy's coin store.
--   current   checkpoint you continue from (1 .. stages + 1)
--   best      highest checkpoint ever reached (checkpoint coins are only paid above this)
--   finishes  how often you reached the golden trophy
-- Saves merge with UpdateAsync (best = max, finishes add up), so a failed load or a second server never loses
-- progress. Saved when dirty every AUTOSAVE seconds, on leave and on shutdown. Without API access (Studio)
-- progress lives in memory for the session.
--
-- API (server only):
--   ObbyProgress.get(player) -> Record?    (fields above; edit them, then call markDirty)
--   ObbyProgress.markDirty(player, newFinishes?)
--   ObbyProgress.loaded    RBXScriptSignal (player, record) once the stored progress is in

local DataStoreService = game:GetService("DataStoreService")
local Players = game:GetService("Players")
local RunService = game:GetService("RunService")

local ObbyProgress = {}

local STORE_NAME = "SVC08_Obby_v1"
local KEY_PREFIX = "User_"
local AUTOSAVE = 45
local RETRIES = 3

export type Record = {
	current: number,
	best: number,
	finishes: number,
	pendingFinishes: number, -- finishes not yet saved
	dirty: boolean,
	saving: boolean,
	isLoaded: boolean,
}

local records: { [Player]: Record } = {}
local store: DataStore? = nil
local persist = true
local loadedEvent = Instance.new("BindableEvent")
ObbyProgress.loaded = loadedEvent.Event

local function noApiAccess(err: any): boolean
	local msg = tostring(err)
	return string.find(msg, "StudioAccessToApisNotAllowed", 1, true) ~= nil
		or string.find(msg, "403", 1, true) ~= nil
		or string.find(msg, "must publish", 1, true) ~= nil
end

local function goMemoryOnly(err: any)
	if persist then
		persist = false
		warn("ObbyProgress: DataStore not available (" .. tostring(err) .. "); progress is kept in memory")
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
		warn(string.format("ObbyProgress: %s failed (try %d/%d): %s", what, i, RETRIES, tostring(res)))
		if i < RETRIES then
			task.wait(2 ^ i)
		end
	end
	return false, nil
end

local function num(v: any, default: number): number
	local n = tonumber(v)
	return if n then math.max(0, math.floor(n)) else default
end

local function save(player: Player)
	local rec = records[player]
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
	local addFinishes = rec.pendingFinishes
	local userId = player.UserId
	local ok = attempt("save " .. userId, function()
		return ds:UpdateAsync(KEY_PREFIX .. userId, function(old: any)
			local data = if type(old) == "table" then old else {}
			data.best = math.max(num(data.best, 1), rec.best)
			data.current = math.clamp(rec.current, 1, data.best)
			data.finishes = num(data.finishes, 0) + addFinishes
			data.updated = os.time()
			return data, { userId }
		end)
	end)
	if ok then
		rec.pendingFinishes -= addFinishes
	else
		rec.dirty = true -- try again at the next autosave
	end
	rec.saving = false
end

local function load(player: Player, rec: Record)
	local ds = store
	if persist and ds then
		local ok, data = attempt("load " .. player.UserId, function()
			return ds:GetAsync(KEY_PREFIX .. player.UserId)
		end)
		if ok and type(data) == "table" then
			local d = data :: any
			-- merge with anything already reached this session (the store only ever moves forward)
			local best = math.max(num(d.best, 1), rec.best)
			rec.best = best
			if rec.current <= 1 then
				rec.current = math.clamp(num(d.current, 1), 1, best)
			end
			rec.finishes = num(d.finishes, 0) + rec.pendingFinishes
		end
	end
	rec.isLoaded = true
	if records[player] == rec then
		loadedEvent:Fire(player, rec)
	end
end

local function onPlayerAdded(player: Player)
	if records[player] then
		return
	end
	local rec: Record = {
		current = 1,
		best = 1,
		finishes = 0,
		pendingFinishes = 0,
		dirty = false,
		saving = false,
		isLoaded = false,
	}
	records[player] = rec
	task.spawn(load, player, rec)
end

function ObbyProgress.get(player: Player): Record?
	return records[player]
end

function ObbyProgress.markDirty(player: Player, newFinishes: number?)
	local rec = records[player]
	if rec then
		rec.dirty = true
		if newFinishes and newFinishes > 0 then
			rec.pendingFinishes += newFinishes
			rec.finishes += newFinishes
		end
	end
end

function ObbyProgress.Start()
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
	Players.PlayerRemoving:Connect(function(player)
		save(player)
		records[player] = nil
	end)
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

return ObbyProgress
