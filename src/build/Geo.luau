--!strict
-- Shared geometry + part helpers for the map builders.
-- Map data is in metres (+x = east, +y = north); Roblox world uses studs (+X = east, -Z = north).

local Geo = {}

Geo.S = 3 -- studs per metre
Geo.GROUND_Y = 0

export type Pt = { number }
export type Box = { cx: number, cy: number, L: number, W: number, a: number }

function Geo.toWorld(x: number, y: number, h: number): Vector3
	return Vector3.new(x * Geo.S, h, -y * Geo.S)
end

function Geo.pointInPoly(x: number, y: number, pts: { Pt }): boolean
	local inside = false
	local n = #pts
	local j = n
	for i = 1, n do
		local xi, yi = pts[i][1], pts[i][2]
		local xj, yj = pts[j][1], pts[j][2]
		if (yi > y) ~= (yj > y) and x < (xj - xi) * (y - yi) / (yj - yi) + xi then
			inside = not inside
		end
		j = i
	end
	return inside
end

function Geo.distToSegment(px: number, py: number, ax: number, ay: number, bx: number, by: number): number
	local dx, dy = bx - ax, by - ay
	local len2 = dx * dx + dy * dy
	local t = if len2 > 0 then math.clamp(((px - ax) * dx + (py - ay) * dy) / len2, 0, 1) else 0
	local qx, qy = ax + t * dx - px, ay + t * dy - py
	return math.sqrt(qx * qx + qy * qy)
end

-- Minimum-area oriented bounding box; L is always the long side, a its angle (radians, CCW from east).
function Geo.obb(pts: { Pt }): Box
	local best: Box? = nil
	local bestArea = math.huge
	for i = 1, #pts - 1 do
		local a = math.atan2(pts[i + 1][2] - pts[i][2], pts[i + 1][1] - pts[i][1])
		local c, s = math.cos(a), math.sin(a)
		local umin, umax, vmin, vmax = math.huge, -math.huge, math.huge, -math.huge
		for _, p in pts do
			local u = p[1] * c + p[2] * s
			local v = -p[1] * s + p[2] * c
			umin, umax = math.min(umin, u), math.max(umax, u)
			vmin, vmax = math.min(vmin, v), math.max(vmax, v)
		end
		local area = (umax - umin) * (vmax - vmin)
		if area < bestArea and area > 0 then
			bestArea = area
			local uc, vc = (umin + umax) / 2, (vmin + vmax) / 2
			local L, W, ang = umax - umin, vmax - vmin, a
			if W > L then
				L, W, ang = W, L, a + math.pi / 2
			end
			best = { cx = uc * c - vc * s, cy = uc * s + vc * c, L = L, W = W, a = ang }
		end
	end
	assert(best, "degenerate polygon")
	return best
end

-- CFrame at a box centre; local X = long axis (direction a), local -Z = left of X (+v in map terms).
function Geo.boxCFrame(b: Box, h: number): CFrame
	return CFrame.new(Geo.toWorld(b.cx, b.cy, h)) * CFrame.Angles(0, b.a, 0)
end

function Geo.inBox(b: Box, x: number, y: number, margin: number): boolean
	local dx, dy = x - b.cx, y - b.cy
	local c, s = math.cos(b.a), math.sin(b.a)
	local u = dx * c + dy * s
	local v = -dx * s + dy * c
	return math.abs(u) <= b.L / 2 + margin and math.abs(v) <= b.W / 2 + margin
end

-- Map-metre point -> (u, v) in a box's frame.
function Geo.toBoxLocal(b: Box, x: number, y: number): (number, number)
	local dx, dy = x - b.cx, y - b.cy
	local c, s = math.cos(b.a), math.sin(b.a)
	return dx * c + dy * s, -dx * s + dy * c
end

function Geo.part(
	parent: Instance,
	name: string,
	size: Vector3,
	cf: CFrame,
	color: Color3,
	material: Enum.Material?
): Part
	local p = Instance.new("Part")
	p.Name = name
	p.Anchored = true
	p.Size = size
	p.CFrame = cf
	p.Color = color
	p.Material = material or Enum.Material.SmoothPlastic
	p.TopSurface = Enum.SurfaceType.Smooth
	p.BottomSurface = Enum.SurfaceType.Smooth
	p.Parent = parent
	return p
