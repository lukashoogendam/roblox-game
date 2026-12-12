--!strict
-- Dribbelparcours runtime (layout: ReplicatedStorage.Shared.DribbelCourse, scenery: src/build/Dribbelparcours.luau).
--
--   * Free practice, any time: the ProximityPrompt "Oefenen" on a lane's start pad gives you your own ball and a
--     3-2-1 start. Not while you are in a game mode, and not while a Dribbelparcours race is on.
--   * Race (src/server/Modes/Dribbelparcours.luau): Dribbel.raceBegin / raceGo / raceEnd; everyone starts together.
--   * Rules per run (server, every frame): a cone passed on the wrong side or a missed gate = +2 s; checkpoints
--     record split times; losing the ball (too far from you, out of the lane, out of the zig-zag, off the plank)
--     puts it back on your last checkpoint (and you with it); the clock stops when you SHOOT the ball into the
--     goal from behind the shooting line.
--   * Times: personal best per player and the all-time top 10 in an OrderedDataStore (key = UserId, value =
--     hundredths of a second, lower is better); today's best times on this server as well. Both on the board
--     beside the start. A new personal best is worth PB_COINS.
--
-- Remotes: DribbelEvent server -> client ("start" | "go" | "split" | "miss" | "reset" | "finish" | "stop", data)
--          DribbelRequest client -> server ("stop")
-- Player attribute: DribbelPB (seconds, personal best), DribbelLane (lane while running)

