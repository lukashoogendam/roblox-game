--!strict
-- Walkable interiors of the SVC '08 clubhouse, built inside the facades from Clubhouse.luau:
--   ground floor: hollow brick shell, a tiled corridor along the building with six changing rooms and the
--   referee's room on the pitch side (benches, coat hooks, tiled showers), the open pitch door in the stand
--   passage, the main entrance foyer at the back and a staircase up to the canteen;
--   first floor: the canteen behind the balcony glass, after the club photos: dark floor, orange-brown
--   wooden slat ceiling with grey beams and black loudspeakers, white walls, a long bar with red menu
--   boards, grey bench seating against a low divider, light-wood chairs with chrome legs, brown blinds.
-- All coordinates are metres in the clubhouse frame: x along the building, y up, f towards the pitch.

local Interior = {}

export type BoxFn = (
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
) -> Part

export type Ctx = {
	box: BoxFn,
	at: (x: number, y: number, f: number) -> CFrame,
	part: (
		p: Instance,
		name: string,
		size: Vector3,
		cf: CFrame,
		color: Color3,
		mat: Enum.Material?
	) -> Part,
	bar: (p: Instance, name: string, a: Vector3, c: Vector3, thick: number, color: Color3) -> Part,
	label: (p: BasePart, face: Enum.NormalId, text: string, color: Color3, font: Enum.Font?, ppS: number?) -> TextLabel,
	S: number,
	hl: number,
	hw: number,
	so: number,
	H1: number,
	H2: number,
	fGlass: number,
	fBackFront: number,
	recessHalf: number,
	recessDepth: number,
	canteenHalf: number,
	upperHalf: number,
	brick: Color3,
	buff: Color3,
	steel: Color3,
	stair: Color3,
}

export type Hole = { a: number, b: number, top: number }
type Room = { name: string, a: number, b: number }

-- layout (metres)
local WALL = 0.3
local FLOOR = 0.12 -- ground floor tile top (= forecourt paving)
local CORR_BACK = -1.3 -- corridor: back face (veneer on the solid back rooms) ..
local CORR_FRONT = 1.2 -- .. to the changing-room wall
local ROOM_WALL = 0.15
local DOOR_TOP = 2.5 -- interior door height (7.1 studs above the floor)
local DOOR_W = 1.4
local FOYER_X0 = -3
local STAIR_X0 = 4.9 -- staircase runs +x from the foyer up to the canteen
local STAIR_F0, STAIR_F1 = -3.1, -1.35
local STAIR_STEPS = 17
local STAIR_TREAD = 0.28
local BOARD_X0 = 17 -- board room (Bestuurskamer / Wedstrijdsecretariaat): hollow back room from here to the end wall
local BOARD_DOOR_X = 21.5 -- its door (furnished and made openable by ModeHub.luau)
local BOARD_DOOR_HALF = 0.55
local BOARD_DOOR_TOP = 2.2

-- palette
local PLASTER = Color3.fromRGB(232, 229, 220)
local CORR_TILE = Color3.fromRGB(150, 146, 140)
local SHOWER_TILE = Color3.fromRGB(214, 226, 232)
local BENCH_WOOD = Color3.fromRGB(196, 156, 104)
local CHROME = Color3.fromRGB(205, 208, 212)
local DOOR_WOOD = Color3.fromRGB(150, 110, 75)
local CANTEEN_FLOOR = Color3.fromRGB(64, 56, 52)
local SLATS = Color3.fromRGB(196, 128, 72)
local BEAM = Color3.fromRGB(86, 89, 94)
local WHITE = Color3.fromRGB(238, 236, 230)
local UPHOLSTERY = Color3.fromRGB(112, 114, 118)
local TABLE_TOP = Color3.fromRGB(48, 44, 42)
local BIRCH = Color3.fromRGB(214, 180, 124)
local MENU_RED = Color3.fromRGB(196, 32, 28)
local BLIND = Color3.fromRGB(120, 70, 40)
local WARM = Color3.fromRGB(255, 214, 170)
local CLUB_RED = Color3.fromRGB(200, 40, 40)

local function noCollide(p: BasePart): BasePart
	p.CanCollide = false
	p.CanQuery = false
	p.CanTouch = false
	return p
end

local function addSurfaceLight(p: BasePart, face: Enum.NormalId, range: number, brightness: number)
	local l = Instance.new("SurfaceLight")
	l.Face = face
	l.Color = WARM
	l.Range = range
	l.Brightness = brightness
	l.Angle = 110
	l.Shadows = false
	l.Parent = p
end

local function addPointLight(p: BasePart, range: number, brightness: number)
	local l = Instance.new("PointLight")
	l.Color = WARM
	l.Range = range
	l.Brightness = brightness
	l.Parent = p
end

