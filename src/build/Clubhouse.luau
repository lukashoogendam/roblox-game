--!strict
-- The SVC '08 clubhouse, modelled after the club's photos, Street View of the car-park side and
-- 3D BAG (LoD2.2) heights:
--   ground floor in dark red-brown brick (0 - 3.2 m) with a glass-block strip under a dark concrete
--   band; on the car-park side an upper storey of two buff-brick end blocks with rust-red board
--   cladding between them, overhanging a recessed main entrance with red doors; on the pitch side
--   a glass canteen between buff-brick piers, glass wing pavilions behind wooden terraces, a
--   4-block stand with two stairways and five curved white "sail" roofs cantilevered over it.
--   Feature positions around it come from the PDOK aerial photo (world metres).

local Geo = require(script.Parent.Geo)
local Interior = require(script.Parent.Interior)
local PropModels = require(script.Parent.PropModels)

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
local PASSAGE_HALF = 1.4 -- central pitch-level door between the two middle tier blocks
local STAIR_X = 9 -- the two stairways sit ~9 m either side of the stand centre (club photo)
local STAIR_HALF = 0.9
local SAIL_COUNT = 5
local SAIL_HALF = 16

-- car-park (back) facade, from Street View
local CLAD_HALF = 12 -- rust-red cladding between the two buff end blocks
local CLAD_OVERHANG = 0.8
local RECESS_HALF = 7.5 -- recessed entrance porch under the cladding
local RECESS_DEPTH = 2
local STRIP_DEPTH = 3.3 -- paved strip (bike racks) between facade and hedge
local HEDGE_WIDTH = 1.2
local PATH_HALF = 1.25
local PAVE_Y = 0.16 -- paving top, just above the car-park slab and the snow

