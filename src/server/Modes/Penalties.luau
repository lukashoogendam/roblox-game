--!strict
-- Game mode "Penalty's tegen de Kerstman": a penalty shootout against a Santa goalkeeper on pitch 2.
--
-- Every participant takes 5 penalties, in turns. Aiming is two taps: a reticle drifts over the goal (tap to lock
-- the aim), then a power bar swings (tap in the green). The client only sends (u, v, power); the server decides
-- what Santa guesses and whether it is a goal, a save or over the bar, and tells every client the ball path and
-- Santa's dive so they can animate it smoothly (src/client/Penalties.luau). Santa never moves on the server, so
-- the server copy is always "standing in the middle of the goal".
--
-- Santa gets better every round. With 2+ players a tie for first place goes to sudden death. Coins: 10 per goal,
-- +25 for the winner, +25 for a perfect 5 out of 5.
--
-- Remotes (ReplicatedStorage.ModeRemotes):
--   PenaltyEvent  server -> client: ("turn" | "kick" | "done", data)
--   PenaltyInput  client -> server: ("shoot", u, v, power)   u -1..1 (left..right), v 0..1 (ground..bar), power 0..1

local TweenService = game:GetService("TweenService")

local Remotes = require(script.Parent.Parent.Remotes)

local SHOTS = 5
local SUDDEN_DEATH_MAX = 5 -- extra rounds before the tied leaders share the win
local GOAL_COINS = 10
local WIN_BONUS = 25
local PERFECT_BONUS = 25
local AIM_TIMEOUT = 20 -- seconds before the ball is kicked for you
local SPOT_DISTANCE = 33 -- 11 m from the goal line
local BALL_SIZE = 1.6 -- bigger than a real ball (0.66 studs) so it reads well on a phone
local U_MAX = 0.9 -- the reticle stays inside the posts ..
local V_MIN, V_MAX = 0.08, 0.9 -- .. and under the bar
local OVER_POWER = 0.93 -- harder than this and aimed high: over the bar
local GREEN_LOW, GREEN_HIGH = 0.55, 0.85
-- chance that Santa reads the shot's side, per round (sudden death uses the last value)
local SKILL = { 0.3, 0.36, 0.42, 0.48, 0.54, 0.6 }
local MEDALS = { "🥇", "🥈", "🥉" }

-- goals to use, in order of preference (pitch 1 is for "Rondje om het veld")
local PREFERRED = {
	{ "Pitch2", "GoalEast" },
	{ "Pitch3", "GoalEast" },
	{ "Pitch2", "GoalWest" },
	{ "Pitch3", "GoalWest" },
	{ "Pitch4", "GoalEast" },
}

local UP = Vector3.yAxis

-- Santa, in his own frame: X = the shooter's right, Y = up, +Z = towards the shooter; origin at the pelvis
local PELVIS = 2.6
local SANTA_Z = 1.2 -- he stands this far in front of the goal line
local SHOULDER_X, SHOULDER_Y = 1.4, 2.3
local ARM_ANGLE = math.rad(45) -- arms up and out, keeper style
local GLOVE_AT = 2.65 -- glove centre along the arm from the shoulder
local GLOVE_X = SHOULDER_X + GLOVE_AT * math.sin(ARM_ANGLE)
local GLOVE_Y = SHOULDER_Y + GLOVE_AT * math.cos(ARM_ANGLE)
local GLOVE_R = math.sqrt(GLOVE_X * GLOVE_X + GLOVE_Y * GLOVE_Y)
local GLOVE_ALPHA = math.atan2(GLOVE_X, GLOVE_Y)

-- The detailed keeper: an R15 Santa from the Creator Store stored in ServerStorage.Assets.SantaKeeper (not in git,
-- like ChampionStatue), with dive / catch / cheer clips made with Studio's animation generator. Without the asset
-- the built Santa above keeps goal, diving by tilting.
local KEEPER_SCALE = 1.15
local KEEPER_HIP = 2.99 -- HumanoidRootPart above his feet at scale 1
local KEEPER_ANIMS = {
	diveLeft = "rbxassetid://84323766225978", -- to his own left = the shooter's right
	diveRight = "rbxassetid://129511784362306",
	catch = "rbxassetid://112172592284858", -- jumps up, catches against his chest
	cheer = "rbxassetid://120912938131488",
}
-- measured in a play test: clip time of the reach, and where his hands are then (root space, scale 1, X = his right)
local KEEPER_CLIPS: { [string]: { peak: number, hand: Vector3 } } = {
	diveLeft = { peak = 1.6, hand = Vector3.new(-3.4, -1.75, -1.0) },
	diveRight = { peak = 1.8, hand = Vector3.new(2.85, -1.7, -1.0) },
	catch = { peak = 1.1, hand = Vector3.new(0.4, 0.55, -2.0) },
}

local SANTA_RED = Color3.fromRGB(196, 22, 28)
local FUR = Color3.fromRGB(250, 250, 246)
local SKIN = Color3.fromRGB(240, 196, 160)
local BLACK = Color3.fromRGB(28, 28, 30)
local GOLD = Color3.fromRGB(240, 196, 60)
local GLOVE_GREEN = Color3.fromRGB(60, 170, 80)

local eventRemote = Remotes.event("PenaltyEvent")
local inputRemote = Remotes.event("PenaltyInput")

type Goal = {
	model: Model,
	mouth: Vector3, -- centre of the goal line at ground level
	d: Vector3, -- flat unit vector from the goal into the field
	r: Vector3, -- the shooter's right
	halfW: number, -- inner half width (studs)
	height: number, -- ground to the underside of the bar
	frame: CFrame, -- at the mouth: X = r, Y = up, Z = d
	netBack: BasePart?,
}