end

function Geo.wedge(
	parent: Instance,
	name: string,
	size: Vector3,
	cf: CFrame,
	color: Color3,
	material: Enum.Material?
): WedgePart
	local p = Instance.new("WedgePart")
	p.Name = name
	p.Anchored = true
	p.Size = size
	p.CFrame = cf
	p.Color = color
	p.Material = material or Enum.Material.SmoothPlastic
	p.Parent = parent
	return p
end

function Geo.folder(parent: Instance, name: string): Folder
	local f = Instance.new("Folder")
	f.Name = name
	f.Parent = parent
	return f
end

function Geo.model(parent: Instance, name: string): Model
	local m = Instance.new("Model")
	m.Name = name
	m.Parent = parent
	return m
end

-- A strip between two points in a local frame (x/z in metres, y in studs): pitch lines, rails, roads.
function Geo.strip(
	parent: Instance,
	name: string,
	frame: CFrame,
	x1: number,
	z1: number,
	x2: number,
	z2: number,
	width: number,
	height: number,
	y: number,
	color: Color3,
	material: Enum.Material?
): Part
	local S = Geo.S
	local dx, dz = x2 - x1, z2 - z1
	local len = math.sqrt(dx * dx + dz * dz)
	local cf = frame * CFrame.new((x1 + x2) / 2 * S, y, (z1 + z2) / 2 * S) * CFrame.Angles(0, -math.atan2(dz, dx), 0)
	local p = Geo.part(parent, name, Vector3.new(len * S + width * S, height, width * S), cf, color, material)
	p.CanCollide = false
	return p
end

-- A text sign on one face of a part.
function Geo.label(
	p: BasePart,
	face: Enum.NormalId,
	text: string,
	textColor: Color3,
	font: Enum.Font?,
	ppS: number?
): TextLabel
	local gui = Instance.new("SurfaceGui")
	gui.Face = face
	gui.SizingMode = Enum.SurfaceGuiSizingMode.PixelsPerStud
	gui.PixelsPerStud = ppS or 30
	gui.LightInfluence = 0.6
	gui.Parent = p
	local label = Instance.new("TextLabel")
	label.Size = UDim2.fromScale(1, 1)
	label.BackgroundTransparency = 1
	label.Text = text
	label.TextScaled = true
	label.TextWrapped = true
	label.Font = font or Enum.Font.GothamBlack
	label.TextColor3 = textColor
	label.Parent = gui
	return label
end

function Geo.decal(p: BasePart, face: Enum.NormalId, image: string): Decal
	local d = Instance.new("Decal")
	d.Face = face
	d.Texture = image
	d.Parent = p
	return d
end

Geo.COLORS = {
	turf = Color3.fromRGB(62, 140, 58),
	grass = Color3.fromRGB(78, 128, 62),
	line = Color3.fromRGB(245, 245, 245),
	asphalt = Color3.fromRGB(70, 72, 76),
	paving = Color3.fromRGB(150, 146, 140),
	path = Color3.fromRGB(150, 140, 125),
	clay = Color3.fromRGB(196, 98, 58),
	brick = Color3.fromRGB(122, 62, 48),
	brickDark = Color3.fromRGB(96, 50, 40),
	concrete = Color3.fromRGB(178, 176, 170),
	frame = Color3.fromRGB(72, 40, 30),
	glass = Color3.fromRGB(58, 70, 80),
	snow = Color3.fromRGB(250, 252, 255),
	trunk = Color3.fromRGB(92, 64, 44),
	pine = Color3.fromRGB(34, 86, 52),
	fence = Color3.fromRGB(60, 70, 62),
	metal = Color3.fromRGB(170, 174, 178),
	solar = Color3.fromRGB(30, 40, 70),
	sail = Color3.fromRGB(236, 238, 240),
	clubRed = Color3.fromRGB(200, 40, 40),
	clubOrange = Color3.fromRGB(240, 140, 50),
}

return Geo
