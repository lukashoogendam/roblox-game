--!strict
-- Ground-level site from the measured survey (SiteData): paved roads, car-park lanes and bays, gravel parking,
-- footpaths and the red cycle path (rasterised into a few large parts), ploughed-snow banks on outer edges,
-- kerbed planting islands (left empty for the vegetation pass), bay lines and disabled bays, parked cars,
-- car-park lamps, street lights, bollards, P signs, bins, utility boxes, the welcome sign, bike racks,
-- bridges with railings and the pumping station.
-- Heights (studs above the snow surface at y = 0): gravel 0.26, asphalt/pavers ~0.30, markings 0.33,
-- kerbs 0.66, island beds 0.6, bridge decks 0.6.

local Geo = require(script.Parent.Geo)
local Props = require(script.Parent.Props)
local PropModels = require(script.Parent.PropModels)

local S = Geo.S
local C = Geo.COLORS
local part, folder = Geo.part, Geo.folder

export type Feature = { k: string, g: string, c: { Geo.Pt }, [string]: any }
type Surface = { pts: { Geo.Pt }, bb: { number } }
export type Result = { covers: (x: number, y: number, margin: number) -> boolean, summary: string }

local Site = {}

local ASPHALT = Color3.fromRGB(75, 75, 78)
local PAVERS = Color3.fromRGB(150, 148, 145) -- grey concrete pavers, herringbone
local GRAVEL = Color3.fromRGB(150, 144, 132) -- grass-concrete tiles / gravel, frosted
local CONCRETE = Color3.fromRGB(165, 164, 160)
local CYCLE_RED = Color3.fromRGB(150, 70, 62)
local KERB = Color3.fromRGB(150, 150, 148)
local BED = Color3.fromRGB(236, 240, 246)
local LAMP_GREY = Color3.fromRGB(150, 152, 155)
local LAMP_HEAD = Color3.fromRGB(55, 57, 60)
local WARM = Color3.fromRGB(255, 214, 160)
local SIGN_BLUE = Color3.fromRGB(20, 80, 170)
local BEIGE = Color3.fromRGB(200, 195, 175)
local CABINET_GREEN = Color3.fromRGB(40, 70, 55)
local HOOP_YELLOW = Color3.fromRGB(235, 190, 30)
local BLACK = Color3.fromRGB(30, 30, 32)
local BOLLARD_RED = Color3.fromRGB(190, 35, 35)
local BIN_BODY = Color3.fromRGB(50, 55, 60)
local BIN_LID = Color3.fromRGB(30, 90, 190)
local WHITE = Color3.fromRGB(245, 245, 245)
local WOOD = Color3.fromRGB(120, 92, 66)
local BRICK = Color3.fromRGB(122, 62, 48)
local CAR_COLORS = {
	Color3.fromRGB(30, 70, 170), -- blue hatchback, as in the street view
	Color3.fromRGB(235, 235, 235),
	Color3.fromRGB(25, 25, 28),
	Color3.fromRGB(150, 155, 160),
	Color3.fromRGB(170, 30, 35),
	Color3.fromRGB(230, 230, 228),
	Color3.fromRGB(60, 62, 66),
	Color3.fromRGB(110, 120, 130),
	Color3.fromRGB(200, 200, 205),
	Color3.fromRGB(40, 90, 60),
	Color3.fromRGB(240, 240, 240),
}

local BAY_DEPTH = 5
local ISLAND_MAX_AREA = 500 -- m²: larger grass polygons are verges, not car-park islands
-- placements read from the street-view photos (the survey has no record of these items)
local WELCOME_SIGN = { at = { -121.0, 72.5 }, face = { -10, 7.5 } } -- grass by the lane entry, facing arrivals
local GREEN_CABINET = { at = { -117.3, 53.6 }, face = { -0.8, 0.6 } } -- island tip at the car-park entry, facing the lane
local P_SIGNS = {
	{ at = { -101.6, 50.6 }, face = { -0.85, 0.5 } }, -- by the disabled bays
	{ at = { -53.6, 81.8 }, face = { -0.57, 0.82 } }, -- NE end of the facade hedge
}
local BINS = { { -80.7, 69.2 }, { -79.0, 70.4 } } -- lane edge beside the main entrance path
local SMALL_BOX = { at = { -110.6, 72.6 }, face = { 0.82, -0.57 } } -- NW edge, with striped bollards
local YELLOW_BIN = { -109.0, 77.2 } -- at the footpath into the woods
local LIT_LAMPS = { [1] = true, [3] = true, [5] = true }
-- parked cars: { parking_row index (SiteData order), bay number }
local CARS =
	{ { 2, 1 }, { 2, 3 }, { 1, 2 }, { 1, 3 }, { 1, 7 }, { 1, 10 }, { 1, 14 }, { 3, 2 }, { 4, 1 }, { 5, 3 }, { 6, 4 } }

local function byKind(site: { Feature }, kind: string): { Feature }
	local out = {}
	for _, f in site do
		if f.k == kind then
			table.insert(out, f)
		end
	end
	return out
end

local function unit(dx: number, dy: number): (number, number)
	local l = math.sqrt(dx * dx + dy * dy)
	if l < 1e-6 then
		return 1, 0
	end
	return dx / l, dy / l
end