type Stat = { player: Player, name: string, shots: { string }, sd: { string }, goals: number }

type Segment = { Vector3 } -- { from, control, to, { duration, 0, 0 } } packed as a list for the remote

-- ── setup helpers ─────────────────────────────────────────────────────────

local function findGoal(): Goal?
	local map = workspace:FindFirstChild("ClubMap")
	local pitches = map and map:FindFirstChild("Pitches")
	if not pitches then
		return nil
	end
	for _, pref in PREFERRED do
		local pitch = pitches:FindFirstChild(pref[1])
		local model = pitch and pitch:FindFirstChild(pref[2])
		if not (model and model:IsA("Model")) then
			continue
		end
		local posts: { BasePart } = {}
		for _, c in model:GetChildren() do
			if c.Name == "Post" and c:IsA("BasePart") then
				table.insert(posts, c)
			end
		end
		local bar = model:FindFirstChild("Crossbar")
		local net = model:FindFirstChild("NetBack")
		if #posts < 2 or not (net and net:IsA("BasePart")) then
			continue
		end
		local a, b = posts[1], posts[2]
		local mid = (a.Position + b.Position) / 2
		local ground = a.Position.Y - a.Size.Y / 2
		local flat = (mid - net.Position) * Vector3.new(1, 0, 1)
		if flat.Magnitude < 0.1 then
			continue
		end
		local d = flat.Unit
		local r = (-d):Cross(UP)
		local thick = math.min(a.Size.X, a.Size.Z)
		local height = if bar and bar:IsA("BasePart")
			then (bar.Position.Y - bar.Size.Y / 2) - ground
			else a.Size.Y - thick
		local mouth = Vector3.new(mid.X, ground, mid.Z)
		return {
			model = model,
			mouth = mouth,
			d = d,
			r = r,
			halfW = (b.Position - a.Position).Magnitude / 2 - thick / 2,
			height = height,
			frame = CFrame.fromMatrix(mouth, r, UP),
			netBack = net,
		}
	end
	return nil
end

local function quiet(p: BasePart)
	p.Anchored = true
	p.CanCollide = false
	p.CanQuery = false
	p.CanTouch = false
	p.CastShadow = true
end

-- speech bubble above Santa's head ("Ho ho ho!")
local function speechBubble(head: BasePart): TextLabel
	local bb = Instance.new("BillboardGui")
	bb.Name = "Speech"
	bb.Size = UDim2.fromOffset(240, 64)
	bb.StudsOffsetWorldSpace = Vector3.new(0, 4.2, 0)
	bb.MaxDistance = 220
	bb.LightInfluence = 0
	bb.Parent = head
	local t = Instance.new("TextLabel")
	t.Size = UDim2.fromScale(1, 1)
	t.BackgroundColor3 = Color3.new(1, 1, 1)
	t.TextColor3 = Color3.fromRGB(150, 10, 34)
	t.Font = Enum.Font.GothamBlack
	t.TextScaled = true
	t.Text = "Ho ho ho! Kom maar op!"
	t.Parent = bb
	local pad = Instance.new("UIPadding")
	pad.PaddingLeft = UDim.new(0, 10)
	pad.PaddingRight = UDim.new(0, 10)
	pad.PaddingTop = UDim.new(0, 6)
	pad.PaddingBottom = UDim.new(0, 6)
	pad.Parent = t
	local corner = Instance.new("UICorner")
	corner.CornerRadius = UDim.new(0, 16)
	corner.Parent = t
	local stroke = Instance.new("UIStroke")
	stroke.Color = Color3.fromRGB(200, 16, 46)
	stroke.Thickness = 3
	stroke.ApplyStrokeMode = Enum.ApplyStrokeMode.Border
	stroke.Parent = t

	return t
end

