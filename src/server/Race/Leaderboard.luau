--!strict
-- All-time best race times per track format: an OrderedDataStore per board ("SVC08_RaceBest_v2_<key>", the total
-- race time) and one for the fastest single lap ("SVC08_RaceLap_v2_<key>"), keys "User_<UserId>" (RTBF-friendly)
-- and the time in milliseconds (lower is better). The board key (Leaderboard.key) is the track name plus the lap
-- count and the lap length in metres, so a new route, a longer/shorter loop or another lap count starts fresh
-- stores by itself (v2: the 1-lap format; the old 3-lap v1 times are no longer shown). A board next to the start
-- grid (a Part made at runtime, not in the map build) shows the top 10 race times, plus the fastest lap when a
-- race has more than one lap. In Studio without API access the times live in memory for the session only.

local DataStoreService = game:GetService("DataStoreService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local ModeShared = require(ReplicatedStorage.Shared.ModeShared)
local RaceConfig = require(ReplicatedStorage.Shared.RaceConfig)

local Leaderboard = {}

local PREFIX = "SVC08_RaceBest_v2_" -- total race time
local LAP_PREFIX = "SVC08_RaceLap_v2_" -- fastest single lap
local KEY = "User_"
local TOP = 10
local COL = ModeShared.COLORS

type Entry = { userId: number, ms: number }

local stores: { [string]: OrderedDataStore | false } = {}
local memory: { [string]: { [number]: number } } = {} -- store name -> userId -> ms (session cache, Studio fallback)
local names: { [number]: string } = {}
local board: Part? = nil
local boardTrack = "" -- board key (Leaderboard.key)
local boardName = "" -- track name shown on the board
local boardLaps = 1
local rows: { TextLabel } = {}
local titleLabel: TextLabel? = nil
local lapLabel: TextLabel? = nil

-- data store name for a board key: PREFIX or LAP_PREFIX plus the key (already safe, see Leaderboard.key)
local function storeName(prefix: string, key: string): string
	return prefix .. key
end

-- board key of a track format: name without spaces/punctuation, lap count and lap length (metres), e.g.
-- "Clubronde_1x1592"; times on a different format never mix
function Leaderboard.key(track: string, laps: number, lengthStuds: number): string
	local safe = string.sub((string.gsub(track, "[^%w]", "")), 1, 20)
	return string.format("%s_%dx%d", safe, laps, math.floor(lengthStuds / RaceConfig.STUDS_PER_METRE + 0.5))
end

local function storeFor(name: string): OrderedDataStore?
	local s = stores[name]
	if s ~= nil then
		return s or nil
	end
	local ok, res = pcall(function()
		return DataStoreService:GetOrderedDataStore(name)
	end)
	stores[name] = if ok then res else false
	return if ok then res else nil
end

local function nameOf(userId: number): string
	local n = names[userId]
	if n then
		return n
	end
	local p = Players:GetPlayerByUserId(userId)
	if p then
		names[userId] = p.DisplayName
		return p.DisplayName
	end
	local ok, res = pcall(function()
		return Players:GetNameFromUserIdAsync(userId)
	end)
	n = if ok and type(res) == "string" then res else "Racer"
	names[userId] = n
	return n
end

local function bestIn(name: string, p: Player): number?
	local mem = memory[name]
	if mem and mem[p.UserId] then
		return mem[p.UserId] / 1000
	end
	local store = storeFor(name)
	if not store then
		return nil
	end
	local ok, v = pcall(function()
		return store:GetAsync(KEY .. p.UserId)
	end)
	if ok and type(v) == "number" then
		memory[name] = memory[name] or {}
		memory[name][p.UserId] = v
		return v / 1000
	end
	return nil
end

local function submitIn(name: string, p: Player, seconds: number): boolean
	local ms = math.floor(seconds * 1000 + 0.5)
	if ms <= 0 then
		return false
	end
	local before = bestIn(name, p)
	local improved = before == nil or ms < math.floor(before * 1000 + 0.5)
	if improved then
		memory[name] = memory[name] or {}
		memory[name][p.UserId] = ms
		local store = storeFor(name)
		if store then
			local ok, err = pcall(function()
				store:UpdateAsync(KEY .. p.UserId, function(old: number?)
					if type(old) == "number" and old <= ms then
						return nil
					end
					return ms
				end)
			end)
			if not ok then
				warn("Race leaderboard: save failed (" .. tostring(err) .. ")")
			end
		end
		task.spawn(Leaderboard.refresh)
	end
	return improved
end

-- the player's all-time best race time on this board (key) in seconds, or nil (yields)
function Leaderboard.best(p: Player, key: string): number?
	return bestIn(storeName(PREFIX, key), p)
end

-- record a finished race (total time) on a board (key); returns true when it beats the player's own best (yields)
function Leaderboard.submit(p: Player, key: string, seconds: number): boolean
	return submitIn(storeName(PREFIX, key), p, seconds)
end

-- record a lap time; returns true when it is the player's fastest lap ever on this board (yields)
function Leaderboard.submitLap(p: Player, key: string, seconds: number): boolean
	return submitIn(storeName(LAP_PREFIX, key), p, seconds)
end

local function top(name: string, count: number): { Entry }
	local merged: { [number]: number } = {}
	local store = storeFor(name)
	if store then
		local ok, pages = pcall(function()
			return store:GetSortedAsync(true, count)
		end)
		if ok and pages then
			for _, item in (pages :: DataStorePages):GetCurrentPage() do
				local id = tonumber(string.match(item.key, "%d+"))
				if id and type(item.value) == "number" then
					merged[id] = item.value
				end
			end
		end
	end
	for id, ms in memory[name] or {} do
		if not merged[id] or ms < merged[id] then
			merged[id] = ms
		end
	end
	local list: { Entry } = {}
	for id, ms in merged do
		table.insert(list, { userId = id, ms = ms })
	end
	table.sort(list, function(a, b)
		return a.ms < b.ms
	end)
	while #list > count do
		table.remove(list)
	end
	return list
end

-- (re)build the board beside the grid of `track`: at `marker` (ground position, LookVector = the way the face
-- looks) when the track model has one, else on the verge to the right of the start/finish line facing the grid
function Leaderboard.place(
	track: string,
	key: string,
	laps: number,
	slot1: CFrame,
	firstCP: CFrame,
	roadWidth: number,
	marker: CFrame?
)
	if board then
		board:Destroy()
		board = nil
	end
	boardTrack = key
	boardName = track
	boardLaps = laps
	local pos: Vector3
	local face: Vector3 -- the way the board's face looks
	if marker then
		pos = marker.Position + Vector3.new(0, 9, 0)
		face = Vector3.new(marker.LookVector.X, 0, marker.LookVector.Z)
	else
		local side = firstCP.RightVector
		local dir = Vector3.new(firstCP.LookVector.X, 0, firstCP.LookVector.Z)
		local base = Vector3.new(firstCP.Position.X, slot1.Position.Y, firstCP.Position.Z)
		pos = base + side * (roadWidth / 2 + 9) - dir.Unit * 6 + Vector3.new(0, 9, 0)
		face = -dir -- towards the approaching cars
	end
	if face.Magnitude < 0.1 then
		face = Vector3.new(0, 0, 1)
	end
	local params = RaycastParams.new()
	local carFolder = workspace:FindFirstChild(RaceConfig.CARS)
	params.FilterDescendantsInstances = if carFolder then { carFolder } else {}
	local hit = workspace:Raycast(pos + Vector3.new(0, 30, 0), Vector3.new(0, -80, 0), params)
	if hit then
		pos = Vector3.new(pos.X, hit.Position.Y + 9, pos.Z)
	end
	local p = Instance.new("Part")
	p.Name = "RaceRecords"
	p.Size = Vector3.new(16, 12, 0.6)
	p.CFrame = CFrame.lookAlong(pos, face.Unit)
	p.Anchored = true
	p.CanCollide = false
	p.CanTouch = false
	p.CanQuery = false
	p.Color = COL.navy
	p.Material = Enum.Material.SmoothPlastic
	for _, sx in { -1, 1 } do
		local post = Instance.new("Part")
		post.Name = "Post"
		post.Size = Vector3.new(0.5, 9, 0.5)
		post.CFrame = p.CFrame * CFrame.new(sx * 7, -10, 0)
		post.Anchored = true
		post.CanCollide = false
		post.CanQuery = false
		post.Color = COL.white
		post.Parent = p
	end
	local gui = Instance.new("SurfaceGui")
	gui.Face = Enum.NormalId.Front
	gui.CanvasSize = Vector2.new(640, 480)
	gui.LightInfluence = 0.2
	gui.Parent = p
	local bg = Instance.new("Frame")
	bg.Size = UDim2.fromScale(1, 1)
	bg.BackgroundColor3 = COL.navy
	bg.Parent = gui
	local head = Instance.new("TextLabel")
	head.Size = UDim2.new(1, 0, 0, 70)
	head.BackgroundColor3 = COL.red
	head.TextColor3 = COL.white
	head.Font = Enum.Font.GothamBlack
	head.TextScaled = true
	head.Text = "🏆 Snelste tijden"
	head.Parent = bg
	local pad = Instance.new("UIPadding")
	pad.PaddingLeft = UDim.new(0, 16)
	pad.PaddingRight = UDim.new(0, 16)
	pad.PaddingTop = UDim.new(0, 8)
	pad.PaddingBottom = UDim.new(0, 8)
	pad.Parent = head
	local sub = Instance.new("TextLabel")
	sub.Position = UDim2.fromOffset(0, 70)
	sub.Size = UDim2.new(1, 0, 0, 34)
	sub.BackgroundTransparency = 1
	sub.TextColor3 = COL.gold
	sub.Font = Enum.Font.GothamBold
	sub.TextScaled = true
	sub.Text = boardName
	sub.Parent = bg
	titleLabel = sub
	table.clear(rows)
	for i = 1, TOP do
		local row = Instance.new("TextLabel")
		row.Position = UDim2.fromOffset(24, 108 + (i - 1) * 32)
		row.Size = UDim2.new(1, -48, 0, 30)
		row.BackgroundTransparency = 1
		row.TextColor3 = if i == 1 then COL.gold else COL.white
		row.Font = Enum.Font.GothamBold
		row.TextScaled = true
		row.TextXAlignment = Enum.TextXAlignment.Left
		row.Text = ""
		row.Parent = bg
		table.insert(rows, row)
	end
	local lap = Instance.new("TextLabel")
	lap.Position = UDim2.fromOffset(24, 108 + TOP * 32 + 8)
	lap.Size = UDim2.new(1, -48, 0, 30)
	lap.BackgroundTransparency = 1
	lap.TextColor3 = COL.gold
	lap.Font = Enum.Font.GothamBlack
	lap.TextScaled = true
	lap.TextXAlignment = Enum.TextXAlignment.Left
	lap.Text = ""
	lap.Parent = bg
	lapLabel = lap
	p.Parent = workspace
	board = p
	task.spawn(Leaderboard.refresh)
end

function Leaderboard.refresh()
	if not board or boardTrack == "" then
		return
	end
	local track = boardTrack
	local list = top(storeName(PREFIX, track), TOP)
	local laps: { Entry } = if boardLaps > 1 then top(storeName(LAP_PREFIX, track), 1) else {}
	if track ~= boardTrack then
		return -- the track changed while this was loading
	end
	if titleLabel then
		titleLabel.Text = if boardLaps > 1
			then string.format("%s  •  %d rondjes", boardName, boardLaps)
			else boardName .. "  •  1 rondje"
	end
	if lapLabel then
		local best = laps[1]
		lapLabel.Text = if best
			then string.format("⚡ Snelste ronde: %s  %s", RaceConfig.time(best.ms / 1000), nameOf(best.userId))
			else ""
	end
	for i, row in rows do
		local e = list[i]
		if e then
			row.Text = string.format("%d.  %s   %s", i, RaceConfig.time(e.ms / 1000), nameOf(e.userId))
		elseif i == 1 then
			row.Text = "Nog geen tijden. Rij jij de eerste?"
		else
			row.Text = ""
		end
	end
end

function Leaderboard.remove()
	if board then
		board:Destroy()
		board = nil
	end
end

return Leaderboard
