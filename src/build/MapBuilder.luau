--!strict
-- Builds the football club map into Workspace from ClubData (OpenStreetMap geometry in metres).
-- Run from Studio edit mode (via MCP run_code or the command bar):
--   require(game.ServerStorage.Build.MapBuilder).Build(require(game.ServerStorage.Build.ClubData))
-- Rebuilding deletes and recreates Workspace.ClubMap and resets Terrain.

local MapBuilder = {}

local S = 3 -- studs per metre
local GROUND_Y = 0
local MAP_RADIUS = 250 -- metres from origin that get detail (trees, buildings)
local GROUND_HALF = 320 -- metres: half-size of the snowy ground square

type Pt = { number }
type Feature = { id: number, kind: string, closed: boolean, pts: { Pt }, levels: number?, surface: string? }
type Box = { cx: number, cy: number, L: number, W: number, a: number }

local COLORS = {
	turf = Color3.fromRGB(62, 140, 58),
	grass = Color3.fromRGB(78, 128, 62),
	line = Color3.fromRGB(245, 245, 245),
	asphalt = Color3.fromRGB(70, 72, 76),
	path = Color3.fromRGB(150, 140, 125),
	clay = Color3.fromRGB(196, 98, 58),
	wall = Color3.fromRGB(236, 236, 232),
	house = Color3.fromRGB(176, 120, 96),
	roof = Color3.fromRGB(250, 252, 255),
	glass = Color3.fromRGB(70, 110, 150),
	trunk = Color3.fromRGB(92, 64, 44),
	pine = Color3.fromRGB(34, 86, 52),
	fence = Color3.fromRGB(60, 70, 62),
	solar = Color3.fromRGB(30, 40, 70),
}

-- ── geometry helpers (metres) ─────────────────────────────────────────────

local function toWorld(x: number, y: number, h: number): Vector3
	return Vector3.new(x * S, h, -y * S)
end

local function pointInPoly(x: number, y: number, pts: { Pt }): boolean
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

local function distToSegment(px: number, py: number, ax: number, ay: number, bx: number, by: number): number
	local dx, dy = bx - ax, by - ay
	local len2 = dx * dx + dy * dy
	local t = if len2 > 0 then math.clamp(((px - ax) * dx + (py - ay) * dy) / len2, 0, 1) else 0
	local qx, qy = ax + t * dx - px, ay + t * dy - py
	return math.sqrt(qx * qx + qy * qy)
end

-- Minimum-area oriented bounding box; L is always the long side, a its angle (radians, CCW from east).
local function obb(pts: { Pt }): Box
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

-- CFrame at a box centre; local X = long axis, local Z = across (towards -v).
local function boxCFrame(b: Box, h: number): CFrame
	return CFrame.new(toWorld(b.cx, b.cy, h)) * CFrame.Angles(0, b.a, 0)
end

local function inBox(b: Box, x: number, y: number, margin: number): boolean
	local dx, dy = x - b.cx, y - b.cy
	local c, s = math.cos(b.a), math.sin(b.a)
	local u = dx * c + dy * s
	local v = -dx * s + dy * c
	return math.abs(u) <= b.L / 2 + margin and math.abs(v) <= b.W / 2 + margin
end

-- ── part helpers (studs) ──────────────────────────────────────────────────