-- Santa as plain anchored parts around an invisible Root at the pelvis (Model.PrimaryPart)
local function buildSanta(parent: Instance, home: CFrame): (Model, TextLabel)
	local m = Instance.new("Model")
	m.Name = "Kerstman"
	m.ModelStreamingMode = Enum.ModelStreamingMode.Atomic
	local root = Instance.new("Part")
	root.Name = "Root"
	root.Size = Vector3.new(1, 1, 1)
	root.Transparency = 1
	quiet(root)
	root.CastShadow = false
	root.CFrame = home
	root.Parent = m
	m.PrimaryPart = root

	local function add(
		name: string,
		shape: Enum.PartType,
		size: Vector3,
		offset: CFrame,
		color: Color3,
		mat: Enum.Material?
	): Part
		local p = Instance.new("Part")
		p.Name = name
		p.Shape = shape
		p.Size = size
		p.Color = color
		p.Material = mat or Enum.Material.SmoothPlastic
		quiet(p)
		p.CFrame = home * offset
		p.Parent = m
		return p
	end
	local BLOCK, BALL, CYL = Enum.PartType.Block, Enum.PartType.Ball, Enum.PartType.Cylinder
	local VERTICAL = CFrame.Angles(0, 0, math.rad(90)) -- cylinders lie along X; stand them up

	for _, s in { -1, 1 } do
		add("Leg", BLOCK, Vector3.new(0.95, 1.9, 0.95), CFrame.new(s * 0.55, -1.15, 0), SANTA_RED, Enum.Material.Fabric)
		add("Boot", BLOCK, Vector3.new(1.05, 0.6, 1.35), CFrame.new(s * 0.55, -2.3, 0.15), BLACK)
		add("BootCuff", BLOCK, Vector3.new(1.12, 0.25, 1.12), CFrame.new(s * 0.55, -1.95, 0), FUR, Enum.Material.Fabric)
		-- arm up and out, white cuff, green keeper glove
		local shoulder = Vector3.new(s * SHOULDER_X, SHOULDER_Y, 0)
		local dir = Vector3.new(s * math.sin(ARM_ANGLE), math.cos(ARM_ANGLE), 0)
		local tilt = CFrame.Angles(0, 0, -s * ARM_ANGLE)
		add(
			"Arm",
			BLOCK,
			Vector3.new(0.8, 2.1, 0.8),
			CFrame.new(shoulder + dir * 1.05) * tilt,
			SANTA_RED,
			Enum.Material.Fabric
		)
		add(
			"Cuff",
			BLOCK,
			Vector3.new(0.95, 0.35, 0.95),
			CFrame.new(shoulder + dir * 2.1) * tilt,
			FUR,
			Enum.Material.Fabric
		)
		add("Glove", BALL, Vector3.new(1.05, 1.05, 1.05), CFrame.new(shoulder + dir * GLOVE_AT), GLOVE_GREEN)
		add("Eye", BALL, Vector3.new(0.26, 0.26, 0.26), CFrame.new(s * 0.33, 3.72, 0.8), BLACK)
		add("Cheek", BALL, Vector3.new(0.4, 0.4, 0.4), CFrame.new(s * 0.52, 3.4, 0.66), Color3.fromRGB(236, 140, 130))
	end
	add("Body", BLOCK, Vector3.new(2.8, 2.6, 1.8), CFrame.new(0, 1.3, 0), SANTA_RED, Enum.Material.Fabric)
	add("Belly", BALL, Vector3.new(2.3, 2.3, 2.3), CFrame.new(0, 0.95, 0.35), SANTA_RED, Enum.Material.Fabric)
	add("FurHem", BLOCK, Vector3.new(2.95, 0.4, 1.95), CFrame.new(0, 0.02, 0), FUR, Enum.Material.Fabric)
	add("Belt", BLOCK, Vector3.new(2.9, 0.42, 2.0), CFrame.new(0, 0.6, 0.12), BLACK)
	add("Buckle", BLOCK, Vector3.new(0.7, 0.5, 0.12), CFrame.new(0, 0.6, 1.5), GOLD, Enum.Material.Metal)
	add("FurStrip", BLOCK, Vector3.new(0.45, 1.5, 0.1), CFrame.new(0, 1.85, 0.93), FUR, Enum.Material.Fabric)
	add("Head", BALL, Vector3.new(1.8, 1.8, 1.8), CFrame.new(0, 3.55, 0), SKIN)
	add("Beard", BALL, Vector3.new(1.75, 1.75, 1.75), CFrame.new(0, 2.95, 0.45), FUR, Enum.Material.Fabric)
	add("Moustache", BLOCK, Vector3.new(1.0, 0.25, 0.3), CFrame.new(0, 3.3, 0.86), FUR, Enum.Material.Fabric)
	add("Nose", BALL, Vector3.new(0.38, 0.38, 0.38), CFrame.new(0, 3.5, 0.9), Color3.fromRGB(230, 120, 110))
	add("HatFur", CYL, Vector3.new(0.45, 2.0, 2.0), CFrame.new(0, 4.35, 0) * VERTICAL, FUR, Enum.Material.Fabric)
	add(
		"Hat",
		CYL,
		Vector3.new(0.7, 1.65, 1.65),
		CFrame.new(0, 4.85, -0.05) * VERTICAL,
		SANTA_RED,
		Enum.Material.Fabric
	)
	add(
		"Hat",
		CYL,
		Vector3.new(0.6, 1.15, 1.15),
		CFrame.new(0.15, 5.4, -0.15) * CFrame.Angles(0, 0, math.rad(-12)) * VERTICAL,
		SANTA_RED,
		Enum.Material.Fabric
	)
	add(
		"Hat",
		CYL,
		Vector3.new(0.5, 0.7, 0.7),
		CFrame.new(0.45, 5.8, -0.25) * CFrame.Angles(0, 0, math.rad(-35)) * VERTICAL,
		SANTA_RED,
		Enum.Material.Fabric
	)
	add("PomPom", BALL, Vector3.new(0.6, 0.6, 0.6), CFrame.new(0.85, 5.75, -0.3), FUR, Enum.Material.Fabric)

	m.Parent = parent
	return m, speechBubble(m:FindFirstChild("Head") :: BasePart)
end

