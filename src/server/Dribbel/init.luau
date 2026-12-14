--!strict
-- Dribbelparcours runtime (layout: ReplicatedStorage.Shared.DribbelCourse, scenery: src/build/Dribbelparcours.luau).
--
--   * Free practice, any time: the ProximityPrompt "Oefenen" on a lane's start pad gives you your own ball and a
--     3-2-1 start. Not while you are in a game mode, and not while a Dribbelparcours race is on.
--   * Race (src/server/Modes/Dribbelparcours.luau): Dribbel.raceBegin / raceGo / raceEnd; everyone starts together.
--   * Rules per run (server, every frame): a cone passed on the wrong side or a missed gate = +2 s; checkpoints
--     record split times (only once you AND the ball are past them, so a runaway ball does not skip a section);
--     losing the ball (too far from you, out of the lane, out of the zig-zag, in the ice or past it without
--     using the plank, lying still out of reach) puts it back on your last checkpoint (and you with it); the
--     clock stops when you SHOOT (or chip) the ball into the goal from behind the shooting line.
--   * A practice run stops by itself when you take part in another game mode.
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
local STUCK_TIME = 10 -- a loose ball lying still this long, with you not next to it, goes back to the checkpoint
local STUCK_NEAR = 8
local CP_NEAR = 6 -- you have to be at most this far before a checkpoint line for it to count
local SHOT_AGE = 6 -- seconds a shot may take to reach the goal
local START_SPLASH = 1.5 -- seconds the "Baan N" splash shows before the 3-2-1 of a practice run
local PB_COINS = 5
local LANE_COLORS = {
	Color3.fromRGB(200, 16, 46),
	Color3.fromRGB(60, 120, 220),
	Color3.fromRGB(46, 160, 80),
	Color3.fromRGB(245, 150, 30),
}

type Event = { kind: string, x: number, z: number, side: number, half: number }

