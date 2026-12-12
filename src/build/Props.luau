--!strict
-- Pitch-side furniture, one item per call: floodlight masts, advertising boards, dugouts, movable goals,
-- fence runs and ball-stop nets. Placement (from the site survey) lives in Grounds.luau.
-- Positions are map metres (+x east, +y north); `cf` arguments are world CFrames whose -Z (LookVector)
-- points at the pitch.

local Geo = require(script.Parent.Geo)
local PropModels = require(script.Parent.PropModels)

local S = Geo.S
local C = Geo.COLORS
local part = Geo.part

local Props = {}

Props.GALVANISED = Color3.fromRGB(175, 178, 180)
local DARK = Color3.fromRGB(55, 58, 62)
local FLOOD = Color3.fromRGB(235, 240, 255)
local WHITE = Color3.fromRGB(245, 245, 245)
local NET = Color3.fromRGB(235, 235, 235)

-- World CFrame at map point (x, y), `h` studs up, local -Z facing the map direction (dx, dy).
function Props.facing(x: number, y: number, h: number, dx: number, dy: number): CFrame
	local p = Geo.toWorld(x, y, h)
	return CFrame.lookAt(p, p + Vector3.new(dx, 0, -dy))
end

-- A horizontal bar/panel between map points a and b, from y0 to y1 metres above `base` studs.
function Props.span(
	parent: Instance,
	name: string,
	a: Geo.Pt,
	b: Geo.Pt,
	base: number,
	y0: number,
	y1: number,
	thick: number,
	color: Color3,
	material: Enum.Material?
): Part
	local dx, dy = b[1] - a[1], b[2] - a[2]
	local len = math.sqrt(dx * dx + dy * dy)
	local mid = Geo.toWorld((a[1] + b[1]) / 2, (a[2] + b[2]) / 2, base + (y0 + y1) / 2 * S)
	local cf = CFrame.new(mid) * CFrame.Angles(0, math.atan2(dy, dx), 0)
	return part(parent, name, Vector3.new(len * S, (y1 - y0) * S, thick * S), cf, color, material)
end

function Props.post(parent: Instance, name: string, x: number, y: number, h: number, thick: number, color: Color3): Part
	return part(
		parent,
		name,
		Vector3.new(thick * S, h * S, thick * S),
		CFrame.new(Geo.toWorld(x, y, h * S / 2)),
		color,
		Enum.Material.Metal
	)
end

-- Floodlight mast at (x, y), heads aimed along (dx, dy).
-- style "double": galvanised mast with two rectangular floods side by side (main pitches);
-- style "led": slim mast with one flat LED head (training pitch).
function Props.Floodlight(parent: Instance, x: number, y: number, height: number, dx: number, dy: number, style: string)
	local m = Geo.model(parent, "Floodlight")
	local led = style == "led"
	local r = if led then 0.3 else 0.45
	local base = Props.facing(x, y, 0, dx, dy)
	local mast = part(
		m,
		"Mast",
		Vector3.new(height * S, r * S, r * S),
		base * CFrame.new(0, height * S / 2, 0) * CFrame.Angles(0, 0, math.rad(90)),
		Props.GALVANISED,
		Enum.Material.Metal
	)
	mast.Shape = Enum.PartType.Cylinder
	local head = base * CFrame.new(0, height * S, -0.3 * S)
	if led then
		part(m, "Arm", Vector3.new(0.12 * S, 0.12 * S, 1.0 * S), head, Props.GALVANISED, Enum.Material.Metal)
		local cf = head * CFrame.new(0, -0.1 * S, -0.7 * S) * CFrame.Angles(math.rad(-25), 0, 0)
		part(m, "LedHead", Vector3.new(1.0 * S, 0.12 * S, 0.6 * S), cf, DARK, Enum.Material.Metal)
		part(
			m,
			"Lamp",
			Vector3.new(0.9 * S, 0.04 * S, 0.5 * S),
			cf * CFrame.new(0, -0.08 * S, 0),
			FLOOD,
			Enum.Material.Neon
		).CanCollide =
			false
	elseif PropModels.place(m, "FloodHead", head, { width = 2.8 * S, centre = true, name = "FloodHead" }) then
		return -- stored twin-flood mesh (lamps facing local -Z)
	else
		part(m, "Crossbar", Vector3.new(2.6 * S, 0.15 * S, 0.15 * S), head, Props.GALVANISED, Enum.Material.Metal)
		for _, sx in { -0.7, 0.7 } do
			local cf = head * CFrame.new(sx * S, 0, -0.35 * S) * CFrame.Angles(math.rad(-30), 0, 0)
			part(m, "Flood", Vector3.new(1.1 * S, 0.75 * S, 0.25 * S), cf, DARK, Enum.Material.Metal)
			part(
				m,
				"Lamp",
				Vector3.new(0.95 * S, 0.6 * S, 0.05 * S),
				cf * CFrame.new(0, 0, -0.14 * S),
				FLOOD,
				Enum.Material.Neon
			).CanCollide =
				false
		end
	end