-- the stored detailed keeper with his root at `home`; also returns root -> model pivot (PivotTo takes pivots);
-- nil when the asset is missing or broken
local function loadKeeper(parent: Instance, home: CFrame): (Model?, TextLabel?, CFrame)
	local ServerStorage = game:GetService("ServerStorage")
	local assets = ServerStorage:FindFirstChild("Assets")
	local src = assets and assets:FindFirstChild("SantaKeeper")
	local hum = src and src:FindFirstChildWhichIsA("Humanoid", true)
	if not (src and hum and hum.Parent and hum.Parent:IsA("Model")) then
		return nil, nil, CFrame.identity
	end
	local rig = (hum.Parent :: Model):Clone()
	local hrp = rig:FindFirstChild("HumanoidRootPart")
	local head = rig:FindFirstChild("Head")
	if not (hrp and hrp:IsA("BasePart") and head and head:IsA("BasePart")) then
		rig:Destroy()
		return nil, nil, CFrame.identity
	end
	rig.Name = "Kerstman"
	rig.PrimaryPart = hrp
	rig.ModelStreamingMode = Enum.ModelStreamingMode.Atomic
	for _, d in rig:GetDescendants() do
		if d:IsA("LuaSourceContainer") then
			d:Destroy()
		elseif d:IsA("BasePart") then
			-- only the root is anchored; the limbs hang on the rig's kinematic joints so the clips can move them
			d.Anchored = d == hrp
			d.CanCollide = false
			d.CanTouch = false
			d.CanQuery = false
		end
	end
	local h = rig:FindFirstChildOfClass("Humanoid") :: Humanoid
	h.DisplayDistanceType = Enum.HumanoidDisplayDistanceType.None
	h.HealthDisplayType = Enum.HumanoidHealthDisplayType.AlwaysOff
	if not h:FindFirstChildOfClass("Animator") then
		Instance.new("Animator").Parent = h
	end
	rig:ScaleTo(rig:GetScale() * KEEPER_SCALE)
	local toPivot = hrp.CFrame:ToObjectSpace(rig:GetPivot()) -- this rig's pivot sits at his feet
	rig:PivotTo(home * toPivot)
	rig.Parent = parent
	local speech = speechBubble(head)
	speech.Parent.StudsOffsetWorldSpace = Vector3.new(0, 2.6, 0)
	return rig, speech, toPivot
end

local function buildBall(parent: Instance, cf: CFrame): Part
	local ball = Instance.new("Part")
	ball.Name = "Bal"
	ball.Shape = Enum.PartType.Ball
	ball.Size = Vector3.new(BALL_SIZE, BALL_SIZE, BALL_SIZE)
	ball.Color = Color3.new(1, 1, 1)
	ball.Material = Enum.Material.SmoothPlastic
	quiet(ball)
	ball.CFrame = cf
	-- a red band so the spin is visible
	local band = Instance.new("Part")
	band.Name = "Band"
	band.Shape = Enum.PartType.Cylinder
	band.Size = Vector3.new(0.35, BALL_SIZE + 0.04, BALL_SIZE + 0.04)
	band.Color = Color3.fromRGB(200, 16, 46)
	band.Material = Enum.Material.SmoothPlastic
	band.CFrame = cf
	band.Anchored = false
	band.CanCollide = false
	band.CanQuery = false
	band.CanTouch = false
	band.Massless = true
	band.Parent = ball
	local weld = Instance.new("WeldConstraint")
	weld.Part0 = ball
	weld.Part1 = band
	weld.Parent = ball
	local a0 = Instance.new("Attachment")
	a0.Position = Vector3.new(0, 0.45, 0)
	a0.Parent = ball
	local a1 = Instance.new("Attachment")
	a1.Position = Vector3.new(0, -0.45, 0)
	a1.Parent = ball
	local trail = Instance.new("Trail")
	trail.Attachment0 = a0
	trail.Attachment1 = a1
	trail.Lifetime = 0.25
	trail.Color = ColorSequence.new(Color3.new(1, 1, 1), Color3.fromRGB(200, 16, 46))
	trail.Transparency = NumberSequence.new(0.2, 1)
	trail.LightEmission = 0.4
	trail.FaceCamera = true
	trail.Enabled = false
	trail.Parent = ball
	ball.Parent = parent
	return ball
end

local function buildConfetti(parent: Instance, cf: CFrame, width: number): Part
	local p = Instance.new("Part")
	p.Name = "Confetti"
	p.Size = Vector3.new(width, 0.2, 2)
	p.Transparency = 1
	quiet(p)
	p.CastShadow = false
	p.CFrame = cf
	local e = Instance.new("ParticleEmitter")
	e.Rate = 0
	e.Lifetime = NumberRange.new(1.6, 2.6)
	e.Speed = NumberRange.new(14, 26)
	e.SpreadAngle = Vector2.new(35, 35)
	e.EmissionDirection = Enum.NormalId.Top
	e.Acceleration = Vector3.new(0, -22, 0)
	e.Drag = 1.2
	e.Rotation = NumberRange.new(0, 360)
	e.RotSpeed = NumberRange.new(-260, 260)
	e.Size = NumberSequence.new(0.45)
	e.LightEmission = 0.3
	e.Color = ColorSequence.new({
		ColorSequenceKeypoint.new(0, Color3.fromRGB(200, 16, 46)),
		ColorSequenceKeypoint.new(0.33, Color3.new(1, 1, 1)),
		ColorSequenceKeypoint.new(0.66, Color3.fromRGB(255, 200, 60)),
		ColorSequenceKeypoint.new(1, Color3.fromRGB(46, 160, 80)),
	})
	e.Shape = Enum.ParticleEmitterShape.Box
	e.Parent = p
	p.Parent = parent
	return p
end

local function rootOf(p: Player): BasePart?
	local char = p.Character
	local hrp = char and char:FindFirstChild("HumanoidRootPart")
	return if hrp and hrp:IsA("BasePart") then hrp else nil
end

local function standHeight(p: Player): number
	local char = p.Character
	local hum = char and char:FindFirstChildOfClass("Humanoid")
	local hrp = rootOf(p)
	if hum and hrp then
		return hum.HipHeight + hrp.Size.Y / 2
	end
	return 3
end

-- quadratic Bézier segment: from, control, to, duration
local function seg(a: Vector3, c: Vector3, b: Vector3, dur: number): Segment
	return { a, c, b, Vector3.new(dur, 0, 0) }