function Interior.Build(m: Instance, ctx: Ctx)
	local box, at, part, S = ctx.box, ctx.at, ctx.part, ctx.S
	local hl, hw, so, H1, H2 = ctx.hl, ctx.hw, ctx.so, ctx.H1, ctx.H2
	local CEIL = H1 - 0.25 -- underside of the first-floor slab
	local UP = H1 + 0.2 -- canteen floor = balcony deck
	local CEIL_UP = H2 - 0.5 -- canteen slat ceiling
	local fIn = hw - WALL -- inner face of the front wall
	local fBackIn = -hw + WALL
	local xIn = hl - WALL
	local recessF = -hw + ctx.recessDepth
	local stairX1 = STAIR_X0 + STAIR_STEPS * STAIR_TREAD
	local IX = ctx.canteenHalf - 0.45 -- canteen inner wall face (white veneer on the buff walls)

	local root = Instance.new("Folder")
	root.Name = "Interior"
	local shell = Instance.new("Folder")
	shell.Name = "Shell"
	shell.Parent = root

	-- a wall along x (alongX) or along f, with door holes cut out: full segments + lintels above holes
	local function wall(
		p: Instance,
		name: string,
		alongX: boolean,
		c0: number,
		c1: number,
		t0: number,
		t1: number,
		y0: number,
		y1: number,
		holes: { Hole },
		color: Color3,
		mat: Enum.Material?
	): { { number } }
		table.sort(holes, function(a, b)
			return a.a < b.a
		end)
		local segs = {}
		local function seg(a: number, b: number, ya: number, yb: number)
			if b - a < 0.01 or yb - ya < 0.01 then
				return
			end
			if alongX then
				box(p, name, a, b, ya, yb, t0, t1, color, mat)
			else
				box(p, name, t0, t1, ya, yb, a, b, color, mat)
			end
		end
		local cur = c0
		for _, h in holes do
			if h.a > cur then
				seg(cur, h.a, y0, y1)
				table.insert(segs, { cur, h.a })
			end
			seg(h.a, h.b, h.top, y1)
			cur = h.b
		end
		if cur < c1 then
			seg(cur, c1, y0, y1)
			table.insert(segs, { cur, c1 })
		end
		return segs
	end

	-- ═══════════════ ground floor shell (outside looks as before) ═══════════════
	local passA, passB = so - 1, so + 1 -- the pitch door (2 m) in the stand passage
	wall(
		shell,
		"GroundFront",
		true,
		-hl,
		hl,
		hw - 0.15,
		hw,
		0,
		H1,
		{ { a = passA, b = passB, top = 2.55 } },
		ctx.brick,
		Enum.Material.Brick
	)
	wall(
		shell,
		"GroundFrontInner",
		true,
		-xIn,
		xIn,
		fIn,
		hw - 0.15,
		0,
		CEIL,
		{ { a = passA, b = passB, top = 2.55 } },
		PLASTER,
		Enum.Material.SmoothPlastic
	)
	for _, side in { -1, 1 } do
		local x0, x1 = side * hl, side * (hl - 0.15)
		box(shell, "GroundEnd", math.min(x0, x1), math.max(x0, x1), 0, H1, -hw, hw, ctx.brick, Enum.Material.Brick)
		local x2 = side * xIn
		box(
			shell,
			"GroundEndInner",
			math.min(x1, x2),
			math.max(x1, x2),
			0,
			CEIL,
			fBackIn,
			fIn,
			PLASTER,
			Enum.Material.SmoothPlastic
		)
	end
	-- the back rooms (stores, toilets, kitchen) stay solid brick: only the corridor face is plastered
	local RH = ctx.recessHalf
	box(shell, "BackRooms", -hl + 0.15, -RH, 0, H1, -hw, CORR_BACK - 0.05, ctx.brick, Enum.Material.Brick)
	box(shell, "BackRooms", -RH, FOYER_X0, 0, H1, recessF, CORR_BACK - 0.05, ctx.brick, Enum.Material.Brick)
	box(shell, "BackRooms", STAIR_X0, RH, 0, H1, recessF, STAIR_F0, ctx.brick, Enum.Material.Brick)
	box(shell, "BackRooms", RH, stairX1, 0, H1, -hw, STAIR_F0, ctx.brick, Enum.Material.Brick)
	box(shell, "BackRooms", stairX1, BOARD_X0, 0, H1, -hw, CORR_BACK - 0.05, ctx.brick, Enum.Material.Brick)
	-- the board room is hollow: brick outer wall + a corridor wall with the door hole
	local boardDoorA, boardDoorB = BOARD_DOOR_X - BOARD_DOOR_HALF, BOARD_DOOR_X + BOARD_DOOR_HALF
	box(shell, "BackRooms", BOARD_X0, hl - 0.15, 0, H1, -hw, fBackIn, ctx.brick, Enum.Material.Brick)
	wall(
		shell,
		"BoardRoomWall",
		true,
		BOARD_X0,
		hl - 0.15,
		CORR_BACK - 0.3,
		CORR_BACK - 0.05,
		0,
		H1,
		{ { a = boardDoorA, b = boardDoorB, top = BOARD_DOOR_TOP } },
		ctx.brick,
		Enum.Material.Brick
	)
	-- invisible marker of the room volume: ModeHub.luau furnishes it relative to this part
	local boardRoom = box(shell, "BoardRoom", BOARD_X0, xIn, FLOOR, CEIL, fBackIn, CORR_BACK - 0.3, Color3.new(1, 1, 1))
	boardRoom.Transparency = 1
	noCollide(boardRoom)
	boardRoom.CastShadow = false
	boardRoom:SetAttribute("DoorOffset", (BOARD_DOOR_X - (BOARD_X0 + xIn) / 2) * S) -- studs along the part's X
	boardRoom:SetAttribute("DoorHalf", BOARD_DOOR_HALF * S)
	boardRoom:SetAttribute("DoorTop", (BOARD_DOOR_TOP - FLOOR) * S)
	-- porch back wall with the (open) main entrance
	wall(
		shell,
		"PorchWall",
		true,
		FOYER_X0,
		STAIR_X0,
		recessF,
		recessF + WALL,
		0,
		H1,
		{ { a = -0.9, b = 0.9, top = 2.55 } },
		ctx.brick,
		Enum.Material.Brick
	)
	-- floor + first-floor slab (with the stairwell opening)
	box(shell, "Floor", -xIn, xIn, 0, FLOOR, fBackIn, fIn, CORR_TILE, Enum.Material.CeramicTiles)
	local function slabRing(
		p: Instance,
		name: string,
		x0: number,
		x1: number,
		f0: number,
		f1: number,
		y0: number,
		y1: number,
		c: Color3,
		mat: Enum.Material
	)
		local hx0, hx1, hf0, hf1 = STAIR_X0, stairX1, STAIR_F0, STAIR_F1
		box(p, name, x0, x1, y0, y1, f0, hf0, c, mat)
		box(p, name, x0, x1, y0, y1, hf1, f1, c, mat)
		box(p, name, x0, hx0, y0, y1, hf0, hf1, c, mat)
		box(p, name, hx1, x1, y0, y1, hf0, hf1, c, mat)
	end
	slabRing(shell, "Slab", -xIn, xIn, -hw, fIn, CEIL, H1, PLASTER, Enum.Material.SmoothPlastic)

	-- ═══════════════ corridor ═══════════════
	local corr = Instance.new("Folder")
	corr.Name = "Corridor"
	corr.Parent = root
	-- changing rooms on the pitch side: four left of the pitch-door passage, two + referee right of it
	local rooms: { Room } = {}
	local leftA, leftB = -xIn, passA - ROOM_WALL
	local lw = (leftB - leftA) / 4
	for i = 1, 4 do
		table.insert(rooms, { name = "Kleedkamer " .. i, a = leftA + (i - 1) * lw, b = leftA + i * lw })
	end
	local rightA = passB + ROOM_WALL
	local rw = math.min(6.85, (xIn - rightA) / 2.85)
	table.insert(rooms, { name = "Kleedkamer 5", a = rightA, b = rightA + rw })
	table.insert(rooms, { name = "Kleedkamer 6", a = rightA + rw, b = rightA + 2 * rw })
	table.insert(rooms, { name = "Scheidsrechter", a = rightA + 2 * rw, b = xIn })

	local holes: { Hole } = { { a = passA, b = passB, top = 2.55 } }
	for _, r in rooms do
		table.insert(holes, { a = r.a + 0.5, b = r.a + 0.5 + DOOR_W, top = DOOR_TOP })
	end
	local frontSegs = wall(
		corr,
		"CorridorWall",
		true,
		-xIn,
		xIn,
		CORR_FRONT,
		CORR_FRONT + ROOM_WALL,
		FLOOR,
		CEIL,
		holes,
		PLASTER,
		Enum.Material.SmoothPlastic
	)
	-- plaster on the solid back rooms, open to the foyer and the stair
	local backSegs = {
		{ -xIn, FOYER_X0 },
		{ stairX1, BOARD_DOOR_X - BOARD_DOOR_HALF },
		{ BOARD_DOOR_X + BOARD_DOOR_HALF, xIn },
	}
	box(
		corr,
		"CorridorWall",
		BOARD_DOOR_X - BOARD_DOOR_HALF,
		BOARD_DOOR_X + BOARD_DOOR_HALF,
		BOARD_DOOR_TOP,
		CEIL,
		CORR_BACK - 0.05,
		CORR_BACK,
		PLASTER,
		Enum.Material.SmoothPlastic
	)
	for _, sgm in backSegs do
		box(
			corr,
			"CorridorWall",
			sgm[1],
			sgm[2],
			FLOOR,
			CEIL,
			CORR_BACK - 0.05,
			CORR_BACK,
			PLASTER,
			Enum.Material.SmoothPlastic
		)
	end
	-- red club stripe and grey skirting along both corridor walls
	for _, sgm in frontSegs do
		noCollide(box(corr, "Stripe", sgm[1], sgm[2], 1.0, 1.12, CORR_FRONT - 0.02, CORR_FRONT, CLUB_RED))
	end
	for _, sgm in backSegs do
		noCollide(box(corr, "Stripe", sgm[1], sgm[2], 1.0, 1.12, CORR_BACK, CORR_BACK + 0.02, CLUB_RED))
	end
	-- one long ceiling light strip
	local strip = box(
		corr,
		"LightStrip",
		-xIn + 1,
		xIn - 1,
		CEIL - 0.06,
		CEIL,
		-0.15,
		0.15,
		Color3.fromRGB(255, 246, 228),
		Enum.Material.Neon
	)
	noCollide(strip)
	addSurfaceLight(strip, Enum.NormalId.Bottom, 11, 1.1)

	-- closed doors to the back rooms, with name plates
	local function sign(
		parentF: Instance,
		x: number,
		y: number,
		f: number,
		face: Enum.NormalId,
		text: string,
		w: number
	)
		local plate =
			part(parentF, "Sign", Vector3.new(w * S, 0.32 * S, 0.06), at(x, y, f), WHITE, Enum.Material.SmoothPlastic)
		noCollide(plate)
		ctx.label(plate, face, text, Color3.fromRGB(30, 30, 34), Enum.Font.GothamBold, 40)
		return plate
	end
	for _, d in
		{
			{ x = -18, text = "Materiaalhok", open = false },
			{ x = -6, text = "Toiletten", open = false },
			{ x = 16, text = "Wasruimte", open = false },
			{ x = BOARD_DOOR_X, text = "Bestuurskamer", open = true },
		}
	do
		local x = d.x
		if d.open then -- the board room door is built (openable) by ModeHub.luau
			sign(corr, x, 2.42, CORR_BACK + 0.04, Enum.NormalId.Back, d.text, 1.3)
			continue
		end
		box(
			corr,
			"ClosedDoor",
			x - 0.5,
			x + 0.5,
			FLOOR,
			2.2,
			CORR_BACK,
			CORR_BACK + 0.05,
			DOOR_WOOD,
			Enum.Material.Wood
		)
		noCollide(
			box(
				corr,
				"DoorHandle",
				x + 0.3,
				x + 0.4,
				1.05,
				1.1,
				CORR_BACK + 0.05,
				CORR_BACK + 0.1,
				CHROME,
				Enum.Material.Metal
			)
		)
		sign(corr, x, 2.42, CORR_BACK + 0.04, Enum.NormalId.Back, d.text, 1.3)
	end
	-- notice board with pinned papers
	local nb = box(
		corr,
		"NoticeBoard",
		-13,
		-10.8,
		1.2,
		2.1,
		CORR_BACK,
		CORR_BACK + 0.05,
		Color3.fromRGB(176, 132, 84),
		Enum.Material.Fabric
	)
	noCollide(nb)
	sign(corr, -11.9, 2.22, CORR_BACK + 0.04, Enum.NormalId.Back, "MEDEDELINGEN", 1.6)
	local papers = {
		Color3.new(1, 1, 1),
		Color3.fromRGB(255, 240, 140),
		Color3.new(1, 1, 1),
		Color3.fromRGB(255, 200, 200),
		Color3.new(1, 1, 1),
	}
	for i, c in papers do
		local px = -12.75 + (i - 1) * 0.42
		local py = if i % 2 == 0 then 1.35 else 1.6
		noCollide(box(corr, "Paper", px, px + 0.3, py, py + 0.4, CORR_BACK + 0.05, CORR_BACK + 0.07, c))
	end
	-- framed team photo: a pitch, two rows of players in club shirts
	noCollide(
		box(
			corr,
			"PhotoFrame",
			11.7,
			14.1,
			1.25,
			2.35,
			CORR_BACK,
			CORR_BACK + 0.05,
			Color3.fromRGB(30, 30, 32),
			Enum.Material.Wood
		)
	)
	noCollide(
		box(corr, "Photo", 11.8, 14.0, 1.35, 2.25, CORR_BACK + 0.05, CORR_BACK + 0.07, Color3.fromRGB(70, 140, 70))
	)
	for row = 0, 1 do
		for k = 0, 5 do
			local px = 12.05 + k * 0.33 + row * 0.16
			local py = 1.5 + row * 0.3
			noCollide(
				box(
					corr,
					"Player",
					px,
					px + 0.2,
					py,
					py + 0.3,
					CORR_BACK + 0.07,
					CORR_BACK + 0.09,
					if (k + row) % 2 == 0 then CLUB_RED else Color3.fromRGB(240, 140, 50)
				)
			)
		end
	end
	sign(corr, 12.9, 2.5, CORR_BACK + 0.04, Enum.NormalId.Back, "SVC '08 – ons team", 2.0)
	-- fire extinguisher next to the foyer
	local ext = part(
		corr,
		"Extinguisher",
		Vector3.new(0.55 * S, 0.18 * S, 0.18 * S),
		at(FOYER_X0 - 0.4, FLOOR + 0.6, CORR_BACK + 0.15) * CFrame.Angles(0, 0, math.rad(90)),
		CLUB_RED,
		Enum.Material.SmoothPlastic
	)
	ext.Shape = Enum.PartType.Cylinder
	noCollide(ext)

	-- ═══════════════ changing rooms ═══════════════
	local roomsF = Instance.new("Folder")
	roomsF.Name = "ChangingRooms"
	roomsF.Parent = root
	-- partitions between the rooms and along the pitch-door passage
	local walls = { passA - ROOM_WALL, passB }
	for i, r in rooms do
		if i ~= 4 and i ~= #rooms then
			table.insert(walls, r.b - ROOM_WALL / 2)
		end
	end
	for _, x in walls do
		box(
			roomsF,
			"Partition",
			x,
			x + ROOM_WALL,
			FLOOR,
			CEIL,
			CORR_FRONT + ROOM_WALL,
			fIn,
			PLASTER,
			Enum.Material.SmoothPlastic
		)
	end
	local f0 = CORR_FRONT + ROOM_WALL
	local function inner(r: Room): (number, number)
		local a = if r.a <= -xIn + 0.01 then r.a else r.a + ROOM_WALL / 2
		local b = if r.b >= xIn - 0.01 then r.b else r.b - ROOM_WALL / 2
		if math.abs(r.b - (passA - ROOM_WALL)) < 0.01 then
			b = passA - ROOM_WALL
		end
		if math.abs(r.a - (passB + ROOM_WALL)) < 0.01 then
			a = passB + ROOM_WALL
		end
		return a, b
	end
	local function hooks(rf: Instance, alongX: boolean, c0: number, c1: number, t: number, dir: number)
		local n = math.max(2, math.floor((c1 - c0) / 0.55))
		for k = 0, n do
			local c = c0 + 0.2 + k * (c1 - c0 - 0.4) / n
			if alongX then
				noCollide(
					box(
						rf,
						"Hook",
						c - 0.025,
						c + 0.025,
						1.62,
						1.72,
						math.min(t, t + dir * 0.14),
						math.max(t, t + dir * 0.14),
						CHROME,
						Enum.Material.Metal
					)
				)
			else
				noCollide(
					box(
						rf,
						"Hook",
						math.min(t, t + dir * 0.14),
						math.max(t, t + dir * 0.14),
						1.62,
						1.72,
						c - 0.025,
						c + 0.025,
						CHROME,
						Enum.Material.Metal
					)
				)
			end
		end
	end
	for i, r in rooms do
		local rf = Instance.new("Folder")
		rf.Name = r.name
		rf.Parent = roomsF
		local a, b = inner(r)
		local showerX = b - 2.2
		-- door: dark frame on the corridor side, leaf swung open into the room, name plate above
		local da, db = r.a + 0.5, r.a + 0.5 + DOOR_W
		for _, jx in { da - 0.08, db } do
			noCollide(
				box(
					rf,
					"DoorFrame",
					jx,
					jx + 0.08,
					FLOOR,
					DOOR_TOP + 0.08,
					CORR_FRONT - 0.03,
					CORR_FRONT + ROOM_WALL + 0.03,
					Color3.fromRGB(60, 60, 64),
					Enum.Material.Metal
				)
			)
		end
		noCollide(
			box(
				rf,
				"DoorFrame",
				da - 0.08,
				db + 0.08,
				DOOR_TOP,
				DOOR_TOP + 0.08,
				CORR_FRONT - 0.03,
				CORR_FRONT + ROOM_WALL + 0.03,
				Color3.fromRGB(60, 60, 64),
				Enum.Material.Metal
			)
		)
		box(
			rf,
			"DoorLeaf",
			da,
			da + 0.05,
			FLOOR + 0.02,
			DOOR_TOP - 0.02,
			f0,
			f0 + DOOR_W - 0.05,
			DOOR_WOOD,
			Enum.Material.Wood
		)
		sign(
			rf,
			(da + db) / 2,
			DOOR_TOP + 0.28,
			CORR_FRONT - 0.04,
			Enum.NormalId.Front,
			r.name,
			if i == #rooms then 1.9 else 1.6
		)
		-- big number on the leaf (readable from the corridor when the door stands open)
		local num = part(
			rf,
			"DoorNumber",
			Vector3.new(0.02, 0.5 * S, 0.5 * S),
			at(da + 0.06, 1.6, f0 + DOOR_W / 2),
			WHITE,
			Enum.Material.SmoothPlastic
		)
		num.Transparency = 1
		noCollide(num)
		ctx.label(num, Enum.NormalId.Right, if i <= 6 then tostring(i) else "S", WHITE, Enum.Font.GothamBlack, 40)
		-- benches: along the outer wall and along the side wall, wooden back board + coat hooks
		local bx0, bx1 = a + 0.05, showerX - 0.2
		box(rf, "Bench", bx0, bx1, FLOOR, 0.45, fIn - 0.45, fIn, BENCH_WOOD, Enum.Material.WoodPlanks)
		noCollide(box(rf, "BenchBack", bx0, bx1, 0.65, 1.15, fIn - 0.04, fIn, BENCH_WOOD, Enum.Material.WoodPlanks))
		noCollide(box(rf, "HookRail", bx0, bx1, 1.6, 1.72, fIn - 0.04, fIn, BENCH_WOOD, Enum.Material.Wood))
		hooks(rf, true, bx0, bx1, fIn - 0.04, -1)
		local sf0 = f0 + DOOR_W + 0.25
		box(rf, "Bench", a, a + 0.45, FLOOR, 0.45, sf0, fIn - 0.45, BENCH_WOOD, Enum.Material.WoodPlanks)
		noCollide(box(rf, "BenchBack", a, a + 0.04, 0.65, 1.15, sf0, fIn - 0.45, BENCH_WOOD, Enum.Material.WoodPlanks))
		noCollide(box(rf, "HookRail", a, a + 0.04, 1.6, 1.72, sf0, fIn - 0.45, BENCH_WOOD, Enum.Material.Wood))
		hooks(rf, false, sf0, fIn - 0.45, a + 0.04, 1)
		-- glass-block strip high in the outer wall (as outside)
		noCollide(
			box(
				rf,
				"GlassBlocks",
				a + 0.3,
				showerX - 0.3,
				2.3,
				2.75,
				fIn - 0.03,
				fIn,
				Color3.fromRGB(190, 205, 212),
				Enum.Material.Glass
			)
		)
		-- shower corner: half-height tiled partition, tiled floor and walls, three shower heads
		box(rf, "ShowerWall", showerX - 0.1, showerX, FLOOR, 2.1, f0, f0 + 3.0, SHOWER_TILE, Enum.Material.CeramicTiles)
		noCollide(
			box(rf, "ShowerFloor", showerX, b, FLOOR, FLOOR + 0.02, f0, fIn, SHOWER_TILE, Enum.Material.CeramicTiles)
		)
		noCollide(box(rf, "ShowerTiles", b - 0.03, b, FLOOR, 2.1, f0, fIn, SHOWER_TILE, Enum.Material.CeramicTiles))
		noCollide(
			box(
				rf,
				"ShowerTiles",
				showerX,
				b - 0.03,
				FLOOR,
				2.1,
				fIn - 0.03,
				fIn,
				SHOWER_TILE,
				Enum.Material.CeramicTiles
			)
		)
		noCollide(
			box(
				rf,
				"Drain",
				showerX + 0.9,
				showerX + 1.1,
				FLOOR + 0.02,
				FLOOR + 0.03,
				(f0 + fIn) / 2 - 0.1,
				(f0 + fIn) / 2 + 0.1,
				Color3.fromRGB(80, 80, 84),
				Enum.Material.Metal
			)
		)
		for k = 0, 2 do
			local sf = f0 + 1.0 + k * (fIn - f0 - 2.0) / 2
			noCollide(
				box(rf, "ShowerPipe", b - 0.1, b - 0.03, 0.9, 2.05, sf - 0.03, sf + 0.03, CHROME, Enum.Material.Metal)
			)
			noCollide(
				box(rf, "ShowerArm", b - 0.35, b - 0.03, 2.0, 2.05, sf - 0.03, sf + 0.03, CHROME, Enum.Material.Metal)
			)
			local rose = part(
				rf,
				"ShowerHead",
				Vector3.new(0.05 * S, 0.22 * S, 0.22 * S),
				at(b - 0.38, 1.98, sf) * CFrame.Angles(0, 0, math.rad(90)),
				CHROME,
				Enum.Material.Metal
			)
			rose.Shape = Enum.PartType.Cylinder
			noCollide(rose)
		end
		-- a football left on the bench
		local ball = part(
			rf,
			"Football",
			Vector3.new(0.7, 0.7, 0.7),
			at(bx0 + 0.8 + (i % 3) * 0.7, 0.45 + 0.12, fIn - 0.25),
			Color3.new(1, 1, 1),
			Enum.Material.SmoothPlastic
		)
		ball.Shape = Enum.PartType.Ball
		noCollide(ball)
		-- ceiling light panel
		local lamp = box(
			rf,
			"CeilingLight",
			(a + b) / 2 - 0.6,
			(a + b) / 2 + 0.6,
			CEIL - 0.05,
			CEIL,
			(f0 + fIn) / 2 - 0.4,
			(f0 + fIn) / 2 + 0.4,
			Color3.fromRGB(255, 248, 232),
			Enum.Material.Neon
		)
		noCollide(lamp)
		addSurfaceLight(lamp, Enum.NormalId.Bottom, 9, 1.0)
	end

	-- ═══════════════ foyer + staircase ═══════════════
	local hall = Instance.new("Folder")
	hall.Name = "FoyerStairs"
	hall.Parent = root
	local mat = box(
		hall,
		"DoorMat",
		-0.9,
		0.9,
		FLOOR,
		FLOOR + 0.02,
		recessF + WALL,
		recessF + WALL + 1.6,
		Color3.fromRGB(50, 50, 54),
		Enum.Material.Fabric
	)
	noCollide(mat)
	local foyerLamp = box(
		hall,
		"FoyerLight",
		-0.5,
		0.5,
		CEIL - 0.05,
		CEIL,
		-3.6,
		-2.8,
		Color3.fromRGB(255, 248, 232),
		Enum.Material.Neon
	)
	noCollide(foyerLamp)
	addPointLight(foyerLamp, 14, 0.9)
	local welcome = box(hall, "WelcomeBoard", FOYER_X0, FOYER_X0 + 0.04, 1.4, 2.2, -4.6, -2.4, CLUB_RED)
	noCollide(welcome)
	ctx.label(
		welcome,
		Enum.NormalId.Right,
		"Welkom bij SVC '08!\nKantine: trap op\nKleedkamers: de gang in",
		WHITE,
		Enum.Font.GothamBold,
		40
	)
	local rise = (UP - FLOOR) / STAIR_STEPS
	for k = 1, STAIR_STEPS do
		local x0 = STAIR_X0 + (k - 1) * STAIR_TREAD
		box(
			hall,
			"Step",
			x0,
			x0 + STAIR_TREAD,
			0,
			FLOOR + k * rise,
			STAIR_F0,
			STAIR_F1,
			ctx.stair,
			Enum.Material.Concrete
		)
	end
	-- handrails: on the wall side and on the open corridor side
	for _, f in { STAIR_F0 + 0.08, STAIR_F1 - 0.05 } do
		noCollide(
			ctx.bar(
				hall,
				"Handrail",
				Vector3.new(STAIR_X0 + 0.3, FLOOR + 0.9 + rise, f),
				Vector3.new(stairX1, UP + 0.9, f),
				0.06,
				ctx.steel
			)
		)
	end
	for _, k in { 3, 9, 15 } do
		local x = STAIR_X0 + (k - 0.5) * STAIR_TREAD
		local y = FLOOR + k * rise
		noCollide(
			box(
				hall,
				"RailPost",
				x - 0.03,
				x + 0.03,
				y,
				y + 0.9,
				STAIR_F1 - 0.08,
				STAIR_F1 - 0.02,
				ctx.steel,
				Enum.Material.Metal
			)
		)
	end
	local stairLamp = part(
		hall,
		"StairLamp",
		Vector3.new(0.6, 0.6, 0.6),
		at(STAIR_X0 + 2.4, UP + 1.0, STAIR_F0 + 0.12),
		Color3.fromRGB(255, 248, 232),
		Enum.Material.Neon
	)
	stairLamp.Shape = Enum.PartType.Ball
	noCollide(stairLamp)
	addPointLight(stairLamp, 14, 0.9)

	-- ═══════════════ canteen (first floor) ═══════════════
	local ct = Instance.new("Folder")
	ct.Name = "Canteen"
	ct.Parent = root
	local cx = ctx.canteenHalf - 0.3 -- canteen side walls (CanteenSide) inner face
	local fGlass = ctx.fGlass
	local fBackWall = -hw + WALL
	-- floor with the stairwell opening, upper back wall, white wall finish
	slabRing(ct, "CanteenFloor", -cx, cx, fBackWall, fGlass, H1, UP, CANTEEN_FLOOR, Enum.Material.SmoothPlastic)
	box(ct, "CanteenBackWall", -cx, cx, H1, H2, -hw, fBackWall - 0.15, ctx.buff, Enum.Material.Brick)
	box(ct, "WallWhite", -cx, cx, UP, CEIL_UP, fBackWall - 0.15, fBackWall, WHITE)
	for _, side in { -1, 1 } do
		local xa, xb = side * cx, side * IX
		box(ct, "WallWhite", math.min(xa, xb), math.max(xa, xb), UP, CEIL_UP, fBackWall, fGlass - 0.6, WHITE)
	end
	-- railing around the stairwell, open towards the canteen side wall
	local function glassRail(x0: number, x1: number, fa: number, fb: number)
		local g =
			box(ct, "StairRailGlass", x0, x1, UP, UP + 1.0, fa, fb, Color3.fromRGB(200, 220, 230), Enum.Material.Glass)
		g.Transparency = 0.6
		box(
			ct,
			"StairRailTop",
			x0 - 0.02,
			x1 + 0.02,
			UP + 1.0,
			UP + 1.06,
			fa - 0.02,
			fb + 0.02,
			ctx.steel,
			Enum.Material.Metal
		)
	end
	glassRail(STAIR_X0, stairX1, STAIR_F1, STAIR_F1 + 0.04)
	glassRail(STAIR_X0, stairX1, STAIR_F0 - 0.04, STAIR_F0)
	glassRail(STAIR_X0 - 0.04, STAIR_X0, STAIR_F0, STAIR_F1)

	-- ceiling: orange-brown wooden slat panels in a grid, grey beams + duct, black loudspeakers
	local ceiling = box(
		ct,
		"SlatCeiling",
		-IX,
		IX,
		CEIL_UP,
		CEIL_UP + 0.05,
		fBackWall,
		fGlass - 0.6,
		SLATS,
		Enum.Material.WoodPlanks
	)
	addSurfaceLight(ceiling, Enum.NormalId.Bottom, 14, 0.9)
	local gridY0, gridY1 = CEIL_UP - 0.02, CEIL_UP
	local x = -IX + 1.6
	while x < IX - 0.5 do
		noCollide(
			box(
				ct,
				"PanelJoint",
				x - 0.03,
				x + 0.03,
				gridY0,
				gridY1,
				fBackWall,
				fGlass - 0.6,
				Color3.fromRGB(70, 60, 52)
			)
		)
		x += 1.6
	end
	local f = fBackWall + 1.5
	while f < fGlass - 1 do
		noCollide(box(ct, "PanelJoint", -IX, IX, gridY0, gridY1, f - 0.03, f + 0.03, Color3.fromRGB(70, 60, 52)))
		f += 1.5
	end
	for _, bx in { -6.5, 0, 6.5 } do
		noCollide(
			box(
				ct,
				"Beam",
				bx - 0.18,
				bx + 0.18,
				CEIL_UP - 0.35,
				CEIL_UP,
				fBackWall,
				fGlass - 0.6,
				BEAM,
				Enum.Material.Metal
			)
		)
	end
	noCollide(
		box(
			ct,
			"Beam",
			-IX,
			IX,
			CEIL_UP - 0.4,
			CEIL_UP,
			ctx.fBackFront - 0.2,
			ctx.fBackFront + 0.2,
			BEAM,
			Enum.Material.Metal
		)
	)
	noCollide(
		box(
			ct,
			"Duct",
			-IX,
			IX,
			CEIL_UP - 0.75,
			CEIL_UP - 0.4,
			2.2,
			2.6,
			Color3.fromRGB(150, 152, 156),
			Enum.Material.Metal
		)
	)
	for _, sx in { -9.5, -3.25, 3.25, 9.5 } do
		local spk = box(
			ct,
			"Loudspeaker",
			sx - 0.2,
			sx + 0.2,
			CEIL_UP - 0.95,
			CEIL_UP - 0.4,
			ctx.fBackFront + 0.2,
			ctx.fBackFront + 0.5,
			Color3.fromRGB(22, 22, 24)
		)
		noCollide(spk)
	end

	-- bar at the back: counter, back counter with shelves and coffee machine, fridge, menu boards
	local barX0, barX1 = -10.4, 3.4
	local barF0, barF1 = -5.0, -4.4
	box(ct, "BarCounter", barX0, barX1, UP, UP + 1.08, barF0, barF1, Color3.fromRGB(78, 60, 48), Enum.Material.Wood)
	box(
		ct,
		"BarTop",
		barX0 - 0.05,
		barX1 + 0.05,
		UP + 1.08,
		UP + 1.14,
		barF0 - 0.05,
		barF1 + 0.1,
		Color3.fromRGB(205, 205, 200),
		Enum.Material.Marble
	)
	box(
		ct,
		"BackCounter",
		barX0 + 1.3,
		barX1,
		UP,
		UP + 0.92,
		fBackWall,
		fBackWall + 0.6,
		Color3.fromRGB(180, 182, 186),
		Enum.Material.Metal
	)
	for _, sy in { 1.45, 1.95 } do
		noCollide(
			box(
				ct,
				"Shelf",
				barX0 + 2,
				barX1 - 1.5,
				UP + sy,
				UP + sy + 0.04,
				fBackWall,
				fBackWall + 0.3,
				Color3.fromRGB(120, 92, 66),
				Enum.Material.Wood
			)
		)
		local items = {
			CLUB_RED,
			Color3.fromRGB(240, 190, 40),
			Color3.fromRGB(40, 120, 60),
			Color3.fromRGB(60, 110, 200),
			Color3.fromRGB(240, 140, 50),
		}
		for k = 0, 9 do
			local ix = barX0 + 2.2 + k * (barX1 - barX0 - 3.9) / 9
			noCollide(
				box(
					ct,
					"ShelfItem",
					ix - 0.08,
					ix + 0.08,
					UP + sy + 0.04,
					UP + sy + 0.34,
					fBackWall + 0.08,
					fBackWall + 0.22,
					items[k % #items + 1]
				)
			)
		end
	end
	box(
		ct,
		"CoffeeMachine",
		-1.2,
		-0.5,
		UP + 0.92,
		UP + 1.5,
		fBackWall + 0.05,
		fBackWall + 0.5,
		Color3.fromRGB(40, 40, 44),
		Enum.Material.Metal
	)
	-- drinks fridge with a lit glass door
	box(
		ct,
		"Fridge",
		barX0 + 0.05,
		barX0 + 1.2,
		UP,
		UP + 2.0,
		fBackWall,
		fBackWall + 0.75,
		Color3.fromRGB(235, 235, 235),
		Enum.Material.SmoothPlastic
	)
	local fridgeGlass = box(
		ct,
		"FridgeGlass",
		barX0 + 0.15,
		barX0 + 1.1,
		UP + 0.1,
		UP + 1.9,
		fBackWall + 0.75,
		fBackWall + 0.78,
		Color3.fromRGB(210, 235, 255),
		Enum.Material.Neon
	)
	fridgeGlass.Transparency = 0.45
	noCollide(fridgeGlass)
	for k = 0, 3 do
		local y = UP + 0.35 + k * 0.42
		noCollide(
			box(
				ct,
				"Drinks",
				barX0 + 0.2,
				barX0 + 1.05,
				y,
				y + 0.22,
				fBackWall + 0.4,
				fBackWall + 0.7,
				if k % 2 == 0 then CLUB_RED else Color3.fromRGB(240, 190, 40)
			)
		)
	end
	-- white bulkhead over the bar carrying the red menu boards (photo-style)
	box(ct, "Bulkhead", barX0 - 0.3, barX1 + 0.3, CEIL_UP - 0.85, CEIL_UP, fBackWall, barF1 + 0.1, WHITE)
	local menus = {
		{ text = "FRIET & SNACKS", color = Color3.fromRGB(240, 190, 40) },
		{ text = "BROODJES", color = Color3.fromRGB(220, 150, 80) },
		{ text = "WARME DRANKEN", color = Color3.fromRGB(120, 70, 40) },
		{ text = "SNOEP & IJS", color = Color3.fromRGB(240, 120, 160) },
	}
	local menuW = (barX1 - barX0 - 0.6) / #menus
	for k, mn in menus do
		local mx0 = barX0 + 0.3 + (k - 1) * menuW + 0.2
		local mx1 = mx0 + menuW - 0.4
		local fFace = barF1 + 0.1
		local board = box(ct, "MenuBoard", mx0, mx1, CEIL_UP - 0.8, CEIL_UP - 0.1, fFace, fFace + 0.04, MENU_RED)
		noCollide(board)
		-- two "food photos" and the heading
		for j = 0, 1 do
			local px = mx0 + 0.12 + j * 0.62
			noCollide(
				box(ct, "MenuPhoto", px, px + 0.5, CEIL_UP - 0.7, CEIL_UP - 0.35, fFace + 0.04, fFace + 0.06, mn.color)
			)
		end
		local head = box(
			ct,
			"MenuText",
			mx0 + 1.4,
			mx1 - 0.1,
			CEIL_UP - 0.75,
			CEIL_UP - 0.15,
			fFace + 0.04,
			fFace + 0.05,
			MENU_RED
		)
		head.Transparency = 1
		noCollide(head)
		ctx.label(head, Enum.NormalId.Back, mn.text, Color3.fromRGB(255, 236, 120), Enum.Font.GothamBlack, 40)
	end
	local barLamp = box(
		ct,
		"BarLight",
		-4,
		-3,
		CEIL_UP - 0.88,
		CEIL_UP - 0.85,
		barF0,
		barF1,
		Color3.fromRGB(255, 248, 232),
		Enum.Material.Neon
	)
	noCollide(barLamp)
	addPointLight(barLamp, 14, 1.0)
	local bin = part(
		ct,
		"Bin",
		Vector3.new(0.9 * S, 0.45 * S, 0.45 * S),
		at(barX1 + 0.6, UP + 0.45, barF1 - 0.2) * CFrame.Angles(0, 0, math.rad(90)),
		Color3.fromRGB(150, 152, 156),
		Enum.Material.Metal
	)
	bin.Shape = Enum.PartType.Cylinder

	-- seating: grey upholstered benches on both sides of a low divider, dark tables, birch chairs
	local function chair(cx0: number, cf0: number, yaw: number)
		local base = at(cx0, UP, cf0) * CFrame.Angles(0, yaw, 0)
		noCollide(
			part(
				ct,
				"ChairSeat",
				Vector3.new(0.45 * S, 0.05 * S, 0.45 * S),
				base * CFrame.new(0, 0.46 * S, 0),
				BIRCH,
				Enum.Material.Wood
			)
		)
		noCollide(
			part(
				ct,
				"ChairBack",
				Vector3.new(0.45 * S, 0.4 * S, 0.04 * S),
				base * CFrame.new(0, 0.75 * S, 0.21 * S) * CFrame.Angles(math.rad(-8), 0, 0),
				BIRCH,
				Enum.Material.Wood
			)
		)
		for _, sx in { -0.19, 0.19 } do
			for _, sz in { -0.19, 0.19 } do
				noCollide(
					part(
						ct,
						"ChairLeg",
						Vector3.new(0.035 * S, 0.45 * S, 0.035 * S),
						base * CFrame.new(sx * S, 0.225 * S, sz * S),
						CHROME,
						Enum.Material.Metal
					)
				)
			end
		end
	end
	local function tableAt(tx: number, tf: number, w: number, d: number)
		noCollide(
			box(
				ct,
				"TableTop",
				tx - w / 2,
				tx + w / 2,
				UP + 0.72,
				UP + 0.76,
				tf - d / 2,
				tf + d / 2,
				TABLE_TOP,
				Enum.Material.SmoothPlastic
			)
		)
		noCollide(
			box(ct, "TableLeg", tx - 0.04, tx + 0.04, UP, UP + 0.72, tf - 0.04, tf + 0.04, CHROME, Enum.Material.Metal)
		)
		noCollide(
			box(ct, "TableFoot", tx - 0.25, tx + 0.25, UP, UP + 0.03, tf - 0.25, tf + 0.25, CHROME, Enum.Material.Metal)
		)
	end
	local divF = ctx.fBackFront
	local divX0, divX1 = -10, 3
	box(ct, "Divider", divX0, divX1, UP, UP + 1.1, divF - 0.15, divF + 0.15, WHITE)
	for _, side in { -1, 1 } do
		local s0, s1 = divF + side * 0.15, divF + side * 0.75
		box(
			ct,
			"BenchSeat",
			divX0,
			divX1,
			UP,
			UP + 0.45,
			math.min(s0, s1),
			math.max(s0, s1),
			UPHOLSTERY,
			Enum.Material.Fabric
		)
		local r0, r1 = divF + side * 0.15, divF + side * 0.3
		box(
			ct,
			"BenchBack",
			divX0,
			divX1,
			UP + 0.45,
			UP + 1.05,
			math.min(r0, r1),
			math.max(r0, r1),
			UPHOLSTERY,
			Enum.Material.Fabric
		)
		noCollide(
			box(
				ct,
				"BenchPlinth",
				divX0,
				divX1,
				UP,
				UP + 0.1,
				math.min(s0, s1) - 0.01,
				math.max(s0, s1) + 0.01,
				Color3.fromRGB(205, 180, 140),
				Enum.Material.Wood
			)
		)
		for k = 0, 4 do
			local tx = divX0 + 1.2 + k * 2.65
			local tf = divF + side * 1.2
			tableAt(tx, tf, 1.2, 0.75)
			chair(tx, divF + side * 2.0, if side > 0 then 0 else math.pi)
		end
	end
	-- two-seat tables along the glass, leaving the sliding doors free
	local doorXs = { -3.25, 9.75 }
	local wx = -10.4
	while wx < IX - 1 do
		local free = true
		for _, dx in doorXs do
			if math.abs(wx - dx) < 1.7 then
				free = false
			end
		end
		if free then
			local tf = fGlass - 1.65
			tableAt(wx, tf, 0.75, 0.75)
			chair(wx - 0.75, tf, -math.pi / 2)
			chair(wx + 0.75, tf, math.pi / 2)
		end
		wx += 2.6
	end
	-- brown roller blinds partly down behind the glass (above the door openings where there is a door)
	local bays = { { -12.4, -7.1 }, { -5.9, -0.6 }, { 0.6, 5.9 }, { 7.1, 12.4 } }
	for k, bay in bays do
		local low = if k == 2 or k == 4 then H1 + 2.65 else H1 + 1.9
		local blind =
			box(ct, "Blind", bay[1], bay[2], low, H2 - 0.6, fGlass - 0.14, fGlass - 0.1, BLIND, Enum.Material.Fabric)
		blind.Transparency = 0.15
		noCollide(blind)
		noCollide(
			box(
				ct,
				"BlindBar",
				bay[1],
				bay[2],
				low - 0.05,
				low,
				fGlass - 0.16,
				fGlass - 0.08,
				Color3.fromRGB(70, 60, 52),
				Enum.Material.Metal
			)
		)
	end

	-- big screen on the end wall, clock, whiteboard, plants
	local xl = -IX
	box(
		ct,
		"ScreenFrame",
		xl,
		xl + 0.08,
		UP + 1.5,
		UP + 3.0,
		0.2,
		2.8,
		Color3.fromRGB(20, 20, 22),
		Enum.Material.SmoothPlastic
	)
	local screen = box(
		ct,
		"Screen",
		xl + 0.08,
		xl + 0.1,
		UP + 1.6,
		UP + 2.9,
		0.3,
		2.7,
		Color3.fromRGB(40, 120, 60),
		Enum.Material.Neon
	)
	noCollide(screen)
	ctx.label(screen, Enum.NormalId.Right, "SVC '08 TV\nlive: Eredivisie", WHITE, Enum.Font.GothamBlack, 30)
	box(ct, "TVCabinet", xl, xl + 0.5, UP, UP + 0.6, 0.4, 2.6, Color3.fromRGB(78, 60, 48), Enum.Material.Wood)
	local clock = part(
		ct,
		"Clock",
		Vector3.new(0.06 * S, 0.5 * S, 0.5 * S),
		at(xl + 0.03, UP + 2.4, 3.8),
		Color3.fromRGB(20, 20, 22),
		Enum.Material.SmoothPlastic
	)
	clock.Shape = Enum.PartType.Cylinder
	noCollide(clock)
	local face = part(
		ct,
		"ClockFace",
		Vector3.new(0.08 * S, 0.44 * S, 0.44 * S),
		at(xl + 0.04, UP + 2.4, 3.8),
		WHITE,
		Enum.Material.SmoothPlastic
	)
	face.Shape = Enum.PartType.Cylinder
	noCollide(face)
	noCollide(box(ct, "ClockHand", xl + 0.08, xl + 0.1, UP + 2.4, UP + 2.58, 3.79, 3.81, Color3.fromRGB(20, 20, 22)))
	noCollide(box(ct, "ClockHand", xl + 0.08, xl + 0.1, UP + 2.39, UP + 2.41, 3.8, 3.93, Color3.fromRGB(20, 20, 22)))
	local xr = IX
	box(
		ct,
		"WhiteboardFrame",
		xr - 0.06,
		xr,
		UP + 1.0,
		UP + 2.2,
		0.4,
		2.6,
		Color3.fromRGB(170, 172, 176),
		Enum.Material.Metal
	)
	local wb =
		box(ct, "Whiteboard", xr - 0.08, xr - 0.06, UP + 1.05, UP + 2.15, 0.45, 2.55, Color3.fromRGB(250, 250, 250))
	noCollide(wb)
	ctx.label(
		wb,
		Enum.NormalId.Left,
		"ZATERDAG\nJO9-1  thuis  9:00\nJO11-2 uit  10:30\nKerst-toernooi 21 dec!",
		Color3.fromRGB(30, 60, 160),
		Enum.Font.PermanentMarker,
		40
	)
	for _, pp in { { -IX + 0.5, fGlass - 1.0 }, { IX - 0.5, fGlass - 1.0 }, { barX1 + 1.2, fBackWall + 0.5 } } do
		local px, pf = pp[1], pp[2]
		box(
			ct,
			"PlantPot",
			px - 0.25,
			px + 0.25,
			UP,
			UP + 0.5,
			pf - 0.25,
			pf + 0.25,
			Color3.fromRGB(60, 60, 62),
			Enum.Material.Concrete
		)
		for j, h in { 1.0, 1.55 } do
			local leaf = part(
				ct,
				"Plant",
				Vector3.new(1.9 - j * 0.4, 1.9 - j * 0.4, 1.9 - j * 0.4),
				at(px, UP + h, pf),
				Color3.fromRGB(50, 110, 55),
				Enum.Material.Grass
			)
			leaf.Shape = Enum.PartType.Ball
			noCollide(leaf)
		end
	end

	-- invisible volumes marking the indoor spaces (e.g. for snowfall/ambient sound to switch off inside)
	local zones = Instance.new("Folder")
	zones.Name = "IndoorZones"
	zones.Parent = root
	for _, z in
		{
			{ -xIn, xIn, FLOOR, CEIL, fBackIn, fIn },
			{ -cx, cx, UP, H2, fBackWall, fGlass },
		}
	do
		local zp = box(zones, "IndoorZone", z[1], z[2], z[3], z[4], z[5], z[6], Color3.new(1, 1, 1))
		zp.Transparency = 1
		noCollide(zp)
		zp.CastShadow = false
		zp:SetAttribute("Indoor", true)
	end

	root.Parent = m
	return root
end

return Interior
