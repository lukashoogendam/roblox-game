--!strict
-- Reads the race track the map builder made (Workspace.ClubMap.RaceTrack, contract in Shared.RaceConfig), works
-- out the checkpoint order a race has to follow, and publishes the checkpoint positions to the clients
-- (ReplicatedStorage.RaceTrackInfo) so the minimap and reset point work even when parts are streamed out.

local HttpService = game:GetService("HttpService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local RaceConfig = require(ReplicatedStorage.Shared.RaceConfig)

local Track = {}

export type Track = {
	model: Model,
	name: string,
	laps: number,
	isLoop: boolean,
	length: number,
	cps: { CFrame },
	sizes: { Vector3 },
	roads: { number }, -- road width at each checkpoint (the gate part's RoadWidth attribute, else its width - 18)
	grid: { CFrame },
	surface: Instance?,
	lowest: number, -- lowest checkpoint Y: falling far below it means off the world
	board: CFrame?, -- where the records board stands (the model's optional RecordsBoard marker)
}

-- Order to cross the checkpoints in. `seq[k]` is the checkpoint index needed k-th; `lapEnd[k]` is true when
-- crossing it completes a lap (the finish for the last lap); `lapOf[k]` is the lap being driven meanwhile.
export type Sequence = { seq: { number }, lapEnd: { boolean }, lapOf: { number }, laps: number }

local function findModel(): Model?
	local map = workspace:FindFirstChild("ClubMap")
	local m = map and map:FindFirstChild("RaceTrack")
	if m and m:IsA("Model") then
		return m
	end
	-- a loose test track (Studio only) may sit straight in Workspace
	local loose = workspace:FindFirstChild("RaceTrack")
	if loose and loose:IsA("Model") then
		return loose
	end
	return nil
end

local function numbered(folder: Instance?, prefix: string): { BasePart }
	local list = {}
	if not folder then
		return list
	end
	for _, c in folder:GetChildren() do
		if c:IsA("BasePart") and string.match(c.Name, "^" .. prefix .. "%d+$") then
			table.insert(list, c)
		end
	end
	table.sort(list, function(a, b)
		return (tonumber(string.match(a.Name, "%d+")) or 0) < (tonumber(string.match(b.Name, "%d+")) or 0)
	end)
	return list
end

-- the optional RecordsBoard marker: a BasePart, Attachment or CFrameValue anywhere in the track model
local function boardMarker(m: Model): CFrame?
	local mark = m:FindFirstChild("RecordsBoard", true)
	if mark and mark:IsA("BasePart") then
		return mark.CFrame
	elseif mark and mark:IsA("Attachment") then
		return mark.WorldCFrame
	elseif mark and mark:IsA("CFrameValue") then
		return mark.Value
	end
	return nil
end

function Track.load(): Track?
	local m = findModel()
	if not m then
		return nil
	end
	local cpParts = numbered(m:FindFirstChild("Checkpoints"), "CP")
	if #cpParts < 2 then
		return nil
	end
	local gridFolder = m:FindFirstChild("Grid")
	local grid = {}
	for i = 1, 8 do
		local s = gridFolder and gridFolder:FindFirstChild("Slot" .. i)
		if s and s:IsA("BasePart") then
			table.insert(grid, s.CFrame)
		elseif s and s:IsA("CFrameValue") then
			table.insert(grid, s.Value)
		elseif s and s:IsA("Attachment") then
			table.insert(grid, s.WorldCFrame)
		end
	end
	local cps, sizes, roads = {}, {}, {}
	local lowest = math.huge
	for _, p in cpParts do
		table.insert(cps, p.CFrame)
		table.insert(sizes, p.Size)
		local rw = p:GetAttribute("RoadWidth")
		table.insert(roads, if type(rw) == "number" then rw else math.max(p.Size.X - 18, 12))
		lowest = math.min(lowest, p.Position.Y)
	end
	if #grid == 0 then
		-- no grid: line up behind the first checkpoint
		local cf = cps[1]
		for i = 1, 8 do
			local row, col = (i - 1) // 2, (i - 1) % 2
			table.insert(grid, cf * CFrame.new((col - 0.5) * 9, 0, 20 + row * 18))
		end
	end
	local isLoop = m:GetAttribute("IsLoop") == true
	local laps = m:GetAttribute("Laps")
	if type(laps) ~= "number" then
		laps = if isLoop then RaceConfig.DEFAULT_LAPS else 1
	end
	local length = m:GetAttribute("LengthStuds")
	return {
		model = m,
		name = tostring(m:GetAttribute("TrackName") or "Clubronde"),
		laps = math.clamp(math.floor(laps :: number), 1, 20),
		isLoop = isLoop,
		length = if type(length) == "number" then length else 0,
		cps = cps,
		sizes = sizes,
		roads = roads,
		grid = grid,
		surface = m:FindFirstChild("Surface"),
		lowest = lowest,
		board = boardMarker(m),
	}
end

-- true when `cf` is behind the plane of checkpoint `cp` (about to cross it), and near it
local function behind(cp: CFrame, pos: Vector3): boolean
	local rel = cp:PointToObjectSpace(pos)
	return rel.Z > 0 and rel.Z < 400
end

function Track.sequence(t: Track, start: CFrame, laps: number?): Sequence
	local n = #t.cps
	local seq, lapEnd, lapOf = {}, {}, {}
	local function add(i: number, lap: number, ends: boolean)
		table.insert(seq, i)
		table.insert(lapEnd, ends)
		table.insert(lapOf, lap)
	end
	local startBehind = behind(t.cps[1], start.Position)
	if t.isLoop then
		local L = laps or t.laps
		if startBehind then
			add(1, 1, false) -- crossing the line at the start does not finish a lap
		end
		for lap = 1, L do
			for i = 2, n do
				add(i, lap, false)
			end
			add(1, lap, true)
		end
		return { seq = seq, lapEnd = lapEnd, lapOf = lapOf, laps = L }
	end
	for i = if startBehind then 1 else 2, n do
		add(i, 1, i == n)
	end
	return { seq = seq, lapEnd = lapEnd, lapOf = lapOf, laps = 1 }
end

-- publish the checkpoint data for the clients (minimap, wrong-way, reset)
function Track.publish(t: Track?)
	local f = ReplicatedStorage:FindFirstChild(RaceConfig.INFO)
	if not f then
		f = Instance.new("Folder")
		f.Name = RaceConfig.INFO
		f.Parent = ReplicatedStorage
	end
	assert(f, "RaceTrackInfo folder")
	if not t then
		f:SetAttribute("Points", "")
		return
	end
	local list = {}
	for i, cf in t.cps do
		local p, l = cf.Position, cf.LookVector
		table.insert(list, {
			math.floor(p.X * 10) / 10,
			math.floor(p.Y * 10) / 10,
			math.floor(p.Z * 10) / 10,
			math.floor(l.X * 1000) / 1000,
			math.floor(l.Z * 1000) / 1000,
			math.floor(t.sizes[i].X),
			math.floor(t.roads[i] * 10) / 10,
		})
	end
	f:SetAttribute("Name", t.name)
	f:SetAttribute("Laps", t.laps)
	f:SetAttribute("IsLoop", t.isLoop)
	f:SetAttribute("Length", t.length)
	f:SetAttribute("Points", HttpService:JSONEncode(list))
end

return Track
