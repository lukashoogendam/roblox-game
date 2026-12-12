--!strict
-- The SVC '08 clubhouse, modelled after the club's photos and 3D BAG (LoD2.2) heights:
--   ground floor brick (0 - 3.2 m), centre canteen with glass front + brick piers (3.2 - 7.4 m),
--   first-floor terraces on both wings (3.2 m), a 5-tier stand in front, and five curved white
--   "sail" roofs cantilevered over the stand. Feature positions around it come from the PDOK
--   aerial photo (world metres).

local Geo = require(script.Parent.Geo)

local S = Geo.S
local C = Geo.COLORS
local part, wedge, folder, model = Geo.part, Geo.wedge, Geo.folder, Geo.model

local Clubhouse = {}

local H1 = 3.2 -- first floor / terrace level (3D BAG b3_h_dak_min)
local H2 = 7.4 -- main roof (3D BAG b3_h_dak_50p)
local CENTRE_HALF = 13 -- canteen half-width
local UPPER_HALF = 22 -- upper back block half-width
local TERRACE_DEPTH = 7.8
local BALCONY_DEPTH = 1.8
local STAND_HALF = 15
local STAND_DEPTH = 8 -- stand + sails reach ~10 m in front of the facade (aerial photo)
local STAND_OFFSET_U = 4 -- stand/sails sit ~4 m towards the north-east end (aerial photo)
local PASSAGE_HALF = 1.6
local SAIL_COUNT = 5
local SAIL_HALF = 16

-- measured on the PDOK aerial photo (world metres)
local PLAYGROUND = { -88, 33 }
local PAVED_CIRCLE = { -80, 37 }
local PICNIC = { { -50.8, 54.9 }, { -42.5, 58.2 } }
local BIKE_RACK = { -99, 56 }

export type Result = {
	box: Geo.Box,
	frame: CFrame,
	blockers: { Geo.Box },
	spawnCFrame: CFrame,
	treeSpot: { number },
}

