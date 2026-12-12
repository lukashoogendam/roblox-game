--!strict
-- Game mode "Wedstrijd op veld 1": a real little football match between friends, SVC (red/white) against
-- Kerst-FC (green), on a youth-size field marked out in the middle of pitch 1 (30 x 18 m for 1 v 1 up to
-- 46 x 28 m for 4-5 a side) with two temporary goals (src/server/Voetbal/Arena.luau).
--
--   * Real players only (2-10): two friends play 1 v 1, more play 2 v 2, 3 v 3 ... Teams are balanced
--     automatically during sign-up; the host can swap a player or shuffle the teams (onSignupRequest). Each goal
--     has a bot keeper: a snowman for SVC, Santa for Kerst-FC (src/server/Voetbal/Keepers.luau), fair and
--     beatable. A player who leaves is not replaced; with fewer than 2 players left the match ends.
--   * The ball is the shared physics ball (src/server/Ball, src/client/Ball): dribble with small touches, hold
--     SCHIET for power, PASS to a team-mate, LOB / chip, SPRINT with stamina and TACKEL to win the ball.
--   * 5 minutes of play (the clock stops for goals); tied after that: golden goal for GOLDEN_SECONDS, then a draw.
--   * Goal: "GOAAAL!", confetti over the goal, crowd cheer, camera shake and the scorer's name, then kick-off for
--     the other team. Out: throw-in, corner or goal kick, placed automatically (Logic.restart).
--   * Coins: GOAL_COINS per goal (not for own goals), plus PLAY_REWARD for everyone and a win / draw bonus.
--   * Participants: ModePauseExtras, team tint (Highlight + shirt tint, restored after), reindeer pet put away.
--
-- Replicated state:
--   ModeState attributes  VoetbalFase ("aftrap" | "spel" | "goal" | "uit" | "einde" | "")  VoetbalSVC  VoetbalKerst
--                         VoetbalKlok (seconds left)  VoetbalGouden (golden goal on)  VoetbalBalId (holder's id,
--                         negative for a keeper, 0 = loose)  VoetbalTeams (sign-up preview, JSON
--                         [[{ id, name }], [{ id, name }]])
--   Player attribute      VoetbalTeam (1 = SVC, 2 = Kerst-FC), plus the Bal* attributes of the shared ball
-- Remotes (ReplicatedStorage.ModeRemotes):
--   VoetbalEvent  server -> client: ("start", { team, frame, halfL, halfW, attack, defend }) | ("countdown", { n, text })
--                                   | ("goal", { team, scorer, own, score, pos }) | ("out", { text })
--                                   | ("end", { text }) | ("done", {})
--   ModeRequest   ("signup", { op = "swap", id = userId } | { op = "shuffle" })   host only, during sign-up

