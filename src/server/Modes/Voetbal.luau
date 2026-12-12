--!strict
-- Game mode "Wedstrijd op veld 1": a real little football match, SVC (red/white) against Kerst-FC (green), on
-- a youth-size field marked out in the middle of pitch 1 (36 x 22 m up to 2 a side, 46 x 28 m for 3-4 a side)
-- with two temporary goals (src/server/Voetbal/Arena.luau).
--
--   * Teams are balanced automatically and topped up with bots (src/server/Voetbal/Bots.luau); a solo player gets
--     a bot buddy against two bots. Both teams have a bot keeper. A player who leaves is replaced by a bot.
--   * One server-owned physics ball. Run into it to take it: it then rolls just in front of you (dribbling).
--     Opponents steal it by running into it. Kick with the client's SCHIET button / F / click / R2 (hold longer
--     = harder) or LOB (E / ButtonX), in the direction the camera looks; a kick roughly at the goal is bent a
--     little towards the goal mouth (aim assist for young players).
--   * 5 minutes of play (the clock stops for goals); tied after that: golden goal for GOLDEN_SECONDS, then a draw.
--   * Goal: "GOAAAL!", confetti over the goal, crowd cheer and the scorer's name, then kick-off for the other team.
--   * Out: throw-in on the touchline, corner or goal kick, placed automatically (Logic.restart).
--   * Coins: GOAL_COINS per goal (not for own goals), plus PLAY_REWARD for everyone and a win / draw bonus.
--   * Participants: ModePauseExtras, team tint (Highlight + shirt tint, restored after), reindeer pet put away,
--     no collisions between players and the ball (collision groups), so the ball only moves by our rules.
--
-- Replicated state:
--   ModeState attributes  VoetbalFase ("aftrap" | "spel" | "goal" | "uit" | "einde" | "")  VoetbalSVC  VoetbalKerst
--                         VoetbalKlok (seconds left)  VoetbalGouden (golden goal on)  VoetbalBalId (holder's UserId,
--                         negative for bots, 0 = loose)
--   Player attribute      VoetbalTeam (1 = SVC, 2 = Kerst-FC)
-- Remotes (ReplicatedStorage.ModeRemotes):
--   VoetbalEvent  server -> client: ("start", { team, frame, halfL, halfW, attack }) | ("countdown", { n, text })
--                                   | ("goal", { team, scorer, own, score, pos }) | ("out", { text })
--                                   | ("kick", { pos, power }) | ("end", { text }) | ("done", {})
--   VoetbalInput  client -> server: ("kick", direction: Vector3, power: number 0..1, lob: boolean)