end

-- Fence run between map points a and b (ground level `base` studs).
-- h <= 1.3 m: galvanised tube railing (top + mid rail); taller: mesh panel with a top rail.
-- Posts every `postGap` metres, including both ends.
function Props.FenceRun(parent: Instance, a: Geo.Pt, b: Geo.Pt, h: number, base: number, color: Color3?)
	local dx, dy = b[1] - a[1], b[2] - a[2]
	local len = math.sqrt(dx * dx + dy * dy)
	if len < 0.2 then
		return
	end
	local col = color or Props.GALVANISED
	local railing = h <= 1.3
	if railing then
		Props.span(parent, "Rail", a, b, base, h - 0.06, h, 0.06, col, Enum.Material.Metal).CanCollide = true
		Props.span(parent, "Rail", a, b, base, h * 0.45 - 0.03, h * 0.45 + 0.03, 0.05, col, Enum.Material.Metal).CanCollide =
			true
	else
		local mesh = Props.span(parent, "Mesh", a, b, base, 0.05, h, 0.04, col, Enum.Material.DiamondPlate)
		mesh.Transparency = 0.6
		Props.span(parent, "Rail", a, b, base, h - 0.05, h, 0.06, col, Enum.Material.Metal)
	end
	local gap = if railing then 2.5 else 3
	local n = math.max(1, math.ceil(len / gap))
	for i = 0, n do
		local t = i / n
		Props.post(parent, "Post", a[1] + dx * t, a[2] + dy * t, h + 0.05, if railing then 0.08 else 0.1, col)
	end
end

-- Advertising board mounted in front of the railing; cf -Z faces the pitch, bottom on `cf`.
function Props.Board(parent: Instance, cf: CFrame, length: number, text: string, bg: Color3, fg: Color3)
	local board = part(
		parent,
		"Board",
		Vector3.new(length * S, 0.85 * S, 0.06 * S),
		cf * CFrame.new(0, (0.15 + 0.425) * S, 0),
		bg,
		Enum.Material.SmoothPlastic
	)
	Geo.label(board, Enum.NormalId.Front, text, fg, Enum.Font.GothamBlack, 20)
end

