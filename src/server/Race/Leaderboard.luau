--!strict
-- All-time best race times per track: an OrderedDataStore per track ("SVC08_RaceBest_v1_<track>") with keys
-- "User_<UserId>" (RTBF-friendly) and the time in milliseconds (lower is better). A board next to the start grid
-- (a Part made at runtime, not in the map build) shows the top 10. In Studio without API access the times live in
-- memory for the session only.

local DataStoreService = game:GetService("DataStoreService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local ModeShared = require(ReplicatedStorage.Shared.ModeShared)
local RaceConfig = require(ReplicatedStorage.Shared.RaceConfig)

local Leaderboard = {}

local PREFIX = "SVC08_RaceBest_v1_"
local KEY = "User_"
local TOP = 10
local COL = ModeShared.COLORS

type Entry = { userId: number, ms: number }

local stores: { [string]: OrderedDataStore | false } = {}
local memory: { [string]: { [number]: number } } = {} -- track -> userId -> ms (session cache and Studio fallback)
local names: { [number]: string } = {}
local board: Part? = nil
local boardTrack = ""
local rows: { TextLabel } = {}
local titleLabel: TextLabel? = nil

local function storeFor(track: string): OrderedDataStore?
	local s = stores[track]
	if s ~= nil then
		return s or nil
	end
	local safe = string.gsub(track, "[^%w]", "")
	local ok, res = pcall(function()
		return DataStoreService:GetOrderedDataStore(PREFIX .. string.sub(safe, 1, 30))
	end)
	stores[track] = if ok then res else false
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

-- the player's all-time best on this track in seconds, or nil
function Leaderboard.best(p: Player, track: string): number?
	local mem = memory[track]
	if mem and mem[p.UserId] then
		return mem[p.UserId] / 1000
	end
	local store = storeFor(track)
	if not store then
		return nil
	end
	local ok, v = pcall(function()
		return store:GetAsync(KEY .. p.UserId)
	end)
	if ok and type(v) == "number" then
		memory[track] = memory[track] or {}
		memory[track][p.UserId] = v
		return v / 1000
	end
	return nil
end

-- record a finish; returns true when it beats the player's own best (yields)
function Leaderboard.submit(p: Player, track: string, seconds: number): boolean
	local ms = math.floor(seconds * 1000 + 0.5)
	if ms <= 0 then
		return false
	end
	local before = Leaderboard.best(p, track)
	local improved = before == nil or ms < math.floor(before * 1000 + 0.5)
	if improved then
		memory[track] = memory[track] or {}
		memory[track][p.UserId] = ms
		local store = storeFor(track)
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

local function top(track: string): { Entry }
	local merged: { [number]: number } = {}
	local store = storeFor(track)
	if store then
		local ok, pages = pcall(function()
			return store:GetSortedAsync(true, TOP)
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
	for id, ms in memory[track] or {} do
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
	while #list > TOP do
		table.remove(list)
	end
	return list
end

-- (re)build the board beside the grid of `track`
function Leaderboard.place(track: string, slot1: CFrame, firstCP: CFrame, roadWidth: number)
	if board then
		board:Destroy()
		board = nil
	end
	boardTrack = track
	-- beside the road, a little behind the first grid slot, facing the cars on the grid
	local side = firstCP.RightVector
	local dir = Vector3.new(firstCP.LookVector.X, 0, firstCP.LookVector.Z).Unit
	local base = Vector3.new(firstCP.Position.X, slot1.Position.Y, firstCP.Position.Z)
	local pos = base + side * (roadWidth / 2 + 14) - dir * 6 + Vector3.new(0, 9, 0)
	local params = RaycastParams.new()
	local carFolder = workspace:FindFirstChild(RaceConfig.CARS)
	params.FilterDescendantsInstances = if carFolder then { carFolder } else {}
	local hit = workspace:Raycast(pos + Vector3.new(0, 30, 0), Vector3.new(0, -80, 0), params)
	if hit then
		pos = Vector3.new(pos.X, hit.Position.Y + 9, pos.Z)
	end
	local p = Instance.new("Part")
	p.Name = "RaceRecords"
	p.Size = Vector3.new(16, 11, 0.6)
	p.CFrame = CFrame.lookAt(pos, pos - dir) -- front face towards the approaching cars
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
		post.CFrame = p.CFrame * CFrame.new(sx * 7, -9.5, 0)
		post.Anchored = true
		post.CanCollide = false
		post.CanQuery = false
		post.Color = COL.white
		post.Parent = p
	end
	local gui = Instance.new("SurfaceGui")
	gui.Face = Enum.NormalId.Front
	gui.CanvasSize = Vector2.new(640, 440)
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
	sub.Text = track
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
	p.Parent = workspace
	board = p
	task.spawn(Leaderboard.refresh)
end

function Leaderboard.refresh()
	if not board or boardTrack == "" then
		return
	end
	local list = top(boardTrack)
	if titleLabel then
		titleLabel.Text = boardTrack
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