local function part(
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

local function folder(parent: Instance, name: string): Folder
	local f = Instance.new("Folder")
	f.Name = name
	f.Parent = parent
	return f
end

-- A thin strip between two points in a local frame (metres), used for pitch lines, rails, roads.
local function strip(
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
	local dx, dz = x2 - x1, z2 - z1
	local len = math.sqrt(dx * dx + dz * dz)
	local cf = frame * CFrame.new((x1 + x2) / 2 * S, y, (z1 + z2) / 2 * S) * CFrame.Angles(0, -math.atan2(dz, dx), 0)
	local p = part(parent, name, Vector3.new(len * S + width * S, height, width * S), cf, color, material)
	p.CanCollide = false
	return p
end

-- ── terrain ───────────────────────────────────────────────────────────────

local function buildGround(terrain: Terrain)
	terrain:Clear()
	local tile = 160 -- metres per fill tile (keeps each FillBlock region small)
	for tx = -GROUND_HALF, GROUND_HALF - tile, tile do
		for ty = -GROUND_HALF, GROUND_HALF - tile, tile do
			local centre = toWorld(tx + tile / 2, ty + tile / 2, GROUND_Y - 8)
			terrain:FillBlock(CFrame.new(centre), Vector3.new(tile * S, 16, tile * S), Enum.Material.Snow)
		end
	end
end

local function buildWater(terrain: Terrain, polys: { { Pt } })
	local cell = 4 / S -- one terrain voxel, in metres
	local lim = GROUND_HALF - 4
	for y = -lim, lim, cell do
		local runStart: number? = nil
		local x = -lim
		while x <= lim + cell do
			local wet = false
			if x <= lim then
				for _, pts in polys do
					if pointInPoly(x, y, pts) then
						wet = true
						break
					end
				end
			end
			if wet and not runStart then
				runStart = x
			elseif not wet and runStart then
				local x0 = runStart
				local w = x - x0
				local centre = toWorld(x0 + w / 2 - cell / 2, y, GROUND_Y - 4)
				terrain:FillBlock(CFrame.new(centre), Vector3.new(w * S, 12, 4), Enum.Material.Air)
				terrain:FillBlock(
					CFrame.new(centre - Vector3.new(0, 2, 0)),
					Vector3.new(w * S, 8, 4),
					Enum.Material.Water
				)
				runStart = nil
			end
			x += cell
		end
	end
end

-- ── features ──────────────────────────────────────────────────────────────

local function buildGoal(parent: Instance, frame: CFrame, endX: number, dir: number, name: string)
	local goal = Instance.new("Model")
	goal.Name = name
	goal.Parent = parent
	local w, h, depth, post = 7.32, 2.44, 2.0, 0.12
	local white = COLORS.line
	local base = frame * CFrame.new(endX * S, 0, 0)
	for _, side in { -1, 1 } do
		part(
			goal,
			"Post",
			Vector3.new(post * S, h * S, post * S),
			base * CFrame.new(0, h * S / 2, side * w / 2 * S),
			white,
			Enum.Material.Metal
		)
	end
	part(
		goal,
		"Crossbar",
		Vector3.new(post * S, post * S, w * S + post * S),
		base * CFrame.new(0, h * S, 0),
		white,
		Enum.Material.Metal
	)
	-- net
	local netColor = Color3.fromRGB(235, 235, 235)
	local function net(nm: string, size: Vector3, offset: CFrame)
		local n = part(goal, nm, size, base * offset, netColor, Enum.Material.Fabric)
		n.Transparency = 0.55
	end
	net("NetBack", Vector3.new(0.2, h * S, w * S), CFrame.new(dir * depth * S, h * S / 2, 0))
	net("NetTop", Vector3.new(depth * S, 0.2, w * S), CFrame.new(dir * depth / 2 * S, h * S, 0))
	for _, side in { -1, 1 } do
		net("NetSide", Vector3.new(depth * S, h * S, 0.2), CFrame.new(dir * depth / 2 * S, h * S / 2, side * w / 2 * S))
	end
	-- invisible scoring volume just behind the goal line
	local zone = part(
		goal,
		"GoalZone",
		Vector3.new(depth * S * 0.8, h * S - 0.5, w * S - 0.5),
		base * CFrame.new(dir * depth * 0.5 * S, h * S / 2, 0),
		white
	)
	zone.Transparency = 1
	zone.CanCollide = false
	zone.CanQuery = false
	goal:SetAttribute("Direction", dir)
end

local function buildPitch(parent: Instance, f: Feature, index: number): Box
	local b = obb(f.pts)
	local model = Instance.new("Model")
	model.Name = "Pitch" .. index
	model:SetAttribute("OsmId", f.id)
	model.Parent = parent
	local frame = boxCFrame(b, GROUND_Y)
	local L, W = b.L, b.W
	local turf = f.surface == "artificial_turf"
	local surface = part(
		model,
		"Surface",
		Vector3.new((L + 6) * S, 1, (W + 6) * S),
		frame * CFrame.new(0, 0.5, 0),
		if turf then COLORS.turf else COLORS.grass,
		Enum.Material.Grass
	)
	surface:SetAttribute("Surface", f.surface)
	model.PrimaryPart = surface

	local lines = folder(model, "Lines")
	local lw, lh, ly = 0.12, 0.05, 1.03
	local hl, hw = L / 2, W / 2
	local function line(x1: number, z1: number, x2: number, z2: number)
		strip(lines, "Line", frame, x1, z1, x2, z2, lw, lh, ly, COLORS.line)
	end
	-- outline + halfway
	line(-hl, -hw, hl, -hw)
	line(-hl, hw, hl, hw)
	line(-hl, -hw, -hl, hw)
	line(hl, -hw, hl, hw)
	line(0, -hw, 0, hw)
	-- centre circle
	local r, segs = 9.15, 36
	for i = 0, segs - 1 do
		local a1, a2 = i / segs * math.pi * 2, (i + 1) / segs * math.pi * 2
		line(math.cos(a1) * r, math.sin(a1) * r, math.cos(a2) * r, math.sin(a2) * r)
	end
	for _, side in { -1, 1 } do
		local gx = side * hl
		-- penalty area 16.5 x 40.32, goal area 5.5 x 18.32
		for _, box in { { 16.5, 20.16 }, { 5.5, 9.16 } } do
			local d, half = box[1], box[2]
			line(gx, -half, gx - side * d, -half)
			line(gx, half, gx - side * d, half)
			line(gx - side * d, -half, gx - side * d, half)
		end
		-- penalty spot
		local spot = part(
			lines,
			"PenaltySpot",
			Vector3.new(0.4 * S, lh, 0.4 * S),
			frame * CFrame.new((gx - side * 11) * S, ly, 0),
			COLORS.line
		)
		spot.CanCollide = false
		buildGoal(model, frame, gx, side, if side < 0 then "GoalWest" else "GoalEast")
	end
	local centreSpot =
		part(lines, "CentreSpot", Vector3.new(0.4 * S, lh, 0.4 * S), frame * CFrame.new(0, ly, 0), COLORS.line)
	centreSpot.CanCollide = false

	-- perimeter railing (1.1 m) with a gap on each long side
	local rails = folder(model, "Railing")
	local m = 3
	local rl, rw = hl + m, hw + m
	local function rail(x1: number, z1: number, x2: number, z2: number)
		local p = strip(rails, "Rail", frame, x1, z1, x2, z2, 0.08, 0.3, 1.1 * S, COLORS.fence, Enum.Material.Metal)
		p.CanCollide = true
		local len = math.sqrt((x2 - x1) ^ 2 + (z2 - z1) ^ 2)
		local n = math.max(1, math.floor(len / 4))
		for i = 0, n do
			local t = i / n
			local px, pz = x1 + (x2 - x1) * t, z1 + (z2 - z1) * t
			part(
				rails,
				"RailPost",
				Vector3.new(0.25, 1.1 * S, 0.25),
				frame * CFrame.new(px * S, 1.1 * S / 2 + 0.5, pz * S),
				COLORS.fence,
				Enum.Material.Metal
			)
		end
	end
	rail(-rl, -rw, rl, -rw)
	rail(-rl, rw, -4, rw)
	rail(4, rw, rl, rw)
	rail(-rl, -rw, -rl, rw)
	rail(rl, -rw, rl, rw)

	-- two dugouts on the -Z long side
	for _, dx in { -8, 8 } do
		local dug = folder(model, "Dugout")
		local base = frame * CFrame.new(dx * S, 0, -(hw + 1.5) * S)
		part(dug, "Back", Vector3.new(5 * S, 2.2 * S, 0.3 * S), base * CFrame.new(0, 1.1 * S, -0.9 * S), COLORS.fence)
		part(
			dug,
			"Roof",
			Vector3.new(5 * S, 0.3 * S, 2 * S),
			base * CFrame.new(0, 2.2 * S, 0),
			Color3.fromRGB(180, 200, 220),
			Enum.Material.Glass
		).Transparency =
			0.3
		part(
			dug,
			"Bench",
			Vector3.new(4.6 * S, 0.5 * S, 0.6 * S),
			base * CFrame.new(0, 0.25 * S + 0.5, -0.5 * S),
			Color3.fromRGB(200, 30, 40)
		)
	end
	return b
end

local function buildPolygonFlat(
	parent: Instance,
	name: string,
	pts: { Pt },
	y: number,
	color: Color3,
	material: Enum.Material
)
	-- Rasterise a polygon into merged strips on a 1 m grid (world-aligned).
	local minX, maxX, minY, maxY = math.huge, -math.huge, math.huge, -math.huge
	for _, p in pts do
		minX, maxX = math.min(minX, p[1]), math.max(maxX, p[1])
		minY, maxY = math.min(minY, p[2]), math.max(maxY, p[2])
	end
	local cell = 1
	for yy = minY + cell / 2, maxY, cell do
		local runStart: number? = nil
		local xx = minX + cell / 2
		while xx <= maxX + cell do
			local inside = xx <= maxX and pointInPoly(xx, yy, pts)
			if inside and not runStart then
				runStart = xx
			elseif not inside and runStart then
				local x0 = runStart - cell / 2
				local w = xx - cell / 2 - x0
				local p = part(
					parent,
					name,
					Vector3.new(w * S, 0.4, cell * S),
					CFrame.new(toWorld(x0 + w / 2, yy, y)),
					color,
					material
				)
				p.CanCollide = true
				runStart = nil
			end
			xx += cell
		end
	end
end

local function addSnowRoof(parent: Instance, cf: CFrame, size: Vector3)
	part(
		parent,
		"SnowRoof",
		Vector3.new(size.X + 0.6, 0.8, size.Z + 0.6),
		cf * CFrame.new(0, size.Y / 2 + 0.4, 0),
		COLORS.roof,
		Enum.Material.Snow
	)
end

local function buildClubhouse(parent: Instance, f: Feature, pitch: Box?): Box
	local b = obb(f.pts)
	local model = Instance.new("Model")
	model.Name = "Clubhouse"
	model.Parent = parent
	local height = 7.5
	local frame = boxCFrame(b, GROUND_Y)
	-- which local-Z side faces the main pitch?
	local face = -1
	if pitch then
		local nx, ny = -math.sin(b.a), math.cos(b.a) -- +v direction (= local -Z)
		if (pitch.cx - b.cx) * nx + (pitch.cy - b.cy) * ny > 0 then
			face = -1
		else
			face = 1
		end
	end
	model:SetAttribute("FrontSide", face)
	local size = Vector3.new(b.L * S, height * S, b.W * S)
	local body = part(model, "Body", size, frame * CFrame.new(0, size.Y / 2, 0), COLORS.wall, Enum.Material.Concrete)
	model.PrimaryPart = body
	addSnowRoof(model, body.CFrame, size)
	-- solar panels
	for i = -4, 4 do
		part(
			model,
			"Solar",
			Vector3.new(4 * S, 0.3, b.W * 0.6 * S),
			body.CFrame * CFrame.new(i * 5 * S, size.Y / 2 + 1, 0),
			COLORS.solar,
			Enum.Material.Glass
		)
	end
	-- window bands on both long sides
	for _, side in { -1, 1 } do
		for _, level in { 1.6, 5.2 } do
			part(
				model,
				"Windows",
				Vector3.new((b.L - 4) * S, 1.6 * S, 0.3),
				frame * CFrame.new(0, level * S, side * (b.W / 2) * S),
				COLORS.glass,
				Enum.Material.Glass
			)
		end
	end
	-- terrace canopy on the pitch side
	local canopyDepth = 6
	local terraceCF = frame * CFrame.new(0, 0, face * (b.W / 2 + canopyDepth / 2) * S)
	part(
		model,
		"Terrace",
		Vector3.new(b.L * 0.7 * S, 0.6, canopyDepth * S),
		terraceCF * CFrame.new(0, 0.3, 0),
		Color3.fromRGB(160, 150, 140),
		Enum.Material.Brick
	)
	local canopy = part(
		model,
		"Canopy",
		Vector3.new(b.L * 0.7 * S, 0.4 * S, canopyDepth * S),
		terraceCF * CFrame.new(0, 3.4 * S, 0),
		Color3.fromRGB(250, 250, 250),
		Enum.Material.Fabric
	)
	addSnowRoof(model, canopy.CFrame, canopy.Size)
	for _, x in { -0.33, 0, 0.33 } do
		part(
			model,
			"Pillar",
			Vector3.new(0.6, 3.4 * S, 0.6),
			terraceCF * CFrame.new(x * b.L * S, 1.7 * S, face * (canopyDepth / 2 - 0.3) * S),
			COLORS.fence,
			Enum.Material.Metal
		)
	end
	-- club sign above the canopy
	local signCF = frame * CFrame.new(0, 5.4 * S, face * (b.W / 2 * S + 0.3))
	local sign = part(model, "Sign", Vector3.new(14 * S, 1.6 * S, 0.4), signCF, Color3.fromRGB(20, 60, 140))
	local gui = Instance.new("SurfaceGui")
	gui.Face = if face > 0 then Enum.NormalId.Back else Enum.NormalId.Front
	gui.SizingMode = Enum.SurfaceGuiSizingMode.PixelsPerStud
	gui.PixelsPerStud = 30
	gui.Parent = sign
	local label = Instance.new("TextLabel")
	label.Size = UDim2.fromScale(1, 1)
	label.BackgroundTransparency = 1
	label.Text = "SVC '08"
	label.TextScaled = true
	label.Font = Enum.Font.GothamBlack
	label.TextColor3 = Color3.new(1, 1, 1)
	label.Parent = gui
	-- christmas lights along the roof edge on the pitch side
	local lights = folder(model, "ChristmasLights")
	local palette = {
		Color3.fromRGB(255, 40, 40),
		Color3.fromRGB(40, 220, 80),
		Color3.fromRGB(255, 200, 40),
		Color3.fromRGB(60, 140, 255),
	}
	local count = math.floor(b.L / 1.5)
	for i = 0, count do
		local x = -b.L / 2 + i * (b.L / count)
		local bulb = part(
			lights,
			"Bulb",
			Vector3.new(0.7, 0.7, 0.7),
			frame * CFrame.new(x * S, height * S - 0.6, face * (b.W / 2 * S + 0.5)),
			palette[i % #palette + 1],
			Enum.Material.Neon
		)
		bulb.Shape = Enum.PartType.Ball
		bulb.CanCollide = false
		if i % 6 == 0 then
			local light = Instance.new("PointLight")
			light.Color = bulb.Color
			light.Range = 12
			light.Brightness = 1.5
			light.Parent = bulb
		end
	end
	return b
end

local function buildBuilding(parent: Instance, f: Feature, index: number)
	local b = obb(f.pts)
	local levels = f.levels or (if b.L * b.W > 300 then 3 else 2)
	local height = levels * 3
	local size = Vector3.new(b.L * S, height * S, b.W * S)
	local cf = boxCFrame(b, GROUND_Y) * CFrame.new(0, size.Y / 2, 0)
	local m = Instance.new("Model")
	m.Name = "Building" .. index
	m.Parent = parent
	part(
		m,
		"Body",
		size,
		cf,
		if b.L * b.W > 300 then Color3.fromRGB(205, 200, 190) else COLORS.house,
		Enum.Material.Brick
	)
	addSnowRoof(m, cf, size)
end

local function buildRoads(parent: Instance, features: { Feature })
	local frame = CFrame.new()
	for _, f in features do
		local road = f.kind == "road"
		local width = if road then 5 else 2.2
		local color = if road then COLORS.asphalt else COLORS.path
		for i = 1, #f.pts - 1 do
			local a, b = f.pts[i], f.pts[i + 1]
			-- local frame: x = east, z = south (Roblox world axes)
			local p = strip(
				parent,
				if road then "Road" else "Path",
				frame,
				a[1],
				-a[2],
				b[1],
				-b[2],
				width,
				0.3,
				GROUND_Y + 0.25,
				color,
				if road then Enum.Material.Asphalt else Enum.Material.Ground
			)
			p.CanCollide = true
		end
	end
end

local function buildPine(parent: Instance, x: number, y: number, scale: number, rng: Random)
	local m = Instance.new("Model")
	m.Name = "Pine"
	m.Parent = parent
	local base = CFrame.new(toWorld(x, y, GROUND_Y)) * CFrame.Angles(0, rng:NextNumber(0, math.pi), 0)
	local trunkH = 2.5 * scale
	part(
		m,
		"Trunk",
		Vector3.new(0.5 * S * scale, trunkH * S, 0.5 * S * scale),
		base * CFrame.new(0, trunkH * S / 2, 0),
		COLORS.trunk,
		Enum.Material.Wood
	)
	local layers = 3
	for i = 1, layers do
		local w = (4.2 - i * 1.1) * scale
		local h = 2.2 * scale
		local cy = (trunkH + (i - 1) * h * 0.8 + h / 2) * S
		local layer = part(
			m,
			"Needles",
			Vector3.new(w * S, h * S, w * S),
			base * CFrame.new(0, cy, 0) * CFrame.Angles(0, math.rad(45 * i), 0),
			COLORS.pine,
			Enum.Material.Grass
		)
		part(
			m,
			"Snow",
			Vector3.new(w * S * 0.8, 0.5, w * S * 0.8),
			layer.CFrame * CFrame.new(0, layer.Size.Y / 2 + 0.25, 0),
			COLORS.roof,
			Enum.Material.Snow
		).CanCollide =
			false
	end
end

local function buildChristmasTree(parent: Instance, x: number, y: number)
	local m = Instance.new("Model")
	m.Name = "ChristmasTree"
	m.Parent = parent
	local base = CFrame.new(toWorld(x, y, GROUND_Y))
	part(m, "Trunk", Vector3.new(1.4 * S, 2 * S, 1.4 * S), base * CFrame.new(0, S, 0), COLORS.trunk, Enum.Material.Wood)
	local palette = {
		Color3.fromRGB(230, 30, 40),
		Color3.fromRGB(255, 200, 40),
		Color3.fromRGB(60, 140, 255),
		Color3.fromRGB(240, 240, 255),
	}
	local rng = Random.new(8)
	local top = 0
	for i = 1, 5 do
		local w = (7.5 - i * 1.3) * S
		local h = 2.4 * S
		local cy = 2 * S + (i - 1) * h * 0.75 + h / 2
		top = cy + h / 2
		local layer = part(
			m,
			"Needles",
			Vector3.new(w, h, w),
			base * CFrame.new(0, cy, 0) * CFrame.Angles(0, math.rad(45 * i), 0),
			COLORS.pine,
			Enum.Material.Grass
		)
		for _ = 1, 7 - i do
			local ang = rng:NextNumber(0, math.pi * 2)
			local ball = part(
				m,
				"Ornament",
				Vector3.new(1.2, 1.2, 1.2),
				layer.CFrame * CFrame.new(math.cos(ang) * w * 0.55, rng:NextNumber(-h / 3, 0), math.sin(ang) * w * 0.55),
				palette[rng:NextInteger(1, #palette)],
				Enum.Material.Neon
			)
			ball.Shape = Enum.PartType.Ball
			ball.CanCollide = false
		end
	end
	local star = part(
		m,
		"Star",
		Vector3.new(2.2, 2.2, 2.2),
		base * CFrame.new(0, top + 1.2, 0) * CFrame.Angles(0, 0, math.rad(45)),
		Color3.fromRGB(255, 215, 60),
		Enum.Material.Neon
	)
	local glow = Instance.new("PointLight")
	glow.Color = star.Color
	glow.Range = 24
	glow.Brightness = 2
	glow.Parent = star
end

-- ── entry point ───────────────────────────────────────────────────────────

function MapBuilder.Build(data: { Feature }, options: { mainPitchId: number?, treeSpacing: number? }?)
	local opts = options or {}
	local started = os.clock()
	local old = workspace:FindFirstChild("ClubMap")
	if old then
		old:Destroy()
	end
	local baseplate = workspace:FindFirstChild("Baseplate")
	if baseplate then
		baseplate:Destroy()
	end
	local root = folder(workspace, "ClubMap")

	local byKind: { [string]: { Feature } } = {}
	for _, f in data do
		byKind[f.kind] = byKind[f.kind] or {}
		table.insert(byKind[f.kind], f)
	end
	local function list(kind: string): { Feature }
		return byKind[kind] or {}
	end

	local terrain = workspace.Terrain
	buildGround(terrain)
	local waterPolys = {}
	for _, f in list("water") do
		if f.closed then
			table.insert(waterPolys, f.pts)
		end
	end
	buildWater(terrain, waterPolys)

	-- pitches, sorted by distance to the clubhouse so Pitch1 is the one next to it
	local blockers: { Box } = {}
	local clubhouseFeature: Feature? = nil
	local bestArea = 0
	for _, f in list("building") do
		local b = obb(f.pts)
		if math.sqrt(b.cx ^ 2 + b.cy ^ 2) < 120 and b.L * b.W > bestArea and b.L > 40 then
			bestArea = b.L * b.W
			clubhouseFeature = f
		end
	end
	local soccer = list("pitch_soccer")
	local chBox = if clubhouseFeature then obb(clubhouseFeature.pts) else nil
	table.sort(soccer, function(a, b)
		if not chBox then
			return a.id < b.id
		end
		local ba, bb = obb(a.pts), obb(b.pts)
		return (ba.cx - chBox.cx) ^ 2 + (ba.cy - chBox.cy) ^ 2 < (bb.cx - chBox.cx) ^ 2 + (bb.cy - chBox.cy) ^ 2
	end)
	local pitches = folder(root, "Pitches")
	local mainPitch: Box? = nil
	for i, f in soccer do
		local b = buildPitch(pitches, f, i)
		table.insert(blockers, { cx = b.cx, cy = b.cy, L = b.L + 10, W = b.W + 10, a = b.a })
		if (opts.mainPitchId and f.id == opts.mainPitchId) or (not opts.mainPitchId and i == 1) then
			mainPitch = b
			pitches:FindFirstChild("Pitch" .. i):SetAttribute("Main", true)
		end
	end

	-- other sports surfaces
	local courts = folder(root, "Courts")
	for _, kind in { "pitch_tennis", "pitch_basketball" } do
		for _, f in list(kind) do
			local b = obb(f.pts)
			part(
				courts,
				kind,
				Vector3.new(b.L * S, 0.6, b.W * S),
				boxCFrame(b, GROUND_Y + 0.3),
				if kind == "pitch_tennis" then COLORS.clay else COLORS.asphalt,
				Enum.Material.Slate
			)
			table.insert(blockers, { cx = b.cx, cy = b.cy, L = b.L + 4, W = b.W + 4, a = b.a })
		end
	end

	-- buildings
	local buildings = folder(root, "Buildings")
	local clubhouse: Box? = nil
	for i, f in list("building") do
		if f == clubhouseFeature then
			clubhouse = buildClubhouse(buildings, f, mainPitch)
		else
			local b = obb(f.pts)
			if math.sqrt(b.cx ^ 2 + b.cy ^ 2) <= MAP_RADIUS then
				buildBuilding(buildings, f, i)
			end
		end
		local b = obb(f.pts)
		table.insert(blockers, { cx = b.cx, cy = b.cy, L = b.L + 6, W = b.W + 6, a = b.a })
	end

	-- parking, roads, paths
	local ground = folder(root, "Ground")
	for _, f in list("parking") do
		if f.closed then
			buildPolygonFlat(ground, "Parking", f.pts, GROUND_Y + 0.2, COLORS.asphalt, Enum.Material.Asphalt)
		end
	end
	local lines = {}
	for _, f in list("road") do
		table.insert(lines, f)
	end
	for _, f in list("path") do
		table.insert(lines, f)
	end
	buildRoads(ground, lines)

	-- christmas tree in front of the clubhouse, on the car-park side
	if clubhouse then
		local chModel = buildings:FindFirstChild("Clubhouse")
		local face = if chModel then chModel:GetAttribute("FrontSide") else -1
		-- local -Z (face=-1) corresponds to +v; entrance is the opposite side
		local nx, ny = -math.sin(clubhouse.a), math.cos(clubhouse.a)
		local sgn = if face == -1 then -1 else 1
		local tx = clubhouse.cx + nx * sgn * (clubhouse.W / 2 + 9)
		local ty = clubhouse.cy + ny * sgn * (clubhouse.W / 2 + 9)
		buildChristmasTree(root, tx, ty)
		table.insert(blockers, { cx = tx, cy = ty, L = 10, W = 10, a = 0 })

		-- spawn on the terrace side, between clubhouse and main pitch
		local spawn = workspace:FindFirstChildOfClass("SpawnLocation")
		if spawn then
			local sx = clubhouse.cx - nx * sgn * (clubhouse.W / 2 + 8)
			local sy = clubhouse.cy - ny * sgn * (clubhouse.W / 2 + 8)
			spawn.CFrame = CFrame.new(toWorld(sx, sy, GROUND_Y + 0.6)) * CFrame.Angles(0, clubhouse.a, 0)
			spawn.Size = Vector3.new(12, 1, 12)
			spawn.Transparency = 1
			spawn.Neutral = true
			local decal = spawn:FindFirstChildOfClass("Decal")
			if decal then
				decal:Destroy()
			end
		end
	end

	-- forest: pines on a jittered grid inside forest polygons, avoiding everything else
	local forests = {}
	for _, f in list("forest") do
		if f.closed then
			table.insert(forests, f.pts)
		end
	end
	local trees = folder(root, "Trees")
	local rng = Random.new(2008)
	local spacing = opts.treeSpacing or 11
	local treeCount = 0
	for gx = -MAP_RADIUS, MAP_RADIUS, spacing do
		for gy = -MAP_RADIUS, MAP_RADIUS, spacing do
			local x = gx + rng:NextNumber(-spacing * 0.4, spacing * 0.4)
			local y = gy + rng:NextNumber(-spacing * 0.4, spacing * 0.4)
			if x * x + y * y > MAP_RADIUS * MAP_RADIUS then
				continue
			end
			local ok = false
			for _, pts in forests do
				if pointInPoly(x, y, pts) then
					ok = true
					break
				end
			end
			if not ok then
				continue
			end
			for _, pts in waterPolys do
				if pointInPoly(x, y, pts) then
					ok = false
					break
				end
			end
			if ok then
				for _, b in blockers do
					if inBox(b, x, y, 0) then
						ok = false
						break
					end
				end
			end
			if ok then
				for _, f in lines do
					for i = 1, #f.pts - 1 do
						local a, c = f.pts[i], f.pts[i + 1]
						if distToSegment(x, y, a[1], a[2], c[1], c[2]) < 4 then
							ok = false
							break
						end
					end
					if not ok then
						break
					end
				end
			end
			if ok then
				buildPine(trees, x, y, rng:NextNumber(1.1, 1.8), rng)
				treeCount += 1
			end
		end
	end

	local parts = 0
	for _, d in root:GetDescendants() do
		if d:IsA("BasePart") then
			parts += 1
		end
	end
	return string.format(
		"Built ClubMap: %d pitches, %d buildings, %d trees, %d parts in %.1fs",
		#soccer,
		#list("building"),
		treeCount,
		parts,
		os.clock() - started
	)
end

return MapBuilder