export type Run = {
	player: Player,
	lane: number,
	race: boolean,
	frame: CFrame,
	handle: BallServer.Handle,
	actor: BallServer.Actor,
	startZ: number,
	started: boolean,
	anchored: boolean,
	t0: number,
	penalty: number,
	nextEvent: number,
	missed: { [number]: boolean },
	cp: number,
	splits: { number },
	prev: Vector3?,
	lostSince: number?,
	stillAt: Vector3?,
	stillSince: number,
	onPlank: boolean,
	kickX: number,
	kickKind: string,
	kickAt: number,
	goalSet: boolean,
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
local todayKey = os.date("!%Y-%m-%d")
local boardDirty = true
local boardBusy = false
local lastBoard = 0
local modeState: Instance? = nil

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

-- is the player in a running game mode (ModeManager: ModeJoined + state "Bezig")?
local function inMode(p: Player): boolean
	if not p:GetAttribute("ModeJoined") then
		return false
	end
	modeState = modeState or ReplicatedStorage:FindFirstChild(ModeShared.STATE_FOLDER)
	return modeState ~= nil and (modeState :: Instance):GetAttribute("State") == ModeShared.STATE.Running
end

local function alive(p: Player): BasePart?
	local root = rootOf(p)
	local hum = root and (root.Parent :: Model):FindFirstChildOfClass("Humanoid")
	return if root and hum and hum.Health > 0 then root else nil
end

local function courseModel(): Model?
	local map = workspace:FindFirstChild("ClubMap")
	local m = map and map:FindFirstChild(Course.MODEL)
	return if m and m:IsA("Model") then m else nil
end

function Dribbel.available(): boolean
	return courseFrame ~= nil
end

-- ── events along a lane (cones and gates; checkpoints are handled apart) ──────

local CP_PLANK = 5 -- index of the "Plank" checkpoint (the one after the ice)
local CP_LAST = #Course.CHECKPOINTS -- "Horden": from here on the shot gets a little aim help

local function buildEvents()
	events = {}
	for _, c in Course.CONES do
		table.insert(events, { kind = "cone", x = c.x, z = c.z, side = c.side, half = 0 })
	end
	for _, g in Course.GATES do
		table.insert(events, { kind = "gate", x = g.x, z = g.z, side = 0, half = g.half })
	end
	for i, cp in Course.CHECKPOINTS do
		if cp.name == "Plank" then
			CP_PLANK = i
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

local function rollToday()
	local key = os.date("!%Y-%m-%d")
	if key ~= todayKey then
		todayKey = key
		table.clear(today)
	end
end

local function fillBoard(sg: Instance)
	rollToday()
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
		local a = sg:FindFirstChild("All" .. i)
		if a and a:IsA("TextLabel") then
			a.Text = all[i] or ""
		end
		local d = sg:FindFirstChild("Day" .. i)
		if d and d:IsA("TextLabel") then
			d.Text = day[i] or ""
		end
	end
end

local function refreshBoard()
	local sg = boardLabels()
	if not sg or boardBusy then
		return
	end
	boardBusy = true
	local ok, err = pcall(fillBoard, sg)
	boardBusy = false
	if not ok then
		warn("Dribbel: board update failed:", err)
	end
end

-- ── runs ──────────────────────────────────────────────────────────────────

local function lanePoint(r: Run, x: number, y: number, z: number): Vector3
	return r.frame * Vector3.new(x, y, z)
end

-- never yields (it runs inside the Heartbeat step)
local function placePlayer(r: Run, x: number, z: number, hold: boolean)
	local root = rootOf(r.player)
	if not root or r.done then
		return
	end
	local char = root.Parent :: Model
	local hum = char:FindFirstChildOfClass("Humanoid")
	local h = if hum then hum.HipHeight + root.Size.Y / 2 else 3
	local pos = lanePoint(r, x, h + 0.3, z)
	local p = r.player
	task.spawn(function()
		pcall(function()
			p:RequestStreamAroundAsync(pos, 3)
		end)
	end)
	char:PivotTo(CFrame.lookAt(pos, lanePoint(r, x + 10, h + 0.3, z)))
	root.AssemblyLinearVelocity = Vector3.zero
	root.Anchored = hold
	r.anchored = hold
end

-- put the ball down on the lane, loose (Ball's place() lets the server simulate it for a moment, so the
-- player's computer does not pull it back to where it was)
local function placeBall(r: Run, x: number, z: number)
	local h = r.handle
	h:setHolder(nil)
	h.lastKicker = nil
	h:place(CFrame.new(lanePoint(r, x, Ball.RADIUS + 0.1, z)))
end

local function cleanup(r: Run)
	if r.done then
		return
	end
	r.done = true
	if runs[r.player] == r then
		runs[r.player] = nil
	end
	local p = r.player
	local root = rootOf(p)
	if r.anchored and root and root.Anchored then
		root.Anchored = false
	end
	r.anchored = false
	-- only our own ball binding: by now the player may already be playing another mode's ball
	if BallServer.actorOf(p) == r.actor then
		BallServer.disable(p)
	end
	r.handle:destroy()
	if p.Parent then
		p:SetAttribute("DribbelLane", nil)
		-- practice set the pause flag itself; a running mode owns it from the moment it starts
		if not r.race and not inMode(p) then
			p:SetAttribute(ModeShared.PAUSE_EXTRAS, nil)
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
	if root and r.anchored then
		root.Anchored = false
	end
	r.anchored = false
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
		onKick = function(_a: any, kind: string, _power: number)
			if r and not r.done then
				local root = rootOf(p)
				local bx = frame:PointToObjectSpace(r.handle.part.Position).X
				local rx = if root then frame:PointToObjectSpace(root.Position).X else bx
				r.kickX = math.max(bx, rx)
				r.kickKind = kind
				r.kickAt = os.clock()
			end
		end,
		onPossess = function(a: any, _prev: any)
			-- picked up again: an earlier shot no longer counts for the finish
			if a and r then
				r.kickX = math.huge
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
		startZ = z,
		started = false,
		anchored = false,
		t0 = os.clock(),
		penalty = 0,
		nextEvent = 1,
		missed = {},
		cp = 1,
		splits = {},
		prev = nil,
		lostSince = nil,
		stillAt = nil,
		stillSince = 0,
		onPlank = false,
		kickX = math.huge,
		kickKind = "",
		kickAt = 0,
		goalSet = false,
		finished = nil,
		done = false,
		onFinish = opts.onFinish,
		lastNag = 0,
	}
	runs[p] = r
	handle:freeze(CFrame.new(frame * Vector3.new(4, Ball.RADIUS + 0.1, z)))
	-- no goal yet: the shot's aim help only switches on after the last checkpoint (setGoal), so a shot in the
	-- zig-zag or over the hurdles is not bent towards the finish
	BallServer.enable(p, handle, actor, {
		actions = "shoot,lob,sprint",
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
			task.wait(START_SPLASH)
			if r.done then
				return
			end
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

-- the race countdown on the HUD (src/server/Modes/Dribbelparcours.luau)
function Dribbel.raceCount(n: number)
	for _, r in runs do
		if r.race and not r.started then
			send(r, "count", { n = n })
		end
	end
end

-- the shot's aim help towards the finish goal (from the last checkpoint on)
local function setGoal(r: Run)
	if r.goalSet or BallServer.actorOf(r.player) ~= r.actor then
		return
	end
	r.goalSet = true
	local mouthPos = r.frame * Vector3.new(Course.GOAL_X, 0, 0)
	r.player:SetAttribute(Ball.P_GOAL, CFrame.lookAt(mouthPos, mouthPos - r.frame.XVector))
	r.player:SetAttribute(Ball.P_GOAL_W, Course.GOAL_HALF)
end

local function lost(r: Run, why: string)
	local cp = Course.CHECKPOINTS[r.cp]
	-- all run state first, then move things
	r.lostSince = nil
	r.stillAt = nil
	r.onPlank = r.cp >= CP_PLANK
	r.kickX = math.huge
	r.prev = Vector3.new(cp.x + 3, Ball.RADIUS, 0)
	r.nextEvent = firstEventAfter(cp.x)
	-- you redo this section, so cones and gates you missed in it (maybe by the runaway ball) are forgiven
	for i = r.nextEvent, #events do
		if r.missed[i] then
			r.missed[i] = nil
			r.penalty -= Course.PENALTY
		end
	end
	placeBall(r, cp.x + 3, 0)
	placePlayer(r, cp.x - 1.5, 0, false)
	send(r, "reset", { text = why, checkpoint = cp.name, penalty = r.penalty })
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
	rollToday()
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
	local h = r.handle
	local part = h.part
	if h.destroyed or not part.Parent then
		cleanup(r)
		return
	end
	local p = r.player
	-- practice stops as soon as the player takes part in another game mode
	if not r.race and inMode(p) then
		Dribbel.cancel(p, "Je doet mee aan een ander spel, dus het oefenen stopt.")
		return
	end
	if not r.started then
		return
	end
	local lp = r.frame:PointToObjectSpace(part.Position)
	local prev = r.prev or lp
	r.prev = lp
	local root = alive(p)
	local rl = if root then r.frame:PointToObjectSpace(root.Position) else nil
	local P = Course.PLANK
	local H = Course.LANE_HALF

	-- cones and gates, in order along the lane, judged where the ball crosses their line
	while r.nextEvent <= #events and events[r.nextEvent].x <= lp.X do
		local i = r.nextEvent
		local e = events[i]
		r.nextEvent += 1
		local zc = lp.Z
		if prev.X < e.x and lp.X > prev.X then
			zc = prev.Z + (lp.Z - prev.Z) * (e.x - prev.X) / (lp.X - prev.X)
		end
		if not r.missed[i] then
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

	-- the ball rolled over the plank (needed before the "Plank" checkpoint counts)
	if lp.X > P.from and lp.X < P.to and math.abs(lp.Z) < P.half + 0.5 and lp.Y > P.top + Ball.RADIUS - 0.6 then
		r.onPlank = true
	end

	-- checkpoints: the ball AND you past the line (a runaway ball or a long shot does not skip a section)
	local nextCp = Course.CHECKPOINTS[r.cp + 1]
	while nextCp and lp.X > nextCp.x and rl and rl.X > nextCp.x - CP_NEAR do
		if r.cp + 1 == CP_PLANK and not r.onPlank then
			break
		end
		r.cp += 1
		local split = now - r.t0 + r.penalty
		r.splits[r.cp] = split
		send(r, "split", { i = r.cp, name = nextCp.name, t = split })
		nextCp = Course.CHECKPOINTS[r.cp + 1]
	end
	if r.cp >= CP_LAST then
		setGoal(r)
	end

	-- the finish: a real shot (or chip) from behind the shooting line that goes into the goal
	if
		lp.X > Course.GOAL_X + Ball.RADIUS * 0.6
		and lp.X < Course.GOAL_X + Course.GOAL_D
		and math.abs(lp.Z) < Course.GOAL_HALF
		and lp.Y < Course.GOAL_H
	then
		local shot = h.holder == nil
			and h.lastKicker == r.actor
			and (r.kickKind == "shoot" or r.kickKind == "lob")
			and r.kickX <= Course.SHOOT_LINE + 1
			and now - r.kickAt < SHOT_AGE
		if shot then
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
	local Z = Course.ZIG
	local az = math.abs(lp.Z)
	if lp.X > Z[1].X + 1 and lp.X < Z[#Z].X - 1 and Course.zigDistance(lp.X, lp.Z) > Course.ZIG_HALF + 1.6 then
		why = "Uit de zigzag!"
	elseif
		lp.X > P.rampIn + 0.5
		and lp.X < P.rampOut - 0.5
		and az > P.half + 0.3
		and az < Course.ICE_HALF + 0.5
		and lp.Y < Ball.RADIUS + 0.8
	then
		why = "Plons! De bal viel in het ijs."
	elseif r.cp < CP_PLANK and not r.onPlank and lp.X > P.rampOut + 1 then
		why = "Over de plank dribbelen, niet om het ijs heen!"
	elseif lp.X > Course.HURDLES[1] - 2 and lp.X < Course.HURDLES[#Course.HURDLES] + 2 and az > H + 0.5 then
		why = "Niet om de horden heen, eroverheen!"
	elseif az > H + 5 or lp.X < -12 or lp.X > Course.GOAL_X + Course.GOAL_D + 9 or lp.Y < -10 then
		why = "De bal is weg!"
	end
	if not why then
		if root then
			-- too far from your ball for a while (not while you are respawning: CharacterAdded resets you)
			local dist = Ball.flat(root.Position - part.Position).Magnitude
			if dist > LOST_DIST then
				r.lostSince = r.lostSince or now
				if now - (r.lostSince :: number) > LOST_TIME then
					why = "Bal kwijt!"
				end
			else
				r.lostSince = nil
			end
			-- a loose ball that lies still out of your reach for a long time (stuck somewhere)
			if not why and h.holder == nil and not h.paused and dist > STUCK_NEAR then
				local at = r.stillAt
				if at and (part.Position - at).Magnitude < 0.5 then
					if now - r.stillSince > STUCK_TIME then
						why = "Je bal lag stil. Hier is hij weer!"
					end
				else
					r.stillAt = part.Position
					r.stillSince = now
				end
			else
				r.stillAt = nil
			end
		else
			r.lostSince = nil
			r.stillAt = nil
		end
	end
	if why then
		lost(r, why)
		return
	end

	-- practice: time limit, and walking away ends it
	if not r.race then
		if now - r.t0 > PRACTICE_MAX then
			Dribbel.cancel(p, "De tijd is om. Probeer het nog eens!")
			return
		end
		if rl and (rl.X < -40 or rl.X > Course.GOAL_X + 40 or math.abs(rl.Z) > 50) then
			Dribbel.cancel(p, "Je bent van het parcours af gelopen.")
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
	if (p:GetAttribute(ModeShared.PAUSE_EXTRAS) and not runs[p]) or inMode(p) then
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
	for p, r in table.clone(runs) do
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
	for p, r in table.clone(runs) do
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
	-- a respawn during a run: back to the last checkpoint (or back on the start, still waiting for GO)
	local function hook(p: Player)
		task.spawn(loadPB, p)
		p.CharacterAdded:Connect(function()
			local r = runs[p]
			if not r then
				return
			end
			task.wait(0.3)
			if runs[p] ~= r or r.done or r.finished then
				return
			end
			if r.started then
				lost(r, "Opnieuw vanaf je checkpoint!")
			else
				placePlayer(r, 0, r.startZ, true)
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