local DataStoreService = game:GetService("DataStoreService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local Ball = require(ReplicatedStorage.Shared.Ball)
local Course = require(ReplicatedStorage.Shared.DribbelCourse)
local ModeShared = require(ReplicatedStorage.Shared.ModeShared)
local BallServer = require(script.Parent.Ball)
local Economy = require(script.Parent.Economy)
local Obby = require(script.Parent.Obby)
local Remotes = require(script.Parent.Remotes)

local Dribbel = {}

local STORE_NAME = "SVC08_Dribbel_v1"
local PRACTICE_MAX = 240
local LOST_DIST = 30
local LOST_TIME = 1.5
local PB_COINS = 5
local LANE_COLORS = {
	Color3.fromRGB(200, 16, 46),
	Color3.fromRGB(60, 120, 220),
	Color3.fromRGB(46, 160, 80),
	Color3.fromRGB(245, 150, 30),
}

type Event = { kind: string, x: number, z: number, side: number, half: number, cp: number }

export type Run = {
	player: Player,
	lane: number,
	race: boolean,
	frame: CFrame,
	handle: BallServer.Handle,
	actor: BallServer.Actor,
	started: boolean,
	t0: number,
	penalty: number,
	nextEvent: number,
	missed: { [number]: boolean },
	cp: number,
	splits: { number },
	prev: Vector3?,
	lostSince: number?,
	kickX: number,
	finished: number?,
	done: boolean,
	onFinish: ((run: Run, time: number) -> ())?,
	lastNag: number,
}

local runs: { [Player]: Run } = {}
local events: { Event } = {}
local courseFrame: CFrame? = nil
local ballFolder: Folder? = nil
local raceLock = false
local eventRemote: RemoteEvent
local modeEvent: RemoteEvent
local store: OrderedDataStore? = nil
local persist = true
local nameCache: { [number]: string } = {}
local today: { [number]: { name: string, time: number } } = {}
local boardDirty = true
local lastBoard = 0

local function serverNow(): number
	return workspace:GetServerTimeNow()
end

local function tell(p: Player, text: string)
	if p.Parent then
		modeEvent:FireClient(p, "tell", { text = text })
	end
end

local function send(r: Run, kind: string, data: { [string]: any })
	if r.player.Parent then
		eventRemote:FireClient(r.player, kind, data)
	end
end

local function rootOf(p: Player): BasePart?
	local char = p.Character
	local hrp = char and char:FindFirstChild("HumanoidRootPart")
	return if hrp and hrp:IsA("BasePart") then hrp else nil
end

local function courseModel(): Model?
	local map = workspace:FindFirstChild("ClubMap")
	local m = map and map:FindFirstChild(Course.MODEL)
	return if m and m:IsA("Model") then m else nil
end

function Dribbel.available(): boolean
	return courseFrame ~= nil
end

-- ── events along a lane ───────────────────────────────────────────────────

local function buildEvents()
	events = {}
	for _, c in Course.CONES do
		table.insert(events, { kind = "cone", x = c.x, z = c.z, side = c.side, half = 0, cp = 0 })
	end
	for _, g in Course.GATES do
		table.insert(events, { kind = "gate", x = g.x, z = g.z, side = 0, half = g.half, cp = 0 })
	end
	for i, cp in Course.CHECKPOINTS do
		if i > 1 then
			table.insert(events, { kind = "cp", x = cp.x, z = 0, side = 0, half = 0, cp = i })
		end
	end
	table.sort(events, function(a, b)
		return a.x < b.x
	end)
end

local function firstEventAfter(x: number): number
	for i, e in events do
		if e.x > x then
			return i
		end
	end
	return #events + 1
end

-- ── leaderboard ───────────────────────────────────────────────────────────

local function centis(t: number): number
	return math.floor(t * 100 + 0.5)
end

local function nameOf(userId: number): string
	local p = Players:GetPlayerByUserId(userId)
	if p then
		nameCache[userId] = p.DisplayName
		return p.DisplayName
	end
	local cached = nameCache[userId]
	if cached then
		return cached
	end
	local ok, name = pcall(function()
		return Players:GetNameFromUserIdAsync(userId)
	end)
	local n = if ok and type(name) == "string" then name else "Speler"
	nameCache[userId] = n
	return n
end

local function storeFailed(err: any)
	local msg = tostring(err)
	if
		string.find(msg, "StudioAccessToApisNotAllowed", 1, true)
		or string.find(msg, "403", 1, true)
		or string.find(msg, "must publish", 1, true)
		or string.find(msg, "Studio access", 1, true)
	then
		if persist then
			persist = false
			warn("Dribbel: DataStore not available (" .. msg .. "); best times are kept for this session only")
		end
	else
		warn("Dribbel: DataStore error:", msg)
	end
end

local function loadPB(p: Player)
	if not store or not persist then
		return
	end
	local ok, v = pcall(function()
		return (store :: OrderedDataStore):GetAsync(tostring(p.UserId))
	end)
	if not ok then
		storeFailed(v)
		return
	end
	if type(v) == "number" and v > 0 and p.Parent then
		local cur = p:GetAttribute("DribbelPB")
		local t = v / 100
		if type(cur) ~= "number" or t < cur then
			p:SetAttribute("DribbelPB", t)
		end
	end
end

local function savePB(p: Player, t: number)
	if not store or not persist then
		return
	end
	local cs = centis(t)
	local ok, err = pcall(function()
		(store :: OrderedDataStore):UpdateAsync(tostring(p.UserId), function(old: any): any
			if type(old) == "number" and old > 0 and old <= cs then
				return nil -- keep the better time
			end
			return cs
		end)
	end)
	if not ok then
		storeFailed(err)
	end
end

local function boardLabels(): (Instance?, Instance?)
	local m = courseModel()
	local b = m and m:FindFirstChild("Scorebord")
	local sg = b and b:FindFirstChild("Board")
	return sg, m
end

local function refreshBoard()
	local sg = boardLabels()
	if not sg then
		return
	end
	-- all-time top 10
	local all: { string } = {}
	if store and persist then
		local ok, res = pcall(function()
			local pages = (store :: OrderedDataStore):GetSortedAsync(true, 10, 1)
			return pages:GetCurrentPage()
		end)
		if ok and type(res) == "table" then
			for i, e in res do
				local uid = tonumber(e.key)
				if uid and type(e.value) == "number" then
					table.insert(all, string.format("%d. %s  %s", i, nameOf(uid), Course.fmt(e.value / 100)))
				end
			end
		elseif not ok then
			storeFailed(res)
		end
	end
	if #all == 0 then
		all[1] = if store and persist then "Nog geen tijden. Wees de eerste!" else "(alleen in het echte spel)"
	end
	-- today on this server
	local list = {}
	for uid, e in today do
		table.insert(list, { uid = uid, name = e.name, time = e.time })
	end
	table.sort(list, function(a, b)
		return a.time < b.time
	end)
	local day: { string } = {}
	for i, e in list do
		if i > 10 then
			break
		end
		table.insert(day, string.format("%d. %s  %s", i, e.name, Course.fmt(e.time)))
	end
	if #day == 0 then
		day[1] = "Nog niemand vandaag!"
	end
	for i = 1, 10 do
		local a = (sg :: Instance):FindFirstChild("All" .. i)
		if a and a:IsA("TextLabel") then
			a.Text = all[i] or ""
		end
		local d = (sg :: Instance):FindFirstChild("Day" .. i)
		if d and d:IsA("TextLabel") then
			d.Text = day[i] or ""
		end
	end
end

-- ── runs ──────────────────────────────────────────────────────────────────

local function lanePoint(r: Run, x: number, y: number, z: number): Vector3
	return r.frame * Vector3.new(x, y, z)
end

local function placePlayer(r: Run, x: number, z: number, hold: boolean)
	local root = rootOf(r.player)
	if not root then
		return
	end
	local char = root.Parent :: Model
	local hum = char:FindFirstChildOfClass("Humanoid")
	local h = if hum then hum.HipHeight + root.Size.Y / 2 else 3
	local pos = lanePoint(r, x, h + 0.3, z)
	pcall(function()
		r.player:RequestStreamAroundAsync(pos, 3)
	end)
	char:PivotTo(CFrame.lookAt(pos, lanePoint(r, x + 10, h + 0.3, z)))
	root.AssemblyLinearVelocity = Vector3.zero
	root.Anchored = hold
end

local function placeBall(r: Run, x: number, z: number)
	r.handle:place(CFrame.new(lanePoint(r, x, Ball.RADIUS + 0.1, z)))
	r.handle.lastKicker = nil
end

local function cleanup(r: Run)
	if r.done then
		return
	end
	r.done = true
	if runs[r.player] == r then
		runs[r.player] = nil
	end
	local root = rootOf(r.player)
	if root and root.Anchored then
		root.Anchored = false
	end
	r.handle:destroy()
	if r.player.Parent then
		BallServer.disable(r.player)
		r.player:SetAttribute("DribbelLane", nil)
		if not r.race then
			r.player:SetAttribute(ModeShared.PAUSE_EXTRAS, nil)
		end
	end
end

function Dribbel.cancel(p: Player, why: string?)
	local r = runs[p]
	if not r then
		return
	end
	send(r, "stop", { text = why or "" })
	cleanup(r)
end

export type StartOptions = {
	race: boolean,
	hold: boolean, -- stand still until Dribbel.go (race)
	offset: number?, -- sideways offset on the start (two racers in one lane)
	onFinish: ((run: Run, time: number) -> ())?,
}

local function begin(r: Run)
	local root = rootOf(r.player)
	if root then
		root.Anchored = false
	end
	r.started = true
	r.t0 = os.clock()
	r.handle:release()
	send(r, "go", { t0 = serverNow() })
end

function Dribbel.startRun(p: Player, lane: number, opts: StartOptions): Run?
	local cf = courseFrame
	if not cf or not rootOf(p) then
		return nil
	end
	if runs[p] then
		Dribbel.cancel(p)
	end
	local frame = Course.laneFrame(cf, lane)
	local folder = ballFolder :: Folder
	local actor: BallServer.Actor = {
		id = p.UserId,
		player = p,
		team = nil,
		keeper = false,
		root = function(): BasePart?
			return rootOf(p)
		end,
	}
	local z = opts.offset or 0
	local r: Run
	local handle = BallServer.create({
		parent = folder,
		cframe = CFrame.new(frame * Vector3.new(4, Ball.RADIUS + 0.1, z)),
		name = "DribbelBal",
		accent = LANE_COLORS[lane] or LANE_COLORS[1],
		personal = p,
		personalActor = actor,
		onKick = function(_a: any, _kind: string, _power: number)
			local root = rootOf(p)
			if root and r then
				r.kickX = frame:PointToObjectSpace(root.Position).X
			end
		end,
	})
	r = {
		player = p,
		lane = lane,
		race = opts.race,
		frame = frame,
		handle = handle,
		actor = actor,
		started = false,
		t0 = os.clock(),
		penalty = 0,
		nextEvent = 1,
		missed = {},
		cp = 1,
		splits = {},
		prev = nil,
		lostSince = nil,
		kickX = -999,
		finished = nil,
		done = false,
		onFinish = opts.onFinish,
		lastNag = 0,
	}
	runs[p] = r
	handle:freeze(CFrame.new(frame * Vector3.new(4, Ball.RADIUS + 0.1, z)))
	local mouthPos = frame * Vector3.new(Course.GOAL_X, 0, 0)
	BallServer.enable(p, handle, actor, {
		actions = "shoot,lob,sprint",
		goal = CFrame.lookAt(mouthPos, mouthPos - frame.XVector),
		goalW = Course.GOAL_HALF,
		play = "dribbel",
	})
	p:SetAttribute("DribbelLane", lane)
	if not opts.race then
		p:SetAttribute(ModeShared.PAUSE_EXTRAS, true)
	end
	placePlayer(r, 0, z, true)
	local names = {}
	for _, cp in Course.CHECKPOINTS do
		table.insert(names, cp.name)
	end
	send(r, "start", {
		lane = lane,
		race = opts.race,
		pb = p:GetAttribute("DribbelPB"),
		checkpoints = names,
	})
	if not opts.hold then
		task.spawn(function()
			for n = 3, 1, -1 do
				send(r, "count", { n = n })
				task.wait(1)
				if r.done then
					return
				end
			end
			begin(r)
		end)
	end
	return r
end

-- release a held run (race start)
function Dribbel.go(r: Run)
	if not r.done and not r.started then
		begin(r)
	end
end

local function lost(r: Run, why: string)
	local cp = Course.CHECKPOINTS[r.cp]
	r.lostSince = nil
	placeBall(r, cp.x + 3, 0)
	placePlayer(r, cp.x - 1.5, 0, false)
	r.prev = Vector3.new(cp.x + 3, Ball.RADIUS, 0)
	r.nextEvent = firstEventAfter(cp.x)
	send(r, "reset", { text = why, checkpoint = cp.name })
end

local function finish(r: Run, now: number)
	local t = now - r.t0 + r.penalty
	r.finished = t
	local p = r.player
	local pb = p:GetAttribute("DribbelPB")
	local newPb = type(pb) ~= "number" or t < pb
	if newPb then
		p:SetAttribute("DribbelPB", t)
		Economy.add(p, PB_COINS, "Persoonlijk record Dribbelparcours")
		task.spawn(savePB, p, t)
	end
	local d = today[p.UserId]
	if not d or t < d.time then
		today[p.UserId] = { name = p.DisplayName, time = t }
	end
	boardDirty = true
	send(r, "finish", { time = t, penalty = r.penalty, newPb = newPb, pb = if newPb then t else pb })
	r.handle:deflect(Vector3.zero)
	if r.onFinish then
		task.spawn(r.onFinish :: any, r, t)
	end
	task.delay(2.5, function()
		if runs[p] == r then
			cleanup(r)
		end
	end)
end

local function stepRun(r: Run, now: number)
	if r.done or r.finished then
		return
	end
	local part = r.handle.part
	if not part.Parent then
		cleanup(r)
		return
	end
	if not r.started then
		return
	end
	local lp = r.frame:PointToObjectSpace(part.Position)
	local prev = r.prev or lp
	r.prev = lp
	-- cones, gates and checkpoints, in order along the lane
	while r.nextEvent <= #events and events[r.nextEvent].x <= lp.X do
		local i = r.nextEvent
		local e = events[i]
		r.nextEvent += 1
		local zc = lp.Z
		if prev.X < e.x and lp.X > prev.X then
			zc = prev.Z + (lp.Z - prev.Z) * (e.x - prev.X) / (lp.X - prev.X)
		end
		if e.kind == "cp" then
			if e.cp > r.cp then
				r.cp = e.cp
				local split = now - r.t0 + r.penalty
				r.splits[e.cp] = split
				send(r, "split", { i = e.cp, name = Course.CHECKPOINTS[e.cp].name, t = split })
			end
		elseif not r.missed[i] then
			local ok
			if e.kind == "cone" then
				ok = (zc - e.z) * e.side > 0
			else
				ok = math.abs(zc - e.z) < e.half
			end
			if not ok then
				r.missed[i] = true
				r.penalty += Course.PENALTY
				send(r, "miss", {
					text = if e.kind == "cone" then "Pion gemist!" else "Poortje gemist!",
					penalty = r.penalty,
				})
			end
		end
	end
	-- the finish: shot into the goal from behind the line
	local H = Course.LANE_HALF
	if
		lp.X > Course.GOAL_X + Ball.RADIUS * 0.6
		and lp.X < Course.GOAL_X + Course.GOAL_D
		and math.abs(lp.Z) < Course.GOAL_HALF
		and lp.Y < Course.GOAL_H
	then
		if r.handle.holder == nil and r.kickX <= Course.SHOOT_LINE + 1 then
			finish(r, now)
			return
		elseif now - r.lastNag > 3 then
			r.lastNag = now
			send(
				r,
				"miss",
				{ text = "Schiet de bal van achter de schietlijn in het doel!", penalty = r.penalty, nag = true }
			)
		end
	end
	-- lost the ball?
	local why: string? = nil
	local P = Course.PLANK
	local Z = Course.ZIG
	if lp.X > Z[1].X + 1 and lp.X < Z[#Z].X - 1 and Course.zigDistance(lp.X, lp.Z) > Course.ZIG_HALF + 1.6 then
		why = "Uit de zigzag!"
	elseif lp.X > P.from + 1 and lp.X < P.to - 1 and lp.Y < P.top + Ball.RADIUS - 0.9 then
		why = "Plons! De bal viel in het ijs."
	elseif lp.X > Course.HURDLES[1] - 2 and lp.X < Course.HURDLES[#Course.HURDLES] + 2 and math.abs(lp.Z) > H + 0.5 then
		why = "Niet om de horden heen, eroverheen!"
	elseif math.abs(lp.Z) > H + 5 or lp.X < -12 or lp.X > Course.GOAL_X + Course.GOAL_D + 9 or lp.Y < -10 then
		why = "De bal is weg!"
	end
	if not why then
		local root = rootOf(r.player)
		local far = root == nil or Ball.flat(root.Position - part.Position).Magnitude > LOST_DIST
		if far then
			r.lostSince = r.lostSince or now
			if now - (r.lostSince :: number) > LOST_TIME then
				why = "Bal kwijt!"
			end
		else
			r.lostSince = nil
		end
	end
	if why then
		lost(r, why)
		return
	end
	-- practice: time limit, and walking away ends it
	if not r.race then
		if now - r.t0 > PRACTICE_MAX then
			Dribbel.cancel(r.player, "De tijd is om. Probeer het nog eens!")
			return
		end
		local root = rootOf(r.player)
		if root then
			local rl = r.frame:PointToObjectSpace(root.Position)
			if rl.X < -40 or rl.X > Course.GOAL_X + 40 or math.abs(rl.Z) > 50 then
				Dribbel.cancel(r.player, "Je bent van het parcours af gelopen.")
			end
		end
	end
end

-- ── practice pads ─────────────────────────────────────────────────────────

local function laneBusy(lane: number, except: Player): boolean
	for p, r in runs do
		if p ~= except and r.lane == lane and not r.done then
			return true
		end
	end
	return false
end

local function onPad(p: Player, lane: number)
	if raceLock then
		tell(p, "Er is nu een Dribbelparcours-race bezig. Even wachten!")
		return
	end
	if p:GetAttribute(ModeShared.PAUSE_EXTRAS) and not runs[p] then
		tell(p, "Je doet al mee aan een spel.")
		return
	end
	if laneBusy(lane, p) then
		tell(p, "Deze baan is bezet. Kies een andere baan!")
		return
	end
	local char = p.Character
	local hum = char and char:FindFirstChildOfClass("Humanoid")
	if hum and hum.SeatPart then
		local weld = hum.SeatPart:FindFirstChild("SeatWeld")
		if weld then
			weld:Destroy()
		end
		hum.Sit = false
	end
	if p:GetAttribute("ObbyActive") then
		pcall(Obby.leave, p, true)
	end
	Dribbel.startRun(p, lane, { race = false, hold = false })
end

-- ── race API (src/server/Modes/Dribbelparcours.luau) ──────────────────────

-- lock the course, stop practice runs and line everyone up (held until Dribbel.raceGo)
function Dribbel.raceBegin(players: { Player }, onFinish: (run: Run, time: number) -> ()): { [Player]: Run }
	raceLock = true
	for p, r in runs do
		if not r.race then
			Dribbel.cancel(p, "Er begint een Dribbelparcours-race, dus het oefenen stopt even.")
		end
	end
	local out = {}
	for i, p in players do
		local lane = (i - 1) % Course.LANES + 1
		local row = (i - 1) // Course.LANES
		local offset = if row == 0 then 0 elseif row % 2 == 1 then -3.5 else 3.5
		local r = Dribbel.startRun(p, lane, { race = true, hold = true, offset = offset, onFinish = onFinish })
		if r then
			out[p] = r
		end
	end
	return out
end

function Dribbel.raceGo()
	for _, r in runs do
		if r.race then
			Dribbel.go(r)
		end
	end
end

function Dribbel.raceEnd()
	for p, r in runs do
		if r.race then
			Dribbel.cancel(p, "")
		end
	end
	raceLock = false
end

function Dribbel.runOf(p: Player): Run?
	return runs[p]
end

-- ── start ─────────────────────────────────────────────────────────────────

function Dribbel.Start()
	eventRemote = Remotes.event("DribbelEvent")
	modeEvent = Remotes.event("ModeEvent")
	local request = Remotes.event("DribbelRequest")
	BallServer.Start()
	buildEvents()
	local m = courseModel()
	local cf = m and m:GetAttribute("Frame")
	if not (m and typeof(cf) == "CFrame") then
		warn("Dribbel: no Dribbelparcours in the map (rebuild the map)")
		return
	end
	courseFrame = cf
	local f = Instance.new("Folder")
	f.Name = "DribbelBallen"
	f.Parent = workspace
	ballFolder = f
	local ok, res = pcall(function()
		return DataStoreService:GetOrderedDataStore(STORE_NAME)
	end)
	if ok then
		store = res
	else
		storeFailed(res)
	end
	for _, laneFolder in m:GetChildren() do
		local lane = laneFolder:GetAttribute("Lane")
		local pad = laneFolder:FindFirstChild("StartPad")
		local prompt = pad and pad:FindFirstChild("Oefenen")
		if type(lane) == "number" and prompt and prompt:IsA("ProximityPrompt") then
			prompt.Triggered:Connect(function(p: Player)
				onPad(p, lane)
			end)
		end
	end
	request.OnServerEvent:Connect(function(p: Player, action: any)
		local r = runs[p]
		if action == "stop" and r and not r.race then
			Dribbel.cancel(p, "Gestopt met oefenen.")
		end
	end)
	-- a respawn during a run: back to the last checkpoint
	local function hook(p: Player)
		task.spawn(loadPB, p)
		p.CharacterAdded:Connect(function()
			local r = runs[p]
			if r then
				task.wait(0.3)
				if runs[p] == r and r.started then
					lost(r, "Opnieuw vanaf je checkpoint!")
				end
			end
		end)
	end
	Players.PlayerAdded:Connect(hook)
	for _, p in Players:GetPlayers() do
		hook(p)
	end
	Players.PlayerRemoving:Connect(function(p)
		local r = runs[p]
		if r then
			cleanup(r)
		end
	end)
	RunService.Heartbeat:Connect(function()
		local now = os.clock()
		for _, r in table.clone(runs) do
			local okStep, err = pcall(stepRun, r, now)
			if not okStep then
				warn("Dribbel: run step failed:", err)
			end
		end
		if (boardDirty and now - lastBoard > 6) or now - lastBoard > 90 then
			boardDirty = false
			lastBoard = now
			task.spawn(refreshBoard)
		end
	end)
end

return Dribbel