local HttpService = game:GetService("HttpService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local Ball = require(ReplicatedStorage.Shared.Ball)
local ModeShared = require(ReplicatedStorage.Shared.ModeShared)
local BallServer = require(script.Parent.Parent.Ball)
local Obby = require(script.Parent.Parent.Obby)
local Remotes = require(script.Parent.Parent.Remotes)
local Rendier = require(script.Parent.Parent.Rendier)
local Upgrades = require(script.Parent.Parent.Upgrades)
local Arena = require(script.Parent.Parent.Voetbal.Arena)
local Keepers = require(script.Parent.Parent.Voetbal.Keepers)
local Logic = require(script.Parent.Parent.Voetbal.Logic)

-- timings (a table so a quick test can shorten them)
local T = {
	MATCH_SECONDS = 300,
	GOLDEN_SECONDS = 90,
	CELEBRATE = 4.5,
	OUT_PAUSE = 1.2,
}

local BALL_R = Ball.RADIUS
local RESTRICT_SECONDS = 3 -- at a kick-off / restart only the taking team may touch the ball this long
local INSET = 2.5
local ACTIONS = "shoot,pass,lob,sprint,tackle"

local TEAM_COLOR = { Color3.fromRGB(200, 16, 46), Color3.fromRGB(46, 160, 80) }

local eventRemote = Remotes.event("VoetbalEvent")

type Actor = {
	id: number,
	player: Player?,
	team: number?,
	keeper: boolean?,
	root: () -> BasePart?,
	name: string,
	slot: number,
	goals: number,
}

type Kit = { highlight: Highlight?, shirt: Shirt?, shirtColor: Color3? }

local Mode = {}
Mode.id = "voetbal"
Mode.name = "Wedstrijd op veld 1"
Mode.description = "Speel samen met je vrienden: SVC tegen Kerst-FC! Wie scoort het meest?"
Mode.icon = "⚽"
Mode.minPlayers = 2
Mode.maxPlayers = 10
Mode.maxDuration = T.MATCH_SECONDS + T.GOLDEN_SECONDS + 240
Mode.order = 15
Mode._logic = Logic
Mode._timing = T
Mode._minActors = 2 -- a quick solo test sets this to 1

-- the running match, for onPlayerLeft and quick tests
local run: any = nil
Mode._run = function(): any
	return run
end

local function stateFolder(): Instance?
	return ReplicatedStorage:FindFirstChild(ModeShared.STATE_FOLDER)
end

local function setAttr(name: string, value: any)
	local f = stateFolder()
	if f then
		f:SetAttribute(name, value)
	end
end

local function rootOfPlayer(p: Player): BasePart?
	local char = p.Character
	local hrp = char and char:FindFirstChild("HumanoidRootPart")
	return if hrp and hrp:IsA("BasePart") then hrp else nil
end

local function unseat(p: Player)
	local char = p.Character
	local hum = char and char:FindFirstChildOfClass("Humanoid")
	local seat = hum and hum.SeatPart
	if hum and seat then
		local weld = seat:FindFirstChild("SeatWeld")
		if weld then
			weld:Destroy()
		end
		hum.Sit = false
	end
end

local function fireAll(kind: string, data: { [string]: any })
	eventRemote:FireAllClients(kind, data)
end

-- ── sign-up: team preview, host swaps ─────────────────────────────────────

local picked: { [Player]: number } = {}
local hostTouched = false

local function publishTeams(joined: { Player })
	if #joined == 0 then
		setAttr("VoetbalTeams", nil)
		return
	end
	local teams: { { { id: number, name: string } } } = { {}, {} }
	for _, p in joined do
		local t = picked[p]
		if t then
			table.insert(teams[t], { id = p.UserId, name = p.DisplayName })
		end
	end
	setAttr("VoetbalTeams", HttpService:JSONEncode(teams))
end

local function count(joined: { Player }): (number, number)
	local a, b = 0, 0
	for _, p in joined do
		if picked[p] == 1 then
			a += 1
		elseif picked[p] == 2 then
			b += 1
		end
	end
	return a, b
end

function Mode.onSignup(joined: { Player })
	if #joined == 0 then
		picked = {}
		hostTouched = false
		publishTeams(joined)
		return
	end
	for p in picked do
		if not table.find(joined, p) then
			picked[p] = nil
		end
	end
	picked = Logic.assign(joined, picked)
	-- somebody left: keep it level unless the host set the teams up on purpose
	local a, b = count(joined)
	if not hostTouched and math.abs(a - b) > 1 then
		local big = if a > b then 1 else 2
		for i = #joined, 1, -1 do
			if picked[joined[i]] == big then
				picked[joined[i]] = Logic.other(big)
				break
			end
		end
	end
	publishTeams(joined)
end

function Mode.onSignupRequest(_p: Player, arg: any, isHost: boolean, joined: { Player })
	if not isHost or type(arg) ~= "table" then
		return
	end
	if arg.op == "swap" and type(arg.id) == "number" then
		for _, x in joined do
			if x.UserId == arg.id and picked[x] then
				picked[x] = Logic.other(picked[x])
				hostTouched = true
			end
		end
	elseif arg.op == "shuffle" then
		local list = table.clone(joined)
		for i = #list, 2, -1 do
			local j = math.random(1, i)
			list[i], list[j] = list[j], list[i]
		end
		picked = {}
		local a, b = Logic.balance(list)
		for _, x in a do
			picked[x] = 1
		end
		for _, x in b do
			picked[x] = 2
		end
		hostTouched = false
	end
	publishTeams(joined)
end

-- ── the match ─────────────────────────────────────────────────────────────

function Mode.start(ctx: any)
	local map = workspace:FindFirstChild("ClubMap")
	local pitches = map and map:FindFirstChild("Pitches")
	local surface: BasePart? = nil
	if pitches then
		for _, m in pitches:GetChildren() do
			local s = m:FindFirstChild("Surface")
			if m:GetAttribute("Main") and s and s:IsA("BasePart") then
				surface = s
			end
		end
	end
	if not surface then
		ctx.endMode("Veld 1 is niet gevonden, sorry!")
		return
	end
	BallServer.Start()

	-- ── teams (from the sign-up preview) ──
	local humans = table.clone(ctx.participants)
	local teamOf = Logic.assign(humans, picked)
	picked = {}
	hostTouched = false
	setAttr("VoetbalTeams", nil)
	local lists: { { Player } } = { {}, {} }
	for _, p in humans do
		table.insert(lists[teamOf[p]], p)
	end
	local perTeam = Logic.teamSize(#lists[1], #lists[2])
	local halfL, halfW = Logic.fieldSize(perTeam)
	local arena = Arena.build(surface, halfL, halfW)
	ctx.janitor:add(arena.folder)
	local frame: CFrame = arena.frame
	local ballY = BALL_R + 0.05

	local function toLocal(pos: Vector3): Vector3
		return frame:PointToObjectSpace(pos)
	end
	local function toWorld(x: number, y: number, z: number): Vector3
		return frame * Vector3.new(x, y, z)
	end
	local function ownSide(team: number): number
		return if team == 1 then -1 else 1
	end

	local actors: { Actor } = {}
	local kits: { [Player]: Kit } = {}
	local anchored: { [BasePart]: boolean } = {}

	local m = {
		ctx = ctx,
		actors = actors,
		score = { 0, 0 },
		phase = "aftrap",
		restrictTeam = nil :: number?,
		restrictUntil = 0,
		clock = T.MATCH_SECONDS,
		golden = false,
		perTeam = perTeam,
		halfL = halfL,
		halfW = halfW,
		frame = frame,
		goals = arena.goals,
		keepers = {} :: { [number]: Keepers.Keeper },
		busy = false,
		handle = nil :: BallServer.Handle?,
	}
	run = m

	local function playersOnly(kind: string, data: { [string]: any })
		for _, a in actors do
			if a.player and a.player.Parent then
				eventRemote:FireClient(a.player, kind, data)
			end
		end
	end

	local function actorOf(p: Player): Actor?
		for _, a in actors do
			if a.player == p then
				return a
			end
		end
		return nil
	end

	-- ── the ball ──
	local function canTake(a: any, now: number): boolean
		if m.phase ~= "spel" or m.busy then
			return false
		end
		if m.restrictTeam and m.restrictTeam ~= a.team and now < m.restrictUntil then
			return false
		end
		return true
	end
	local h = BallServer.create({
		parent = arena.folder,
		cframe = CFrame.new(toWorld(0, ballY, 0)),
		name = "Voetbal",
		actors = function(): { any }
			return actors
		end,
		canTake = canTake,
		onPossess = function(a: any)
			setAttr("VoetbalBalId", if a then a.id else 0)
			if a and m.restrictTeam == a.team then
				m.restrictTeam = nil
			end
		end,
	})
	m.handle = h
	ctx.janitor:add(function()
		h:destroy()
	end)
	local ball = h.part

	-- ── kits ──
	local function dress(p: Player, team: number)
		local char = p.Character
		if not char then
			return
		end
		local old = kits[p]
		if old and old.highlight and old.highlight.Parent == char then
			return
		end
		local kit: Kit = {}
		kits[p] = kit
		local hl = Instance.new("Highlight")
		hl.Name = "VoetbalKit"
		hl.FillColor = TEAM_COLOR[team]
		hl.FillTransparency = 0.62
		hl.OutlineColor = Color3.new(1, 1, 1)
		hl.OutlineTransparency = 0.15
		hl.DepthMode = Enum.HighlightDepthMode.Occluded
		hl.Parent = char
		kit.highlight = hl
		local shirt = char:FindFirstChildOfClass("Shirt")
		if shirt then
			kit.shirt = shirt
			kit.shirtColor = shirt.Color3
			shirt.Color3 = TEAM_COLOR[team]
		end
	end

	local function undress(p: Player)
		local kit = kits[p]
		kits[p] = nil
		if not kit then
			return
		end
		if kit.highlight then
			kit.highlight:Destroy()
		end
		if kit.shirt and kit.shirt.Parent and kit.shirtColor then
			kit.shirt.Color3 = kit.shirtColor
		end
	end

	local function restorePlayer(p: Player)
		undress(p)
		BallServer.disable(p)
		p:SetAttribute("VoetbalTeam", nil)
		p:SetAttribute(ModeShared.PAUSE_EXTRAS, nil)
		local hrp = rootOfPlayer(p)
		if hrp and anchored[hrp] then
			anchored[hrp] = nil
			hrp.Anchored = false
		end
		if p.Parent then
			pcall(Rendier.set, p, Upgrades.level(p, "rendier"))
		end
	end

	ctx.janitor:add(function()
		if run == m then
			run = nil
		end
		for hrp in anchored do
			if hrp.Parent then
				hrp.Anchored = false
			end
		end
		anchored = {}
		for _, a in actors do
			if a.player then
				pcall(restorePlayer, a.player)
			end
		end
		for _, n in { "VoetbalFase", "VoetbalSVC", "VoetbalKerst", "VoetbalKlok", "VoetbalGouden", "VoetbalBalId" } do
			setAttr(n, nil)
		end
		fireAll("done", {})
	end)

	-- ── positions ──
	local function homeSpot(a: Actor, kickoffTeam: number?): Vector3
		local g = ownSide(a.team :: number)
		local n = 0
		for _, o in actors do
			if o.team == a.team then
				n += 1
			end
		end
		n = math.max(1, n)
		local i = a.slot
		local z = if n == 1 then 0 else (-halfW * 0.55 + (i - 1) / (n - 1) * halfW * 1.1)
		local x = g * halfL * (if i % 2 == 0 then 0.55 else 0.35)
		if kickoffTeam == a.team and i == 1 then
			return Vector3.new(g * 3.5, 0, 0) -- the kick-off taker, right behind the ball
		end
		if kickoffTeam and kickoffTeam ~= a.team then
			x = g * math.max(math.abs(x), Arena.CIRCLE_R + 4)
		end
		return Vector3.new(x, 0, z)
	end

	local function keeperHome(team: number): Vector3
		return Vector3.new(ownSide(team) * (halfL - 2.5), 0, 0)
	end

	local function standAt(a: Actor, lp: Vector3, hold: boolean)
		local root = a.root()
		if not root then
			return
		end
		local char = root.Parent :: Model
		local hum = char:FindFirstChildOfClass("Humanoid")
		local hh = if hum then hum.HipHeight + root.Size.Y / 2 else 3
		local pos = toWorld(lp.X, hh + 0.2, lp.Z)
		local look = toWorld(0, hh + 0.2, lp.Z)
		if (look - pos).Magnitude < 0.5 then
			look = toWorld(-ownSide(a.team :: number) * 10, hh + 0.2, lp.Z)
		end
		if a.player then
			pcall(function()
				(a.player :: Player):RequestStreamAroundAsync(pos, 3)
			end)
		end
		char:PivotTo(CFrame.lookAt(pos, look))
		root.AssemblyLinearVelocity = Vector3.zero
		root.Anchored = hold
		anchored[root] = if hold then true else nil
	end

	local function enableBall(a: Actor)
		local p = a.player :: Player
		local team = a.team :: number
		BallServer.enable(p, h, a :: any, {
			actions = ACTIONS,
			team = team,
			goal = arena.goals[-ownSide(team)].mouth,
			goalW = Arena.GOAL_HALF_W,
			play = "voetbal",
		})
	end

	local kickoffTeam: number? = nil
	for team, list in lists do
		for i, p in list do
			local a: Actor = {
				id = p.UserId,
				player = p,
				team = team,
				keeper = false,
				name = p.DisplayName,
				slot = i,
				goals = 0,
				root = function(): BasePart?
					return rootOfPlayer(p)
				end,
			}
			table.insert(actors, a)
			p:SetAttribute("VoetbalTeam", team)
			p:SetAttribute(ModeShared.PAUSE_EXTRAS, true)
			unseat(p)
			if p:GetAttribute("ObbyActive") then
				pcall(Obby.leave, p)
			end
			pcall(Rendier.set, p, 0)
			dress(p, team)
			enableBall(a)
			ctx.janitor:add(p.CharacterAdded:Connect(function(char: Model)
				char:WaitForChild("HumanoidRootPart", 5)
				if run ~= m or actorOf(p) ~= a then
					return
				end
				kits[p] = nil
				dress(p, a.team :: number)
				local inKickoff = m.phase == "aftrap"
				standAt(a, homeSpot(a, if inKickoff then kickoffTeam else nil), inKickoff)
			end))
		end
	end

	-- ── keepers ──
	local keeperFolder = Instance.new("Folder")
	keeperFolder.Name = "Keepers"
	keeperFolder.Parent = arena.folder
	for team = 1, 2 do
		local k = Keepers.new(keeperFolder, team, frame, ownSide(team), keeperHome(team))
		if k then
			m.keepers[team] = k
		end
	end
	local keeperNames: { [number]: string } = { [-1] = Keepers.NAMES[1], [-2] = Keepers.NAMES[2] }
	if not ctx.active() then
		return
	end

	-- ── status ──
	local function statusLine()
		local s = string.format("SVC %d - %d Kerst-FC", m.score[1], m.score[2])
		local tail
		if m.phase == "einde" then
			tail = "Einde wedstrijd!"
		elseif m.golden then
			tail = "Gouden goal! " .. ModeShared.clock(m.clock)
		else
			tail = ModeShared.clock(m.clock)
		end
		ctx.setStatus(s .. "  •  " .. tail)
	end

	local lastKlok = -1
	local function publish()
		setAttr("VoetbalSVC", m.score[1])
		setAttr("VoetbalKerst", m.score[2])
		setAttr("VoetbalGouden", m.golden)
		local k = math.max(0, math.ceil(m.clock))
		if k ~= lastKlok then
			lastKlok = k
			setAttr("VoetbalKlok", k)
			statusLine()
		end
	end

	local function setPhase(p: string)
		m.phase = p
		setAttr("VoetbalFase", p)
		statusLine()
	end

	local function freezeBall(lp: Vector3)
		h:setHolder(nil)
		h:freeze(CFrame.new(toWorld(lp.X, ballY, lp.Z)))
	end

	-- ── kick-off ──
	local function kickoff(team: number)
		kickoffTeam = team
		setPhase("aftrap")
		freezeBall(Vector3.zero)
		h.lastTouch = nil
		h.lastKicker = nil
		for _, a in actors do
			standAt(a, homeSpot(a, team), true)
		end
		for t, k in m.keepers do
			Keepers.reset(k, frame, keeperHome(t))
		end
		for n = 3, 1, -1 do
			playersOnly("countdown", { n = n, text = "Aftrap voor " .. Logic.TEAM_NAMES[team] })
			task.wait(1)
			if not ctx.active() then
				return
			end
		end
		playersOnly("countdown", { n = 0, text = "AFTRAP!" })
		for root in anchored do
			if root.Parent then
				root.Anchored = false
			end
		end
		anchored = {}
		m.restrictTeam = team
		m.restrictUntil = os.clock() + RESTRICT_SECONDS
		h:release()
		setPhase("spel")
	end

	-- ── goals & outs ──
	local function onGoal(side: number)
		m.busy = true
		local team = Logic.scorerTeam(side)
		m.score[team] += 1
		setPhase("goal")
		local scorer = h.lastTouch :: any
		local own = scorer ~= nil and scorer.team ~= team
		local name = if scorer then (scorer.name or keeperNames[scorer.id] or "?") else Logic.TEAM_NAMES[team]
		if scorer and not own and scorer.player then
			scorer.goals += 1
			if scorer.player.Parent then
				ctx.award(scorer.player, Logic.GOAL_COINS)
			end
		end
		local g = arena.goals[side]
		local pos = ball.Position
		freezeBall(toLocal(pos))
		ball.CFrame = CFrame.new(pos)
		g.confetti:Emit(140)
		task.delay(0.6, function()
			if g.confetti.Parent then
				g.confetti:Emit(80)
			end
		end)
		publish()
		fireAll("goal", {
			team = team,
			teamName = Logic.TEAM_NAMES[team],
			scorer = name,
			scorerId = if scorer and scorer.player then scorer.id else 0,
			own = own,
			score = { m.score[1], m.score[2] },
			pos = pos,
			golden = m.golden,
		})
		local winnerKeeper = m.keepers[team]
		if winnerKeeper then
			Keepers.cheer(winnerKeeper)
		end
		task.wait(T.CELEBRATE)
		if not ctx.active() then
			return
		end
		if m.golden then
			m.clock = 0
			m.busy = false
			return
		end
		kickoff(Logic.other(team))
		m.busy = false
	end

	local function onOut(rs: Logic.Restart)
		m.busy = true
		setPhase("uit")
		freezeBall(Vector3.new(rs.x, 0, rs.z))
		h.lastKicker = nil
		playersOnly("out", { text = Logic.restartText(rs) })
		task.wait(T.OUT_PAUSE)
		if not ctx.active() then
			return
		end
		m.restrictTeam = rs.team
		m.restrictUntil = os.clock() + RESTRICT_SECONDS
		setPhase("spel")
		h:release()
		m.busy = false
	end

	-- ── per-frame rules ──
	local function mates(team: number): { BasePart }
		local list = {}
		for _, a in actors do
			if a.team == team then
				local r = a.root()
				if r then
					table.insert(list, r)
				end
			end
		end
		return list
	end
	local field: Keepers.Field = {
		frame = frame,
		halfL = halfL,
		goalHalfW = Arena.GOAL_HALF_W,
		handle = h,
		phase = "aftrap",
		canTake = canTake,
		mates = mates,
	}

	local function stepRules()
		local now = os.clock()
		field.phase = if m.busy then "pauze" else m.phase
		for _, k in m.keepers do
			Keepers.step(k, field, now)
		end
		if m.phase ~= "spel" or m.busy or (ball.Anchored and h.holder == nil) then
			return
		end
		local pos = ball.Position
		local lp = toLocal(pos)
		-- lost somewhere far away: back to the centre
		if lp.Y < -30 or lp.Y > 250 or math.abs(lp.X) > halfL + 150 or math.abs(lp.Z) > halfW + 150 then
			freezeBall(Vector3.zero)
			h:release()
			return
		end
		if h.holder and h.holder.keeper then
			return
		end
		for side, g in arena.goals do
			if Arena.inGoal(g, pos, BALL_R) then
				task.spawn(onGoal, side)
				return
			end
		end
		local last = h.lastTouch :: any
		local rs = Logic.restart(lp.X, lp.Z, halfL + BALL_R, halfW + BALL_R, if last then last.team else nil, INSET)
		if rs then
			task.spawn(onOut, rs)
		end
	end
	ctx.janitor:add(RunService.Heartbeat:Connect(function()
		local ok, err = pcall(stepRules)
		if not ok then
			warn("Voetbal: rules step failed:", err)
		end
	end))

	-- ── leaving ──
	local function lineOf(a: Actor, winner: number?, left: boolean): Logic.Line
		local coins = if winner then Logic.endCoins(a.team :: number, winner) else 0
		return {
			name = a.name,
			team = a.team :: number,
			goals = a.goals,
			coins = coins + a.goals * Logic.GOAL_COINS,
			left = left,
		}
	end
	local leftLines: { Logic.Line } = {}

	m.onLeft = function(p: Player)
		local a = actorOf(p)
		if not a then
			return
		end
		pcall(restorePlayer, p)
		local i = table.find(actors, a)
		if i then
			table.remove(actors, i)
		end
		table.insert(leftLines, lineOf(a, nil, true))
		local team = a.team :: number
		-- one team empty but still a match to play: somebody moves over
		local n = { 0, 0 }
		for _, o in actors do
			n[o.team :: number] += 1
		end
		if #actors >= 2 and n[team] == 0 then
			local mover: Actor? = nil
			for _, o in actors do
				if o.team ~= team and (mover == nil or o.slot > mover.slot) then
					mover = o
				end
			end
			if mover then
				local mp = mover.player :: Player
				mover.team = team
				mover.slot = 1
				mp:SetAttribute("VoetbalTeam", team)
				undress(mp)
				dress(mp, team)
				enableBall(mover)
				ctx.tell(mp, "Je speelt nu voor " .. Logic.TEAM_NAMES[team] .. ", zodat het eerlijk blijft!")
				eventRemote:FireClient(mp, "start", {
					team = team,
					teamName = Logic.TEAM_NAMES[team],
					frame = frame,
					halfL = halfL,
					halfW = halfW,
					attack = arena.goals[-ownSide(team)].mouth.Position,
					defend = arena.goals[ownSide(team)].mouth.Position,
				})
			end
		end
		for _, o in actors do
			if o.player and o.player.Parent then
				ctx.tell(o.player, a.name .. " is gestopt.")
			end
		end
	end

	-- ── the match ──
	publish()
	for _, a in actors do
		local team = a.team :: number
		eventRemote:FireClient(a.player :: Player, "start", {
			team = team,
			teamName = Logic.TEAM_NAMES[team],
			frame = frame,
			halfL = halfL,
			halfW = halfW,
			attack = arena.goals[-ownSide(team)].mouth.Position,
			defend = arena.goals[ownSide(team)].mouth.Position,
		})
	end
	local names = { {}, {} }
	for _, a in actors do
		table.insert(names[a.team :: number], a.name)
	end
	ctx.announce(
		string.format(
			"Wedstrijd op veld 1! SVC (%s) tegen Kerst-FC (%s). Succes!",
			table.concat(names[1], ", "),
			table.concat(names[2], ", ")
		)
	)
	task.wait(1.5)
	if not ctx.active() then
		return
	end
	kickoff(if math.random() < 0.5 then 1 else 2)

	local last = os.clock()
	while ctx.active() do
		task.wait(0.05)
		local now = os.clock()
		local dt = now - last
		last = now
		if #actors < Mode._minActors then
			break
		end
		-- the clock only runs while the ball is in play (not during kick-offs and goal celebrations)
		if (m.phase == "spel" or m.phase == "uit") and not m.busy then
			m.clock -= dt
		end
		publish()
		if m.clock <= 0 and not m.busy and m.phase ~= "einde" then
			local winner = Logic.winner(m.score)
			if winner == 0 and not m.golden then
				m.golden = true
				m.clock = T.GOLDEN_SECONDS
				lastKlok = -1
				ctx.announce("Gelijkspel! Nu een GOUDEN GOAL: wie het eerst scoort, wint!")
				playersOnly("countdown", { n = 0, text = "GOUDEN GOAL!" })
				publish()
			else
				break
			end
		end
	end
	if not ctx.active() then
		return
	end

	-- ── final whistle ──
	local stopped = #actors < Mode._minActors
	setPhase("einde")
	freezeBall(toLocal(ball.Position))
	local winner = Logic.winner(m.score)
	local lines: { Logic.Line } = {}
	for _, a in actors do
		local coins = Logic.endCoins(a.team :: number, winner)
		local p = a.player :: Player
		if p.Parent then
			ctx.award(p, coins)
		end
		table.insert(lines, lineOf(a, winner, false))
	end
	for _, l in leftLines do
		table.insert(lines, l)
	end
	local text = Logic.results(m.score, winner, m.golden and winner ~= 0, lines)
	if stopped then
		text = "Te weinig spelers over, dus de wedstrijd is gestopt.\n" .. text
	end
	local endLine = if winner == 0
		then "Fluitsignaal! Gelijkspel!"
		else "Fluitsignaal! " .. Logic.TEAM_NAMES[winner] .. " wint!"
	fireAll("end", { text = endLine, winner = winner, score = { m.score[1], m.score[2] } })
	local k = m.keepers[winner]
	if k then
		Keepers.cheer(k)
	end
	task.wait(3)
	ctx.endMode(text)
end

function Mode.stop(_ctx: any)
	-- field, ball, keepers, kits and anchors are cleaned up through the janitor
end

function Mode.onPlayerLeft(_ctx: any, p: Player)
	local r = run
	if r and r.onLeft then
		r.onLeft(p)
	end
	if p.Parent then
		eventRemote:FireClient(p, "done", {})
	end
end

Players.PlayerRemoving:Connect(function(p)
	picked[p] = nil
end)

return Mode