local PhysicsService = game:GetService("PhysicsService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local ModeShared = require(ReplicatedStorage.Shared.ModeShared)
local Obby = require(script.Parent.Parent.Obby)
local Remotes = require(script.Parent.Parent.Remotes)
local Rendier = require(script.Parent.Parent.Rendier)
local Upgrades = require(script.Parent.Parent.Upgrades)
local Arena = require(script.Parent.Parent.Voetbal.Arena)
local Bots = require(script.Parent.Parent.Voetbal.Bots)
local Logic = require(script.Parent.Parent.Voetbal.Logic)

-- timings (a table so a quick test can shorten them)
local T = {
	MATCH_SECONDS = 300,
	GOLDEN_SECONDS = 90,
	CELEBRATE = 4.5,
	OUT_PAUSE = 1.2,
}

local GROUP_BALL = "VoetbalBal"
local GROUP_PLAYER = "VoetbalSpeler"
local BALL_R = Arena.BALL_SIZE / 2
local DRIBBLE_DIST = 3.3 -- studs from the root to the ball while dribbling
local PICKUP = 3.8 -- flat distance to take a loose ball (players)
local BOT_PICKUP = 3.3
local KEEPER_PICKUP = 4.6
local KICK_RANGE = 7 -- a loose ball this close may be kicked straight away (players; covers latency)
local STEAL_RANGE = 3.6
local STEAL_GRACE = 0.6 -- seconds a new holder keeps the ball for sure
local KICK_GAP = 0.3
local RESTRICT_SECONDS = 3 -- at a kick-off / restart only the taking team may touch the ball this long
local INSET = 2.5
local FAST_BALL = 42 -- studs/s: faster than this, bots only sometimes block it
local BOT_SPEED = 13 -- players walk 16
local KEEPER_SPEED = 10
local ASSIST_ANGLE = math.rad(24)

local TEAM_COLOR = { Color3.fromRGB(200, 16, 46), Color3.fromRGB(46, 160, 80) }

local eventRemote = Remotes.event("VoetbalEvent")
local inputRemote = Remotes.event("VoetbalInput")

type Actor = {
	id: number, -- UserId, or negative for bots
	name: string,
	team: number,
	bot: boolean,
	keeper: boolean,
	player: Player?,
	body: Bots.Body?,
	slot: number,
	goals: number,
	lastKick: number,
	blockRoll: number, -- kick id this bot last rolled a block for
	blocks: boolean,
	thinkAt: number,
	target: Vector3?, -- field-local target (bots)
	weave: number,
}

type Kit = { highlight: Highlight?, shirt: Shirt?, shirtColor: Color3?, groups: { [BasePart]: string } }

local Mode = {}
Mode.id = "voetbal"
Mode.name = "Wedstrijd op veld 1"
Mode.description = "Een echte wedstrijd: SVC tegen Kerst-FC! Wie scoort het meest?"
Mode.icon = "⚽"
Mode.minPlayers = 1
Mode.maxPlayers = 8
Mode.maxDuration = T.MATCH_SECONDS + T.GOLDEN_SECONDS + 240
Mode.order = 15
Mode._logic = Logic
Mode._timing = T

-- the running match, for the input remote, onPlayerLeft and quick tests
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

local function rootOf(a: Actor): BasePart?
	if a.body then
		local r = a.body.root
		return if r.Parent then r else nil
	end
	return if a.player then rootOfPlayer(a.player) else nil
end

local function setupGroups()
	pcall(function()
		if not PhysicsService:IsCollisionGroupRegistered(GROUP_BALL) then
			PhysicsService:RegisterCollisionGroup(GROUP_BALL)
		end
		if not PhysicsService:IsCollisionGroupRegistered(GROUP_PLAYER) then
			PhysicsService:RegisterCollisionGroup(GROUP_PLAYER)
		end
		PhysicsService:CollisionGroupSetCollidable(GROUP_BALL, GROUP_PLAYER, false)
	end)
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

local function serverOwned(part: BasePart)
	pcall(function()
		part:SetNetworkOwner(nil)
	end)
end

local function fireAll(kind: string, data: { [string]: any })
	eventRemote:FireAllClients(kind, data)
end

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
	setupGroups()

	-- ── teams ──
	local humans = table.clone(ctx.participants)
	for i = #humans, 2, -1 do
		local j = math.random(1, i)
		humans[i], humans[j] = humans[j], humans[i]
	end
	local teamA, teamB = Logic.balance(humans)
	local perTeam = Logic.teamSize(#teamA, #teamB)
	local halfL, halfW = Logic.fieldSize(perTeam)
	local arena = Arena.build(surface, halfL, halfW)
	ctx.janitor:add(arena.folder)
	local frame: CFrame = arena.frame
	local ball: Part = arena.ball
	ball.CollisionGroup = GROUP_BALL
	pcall(function()
		ball:SetNetworkOwner(nil)
	end)
	local top = frame.Position.Y
	local ballY = BALL_R + 0.05

	local function toLocal(pos: Vector3): Vector3
		return frame:PointToObjectSpace(pos)
	end
	local function toWorld(x: number, y: number, z: number): Vector3
		return frame * Vector3.new(x, y, z)
	end
	local function flatDir(v: Vector3): Vector3
		local f = Vector3.new(v.X, 0, v.Z)
		return if f.Magnitude > 1e-3 then f.Unit else Vector3.zero
	end

	local actors: { Actor } = {}
	local kits: { [Player]: Kit } = {}
	local anchored: { [BasePart]: boolean } = {}
	local botFolder = Instance.new("Folder")
	botFolder.Name = "Bots"
	botFolder.Parent = arena.folder
	local nextBotId = -1
	local botCount = { 0, 0 }

	local m = {
		ctx = ctx,
		actors = actors,
		ball = ball,
		score = { 0, 0 },
		phase = "aftrap",
		holder = nil :: Actor?,
		holdSince = 0,
		lastTouch = nil :: Actor?,
		lastKicker = nil :: Actor?,
		kickedAt = 0,
		kickId = 0,
		restrictTeam = nil :: number?,
		restrictUntil = 0,
		clock = T.MATCH_SECONDS,
		golden = false,
		perTeam = perTeam,
		halfL = halfL,
		halfW = halfW,
		frame = frame,
		goals = arena.goals,
	}
	run = m

	local function fieldCount(team: number): number
		local n = 0
		for _, a in actors do
			if a.team == team and not a.keeper then
				n += 1
			end
		end
		return n
	end

	local function playersOnly(kind: string, data: { [string]: any })
		for _, a in actors do
			if a.player and a.player.Parent then
				eventRemote:FireClient(a.player, kind, data)
			end
		end
	end

	-- ── kits ──
	local function setGroup(kit: Kit, d: Instance)
		if d:IsA("BasePart") and kit.groups[d] == nil then
			kit.groups[d] = d.CollisionGroup
			d.CollisionGroup = GROUP_PLAYER
		end
	end

	local function dress(p: Player, team: number)
		local char = p.Character
		if not char then
			return
		end
		local old = kits[p]
		if old and old.highlight and old.highlight.Parent == char then
			return
		end
		local kit: Kit = { groups = {} }
		kits[p] = kit
		local h = Instance.new("Highlight")
		h.Name = "VoetbalKit"
		h.FillColor = TEAM_COLOR[team]
		h.FillTransparency = 0.62
		h.OutlineColor = Color3.new(1, 1, 1)
		h.OutlineTransparency = 0.15
		h.DepthMode = Enum.HighlightDepthMode.Occluded
		h.Parent = char
		kit.highlight = h
		local shirt = char:FindFirstChildOfClass("Shirt")
		if shirt then
			kit.shirt = shirt
			kit.shirtColor = shirt.Color3
			shirt.Color3 = TEAM_COLOR[team]
		end
		for _, d in char:GetDescendants() do
			setGroup(kit, d)
		end
		ctx.janitor:add(char.DescendantAdded:Connect(function(d)
			if kits[p] == kit then
				setGroup(kit, d)
			end
		end))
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
		for part, group in kit.groups do
			if part.Parent then
				part.CollisionGroup = group
			end
		end
	end

	local function restorePlayer(p: Player)
		undress(p)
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

	-- ── actors ──
	local function newActor(team: number, slot: number): Actor
		return {
			id = 0,
			name = "",
			team = team,
			bot = false,
			keeper = false,
			player = nil,
			body = nil,
			slot = slot,
			goals = 0,
			lastKick = 0,
			blockRoll = -1,
			blocks = false,
			thinkAt = 0,
			target = nil,
			weave = math.random() * 10,
		}
	end

	local function ownSide(team: number): number
		return if team == 1 then -1 else 1
	end

	-- where an actor lines up for a kick-off (field-local)
	local function homeSpot(a: Actor, kickoffTeam: number?): Vector3
		local g = ownSide(a.team)
		if a.keeper then
			return Vector3.new(g * (halfL - 4), 0, 0)
		end
		local n = math.max(1, m.perTeam)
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

	local function standAt(a: Actor, lp: Vector3, hold: boolean)
		local root = rootOf(a)
		if not root then
			return
		end
		local char = root.Parent :: Model
		local hum = char:FindFirstChildOfClass("Humanoid")
		local h = if hum then hum.HipHeight + root.Size.Y / 2 else 3
		local pos = toWorld(lp.X, h + 0.2, lp.Z)
		local look = toWorld(0, h + 0.2, lp.Z)
		if (look - pos).Magnitude < 0.5 then
			look = toWorld(-ownSide(a.team) * 10, h + 0.2, lp.Z)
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
		if a.bot and not hold then
			serverOwned(root)
		end
	end

	local function addBot(team: number, keeper: boolean): Actor?
		local slot = if keeper then 0 else fieldCount(team) + 1
		local a = newActor(team, slot)
		a.bot = true
		a.keeper = keeper
		a.id = nextBotId
		nextBotId -= 1
		botCount[team] += 1
		local list = Bots.NAMES[team]
		a.name = if keeper then Bots.KEEPER_NAMES[team] else list[(botCount[team] - 1) % #list + 1]
		local lp = homeSpot(a, nil)
		local body = Bots.spawn(botFolder, team, keeper, botCount[team], a.name, CFrame.new(toWorld(lp.X, 3.5, lp.Z)))
		if not body then
			return nil
		end
		a.body = body
		for _, d in body.model:GetDescendants() do
			if d:IsA("BasePart") then
				d.CollisionGroup = GROUP_PLAYER
			end
		end
		table.insert(actors, a)
		return a
	end

	local function actorOf(p: Player): Actor?
		for _, a in actors do
			if a.player == p then
				return a
			end
		end
		return nil
	end

	local kickoffTeam: number? = nil
	for team, list in { teamA, teamB } do
		for i, p in list do
			local a = newActor(team, i)
			a.player = p
			a.id = p.UserId
			a.name = p.DisplayName
			table.insert(actors, a)
			p:SetAttribute("VoetbalTeam", team)
			p:SetAttribute(ModeShared.PAUSE_EXTRAS, true)
			unseat(p)
			if p:GetAttribute("ObbyActive") then
				pcall(Obby.leave, p)
			end
			pcall(Rendier.set, p, 0)
			dress(p, team)
			ctx.janitor:add(p.CharacterAdded:Connect(function(char: Model)
				char:WaitForChild("HumanoidRootPart", 5)
				if run ~= m or actorOf(p) ~= a then
					return
				end
				kits[p] = nil
				dress(p, a.team)
				local inKickoff = m.phase == "aftrap"
				standAt(a, homeSpot(a, if inKickoff then kickoffTeam else nil), inKickoff)
			end))
		end
	end
	for team = 1, 2 do
		while fieldCount(team) < perTeam do
			if not addBot(team, false) then
				break
			end
		end
		addBot(team, true)
	end
	if not ctx.active() then
		return
	end

	-- ── ball control ──
	local function setHolder(a: Actor?)
		m.holder = a
		m.holdSince = os.clock()
		if a then
			m.lastTouch = a
			if m.restrictTeam == a.team then
				m.restrictTeam = nil
			end
		end
		setAttr("VoetbalBalId", if a then a.id else 0)
	end

	local function freezeBall(lp: Vector3)
		ball.Anchored = true
		ball.AssemblyLinearVelocity = Vector3.zero
		ball.AssemblyAngularVelocity = Vector3.zero
		ball.CFrame = CFrame.new(toWorld(lp.X, ballY, lp.Z))
		local trail = ball:FindFirstChildOfClass("Trail")
		if trail then
			trail.Enabled = false
		end
	end

	local function releaseBall()
		ball.Anchored = false
		pcall(function()
			ball:SetNetworkOwner(nil)
		end)
	end

	local function kick(a: Actor, dir: Vector3, power: number, lob: boolean): boolean
		local root = rootOf(a)
		if not root or (m.phase ~= "spel" and m.phase ~= "uit") or ball.Anchored then
			return false
		end
		local now = os.clock()
		if now - a.lastKick < KICK_GAP then
			return false
		end
		local offset = ball.Position - root.Position
		local flat = Vector3.new(offset.X, 0, offset.Z).Magnitude
		local height = ball.Position.Y - top - BALL_R
		if m.holder ~= a then
			if m.holder ~= nil or flat > (if a.bot then BOT_PICKUP + 1 else KICK_RANGE) or height > 5 then
				return false
			end
			if m.restrictTeam and m.restrictTeam ~= a.team and now < m.restrictUntil then
				return false
			end
		end
		local d = flatDir(dir)
		if d == Vector3.zero then
			d = flatDir(root.CFrame.LookVector)
		end
		if not a.bot then
			-- aim assist towards the goal this player attacks
			local ld = frame:VectorToObjectSpace(d)
			local from = toLocal(ball.Position)
			local gx = -ownSide(a.team) * halfL
			local ax, az = Logic.assist(ld.X, ld.Z, from.X, from.Z, gx, 0, Arena.GOAL_HALF_W, ASSIST_ANGLE)
			d = frame:VectorToWorldSpace(Vector3.new(ax, 0, az))
		end
		power = math.clamp(power, 0, 1)
		local speed = 30 + power * 80
		local v
		if lob then
			v = d * speed * 0.62 + Vector3.yAxis * (24 + power * 26)
		else
			v = d * speed + Vector3.yAxis * (2 + power * 9)
		end
		a.lastKick = now
		setHolder(nil)
		m.lastTouch = a
		m.lastKicker = a
		m.kickedAt = now
		m.kickId += 1
		-- start the ball just in front of the kicker so it never flies back through them
		local start = root.Position + d * DRIBBLE_DIST
		ball.CFrame = CFrame.new(Vector3.new(start.X, math.max(ball.Position.Y, top + ballY), start.Z))
		ball.AssemblyLinearVelocity = v
		ball.AssemblyAngularVelocity = Vector3.new(v.Z, 0, -v.X) / BALL_R
		local trail = ball:FindFirstChildOfClass("Trail")
		if trail then
			trail.Enabled = true
			task.delay(0.8, function()
				if trail.Parent then
					trail.Enabled = false
				end
			end)
		end
		playersOnly("kick", { pos = ball.Position, power = power })
		return true
	end
	m.kick = kick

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

	-- ── kick-off ──
	local function kickoff(team: number)
		kickoffTeam = team
		setPhase("aftrap")
		setHolder(nil)
		m.lastTouch = nil
		m.lastKicker = nil
		freezeBall(Vector3.zero)
		-- a human of the kick-off team takes it when there is one
		local taker: Actor? = nil
		for _, a in actors do
			if a.team == team and not a.keeper and (taker == nil or (taker.bot and not a.bot)) then
				taker = a
			end
		end
		if taker and taker.slot ~= 1 then
			for _, a in actors do
				if a.team == team and a.slot == 1 and a ~= taker then
					a.slot = taker.slot
				end
			end
			taker.slot = 1
		end
		for _, a in actors do
			if a.body then
				Bots.walk(a.body, Vector3.zero, 0)
			end
			standAt(a, homeSpot(a, team), true)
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
		-- anchoring resets network ownership: give the bots back to the server
		for _, a in actors do
			if a.body then
				serverOwned(a.body.root)
			end
		end
		releaseBall()
		m.restrictTeam = team
		m.restrictUntil = os.clock() + RESTRICT_SECONDS
		setPhase("spel")
	end

	-- ── goals & outs ──
	local busy = false
	local function onGoal(side: number)
		busy = true
		local team = Logic.scorerTeam(side)
		m.score[team] += 1
		setPhase("goal")
		local scorer = m.lastTouch
		local own = scorer ~= nil and scorer.team ~= team
		local name = if scorer then scorer.name else Logic.TEAM_NAMES[team]
		if scorer and not own then
			scorer.goals += 1
			if scorer.player and scorer.player.Parent then
				ctx.award(scorer.player, Logic.GOAL_COINS)
			end
		end
		local g = arena.goals[side]
		ball.Anchored = true
		ball.AssemblyLinearVelocity = Vector3.zero
		setHolder(nil)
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
			scorerId = if scorer then scorer.id else 0,
			own = own,
			score = { m.score[1], m.score[2] },
			pos = ball.Position,
			golden = m.golden,
		})
		for _, a in actors do
			if a.body then
				Bots.walk(a.body, Vector3.zero, 0)
				if a.team == team then
					Bots.cheer(a.body)
				end
			end
		end
		task.wait(T.CELEBRATE)
		if not ctx.active() then
			return
		end
		if m.golden then
			m.clock = 0
			busy = false
			return
		end
		kickoff(Logic.other(team))
		busy = false
	end

	local function onOut(rs: Logic.Restart)
		busy = true
		setPhase("uit")
		setHolder(nil)
		m.lastKicker = nil
		freezeBall(Vector3.new(rs.x, 0, rs.z))
		playersOnly("out", { text = Logic.restartText(rs) })
		task.wait(T.OUT_PAUSE)
		if not ctx.active() then
			return
		end
		releaseBall()
		m.restrictTeam = rs.team
		m.restrictUntil = os.clock() + RESTRICT_SECONDS
		setPhase("spel")
		busy = false
	end

	-- ── per-frame ball rules ──
	local function canTouch(a: Actor, now: number): boolean
		if a == m.lastKicker and now - m.kickedAt < 0.35 then
			return false
		end
		if m.restrictTeam and m.restrictTeam ~= a.team and now < m.restrictUntil then
			return false
		end
		return true
	end

	local function difficulty(team: number): number
		-- bots ease off when their team is well ahead, and try a bit harder when far behind
		local lead = m.score[team] - m.score[Logic.other(team)]
		if lead >= 2 then
			return 0.8
		elseif lead <= -2 then
			return 1.1
		end
		return 1
	end

	local function stepBall(dt: number)
		if m.phase ~= "spel" or busy or ball.Anchored then
			return
		end
		local now = os.clock()
		local pos = ball.Position
		local lp = toLocal(pos)
		-- lost somewhere far away: back to the centre
		if lp.Y < -30 or lp.Y > 250 or math.abs(lp.X) > halfL + 150 or math.abs(lp.Z) > halfW + 150 then
			freezeBall(Vector3.zero)
			releaseBall()
			setHolder(nil)
			return
		end
		for side, g in arena.goals do
			if Arena.inGoal(g, pos, BALL_R) then
				task.spawn(onGoal, side)
				return
			end
		end
		local rs = Logic.restart(
			lp.X,
			lp.Z,
			halfL + BALL_R,
			halfW + BALL_R,
			if m.lastTouch then m.lastTouch.team else nil,
			INSET
		)
		if rs then
			task.spawn(onOut, rs)
			return
		end
		local height = lp.Y - BALL_R
		local vel = ball.AssemblyLinearVelocity
		local speed = Vector3.new(vel.X, 0, vel.Z).Magnitude
		-- the holder keeps it?
		local holder = m.holder
		if holder then
			local r = rootOf(holder)
			local off = if r then (pos - r.Position) * Vector3.new(1, 0, 1) else nil
			if not r or not off or off.Magnitude > 9 then
				setHolder(nil)
				holder = nil
			end
		end
		-- pickups and steals
		if height < 3.5 then
			local best: Actor? = nil
			local bestD = math.huge
			for _, a in actors do
				if a == holder then
					continue
				end
				local r = rootOf(a)
				if not r or not canTouch(a, now) then
					continue
				end
				local d = ((pos - r.Position) * Vector3.new(1, 0, 1)).Magnitude
				if holder then
					if a.team ~= holder.team and d < STEAL_RANGE and now - m.holdSince > STEAL_GRACE then
						local take = not a.bot
						if a.bot then
							local rate = (if holder.bot then 1.6 elseif a.keeper then 1.0 else 0.6) * difficulty(a.team)
							take = math.random() < rate * dt
						end
						if take and d < bestD then
							best, bestD = a, d
						end
					end
				else
					local reach = if a.keeper then KEEPER_PICKUP elseif a.bot then BOT_PICKUP else PICKUP
					if d < reach and d < bestD then
						local ok = true
						if a.bot and speed > FAST_BALL then
							if a.blockRoll ~= m.kickId then
								a.blockRoll = m.kickId
								-- kid-friendly: bots stop the bots' shots more often than the players' shots
								local fromBot = m.lastKicker ~= nil and m.lastKicker.bot
								local chance = if a.keeper
									then (if fromBot then 0.65 else 0.35)
									else (if fromBot then 0.35 else 0.2)
								a.blocks = math.random() < chance * difficulty(a.team)
							end
							ok = a.blocks
						end
						if ok then
							best, bestD = a, d
						end
					end
				end
			end
			if best then
				setHolder(best)
				holder = best
			end
		end
		-- dribble: the ball rolls just in front of the holder
		if holder then
			local r = rootOf(holder) :: BasePart
			local rv = r.AssemblyLinearVelocity
			local look = flatDir(rv)
			if Vector3.new(rv.X, 0, rv.Z).Magnitude < 3 then
				look = flatDir(r.CFrame.LookVector)
			end
			local target = r.Position + look * DRIBBLE_DIST
			local delta = Vector3.new(target.X - pos.X, 0, target.Z - pos.Z)
			local want = Vector3.new(rv.X, 0, rv.Z) + delta * 10
			if want.Magnitude > 70 then
				want = want.Unit * 70
			end
			local vy = vel.Y
			if height > 0.6 then
				vy = math.min(vy, -6)
			end
			ball.AssemblyLinearVelocity = Vector3.new(want.X, vy, want.Z)
			ball.AssemblyAngularVelocity = Vector3.new(want.Z, 0, -want.X) / BALL_R
		elseif height < 0.4 and speed > 0.05 then
			-- rolling resistance on the grass
			local k = math.exp(-0.8 * dt)
			ball.AssemblyLinearVelocity = Vector3.new(vel.X * k, vel.Y, vel.Z * k)
		end
	end
	ctx.janitor:add(RunService.Heartbeat:Connect(function(dt)
		local ok, err = pcall(stepBall, dt)
		if not ok then
			warn("Voetbal: ball step failed:", err)
		end
	end))

	-- ── bots ──
	local goalHW = Arena.GOAL_HALF_W

	local function think(a: Actor, now: number)
		local body = a.body :: Bots.Body
		local root = body.root
		local me = toLocal(root.Position)
		local bl = toLocal(ball.Position)
		local bv = frame:VectorToObjectSpace(ball.AssemblyLinearVelocity)
		local predict = Vector3.new(bl.X + bv.X * 0.3, 0, bl.Z + bv.Z * 0.3)
		local g = ownSide(a.team)
		local attackX = -g * halfL
		local holder = m.holder
		local speed = (if a.keeper then KEEPER_SPEED else BOT_SPEED) * difficulty(a.team)
		local target: Vector3

		if holder == a then
			local held = now - m.holdSince
			if a.keeper then
				if held > 0.7 then
					-- clear it upfield, towards a team-mate when there is one
					local aim = Vector3.new(-g * halfL * 0.2, 0, (math.random() * 2 - 1) * halfW * 0.6)
					for _, o in actors do
						if o.team == a.team and not o.keeper and not o.bot then
							local r = rootOf(o)
							if r then
								aim = toLocal(r.Position)
							end
						end
					end
					local dir = frame:VectorToWorldSpace(Vector3.new(aim.X - me.X, 0, aim.Z - me.Z))
					kick(a, dir, 0.55 + math.random() * 0.25, math.random() < 0.6)
				end
				-- step out towards the field, so the ball (rolling in front of him) moves away from his own goal
				target = Vector3.new(me.X - g * 8, 0, me.Z * 0.8)
			else
				local toGoal = Vector3.new(attackX - me.X, 0, -me.Z)
				-- pass to a human team-mate who is further forward
				local mate: Actor? = nil
				if held > 0.5 and math.random() < 0.3 then
					for _, o in actors do
						if o.team == a.team and not o.bot then
							local r = rootOf(o)
							if r then
								local ol = toLocal(r.Position)
								local ahead = (ol.X - me.X) * -g > -6
								local dist = (ol - me).Magnitude
								if ahead and dist > 12 and dist < 75 then
									mate = o
								end
							end
						end
					end
				end
				if mate then
					local r = rootOf(mate) :: BasePart
					local lead = r.Position + r.AssemblyLinearVelocity * 0.4
					local ol = toLocal(lead)
					local dist = (Vector3.new(ol.X, 0, ol.Z) - Vector3.new(me.X, 0, me.Z)).Magnitude
					kick(
						a,
						frame:VectorToWorldSpace(Vector3.new(ol.X - me.X, 0, ol.Z - me.Z)),
						math.clamp(dist / 110, 0.15, 0.6),
						false
					)
				elseif (toGoal.Magnitude < 30 and held > 0.8) or held > 6 then
					-- shoot; not too precise, so the keeper and the posts get a say
					local aimZ = (math.random() * 2 - 1) * goalHW * 1.5
					local dir = frame:VectorToWorldSpace(Vector3.new(attackX - me.X, 0, aimZ - me.Z))
					kick(a, dir, 0.4 + math.random() * 0.4, math.random() < 0.15)
				end
				local weave = math.sin(now * 1.3 + a.weave) * 10
				target = Vector3.new(attackX, 0, math.clamp(weave, -halfW * 0.6, halfW * 0.6))
			end
		elseif a.keeper then
			local goalX = g * (halfL - 3)
			local nearGoal = math.abs(bl.X - g * halfL) < 26 and math.abs(bl.Z) < goalHW + 14
			if nearGoal and (holder == nil or holder.team ~= a.team) and canTouch(a, now) then
				target = predict
			else
				target = Vector3.new(goalX, 0, math.clamp(predict.Z * 0.5, -goalHW + 1, goalHW - 1))
			end
			-- keepers stay near their goal
			target = Vector3.new(
				math.clamp(target.X, if g < 0 then -halfL else halfL - 18, if g < 0 then -halfL + 18 else halfL),
				0,
				math.clamp(target.Z, -goalHW - 10, goalHW + 10)
			)
		elseif holder and holder.team == a.team then
			-- support: run into space ahead of the ball
			local side = if a.slot % 2 == 0 then 1 else -1
			target = Vector3.new(bl.X - g * 20, 0, math.clamp(bl.Z + side * 16, -halfW + 4, halfW - 4))
		else
			-- the team's closest field bot goes for the ball, unless a human team-mate is even closer
			local myD = (predict - Vector3.new(me.X, 0, me.Z)).Magnitude
			local chaser = canTouch(a, now)
			if chaser then
				for _, o in actors do
					if o ~= a and o.team == a.team and not o.keeper then
						local r = rootOf(o)
						if r then
							local ol = toLocal(r.Position)
							local d = (predict - Vector3.new(ol.X, 0, ol.Z)).Magnitude
							if d < myD - (if o.bot then 0 else 4) then
								chaser = false
								break
							end
						end
					end
				end
			end
			if chaser then
				target = predict
			else
				local x = (g * halfL * 0.6 + bl.X) / 2
				local side = if a.slot % 2 == 0 then 1 else -1
				target = Vector3.new(x, 0, math.clamp(bl.Z * 0.5 + side * 12, -halfW + 4, halfW - 4))
			end
		end
		a.target = target
		local delta = Vector3.new(target.X - me.X, 0, target.Z - me.Z)
		if delta.Magnitude < 1.5 then
			Bots.walk(body, Vector3.zero, speed)
		else
			Bots.walk(body, frame:VectorToWorldSpace(delta.Unit), speed)
		end
	end

	local function stepBots()
		local now = os.clock()
		for _, a in actors do
			if a.body and a.body.model.Parent then
				if m.phase == "spel" and not busy then
					if now >= a.thinkAt then
						a.thinkAt = now + 0.12 + math.random() * 0.1
						local ok, err = pcall(think, a, now)
						if not ok then
							warn("Voetbal: bot failed:", err)
						end
					end
				elseif a.body.running then
					Bots.walk(a.body, Vector3.zero, 0)
				end
				-- a bot that fell over or wandered off goes back to its spot
				local lp = toLocal(a.body.root.Position)
				if lp.Y < -20 or math.abs(lp.X) > halfL + 60 or math.abs(lp.Z) > halfW + 60 then
					standAt(a, homeSpot(a, nil), false)
				end
			end
		end
	end

	-- ── input ──
	m.onInput = function(p: Player, dir: Vector3, power: number, lob: boolean)
		local a = actorOf(p)
		if a then
			kick(a, dir, power, lob)
		end
	end

	-- ── leaving ──
	m.onLeft = function(p: Player)
		local a = actorOf(p)
		if not a then
			return
		end
		if m.holder == a then
			setHolder(nil)
		end
		if m.lastTouch == a then
			m.lastTouch = nil
		end
		if m.lastKicker == a then
			m.lastKicker = nil
		end
		pcall(restorePlayer, p)
		local i = table.find(actors, a)
		if i then
			table.remove(actors, i)
		end
		local team = a.team
		if #ctx.participants > 0 then
			-- keep the teams level with a bot in the gap (same slot)
			local slot = a.slot
			local bot = addBot(team, false)
			if bot then
				bot.slot = slot
				for _, o in actors do
					if o.player and o.player.Parent then
						ctx.tell(o.player, a.name .. " is gestopt. " .. bot.name .. " valt in!")
					end
				end
			end
		end
	end

	-- ── the match ──
	publish()
	for _, a in actors do
		if a.player then
			eventRemote:FireClient(a.player, "start", {
				team = a.team,
				teamName = Logic.TEAM_NAMES[a.team],
				frame = frame,
				halfL = halfL,
				halfW = halfW,
				attack = arena.goals[-ownSide(a.team)].mouth.Position,
				defend = arena.goals[ownSide(a.team)].mouth.Position,
			})
		end
	end
	local mates = {}
	for team = 1, 2 do
		local names = {}
		for _, a in actors do
			if a.team == team and not a.bot then
				table.insert(names, a.name)
			end
		end
		mates[team] = if #names > 0 then table.concat(names, ", ") else "bots"
	end
	ctx.announce(string.format("Wedstrijd op veld 1! SVC (%s) tegen Kerst-FC (%s). Succes!", mates[1], mates[2]))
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
		stepBots()
		-- the clock only runs while the ball is in play (not during kick-offs and goal celebrations)
		if (m.phase == "spel" or m.phase == "uit") and not busy then
			m.clock -= dt
		end
		publish()
		if m.clock <= 0 and not busy and m.phase ~= "einde" then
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
	setPhase("einde")
	setHolder(nil)
	ball.Anchored = true
	for _, a in actors do
		if a.body then
			Bots.walk(a.body, Vector3.zero, 0)
		end
	end
	local winner = Logic.winner(m.score)
	local lines: { Logic.Line } = {}
	for _, a in actors do
		if a.player then
			local coins = Logic.endCoins(a.team, winner)
			if a.player.Parent then
				ctx.award(a.player, coins)
			end
			table.insert(lines, {
				name = a.name,
				team = a.team,
				goals = a.goals,
				coins = coins + a.goals * Logic.GOAL_COINS,
				left = false,
			})
		elseif a.goals > 0 then
			-- bots that scored are listed too, without coins
			table.insert(lines, { name = a.name, team = a.team, goals = a.goals, coins = 0, left = false, bot = true })
		end
	end
	local text = Logic.results(m.score, winner, m.golden and winner ~= 0, lines)
	local endLine = if winner == 0
		then "Fluitsignaal! Gelijkspel!"
		else "Fluitsignaal! " .. Logic.TEAM_NAMES[winner] .. " wint!"
	fireAll("end", { text = endLine, winner = winner, score = { m.score[1], m.score[2] } })
	for _, a in actors do
		if a.body and a.team == winner then
			Bots.cheer(a.body)
		end
	end
	task.wait(3)
	ctx.endMode(text)
end

function Mode.stop(_ctx: any)
	-- field, bots, kits and anchors are cleaned up through the janitor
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

local lastInput: { [Player]: number } = {}
inputRemote.OnServerEvent:Connect(function(p: Player, action: any, dir: any, power: any, lob: any)
	local r = run
	if not r or action ~= "kick" or typeof(dir) ~= "Vector3" or type(power) ~= "number" then
		return
	end
	if dir.X ~= dir.X or dir.Z ~= dir.Z or power ~= power then -- NaN
		return
	end
	if dir.Magnitude > 1e4 then -- huge / infinite: .Unit would turn into NaN and break the ball
		return
	end
	local now = os.clock()
	if now - (lastInput[p] or 0) < 0.15 then
		return
	end
	lastInput[p] = now
	r.onInput(p, dir, power, lob == true)
end)
Players.PlayerRemoving:Connect(function(p)
	lastInput[p] = nil
end)

return Mode
