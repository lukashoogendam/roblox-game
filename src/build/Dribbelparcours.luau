--!strict
-- Dribbelparcours on pitch 3 (edit-time scenery; layout in ReplicatedStorage.Shared.DribbelCourse, runtime in
-- src/server/Dribbel and src/server/Modes/Dribbelparcours.luau). Four identical lanes side by side, each with a
-- start pad (ProximityPrompt "Oefenen" for free practice), a cone slalom, gates, a zig-zag between boards, a
-- plank over the ice, hurdles to chip the ball over and a goal to finish in; plus the leaderboard beside the
-- start. Cones, gate posts, boards, hurdles and the backstop only stop the ball (collision group SvcBalAlleen),
-- people walk straight through them.

local PhysicsService = game:GetService("PhysicsService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Ball = require(ReplicatedStorage.Shared.Ball)
local Course = require(ReplicatedStorage.Shared.DribbelCourse)
local Geo = require(script.Parent.Geo)

local Dribbelparcours = {}

local WHITE = Color3.fromRGB(245, 245, 245)
local RED = Color3.fromRGB(200, 16, 46)
local NAVY = Color3.fromRGB(20, 28, 56)
local ORANGE = Color3.fromRGB(245, 120, 30)
local YELLOW = Color3.fromRGB(255, 200, 60)
local GREEN = Color3.fromRGB(46, 160, 80)
local ICE = Color3.fromRGB(170, 215, 240)
local WOOD = Color3.fromRGB(150, 105, 65)
local BLUE = Color3.fromRGB(60, 120, 220)

local function quiet(p: BasePart, collide: boolean)
	p.CanCollide = collide
	p.CanTouch = false
	p.CanQuery = false
	p.CastShadow = false
end

-- stops the ball only
local function ballOnly(p: BasePart)
	p.CanCollide = true
	p.CanTouch = false
	p.CanQuery = false
	p.CollisionGroup = Ball.GROUP_ONLY
end

local function part(parent: Instance, name: string, size: Vector3, cf: CFrame, color: Color3, mat: Enum.Material?): Part
	local p = Geo.part(parent, name, size, cf, color, mat)
	quiet(p, false)
	return p
end

local function cyl(parent: Instance, name: string, h: number, d: number, cf: CFrame, color: Color3): Part
	local p = part(parent, name, Vector3.new(h, d, d), cf * CFrame.Angles(0, 0, math.rad(90)), color)
	p.Shape = Enum.PartType.Cylinder
	return p
end

-- a flat strip on the turf from (x1, z1) to (x2, z2) in frame space
local function strip(
	parent: Instance,
	frame: CFrame,
	x1: number,
	z1: number,
	x2: number,
	z2: number,
	w: number,
	color: Color3
)
	local dx, dz = x2 - x1, z2 - z1
	local len = math.sqrt(dx * dx + dz * dz)
	local cf = frame * CFrame.new((x1 + x2) / 2, 0.04, (z1 + z2) / 2) * CFrame.Angles(0, -math.atan2(dz, dx), 0)
	part(parent, "Line", Vector3.new(len + w, 0.06, w), cf, color)
end

local function sign(parent: BasePart, text: string, color: Color3, w: number, h: number, offsetY: number, dist: number)
	local bb = Instance.new("BillboardGui")
	bb.Size = UDim2.fromOffset(w, h)
	bb.StudsOffsetWorldSpace = Vector3.new(0, offsetY, 0)
	bb.MaxDistance = dist
	bb.LightInfluence = 0
	bb.Parent = parent
	local t = Instance.new("TextLabel")
	t.Size = UDim2.fromScale(1, 1)
	t.BackgroundColor3 = color
	t.TextColor3 = WHITE
	t.Font = Enum.Font.GothamBlack
	t.TextScaled = true
	t.Text = text
	t.Parent = bb
	local c = Instance.new("UICorner")
	c.CornerRadius = UDim.new(0.3, 0)
	c.Parent = t
	local pad = Instance.new("UIPadding")
	pad.PaddingLeft = UDim.new(0, 6)
	pad.PaddingRight = UDim.new(0, 6)
	pad.Parent = t
end

local function cone(parent: Instance, frame: CFrame, x: number, z: number)
	local m = Instance.new("Model")
	m.Name = "Cone"
	local base = part(m, "Base", Vector3.new(1.7, 0.2, 1.7), frame * CFrame.new(x, 0.1, z), ORANGE)
	ballOnly(base)
	local body = cyl(m, "Body", 2.2, 1.1, frame * CFrame.new(x, 1.2, z), ORANGE)
	ballOnly(body)
	cyl(m, "Stripe", 0.45, 1.0, frame * CFrame.new(x, 1.35, z), WHITE)
	cyl(m, "Tip", 0.5, 0.55, frame * CFrame.new(x, 2.45, z), ORANGE)
	m.Parent = parent
end

local function post(parent: Instance, frame: CFrame, x: number, z: number, h: number, color: Color3): Part
	local p = part(parent, "Post", Vector3.new(0.45, h, 0.45), frame * CFrame.new(x, h / 2, z), color)
	ballOnly(p)
	for i = 1, 3 do
		part(
			parent,
			"Stripe",
			Vector3.new(0.5, 0.35, 0.5),
			frame * CFrame.new(x, h * i / 4, z),
			if color == WHITE then RED else WHITE
		)
	end
	return p
end

local function board(parent: Instance, frame: CFrame, a: Vector2, b: Vector2, h: number, t: number)
	local d = b - a
	local cf = frame * CFrame.new((a.X + b.X) / 2, h / 2, (a.Y + b.Y) / 2) * CFrame.Angles(0, -math.atan2(d.Y, d.X), 0)
	local bd = part(parent, "Board", Vector3.new(d.Magnitude, h, t), cf, YELLOW)
	ballOnly(bd)
	return bd
end

local function buildLane(model: Model, courseFrame: CFrame, lane: number)
	local f = Course.laneFrame(courseFrame, lane)
	local folder = Instance.new("Folder")
	folder.Name = "Lane" .. lane
	folder:SetAttribute("Lane", lane)
	local H = Course.LANE_HALF
	local endX = Course.GOAL_X + Course.GOAL_D + 2

	-- side lines of the lane
	strip(folder, f, -4, -H, endX, -H, 0.35, WHITE)
	strip(folder, f, -4, H, endX, H, 0.35, WHITE)

	-- start pad with the practice prompt, and the start line
	local pad = cyl(folder, "StartPad", 0.3, 7, f * CFrame.new(0, 0.15, 0), RED)
	pad.Material = Enum.Material.Neon
	pad:SetAttribute("Lane", lane)
	cyl(folder, "StartPadRing", 0.32, 5.6, f * CFrame.new(0, 0.16, 0), WHITE).Material = Enum.Material.Neon
	sign(pad, "🏁 BAAN " .. lane, RED, 120, 36, 6, 160)
	local prompt = Instance.new("ProximityPrompt")
	prompt.Name = "Oefenen"
	prompt.ActionText = "Oefenen"
	prompt.ObjectText = "Dribbelparcours baan " .. lane
	prompt.HoldDuration = 0
	prompt.MaxActivationDistance = 10
	prompt.RequiresLineOfSight = false
	prompt.KeyboardKeyCode = Enum.KeyCode.E
	prompt.Parent = pad
	strip(folder, f, Course.CHECKPOINTS[1].x, -H, Course.CHECKPOINTS[1].x, H, 0.6, WHITE)

	-- slalom: pass each cone on the side of its green marker
	for _, c in Course.CONES do
		cone(folder, f, c.x, c.z)
		local mark = part(
			folder,
			"PassHere",
			Vector3.new(1.4, 0.07, 1.4),
			f * CFrame.new(c.x, 0.05, c.z + c.side * 3.2) * CFrame.Angles(0, math.rad(45), 0),
			GREEN,
			Enum.Material.Neon
		)
		mark.Transparency = 0.15
	end

	-- gates
	for i, g in Course.GATES do
		post(folder, f, g.x, g.z - g.half, 3.6, if i % 2 == 0 then WHITE else RED)
		post(folder, f, g.x, g.z + g.half, 3.6, if i % 2 == 0 then WHITE else RED)
		local banner = part(
			folder,
			"Banner",
			Vector3.new(0.15, 0.7, g.half * 2),
			f * CFrame.new(g.x, 3.4, g.z),
			if i % 2 == 0 then RED else NAVY,
			Enum.Material.Fabric
		)
		banner.CanCollide = false
		strip(folder, f, g.x, g.z - g.half, g.x, g.z + g.half, 0.3, YELLOW)
	end

	-- zig-zag between boards: mitred at the corners (Course.zigBoards), with a round post on every joint so the
	-- ball never catches on a board end
	local Z = Course.ZIG
	local bh, bt = Course.ZIG_BOARD_H, Course.ZIG_BOARD_T
	for _, s in { -1, 1 } do
		local pts = Course.zigBoards(s)
		for i = 1, #pts - 1 do
			board(folder, f, pts[i], pts[i + 1], bh, bt)
		end
		for i = 2, #pts - 1 do
			ballOnly(cyl(folder, "BoardJoint", bh, bt + 0.05, f * CFrame.new(pts[i].X, bh / 2, pts[i].Y), YELLOW))
		end
	end
	for i = 1, #Z - 1 do
		strip(folder, f, Z[i].X, Z[i].Y, Z[i + 1].X, Z[i + 1].Y, 0.25, YELLOW)
	end

	-- plank over the ice
	local P = Course.PLANK
	local ice = part(
		folder,
		"Ice",
		Vector3.new(P.rampOut - P.rampIn, 0.2, Course.ICE_HALF * 2),
		f * CFrame.new((P.rampIn + P.rampOut) / 2, 0.1, 0),
		ICE,
		Enum.Material.Ice
	)
	ice.Transparency = 0.1
	local rampLen = P.from - P.rampIn
	local up = Geo.wedge(
		folder,
		"RampUp",
		Vector3.new(P.half * 2, P.top, rampLen),
		f * CFrame.new(P.rampIn + rampLen / 2, P.top / 2, 0) * CFrame.Angles(0, math.rad(90), 0),
		WOOD,
		Enum.Material.WoodPlanks
	)
	up.CanTouch = false
	local plank = Geo.part(
		folder,
		"Plank",
		Vector3.new(P.to - P.from, P.top, P.half * 2),
		f * CFrame.new((P.from + P.to) / 2, P.top / 2, 0),
		WOOD,
		Enum.Material.WoodPlanks
	)
	plank.CanTouch = false
	local downLen = P.rampOut - P.to
	local down = Geo.wedge(
		folder,
		"RampDown",
		Vector3.new(P.half * 2, P.top, downLen),
		f * CFrame.new(P.to + downLen / 2, P.top / 2, 0) * CFrame.Angles(0, math.rad(-90), 0),
		WOOD,
		Enum.Material.WoodPlanks
	)
	down.CanTouch = false
	sign(plank, "🧊 Niet in het ijs!", BLUE, 150, 30, 5, 120)

	-- hurdles: chip the ball over (LOB)
	for _, x in Course.HURDLES do
		local hurdle = part(
			folder,
			"Hurdle",
			Vector3.new(0.3, Course.HURDLE_H - 0.25, H * 2),
			f * CFrame.new(x, 0.25 + (Course.HURDLE_H - 0.25) / 2, 0),
			RED
		)
		ballOnly(hurdle)
		part(folder, "HurdleTop", Vector3.new(0.34, 0.25, H * 2), f * CFrame.new(x, Course.HURDLE_H - 0.12, 0), WHITE)
		for _, s in { -1, 1 } do
			part(
				folder,
				"HurdleLeg",
				Vector3.new(0.3, Course.HURDLE_H, 0.3),
				f * CFrame.new(x, Course.HURDLE_H / 2, s * H),
				WHITE
			)
		end
	end
	local hurdleSign =
		part(folder, "HurdleSign", Vector3.new(1, 1, 1), f * CFrame.new(Course.HURDLES[1] - 4, 0.5, 0), WHITE)
	hurdleSign.Transparency = 1
	sign(hurdleSign, "⤴ LOB over de horden!", NAVY, 170, 30, 5, 120)

	-- checkpoints (blue lines with a number)
	for i, cp in Course.CHECKPOINTS do
		if i > 1 then
			strip(folder, f, cp.x, -H, cp.x, H, 0.4, BLUE)
			local flag = part(folder, "CheckpointFlag", Vector3.new(0.3, 4, 0.3), f * CFrame.new(cp.x, 2, H + 1), WHITE)
			sign(flag, tostring(i - 1), BLUE, 34, 34, 3, 120)
		end
	end

	-- the finish: shooting line and goal
	strip(folder, f, Course.SHOOT_LINE, -H, Course.SHOOT_LINE, H, 0.6, WHITE)
	local lineMark = part(folder, "ShootLine", Vector3.new(1, 1, 1), f * CFrame.new(Course.SHOOT_LINE, 0.5, 0), WHITE)
	lineMark.Transparency = 1
	sign(lineMark, "⚽ SCHIETLIJN", RED, 140, 30, 3, 120)
	local gx, hw, gh, gd = Course.GOAL_X, Course.GOAL_HALF, Course.GOAL_H, Course.GOAL_D
	local goal = Instance.new("Model")
	goal.Name = "FinishGoal"
	for _, s in { -1, 1 } do
		local p = Geo.part(
			goal,
			"Post",
			Vector3.new(0.4, gh, 0.4),
			f * CFrame.new(gx, gh / 2, s * (hw + 0.2)),
			WHITE,
			Enum.Material.Metal
		)
		p.CanTouch = false
		local side = Geo.part(
			goal,
			"NetSide",
			Vector3.new(gd, gh, 0.15),
			f * CFrame.new(gx + gd / 2, gh / 2, s * (hw + 0.2)),
			WHITE,
			Enum.Material.Fabric
		)
		side.Transparency = 0.6
		side.CanTouch = false
	end
	local bar = Geo.part(
		goal,
		"Crossbar",
		Vector3.new(0.4, 0.4, hw * 2 + 0.8),
		f * CFrame.new(gx, gh, 0),
		WHITE,
		Enum.Material.Metal
	)
	bar.CanTouch = false
	local back = Geo.part(
		goal,
		"NetBack",
		Vector3.new(0.15, gh, hw * 2 + 0.4),
		f * CFrame.new(gx + gd, gh / 2, 0),
		WHITE,
		Enum.Material.Fabric
	)
	back.Transparency = 0.6
	back.CanTouch = false
	local top = Geo.part(
		goal,
		"NetTop",
		Vector3.new(gd, 0.15, hw * 2 + 0.4),
		f * CFrame.new(gx + gd / 2, gh, 0),
		WHITE,
		Enum.Material.Fabric
	)
	top.Transparency = 0.6
	top.CanTouch = false
	sign(bar, "🏁 FINISH", GREEN, 130, 36, 2.6, 200)
	goal.Parent = folder
	-- a snow wall behind the goal keeps missed shots close
	local wall = part(
		folder,
		"Backstop",
		Vector3.new(1.5, 3, H * 2),
		f * CFrame.new(gx + gd + 6, 1.5, 0),
		Color3.fromRGB(250, 252, 255),
		Enum.Material.Snow
	)
	ballOnly(wall)

	folder.Parent = model
end

local function buildBoard(model: Model, courseFrame: CFrame)
	local W, H = 26, 13
	local at = courseFrame * CFrame.new(Course.BOARD) * CFrame.Angles(0, math.pi, 0)
	local b = Geo.part(model, "Scorebord", Vector3.new(W, H, 0.6), at * CFrame.new(0, 3 + H / 2, 0), NAVY)
	b.CanTouch = false
	for _, s in { -1, 1 } do
		Geo.part(
			model,
			"BoardLeg",
			Vector3.new(0.6, 3.2, 0.6),
			at * CFrame.new(s * (W / 2 - 2), 1.6, 0.2),
			Color3.fromRGB(120, 124, 138),
			Enum.Material.Metal
		).CanTouch =
			false
	end
	local sg = Instance.new("SurfaceGui")
	sg.Name = "Board"
	sg.Face = Enum.NormalId.Front
	sg.SizingMode = Enum.SurfaceGuiSizingMode.PixelsPerStud
	sg.PixelsPerStud = 30
	sg.LightInfluence = 0
	sg.MaxDistance = 220
	sg.Parent = b
	local function text(
		name: string,
		pos: UDim2,
		size: UDim2,
		value: string,
		color: Color3,
		align: Enum.TextXAlignment?
	)
		local t = Instance.new("TextLabel")
		t.Name = name
		t.Position = pos
		t.Size = size
		t.BackgroundTransparency = 1
		t.Text = value
		t.TextColor3 = color
		t.Font = Enum.Font.GothamBlack
		t.TextScaled = true
		t.TextXAlignment = align or Enum.TextXAlignment.Center
		t.Parent = sg
		return t
	end
	local band = Instance.new("Frame")
	band.Size = UDim2.fromScale(1, 0.15)
	band.BackgroundColor3 = RED
	band.BorderSizePixel = 0
	band.Parent = sg
	text(
		"Title",
		UDim2.fromScale(0.02, 0.015),
		UDim2.fromScale(0.96, 0.12),
		"🏆 DRIBBELPARCOURS - snelste tijden",
		WHITE
	)
	text(
		"AllHead",
		UDim2.fromScale(0.03, 0.17),
		UDim2.fromScale(0.45, 0.08),
		"Aller tijden",
		YELLOW,
		Enum.TextXAlignment.Left
	)
	text(
		"DayHead",
		UDim2.fromScale(0.53, 0.17),
		UDim2.fromScale(0.45, 0.08),
		"Vandaag",
		YELLOW,
		Enum.TextXAlignment.Left
	)
	for i = 1, 10 do
		local y = 0.26 + (i - 1) * 0.068
		text("All" .. i, UDim2.fromScale(0.03, y), UDim2.fromScale(0.45, 0.06), "", WHITE, Enum.TextXAlignment.Left)
		text("Day" .. i, UDim2.fromScale(0.53, y), UDim2.fromScale(0.45, 0.06), "", WHITE, Enum.TextXAlignment.Left)
	end
	local divider = Instance.new("Frame")
	divider.Position = UDim2.fromScale(0.5, 0.18)
	divider.Size = UDim2.new(0, 4, 0.78, 0)
	divider.BackgroundColor3 = WHITE
	divider.BackgroundTransparency = 0.6
	divider.BorderSizePixel = 0
	divider.Parent = sg
end

-- pitch: the Pitch3 model (its Surface part); returns a summary
function Dribbelparcours.Build(root: Instance, pitch: Model?): string
	local surface = pitch and pitch:FindFirstChild("Surface")
	if not (surface and surface:IsA("BasePart")) then
		return "dribbelparcours: no pitch 3"
	end
	pcall(function()
		if not PhysicsService:IsCollisionGroupRegistered(Ball.GROUP_ONLY) then
			PhysicsService:RegisterCollisionGroup(Ball.GROUP_ONLY)
		end
		if not PhysicsService:IsCollisionGroupRegistered(Ball.GROUP) then
			PhysicsService:RegisterCollisionGroup(Ball.GROUP)
		end
		PhysicsService:CollisionGroupSetCollidable(Ball.GROUP_ONLY, "Default", false)
	end)
	local top = surface.Position.Y + surface.Size.Y / 2
	local rot = surface.CFrame.Rotation
	if surface.Size.Z > surface.Size.X then
		rot *= CFrame.Angles(0, math.pi / 2, 0)
	end
	local courseFrame = CFrame.new(surface.Position.X, top, surface.Position.Z) * rot * CFrame.new(Course.START_X, 0, 0)
	local model = Instance.new("Model")
	model.Name = Course.MODEL
	model:SetAttribute("Frame", courseFrame)
	for lane = 1, Course.LANES do
		buildLane(model, courseFrame, lane)
	end
	buildBoard(model, courseFrame)
	model.Parent = root
	local parts = 0
	for _, d in model:GetDescendants() do
		if d:IsA("BasePart") then
			parts += 1
		end
	end
	return string.format("dribbelparcours: %d lanes, %d parts", Course.LANES, parts)
end

return Dribbelparcours