-- facade palette (approximate RGB from the photos)
local BRICK = Color3.fromRGB(105, 52, 42) -- dark red-brown ground floor
local BUFF = Color3.fromRGB(185, 150, 110) -- buff brick of the upper end blocks
local BUFF_PIER = Color3.fromRGB(175, 125, 85) -- canteen piers / pavilion end walls
local BAND = Color3.fromRGB(60, 60, 62) -- concrete lintel band
local GLASS_BLOCK = Color3.fromRGB(148, 162, 172)
local FASCIA = Color3.fromRGB(45, 45, 48)
local FRAME_RED = Color3.fromRGB(125, 46, 34) -- window frames
local CLADDING = Color3.fromRGB(150, 65, 40)
local DOOR_RED = Color3.fromRGB(180, 50, 30)
local DARK_GLASS = Color3.fromRGB(30, 34, 38)
local DECK = Color3.fromRGB(150, 120, 90)
local RATTAN = Color3.fromRGB(150, 110, 70)
local STEEL = Color3.fromRGB(200, 202, 205)
local SEAT = Color3.fromRGB(150, 148, 145)
local STAIR = Color3.fromRGB(190, 188, 182)
local TILE = Color3.fromRGB(80, 80, 82)
local HEDGE = Color3.fromRGB(104, 84, 48) -- beech hedge keeps its brown leaves in winter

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
	-- a part between two points (metres), e.g. sloping handrails
	local function bar(p: Instance, name: string, a: Vector3, c: Vector3, thick: number, color: Color3): Part
		local p0, p1 = at(a.X, a.Y, a.Z).Position, at(c.X, c.Y, c.Z).Position
		return part(
			p,
			name,
			Vector3.new(thick * S, thick * S, (p1 - p0).Magnitude),
			CFrame.lookAt((p0 + p1) / 2, p1),
			color,
			Enum.Material.Metal
		)
	end
	local function toLocal(wx: number, wy: number): (number, number)
		local u, v = Geo.toBoxLocal(b, wx, wy)
		return flip * u, -flip * v
	end

	local m = model(parent, "Clubhouse")
	m:SetAttribute("Source", "3D BAG 0629100000020429 + svc08.nl photos + Street View")

	-- ── ground floor: dark brick, recessed entrance porch on the car-park side ──
	-- (the hollow brick shell, corridor, changing rooms and canteen are built by Interior.luau, below)
	box(m, "PorchFloor", -RECESS_HALF, RECESS_HALF, 0, PAVE_Y, -hw, -hw + RECESS_DEPTH, TILE, Enum.Material.Concrete)

	-- glass-block strip under the concrete lintel band, with a few small dark windows in it
	local facade = folder(m, "Facade")
	local function glassBlocks(x0: number, x1: number, fFace: number, dir: number)
		local n = math.max(1, math.floor((x1 - x0) / 4.4))
		local w = (x1 - x0) / n
		for i = 0, n - 1 do
			local a, c = x0 + i * w + 0.35, x0 + (i + 1) * w - 0.35
			box(facade, "GlassBlocks", a, c, 2.3, 2.8, fFace, fFace + dir * 0.06, GLASS_BLOCK, Enum.Material.Glass)
			local wx = (a + c) / 2 + (if i % 2 == 0 then -0.6 else 0.6)
			box(
				facade,
				"SmallWindow",
				wx - 0.55,
				wx + 0.55,
				2.36,
				2.74,
				fFace,
				fFace + dir * 0.09,
				FASCIA,
				Enum.Material.Metal
			)
			box(
				facade,
				"SmallPane",
				wx - 0.45,
				wx + 0.45,
				2.42,
				2.68,
				fFace,
				fFace + dir * 0.11,
				DARK_GLASS,
				Enum.Material.Glass
			)
		end
	end
	local function band(x0: number, x1: number, fFace: number, dir: number)
		box(facade, "LintelBand", x0, x1, 2.8, H1, fFace, fFace + dir * 0.1, BAND, Enum.Material.Concrete)
	end
	-- back (car park)
	for _, side in { -1, 1 } do
		local xa, xb = side * (CLAD_HALF + 0.5), side * (hl - 0.4)
		glassBlocks(math.min(xa, xb), math.max(xa, xb), -hw, -1)
		local ba, bb = side * RECESS_HALF, side * hl
		band(math.min(ba, bb), math.max(ba, bb), -hw, -1)
	end
	-- front (pitch side) of both wings, beside the stand
	glassBlocks(-hl + 0.5, so - STAND_HALF - 0.8, hw, 1)
	glassBlocks(so + STAND_HALF + 0.8, hl - 0.5, hw, 1)
	band(-hl, so - STAND_HALF - 0.4, hw, 1)
	band(so + STAND_HALF + 0.4, hl, hw, 1)
	-- short ends
	for _, side in { -1, 1 } do
		local xf = side * hl
		box(facade, "LintelBand", xf, xf + side * 0.1, 2.8, H1, -hw - 0.1, hw + 0.1, BAND, Enum.Material.Concrete)
		box(facade, "GlassBlocks", xf, xf + side * 0.06, 2.3, 2.8, -hw + 2, hw - 2, GLASS_BLOCK, Enum.Material.Glass)
	end
	-- dark roof-edge fascia on the single-storey ends behind the wing terraces
	for _, side in { -1, 1 } do
		local xa, xb = side * UPPER_HALF, side * (hl + 0.1)
		box(
			facade,
			"Fascia",
			math.min(xa, xb),
			math.max(xa, xb),
			H1,
			H1 + 0.4,
			-hw - 0.12,
			-hw + 0.3,
			FASCIA,
			Enum.Material.Metal
		)
	end

	-- doors + lamps: red doors at both ends of the cladding, main entrance at the back of the porch
	local doors = folder(m, "Doors")
	local function door(
		x: number,
		width: number,
		fFace: number,
		dir: number,
		color: Color3,
		name: string,
		open: boolean?
	)
		if open then
			-- frame around the opening, both leaves swung open into the building
			local top = 2.55
			for _, jx in { x - width / 2 - 0.1, x + width / 2 } do
				box(
					doors,
					name .. "Frame",
					jx,
					jx + 0.1,
					0,
					top + 0.1,
					math.min(fFace, fFace + dir * 0.08),
					math.max(fFace, fFace + dir * 0.08),
					FASCIA,
					Enum.Material.Metal
				)
			end
			box(
				doors,
				name .. "Frame",
				x - width / 2 - 0.1,
				x + width / 2 + 0.1,
				top,
				top + 0.1,
				math.min(fFace, fFace + dir * 0.08),
				math.max(fFace, fFace + dir * 0.08),
				FASCIA,
				Enum.Material.Metal
			)
			local fa, fb = fFace - dir * 0.32, fFace - dir * (0.32 + width / 2 - 0.02)
			for _, lx in { x - width / 2, x + width / 2 - 0.06 } do
				box(
					doors,
					name,
					lx,
					lx + 0.06,
					0.13,
					top - 0.02,
					math.min(fa, fb),
					math.max(fa, fb),
					color,
					Enum.Material.SmoothPlastic
				)
			end
			return
		end
		box(
			doors,
			name .. "Frame",
			x - width / 2 - 0.1,
			x + width / 2 + 0.1,
			0,
			2.45,
			fFace,
			fFace + dir * 0.08,
			FASCIA,
			Enum.Material.Metal
		)
		box(
			doors,
			name,
			x - width / 2,
			x + width / 2,
			0,
			2.35,
			fFace,
			fFace + dir * 0.12,
			color,
			Enum.Material.SmoothPlastic
		)
		if width > 1.2 then
			box(
				doors,
				name .. "Split",
				x - 0.03,
				x + 0.03,
				0,
				2.35,
				fFace,
				fFace + dir * 0.14,
				FASCIA,
				Enum.Material.Metal
			)
		end
		for _, dx in { -0.35, 0.35 } do
			box(
				doors,
				"Handle",
				x + dx - 0.02,
				x + dx + 0.02,
				1.0,
				1.3,
				fFace,
				fFace + dir * 0.2,
				STEEL,
				Enum.Material.Metal
			)
		end
	end
	local function wallLamp(x: number, y: number, fFace: number, dir: number)
		local globe = part(
			doors,
			"WallLamp",
			Vector3.new(0.3 * S, 0.3 * S, 0.3 * S),
			at(x, y, fFace + dir * 0.2),
			Color3.fromRGB(255, 250, 235),
			Enum.Material.Neon
		)
		globe.Shape = Enum.PartType.Ball
	end
	local fPorch = -hw + RECESS_DEPTH
	door(0, 1.8, fPorch, -1, DOOR_RED, "MainEntrance", true)
	for _, dx in { -2.6, 2.6 } do -- dark glass panels beside the main doors
		box(
			doors,
			"EntranceGlass",
			dx - 1.2,
			dx + 1.2,
			0.1,
			2.5,
			fPorch,
			fPorch - 0.06,
			DARK_GLASS,
			Enum.Material.Glass
		)
	end
	wallLamp(-1.4, 2.5, fPorch, -1)
	wallLamp(1.4, 2.5, fPorch, -1)
	for _, side in { -1, 1 } do
		local x = side * (RECESS_HALF + 2)
		door(x, 1.8, -hw, -1, DOOR_RED, "SideEntrance")
		wallLamp(x + side * 1.4, 2.5, -hw, -1)
	end
	-- pitch-level door under the balcony, between the two middle tier blocks
	door(so, 2.0, hw, 1, Color3.fromRGB(110, 45, 35), "PitchDoor", true)

	-- ── upper storey (car-park side): buff end blocks + rust-red cladding ──
	local upper = folder(m, "Upper")
	local fBackFront = hw - TERRACE_DEPTH -- front face of the upper back block
	local fGlass = hw - BALCONY_DEPTH -- canteen glass line
	-- the buff end blocks stay solid; the middle of the back block is the canteen's bar area (Interior.luau)
	for _, side in { -1, 1 } do
		local xa, xb = side * (CENTRE_HALF - 0.3), side * UPPER_HALF
		box(upper, "BackBlock", math.min(xa, xb), math.max(xa, xb), H1, H2, -hw, fBackFront, BUFF, Enum.Material.Brick)
	end
	local fClad = -hw - CLAD_OVERHANG
	local clad = box(
		upper,
		"Cladding",
		-CLAD_HALF,
		CLAD_HALF,
		H1 - 0.15,
		H2 - 0.4,
		fClad,
		-hw,
		CLADDING,
		Enum.Material.WoodPlanks
	)
	clad.Name = "Cladding"
	-- horizontal board joints
	for k = 1, 9 do
		local y = H1 - 0.15 + k * (H2 - 0.4 - H1 + 0.15) / 10
		box(
			upper,
			"BoardJoint",
			-CLAD_HALF,
			CLAD_HALF,
			y - 0.025,
			y + 0.025,
			fClad - 0.02,
			fClad + 0.05,
			Color3.fromRGB(110, 46, 30),
			Enum.Material.Wood
		)
	end
	-- small high windows in the cladding
	for _, x in { -5, 4.5 } do
		box(
			upper,
			"CladWindowFrame",
			x - 1.1,
			x + 1.1,
			5.55,
			6.15,
			fClad - 0.06,
			fClad + 0.02,
			FASCIA,
			Enum.Material.Metal
		)
		box(
			upper,
			"CladWindow",
			x - 1.0,
			x + 1.0,
			5.6,
			6.1,
			fClad - 0.08,
			fClad + 0.02,
			DARK_GLASS,
			Enum.Material.Glass
		)
	end
	-- square red-framed windows in the buff end blocks, two per block
	local function squareWindow(x: number, yc: number, fFace: number, dir: number)
		box(
			upper,
			"WindowFrame",
			x - 0.75,
			x + 0.75,
			yc - 0.75,
			yc + 0.75,
			fFace,
			fFace + dir * 0.08,
			FRAME_RED,
			Enum.Material.Wood
		)
		box(
			upper,
			"WindowPane",
			x - 0.6,
			x + 0.6,
			yc - 0.6,
			yc + 0.6,
			fFace,
			fFace + dir * 0.1,
			DARK_GLASS,
			Enum.Material.Glass
		).Reflectance =
			0.15
		box(
			upper,
			"WindowSill",
			x - 0.85,
			x + 0.85,
			yc - 0.85,
			yc - 0.75,
			fFace,
			fFace + dir * 0.25,
			C.concrete,
			Enum.Material.Concrete
		)
	end
	for _, side in { -1, 1 } do
		squareWindow(side * 15.5, 5.2, -hw, -1)
		squareWindow(side * 18.5, 5.2, -hw, -1)
		-- buff end walls get one window too
		local xe = side * UPPER_HALF
		box(upper, "WindowFrame", xe, xe + side * 0.08, 4.45, 5.95, -hw + 2.2, -hw + 3.7, FRAME_RED, Enum.Material.Wood)
		box(upper, "WindowPane", xe, xe + side * 0.1, 4.6, 5.8, -hw + 2.35, -hw + 3.55, DARK_GLASS, Enum.Material.Glass)
	end
	-- dark roof fascia around the upper block (follows the cladding overhang)
	for _, side in { -1, 1 } do
		local xa, xb = side * CLAD_HALF, side * (UPPER_HALF + 0.1)
		box(
			upper,
			"Fascia",
			math.min(xa, xb),
			math.max(xa, xb),
			H2 - 0.4,
			H2 + 0.05,
			-hw - 0.1,
			-hw,
			FASCIA,
			Enum.Material.Metal
		)
		local xe = side * UPPER_HALF
		box(
			upper,
			"Fascia",
			xe,
			xe + side * 0.1,
			H2 - 0.4,
			H2 + 0.05,
			-hw - 0.1,
			fBackFront + 0.1,
			FASCIA,
			Enum.Material.Metal
		)
	end
	box(
		upper,
		"Fascia",
		-CLAD_HALF - 0.05,
		CLAD_HALF + 0.05,
		H2 - 0.4,
		H2 + 0.05,
		fClad - 0.1,
		-hw,
		FASCIA,
		Enum.Material.Metal
	)
	if opts.logoImage then
		local shield = part(
			upper,
			"CladdingLogo",
			Vector3.new(1.4 * S, 1.4 * S, 0.2),
			at(CLAD_HALF - 2.5, 5.4, fClad - 0.15),
			Color3.new(1, 1, 1),
			Enum.Material.SmoothPlastic
		)
		shield.Transparency = 1
		Geo.decal(shield, Enum.NormalId.Front, opts.logoImage)
	end

	-- ── upper storey (pitch side): canteen glass between buff piers, glass wing pavilions ──
	-- glass curtain wall with red-brown mullions and a transom; optionally an open sliding door
	-- (1.6 m wide, up to the transom) centred at doorX, its glass leaf slid aside behind the pane
	local function curtain(x0: number, x1: number, y0: number, y1: number, f: number, doorX: number?)
		local function pane(a: number, c: number, ya: number)
			local g = box(upper, "CurtainGlass", a, c, ya, y1, f - 0.05, f + 0.05, C.glass, Enum.Material.Glass)
			g.Transparency = 0.35
			g.Reflectance = 0.2
		end
		local da, db = math.huge, -math.huge
		if doorX then
			da, db = doorX - 0.8, doorX + 0.8
			pane(x0, da, y0)
			pane(db, x1, y0)
			pane(da, db, y0 + 2.3)
			for _, jx in { da - 0.06, db } do
				box(upper, "DoorJamb", jx, jx + 0.06, y0, y0 + 2.3, f - 0.06, f + 0.12, FASCIA, Enum.Material.Metal)
			end
			local leaf = box(
				upper,
				"SlidingDoor",
				da - 1.6,
				da,
				y0 - 0.02,
				y0 + 2.28,
				f - 0.2,
				f - 0.12,
				C.glass,
				Enum.Material.Glass
			)
			leaf.Transparency = 0.45
			box(
				upper,
				"SlidingDoorFrame",
				da - 1.6,
				da,
				y0 - 0.02,
				y0 + 0.08,
				f - 0.21,
				f - 0.11,
				FASCIA,
				Enum.Material.Metal
			)
			box(
				upper,
				"SlidingDoorHandle",
				da - 1.5,
				da - 1.46,
				y0 + 0.9,
				y0 + 1.3,
				f - 0.26,
				f - 0.21,
				STEEL,
				Enum.Material.Metal
			)
		else
			pane(x0, x1, y0)
		end
		local n = math.max(1, math.floor((x1 - x0) / 1.6))
		for k = 1, n - 1 do
			local mx = x0 + k * (x1 - x0) / n
			if mx < da - 0.1 or mx > db + 0.1 then
				box(upper, "Mullion", mx - 0.06, mx + 0.06, y0, y1, f, f + 0.12, FRAME_RED, Enum.Material.Wood)
			end
		end
		box(upper, "Transom", x0, x1, y0 + 2.3, y0 + 2.42, f, f + 0.12, FRAME_RED, Enum.Material.Wood)
		if doorX then
			box(upper, "FrameBottom", x0, da, y0, y0 + 0.12, f, f + 0.14, FRAME_RED, Enum.Material.Wood)
			box(upper, "FrameBottom", db, x1, y0, y0 + 0.12, f, f + 0.14, FRAME_RED, Enum.Material.Wood)
		else
			box(upper, "FrameBottom", x0, x1, y0, y0 + 0.12, f, f + 0.14, FRAME_RED, Enum.Material.Wood)
		end
	end
	local piers = { -CENTRE_HALF, -6.5, 0, 6.5, CENTRE_HALF }
	for i, x in piers do
		box(upper, "Pier", x - 0.6, x + 0.6, H1, H2, fGlass - 0.6, fGlass + 0.15, BUFF_PIER, Enum.Material.Brick)
		if i < #piers then
			-- sliding doors from the balcony in the 2nd and 4th bay (near the two stand stairways)
			local x0, x1 = x + 0.6, piers[i + 1] - 0.6
			curtain(x0, x1, H1 + 0.25, H2 - 0.6, fGlass, if i == 2 or i == 4 then (x0 + x1) / 2 else nil)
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
		FASCIA,
		Enum.Material.Metal
	)
	-- wing pavilions behind the terraces: glass fronts, buff end piers, dark fascia
	for _, side in { -1, 1 } do
		local x0, x1 = side * CENTRE_HALF, side * UPPER_HALF
		local lo, hi = math.min(x0, x1), math.max(x0, x1)
		curtain(lo + 0.3, hi - 0.3, H1 + 0.25, H2 - 0.5, fBackFront + 0.05)
		box(upper, "EndPier", x1 - side * 1.2, x1, H1, H2, fBackFront, fBackFront + 0.2, BUFF_PIER, Enum.Material.Brick)
		box(upper, "Fascia", lo, hi, H2 - 0.5, H2 + 0.05, fBackFront, fBackFront + 0.25, FASCIA, Enum.Material.Metal)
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
			BUFF_PIER,
			Enum.Material.Brick
		)
	end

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
	-- single-storey roofs at the back ends
	for _, side in { -1, 1 } do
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

	-- ── terraces: wooden decking, glass balustrade, wicker furniture ──
	local terrace = folder(m, "Terraces")
	for _, side in { -1, 1 } do
		local xa, xb = side * CENTRE_HALF, side * hl
		box(
			terrace,
			"TerraceDeck",
			math.min(xa, xb),
			math.max(xa, xb),
			H1,
			H1 + 0.2,
			fBackFront,
			hw,
			DECK,
			Enum.Material.WoodPlanks
		)
	end
	box(terrace, "Balcony", -CENTRE_HALF, CENTRE_HALF, H1, H1 + 0.2, fGlass, hw, DECK, Enum.Material.WoodPlanks)
	-- grey concrete slab edge along the front (as in the club photo)
	box(
		terrace,
		"SlabEdge",
		-hl,
		hl,
		H1 - 0.3,
		H1 + 0.2,
		hw,
		hw + 0.1,
		Color3.fromRGB(150, 150, 148),
		Enum.Material.Concrete
	)

	-- railings: glass panels between steel posts with a stainless top rail
	local rails = folder(m, "Railings")
	local deckY = H1 + 0.2
	local function railing(x0: number, f0: number, x1: number, f1: number)
		local len = math.sqrt((x1 - x0) ^ 2 + (f1 - f0) ^ 2)
		local cf = at((x0 + x1) / 2, deckY + 0.55, (f0 + f1) / 2) * CFrame.Angles(0, -math.atan2(f1 - f0, x1 - x0), 0)
		local glass = part(
			rails,
			"RailGlass",
			Vector3.new(len * S, 0.95 * S, 0.2),
			cf * CFrame.new(0, -0.05 * S, 0),
			Color3.fromRGB(200, 220, 230),
			Enum.Material.Glass
		)
		glass.Transparency = 0.6
		part(
			rails,
			"RailTop",
			Vector3.new(len * S, 0.25, 0.5),
			cf * CFrame.new(0, 0.5 * S, 0),
			STEEL,
			Enum.Material.Metal
		)
		local n = math.max(1, math.floor(len / 2.5))
		for k = 0, n do
			part(
				rails,
				"RailPost",
				Vector3.new(0.3, 1.1 * S, 0.3),
				cf * CFrame.new((-len / 2 + k * len / n) * S, -0.05 * S, 0),
				STEEL,
				Enum.Material.Metal
			)
		end
	end
	-- front railing with openings where the two stairways arrive
	local s0, s1 = so - STAIR_X - STAIR_HALF, so - STAIR_X + STAIR_HALF
	local s2, s3 = so + STAIR_X - STAIR_HALF, so + STAIR_X + STAIR_HALF
	railing(-hl, hw, s0, hw)
	railing(s1, hw, s2, hw)
	railing(s3, hw, hl, hw)
	railing(-hl, fBackFront, -hl, hw)
	railing(hl, fBackFront, hl, hw)
	-- the NE wing terrace railing is also visible from the car park, on top of the single storey
	railing(-hl, -hw, -hl, fBackFront)
	railing(hl, -hw, hl, fBackFront)

	-- wicker chairs around round tables, plus steel bins
	local furniture = folder(m, "TerraceFurniture")
	local function chair(x: number, f: number, facing: number)
		local cf = at(x, deckY, f) * CFrame.Angles(0, facing, 0)
		part(
			furniture,
			"ChairSeat",
			Vector3.new(0.55 * S, 0.45 * S, 0.55 * S),
			cf * CFrame.new(0, 0.225 * S, 0),
			RATTAN,
			Enum.Material.Fabric
		)
		part(
			furniture,
			"ChairBack",
			Vector3.new(0.55 * S, 0.5 * S, 0.12 * S),
			cf * CFrame.new(0, 0.7 * S, 0.24 * S),
			RATTAN,
			Enum.Material.Fabric
		)
	end
	for _, side in { -1, 1 } do
		for k = 0, 2 do
			local x = side * (CENTRE_HALF + 2.5 + k * 3.5)
			for _, f in { hw - 2, hw - 5 } do
				local top = part(
					furniture,
					"Table",
					Vector3.new(0.08 * S, 0.9 * S, 0.9 * S),
					at(x, deckY + 0.74, f) * CFrame.Angles(0, 0, math.rad(90)),
					RATTAN,
					Enum.Material.Fabric
				)
				top.Shape = Enum.PartType.Cylinder
				box(
					furniture,
					"TableLeg",
					x - 0.08,
					x + 0.08,
					deckY,
					deckY + 0.7,
					f - 0.08,
					f + 0.08,
					FASCIA,
					Enum.Material.Metal
				)
				chair(x - 0.8, f, math.rad(-90))
				chair(x + 0.8, f, math.rad(90))
				chair(x, f + 0.8, 0)
			end
		end
		local bin = part(
			furniture,
			"Bin",
			Vector3.new(1.0 * S, 0.4 * S, 0.4 * S),
			at(side * (CENTRE_HALF + 0.6), deckY + 0.5, hw - 0.5) * CFrame.Angles(0, 0, math.rad(90)),
			Color3.fromRGB(70, 72, 75),
			Enum.Material.Metal
		)
		bin.Shape = Enum.PartType.Cylinder
	end

	-- ── stand (tribune): four tier blocks, two stairways, central pitch door ──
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
				"Seat",
				x0,
				x1,
				top,
				top + 0.12,
				f0 + tierDepth * 0.35,
				f0 + tierDepth,
				SEAT,
				Enum.Material.Concrete
			)
		end
	end
	-- dark brick side wall, ramped down towards the pitch, with a steel handrail on top
	local function sideWall(x: number)
		local t = 0.3
		local base = H1 / tiers
		box(stand, "SideWallBase", x - t / 2, x + t / 2, 0, base, hw, hw + STAND_DEPTH, BRICK, Enum.Material.Brick)
		wedge(
			stand,
			"SideWall",
			Vector3.new(t * S, H1 * S, STAND_DEPTH * S),
			at(x, base + H1 / 2, hw + STAND_DEPTH / 2) * CFrame.Angles(0, math.pi, 0),
			BRICK,
			Enum.Material.Brick
		)
		bar(
			stand,
			"Handrail",
			Vector3.new(x, H1 + base + 0.9, hw),
			Vector3.new(x, base + 0.9, hw + STAND_DEPTH),
			0.07,
			STEEL
		)
		for _, k in { 0.15, 0.85 } do
			local y = base + H1 * (1 - k)
			box(
				stand,
				"RailPost",
				x - 0.03,
				x + 0.03,
				y,
				y + 0.9,
				hw + k * STAND_DEPTH - 0.03,
				hw + k * STAND_DEPTH + 0.03,
				STEEL,
				Enum.Material.Metal
			)
		end
	end
	local function stairs(x0: number, x1: number)
		local steps = 11
		local d = STAND_DEPTH / steps
		for k = 1, steps do
			local top = H1 * k / steps
			local f0 = hw + STAND_DEPTH - k * d
			box(stand, "Step", x0, x1, 0, top, f0, f0 + d, STAIR, Enum.Material.Concrete)
		end
		for _, x in { x0 + 0.1, x1 - 0.1 } do
			bar(stand, "Handrail", Vector3.new(x, H1 + 0.9, hw), Vector3.new(x, 0.9, hw + STAND_DEPTH), 0.07, STEEL)
			for _, k in { 0.1, 0.5, 0.9 } do
				local y = H1 * (1 - k)
				box(
					stand,
					"RailPost",
					x - 0.03,
					x + 0.03,
					y,
					y + 0.9,
					hw + k * STAND_DEPTH - 0.03,
					hw + k * STAND_DEPTH + 0.03,
					STEEL,
					Enum.Material.Metal
				)
			end
		end
	end
	tierBlock(so - STAND_HALF, s0)
	tierBlock(s1, so - PASSAGE_HALF)
	tierBlock(so + PASSAGE_HALF, s2)
	tierBlock(s3, so + STAND_HALF)
	stairs(s0, s1)
	stairs(s2, s3)
	sideWall(so - STAND_HALF - 0.15)
	sideWall(so + STAND_HALF + 0.15)
	sideWall(so - PASSAGE_HALF + 0.15)
	sideWall(so + PASSAGE_HALF - 0.15)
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
	local function ribY(f: number): number
		return H2 + (yFront - H2) * (f - fGlass) / (fFront - fGlass)
	end
	for s = 0, SAIL_COUNT do
		local x = so - SAIL_HALF + s * sailW
		bar(sails, "Rib", Vector3.new(x, H2, fGlass), Vector3.new(x, yFront, fFront), 0.35, C.sail).CanCollide = false
		part(
			sails,
			"Post",
			Vector3.new(0.3 * S, (yBack - H2 + 0.3) * S, 0.3 * S),
			at(x, (H2 + yBack) / 2, fBack + 0.5),
			C.sail,
			Enum.Material.Metal
		)
		-- black loudspeakers and spotlights hung under the inner joints
		if s > 0 and s < SAIL_COUNT then
			local fs = hw + 1.5
			local ys = ribY(fs)
			box(
				sails,
				"SpeakerHanger",
				x - 0.04,
				x + 0.04,
				ys - 0.5,
				ys,
				fs - 0.04,
				fs + 0.04,
				FASCIA,
				Enum.Material.Metal
			)
			local speaker = part(
				sails,
				"Loudspeaker",
				Vector3.new(0.4 * S, 0.6 * S, 0.4 * S),
				at(x, ys - 0.8, fs) * CFrame.Angles(math.rad(-15), 0, 0),
				Color3.fromRGB(25, 25, 28),
				Enum.Material.SmoothPlastic
			)
			speaker.CanCollide = false
			for _, fl in { hw + 4, hw + 7 } do
				local yl = ribY(fl)
				local spot = part(
					sails,
					"Spotlight",
					Vector3.new(0.35 * S, 0.25 * S, 0.25 * S),
					at(x, yl - 0.35, fl) * CFrame.Angles(0, 0, math.rad(90)) * CFrame.Angles(0, 0, 0),
					Color3.fromRGB(60, 62, 66),
					Enum.Material.Metal
				)
				spot.Shape = Enum.PartType.Cylinder
				spot.CanCollide = false
				local lens = part(
					sails,
					"SpotLens",
					Vector3.new(0.03 * S, 0.22 * S, 0.22 * S),
					at(x, yl - 0.53, fl) * CFrame.Angles(0, 0, math.rad(90)),
					Color3.fromRGB(255, 244, 214),
					Enum.Material.Neon
				)
				lens.Shape = Enum.PartType.Cylinder
				lens.CanCollide = false
			end
		end
	end

	-- ── club banner on the balcony railing, above the pitch door ──
	local banner = part(
		m,
		"ClubBanner",
		Vector3.new(7 * S, 1.0 * S, 0.3),
		at(so, deckY + 0.5, hw + 0.25),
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

	-- ── car-park side: paved strip, bike racks, entrance path, bench, long hedge ──
	local back = folder(m, "BackYard")
	local fHedge = -hw - STRIP_DEPTH
	box(back, "PavedStrip", -hl - 1, hl + 1, 0, PAVE_Y, fHedge, -hw, TILE, Enum.Material.Concrete)
	box(
		back,
		"EntrancePath",
		-PATH_HALF,
		PATH_HALF,
		0,
		PAVE_Y,
		fHedge - HEDGE_WIDTH - 1.5,
		fHedge,
		TILE,
		Enum.Material.Concrete
	)
	for _, side in { -1, 1 } do
		local xa, xb = side * PATH_HALF, side * (hl + 2)
		local lo, hi = math.min(xa, xb), math.max(xa, xb)
		box(back, "Hedge", lo, hi, 0, 1.1, fHedge - HEDGE_WIDTH, fHedge, HEDGE, Enum.Material.LeafyGrass)
		box(
			back,
			"HedgeSnow",
			lo + 0.05,
			hi - 0.05,
			1.1,
			1.22,
			fHedge - HEDGE_WIDTH + 0.1,
			fHedge - 0.1,
			C.snow,
			Enum.Material.Snow
		).CanCollide =
			false
	end
	-- galvanised wheel-slot racks along the wall, inverted-U staples near the entrance
	local galv = Color3.fromRGB(180, 182, 185)
	for _, side in { -1, 1 } do
		local xa, xb = side * (CLAD_HALF + 4.5), side * (hl - 1)
		local lo, hi = math.min(xa, xb), math.max(xa, xb)
		box(back, "RackRail", lo, hi, PAVE_Y, PAVE_Y + 0.06, -hw - 1.0, -hw - 0.94, galv, Enum.Material.Metal)
		local n = math.floor((hi - lo) / 0.55)
		for k = 0, n do
			local x = lo + k * (hi - lo) / n
			box(back, "RackSlot", x - 0.015, x + 0.015, PAVE_Y, 0.5, -hw - 1.2, -hw - 0.5, galv, Enum.Material.Metal)
		end
		for k = 0, 4 do
			local x = side * (CLAD_HALF + 0.3 + k * 0.9)
			local fa, fb = -hw - 2.2, -hw - 1.4
			box(back, "StapleLeg", x - 0.025, x + 0.025, 0, 0.8, fa - 0.025, fa + 0.025, galv, Enum.Material.Metal)
			box(back, "StapleLeg", x - 0.025, x + 0.025, 0, 0.8, fb - 0.025, fb + 0.025, galv, Enum.Material.Metal)
			box(back, "StapleTop", x - 0.025, x + 0.025, 0.75, 0.8, fa - 0.025, fb + 0.025, galv, Enum.Material.Metal)
		end
	end
	-- wooden bench beside the entrance path (stored mesh, back towards +f; else blocky)
	local bx, bf = PATH_HALF + 1.4, fHedge + 0.7
	local benchMesh = PropModels.place(back, "Bench", at(bx, 0, bf), { height = 0.85 * S, collide = true })
	local benchParts = {}
	benchParts[#benchParts + 1] = box(
		back,
		"BenchSeat",
		bx - 0.9,
		bx + 0.9,
		0.42,
		0.47,
		bf - 0.22,
		bf + 0.22,
		Color3.fromRGB(110, 70, 45),
		Enum.Material.WoodPlanks
	)
	benchParts[#benchParts + 1] = box(
		back,
		"BenchBack",
		bx - 0.9,
		bx + 0.9,
		0.55,
		0.85,
		bf + 0.22,
		bf + 0.27,
		Color3.fromRGB(110, 70, 45),
		Enum.Material.WoodPlanks
	)
	for _, dx in { -0.75, 0.75 } do
		benchParts[#benchParts + 1] = box(
			back,
			"BenchLeg",
			bx + dx - 0.04,
			bx + dx + 0.04,
			0,
			0.85,
			bf - 0.2,
			bf + 0.27,
			FASCIA,
			Enum.Material.Metal
		)
	end
	if benchMesh then
		for _, p in benchParts do
			p:Destroy()
		end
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
		Vector3.new(11 * S, 0.45, 11 * S), -- top at 0.45: clear of the forecourt paving (0.36)
		pgCF * CFrame.new(0, 0.225, 0),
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
				Vector3.new(0.25 * S, 3.6 * S, 0.25 * S), -- tall enough to stand under the roof
				pgCF * CFrame.new((-2 + dx * 0.9) * S, 1.8 * S, dz * 0.9 * S),
				Color3.fromRGB(60, 120, 220),
				Enum.Material.Plastic
			)
		end
	end
	wedge(
		pg,
		"TowerRoof",
		Vector3.new(2.4 * S, 0.8 * S, 1.2 * S),
		pgCF * CFrame.new(-2 * S, 4 * S, -0.6 * S),
		Color3.fromRGB(255, 200, 40),
		Enum.Material.Plastic
	)
	wedge(
		pg,
		"TowerRoof",
		Vector3.new(2.4 * S, 0.8 * S, 1.2 * S),
		pgCF * CFrame.new(-2 * S, 4 * S, 0.6 * S) * CFrame.Angles(0, math.pi, 0),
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
	-- steps up to the deck on the side away from the slide (rise ~0.7 stud: walkable)
	local deckTop = 1.65 * S
	for k = 1, 6 do
		local h = deckTop * k / 7
		part(
			pg,
			"TowerStep",
			Vector3.new(0.3 * S, h, 1.2 * S),
			pgCF * CFrame.new((-3 - (6.5 - k) * 0.3) * S, h / 2, 0),
			Color3.fromRGB(60, 120, 220),
			Enum.Material.Plastic
		)
	end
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
	-- chains from the seat up to the bar
	for _, dz in { -0.35, 0.35 } do
		local chain = part(
			pg,
			"SwingChain",
			Vector3.new(0.04 * S, 1.75 * S, 0.04 * S),
			pgCF * CFrame.new(3 * S, 1.425 * S, dz * S),
			Color3.fromRGB(150, 150, 155),
			Enum.Material.Metal
		)
		chain.CanCollide = false
	end
	-- real play equipment meshes over the blocky tower and swing, which stay as invisible colliders (the slide
	-- keeps its Fun attribute and the steps stay climbable)
	local tower = PropModels.place(pg, "PlayTower", pgCF * CFrame.new(-2 * S, 0.45, 1.5 * S), { height = 4.4 * S })
	local swing = PropModels.place(
		pg,
		"Swing",
		pgCF * CFrame.new(3 * S, 0.45, 0) * CFrame.Angles(0, math.pi / 2, 0),
		{ height = 2.6 * S }
	)
	for _, p in pg:GetChildren() do
		if not p:IsA("BasePart") or p.Name == "Rubber" then
			continue
		end
		local isSwing = string.sub(p.Name, 1, 5) == "Swing"
		if (isSwing and swing) or (not isSwing and tower) then
			p.Transparency = 1
			p.CastShadow = false
		end
	end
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

	-- ── walkable interiors: corridor + changing rooms, foyer, staircase, canteen ──
	local inside = Interior.Build(m, {
		box = box,
		at = at,
		part = part,
		bar = bar,
		label = Geo.label,
		S = S,
		hl = hl,
		hw = hw,
		so = so,
		H1 = H1,
		H2 = H2,
		fGlass = fGlass,
		fBackFront = fBackFront,
		recessHalf = RECESS_HALF,
		recessDepth = RECESS_DEPTH,
		canteenHalf = CENTRE_HALF,
		upperHalf = UPPER_HALF,
		brick = BRICK,
		buff = BUFF,
		steel = STEEL,
		stair = STAIR,
	})
	m.PrimaryPart = inside:FindFirstChild("GroundFront", true) :: BasePart

	-- blockers so trees/props keep clear; spawn + tree positions
	local blockers: { Geo.Box } = {
		{ cx = b.cx, cy = b.cy, L = b.L + 12, W = b.W + 2 * (STAND_DEPTH + 4), a = b.a },
	}
	local backX, backF = -10, -hw - 10 -- beside the entrance path, not on it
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
