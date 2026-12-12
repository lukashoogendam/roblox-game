--!strict
-- Builds the temporary playing area of "Wedstrijd op veld 1" in the middle of pitch 1: white lines, a centre
-- circle, corner flags, two youth goals (with a GoalZone each, like the map's goals) and the ball.
-- Everything goes into one Folder that the mode hands to its janitor.

local Arena = {}

local S = 3 -- studs per metre
local LINE_W = 0.5
local GOAL_W = 6 * S -- a bit wider than a real youth goal (5 m): more goals, more fun
local GOAL_H = 2.2 * S
local GOAL_D = 1.6 * S
local POST = 0.45
Arena.BALL_SIZE = 2.2
Arena.GOAL_HALF_W = GOAL_W / 2 - POST / 2
Arena.GOAL_H = GOAL_H
Arena.CIRCLE_R = 5 * S

local WHITE = Color3.fromRGB(245, 245, 245)
local RED = Color3.fromRGB(200, 16, 46)
local GREEN = Color3.fromRGB(46, 160, 80)

export type Goal = {
	side: number, -- -1 or 1 along the field X
	model: Model,
	zone: BasePart,
	mouth: CFrame, -- centre of the goal line on the ground, looking into the field
	confetti: ParticleEmitter,
}

export type Built = {
	folder: Folder,
	frame: CFrame, -- centre spot on the turf; X along the field, Y up
	halfL: number,
	halfW: number,
	goals: { [number]: Goal }, -- by side (-1 / 1)
	ball: Part,
}

local function part(parent: Instance, name: string, size: Vector3, cf: CFrame, color: Color3, mat: Enum.Material?): Part
	local p = Instance.new("Part")
	p.Name = name
	p.Size = size
	p.CFrame = cf
	p.Color = color
	p.Material = mat or Enum.Material.SmoothPlastic
	p.Anchored = true
	p.CanCollide = false
	p.CanQuery = false
	p.CanTouch = false
	p.CastShadow = false
	p.TopSurface = Enum.SurfaceType.Smooth
	p.BottomSurface = Enum.SurfaceType.Smooth
	p.Parent = parent
	return p
end

local function line(parent: Instance, frame: CFrame, x1: number, z1: number, x2: number, z2: number)
	local dx, dz = x2 - x1, z2 - z1
	local len = math.sqrt(dx * dx + dz * dz)
	local mid = frame * CFrame.new((x1 + x2) / 2, 0.06, (z1 + z2) / 2)
	local cf = mid * CFrame.Angles(0, -math.atan2(dz, dx), 0)
	part(parent, "Line", Vector3.new(len + LINE_W, 0.08, LINE_W), cf, WHITE)
end

local function goal(parent: Instance, frame: CFrame, halfL: number, side: number, accent: Color3): Goal
	local m = Instance.new("Model")
	m.Name = if side < 0 then "GoalSVC" else "GoalKerstFC"
	-- the mouth looks into the field (towards -side along X)
	local mouth = frame
		* CFrame.new(side * halfL, 0, 0)
		* CFrame.Angles(0, if side < 0 then -math.pi / 2 else math.pi / 2, 0)
	-- in mouth space: +Z points out of the field (behind the goal), X across
	local function at(x: number, y: number, z: number): CFrame
		return mouth * CFrame.new(x, y, z)
	end
	local hw = GOAL_W / 2
	for _, s in { -1, 1 } do
		local p =
			part(m, "Post", Vector3.new(POST, GOAL_H, POST), at(s * hw, GOAL_H / 2, 0), WHITE, Enum.Material.Metal)
		p.CanCollide = true
		-- coloured stripes so you can see whose goal it is
		for i = 1, 3 do
			part(m, "Stripe", Vector3.new(POST + 0.06, 0.5, POST + 0.06), at(s * hw, i * GOAL_H / 4, 0), accent)
		end
		local back = part(
			m,
			"BackPost",
			Vector3.new(POST * 0.6, GOAL_H * 0.6, POST * 0.6),
			at(s * hw, GOAL_H * 0.3, GOAL_D),
			WHITE,
			Enum.Material.Metal
		)
		back.CanCollide = true
		local netSide = part(
			m,
			"NetSide",
			Vector3.new(0.2, GOAL_H, GOAL_D),
			at(s * hw, GOAL_H / 2, GOAL_D / 2),
			WHITE,
			Enum.Material.Fabric
		)
		netSide.Transparency = 0.6
		netSide.CanCollide = true
	end
	local bar =
		part(m, "Crossbar", Vector3.new(GOAL_W + POST, POST, POST), at(0, GOAL_H, 0), WHITE, Enum.Material.Metal)
	bar.CanCollide = true
	local net =
		part(m, "NetBack", Vector3.new(GOAL_W, GOAL_H, 0.2), at(0, GOAL_H / 2, GOAL_D), WHITE, Enum.Material.Fabric)
	net.Transparency = 0.6
	net.CanCollide = true
	local top =
		part(m, "NetTop", Vector3.new(GOAL_W, 0.2, GOAL_D), at(0, GOAL_H, GOAL_D / 2), WHITE, Enum.Material.Fabric)
	top.Transparency = 0.6
	top.CanCollide = true
	local zone = part(
		m,
		"GoalZone",
		Vector3.new(GOAL_W - POST, GOAL_H - 0.3, GOAL_D - 0.3),
		at(0, GOAL_H / 2, GOAL_D / 2 + 0.15),
		WHITE
	)
	zone.Transparency = 1
	-- confetti cannon above the crossbar
	local holder = part(m, "Confetti", Vector3.new(GOAL_W, 0.2, 1), at(0, GOAL_H + 0.6, 0), WHITE)
	holder.Transparency = 1
	local e = Instance.new("ParticleEmitter")
	e.Rate = 0
	e.Lifetime = NumberRange.new(1.8, 2.8)
	e.Speed = NumberRange.new(16, 28)
	e.SpreadAngle = Vector2.new(40, 40)
	e.EmissionDirection = Enum.NormalId.Top
	e.Acceleration = Vector3.new(0, -22, 0)
	e.Drag = 1.2
	e.Rotation = NumberRange.new(0, 360)
	e.RotSpeed = NumberRange.new(-260, 260)
	e.Size = NumberSequence.new(0.5)
	e.LightEmission = 0.3
	e.Color = ColorSequence.new({
		ColorSequenceKeypoint.new(0, RED),
		ColorSequenceKeypoint.new(0.33, WHITE),
		ColorSequenceKeypoint.new(0.66, Color3.fromRGB(255, 200, 60)),
		ColorSequenceKeypoint.new(1, GREEN),
	})
	e.Shape = Enum.ParticleEmitterShape.Box
	e.Parent = holder
	-- a team sign above the goal
	local bb = Instance.new("BillboardGui")
	bb.Size = UDim2.fromOffset(170, 48)
	bb.StudsOffsetWorldSpace = Vector3.new(0, 3.2, 0)
	bb.MaxDistance = 260
	bb.LightInfluence = 0
	bb.Parent = bar
	local t = Instance.new("TextLabel")
	t.Size = UDim2.fromScale(1, 1)
	t.BackgroundColor3 = accent
	t.TextColor3 = WHITE
	t.Font = Enum.Font.GothamBlack
	t.TextScaled = true
	t.Text = if side < 0 then "⚽ Doel SVC" else "🎄 Doel Kerst-FC"
	t.Parent = bb
	local corner = Instance.new("UICorner")
	corner.CornerRadius = UDim.new(0.3, 0)
	corner.Parent = t
	local pad = Instance.new("UIPadding")
	pad.PaddingLeft = UDim.new(0, 8)
	pad.PaddingRight = UDim.new(0, 8)
	pad.PaddingTop = UDim.new(0, 4)
	pad.PaddingBottom = UDim.new(0, 4)
	pad.Parent = t
	m.Parent = parent
	return { side = side, model = m, zone = zone, mouth = mouth, confetti = e }
end

local function flag(parent: Instance, frame: CFrame, x: number, z: number, color: Color3)
	local pole = part(parent, "CornerFlag", Vector3.new(0.25, 4.5, 0.25), frame * CFrame.new(x, 2.25, z), WHITE)
	part(
		pole,
		"Flag",
		Vector3.new(0.08, 1.2, 1.6),
		frame * CFrame.new(x, 3.8, z + (if z < 0 then 0.8 else -0.8)),
		color,
		Enum.Material.Fabric
	)
end

function Arena.ball(parent: Instance, cf: CFrame): Part
	local d = Arena.BALL_SIZE
	local ball = Instance.new("Part")
	ball.Name = "Voetbal"
	ball.Shape = Enum.PartType.Ball
	ball.Size = Vector3.new(d, d, d)
	ball.Color = WHITE
	ball.Material = Enum.Material.SmoothPlastic
	ball.CFrame = cf
	ball.Anchored = false
	ball.CanCollide = true
	ball.CanQuery = false
	ball.CanTouch = false
	ball.CustomPhysicalProperties = PhysicalProperties.new(0.3, 0.4, 0.55, 1, 1)
	-- black patches so the spin shows
	for i, rot in { CFrame.identity, CFrame.Angles(0, 0, math.pi / 2), CFrame.Angles(math.pi / 2, 0, 0) } do
		local band = Instance.new("Part")
		band.Name = "Band" .. i
		band.Shape = Enum.PartType.Cylinder
		band.Size = Vector3.new(0.3, d + 0.04, d + 0.04)
		band.Color = if i == 1 then RED else Color3.fromRGB(30, 30, 40)
		band.Material = Enum.Material.SmoothPlastic
		band.CFrame = cf * rot
		band.CanCollide = false
		band.CanQuery = false
		band.CanTouch = false
		band.Massless = true
		band.Parent = ball
		local w = Instance.new("WeldConstraint")
		w.Part0 = ball
		w.Part1 = band
		w.Parent = band
	end
	local a0 = Instance.new("Attachment")
	a0.Name = "TrailTop"
	a0.Position = Vector3.new(0, 0.5, 0)
	a0.Parent = ball
	local a1 = Instance.new("Attachment")
	a1.Name = "TrailBottom"
	a1.Position = Vector3.new(0, -0.5, 0)
	a1.Parent = ball
	local trail = Instance.new("Trail")
	trail.Attachment0 = a0
	trail.Attachment1 = a1
	trail.Lifetime = 0.3
	trail.Color = ColorSequence.new(WHITE, RED)
	trail.Transparency = NumberSequence.new(0.3, 1)
	trail.LightEmission = 0.4
	trail.FaceCamera = true
	trail.Enabled = false
	trail.Parent = ball
	-- a bouncing marker so you can always find the ball
	local bb = Instance.new("BillboardGui")
	bb.Name = "Marker"
	bb.Size = UDim2.fromOffset(34, 34)
	bb.StudsOffsetWorldSpace = Vector3.new(0, 3, 0)
	bb.AlwaysOnTop = true
	bb.MaxDistance = 400
	bb.LightInfluence = 0
	bb.Parent = ball
	local t = Instance.new("TextLabel")
	t.Name = "Arrow"
	t.Size = UDim2.fromScale(1, 1)
	t.BackgroundTransparency = 1
	t.TextColor3 = Color3.fromRGB(255, 200, 60)
	t.TextStrokeTransparency = 0.2
	t.Font = Enum.Font.GothamBlack
	t.TextScaled = true
	t.Text = "▼"
	t.Parent = bb
	ball.Parent = parent
	return ball
end

-- surface: pitch 1's Surface part; halfL/halfW in studs
function Arena.build(surface: BasePart, halfL: number, halfW: number): Built
	local folder = Instance.new("Folder")
	folder.Name = "VoetbalVeld"
	local top = surface.Position.Y + surface.Size.Y / 2
	-- along the pitch's long side, like the real pitch
	local rot = surface.CFrame.Rotation
	if surface.Size.Z > surface.Size.X then
		rot *= CFrame.Angles(0, math.pi / 2, 0)
	end
	local frame = CFrame.new(surface.Position.X, top, surface.Position.Z) * rot
	local lines = Instance.new("Folder")
	lines.Name = "Lines"
	lines.Parent = folder
	line(lines, frame, -halfL, -halfW, halfL, -halfW)
	line(lines, frame, -halfL, halfW, halfL, halfW)
	line(lines, frame, -halfL, -halfW, -halfL, halfW)
	line(lines, frame, halfL, -halfW, halfL, halfW)
	line(lines, frame, 0, -halfW, 0, halfW)
	local r, segs = Arena.CIRCLE_R, 28
	for i = 0, segs - 1 do
		local a1, a2 = i / segs * math.pi * 2, (i + 1) / segs * math.pi * 2
		line(lines, frame, math.cos(a1) * r, math.sin(a1) * r, math.cos(a2) * r, math.sin(a2) * r)
	end
	part(lines, "CentreSpot", Vector3.new(1.2, 0.09, 1.2), frame * CFrame.new(0, 0.06, 0), WHITE)
	-- goal areas
	for _, side in { -1, 1 } do
		local x0 = side * halfL
		local depth, half = 4 * S, Arena.GOAL_HALF_W + 3 * S
		line(lines, frame, x0, -half, x0 - side * depth, -half)
		line(lines, frame, x0, half, x0 - side * depth, half)
		line(lines, frame, x0 - side * depth, -half, x0 - side * depth, half)
	end
	for _, sx in { -1, 1 } do
		for _, sz in { -1, 1 } do
			flag(folder, frame, sx * halfL, sz * halfW, if sx < 0 then RED else GREEN)
		end
	end
	local goals = {
		[-1] = goal(folder, frame, halfL, -1, RED),
		[1] = goal(folder, frame, halfL, 1, GREEN),
	}
	local ball = Arena.ball(folder, frame * CFrame.new(0, Arena.BALL_SIZE / 2 + 0.1, 0))
	folder.Parent = workspace
	return { folder = folder, frame = frame, halfL = halfL, halfW = halfW, goals = goals, ball = ball }
end

-- is a world position inside the goal's net (the GoalZone box)?
function Arena.inGoal(g: Goal, pos: Vector3, radius: number): boolean
	local lp = g.zone.CFrame:PointToObjectSpace(pos)
	local half = g.zone.Size / 2
	-- the whole ball must be over the line (zone Z starts just behind the line)
	return math.abs(lp.X) <= half.X
		and math.abs(lp.Y) <= half.Y + radius
		and lp.Z >= -half.Z + radius * 0.6 - 0.3
		and lp.Z <= half.Z + radius
end

return Arena