function Clubhouse.Build(parent: Instance, footprint: { Geo.Pt }, pitch: Geo.Box, opts: { [string]: any }): Result
	local b = Geo.obb(footprint)
	local hl, hw = b.L / 2, b.W / 2
	local _, pv = Geo.toBoxLocal(b, pitch.cx, pitch.cy)
	-- flip so that local +Z always points at the pitch ("front")
	local flip = if pv < 0 then 1 else -1
	local so = flip * STAND_OFFSET_U -- stand centre along the building (local x)
	local frame = Geo.boxCFrame(b, Geo.GROUND_Y) * (if flip == 1 then CFrame.new() else CFrame.Angles(0, math.pi, 0))

	-- frame helpers: x along the building, y up, f towards the pitch (all metres)
	local function at(x: number, y: number, f: number): CFrame
		return frame * CFrame.new(x * S, y * S, f * S)
	end
	local function box(
		p: Instance,
		name: string,
		x0: number,
		x1: number,
		y0: number,
		y1: number,
		f0: number,
		f1: number,
		color: Color3,
		mat: Enum.Material?
	): Part
		return part(
			p,
			name,
			Vector3.new((x1 - x0) * S, (y1 - y0) * S, (f1 - f0) * S),
			at((x0 + x1) / 2, (y0 + y1) / 2, (f0 + f1) / 2),
			color,
			mat
		)
	end
	local function toLocal(wx: number, wy: number): (number, number)
		local u, v = Geo.toBoxLocal(b, wx, wy)
		return flip * u, -flip * v
	end

	local m = model(parent, "Clubhouse")
	m:SetAttribute("Source", "3D BAG 0629100000020429 + svc08.nl photos")

	-- ── ground floor ──
	local ground = box(m, "GroundFloor", -hl, hl, 0, H1, -hw, hw, C.brick, Enum.Material.Brick)
	m.PrimaryPart = ground
	local windows = folder(m, "Windows")
	local function windowRow(x0: number, x1: number, y0: number, y1: number, f: number, step: number)
		local n = math.max(1, math.floor((x1 - x0) / step))
		local w = (x1 - x0) / n
		for i = 0, n - 1 do
			local cx = x0 + (i + 0.5) * w
			local pane = part(
				windows,
				"Window",
				Vector3.new((w - 0.5) * S, (y1 - y0) * S, 0.3),
				at(cx, (y0 + y1) / 2, f),
				C.glass,
				Enum.Material.Glass
			)
			pane.Reflectance = 0.15
			part(
				windows,
				"Sill",
				Vector3.new((w - 0.3) * S, 0.3, 0.8),
				at(cx, y0 - 0.05, f),
				C.concrete,
				Enum.Material.Concrete
			)
		end
	end
	windowRow(-hl + 1, hl - 1, 1.0, 2.3, -hw - 0.02, 3) -- back (car park side)
	windowRow(-hl + 1, so - STAND_HALF - 2.5, 1.0, 2.3, hw + 0.02, 3) -- wing fronts
	windowRow(so + STAND_HALF + 2.5, hl - 1, 1.0, 2.3, hw + 0.02, 3)

	-- doors: under the stand (pitch side) and the main entrance on the car-park side
	box(m, "PitchDoor", so - 1.3, so + 1.3, 0, 2.4, hw, hw + 0.15, C.frame, Enum.Material.Wood)
	box(m, "MainEntrance", -2, 2, 0, 2.6, -hw - 0.15, -hw, C.glass, Enum.Material.Glass)
	box(m, "EntranceCanopy", -3.5, 3.5, 2.8, 3.1, -hw - 2.5, -hw, C.frame, Enum.Material.Metal)

	-- ── upper floor ──
	local upper = folder(m, "Upper")
	local fBackFront = hw - TERRACE_DEPTH -- front face of the upper back block
	local fGlass = hw - BALCONY_DEPTH -- canteen glass line
	box(upper, "BackBlock", -UPPER_HALF, UPPER_HALF, H1, H2, -hw, fBackFront, C.brick, Enum.Material.Brick)
	-- canteen interior (seen through the glass) + warm light
	local interior = box(
		upper,
		"CanteenInterior",
		-CENTRE_HALF,
		CENTRE_HALF,
		H1,
		H2,
		fBackFront,
		fGlass - 0.6,
		Color3.fromRGB(110, 82, 60),
		Enum.Material.Wood
	)
	local warm = Instance.new("SurfaceLight")
	warm.Face = Enum.NormalId.Back
	warm.Color = Color3.fromRGB(255, 200, 140)
	warm.Range = 14
	warm.Brightness = 1.2
	warm.Parent = interior
	-- canteen glass front with brick piers and dark mullions
	local piers = { -CENTRE_HALF, -6.5, 0, 6.5, CENTRE_HALF }
	for i, x in piers do
		box(upper, "Pier", x - 0.6, x + 0.6, H1, H2, fGlass - 0.6, fGlass + 0.15, C.brick, Enum.Material.Brick)
		if i < #piers then
			local x0, x1 = x + 0.6, piers[i + 1] - 0.6
			local pane = box(
				upper,
				"CanteenGlass",
				x0,
				x1,
				H1,
				H2 - 0.6,
				fGlass - 0.05,
				fGlass + 0.05,
				C.glass,
				Enum.Material.Glass
			)
			pane.Transparency = 0.35
			pane.Reflectance = 0.2
			local n = math.floor((x1 - x0) / 1.6)
			for k = 1, n - 1 do
				local mx = x0 + k * (x1 - x0) / n
				box(
					upper,
					"Mullion",
					mx - 0.06,
					mx + 0.06,
					H1,
					H2 - 0.6,
					fGlass,
					fGlass + 0.12,
					C.frame,
					Enum.Material.Metal
				)
			end
			box(upper, "Transom", x0, x1, H1 + 2.3, H1 + 2.42, fGlass, fGlass + 0.12, C.frame, Enum.Material.Metal)
		end
	end
	box(
		upper,
		"Fascia",
		-CENTRE_HALF - 0.6,
		CENTRE_HALF + 0.6,
		H2 - 0.6,
		H2,
		fGlass - 0.6,
		fGlass + 0.2,
		C.frame,
		Enum.Material.Metal
	)
	-- wing rooms behind the terraces: glass fronts facing the terraces
	for _, side in { -1, 1 } do
		local x0, x1 = side * CENTRE_HALF, side * UPPER_HALF
		windowRow(math.min(x0, x1) + 0.5, math.max(x0, x1) - 0.5, H1 + 0.4, H2 - 0.9, fBackFront + 0.02, 2.4)
		-- side walls of the canteen block towards the terraces
		box(
			upper,
			"CanteenSide",
			side * CENTRE_HALF - 0.3,
			side * CENTRE_HALF + 0.3,
			H1,
			H2,
			fBackFront,
			fGlass,
			C.brick,
			Enum.Material.Brick
		)
	end
	windowRow(-UPPER_HALF + 1, UPPER_HALF - 1, H1 + 0.9, H2 - 0.9, -hw - 0.02, 3) -- back upper windows

	-- ── roof: membrane, solar panels, snow ──
	local roof = folder(m, "Roof")
	box(roof, "RoofBack", -UPPER_HALF, UPPER_HALF, H2, H2 + 0.3, -hw, fBackFront, C.asphalt, Enum.Material.Slate)
	box(
		roof,
		"RoofCanteen",
		-CENTRE_HALF - 0.6,
		CENTRE_HALF + 0.6,
		H2,
		H2 + 0.3,
		fBackFront,
		fGlass + 0.2,
		C.asphalt,
		Enum.Material.Slate
	)
	local rowCount = math.floor((hw - TERRACE_DEPTH + hw) / 1.4)
	for r = 0, rowCount - 1 do
		local f = -hw + 0.8 + r * 1.4
		local panel = part(
			roof,
			"SolarRow",
			Vector3.new((UPPER_HALF * 2 - 2) * S, 0.15 * S, 1.0 * S),
			at(0, H2 + 0.55, f) * CFrame.Angles(math.rad(-12), 0, 0),
			C.solar,
			Enum.Material.Glass
		)
		panel.Reflectance = 0.25
		if r % 2 == 0 then
			part(
				roof,
				"SnowOnPanel",
				Vector3.new(panel.Size.X, 0.3, panel.Size.Z * 0.6),
				panel.CFrame * CFrame.new(0, panel.Size.Y / 2 + 0.15, -panel.Size.Z * 0.2),
				C.snow,
				Enum.Material.Snow
			).CanCollide =
				false
		end
	end
	-- low wing roofs = terrace decks
	for _, side in { -1, 1 } do
		local xa, xb = side * CENTRE_HALF, side * hl
		box(
			m,
			"TerraceDeck",
			math.min(xa, xb),
			math.max(xa, xb),
			H1,
			H1 + 0.25,
			fBackFront,
			hw,
			Color3.fromRGB(176, 168, 156),
			Enum.Material.Concrete
		)
		local xe, xf = side * UPPER_HALF, side * hl
		box(
			m,
			"WingRoof",
			math.min(xe, xf),
			math.max(xe, xf),
			H1,
			H1 + 0.25,
			-hw,
			fBackFront,
			C.asphalt,
			Enum.Material.Slate
		)
	end
	box(
		m,
		"Balcony",
		-CENTRE_HALF,
		CENTRE_HALF,
		H1,
		H1 + 0.25,
		fGlass,
		hw,
		Color3.fromRGB(176, 168, 156),
		Enum.Material.Concrete
	)

	-- railings: glass + steel along the whole first-floor front and the wing ends
	local rails = folder(m, "Railings")
	local function railing(x0: number, f0: number, x1: number, f1: number)
		local len = math.sqrt((x1 - x0) ^ 2 + (f1 - f0) ^ 2)
		local cf = at((x0 + x1) / 2, H1 + 0.25 + 0.55, (f0 + f1) / 2)
			* CFrame.Angles(0, -math.atan2(f1 - f0, x1 - x0), 0)
		local glass = part(
			rails,
			"RailGlass",
			Vector3.new(len * S, 1.0 * S, 0.2),
			cf,
			Color3.fromRGB(200, 220, 230),
			Enum.Material.Glass
		)
		glass.Transparency = 0.6
		part(
			rails,
			"RailTop",
			Vector3.new(len * S, 0.25, 0.5),
			cf * CFrame.new(0, 0.55 * S, 0),
			C.metal,
			Enum.Material.Metal
		)
	end
	-- front railing with openings where the centre and side stairs arrive
	railing(-hl, hw, so - STAND_HALF - 2, hw)
	railing(so - STAND_HALF, hw, so - PASSAGE_HALF - 2, hw)
	railing(so + PASSAGE_HALF + 2, hw, so + STAND_HALF, hw)
	railing(so + STAND_HALF + 2, hw, hl, hw)
	railing(-hl, fBackFront, -hl, hw)
	railing(hl, fBackFront, hl, hw)

	-- terrace furniture
	local furniture = folder(m, "TerraceFurniture")
	local rattan = Color3.fromRGB(150, 110, 70)
	for _, side in { -1, 1 } do
		for k = 0, 2 do
			local x = side * (CENTRE_HALF + 2.5 + k * 3.5)
			for _, f in { hw - 2, hw - 5 } do
				local top = part(
					furniture,
					"Table",
					Vector3.new(1.0 * S, 0.1 * S, 1.0 * S),
					at(x, H1 + 0.25 + 0.75, f),
					Color3.fromRGB(60, 60, 60),
					Enum.Material.Metal
				)
				top.Shape = Enum.PartType.Cylinder
				top.CFrame = top.CFrame * CFrame.Angles(0, 0, math.rad(90))
				top.Size = Vector3.new(0.1 * S, 1.0 * S, 1.0 * S)
				for _, dx in { -0.8, 0.8 } do
					part(
						furniture,
						"Chair",
						Vector3.new(0.55 * S, 0.8 * S, 0.55 * S),
						at(x + dx, H1 + 0.25 + 0.4, f),
						rattan,
						Enum.Material.Fabric
					)
				end
			end
		end
	end

	-- ── stand (tribune) ──
	local stand = folder(m, "Stand")
	local tiers = 6
	local tierDepth = STAND_DEPTH / tiers
	local function tierBlock(x0: number, x1: number)
		for k = 1, tiers do
			local top = H1 * k / tiers
			local f0 = hw + STAND_DEPTH - k * tierDepth
			box(stand, "Tier", x0, x1, 0, top, f0, f0 + tierDepth, C.concrete, Enum.Material.Concrete)
			box(
				stand,
				"Bench",
				x0 + 0.2,
				x1 - 0.2,
				top,
				top + 0.42,
				f0 + tierDepth * 0.45,
				f0 + tierDepth * 0.85,
				Color3.fromRGB(84, 72, 66),
				Enum.Material.Wood
			)
		end
	end
	local function stairs(x0: number, x1: number)
		local steps = 11
		local d = STAND_DEPTH / steps
		for k = 1, steps do
			local top = H1 * k / steps
			local f0 = hw + STAND_DEPTH - k * d
			box(stand, "Step", x0, x1, 0, top, f0, f0 + d, Color3.fromRGB(160, 158, 152), Enum.Material.Concrete)
		end
		for _, x in { x0 + 0.1, x1 - 0.1 } do
			local len = math.sqrt(STAND_DEPTH ^ 2 + H1 ^ 2)
			local mid = at(x, H1 / 2 + 1.0, hw + STAND_DEPTH / 2)
			part(
				stand,
				"Handrail",
				Vector3.new(0.2, 0.2, len * S),
				mid * CFrame.Angles(math.atan2(H1, STAND_DEPTH), 0, 0),
				C.metal,
				Enum.Material.Metal
			)
		end
	end
	tierBlock(so - STAND_HALF, so - PASSAGE_HALF - 2)
	tierBlock(so + PASSAGE_HALF + 2, so + STAND_HALF)
	stairs(so - PASSAGE_HALF - 2, so - PASSAGE_HALF)
	stairs(so + PASSAGE_HALF, so + PASSAGE_HALF + 2)
	stairs(so - STAND_HALF - 2, so - STAND_HALF)
	stairs(so + STAND_HALF, so + STAND_HALF + 2)
	-- the passage to the pitch door
	box(
		stand,
		"Passage",
		so - PASSAGE_HALF,
		so + PASSAGE_HALF,
		0,
		0.1,
		hw,
		hw + STAND_DEPTH,
		C.paving,
		Enum.Material.Concrete
	)
	-- paved forecourt in front of the wings
	box(m, "Forecourt", -hl - 4, hl + 4, 0, 0.12, hw, hw + STAND_DEPTH + 2.5, C.paving, Enum.Material.Concrete).CanCollide =
		true

	-- ── the five sail roofs ──
	local sails = folder(m, "Sails")
	local sailW = SAIL_HALF * 2 / SAIL_COUNT
	local fBack, fFront = hw - 4.5, hw + STAND_DEPTH + 0.5
	local yBack, yFront = H2 + 0.3, H2 + 0.8
	local rise, segs = 0.9, 8
	local R = (sailW ^ 2 / 4 + rise ^ 2) / (2 * rise)
	local T = math.asin(sailW / 2 / R)
	local depth = fFront - fBack
	local tilt = math.atan2(yFront - yBack, depth)
	local bulbs = {
		Color3.fromRGB(255, 40, 40),
		Color3.fromRGB(40, 220, 80),
		Color3.fromRGB(255, 200, 40),
		Color3.fromRGB(60, 140, 255),
	}
	local bulbIndex = 0
	for s = 0, SAIL_COUNT - 1 do
		local xc = so - SAIL_HALF + (s + 0.5) * sailW
		local base = at(xc, (yBack + yFront) / 2, (fBack + fFront) / 2) * CFrame.Angles(-tilt, 0, 0)
		local slen = math.sqrt(depth ^ 2 + (yFront - yBack) ^ 2)
		for i = 0, segs - 1 do
			local t0 = -T + 2 * T * i / segs
			local t1 = -T + 2 * T * (i + 1) / segs
			local x0, y0 = R * math.sin(t0), rise - R + R * math.cos(t0)
			local x1, y1 = R * math.sin(t1), rise - R + R * math.cos(t1)
			local segLen = math.sqrt((x1 - x0) ^ 2 + (y1 - y0) ^ 2)
			local tm = (t0 + t1) / 2
			local seg = part(
				sails,
				"Sail",
				Vector3.new(segLen * S + 0.05, 0.12 * S, slen * S),
				base * CFrame.new((x0 + x1) / 2 * S, (y0 + y1) / 2 * S, 0) * CFrame.Angles(0, 0, -tm),
				C.sail,
				Enum.Material.SmoothPlastic
			)
			seg.Transparency = 0.12
			seg.CastShadow = true
		end
		-- snow on the crest
		part(
			sails,
			"SailSnow",
			Vector3.new(sailW * 0.45 * S, 0.3, slen * S * 0.95),
			base * CFrame.new(0, rise * S + 0.25, 0),
			C.snow,
			Enum.Material.Snow
		).CanCollide =
			false
		-- christmas lights along the front edge of every sail
		for i = 0, 6 do
			local t = -T + 2 * T * i / 6
			local bx, by = R * math.sin(t), rise - R + R * math.cos(t)
			bulbIndex += 1
			local bulb = part(
				sails,
				"Bulb",
				Vector3.new(0.7, 0.7, 0.7),
				base * CFrame.new(bx * S, by * S - 0.5, slen / 2 * S),
				bulbs[bulbIndex % #bulbs + 1],
				Enum.Material.Neon
			)
			bulb.Shape = Enum.PartType.Ball
			bulb.CanCollide = false
			if i == 3 then
				local light = Instance.new("PointLight")
				light.Color = bulb.Color
				light.Range = 10
				light.Brightness = 1.2
				light.Parent = bulb
			end
		end
	end
	-- white ribs between the sails: from the roof edge out to the sail tips
	for s = 0, SAIL_COUNT do
		local x = so - SAIL_HALF + s * sailW
		local p0 = at(x, H2, fGlass).Position
		local p1 = at(x, yFront, fFront).Position
		local mid = (p0 + p1) / 2
		local rib = part(
			sails,
			"Rib",
			Vector3.new(0.35 * S, 0.35 * S, (p1 - p0).Magnitude),
			CFrame.lookAt(mid, p1),
			C.sail,
			Enum.Material.Metal
		)
		rib.CanCollide = false
		part(
			sails,
			"Post",
			Vector3.new(0.3 * S, (yBack - H2 + 0.3) * S, 0.3 * S),
			at(x, (H2 + yBack) / 2, fBack + 0.5),
			C.sail,
			Enum.Material.Metal
		)
	end

	-- ── club banner on the balcony railing ──
	local banner = part(
		m,
		"ClubBanner",
		Vector3.new(9 * S, 1.1 * S, 0.3),
		at(so - PASSAGE_HALF - 2 - 5, H1 + 0.25 + 0.55, hw + 0.25), -- on the railing, left of the centre stairs
		Color3.fromRGB(180, 30, 35),
		Enum.Material.Fabric
	)
	Geo.label(banner, Enum.NormalId.Back, opts.bannerText or "SVC '08", Color3.new(1, 1, 1))
	if opts.logoImage then
		local logo = part(
			m,
			"LogoBoard",
			Vector3.new(1.6 * S, 1.6 * S, 0.2),
			at(0, H2 - 1.4, fGlass + 0.25),
			Color3.new(1, 1, 1),
			Enum.Material.SmoothPlastic
		)
		logo.Transparency = 1
		Geo.decal(logo, Enum.NormalId.Back, opts.logoImage)
	end

	-- ── surroundings measured on the aerial photo ──
	local extras = folder(parent, "ClubExtras")
	local function worldAt(wx: number, wy: number, y: number): CFrame
		local x, f = toLocal(wx, wy)
		return at(x, y, f)
	end
	-- playground: rubber tiles, slide tower, swing
	local pg = model(extras, "Playground")
	local pgCF = worldAt(PLAYGROUND[1], PLAYGROUND[2], 0)
	part(
		pg,
		"Rubber",
		Vector3.new(11 * S, 0.3, 11 * S),
		pgCF * CFrame.new(0, 0.15, 0),
		Color3.fromRGB(70, 140, 100),
		Enum.Material.Rubber
	)
	part(
		pg,
		"TowerDeck",
		Vector3.new(2 * S, 0.3 * S, 2 * S),
		pgCF * CFrame.new(-2 * S, 1.5 * S, 0),
		Color3.fromRGB(230, 60, 50),
		Enum.Material.Plastic
	)
	for _, dx in { -1, 1 } do
		for _, dz in { -1, 1 } do
			part(
				pg,
				"TowerPost",
				Vector3.new(0.25 * S, 2.8 * S, 0.25 * S),
				pgCF * CFrame.new((-2 + dx * 0.9) * S, 1.4 * S, dz * 0.9 * S),
				Color3.fromRGB(60, 120, 220),
				Enum.Material.Plastic
			)
		end
	end
	wedge(
		pg,
		"TowerRoof",
		Vector3.new(2.4 * S, 0.8 * S, 1.2 * S),
		pgCF * CFrame.new(-2 * S, 3.2 * S, -0.6 * S),
		Color3.fromRGB(255, 200, 40),
		Enum.Material.Plastic
	)
	wedge(
		pg,
		"TowerRoof",
		Vector3.new(2.4 * S, 0.8 * S, 1.2 * S),
		pgCF * CFrame.new(-2 * S, 3.2 * S, 0.6 * S) * CFrame.Angles(0, math.pi, 0),
		Color3.fromRGB(255, 200, 40),
		Enum.Material.Plastic
	)
	local slide = wedge(
		pg,
		"Slide",
		Vector3.new(0.9 * S, 1.5 * S, 3 * S),
		pgCF * CFrame.new(-2 * S, 0.75 * S + 0.3, 2.5 * S) * CFrame.Angles(0, math.pi, 0),
		Color3.fromRGB(255, 200, 40),
		Enum.Material.Plastic
	)
	slide:SetAttribute("Fun", true)
	for _, dz in { -1.2, 1.2 } do
		part(
			pg,
			"SwingPost",
			Vector3.new(0.2 * S, 2.4 * S, 0.2 * S),
			pgCF * CFrame.new(3 * S, 1.2 * S, dz * S),
			Color3.fromRGB(60, 120, 220),
			Enum.Material.Metal
		)
	end
	part(
		pg,
		"SwingBar",
		Vector3.new(0.2 * S, 0.2 * S, 2.6 * S),
		pgCF * CFrame.new(3 * S, 2.4 * S, 0),
		Color3.fromRGB(60, 120, 220),
		Enum.Material.Metal
	)
	part(
		pg,
		"Swing",
		Vector3.new(0.5 * S, 0.1 * S, 0.8 * S),
		pgCF * CFrame.new(3 * S, 0.5 * S, 0),
		Color3.fromRGB(230, 60, 50),
		Enum.Material.Plastic
	)
	-- paved circle
	local ringCF = worldAt(PAVED_CIRCLE[1], PAVED_CIRCLE[2], 0)
	for i = 0, 23 do
		local a0 = i / 24 * math.pi * 2
		part(
			extras,
			"PavedRing",
			Vector3.new(0.6 * S, 0.2, 0.9 * S),
			ringCF * CFrame.Angles(0, a0, 0) * CFrame.new(3 * S, 0.1, 0),
			Color3.fromRGB(80, 78, 74),
			Enum.Material.Concrete
		)
	end
	-- octagonal picnic tables
	for _, p in PICNIC do
		local cf = worldAt(p[1], p[2], 0)
		local top = part(
			extras,
			"PicnicTable",
			Vector3.new(0.12 * S, 1.8 * S, 1.8 * S),
			cf * CFrame.new(0, 0.75 * S, 0) * CFrame.Angles(0, 0, math.rad(90)),
			Color3.fromRGB(120, 90, 60),
			Enum.Material.Wood
		)
		top.Shape = Enum.PartType.Cylinder
		local bench = part(
			extras,
			"PicnicBench",
			Vector3.new(0.1 * S, 3.2 * S, 3.2 * S),
			cf * CFrame.new(0, 0.45 * S, 0) * CFrame.Angles(0, 0, math.rad(90)),
			Color3.fromRGB(120, 90, 60),
			Enum.Material.Wood
		)
		bench.Shape = Enum.PartType.Cylinder
		part(
			extras,
			"PicnicLeg",
			Vector3.new(0.3 * S, 0.75 * S, 0.3 * S),
			cf * CFrame.new(0, 0.375 * S, 0),
			Color3.fromRGB(80, 60, 40),
			Enum.Material.Wood
		)
	end
	-- bike rack
	local rackCF = worldAt(BIKE_RACK[1], BIKE_RACK[2], 0)
	for i = -4, 4 do
		part(
			extras,
			"BikeHoop",
			Vector3.new(0.08 * S, 0.8 * S, 0.7 * S),
			rackCF * CFrame.new(i * 0.8 * S, 0.4 * S, 0),
			C.metal,
			Enum.Material.Metal
		)
	end

	-- flags at the far wing end (as in the club photo)
	local flags = folder(extras, "Flags")
	local flagSets: { { Color3 } } = {
		{ Color3.fromRGB(174, 28, 40), Color3.fromRGB(255, 255, 255), Color3.fromRGB(33, 70, 139) }, -- NL
		{ C.clubRed, Color3.fromRGB(255, 255, 255), C.clubOrange }, -- club colours
		{ Color3.fromRGB(255, 255, 255), Color3.fromRGB(255, 255, 255), Color3.fromRGB(255, 255, 255) },
	}
	for i, colors in flagSets do
		local x, f = hl + 1.5 + (i - 1) * 2, hw + 2
		part(
			flags,
			"FlagPole",
			Vector3.new(0.15 * S, 8 * S, 0.15 * S),
			at(x, 4, f),
			Color3.new(1, 1, 1),
			Enum.Material.Metal
		)
		for k, col in colors do
			part(
				flags,
				"Flag",
				Vector3.new(0.05, 0.4 * S, 1.8 * S),
				at(x, 7.6 - (k - 1) * 0.4, f + 0.95),
				col,
				Enum.Material.Fabric
			).CanCollide =
				false
		end
	end

	-- blockers so trees/props keep clear; spawn + tree positions
	local blockers: { Geo.Box } = {
		{ cx = b.cx, cy = b.cy, L = b.L + 12, W = b.W + 2 * (STAND_DEPTH + 4), a = b.a },
	}
	local backX, backF = 0, -hw - 10
	local treeCF = at(backX, 0, backF)
	local tw = treeCF.Position
	-- spawn on the walkway in front of the stand passage, facing the pitch
	local spawnX = so
	local spawnCF = at(spawnX, 0.3, hw + STAND_DEPTH + 2) * CFrame.Angles(0, math.pi, 0)
	return {
		box = b,
		frame = frame,
		blockers = blockers,
		spawnCFrame = spawnCF,
		treeSpot = { tw.X / S, -tw.Z / S },
	}
end

return Clubhouse