end

local function nameOf(p: Player): string
	return p.DisplayName
end

-- ── the mode ──────────────────────────────────────────────────────────────

local Mode = {}
Mode.id = "penalty"
Mode.name = "Penalty's tegen de Kerstman"
Mode.description = "Schiet de bal langs de Kerstman! Wie scoort het vaakst?"
Mode.icon = "🎅"
Mode.minPlayers = 1
Mode.maxPlayers = 6
Mode.maxDuration = 480
Mode.order = 20

-- per-run state, so onPlayerLeft and the input remote can see it
local run: {
	shooter: Player?,
	waiting: boolean,
	shot: { u: number, v: number, p: number }?,
	anchored: { [Player]: boolean },
}? =
	nil

inputRemote.OnServerEvent:Connect(function(p: Player, action: any, u: any, v: any, power: any)
	local r = run
	if not r or action ~= "shoot" or r.shooter ~= p or not r.waiting then
		return
	end
	if type(u) ~= "number" or type(v) ~= "number" or type(power) ~= "number" then
		return
	end
	if u ~= u or v ~= v or power ~= power then -- NaN
		return
	end
	r.waiting = false
	r.shot = {
		u = math.clamp(u, -U_MAX, U_MAX),
		v = math.clamp(v, V_MIN, V_MAX),
		p = math.clamp(power, 0, 1),
	}
end)