local function area(pts: { Geo.Pt }): number
	local a = 0
	for i = 1, #pts do
		local p, q = pts[i], pts[(i % #pts) + 1]
		a += p[1] * q[2] - q[1] * p[2]
	end
	return math.abs(a) / 2
end

local function centroid(pts: { Geo.Pt }): (number, number)
	local sx, sy = 0, 0
	for _, p in pts do
		sx += p[1]
		sy += p[2]
	end
	return sx / #pts, sy / #pts
end

-- World CFrame lying flat at map (x, y), height h studs, local X along map angle `a` (radians).
local function flat(x: number, y: number, h: number, a: number): CFrame
	return CFrame.new(Geo.toWorld(x, y, h)) * CFrame.Angles(0, a, 0)
end

-- Fill a polygon with few parts: scan rows along its long axis, merge identical runs of consecutive rows.
local function raster(
	parent: Instance,
	name: string,
	pts: { Geo.Pt },
	cell: number,
	bottom: number,
	top: number,
	color: Color3,
	material: Enum.Material
): number
	local b = Geo.obb(pts)
	local c, s = math.cos(b.a), math.sin(b.a)
	local loc = {}
	local umin, umax, vmin, vmax = math.huge, -math.huge, math.huge, -math.huge
	for _, p in pts do
		local u, v = p[1] * c + p[2] * s, -p[1] * s + p[2] * c
		table.insert(loc, { u, v })
		umin, umax, vmin, vmax = math.min(umin, u), math.max(umax, u), math.min(vmin, v), math.max(vmax, v)
	end
	local n = 0
	local function emit(r: { number })
		local uc, vc = (r[1] + r[2]) / 2, (r[3] + r[4]) / 2
		local p = part(
			parent,
			name,
			Vector3.new((r[2] - r[1]) * S, top - bottom, (r[4] - r[3]) * S),
			flat(uc * c - vc * s, uc * s + vc * c, (top + bottom) / 2, b.a),
			color,
			material
		)
		p.CanCollide = true
		n += 1
	end
	local step = 0.25
	local open: { [string]: { number } } = {}
	local v = vmin + cell / 2
	while v < vmax + cell / 2 do
		local vs = math.min(v, vmax - 0.05)
		local nextOpen: { [string]: { number } } = {}
		local runStart: number? = nil
		local u = umin + step / 2
		while u <= umax + step do
			local inside = u <= umax and Geo.pointInPoly(u, vs, loc)
			if inside and not runStart then
				runStart = u - step / 2
			elseif not inside and runStart then
				local u0, u1 = runStart, u - step / 2
				local key = string.format("%.2f:%.2f", u0, u1)
				local r = open[key]
				if r then
					r[4] = math.min(v + cell / 2, vmax)
					open[key] = nil
				else
					r = { u0, u1, math.max(v - cell / 2, vmin), math.min(v + cell / 2, vmax) }
				end
				nextOpen[key] = r
				runStart = nil
			end
			u += step
		end
		for _, r in open do
			emit(r)
		end
		open = nextOpen
		v += cell
	end
	for _, r in open do
		emit(r)
	end
	return n
end

local function bboxOf(pts: { Geo.Pt }): { number }
	local x0, x1, y0, y1 = math.huge, -math.huge, math.huge, -math.huge
	for _, p in pts do
		x0, x1, y0, y1 = math.min(x0, p[1]), math.max(x1, p[1]), math.min(y0, p[2]), math.max(y1, p[2])
	end
	return { x0, x1, y0, y1 }
end

-- ── small props ──────────────────────────────────────────────────────────

local function cylinderUp(
	parent: Instance,
	name: string,
	x: number,
	y: number,
	y0: number,
	h: number,
	d: number,
	color: Color3,
	mat: Enum.Material?
): Part
	local p = part(
		parent,
		name,
		Vector3.new(h * S, d * S, d * S),
		CFrame.new(Geo.toWorld(x, y, y0 + h * S / 2)) * CFrame.Angles(0, 0, math.rad(90)),
		color,
		mat
	)
	p.Shape = Enum.PartType.Cylinder
	return p
end

local function carparkLamp(parent: Instance, x: number, y: number, h: number, lit: boolean)
	local m = Geo.model(parent, "CarparkLamp")
	cylinderUp(m, "Pole", x, y, 0, h, 0.12, LAMP_GREY, Enum.Material.Metal)
	cylinderUp(m, "Head", x, y, h * S, 0.15, 0.7, LAMP_HEAD, Enum.Material.Metal)
	cylinderUp(m, "Snow", x, y, (h + 0.15) * S, 0.05, 0.62, C.snow, Enum.Material.Snow)
	local lens = cylinderUp(m, "Lens", x, y, h * S - 0.08, 0.03, 0.5, WARM, Enum.Material.Neon)
	if lit then
		local light = Instance.new("PointLight")
		light.Color = WARM
		light.Range = 36
		light.Brightness = 0.7
		light.Parent = lens
	end
end

local function streetLight(parent: Instance, x: number, y: number, h: number, dx: number, dy: number, lit: boolean)
	-- stored LED street light mesh (arm along local -Z), else the blocky version below
	local mesh = PropModels.place(parent, "StreetLight", Props.facing(x, y, 0, dx, dy), {
		height = (h + 0.15) * S,
		collider = "trunk",
		name = "StreetLight",
	})
	if mesh then
		if lit then
			local bb, size = mesh:GetBoundingBox()
			local head = Instance.new("Attachment")
			head.Name = "Lamp"
			head.WorldPosition = bb.Position + bb.LookVector * (size.Z / 2 - 0.6 * S) + bb.UpVector * (size.Y / 2 - 0.4)
			local light = Instance.new("PointLight")
			light.Color = WARM
			light.Range = 30
			light.Brightness = 0.6
			light.Parent = head
			head.Parent = mesh:FindFirstChildWhichIsA("BasePart")
		end
		return
	end
	local m = Geo.model(parent, "StreetLight")
	cylinderUp(m, "Pole", x, y, 0, h, 0.11, LAMP_GREY, Enum.Material.Metal)
	local cf = Props.facing(x, y, h * S, dx, dy)
	part(
		m,
		"Arm",
		Vector3.new(0.05 * S, 0.05 * S, 0.7 * S),
		cf * CFrame.new(0, 0, -0.35 * S),
		LAMP_GREY,
		Enum.Material.Metal
	)
	part(
		m,
		"Head",
		Vector3.new(0.3 * S, 0.12 * S, 0.6 * S),
		cf * CFrame.new(0, -0.04 * S, -0.85 * S),
		LAMP_HEAD,
		Enum.Material.Metal
	)
	local lens = part(
		m,
		"Lens",
		Vector3.new(0.24 * S, 0.02 * S, 0.5 * S),
		cf * CFrame.new(0, -0.11 * S, -0.85 * S),
		WARM,
		Enum.Material.Neon
	)
	if lit then
		local light = Instance.new("PointLight")
		light.Color = WARM
		light.Range = 30
		light.Brightness = 0.6
		light.Parent = lens
	end
end

local function bollard(parent: Instance, x: number, y: number, h: number, band: Color3, body: Color3)
	local m = Geo.model(parent, "Bollard")
	cylinderUp(m, "Post", x, y, 0, h, 0.14, body, Enum.Material.SmoothPlastic)
	cylinderUp(m, "Band", x, y, (h - 0.25) * S, 0.12, 0.15, band, Enum.Material.SmoothPlastic)
end

local function box(
	parent: Instance,
	name: string,
	cf: CFrame,
	w: number,
	d: number,
	h: number,
	color: Color3,
	mat: Enum.Material?
): Part
	return part(parent, name, Vector3.new(w * S, h * S, d * S), cf * CFrame.new(0, h * S / 2, 0), color, mat)
end

-- Visual skin for a vehicle: the stored mesh variant (prefix `prefix`) whose Color attribute is closest to `color`,
-- placed in the vehicle model as a massless, non-colliding body. The blocky parts named in `hide` stay as the
-- invisible chassis/colliders, so the seat, tags, PrimaryPart and physics (server Vehicles) are unchanged: the
-- server welds every part of the model to the PrimaryPart, the skin included.
local function vehicleSkin(m: Model, prefix: string, cf: CFrame, color: Color3, fit: Vector3, hide: { string })
	local best, bestD = nil, math.huge
	for _, name in PropModels.variants(prefix) do
		local src = PropModels.source(name)
		local c = src and src:GetAttribute("Color")
		local d = if typeof(c) == "Color3" then (c.R - color.R) ^ 2 + (c.G - color.G) ^ 2 + (c.B - color.B) ^ 2 else 10
		if d < bestD then
			best, bestD = name, d
		end
	end
	if not best then
		return
	end
	local skin = PropModels.place(m, best, cf, { fit = fit * S, name = "Skin" })
	if not skin then
		return
	end
	for _, d in skin:GetDescendants() do
		if d:IsA("BasePart") then
			d.Massless = true
			d.CustomPhysicalProperties = PhysicalProperties.new(0.01, 0, 0)
		end
	end
	local hidden = {}
	for _, n in hide do
		hidden[n] = true
	end
	for _, d in m:GetChildren() do
		if d:IsA("BasePart") and hidden[d.Name] then
			d.Transparency = 1
			d.CastShadow = false
		end
	end
end

-- Parked car (front = local -Z). Tagged "DrivableCar": the server's Vehicles script welds it into one body at
-- runtime and the driver steers it through the VehicleSeat. The Body is the PrimaryPart and stays level with `cf`.
local function car(parent: Instance, cf: CFrame, color: Color3)
	local m = Geo.model(parent, "Car")
	local L, W = 4.1, 1.75
	local body = box(m, "Body", cf * CFrame.new(0, 0.3 * S, 0), W, L, 0.7, color, Enum.Material.SmoothPlastic)
	m.PrimaryPart = body
	local cab = cf * CFrame.new(0, 1.0 * S, 0.25 * S)
	local glass = box(m, "Cabin", cab, W - 0.15, 2.2, 0.5, Color3.fromRGB(40, 48, 58), Enum.Material.Glass)
	glass.Transparency = 0.4 -- the driver stays visible
	box(m, "Roof", cab * CFrame.new(0, 0.5 * S, 0), W - 0.15, 2.2, 0.06, color, Enum.Material.SmoothPlastic)
	box(m, "RoofSnow", cab * CFrame.new(0, 0.56 * S, 0), W - 0.3, 2.0, 0.12, C.snow, Enum.Material.Snow).CanCollide =
		false
	for _, sx in { -1, 1 } do
		for _, sz in { -1, 1 } do
			local wh = part(
				m,
				"Wheel",
				Vector3.new(0.22 * S, 0.62 * S, 0.62 * S),
				cf * CFrame.new(sx * (W / 2 - 0.08) * S, 0.31 * S, sz * 1.3 * S),
				Color3.fromRGB(25, 25, 25),
				Enum.Material.SmoothPlastic
			)
			wh.Shape = Enum.PartType.Cylinder
		end
		part(
			m,
			"TailLight",
			Vector3.new(0.35 * S, 0.12 * S, 0.04 * S),
			cf * CFrame.new(sx * 0.6 * S, 0.85 * S, (L / 2 + 0.01) * S),
			Color3.fromRGB(200, 20, 25),
			Enum.Material.Neon
		)
	end
	-- driver's seat on the left (Dutch cars), sunk into the body so the driver's head stays under the roof
	local seat = Instance.new("VehicleSeat")
	seat.Name = "DriverSeat"
	seat.Size = Vector3.new(1.4, 0.2, 1.4)
	seat.CFrame = cf * CFrame.new(-0.4 * S, 1.45, 0.15 * S)
	seat.Anchored = true
	seat.CanCollide = false
	seat.Transparency = 1
	seat.HeadsUpDisplay = false
	seat.Parent = m
	vehicleSkin(
		m,
		"Car",
		cf,
		color,
		Vector3.new(W + 0.05, 1.5, L),
		{ "Body", "Cabin", "Roof", "RoofSnow", "Wheel", "TailLight" }
	)
	m:SetAttribute("Color", color)
	m:AddTag("DrivableCar")
end

-- Blocky Dutch city bike (front = local -Z, origin on the ground between the wheels), 12 parts.
-- Tagged "Bicycle"; the TopTube is the PrimaryPart and stays level with `cf`.
local BIKE_COLORS = {
	Color3.fromRGB(20, 60, 150),
	Color3.fromRGB(190, 30, 35),
	Color3.fromRGB(30, 30, 32),
	Color3.fromRGB(35, 110, 70),
	Color3.fromRGB(235, 235, 235),
	Color3.fromRGB(240, 170, 30),
}
local function bicycle(parent: Instance, cf: CFrame, color: Color3)
	local m = Geo.model(parent, "Bicycle")
	local function tube(name: string, a: Vector3, b: Vector3, t: number, c: Color3): Part
		local pa, pb = a * S, b * S
		local len = (pb - pa).Magnitude
		return part(
			m,
			name,
			Vector3.new(t * S, t * S, len),
			cf * CFrame.lookAt((pa + pb) / 2, pb),
			c,
			Enum.Material.SmoothPlastic
		)
	end
	local tyre = Color3.fromRGB(25, 25, 25)
	local steel = Color3.fromRGB(170, 172, 176)
	for _, z in { -0.52, 0.52 } do
		local wh = part(
			m,
			"Wheel",
			Vector3.new(0.06 * S, 0.68 * S, 0.68 * S),
			cf * CFrame.new(0, 0.34 * S, z * S),
			tyre,
			Enum.Material.SmoothPlastic
		)
		wh.Shape = Enum.PartType.Cylinder
	end
	local top = part(
		m,
		"TopTube",
		Vector3.new(0.05 * S, 0.05 * S, 0.6 * S),
		cf * CFrame.new(0, 0.78 * S, -0.11 * S),
		color,
		Enum.Material.SmoothPlastic
	)
	m.PrimaryPart = top
	local bb = Vector3.new(0, 0.3, 0.05)
	tube("SeatTube", bb, Vector3.new(0, 0.88, 0.2), 0.05, color)
	tube("DownTube", bb, Vector3.new(0, 0.72, -0.42), 0.06, color)
	tube("ChainStay", bb, Vector3.new(0, 0.34, 0.52), 0.04, color)
	tube("SeatStay", Vector3.new(0, 0.78, 0.18), Vector3.new(0, 0.34, 0.52), 0.035, color)
	tube("Fork", Vector3.new(0, 0.95, -0.43), Vector3.new(0, 0.34, -0.52), 0.05, steel)
	tube("Carrier", Vector3.new(0, 0.74, 0.3), Vector3.new(0, 0.74, 0.7), 0.04, steel).Size =
		Vector3.new(0.14 * S, 0.03 * S, 0.4 * S)
	part(
		m,
		"Handlebar",
		Vector3.new(0.58 * S, 0.04 * S, 0.04 * S),
		cf * CFrame.new(0, 1.0 * S, -0.4 * S),
		tyre,
		Enum.Material.SmoothPlastic
	)
	local seat = Instance.new("VehicleSeat")
	seat.Name = "Saddle"
	seat.Size = Vector3.new(0.16 * S, 0.07 * S, 0.26 * S)
	seat.CFrame = cf * CFrame.new(0, 0.92 * S, 0.22 * S)
	seat.Color = tyre
	seat.Material = Enum.Material.SmoothPlastic
	seat.Anchored = true
	seat.CanCollide = false
	seat.HeadsUpDisplay = false
	seat.TopSurface = Enum.SurfaceType.Smooth
	seat.BottomSurface = Enum.SurfaceType.Smooth
	seat.Parent = m
	vehicleSkin(m, "Bike", cf, color, Vector3.new(0.6, 1.1, 1.75), {
		"Wheel",
		"TopTube",
		"SeatTube",
		"DownTube",
		"ChainStay",
		"SeatStay",
		"Fork",
		"Carrier",
		"Handlebar",
		"Saddle",
	})
	m:SetAttribute("Color", color)
	m:AddTag("Bicycle")
end

-- wheelchair symbol lying flat, built from discs and bars (no image asset needed)
local function wheelchair(parent: Instance, cf: CFrame)
	local function disc(name: string, d: number, dy: number, at: Vector3, color: Color3)
		local p = part(
			parent,
			name,
			Vector3.new(0.02, d * S, d * S),
			cf * CFrame.new(at.X * S, dy, at.Z * S) * CFrame.Angles(0, 0, math.rad(90)),
			color
		)
		p.Shape = Enum.PartType.Cylinder
		p.CanCollide = false
	end
	disc("SymbolWheel", 1.1, 0.02, Vector3.new(0, 0, 0.35), WHITE)
	disc("SymbolWheelHole", 0.8, 0.03, Vector3.new(0, 0, 0.35), SIGN_BLUE)
	disc("SymbolHead", 0.32, 0.02, Vector3.new(0.05, 0, -0.95), WHITE)
	local function bar(name: string, x: number, z: number, w: number, l: number)
		part(parent, name, Vector3.new(w * S, 0.03, l * S), cf * CFrame.new(x * S, 0.04, z * S), WHITE).CanCollide =
			false
	end
	bar("SymbolBack", 0.0, -0.25, 0.14, 0.9)
	bar("SymbolSeat", 0.25, 0.2, 0.6, 0.14)
	bar("SymbolLeg", 0.5, 0.45, 0.14, 0.55)
end

-- ── build ────────────────────────────────────────────────────────────────

function Site.Build(root: Instance, site: { Feature }, opts: { pitchBoxes: { Geo.Box }, logoImage: string? }): Result
	local m = folder(root, "Site")
	local counts: { [string]: number } = {}
	local function count(k: string, n: number?)
		counts[k] = (counts[k] or 0) + (n or 1)
	end

	-- polygons near a pitch are the inter-pitch path network (built with the pitch surroundings)
	local function nearPitch(pts: { Geo.Pt }): boolean
		for _, p in pts do
			for _, b in opts.pitchBoxes do
				if Geo.inBox(b, p[1], p[2], 6) then
					return true
				end
			end
		end
		return false
	end

	local bridges = byKind(site, "bridge_deck")
	local function onBridge(x: number, y: number): boolean
		for _, f in bridges do
			if Geo.pointInPoly(x, y, f.c) then
				return true
			end
		end
		return false
	end

	-- ── paved / gravel surfaces ──
	local surfaces: { Surface } = {}
	local islands: { Surface } = {}
	local ground = folder(m, "Surfaces")
	local layer = 0
	local function surface(f: Feature, name: string, color: Color3, mat: Enum.Material, top: number)
		local cx, cy = centroid(f.c)
		if nearPitch(f.c) or onBridge(cx, cy) or math.abs(cx) > 300 or math.abs(cy) > 300 then
			return
		end
		layer = (layer + 1) % 5
		local big = area(f.c) > 3000
		-- 0.012 stud layers: overlapping surfaces stay apart in depth (no z-fighting), all below markings (0.35)
		count(name, raster(ground, name, f.c, if big then 1.5 else 1, -0.2, top + layer * 0.012, color, mat))
		table.insert(surfaces, { pts = f.c, bb = bboxOf(f.c) })
	end
	local function closedOrOpen(f: Feature, open: Color3, openMat: Enum.Material): (Color3, Enum.Material)
		if f.class == "gesloten verharding" and f.plus ~= "betonstraatstenen" then
			return ASPHALT, Enum.Material.Asphalt
		end
		return open, openMat
	end
	for _, f in byKind(site, "road_area") do
		local col, mat = closedOrOpen(f, PAVERS, Enum.Material.Brick)
		surface(f, if mat == Enum.Material.Asphalt then "Asphalt" else "Pavers", col, mat, 0.3)
	end
	for _, f in byKind(site, "parking_bay_area") do
		local col, mat = closedOrOpen(f, PAVERS, Enum.Material.Brick)
		surface(f, "ParkingBays", col, mat, 0.3)
	end
	for _, f in byKind(site, "half_paved_gravel") do
		surface(f, "GravelParking", GRAVEL, Enum.Material.Pebble, 0.26)
	end
	for _, f in byKind(site, "paved_closed") do
		surface(f, "Concrete", CONCRETE, Enum.Material.Concrete, 0.3)
	end
	for _, f in byKind(site, "paved_open") do
		surface(f, "Pavers", PAVERS, Enum.Material.Brick, 0.3)
	end
	for _, f in byKind(site, "footpath_area") do
		local col, mat = closedOrOpen(f, Color3.fromRGB(160, 155, 148), Enum.Material.Pavement)
		surface(f, "Footpath", col, mat, 0.28)
	end
	for _, f in byKind(site, "cyclepath_area") do
		surface(f, "CyclePath", CYCLE_RED, Enum.Material.Asphalt, 0.28)
	end

	local function inList(list: { Surface }, x: number, y: number, margin: number): boolean
		for _, sf in list do
			local bb = sf.bb
			if x < bb[1] - margin or x > bb[2] + margin or y < bb[3] - margin or y > bb[4] + margin then
				continue
			end
			if Geo.pointInPoly(x, y, sf.pts) then
				return true
			end
			if margin > 0 then
				for _, o in { { margin, 0 }, { -margin, 0 }, { 0, margin }, { 0, -margin } } do
					if Geo.pointInPoly(x + o[1], y + o[2], sf.pts) then
						return true
					end
				end
			end
		end
		return false
	end

	-- ── planting islands: kerb ring + raised snowy bed, left empty for the vegetation pass ──
	local isl = folder(m, "PlantingIslands")
	for _, f in byKind(site, "planting_or_grass") do
		local cx, cy = centroid(f.c)
		if nearPitch(f.c) or area(f.c) > ISLAND_MAX_AREA or cx < -140 or cx > 0 or cy < 25 or cy > 130 then
			continue
		end
		local im = Geo.model(isl, "PlantingIsland")
		im:SetAttribute("CentreX", cx)
		im:SetAttribute("CentreY", cy)
		im:SetAttribute("Area", math.floor(area(f.c)))
		raster(im, "Bed", f.c, 1, -0.2, 0.6, BED, Enum.Material.Snow)
		for i = 1, #f.c - 1 do
			local a, b = f.c[i], f.c[i + 1]
			if (a[1] - b[1]) ^ 2 + (a[2] - b[2]) ^ 2 < 0.25 then
				continue
			end
			local k = Geo.strip(
				im,
				"Kerb",
				CFrame.new(),
				a[1],
				-a[2],
				b[1],
				-b[2],
				0.15,
				0.86,
				0.23,
				KERB,
				Enum.Material.Concrete
			)
			k.CanCollide = true
		end
		table.insert(islands, { pts = f.c, bb = bboxOf(f.c) })
		count("islands")
	end

	-- ── ploughed snow along the outer edges of every surface ──
	local banks = folder(m, "SnowBanks")
	for _, sf in surfaces do
		local pts = sf.pts
		for i = 1, #pts - 1 do
			local a, b = pts[i], pts[i + 1]
			local len = math.sqrt((b[1] - a[1]) ^ 2 + (b[2] - a[2]) ^ 2)
			if len < 1 then
				continue
			end
			local ux, uy = (b[1] - a[1]) / len, (b[2] - a[2]) / len
			local mx, my = (a[1] + b[1]) / 2, (a[2] + b[2]) / 2
			local outer = false
			for _, side in { -1, 1 } do
				local px, py = mx - uy * 0.6 * side, my + ux * 0.6 * side
				if not inList(surfaces, px, py, 0) and not inList(islands, px, py, 0) and not onBridge(px, py) then
					outer = true
				end
			end
			if outer then
				Geo.strip(
					banks,
					"SnowBank",
					CFrame.new(),
					a[1],
					-a[2],
					b[1],
					-b[2],
					0.55,
					0.45,
					0.25,
					C.snow,
					Enum.Material.Snow
				)
				count("snowBanks")
			end
		end
	end

	-- ── parking rows: bay lines on hard surfaces, disabled bays, edge line, parked cars ──
	local marks = folder(m, "Markings")
	local cars = folder(m, "ParkedCars")
	local gravel = {}
	for _, f in byKind(site, "half_paved_gravel") do
		table.insert(gravel, { pts = f.c, bb = bboxOf(f.c) })
	end
	local rows = byKind(site, "parking_row")
	local carRng = Random.new(808)
	local carIndex = 0
	for ri, r in rows do
		local A, B = r.c[1], r.c[2]
		local len = math.sqrt((B[1] - A[1]) ^ 2 + (B[2] - A[2]) ^ 2)
		local ux, uy = unit(B[1] - A[1], B[2] - A[2])
		local nx, ny = -uy, ux
		local n = r.count or math.max(1, math.floor(len / 2.5))
		local w = len / n
		local ang = math.atan2(uy, ux)
		local mx, my = (A[1] + B[1]) / 2, (A[2] + B[2]) / 2
		local marked = not inList(gravel, mx, my, 0)
		if marked then
			for i = 0, n do
				local px, py = A[1] + ux * w * i, A[2] + uy * w * i
				Geo.strip(
					marks,
					"BayLine",
					CFrame.new(),
					px - nx * BAY_DEPTH / 2,
					-(py - ny * BAY_DEPTH / 2),
					px + nx * BAY_DEPTH / 2,
					-(py + ny * BAY_DEPTH / 2),
					0.1,
					0.05,
					0.33,
					WHITE
				)
				count("bayLines")
			end
			-- the 7-bay row by the building: last three are disabled bays (photo 18_19_58, aerial)
			if n == 7 then
				for i = 5, 7 do
					local t = (i - 0.5) * w
					local cx, cy = A[1] + ux * t, A[2] + uy * t
					local cf = flat(cx, cy, 0.33, ang)
					part(marks, "DisabledBay", Vector3.new((w - 0.25) * S, 0.04, (BAY_DEPTH - 0.3) * S), cf, SIGN_BLUE).CanCollide =
						false
					wheelchair(marks, cf * CFrame.Angles(0, math.rad(90), 0))
					count("disabledBays")
				end
			end
		else
			-- gravel rows are unmarked; the long north row has a white edge line along its lane
			if n >= 10 then
				local side = if inList(surfaces, mx + nx * 4, my + ny * 4, 0)
						and not inList(gravel, mx + nx * 4, my + ny * 4, 0)
					then 1
					else -1
				local off = side * (BAY_DEPTH / 2 + 0.3)
				local d = 0
				while d + 1.5 <= len do
					local x1, y1 = A[1] + ux * d + nx * off, A[2] + uy * d + ny * off
					local x2, y2 = x1 + ux * 1.5, y1 + uy * 1.5
					Geo.strip(marks, "EdgeLine", CFrame.new(), x1, -y1, x2, -y2, 0.1, 0.05, 0.33, WHITE)
					d += 3
				end
			end
		end
		for _, spec in CARS do
			if spec[1] == ri and spec[2] <= n then
				carIndex += 1
				local t = (spec[2] - 0.5) * w
				local cx, cy = A[1] + ux * t, A[2] + uy * t
				local flip = if carRng:NextNumber() < 0.5 then 0 else math.pi
				-- car's local Z runs along the bay (perpendicular to the row)
				local cf = flat(cx, cy, if marked then 0.3 else 0.26, ang + flip)
				car(cars, cf, CAR_COLORS[(carIndex - 1) % #CAR_COLORS + 1])
				count("cars")
			end
		end
	end

	-- ── lamps and street lights ──
	local lights = folder(m, "Lights")
	for i, f in byKind(site, "carpark_lamp") do
		local p = f.c[1]
		carparkLamp(lights, p[1], p[2], math.max(f.h or 4, 5), LIT_LAMPS[i] == true)
		count("carparkLamps")
	end
	for _, f in byKind(site, "street_light") do
		local p = f.c[1]
		-- arm over the nearest surface
		local best, bx, by = math.huge, 1, 0
		for a = 0, 330, 30 do
			local dx, dy = math.cos(math.rad(a)), math.sin(math.rad(a))
			for dist = 1, 6 do
				if inList(surfaces, p[1] + dx * dist, p[2] + dy * dist, 0) then
					if dist < best then
						best, bx, by = dist, dx, dy
					end
					break
				end
			end
		end
		local lit = p[1] < -60 and p[2] < 120 -- the two at the car-park entry
		streetLight(lights, p[1], p[2], math.max(f.h or 5, 6), bx, by, lit)
		count("streetLights")
	end

	-- ── bollards ──
	local furn = folder(m, "Furniture")
	for _, f in byKind(site, "bollard") do
		local p = f.c[1]
		bollard(furn, p[1], p[2], f.h or 0.9, BOLLARD_RED, WHITE)
		count("bollards")
	end

	-- ── P signs ──
	for _, sp in P_SIGNS do
		local sm = Geo.model(furn, "ParkingSign")
		local x, y = sp.at[1], sp.at[2]
		cylinderUp(sm, "Pole", x, y, 0, 2.5, 0.07, LAMP_GREY, Enum.Material.Metal)
		local cf = Props.facing(x, y, 2.2 * S, sp.face[1], sp.face[2])
		local board =
			part(sm, "Board", Vector3.new(0.6 * S, 0.6 * S, 0.04 * S), cf * CFrame.new(0, 0, -0.06 * S), SIGN_BLUE)
		Geo.label(board, Enum.NormalId.Front, "P", WHITE, Enum.Font.GothamBold, 40)
		local sub = part(
			sm,
			"SubBoard",
			Vector3.new(0.6 * S, 0.22 * S, 0.04 * S),
			cf * CFrame.new(0, -0.45 * S, -0.06 * S),
			WHITE
		)
		Geo.label(sub, Enum.NormalId.Front, "<   >", Color3.fromRGB(20, 20, 20), Enum.Font.GothamBold, 40)
		count("pSigns")
	end

	-- ── waste containers (blue lids) by the entrance path ──
	for _, p in BINS do
		local cf = flat(p[1], p[2], 0.3, math.rad(35))
		PropModels.build(
			furn,
			"WheelieBin",
			cf,
			{ height = 1.25 * S, collide = true, name = "WasteContainer" },
			function()
				local bm = Geo.model(furn, "WasteContainer")
				box(bm, "Body", cf * CFrame.new(0, 0.15 * S, 0), 1.4, 1.1, 1.1, BIN_BODY)
				box(bm, "Lid", cf * CFrame.new(0, 1.25 * S, 0), 1.45, 1.15, 0.08, BIN_LID)
				box(bm, "Snow", cf * CFrame.new(0, 1.33 * S, 0), 1.3, 1.0, 0.08, C.snow, Enum.Material.Snow)
				return bm
			end
		)
		count("bins")
	end
	do
		local ym = Geo.model(furn, "LitterBin")
		cylinderUp(ym, "Post", YELLOW_BIN[1], YELLOW_BIN[2], 0, 1.0, 0.06, LAMP_GREY, Enum.Material.Metal)
		cylinderUp(ym, "Bin", YELLOW_BIN[1] + 0.25, YELLOW_BIN[2], 0.45 * S, 0.55, 0.4, Color3.fromRGB(220, 180, 40))
		count("bins")
	end

	-- ── utility boxes ──
	local util = folder(m, "Utility")
	for _, f in byKind(site, "paved_closed") do
		local cx, cy = centroid(f.c)
		if cx > -135 and cx < -120 and cy > 75 and cy < 85 then
			-- the beige electricity kiosk by the access road (18_19_46) stands on this slab
			local b = Geo.obb(f.c)
			local km = Geo.model(util, "UtilityKiosk")
			local cf = Geo.boxCFrame(b, 0.3)
			box(km, "Body", cf, b.L - 0.1, b.W - 0.1, 1.8, BEIGE, Enum.Material.Concrete)
			box(km, "Lid", cf * CFrame.new(0, 1.8 * S, 0), b.L + 0.1, b.W + 0.1, 0.08, Color3.fromRGB(175, 170, 152))
			box(km, "Snow", cf * CFrame.new(0, 1.88 * S, 0), b.L - 0.1, b.W - 0.1, 0.1, C.snow, Enum.Material.Snow)
			count("kiosks")
		end
	end
	do
		local g = GREEN_CABINET
		local cf = Props.facing(g.at[1], g.at[2], 0.6, g.face[1], g.face[2]) -- on the raised island bed
		local gm = Geo.model(util, "GreenCabinet")
		box(gm, "Body", cf, 1.2, 0.5, 1.2, CABINET_GREEN)
		local lamp = box(
			gm,
			"Light",
			cf * CFrame.new(0.3 * S, 1.2 * S, 0),
			0.08,
			0.08,
			0.06,
			Color3.fromRGB(220, 30, 30),
			Enum.Material.Neon
		)
		lamp.Shape = Enum.PartType.Ball
		box(gm, "Snow", cf * CFrame.new(0, 1.2 * S, 0), 1.15, 0.45, 0.06, C.snow, Enum.Material.Snow)
		-- yellow/black bent-pipe protection hoop in front
		for _, sx in { -0.7, 0.7 } do
			box(gm, "HoopLeg", cf * CFrame.new(sx * S, 0, -0.75 * S), 0.07, 0.07, 0.9, HOOP_YELLOW, Enum.Material.Metal)
		end
		box(gm, "HoopBar", cf * CFrame.new(0, 0.86 * S, -0.75 * S), 1.47, 0.07, 0.07, BLACK, Enum.Material.Metal)
		count("cabinets")
	end
	do
		local g = SMALL_BOX
		local cf = Props.facing(g.at[1], g.at[2], 0, g.face[1], g.face[2])
		local sm = Geo.model(util, "UtilityBox")
		box(sm, "Body", cf, 1.4, 0.7, 1.3, BEIGE, Enum.Material.Concrete)
		box(sm, "Snow", cf * CFrame.new(0, 1.3 * S, 0), 1.35, 0.65, 0.08, C.snow, Enum.Material.Snow)
		local front = cf * CFrame.new(0, 0, -1.0 * S)
		for _, sx in { -0.6, 0.6 } do
			local p = front * CFrame.new(sx * S, 0, 0)
			bollard(sm, p.X / S, -p.Z / S, 0.9, BOLLARD_RED, BLACK)
		end
		count("kiosks")
	end

	-- ── welcome sign on two white posts ──
	do
		local ws = WELCOME_SIGN
		local wm = Geo.model(furn, "WelcomeSign")
		local base = Props.facing(ws.at[1], ws.at[2], 0, ws.face[1], ws.face[2])
		for _, sx in { -0.75, 0.75 } do
			box(wm, "Post", base * CFrame.new(sx * S, 0, 0.05 * S), 0.1, 0.1, 2.1, WHITE)
		end
		local boardCF = base * CFrame.new(0, 1.65 * S, -0.03 * S)
		part(
			wm,
			"Frame",
			Vector3.new(1.86 * S, 0.96 * S, 0.04 * S),
			boardCF * CFrame.new(0, 0, 0.02 * S),
			Color3.fromRGB(160, 162, 165),
			Enum.Material.Metal
		)
		local board =
			part(wm, "Board", Vector3.new(1.8 * S, 0.9 * S, 0.04 * S), boardCF * CFrame.new(0, 0, -0.01 * S), WHITE)
		part(
			wm,
			"Snow",
			Vector3.new(1.84 * S, 0.06 * S, 0.1 * S),
			boardCF * CFrame.new(0, 0.5 * S, 0.01 * S),
			C.snow,
			Enum.Material.Snow
		).CanCollide =
			false
		local gui = Instance.new("SurfaceGui")
		gui.Face = Enum.NormalId.Front
		gui.SizingMode = Enum.SurfaceGuiSizingMode.PixelsPerStud
		gui.PixelsPerStud = 60
		gui.LightInfluence = 0.6
		gui.Parent = board
		-- one label per line, as on the real board: "Welkom bij" / "SVC '08"
		for i, line in { "Welkom bij", "SVC '08" } do
			local text = Instance.new("TextLabel")
			text.BackgroundTransparency = 1
			text.Position = UDim2.fromScale(0.05, 0.12 + (i - 1) * 0.4)
			text.Size = UDim2.fromScale(if opts.logoImage then 0.6 else 0.9, 0.36)
			text.Text = line
			text.TextScaled = true
			text.TextXAlignment = Enum.TextXAlignment.Left
			text.Font = Enum.Font.GothamBlack
			text.TextColor3 = Color3.fromRGB(20, 20, 20)
			text.Parent = gui
		end
		if opts.logoImage then
			local img = Instance.new("ImageLabel")
			img.BackgroundTransparency = 1
			img.Position = UDim2.fromScale(0.68, 0.06)
			img.Size = UDim2.fromScale(0.28, 0.88)
			img.ScaleType = Enum.ScaleType.Fit
			img.Image = opts.logoImage
			img.Parent = gui
		end
		count("welcomeSign")
	end

	-- ── bike parking: slab + white staple racks ──
	for _, f in byKind(site, "bike_parking") do
		count("bikeSlab", raster(furn, "BikeParkingSlab", f.c, 1, -0.2, 0.34, CONCRETE, Enum.Material.Concrete))
	end
	local bikes = folder(m, "Bicycles")
	local bikeRng = Random.new(2008)
	for rowIndex, f in byKind(site, "bike_rack_row") do
		local A, B = f.c[1], f.c[2]
		local n = f.count or 8
		local ux, uy = unit(B[1] - A[1], B[2] - A[2])
		local ang = math.atan2(uy, ux)
		for i = 0, n - 1 do
			local t = i / math.max(1, n - 1)
			local x, y = A[1] + (B[1] - A[1]) * t, A[2] + (B[2] - A[2]) * t
			local cf = flat(x, y, 0.34, ang)
			local rm = Geo.model(furn, "BikeRack")
			for _, sz in { -0.35, 0.35 } do
				box(rm, "Leg", cf * CFrame.new(0, 0, sz * S), 0.05, 0.05, 0.8, WHITE, Enum.Material.Metal)
			end
			box(rm, "Top", cf * CFrame.new(0, 0.78 * S, 0), 0.05, 0.75, 0.05, WHITE, Enum.Material.Metal)
			count("bikeRacks")
			-- about two thirds of the racks hold a bike, leaning beside the staple
			if (i + rowIndex) % 3 ~= 2 then
				local flipBike = if bikeRng:NextNumber() < 0.5 then 0 else math.pi
				bicycle(
					bikes,
					cf * CFrame.new(0.14 * S, 0, 0) * CFrame.Angles(0, flipBike, 0),
					BIKE_COLORS[bikeRng:NextInteger(1, #BIKE_COLORS)]
				)
				count("bicycles")
			end
		end
	end

	-- ── piano-key markings where the brick road meets the asphalt entry (18_19_46) ──
	do
		local a, b = { -142.7, 78.6 }, { -140.9, 76.0 }
		local ux, uy = unit(b[1] - a[1], b[2] - a[2])
		local len = math.sqrt((b[1] - a[1]) ^ 2 + (b[2] - a[2]) ^ 2)
		local ang = math.atan2(uy, ux)
		for i = 0, 4 do
			local t = (i + 0.5) / 5 * len
			local x, y = a[1] + ux * t + uy * 0.5, a[2] + uy * t - ux * 0.5
			part(marks, "PianoKey", Vector3.new(0.3 * S, 0.05, 0.5 * S), flat(x, y, 0.33, ang), WHITE).CanCollide =
				false
		end
	end

	-- ── bridges: deck + railings both sides ──
	local br = folder(m, "Bridges")
	for _, f in bridges do
		local b = Geo.obb(f.c)
		local road = b.W > 3
		local bm = Geo.model(br, "Bridge")
		local cf = Geo.boxCFrame(b, 0)
		part(
			bm,
			"Deck",
			Vector3.new((b.L + 0.6) * S, 1.0, b.W * S),
			cf * CFrame.new(0, 0.1, 0),
			if road then PAVERS else WOOD,
			if road then Enum.Material.Brick else Enum.Material.WoodPlanks
		)
		for _, side in { -1, 1 } do
			local z = side * (b.W / 2 - 0.08) * S
			part(
				bm,
				"Rail",
				Vector3.new(b.L * S, 0.08 * S, 0.08 * S),
				cf * CFrame.new(0, 0.6 + 1.0 * S, z),
				LAMP_GREY,
				Enum.Material.Metal
			)
			part(
				bm,
				"RailMid",
				Vector3.new(b.L * S, 0.05 * S, 0.05 * S),
				cf * CFrame.new(0, 0.6 + 0.5 * S, z),
				LAMP_GREY,
				Enum.Material.Metal
			)
			local np = math.max(1, math.floor(b.L / 2.5))
			for i = 0, np do
				local x = (-b.L / 2 + b.L * i / np) * S
				part(
					bm,
					"RailPost",
					Vector3.new(0.07 * S, 1.0 * S, 0.07 * S),
					cf * CFrame.new(x, 0.6 + 0.5 * S, z),
					LAMP_GREY,
					Enum.Material.Metal
				)
			end
		end
		count("bridges")
	end

	-- ── pumping station + drain gully ──
	for _, f in byKind(site, "pumping_station") do
		local b = Geo.obb(f.c)
		local pm = Geo.model(util, "PumpingStation")
		local cf = Geo.boxCFrame(b, 0)
		box(pm, "Walls", cf, b.L, b.W, 2.3, BRICK, Enum.Material.Brick)
		box(
			pm,
			"Roof",
			cf * CFrame.new(0, 2.3 * S, 0),
			b.L + 0.2,
			b.W + 0.2,
			0.15,
			Color3.fromRGB(60, 60, 62),
			Enum.Material.Metal
		)
		box(pm, "Snow", cf * CFrame.new(0, 2.45 * S, 0), b.L + 0.1, b.W + 0.1, 0.1, C.snow, Enum.Material.Snow)
		box(
			pm,
			"Door",
			cf * CFrame.new(0, 0, -(b.W / 2 + 0.01) * S),
			0.9,
			0.05,
			2.0,
			Color3.fromRGB(70, 90, 80),
			Enum.Material.Metal
		)
		count("pumpingStation")
	end
	for _, f in byKind(site, "drain_gully") do
		local p = f.c[1]
		part(
			furn,
			"DrainGully",
			Vector3.new(0.5 * S, 0.05, 0.4 * S),
			flat(p[1], p[2], 0.33, 0),
			Color3.fromRGB(40, 40, 42),
			Enum.Material.DiamondPlate
		)
	end

	local parts = 0
	for _, d in m:GetDescendants() do
		if d:IsA("BasePart") then
			parts += 1
		end
	end
	local list = {}
	for k, v in counts do
		table.insert(list, k .. "=" .. v)
	end
	table.sort(list)
	local function covers(x: number, y: number, margin: number): boolean
		return inList(surfaces, x, y, margin) or inList(islands, x, y, margin) or onBridge(x, y)
	end
	return { covers = covers, summary = string.format("site %d parts (%s)", parts, table.concat(list, " ")) }
end

return Site