-- Dugout of `length` m, cf -Z towards the pitch (open side), cf on the ground.
-- style "clear": transparent polycarbonate shell, red/orange/white bucket seats (club photo);
-- style "grey": grey steel shelter with a plain bench.
function Props.Dugout(parent: Instance, cf: CFrame, length: number, style: string)
	local m = Geo.model(parent, "Dugout")
	local clear = style == "clear"
	local shell = if clear then Color3.fromRGB(190, 200, 210) else Color3.fromRGB(120, 124, 128)
	local mat = if clear then Enum.Material.Glass else Enum.Material.Metal
	local tr = if clear then 0.45 else 0
	local hl = length / 2
	part(
		m,
		"Floor",
		Vector3.new(length * S, 0.15 * S, 1.6 * S),
		cf * CFrame.new(0, 0.07 * S, 0),
		C.concrete,
		Enum.Material.Concrete
	)
	local pieces = {
		{ "Shell", Vector3.new(length, 2.0, 0.1), CFrame.new(0, 1.0 * S, 0.75 * S) },
		{
			"ShellRoof",
			Vector3.new(length, 0.1, 1.8),
			CFrame.new(0, 2.05 * S, 0.05 * S) * CFrame.Angles(math.rad(8), 0, 0),
		},
		{ "ShellSide", Vector3.new(0.1, 2.0, 1.6), CFrame.new(-hl * S, 1.0 * S, 0) },
		{ "ShellSide", Vector3.new(0.1, 2.0, 1.6), CFrame.new(hl * S, 1.0 * S, 0) },
	}
	for _, pc in pieces do
		local p = part(m, pc[1], pc[2] * S, cf * pc[3], shell, mat)
		p.Transparency = tr
	end
	if clear then
		local seatColors = { C.clubRed, C.clubOrange, Color3.fromRGB(245, 245, 245) }
		local n = math.floor((length - 0.6) / 0.7)
		for i = 0, n - 1 do
			part(
				m,
				"Seat",
				Vector3.new(0.55 * S, 0.9 * S, 0.5 * S),
				cf * CFrame.new((-(n - 1) * 0.35 + i * 0.7) * S, 0.6 * S, 0.4 * S),
				seatColors[i % #seatColors + 1],
				Enum.Material.Plastic
			)
		end
	else
		part(
			m,
			"Bench",
			Vector3.new((length - 0.4) * S, 0.45 * S, 0.45 * S),
			cf * CFrame.new(0, 0.45 * S, 0.4 * S),
			C.trunk,
			Enum.Material.Wood
		)
	end
end

-- Movable goal: cf at the middle of the goal line on the ground, -Z = into the field (mouth).
-- flat = lying on its back (as found on the P2 strip).
function Props.MobileGoal(parent: Instance, cf: CFrame, width: number, height: number, depth: number, flat: boolean?)
	local m = Geo.model(parent, "MobileGoal")
	local post = 0.08
	local hw = width / 2
	local root = if flat then cf * CFrame.new(0, post * S / 2, 0) * CFrame.Angles(math.rad(-90), 0, 0) else cf
	for _, sx in { -hw, hw } do
		part(
			m,
			"Post",
			Vector3.new(post * S, height * S, post * S),
			root * CFrame.new(sx * S, height * S / 2, 0),
			WHITE,
			Enum.Material.Metal
		)
	end
	part(
		m,
		"Crossbar",
		Vector3.new(width * S + post * S, post * S, post * S),
		root * CFrame.new(0, height * S, 0),
		WHITE,
		Enum.Material.Metal
	)
	if flat then
		local net =
			part(m, "Net", Vector3.new(width * S, height * S, 0.1), root * CFrame.new(0, height * S / 2, 0), NET)
		net.Transparency = 0.6
		net.Material = Enum.Material.Fabric
		return
	end
	-- ground frame: two side bars and a back bar
	for _, sx in { -hw, hw } do
		part(
			m,
			"GroundBar",
			Vector3.new(post * S, post * S, depth * S),
			cf * CFrame.new(sx * S, post * S / 2, depth / 2 * S),
			WHITE,
			Enum.Material.Metal
		)
	end
	part(
		m,
		"GroundBar",
		Vector3.new(width * S, post * S, post * S),
		cf * CFrame.new(0, post * S / 2, depth * S),
		WHITE,
		Enum.Material.Metal
	)
	-- sloping back net from the crossbar to the back bar, triangular side nets
	local slope = math.sqrt(depth * depth + height * height)
	local back = part(
		m,
		"NetBack",
		Vector3.new(width * S, slope * S, 0.1),
		cf * CFrame.new(0, height / 2 * S, depth / 2 * S) * CFrame.Angles(-math.atan2(depth, height), 0, 0),
		NET,
		Enum.Material.Fabric
	)
	back.Transparency = 0.55
	back.CanCollide = false
	for _, sx in { -hw, hw } do
		local side = Geo.wedge(
			m,
			"NetSide",
			Vector3.new(0.1, height * S, depth * S),
			cf * CFrame.new(sx * S, height / 2 * S, depth / 2 * S) * CFrame.Angles(0, math.pi, 0),
			NET,
			Enum.Material.Fabric
		)
		side.Transparency = 0.55
		side.CanCollide = false
	end
end

-- Ball-stop net run between map points a and b: dark mesh on galvanised poles every ~6 m.
function Props.BallNet(parent: Instance, a: Geo.Pt, b: Geo.Pt, h: number)
	local net = Props.span(parent, "Net", a, b, 0, 0.3, h, 0.03, Color3.fromRGB(28, 36, 32), Enum.Material.Fabric)
	net.Transparency = 0.62
	Props.span(parent, "NetCable", a, b, 0, h - 0.04, h, 0.04, Props.GALVANISED, Enum.Material.Metal).CanCollide = false
	local dx, dy = b[1] - a[1], b[2] - a[2]
	local n = math.max(1, math.ceil(math.sqrt(dx * dx + dy * dy) / 6))
	for i = 0, n do
		Props.post(parent, "NetPole", a[1] + dx * i / n, a[2] + dy * i / n, h, 0.14, Props.GALVANISED)
	end
end

return Props
