--!strict
-- SVC Obby: a football + Christmas obstacle course floating high above the club (Workspace.SVCObby).
--
-- The course is a wide, gently turning loop of floating turf islands. 28 stages, each from one round
-- "Stage N" checkpoint pad to the next, getting harder as they climb from BASE_Y to the golden trophy platform
-- (checkpoint 29 = finish). On the ground a glowing launch pad in front of the clubhouse sends you up.
--
-- Only geometry and data here. Behaviour lives elsewhere and finds things through tags/attributes
-- (Shared.ObbyShared):
--   * Server.Obby: checkpoints + fall plane + respawns, moving dug-outs/sleighs (PrismaticConstraint servos),
--     rolling footballs, network ownership of the spinning candy canes / centre circle (HingeConstraint motors)
--   * Client.Obby: red-card touches, sliding red cards and blinking lights (animated from the server clock, so
--     every player sees the same thing), slippery ice, the HUD
-- Moving platforms are real physics assemblies held by constraints, so they carry players along.
--
-- Local stage frame F: origin on top of a checkpoint pad's centre, -Z towards the next pad, +Y up. A stage's
-- obstacles fill z = z0 (edge of this pad) .. z1 (edge of the next pad); the next pad's top is `rise` higher.

local CollectionService = game:GetService("CollectionService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Geo = require(script.Parent.Geo)
local ObbyShared = require(ReplicatedStorage:FindFirstChild("Shared"):FindFirstChild("ObbyShared") :: ModuleScript)

local Obby = {}

local BASE_Y = 440 -- top of the start pad
local LOOP = math.rad(330) -- how far the course turns from start to finish
local PAD_HALF = 8 -- checkpoint pads are 16 studs across
local START_HALF = 12
local FINISH_HALF = 16

local TURF = ObbyShared.TURF
local TURF_LIGHT = ObbyShared.TURF_LIGHT
local RED = Color3.fromRGB(200, 16, 46)
local WHITE = Color3.fromRGB(248, 248, 250)
local NAVY = Color3.fromRGB(20, 28, 56)
local GOLD = Color3.fromRGB(255, 200, 60)
local GREEN = Color3.fromRGB(34, 120, 60)
local BLUE = Color3.fromRGB(60, 130, 220)
local PURPLE = Color3.fromRGB(140, 70, 190)
local DIRT = Color3.fromRGB(112, 82, 56)
local ROCK = Color3.fromRGB(92, 84, 78)
local ICE = Color3.fromRGB(185, 228, 252)
local BRICK = Color3.fromRGB(150, 70, 52)
local BRICK_LIGHT = Color3.fromRGB(176, 104, 80)
local METAL = Color3.fromRGB(170, 176, 182)
local CARD = Color3.fromRGB(228, 22, 40)
local PERSPEX = Color3.fromRGB(190, 215, 235)
local BULBS = {
	Color3.fromRGB(255, 70, 70),
	Color3.fromRGB(255, 210, 60),
	Color3.fromRGB(80, 170, 255),
	Color3.fromRGB(90, 220, 110),
	Color3.fromRGB(255, 120, 220),
	Color3.fromRGB(255, 150, 50),
}
local PRESENTS = { RED, GREEN, GOLD, BLUE, PURPLE, WHITE }
local SLIPPERY = PhysicalProperties.new(0.9, 0.02, 0, 100, 1)

type Stage = {
	F: CFrame,
	z0: number,
	z1: number,
	gap: number,
	rise: number,
	at: (x: number, y: number, z: number) -> CFrame,
}

type Spec = { title: string, gap: number, rise: number, build: (s: Stage) -> () }

-- ── part helpers ──────────────────────────────────────────────────────────

local cur: Instance -- the model new parts go into

local function P(name: string, size: Vector3, cf: CFrame, color: Color3, mat: Enum.Material?): Part
	return Geo.part(cur, name, size, cf, color, mat)
end

local function deco<T>(p: T): T
	local bp = p :: any
	bp.CanCollide = false
	bp.CanQuery = false
	bp.CanTouch = false
	bp.CastShadow = false
	return p
end

-- cylinder standing up (axis = cf's Y), diameter d, height h, centred at cf
local function disc(name: string, d: number, h: number, cf: CFrame, color: Color3, mat: Enum.Material?): Part
	local p = P(name, Vector3.new(h, d, d), cf * CFrame.Angles(0, 0, math.rad(90)), color, mat)
	p.Shape = Enum.PartType.Cylinder
	return p
end

local function ball(name: string, d: number, cf: CFrame, color: Color3, mat: Enum.Material?): Part
	local p = P(name, Vector3.new(d, d, d), cf, color, mat)
	p.Shape = Enum.PartType.Ball
	return p
end

local function slippery(p: BasePart): BasePart
	p.Material = Enum.Material.Ice
	p.CustomPhysicalProperties = SLIPPERY
	return p
end

local function sub(name: string): Model
	local m = Geo.model(cur, name)
	cur = m
	return m
end

-- a floating chunk of pitch: turf on top (its top face at `top`), soil under it, optional white lines
local function chunk(top: CFrame, sx: number, sz: number, color: Color3?, lines: boolean?): Part
	local t = P("Gras", Vector3.new(sx, 2, sz), top * CFrame.new(0, -1, 0), color or TURF, Enum.Material.Grass)
	deco(P("Grond", Vector3.new(sx * 0.8, 2.5, sz * 0.8), top * CFrame.new(0, -3.25, 0), DIRT, Enum.Material.Ground))
	if lines then
		for _, s in { -1, 1 } do
			deco(P("Lijn", Vector3.new(0.45, 0.1, sz - 1), top * CFrame.new(s * (sx / 2 - 0.6), 0.05, 0), WHITE))
			deco(P("Lijn", Vector3.new(sx - 1, 0.1, 0.45), top * CFrame.new(0, 0.05, s * (sz / 2 - 0.6)), WHITE))
		end
	end
	return t
end

-- a round chunk of pitch with a white circle line; returns the turf disc
local function roundChunk(top: CFrame, d: number, ring: Color3?): Part
	local t = disc("Gras", d, 2, top * CFrame.new(0, -1, 0), TURF, Enum.Material.Grass)
	deco(disc("Grond", d * 0.8, 2.5, top * CFrame.new(0, -3.25, 0), DIRT, Enum.Material.Ground))
	if d >= 12 then
		deco(disc("Rots", d * 0.45, 3, top * CFrame.new(0, -6, 0), ROCK, Enum.Material.Slate))
	end
	deco(disc("Cirkel", d - 1.2, 0.1, top * CFrame.new(0, 0.05, 0), ring or WHITE))
	deco(disc("Binnen", d - 2.2, 0.12, top * CFrame.new(0, 0.06, 0), TURF, Enum.Material.Grass))
	return t
end

local function present(cf: CFrame, size: Vector3, color: Color3, ribbon: Color3): Part
	local b = P("Cadeau", size, cf, color)
	deco(P("Lint", Vector3.new(size.X + 0.06, size.Y + 0.06, 0.7), cf, ribbon))
	deco(P("Lint", Vector3.new(0.7, size.Y + 0.06, size.Z + 0.06), cf, ribbon))
	return b
end

-- white goal frame standing on `base` (posts + crossbar), opening w wide and h high
local function goalFrame(base: CFrame, w: number, h: number, solid: boolean)
	for _, s in { -1, 1 } do
		local post = P("Paal", Vector3.new(0.8, h, 0.8), base * CFrame.new(s * (w / 2 + 0.4), h / 2, 0), WHITE)
		post.Material = Enum.Material.Metal
		if not solid then
			deco(post)
		end
	end
	local bar = P("Lat", Vector3.new(w + 1.6, 0.8, 0.8), base * CFrame.new(0, h + 0.4, 0), WHITE, Enum.Material.Metal)
	if not solid then
		deco(bar)
	end
end

-- a red card: touching it sends you back to your checkpoint
local function card(cf: CFrame, size: Vector3): Part
	local c = P("RodeKaart", size, cf, CARD)
	c.CanCollide = false
	c.CastShadow = false
	CollectionService:AddTag(c, ObbyShared.TAG_KILL)
	return c
end

local function weld(root: BasePart, p: BasePart)
	p.Anchored = false
	p.Massless = true
	local w = Instance.new("WeldConstraint")
	w.Part0 = root
	w.Part1 = p
	w.Parent = p
end

local function hiddenAnchor(name: string, pos: Vector3): Part
	local a = deco(P(name, Vector3.new(1, 1, 1), CFrame.new(pos), WHITE))
	a.Transparency = 1
	return a
end

-- the unanchored `root` (already built at `from`) slides between `from` and `to` on a servo the server drives
local function prismatic(root: BasePart, from: Vector3, to: Vector3, up: Vector3, speed: number, dwell: number)
	local axis = (to - from).Unit
	local travel = (to - from).Magnitude
	local vY = (up - axis * up:Dot(axis)).Unit
	local mid = (from + to) / 2
	local anchor = hiddenAnchor("Rail", mid)
	local a0 = Instance.new("Attachment")
	a0.Parent = anchor
	a0.WorldCFrame = CFrame.fromMatrix(mid, axis, vY)
	local a1 = Instance.new("Attachment")
	a1.Parent = root
	a1.WorldCFrame = CFrame.fromMatrix(from, axis, vY)
	local c = Instance.new("PrismaticConstraint")
	c.Attachment0 = a0
	c.Attachment1 = a1
	c.ActuatorType = Enum.ActuatorType.Servo
	c.ServoMaxForce = 1e8
	c.Speed = speed
	c.LimitsEnabled = true
	c.LowerLimit = -travel / 2 - 0.5
	c.UpperLimit = travel / 2 + 0.5
	c.TargetPosition = -travel / 2
	c:SetAttribute("Travel", travel)
	c:SetAttribute("Dwell", dwell)
	c.Parent = anchor
	root.Anchored = false
	CollectionService:AddTag(c, ObbyShared.TAG_MOVER)
	CollectionService:AddTag(root, ObbyShared.TAG_PHYSICS)
end

-- the unanchored `root` spins about the vertical axis through `centre` on a motor
local function spin(root: BasePart, centre: Vector3, F: CFrame, speed: number)
	local hub = hiddenAnchor("As", centre)
	local cf = CFrame.fromMatrix(centre, F.UpVector, F.LookVector)
	local a0 = Instance.new("Attachment")
	a0.Parent = hub
	a0.WorldCFrame = cf
	local a1 = Instance.new("Attachment")
	a1.Parent = root
	a1.WorldCFrame = cf
	local h = Instance.new("HingeConstraint")
	h.Attachment0 = a0
	h.Attachment1 = a1
	h.ActuatorType = Enum.ActuatorType.Motor
	h.MotorMaxTorque = 1e10
	h.AngularVelocity = speed
	h.Parent = hub
	root.Anchored = false
	CollectionService:AddTag(root, ObbyShared.TAG_PHYSICS)
end

local function atomic(m: Model)
	pcall(function()
		(m :: any).ModelStreamingMode = Enum.ModelStreamingMode.Atomic
	end)
end

-- n equal items spread over the stage gap, rising evenly; fn(i, zCentre, yTop)
local function series(s: Stage, n: number, size: number, fn: (i: number, z: number, y: number) -> ())
	local spacing = (s.gap - n * size) / (n + 1)
	for i = 1, n do
		fn(i, s.z0 - spacing * i - size * (i - 0.5), s.rise * i / (n + 1))
	end
end

-- ── reusable obstacles ────────────────────────────────────────────────────

-- a moving dug-out: concrete floor with a bench, back wall and perspex roof over its left half
local function dugout(cf: CFrame): Part
	local floor = P("Dugout", Vector3.new(10, 1.2, 10), cf * CFrame.new(0, -0.6, 0), METAL, Enum.Material.Concrete)
	local parts: { BasePart } = {
		P("Wand", Vector3.new(0.6, 5, 10), cf * CFrame.new(-4.7, 2.5, 0), NAVY),
		P("Bank", Vector3.new(1.6, 1.1, 8), cf * CFrame.new(-3.4, 0.55, 0), RED),
		P("Leuning", Vector3.new(0.4, 1.4, 8), cf * CFrame.new(-4.1, 1.8, 0), RED),
	}
	local roof = P("Dak", Vector3.new(5, 0.4, 10.4), cf * CFrame.new(-2.4, 6.1, 0), PERSPEX, Enum.Material.Glass)
	roof.Transparency = 0.45
	table.insert(parts, roof)
	Geo.label(parts[1], Enum.NormalId.Right, "DUG-OUT", WHITE, Enum.Font.GothamBlack, 20)
	for _, p in parts do
		weld(floor, p)
	end
	return floor
end

-- Kerstman's sleigh: red floor with low sides and golden runners
local function sleigh(cf: CFrame): Part
	local floor = P("Slee", Vector3.new(8, 1, 12), cf * CFrame.new(0, -0.5, 0), RED, Enum.Material.Wood)
	local parts: { BasePart } = {}
	for _, s in { -1, 1 } do
		local side = P("Zijkant", Vector3.new(0.6, 2.2, 12), cf * CFrame.new(s * 3.7, 1.1, 0), RED, Enum.Material.Wood)
		table.insert(parts, side)
		table.insert(
			parts,
			deco(P("Rand", Vector3.new(0.75, 0.3, 12.2), cf * CFrame.new(s * 3.7, 2.3, 0), GOLD, Enum.Material.Metal))
		)
		table.insert(
			parts,
			deco(P("Glijder", Vector3.new(0.5, 0.5, 13), cf * CFrame.new(s * 3, -1.6, -0.3), GOLD, Enum.Material.Metal))
		)
		Geo.label(
			side,
			if s < 0 then Enum.NormalId.Left else Enum.NormalId.Right,
			"KERSTMAN EXPRESS",
			WHITE,
			Enum.Font.GothamBlack,
			20
		)
	end
	for _, p in parts do
		weld(floor, p)
	end
	return floor
end

-- a candy cane bar spinning flat above a floor: segments alternate red/white
local function caneSpinner(s: Stage, centre: CFrame, radius: number, thick: number, speed: number)
	local m = sub("Snoepstok")
	local n = math.max(2, math.floor(radius * 2 / 2.4 + 0.5))
	local len = radius * 2 / n
	local root: Part? = nil
	for i = 1, n do
		local seg = P(
			"Snoepstok",
			Vector3.new(len, thick, thick),
			centre * CFrame.new(-radius + len * (i - 0.5), 0, 0),
			if i % 2 == 0 then WHITE else RED
		)
		seg.Shape = Enum.PartType.Cylinder
		if root then
			weld(root, seg)
		else
			root = seg
		end
	end
	local hub = deco(disc("Naaf", thick + 0.6, thick + 1.2, centre, GOLD, Enum.Material.Metal))
	hub.Anchored = true
	spin(root :: Part, centre.Position, s.F, speed)
	atomic(m)
	cur = m.Parent :: Instance
end

-- an inclined pitch with advertising boards along it; footballs roll down it from a goal at the top
local function ballRamp(s: Stage, width: number, interval: number, speed: number, d: number)
	local A = s.at(0, 0, s.z0 + 1).Position
	local B = s.at(0, s.rise, s.z1 - 1).Position
	local len = (B - A).Magnitude
	local frame = CFrame.lookAt((A + B) / 2, B, s.F.UpVector)
	P("Helling", Vector3.new(width, 2, len), frame * CFrame.new(0, -1, 0), TURF, Enum.Material.Grass)
	for _, sx in { -1, 1 } do
		deco(P("Lijn", Vector3.new(0.45, 0.1, len - 1), frame * CFrame.new(sx * (width / 2 - 0.8), 0.05, 0), WHITE))
		local board = P(
			"Reclamebord",
			Vector3.new(0.6, 2.2, len),
			frame * CFrame.new(sx * (width / 2 + 0.3), 1.1, 0),
			if sx < 0 then RED else NAVY
		)
		Geo.label(
			board,
			if sx < 0 then Enum.NormalId.Right else Enum.NormalId.Left,
			"SVC '08  ⚽  VROLIJK KERSTFEEST  ⚽  SVC '08",
			WHITE,
			Enum.Font.GothamBlack,
			12
		)
	end
	deco(
		P(
			"Grond",
			Vector3.new(width * 0.8, 2.5, len * 0.9),
			frame * CFrame.new(0, -3.25, 0),
			DIRT,
			Enum.Material.Ground
		)
	)
	local top = CFrame.lookAt(B, B + (B - A) * Vector3.new(1, 0, 1), s.F.UpVector)
	goalFrame(top * CFrame.new(0, 0, 3), width - 0.4, 8, false)
	local down = (A - B).Unit
	local spawnAt = B + down * 6 + frame.UpVector * (d / 2 + 0.4)
	local lane = hiddenAnchor("BallenKanon", spawnAt)
	lane.CFrame = CFrame.lookAt(spawnAt, spawnAt + down, frame.UpVector)
	lane:SetAttribute("Interval", interval)
	lane:SetAttribute("Speed", speed)
	lane:SetAttribute("Diameter", d)
	lane:SetAttribute("Length", len - 9)
	lane:SetAttribute("Spread", width / 2 - d / 2 - 0.8)
	CollectionService:AddTag(lane, ObbyShared.TAG_BALL_LANE)
end

-- a field strewn with red cards in rows; `gaps[r]` = the free column in card row r (rows alternate with free rows)
local function cardField(s: Stage, width: number, cols: number, gaps: { number })
	local mid = (s.z0 + s.z1) / 2
	chunk(s.at(0, 0, mid), width, s.gap + 2, TURF, true)
	local rows = #gaps * 2 - 1
	local rowLen = (s.gap - 4) / rows
	local cell = (width - 1) / cols
	for r, free in gaps do
		local z = s.z0 - 2 - rowLen * ((r - 1) * 2 + 0.5)
		for c = 0, cols - 1 do
			if c ~= free then
				local x = -(width - 1) / 2 + cell * (c + 0.5)
				card(s.at(x, 0.1, z), Vector3.new(cell - 0.5, 0.2, math.min(rowLen - 0.6, 3.8)))
			end
		end
	end
end

local function slider(base: CFrame, size: Vector3, amp: number, period: number, phase: number): Part
	local c = card(base, size)
	c:SetAttribute("Base", base)
	c:SetAttribute("Amp", amp)
	c:SetAttribute("Period", period)
	c:SetAttribute("Phase", phase)
	CollectionService:AddTag(c, ObbyShared.TAG_SLIDER)
	return c
end

-- ── the stages ────────────────────────────────────────────────────────────

local STAGES: { Spec } = {
	{
		title = "De aftrap",
		gap = 46,
		rise = 0,
		build = function(s)
			local xs = { 0, 2.5, -2.5, 0 }
			series(s, 4, 7, function(i, z, y)
				chunk(s.at(xs[i], y, z), 7, 7, if i % 2 == 0 then TURF_LIGHT else TURF, true)
			end)
		end,
	},
	{
		title = "Door de goals",
		gap = 42,
		rise = 3,
		build = function(s)
			series(s, 3, 10, function(_, z, y)
				chunk(s.at(0, y, z), 10, 10, TURF, true)
				goalFrame(s.at(0, y, z), 7, 7, true)
			end)
		end,
	},
	{
		title = "Cadeautjestrap",
		gap = 54,
		rise = 16,
		build = function(s)
			series(s, 6, 6, function(i, z, y)
				local color = PRESENTS[(i - 1) % #PRESENTS + 1]
				present(
					s.at(if i % 2 == 0 then 1.5 else -1.5, y - 2, z),
					Vector3.new(6, 4, 6),
					color,
					if color == GOLD or color == WHITE then RED else GOLD
				)
			end)
		end,
	},
	{
		title = "Cornervlag-slalom",
		gap = 50,
		rise = 0,
		build = function(s)
			local pts = { Vector3.new(0, 0, s.z0 + 1.5) }
			for j = 1, 4 do
				table.insert(pts, Vector3.new(if j % 2 == 1 then 5 else -5, 0, s.z0 - s.gap * j / 5))
			end
			table.insert(pts, Vector3.new(0, s.rise, s.z1 - 1.5))
			for j = 2, #pts do
				local a = s.at(pts[j - 1].X, pts[j - 1].Y, pts[j - 1].Z).Position
				local b = s.at(pts[j].X, pts[j].Y, pts[j].Z).Position
				local cf = CFrame.lookAt((a + b) / 2, b, s.F.UpVector)
				local len = (b - a).Magnitude
				P("Gras", Vector3.new(4.6, 2, len), cf * CFrame.new(0, -1, 0), TURF, Enum.Material.Grass)
				deco(P("Lijn", Vector3.new(0.35, 0.1, len), cf * CFrame.new(0, 0.05, 0), WHITE))
			end
			for j = 2, #pts - 1 do
				local p = pts[j]
				local side = if p.X > 0 then 1 else -1
				disc("Bocht", 4.6, 2, s.at(p.X, -1, p.Z), TURF, Enum.Material.Grass)
				local pole = P("Hoekvlag", Vector3.new(0.35, 5, 0.35), s.at(p.X + side * 1.6, 2.5, p.Z), WHITE)
				pole.Material = Enum.Material.Metal
				deco(
					P(
						"Vlag",
						Vector3.new(0.12, 1.4, 1.8),
						s.at(p.X + side * 1.6, 4.2, p.Z + 0.95),
						if j % 2 == 0 then RED else GOLD,
						Enum.Material.Fabric
					)
				)
			end
		end,
	},
	{
		title = "Pas op: rode kaarten!",
		gap = 44,
		rise = 0,
		build = function(s)
			cardField(s, 14, 3, { 1, 0, 2, 0, 1 })
		end,
	},
	{
		title = "De dug-out lift",
		gap = 36,
		rise = 0,
		build = function(s)
			local m = sub("DugoutLift")
			local fromZ, toZ = s.z0 - 1.6 - 5, s.z1 + 1.6 + 5
			local floor = dugout(s.at(0, 0, fromZ))
			prismatic(floor, s.at(0, -0.6, fromZ).Position, s.at(0, -0.6, toZ).Position, s.F.UpVector, 7, 2)
			atomic(m)
		end,
	},
	{
		title = "Lat-balans",
		gap = 36,
		rise = 0,
		build = function(s)
			local mid = (s.z0 + s.z1) / 2
			P("Lat", Vector3.new(2.4, 1, s.gap + 2), s.at(0, -0.5, mid), WHITE, Enum.Material.Metal)
			for _, z in { s.z0 - 0.5, s.z1 + 0.5 } do
				deco(P("Paal", Vector3.new(0.9, 12, 0.9), s.at(0, -7, z), WHITE, Enum.Material.Metal))
			end
			local net =
				deco(P("Net", Vector3.new(0.1, 11, s.gap - 1), s.at(0.8, -6.5, mid), WHITE, Enum.Material.Fabric))
			net.Transparency = 0.6
		end,
	},
	{
		title = "Snoepstok-carrousel",
		gap = 32,
		rise = 0,
		build = function(s)
			local zc = s.z0 - 3 - 13
			roundChunk(s.at(0, 0, zc), 26)
			caneSpinner(s, s.at(0, 1.2, zc), 12, 1.4, 1.1)
		end,
	},
	{
		title = "Gladde ijsbaan",
		gap = 48,
		rise = 3,
		build = function(s)
			local xs = { 0, -2, 2 }
			series(s, 3, 12, function(i, z, y)
				slippery(P("IJs", Vector3.new(10, 1.5, 12), s.at(xs[i], y - 0.75, z), ICE))
				deco(P("Sneeuw", Vector3.new(8, 2, 10), s.at(xs[i], y - 2.5, z), WHITE, Enum.Material.Snow))
			end)
		end,
	},
	{
		title = "Rollende ballen",
		gap = 50,
		rise = 10,
		build = function(s)
			ballRamp(s, 14, 2.6, 12, 7)
		end,
	},
	{
		title = "Schoorsteen klimmen",
		gap = 34,
		rise = 24,
		build = function(s)
			local zc = s.z0 - 3 - 10
			chunk(s.at(0, 0, zc), 20, 20, TURF, true)
			P("Schoorsteen", Vector3.new(10, 23.4, 10), s.at(0, 11.7, zc), BRICK, Enum.Material.Brick)
			P("SneeuwKap", Vector3.new(11, 0.6, 11), s.at(0, 23.7, zc), WHITE, Enum.Material.Snow)
			-- ledges spiral 1.5 times around the outside, 2 studs up each
			local function onSquare(t: number): (number, number)
				local h = 7
				t = t % 56
				if t < 7 then
					return t, h
				elseif t < 21 then
					return h, h - (t - 7)
				elseif t < 35 then
					return h - (t - 21), -h
				elseif t < 49 then
					return -h, -h + (t - 35)
				end
				return -h + (t - 49), h
			end
			for i = 1, 12 do
				local x, z = onSquare(7 * i)
				P("Steen", Vector3.new(4.5, 1, 4.5), s.at(x, 2 * i - 0.5, zc + z), BRICK_LIGHT, Enum.Material.Brick)
			end
			-- the last ledge is at the back; a plank leads on to the next pad
			local z0, z1 = zc - 5, s.z1 - 1
			P("Plank", Vector3.new(4, 1, z0 - z1), s.at(0, 23.5, (z0 + z1) / 2), DIRT, Enum.Material.WoodPlanks)
			local pot = deco(disc("Pot", 2.2, 2, s.at(-3.5, 25, zc + 3.5), BRICK, Enum.Material.Brick))
			local smoke = Instance.new("ParticleEmitter")
			smoke.Texture = "rbxasset://textures/particles/smoke_main.dds"
			smoke.Rate = 4
			smoke.Lifetime = NumberRange.new(3, 5)
			smoke.Speed = NumberRange.new(2, 4)
			smoke.EmissionDirection = Enum.NormalId.Right -- the cylinder's axis points up
			smoke.Size = NumberSequence.new(1.5, 5)
			smoke.Transparency = NumberSequence.new(0.4, 1)
			smoke.Color = ColorSequence.new(Color3.fromRGB(200, 200, 205))
			smoke.Parent = pot
		end,
	},
	{
		title = "Arrenslee-rit",
		gap = 70,
		rise = 0,
		build = function(s)
			local m = sub("Arrenslee")
			local fromZ, toZ = s.z0 - 2 - 6, s.z1 + 2 + 6
			local floor = sleigh(s.at(0, 0, fromZ))
			prismatic(floor, s.at(0, -0.5, fromZ).Position, s.at(0, -0.5, toZ).Position, s.F.UpVector, 9, 2.5)
			atomic(m)
		end,
	},
	{
		title = "Penaltystippen",
		gap = 58,
		rise = 4,
		build = function(s)
			series(s, 6, 5, function(i, z, y)
				local x = if i % 2 == 0 then 2.2 else -2.2
				disc("Stip", 5, 1.5, s.at(x, y - 0.75, z), TURF, Enum.Material.Grass)
				deco(disc("Wit", 1.8, 0.1, s.at(x, y + 0.05, z), WHITE))
			end)
		end,
	},
	{
		title = "Kerstballen-hop",
		gap = 52,
		rise = 0,
		build = function(s)
			series(s, 5, 7, function(i, z, y)
				local x = if i % 2 == 0 then 1.5 else -1.5
				local b = ball("Kerstbal", 7, s.at(x, y - 3.5, z), BULBS[(i - 1) % #BULBS + 1])
				b.Reflectance = 0.15
				disc("Dop", 2.4, 0.9, s.at(x, y + 0.2, z), GOLD, Enum.Material.Metal)
			end)
		end,
	},
	{
		title = "Schuivende dug-outs",
		gap = 30,
		rise = 0,
		build = function(s)
			local m = sub("Dugouts")
			for k, z in { s.z0 - 3 - 5, s.z1 + 3 + 5 } do
				local x0 = if k == 1 then -7 else 7
				local floor = dugout(s.at(x0, 0, z))
				prismatic(floor, s.at(x0, -0.6, z).Position, s.at(-x0, -0.6, z).Position, s.F.UpVector, 5, 1.2)
			end
			atomic(m)
		end,
	},
	{
		title = "Draaiende snoepstokken",
		gap = 48,
		rise = 0,
		build = function(s)
			chunk(s.at(0, 0, (s.z0 + s.z1) / 2), 10, s.gap + 2, TURF, true)
			for j, speed in { 1.3, -1.5, 1.7 } do
				caneSpinner(s, s.at(0, 1.0, s.z0 - 12 * j), 4.6, 1.2, speed)
			end
		end,
	},
	{
		title = "Lichtmast klimmen",
		gap = 26,
		rise = 20,
		build = function(s)
			chunk(s.at(0, 0, s.z0 - 8), 10, 10, TURF, true)
			local truss = Instance.new("TrussPart")
			truss.Name = "Lichtmast"
			truss.Anchored = true
			truss.Size = Vector3.new(2, 20, 2)
			truss.CFrame = s.at(0, 10, s.z0 - 14)
			truss.Color = METAL
			truss.Material = Enum.Material.Metal
			truss.Parent = cur
			P("Loopbrug", Vector3.new(8, 1, 11), s.at(0, 19.5, s.z0 - 20.5), METAL, Enum.Material.DiamondPlate)
			local head = deco(P("Lampkop", Vector3.new(7, 4, 1), s.at(0, 25, s.z0 - 14), NAVY))
			head.CFrame = head.CFrame * CFrame.Angles(math.rad(-15), 0, 0)
			for ix = -1, 1 do
				for iy = 0, 1 do
					deco(
						P(
							"Lamp",
							Vector3.new(1.6, 1.4, 0.3),
							head.CFrame * CFrame.new(ix * 2.1, -0.8 + iy * 1.7, 0.6),
							Color3.fromRGB(255, 250, 225),
							Enum.Material.Neon
						)
					)
				end
			end
		end,
	},
	{
		title = "Lat-sprongen",
		gap = 34,
		rise = 6,
		build = function(s)
			series(s, 4, 2.6, function(_, z, y)
				P("Lat", Vector3.new(9, 1, 2.6), s.at(0, y - 0.5, z), WHITE, Enum.Material.Metal)
				for _, sx in { -1, 1 } do
					deco(P("Paal", Vector3.new(0.8, 8, 0.8), s.at(sx * 4.1, y - 5, z), WHITE, Enum.Material.Metal))
				end
			end)
		end,
	},
	{
		title = "Gladde cadeautjes",
		gap = 56,
		rise = 6,
		build = function(s)
			series(s, 6, 6, function(i, z, y)
				local x = if i % 2 == 0 then 1.8 else -1.8
				local color = PRESENTS[(i + 2) % #PRESENTS + 1]
				present(
					s.at(x, y - 2.6, z),
					Vector3.new(6, 4, 6),
					color,
					if color == GOLD or color == WHITE then RED else WHITE
				)
				slippery(P("IJslaag", Vector3.new(6.3, 0.6, 6.3), s.at(x, y - 0.3, z), ICE))
			end)
		end,
	},
	{
		title = "Ballenregen",
		gap = 54,
		rise = 14,
		build = function(s)
			ballRamp(s, 16, 1.7, 13, 6)
		end,
	},
	{
		title = "Knipperlichtjes",
		gap = 52,
		rise = 0,
		build = function(s)
			series(s, 6, 6, function(i, z, y)
				local x = if i % 2 == 0 then 1.2 else -1.2
				local tile = P("Lampje", Vector3.new(6, 1, 6), s.at(x, y - 0.5, z), BULBS[i], Enum.Material.Neon)
				tile:SetAttribute("Period", 5)
				tile:SetAttribute("Phase", (1 - 0.15 * i) % 1) -- a wave: each light goes out a bit after the one before
				tile:SetAttribute("On", 0.7)
				CollectionService:AddTag(tile, ObbyShared.TAG_BLINK)
			end)
		end,
	},
	{
		title = "Draaiende middencirkel",
		gap = 36,
		rise = 0,
		build = function(s)
			local m = sub("Middencirkel")
			local zc = s.z0 - 18
			local top = s.at(0, 0, zc)
			local root = disc("Middencirkel", 30, 2, top * CFrame.new(0, -1, 0), TURF, Enum.Material.Grass)
			local parts: { BasePart } = {
				deco(disc("Grond", 24, 2.5, top * CFrame.new(0, -3.25, 0), DIRT, Enum.Material.Ground)),
				deco(disc("Cirkel", 19, 0.1, top * CFrame.new(0, 0.05, 0), WHITE)),
				deco(disc("Binnen", 18, 0.12, top * CFrame.new(0, 0.06, 0), TURF, Enum.Material.Grass)),
				deco(disc("Rand", 29, 0.1, top * CFrame.new(0, 0.05, 0), WHITE)),
				deco(disc("Veld", 28, 0.11, top * CFrame.new(0, 0.055, 0), TURF, Enum.Material.Grass)),
				deco(P("Middenlijn", Vector3.new(28, 0.14, 0.5), top * CFrame.new(0, 0.07, 0), WHITE)),
				deco(disc("Stip", 1.4, 0.16, top * CFrame.new(0, 0.08, 0), WHITE)),
			}
			for _, sx in { -1, 1 } do
				local c = card(top * CFrame.new(sx * 9.5, 0.12, 0), Vector3.new(3.4, 0.2, 4.4))
				table.insert(parts, c)
			end
			for _, p in parts do
				weld(root, p)
			end
			spin(root, top.Position, s.F, 0.35)
			atomic(m)
		end,
	},
	{
		title = "Scheidsrechter-kaarten",
		gap = 44,
		rise = 0,
		build = function(s)
			chunk(s.at(0, 0, (s.z0 + s.z1) / 2), 7, s.gap + 2, TURF, true)
			local periods = { 3.2, 2.6, 3.6, 2.4 }
			local phases = { 0, 0.3, 0.6, 0.15 }
			for j = 1, 4 do
				slider(s.at(0, 3.2, s.z0 - 8.8 * j), Vector3.new(4.5, 6, 0.5), 6.2, periods[j], phases[j])
			end
		end,
	},
	{
		title = "IJsbalk",
		gap = 40,
		rise = 2,
		build = function(s)
			slippery(P("IJsbalk", Vector3.new(3.4, 1, 17), s.at(0, -0.5, s.z0 - 8.5), ICE))
			chunk(s.at(0, 1, s.z0 - 20), 6, 6, TURF_LIGHT, true)
			slippery(P("IJsbalk", Vector3.new(3.4, 1, 17), s.at(0, 1.5, s.z1 + 8.5), ICE))
		end,
	},
	{
		title = "Sprong naar de sterren",
		gap = 64,
		rise = 12,
		build = function(s)
			local xs = { 0, -3, 0, 3, 0, -3 }
			series(s, 6, 6, function(i, z, y)
				chunk(s.at(xs[i], y, z), 6, 6, if i % 2 == 0 then TURF_LIGHT else TURF, false)
				deco(
					ball("Ster", 1.4, s.at(xs[i] + (if i % 2 == 0 then -4 else 4), y + 4, z), GOLD, Enum.Material.Neon)
				)
			end)
		end,
	},
	{
		title = "Kerstman-express",
		gap = 60,
		rise = 14,
		build = function(s)
			local m = sub("KerstmanExpress")
			local fromZ, toZ = s.z0 - 2 - 6, s.z1 + 2 + 6
			local floor = sleigh(s.at(0, 0, fromZ))
			prismatic(floor, s.at(0, -0.5, fromZ).Position, s.at(0, s.rise - 0.5, toZ).Position, s.F.UpVector, 7, 2.5)
			atomic(m)
		end,
	},
	{
		title = "Rode-kaarten-doolhof",
		gap = 50,
		rise = 0,
		build = function(s)
			cardField(s, 15, 4, { 1, 3, 0, 2, 3, 1 })
			-- an extra referee card sweeping across the middle
			local rows = 11
			local rowLen = (s.gap - 4) / rows
			slider(s.at(0, 2.5, s.z0 - 2 - rowLen * 5.5), Vector3.new(3.6, 5, 0.5), 5.5, 3, 0)
		end,
	},
	{
		title = "Gouden finale",
		gap = 60,
		rise = 12,
		build = function(s)
			local xs = { 0, 2.5, 0, -2.5, 0, 0 }
			series(s, 6, 6, function(i, z, y)
				local coin = disc("Munt", 6, 1, s.at(xs[i], y - 0.5, z), GOLD, Enum.Material.Metal)
				coin.Reflectance = 0.2
			end)
		end,
	},
}

-- ── checkpoints, start and finish ─────────────────────────────────────────

local function flag(index: number, base: CFrame, text: string)
	local pole = P("Vlaggenmast", Vector3.new(0.35, 9, 0.35), base * CFrame.new(0, 4.5, 0), WHITE, Enum.Material.Metal)
	pole.CastShadow = false
	local cloth =
		deco(P("Vlag", Vector3.new(4.2, 2.6, 0.15), base * CFrame.new(2.3, 7.5, 0), RED, Enum.Material.Fabric))
	cloth:SetAttribute("Index", index)
	CollectionService:AddTag(cloth, ObbyShared.TAG_FLAG)
	for _, face in { Enum.NormalId.Front, Enum.NormalId.Back } do
		Geo.label(cloth, face, text, WHITE, Enum.Font.GothamBlack, 30)
	end
	deco(ball("Knop", 0.6, base * CFrame.new(0, 9.1, 0), GOLD, Enum.Material.Metal))
end

local function checkpoint(folder: Instance, index: number, F: CFrame, half: number, title: string, final: boolean)
	local m = Geo.model(folder, string.format("Checkpoint%02d", index))
	cur = m
	local pad = roundChunk(F, half * 2, if final then GOLD else WHITE)
	pad.Name = "Pad"
	pad:SetAttribute("Index", index)
	pad:SetAttribute("Radius", half)
	pad:SetAttribute("Title", title)
	pad:SetAttribute("Spawn", F * CFrame.new(0, 3.2, half * 0.35))
	CollectionService:AddTag(pad, ObbyShared.TAG_CHECKPOINT)
	if not final then
		deco(disc("Stip", 1.2, 0.14, F * CFrame.new(0, 0.07, 0), WHITE))
		flag(index, F * CFrame.new(-(half - 1.6), 0, half * 0.25), "STAGE " .. index)
	end
	return m
end

local function startArch(F: CFrame)
	for _, sx in { -1, 1 } do
		local post = P("Poort", Vector3.new(1, 10, 1), F * CFrame.new(sx * 7.5, 5, -8.5), RED)
		post.Material = Enum.Material.Metal
	end
	local banner = deco(P("Spandoek", Vector3.new(16, 2.8, 0.5), F * CFrame.new(0, 9.4, -8.5), NAVY))
	Geo.label(banner, Enum.NormalId.Back, "⚽ SVC OBBY ⚽  Succes!", WHITE, Enum.Font.GothamBlack, 24)
	Geo.label(banner, Enum.NormalId.Front, "SVC OBBY", WHITE, Enum.Font.GothamBlack, 24)
	deco(P("Rand", Vector3.new(16.4, 0.4, 0.6), F * CFrame.new(0, 10.9, -8.5), GOLD, Enum.Material.Metal))
end

local function trophy(F: CFrame)
	local base = F * CFrame.new(0, 0, -7)
	local plinth = P("Sokkel", Vector3.new(7, 3, 7), base * CFrame.new(0, 1.5, 0), NAVY)
	Geo.label(plinth, Enum.NormalId.Back, "SVC OBBY\nKAMPIOEN", GOLD, Enum.Font.GothamBlack, 24)
	local gold: { BasePart } = {
		disc("Voet", 4.4, 1, base * CFrame.new(0, 3.5, 0), GOLD, Enum.Material.Metal),
		disc("Steel", 1.6, 3, base * CFrame.new(0, 5.5, 0), GOLD, Enum.Material.Metal),
		ball("Knop", 2.6, base * CFrame.new(0, 7, 0), GOLD, Enum.Material.Metal),
		disc("Bodem", 4.4, 1, base * CFrame.new(0, 8.2, 0), GOLD, Enum.Material.Metal),
		disc("Beker", 7, 6.5, base * CFrame.new(0, 11.7, 0), GOLD, Enum.Material.Metal),
		disc("Rand", 7.8, 0.6, base * CFrame.new(0, 15.1, 0), GOLD, Enum.Material.Metal),
	}
	for _, sx in { -1, 1 } do
		table.insert(gold, P("Oor", Vector3.new(0.8, 4.4, 0.8), base * CFrame.new(sx * 5, 11.7, 0), GOLD))
		for _, sy in { -1, 1 } do
			table.insert(
				gold,
				P("Oor", Vector3.new(1.6, 0.8, 0.8), base * CFrame.new(sx * 4.3, 11.7 + sy * 1.8, 0), GOLD)
			)
		end
	end
	for _, p in gold do
		deco(p)
		p.Reflectance = 0.25
		p.Material = Enum.Material.Metal
	end
	local rim = gold[6]
	local light = Instance.new("PointLight")
	light.Color = GOLD
	light.Range = 26
	light.Brightness = 2
	light.Parent = rim
	local confetti = Instance.new("ParticleEmitter")
	confetti.Rate = 14
	confetti.Lifetime = NumberRange.new(2, 3.5)
	confetti.Speed = NumberRange.new(10, 16)
	confetti.SpreadAngle = Vector2.new(35, 35)
	confetti.EmissionDirection = Enum.NormalId.Right -- the cylinder's axis points up
	confetti.Acceleration = Vector3.new(0, -12, 0)
	confetti.Size = NumberSequence.new(0.35)
	confetti.Rotation = NumberRange.new(0, 360)
	confetti.RotSpeed = NumberRange.new(-200, 200)
	confetti.Color = ColorSequence.new({
		ColorSequenceKeypoint.new(0, RED),
		ColorSequenceKeypoint.new(0.5, WHITE),
		ColorSequenceKeypoint.new(1, GOLD),
	})
	confetti.LightEmission = 0.5
	confetti.Parent = rim
	local bb = Instance.new("BillboardGui")
	bb.Size = UDim2.fromOffset(220, 60)
	bb.StudsOffsetWorldSpace = Vector3.new(0, 9, 0)
	bb.MaxDistance = 300
	bb.LightInfluence = 0
	bb.Parent = rim
	local t = Instance.new("TextLabel")
	t.Size = UDim2.fromScale(1, 1)
	t.BackgroundColor3 = RED
	t.TextColor3 = WHITE
	t.Font = Enum.Font.GothamBlack
	t.TextScaled = true
	t.Text = "🏆 KAMPIOEN!"
	t.Parent = bb
	local corner = Instance.new("UICorner")
	corner.CornerRadius = UDim.new(1, 0)
	corner.Parent = t
	local stroke = Instance.new("UIStroke")
	stroke.Color = GOLD
	stroke.Thickness = 3
	stroke.ApplyStrokeMode = Enum.ApplyStrokeMode.Border
	stroke.Parent = t
end

local function glowPad(name: string, top: CFrame, d: number, color: Color3, text: string): Part
	local pad = disc(name, d, 0.3, top * CFrame.new(0, 0.15, 0), color, Enum.Material.Neon)
	pad.CanCollide = false
	pad:SetAttribute("Radius", d / 2)
	deco(disc("Binnen", d - 1.6, 0.34, top * CFrame.new(0, 0.15, 0), WHITE))
	local textPart = deco(P("Tekst", Vector3.new(d - 3, 0.36, d - 3), top * CFrame.new(0, 0.15, 0), WHITE))
	textPart.Transparency = 1
	Geo.label(textPart, Enum.NormalId.Top, text, color, Enum.Font.GothamBlack, 20)
	local sparkle = Instance.new("ParticleEmitter")
	sparkle.Texture = "rbxasset://textures/particles/sparkles_main.dds"
	sparkle.Rate = 8
	sparkle.Lifetime = NumberRange.new(1, 1.8)
	sparkle.Speed = NumberRange.new(3, 6)
	sparkle.EmissionDirection = Enum.NormalId.Right
	sparkle.Size = NumberSequence.new(0.6, 0)
	sparkle.Color = ColorSequence.new(GOLD)
	sparkle.LightEmission = 1
	sparkle.Parent = pad
	return pad
end

local function billboard(parent: BasePart, text: string, height: number, maxDistance: number)
	local bb = Instance.new("BillboardGui")
	bb.Size = UDim2.fromOffset(230, 58)
	bb.StudsOffsetWorldSpace = Vector3.new(0, height, 0)
	bb.MaxDistance = maxDistance
	bb.LightInfluence = 0
	bb.Parent = parent
	local t = Instance.new("TextLabel")
	t.Size = UDim2.fromScale(1, 1)
	t.BackgroundColor3 = RED
	t.TextColor3 = WHITE
	t.Font = Enum.Font.GothamBlack
	t.TextScaled = true
	t.Text = text
	t.Parent = bb
	local corner = Instance.new("UICorner")
	corner.CornerRadius = UDim.new(1, 0)
	corner.Parent = t
	local pad = Instance.new("UIPadding")
	pad.PaddingLeft = UDim.new(0, 12)
	pad.PaddingRight = UDim.new(0, 12)
	pad.PaddingTop = UDim.new(0, 6)
	pad.PaddingBottom = UDim.new(0, 6)
	pad.Parent = t
	local stroke = Instance.new("UIStroke")
	stroke.Color = WHITE
	stroke.Thickness = 3
	stroke.ApplyStrokeMode = Enum.ApplyStrokeMode.Border
	stroke.Parent = t
end

-- ── launch pad on the ground ──────────────────────────────────────────────

-- the nearest flat, open spot to `near` (spiral search), so the pad never lands in a tree, car or wall
local function findLaunchSpot(folder: Instance, near: Vector3): Vector3
	local rp = RaycastParams.new()
	rp.FilterType = Enum.RaycastFilterType.Exclude
	rp.FilterDescendantsInstances = { folder }
	local op = OverlapParams.new()
	op.FilterType = Enum.RaycastFilterType.Exclude
	op.FilterDescendantsInstances = { folder, workspace.Terrain }
	op.RespectCanCollide = false
	for r = 0, 90, 4 do
		local steps = if r == 0 then 1 else math.max(6, math.floor(r / 2))
		for i = 0, steps - 1 do
			local a = i / steps * math.pi * 2
			local p = near + Vector3.new(r * math.cos(a), 0, r * math.sin(a))
			local hit = workspace:Raycast(p + Vector3.new(0, 80, 0), Vector3.new(0, -120, 0), rp)
			if hit and hit.Normal.Y > 0.97 and math.abs(hit.Position.Y) < 1.5 then
				local around = workspace:GetPartBoundsInBox(
					CFrame.new(hit.Position + Vector3.new(0, 5, 0)),
					Vector3.new(18, 9, 18),
					op
				)
				local blocked = false
				for _, part in around do
					if part.CanCollide or part.Transparency < 0.9 then
						blocked = true
						break
					end
				end
				if not blocked then
					return hit.Position
				end
			end
		end
	end
	warn("Obby: no open spot for the launch pad, using the preferred spot")
	return near
end

local function launchPad(folder: Instance, near: Vector3, faceTowards: Vector3, courseStart: Vector3)
	local m = Geo.model(folder, "Lanceerplatform")
	cur = m
	local ground = findLaunchSpot(folder, near)
	local look = faceTowards - ground
	look = Vector3.new(look.X, 0, look.Z)
	local base = CFrame.lookAt(ground, ground + (if look.Magnitude > 0.1 then look.Unit else Vector3.zAxis))
	disc("Sokkel", 15, 0.6, base * CFrame.new(0, 0.3, 0), NAVY)
	local pad = glowPad("Pad", base * CFrame.new(0, 0.6, 0), 13, RED, "SVC\nOBBY")
	pad:SetAttribute("Return", base * CFrame.new(0, 3.2, -8.5) * CFrame.Angles(0, math.pi, 0))
	billboard(pad, "🚀 SVC Obby: stap op het rode platform!", 9, 220)
	-- a light beam up to the course, so you can see where it goes
	local sky = hiddenAnchor("Lucht", Vector3.new(ground.X, courseStart.Y - 30, ground.Z))
	local a0 = Instance.new("Attachment")
	a0.Parent = pad
	local a1 = Instance.new("Attachment")
	a1.Parent = sky
	local beam = Instance.new("Beam")
	beam.Attachment0 = a0
	beam.Attachment1 = a1
	beam.Color = ColorSequence.new(RED, WHITE)
	beam.Transparency = NumberSequence.new({
		NumberSequenceKeypoint.new(0, 0.35),
		NumberSequenceKeypoint.new(0.6, 0.8),
		NumberSequenceKeypoint.new(1, 1),
	})
	beam.Width0 = 5
	beam.Width1 = 2
	beam.LightEmission = 1
	beam.FaceCamera = true
	beam.Segments = 1
	beam.Parent = pad
	-- a little signpost with arrows up
	local post = P("Paal", Vector3.new(0.5, 7, 0.5), base * CFrame.new(8.5, 3.5, 0), WHITE, Enum.Material.Metal)
	post.CastShadow = false
	local board = P("Bord", Vector3.new(5.5, 2.4, 0.3), base * CFrame.new(8.5, 6.2, 0), RED)
	for _, face in { Enum.NormalId.Front, Enum.NormalId.Back } do
		Geo.label(board, face, "⬆ SVC OBBY ⬆", WHITE, Enum.Font.GothamBlack, 30)
	end
end

-- ── entry point ───────────────────────────────────────────────────────────

-- options: centre = world point the loop is centred above (e.g. the main pitch); launchNear = preferred ground
-- spot for the launch pad; launchFace = what the launch pad's sign faces (e.g. the spawn)
function Obby.Build(options: { centre: Vector3, launchNear: Vector3, launchFace: Vector3 }): string
	local old = workspace:FindFirstChild(ObbyShared.FOLDER)
	if old then
		old:Destroy()
	end
	local root = Geo.folder(workspace, ObbyShared.FOLDER)
	root:SetAttribute("Stages", #STAGES)

	-- lay out the pads: a loop that turns a little at every pad and climbs with every stage
	local n = #STAGES
	local function half(k: number): number
		return if k == 1 then START_HALF elseif k == n + 1 then FINISH_HALF else PAD_HALF
	end
	local pos = { Vector3.new(0, BASE_Y, 0) }
	local dirs = {}
	local heading = 0
	for k = 1, n do
		local dir = Vector3.new(math.sin(heading), 0, -math.cos(heading))
		dirs[k] = dir
		local dist = half(k) + STAGES[k].gap + half(k + 1)
		pos[k + 1] = pos[k] + dir * dist + Vector3.new(0, STAGES[k].rise, 0)
		heading += LOOP / n
	end
	dirs[n + 1] = dirs[n]
	local mn, mx = Vector3.new(math.huge, 0, math.huge), Vector3.new(-math.huge, 0, -math.huge)
	for _, p in pos do
		mn = Vector3.new(math.min(mn.X, p.X), 0, math.min(mn.Z, p.Z))
		mx = Vector3.new(math.max(mx.X, p.X), 0, math.max(mx.Z, p.Z))
	end
	local shift = Vector3.new(options.centre.X, 0, options.centre.Z) - (mn + mx) / 2
	local frames = {}
	for k = 1, n + 1 do
		local p = pos[k] + shift
		frames[k] = CFrame.lookAt(p, p + dirs[k])
	end

	local checkpoints = Geo.folder(root, "Checkpoints")
	local stagesFolder = Geo.folder(root, "Stages")
	for k = 1, n + 1 do
		local final = k == n + 1
		local title = if final then "Finish" else STAGES[k].title
		checkpoint(checkpoints, k, frames[k], half(k), title, final)
		if k == 1 then
			startArch(frames[k])
		elseif final then
			trophy(frames[k])
			local back = glowPad("TerugPad", frames[k] * CFrame.new(9.5, 0, 6), 6, BLUE, "TERUG")
			back.Name = "TerugPad"
			billboard(back, "⬇ Terug naar de club", 7.5, 120)
		end
	end
	for k = 1, n do
		local spec = STAGES[k]
		local m = Geo.model(stagesFolder, string.format("Stage%02d", k))
		m:SetAttribute("Title", spec.title)
		cur = m
		local F = frames[k]
		local z0 = -half(k)
		local s: Stage = {
			F = F,
			z0 = z0,
			z1 = z0 - spec.gap,
			gap = spec.gap,
			rise = spec.rise,
			at = function(x: number, y: number, z: number): CFrame
				return F * CFrame.new(x, y, z)
			end,
		}
		spec.build(s)
	end

	launchPad(root, options.launchNear, options.launchFace, frames[1].Position)

	local parts, movers = 0, 0
	for _, d in root:GetDescendants() do
		if d:IsA("BasePart") then
			parts += 1
			if not d.Anchored then
				movers += 1
			end
		end
	end
	return string.format(
		"SVC Obby: %d stages, %d parts (%d moving), top %.0f",
		n,
		parts,
		movers,
		frames[n + 1].Position.Y
	)
end

return Obby