function Mode.start(ctx: any)
	local goal = findGoal()
	if not goal then
		ctx.endMode("Er is geen doel gevonden op veld 2 of 3, sorry!")
		return
	end
	local g = goal :: Goal
	local state = {
		shooter = nil :: Player?,
		waiting = false,
		shot = nil :: { u: number, v: number, p: number }?,
		anchored = {} :: { [Player]: boolean },
	}
	run = state
	ctx.janitor:add(function()
		if run == state then
			run = nil
		end
		for p in state.anchored do
			local hrp = rootOf(p)
			if hrp then
				hrp.Anchored = false
			end
		end
		eventRemote:FireAllClients("done", {})
	end)

	-- the arena: Santa, the ball, confetti over the goal
	local folder = ctx.janitor:add(Instance.new("Folder"))
	folder.Name = "PenaltyArena"
	folder.Parent = workspace
	local spot = g.mouth + g.d * SPOT_DISTANCE
	local ballHome = CFrame.new(spot + UP * (BALL_SIZE / 2 + 0.02))
	-- the detailed keeper faces the shooter: his root turned half round in the goal frame
	local rootHome = g.frame * CFrame.new(0, KEEPER_HIP * KEEPER_SCALE, SANTA_Z) * CFrame.Angles(0, math.pi, 0)
	local rig, rigSpeech, toPivot = loadKeeper(folder, rootHome)
	local santaHome = rootHome * toPivot -- clients move him with PivotTo, so everything sent is a pivot
	local detailed = rig ~= nil
	local santa: Model, speech: TextLabel
	if rig and rigSpeech then
		santa, speech = rig, rigSpeech
	else
		santaHome = g.frame * CFrame.new(0, PELVIS, SANTA_Z)
		santa, speech = buildSanta(folder, santaHome)
	end
	local ball = buildBall(folder, ballHome)
	local confetti = buildConfetti(folder, g.frame * CFrame.new(0, g.height + 0.6, -1), g.halfW * 2)
	-- straight behind the ball (the shooter waits off to its left), high enough to look over the run-up
	local camCF = CFrame.lookAt(spot + g.d * 13 + g.r * 3 + UP * 7.5, g.mouth + UP * (g.height * 0.4))

	local function say(text: string)
		speech.Text = text
	end

	-- scores
	local order: { Player } = table.clone(ctx.participants)
	local stats: { [Player]: Stat } = {}
	for _, p in order do
		stats[p] = { player = p, name = nameOf(p), shots = {}, sd = {}, goals = 0 }
	end
	local solo = #order == 1

	local function inGame(p: Player): boolean
		return p.Parent ~= nil and ctx.isParticipant(p)
	end

	local function board(): { any }
		local list = {}
		for _, p in order do
			local s = stats[p]
			table.insert(list, {
				name = s.name,
				userId = p.UserId,
				shots = s.shots,
				sd = s.sd,
				goals = s.goals,
				left = not inGame(p),
			})
		end
		return list
	end

	local function statusLine(label: string)
		if solo then
			local s = stats[order[1]]
			ctx.setStatus(string.format("%s  •  %d goal%s", label, s.goals, if s.goals == 1 then "" else "s"))
			return
		end
		local list = {}
		for _, p in order do
			if inGame(p) then
				table.insert(list, stats[p])
			end
		end
		table.sort(list, function(a, b)
			return a.goals > b.goals
		end)
		local parts = {}
		for i = 1, math.min(3, #list) do
			table.insert(parts, string.format("%s %d", list[i].name, list[i].goals))
		end
		ctx.setStatus(label .. "  •  " .. table.concat(parts, "  -  "))
	end

	-- put the shooter behind the ball and everyone else in a row at the side of the box, held still
	local function placeAll(shooter: Player?)
		local waitingIndex = 0
		for _, p in ctx.participants do
			local hrp = rootOf(p)
			if not hrp then
				continue
			end
			local h = standHeight(p)
			local cf
			if p == shooter then
				local pos = spot + g.d * 5.5 - g.r * 4 + UP * h -- off to the left, so the camera sees past him
				cf = CFrame.lookAt(pos, spot + UP * h)
			else
				waitingIndex += 1
				local pos = spot + g.r * (14 + waitingIndex * 4) + g.d * 2 + UP * h
				local look = (g.mouth + UP * h - pos) * Vector3.new(1, 0, 1)
				cf = CFrame.lookAt(pos, pos + look.Unit)
			end
			hrp.Anchored = true
			state.anchored[p] = true
			(hrp.Parent :: Model):PivotTo(cf)
		end
	end

	for _, p in ctx.participants do
		pcall(function()
			p:RequestStreamAroundAsync(spot, 4)
		end)
	end
	placeAll(nil)
	ctx.announce(
		if solo
			then "De Kerstman staat op doel! Schiet 5 penalty's en scoor er zoveel mogelijk!"
			else "De Kerstman staat op doel! Iedereen schiet 5 penalty's. Wie scoort het vaakst?"
	)
	statusLine("Klaar voor de eerste penalty...")
	say("Ho ho ho! Kom maar op!")
	task.wait(3)

	-- one penalty; returns true for a goal
	local function takeShot(p: Player, round: number, sudden: boolean): boolean?
		if not ctx.active() or not inGame(p) then
			return nil
		end
		local s = stats[p]
		local skill = SKILL[math.min(round, #SKILL)]
		state.shooter = p
		state.shot = nil
		placeAll(p)
		local label = if sudden
			then string.format("Sudden death  •  %s schiet", s.name)
			elseif solo then string.format("Penalty %d van %d", round, SHOTS)
			else string.format("Ronde %d/%d  •  %s schiet", round, SHOTS, s.name)
		statusLine(label)
		say(
			if sudden
				then "Sudden death! Spannend, ho ho!"
				elseif round == SHOTS then "Laatste penalty... ik let goed op!"
				elseif round >= 3 then "Ik word steeds beter! Ho ho!"
				else "Ho ho ho! Kom maar op!"
		)
		eventRemote:FireAllClients("turn", {
			shooterId = p.UserId,
			shooterName = s.name,
			round = round,
			shots = SHOTS,
			sudden = sudden,
			solo = solo,
			mouth = g.mouth,
			r = g.r,
			d = g.d,
			halfW = g.halfW,
			height = g.height,
			uMax = U_MAX,
			vMin = V_MIN,
			vMax = V_MAX,
			green = Vector3.new(GREEN_LOW, GREEN_HIGH, OVER_POWER),
			camera = camCF,
			ball = ball,
			ballHome = ballHome,
			santa = santa,
			santaHome = santaHome,
			timeout = AIM_TIMEOUT,
			board = board(),
		})

		-- wait for the shooter's aim + power
		state.waiting = true
		local deadline = os.clock() + AIM_TIMEOUT
		while state.waiting and ctx.active() and inGame(p) and os.clock() < deadline do
			task.wait(0.1)
		end
		state.waiting = false
		if not ctx.active() then
			return nil
		end
		if not inGame(p) then
			return nil
		end
		local shot = state.shot
		if not shot then
			ctx.tell(p, "Te laat! De bal wordt voor je geschoten.")
			shot = { u = (math.random() * 2 - 1) * 0.7, v = 0.3 + math.random() * 0.4, p = 0.65 }
		end
		local sh = shot :: { u: number, v: number, p: number }

		-- short run-up
		local hrp = rootOf(p)
		if hrp and hrp.Anchored then
			local h = standHeight(p)
			local foot = spot + g.d * 1.6 - g.r * 2 + UP * h
			local to = CFrame.lookAt(foot, foot - g.d)
			TweenService
				:Create(hrp, TweenInfo.new(0.35, Enum.EasingStyle.Quad, Enum.EasingDirection.In), { CFrame = to })
				:Play()
			task.wait(0.35)
		end

		-- Santa's guess and the outcome
		local u, v, power = sh.u, sh.v, sh.p
		local zone = if u < -0.33 then -1 elseif u > 0.33 then 1 else 0
		local guess: number
		if math.random() < skill then
			guess = zone
		else
			local options, weights = {}, {}
			for _, z in { -1, 0, 1 } do
				if z ~= zone then
					table.insert(options, z)
					table.insert(weights, if z == 0 then 0.25 else 0.5)
				end
			end
			local pick = math.random() * (weights[1] + weights[2])
			guess = if pick < weights[1] then options[1] else options[2]
		end
		local outcome: string
		if power > OVER_POWER and v > 0.55 then
			outcome = "over"
		elseif guess == zone then
			local chance = 0.8 + (skill - 0.3) * 0.5
			if math.abs(u) > 0.7 then
				chance -= 0.3
			end
			if v > 0.65 then
				chance -= 0.2
			end
			if power >= GREEN_LOW and power <= GREEN_HIGH then
				chance -= 0.15
			elseif power < 0.3 then
				chance += 0.25
			end
			outcome = if math.random() < math.clamp(chance, 0.1, 0.92) then "save" else "goal"
		else
			outcome = if power < 0.2 and math.random() < 0.5 then "save" else "goal"
		end

		-- the ball path and Santa's dive (all in the goal frame: X = right, Y = up, Z = into the field)
		local F = g.frame
		local function W(x: number, y: number, z: number): Vector3
			return F * Vector3.new(x, y, z)
		end
		local x = u * g.halfW
		local y = math.max(v * g.height, BALL_SIZE / 2)
		local start = ballHome.Position
		local flight = 1.05 - 0.5 * power
		local arc = 1.2 + (1 - power) * 3
		local function arcTo(target: Vector3, dur: number): Segment
			return seg(start, (start + target) / 2 + UP * arc, target, dur)
		end
		local segments: { Segment } = {}
		local santaTarget: CFrame
		local side = if x >= 0 then 1 else -1

		-- Santa's pose when the ball arrives, the point where his hands are then, and the clip that gets him there
		local function dive(tx: number, ty: number, sgn: number): (CFrame, Vector3, string?)
			if detailed then
				local clip = if sgn > 0 then "diveLeft" elseif sgn < 0 then "diveRight" else "catch"
				local h = KEEPER_CLIPS[clip].hand * KEEPER_SCALE
				local hand = Vector3.new(-h.X, h.Y, -h.Z) -- root space -> goal frame (he is turned half round)
				local hip = KEEPER_HIP * KEEPER_SCALE
				local rootX = tx - hand.X
				local rootY = math.clamp(ty - hand.Y, if sgn == 0 then hip else hip * 0.95, g.height + 1.5)
				local cf = F * CFrame.new(rootX, rootY, SANTA_Z) * CFrame.Angles(0, math.pi, 0) * toPivot
				return cf, W(rootX + hand.X, rootY + hand.Y, SANTA_Z + hand.Z), clip
			end
			if sgn == 0 then
				local rootY = math.clamp(ty - 1.3, PELVIS, PELVIS + 1.2)
				return F * CFrame.new(tx, rootY, SANTA_Z), W(tx, rootY + 1.3, SANTA_Z + 1.1), nil
			end
			local h = math.clamp(ty * 0.45 + 1.2, 1.5, PELVIS)
			local c = math.clamp((ty - h) / GLOVE_R, -0.4, 1)
			local phi = math.acos(c)
			local theta = phi - GLOVE_ALPHA
			local xr = tx - sgn * GLOVE_R * math.sin(phi)
			return F * CFrame.new(xr, h, SANTA_Z) * CFrame.Angles(0, 0, -sgn * theta), W(tx, ty, SANTA_Z), nil
		end
		local santaClip: string?

		if outcome == "save" then
			if zone == 0 and math.abs(x) < 2.5 then
				-- straight at him: he catches it against his chest, then lets it drop
				local hit
				santaTarget, hit, santaClip = dive(x, y, 0)
				table.insert(segments, arcTo(hit, flight))
				local drop = W(x * 0.5, BALL_SIZE / 2, SANTA_Z + 5)
				table.insert(segments, seg(hit, (hit + drop) / 2 + UP * 1.5, drop, 0.5))
			else
				local hit
				santaTarget, hit, santaClip = dive(x, y, side)
				table.insert(segments, arcTo(hit, flight))
				local away = W(x + side * 6, BALL_SIZE / 2, SANTA_Z + 9)
				table.insert(segments, seg(hit, (hit + away) / 2 + UP * 3.5, away, 0.6))
			end
		else
			-- Santa goes the wrong way, or the right way but just too late
			local _reach: Vector3
			if guess == zone and outcome == "goal" then
				santaTarget, _reach, santaClip = dive(x - side * 2.8, math.max(y - 1.1, 1), side)
			elseif guess == 0 then
				santaTarget, _reach, santaClip = dive(0, 4.5, 0)
			else
				santaTarget, _reach, santaClip = dive(guess * g.halfW * 0.6, 3.2, guess)
			end
			if outcome == "goal" then
				local line = W(x, y, 0)
				table.insert(segments, arcTo(line, flight))
				local net = W(x * 0.95, math.max(y * 0.9, BALL_SIZE / 2), -2.6)
				table.insert(segments, seg(line, (line + net) / 2, net, 0.12))
				local floor = W(x * 0.95, BALL_SIZE / 2, -2.4)
				table.insert(segments, seg(net, (net + floor) / 2, floor, 0.35))
			else -- over the bar
				local high = W(x, g.height + 2.5, 0)
				table.insert(segments, arcTo(high, flight))
				local behind = W(x * 1.1, BALL_SIZE / 2, -14)
				table.insert(segments, seg(high, (high + behind) / 2 + UP * 1.5, behind, 0.5))
			end
		end

		local scored = outcome == "goal"
		local mark = if scored then "G" else "M"
		if sudden then
			table.insert(s.sd, mark)
		else
			table.insert(s.shots, mark)
		end
		if scored then
			s.goals += 1
		end
		local text = if outcome == "goal"
			then "GOAL!"
			elseif outcome == "save" then "Gered door de Kerstman!\nHo ho ho!"
			else "Over! Net te hard geschoten..."
		eventRemote:FireAllClients("kick", {
			shooterId = p.UserId,
			shooterName = s.name,
			outcome = outcome,
			text = text,
			segments = segments,
			flight = flight,
			ball = ball,
			ballHome = ballHome,
			santa = santa,
			santaHome = santaHome,
			santaTarget = santaTarget,
			santaAnim = if santaClip then KEEPER_ANIMS[santaClip] else nil,
			santaPeak = if santaClip then KEEPER_CLIPS[santaClip].peak else nil,
			santaCheer = if detailed and outcome == "save" then KEEPER_ANIMS.cheer else nil,
			netBack = g.netBack,
			confetti = confetti,
			goalDir = g.d,
			board = board(),
		})

		task.wait(flight)
		if not ctx.active() then
			return nil
		end
		if scored then
			say(if math.random() < 0.5 then "Oei! Wat een knal!" else "Ho ho... die zat!")
			if inGame(p) then
				ctx.award(p, GOAL_COINS)
			end
		elseif outcome == "save" then
			say("Ho ho ho! Gered!")
		else
			say("Ho ho, die gaat over!")
		end
		-- the shooter steps back
		local back = rootOf(p)
		if back and back.Anchored then
			local h = standHeight(p)
			local pos = spot + g.d * 5.5 - g.r * 4 + UP * h
			back.CFrame = CFrame.lookAt(pos, spot + UP * h)
		end
		local label2 = if solo
			then string.format("Penalty %d van %d", math.min(round, SHOTS), SHOTS)
			else string.format("Ronde %d/%d", math.min(round, SHOTS), SHOTS)
		statusLine(if sudden then "Sudden death" else label2)
		task.wait(2.6)
		return scored
	end

	-- 5 rounds: everyone shoots once per round
	for round = 1, SHOTS do
		if round == 3 then
			ctx.announce("De Kerstman wordt steeds beter... blijf goed mikken!")
		end
		for _, p in order do
			takeShot(p, round, false)
			if not ctx.active() then
				return
			end
		end
	end

	-- sudden death between the tied leaders
	local function leaders(): { Player }
		local best = -1
		local list = {}
		for _, p in order do
			if inGame(p) then
				local gls = stats[p].goals
				if gls > best then
					best = gls
					list = { p }
				elseif gls == best then
					table.insert(list, p)
				end
			end
		end
		return list
	end
	local winners = leaders()
	local suddenWinner = false
	if not solo and #winners > 1 then
		local names = {}
		for _, p in winners do
			table.insert(names, stats[p].name)
		end
		ctx.announce("Gelijkspel! Sudden death tussen " .. table.concat(names, " en ") .. "!")
		task.wait(2.5)
		for sdRound = 1, SUDDEN_DEATH_MAX do
			local scorers = {}
			for _, p in winners do
				if takeShot(p, SHOTS + sdRound, true) then
					table.insert(scorers, p)
				end
				if not ctx.active() then
					return
				end
			end
			local still = {}
			for _, p in winners do
				if inGame(p) then
					table.insert(still, p)
				end
			end
			winners = still
			if #scorers > 0 then
				local stillScorers = {}
				for _, p in scorers do
					if inGame(p) then
						table.insert(stillScorers, p)
					end
				end
				if #stillScorers > 0 then
					winners = stillScorers -- whoever missed is out
				end
			end
			if #winners <= 1 then
				break
			end
		end
		suddenWinner = #winners == 1
	end

	-- coins + results
	local lines = {}
	local perfect: { [Player]: boolean } = {}
	for _, p in order do
		local s = stats[p]
		local regular = 0
		for _, m in s.shots do
			if m == "G" then
				regular += 1
			end
		end
		if regular == SHOTS and inGame(p) then
			perfect[p] = true
			ctx.award(p, PERFECT_BONUS)
		end
	end
	local function balls(s: Stat): string
		local out = {}
		for _, m in s.shots do
			table.insert(out, if m == "G" then "⚽" else "❌")
		end
		return table.concat(out)
	end
	if solo then
		local p = order[1]
		local s = stats[p]
		table.insert(lines, string.format("Je scoorde %d van de %d!  %s", s.goals, SHOTS, balls(s)))
		if perfect[p] then
			table.insert(lines, string.format("PERFECT! Alle 5 raak! Bonus +%d", PERFECT_BONUS))
		elseif s.goals >= 3 then
			table.insert(lines, "Knap gedaan! De Kerstman zweet ervan. Ho ho ho!")
		else
			table.insert(lines, "De Kerstman was goed op dreef. Probeer het nog eens!")
		end
	else
		local winnerSet: { [Player]: boolean } = {}
		for _, p in winners do
			winnerSet[p] = true
			ctx.award(p, if #winners == 1 then WIN_BONUS else math.floor(WIN_BONUS / 2))
		end
		local ranked = table.clone(order)
		table.sort(ranked, function(a, b)
			if winnerSet[a] ~= winnerSet[b] then
				return winnerSet[a] == true
			end
			return stats[a].goals > stats[b].goals
		end)
		for i, p in ranked do
			local s = stats[p]
			local tag = if not inGame(p) then "  (gestopt)" elseif perfect[p] then "  PERFECT!" else ""
			table.insert(
				lines,
				string.format(
					"%s %s  %d goals  %s%s",
					MEDALS[i] or (tostring(i) .. "."),
					s.name,
					s.goals,
					balls(s),
					tag
				)
			)
		end
		if #winners == 1 then
			local w = stats[winners[1]].name
			table.insert(
				lines,
				if suddenWinner
					then w .. " wint na sudden death! (+" .. WIN_BONUS .. ")"
					else w .. " wint! (+" .. WIN_BONUS .. ")"
			)
		elseif #winners > 1 then
			table.insert(lines, "Gedeelde winst! Iedereen bovenaan krijgt een bonus.")
		end
	end
	state.shooter = nil
	say("Ho ho ho! Goed gespeeld allemaal!")
	statusLine("Afgelopen!")
	task.wait(1.5)
	ctx.endMode(table.concat(lines, "\n"))
end

function Mode.stop(_ctx: any)
	-- arena, anchors and the clients' camera are cleaned up through the janitor
end

function Mode.onPlayerLeft(_ctx: any, p: Player)
	local r = run
	if not r then
		return
	end
	if r.anchored[p] then
		r.anchored[p] = nil
		local hrp = rootOf(p)
		if hrp then
			hrp.Anchored = false
		end
	end
	if r.shooter == p then
		r.waiting = false -- the turn loop notices and moves on
	end
	if p.Parent then
		eventRemote:FireClient(p, "done", {})
	end
end

return Mode
