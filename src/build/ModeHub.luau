--!strict
-- The "Wedstrijdsecretariaat" in the clubhouse Bestuurskamer, where the host picks today's game mode, plus a
-- scoreboard beside the main pitch. Edit-time scenery only; the runtime (src/server/ModeHub.luau and
-- src/client/ModeUI.luau) finds the pieces through CollectionService tags:
--   ModeBoard        the white magnetic "Programma van vandaag" board (cards are drawn on it at runtime)
--   ModeBoardPrompt  ProximityPrompt on the board that opens the mode picker
--   ModeScreen       screens that show the current mode + countdown (attribute ScreenFace = NormalId name)
--   OpenableDoor     the board room door (Model pivoted on its hinge, attribute OpenAngle in degrees)
-- The room itself (hollow brick back room + door hole) is carved out by Interior.luau, which leaves an
-- invisible "BoardRoom" marker part covering the free volume.

local CollectionService = game:GetService("CollectionService")

local Geo = require(script.Parent.Geo)
local PropModels = require(script.Parent.PropModels)

local S = Geo.S
local part = Geo.part

local ModeHub = {}

local SVC_RED = Color3.fromRGB(200, 16, 46)
local NAVY = Color3.fromRGB(22, 30, 58)
local WHITE = Color3.fromRGB(246, 246, 242)
local PLASTER = Color3.fromRGB(232, 229, 220)
local ALU = Color3.fromRGB(190, 194, 198)
local DARK = Color3.fromRGB(34, 34, 38)
local WOOD = Color3.fromRGB(150, 110, 75)
local BIRCH = Color3.fromRGB(214, 180, 124)
local GOLD = Color3.fromRGB(222, 180, 60)
local PINE = Color3.fromRGB(34, 96, 52)
local WARM = Color3.fromRGB(255, 220, 180)

export type Options = {
	pitchFrame: CFrame, -- main pitch frame at ground level (local X along the pitch)
	pitchBox: Geo.Box, -- main pitch box in metres
	clubSide: number, -- local Z sign of the clubhouse side of the main pitch
}

local function quiet(p: BasePart): BasePart
	p.CanCollide = false
	p.CanQuery = false
	p.CanTouch = false
	p.CastShadow = false
	return p
end

local function light(p: BasePart, face: Enum.NormalId, range: number, brightness: number)
	local l = Instance.new("SurfaceLight")
	l.Face = face
	l.Color = WARM
	l.Range = range
	l.Brightness = brightness
	l.Angle = 120
	l.Shadows = false
	l.Parent = p
end

-- ── the board room ────────────────────────────────────────────────────────

local function buildOffice(parent: Instance, marker: BasePart)
	local room = Geo.model(parent, "Wedstrijdsecretariaat")
	local R = marker.CFrame
	local W, H, D = marker.Size.X / S, marker.Size.Y / S, marker.Size.Z / S -- metres
	local hx, hz = W / 2, D / 2
	local doorX = (marker:GetAttribute("DoorOffset") :: number? or 0) / S
	local doorHalf = (marker:GetAttribute("DoorHalf") :: number? or 0.55 * S) / S
	local doorTop = (marker:GetAttribute("DoorTop") :: number? or 2.1 * S) / S

	-- room-local helpers (metres): x along the building, y up from the floor, z towards the corridor
	local function at(x: number, y: number, z: number): CFrame
		return R * CFrame.new(x * S, (y - H / 2) * S, z * S)
	end
	local function box(
		name: string,
		x0: number,
		x1: number,
		y0: number,
		y1: number,
		z0: number,
		z1: number,
		color: Color3,
		mat: Enum.Material?,
		p: Instance?
	): Part
		return part(
			p or room,
			name,
			Vector3.new((x1 - x0) * S, (y1 - y0) * S, (z1 - z0) * S),
			at((x0 + x1) / 2, (y0 + y1) / 2, (z0 + z1) / 2),
			color,
			mat
		)
	end
	local function ball(name: string, d: number, x: number, y: number, z: number, color: Color3, mat: Enum.Material?)
		local p = part(room, name, Vector3.new(d * S, d * S, d * S), at(x, y, z), color, mat)
		p.Shape = Enum.PartType.Ball
		return quiet(p)
	end
	local function cyl(name: string, len: number, d: number, cf: CFrame, color: Color3, mat: Enum.Material?)
		local p = part(room, name, Vector3.new(len * S, d * S, d * S), cf, color, mat)
		p.Shape = Enum.PartType.Cylinder
		return p
	end

	-- walls: white plaster, the board wall in club red; navy carpet; light panels
	local T = 0.03
	box("WallPlaster", -hx, hx, 0, H, -hz, -hz + T, SVC_RED, Enum.Material.SmoothPlastic)
	box("WallPlaster", -hx, -hx + T, 0, H, -hz, hz, PLASTER, Enum.Material.SmoothPlastic)
	box("WallPlaster", hx - T, hx, 0, H, -hz, hz, PLASTER, Enum.Material.SmoothPlastic)
	box("WallPlaster", -hx, doorX - doorHalf, 0, H, hz - T, hz, PLASTER, Enum.Material.SmoothPlastic)
	box("WallPlaster", doorX + doorHalf, hx, 0, H, hz - T, hz, PLASTER, Enum.Material.SmoothPlastic)
	box("WallPlaster", doorX - doorHalf, doorX + doorHalf, doorTop, H, hz - T, hz, PLASTER, Enum.Material.SmoothPlastic)
	quiet(box("Carpet", -hx + T, hx - T, 0, 0.02, -hz + T, hz - T, NAVY, Enum.Material.Fabric))
	-- white stripe along the red wall: club colours
	quiet(box("Stripe", -hx, hx, 0.75, 0.85, -hz + T, -hz + T + 0.01, WHITE))
	for _, lx in { -hx / 2, hx / 2 } do
		local panel = quiet(box("LightPanel", lx - 0.6, lx + 0.6, H - 0.04, H, -0.6, 0.6, WHITE, Enum.Material.Neon))
		light(panel, Enum.NormalId.Bottom, 14, 1.2)
	end

	-- ═══ the "Programma van vandaag" board: magnetic whiteboard on the red wall ═══
	local bx0, bx1, by0, by1 = -2.5, 2.3, 0.95, 2.6
	local bz = -hz + T
	box("BoardFrame", bx0 - 0.05, bx1 + 0.05, by0 - 0.05, by1 + 0.05, bz, bz + 0.05, ALU, Enum.Material.Metal)
	local board = box("ModeBoard", bx0, bx1, by0, by1, bz + 0.05, bz + 0.07, WHITE, Enum.Material.SmoothPlastic)
	board.CanCollide = false
	CollectionService:AddTag(board, "ModeBoard")
	board:SetAttribute("ScreenFace", "Back") -- +Z face, towards the room
	-- marker tray with pens and a magnet sponge
	box("Tray", bx0 + 0.4, bx1 - 0.4, by0 - 0.1, by0 - 0.05, bz, bz + 0.12, ALU, Enum.Material.Metal)
	for i, c in { SVC_RED, NAVY, Color3.fromRGB(40, 120, 60), DARK } do
		local px = bx0 + 0.8 + i * 0.22
		quiet(cyl("Marker", 0.16, 0.03, at(px, by0 - 0.035, bz + 0.07), c, Enum.Material.SmoothPlastic))
	end
	quiet(box("Sponge", bx1 - 1.0, bx1 - 0.8, by0 - 0.05, by0 + 0.0, bz + 0.03, bz + 0.1, NAVY, Enum.Material.Fabric))

	-- right part of the board: a drawn tactics pitch with red (home) and blue (away) magnets
	local tx0, tx1 = 1.15, 2.2
	local ty0, ty1 = by0 + 0.12, by1 - 0.45
	local tz = bz + 0.07
	quiet(box("TacticsPitch", tx0, tx1, ty0, ty1, tz, tz + 0.005, Color3.fromRGB(70, 150, 80)))
	local lineC = WHITE
	local lz0, lz1 = tz + 0.005, tz + 0.008
	quiet(box("TacticsLine", tx0, tx1, (ty0 + ty1) / 2 - 0.006, (ty0 + ty1) / 2 + 0.006, lz0, lz1, lineC))
	for _, yy in { ty0, ty1 - 0.012 } do
		quiet(box("TacticsLine", tx0 + 0.3, tx1 - 0.3, yy, yy + 0.012, lz0, lz1, lineC))
	end
	local function magnet(mx: number, my: number, c: Color3)
		quiet(
			cyl(
				"Magnet",
				0.03,
				0.07,
				at(mx, my, tz + 0.02) * CFrame.Angles(0, math.rad(90), 0),
				c,
				Enum.Material.SmoothPlastic
			)
		)
	end
	local cx = (tx0 + tx1) / 2
	for _, m in { { 0, 0.08 }, { -0.3, 0.3 }, { 0.3, 0.3 }, { -0.15, 0.55 }, { 0.15, 0.55 }, { 0, 0.72 } } do
		magnet(cx + m[1], ty0 + m[2], SVC_RED)
	end
	for _, m in { { 0, 0.08 }, { -0.25, 0.3 }, { 0.25, 0.3 }, { 0, 0.5 } } do
		magnet(cx + m[1], ty1 - m[2], Color3.fromRGB(40, 90, 200))
	end
	-- header strip: club red with the title, a Santa hat on the corner
	local header =
		quiet(box("BoardHeader", bx0, bx1, by1 - 0.34, by1, bz + 0.07, bz + 0.08, SVC_RED, Enum.Material.SmoothPlastic))
	Geo.label(header, Enum.NormalId.Back, "PROGRAMMA VAN VANDAAG", WHITE, Enum.Font.GothamBlack, 40)
	local hatBase = at(bx1 - 0.05, by1 + 0.05, bz + 0.12)
	quiet(
		cyl("HatBrim", 0.32, 0.1, hatBase * CFrame.Angles(0, math.rad(90), math.rad(-20)), WHITE, Enum.Material.Fabric)
	)
	for k = 0, 2 do -- a floppy cone of shrinking discs
		local d = 0.26 - k * 0.07
		local disc = hatBase * CFrame.Angles(0, 0, math.rad(-20 - k * 12)) * CFrame.new(0, (0.08 + k * 0.11) * S, 0)
		quiet(cyl("HatCone", 0.13, d, disc * CFrame.Angles(0, 0, math.rad(90)), SVC_RED, Enum.Material.Fabric))
	end
	ball("HatPompom", 0.12, bx1 + 0.08, by1 + 0.4, bz + 0.12, WHITE, Enum.Material.Fabric)

	-- garland with baubles along the top of the board
	local n = 18
	for i = 0, n do
		local gx = bx0 + (bx1 - bx0) * i / n
		local gy = by1 + 0.12 - math.sin(i / n * math.pi * 3) ^ 2 * 0.08
		ball("Garland", 0.14, gx, gy, bz + 0.1, PINE, Enum.Material.Grass)
		if i % 3 == 1 then
			ball("Bauble", 0.08, gx, gy - 0.09, bz + 0.14, if i % 2 == 0 then GOLD else SVC_RED, Enum.Material.Glass)
		end
	end

	-- prompt: everybody can open the programme (host picks, others suggest)
	local prompt = Instance.new("ProximityPrompt")
	prompt.Name = "ModeBoardPrompt"
	prompt.ActionText = "Programma bekijken"
	prompt.ObjectText = "Wedstrijdsecretariaat"
	prompt.KeyboardKeyCode = Enum.KeyCode.E
	prompt.GamepadKeyCode = Enum.KeyCode.ButtonX
	prompt.HoldDuration = 0
	prompt.MaxActivationDistance = 12
	prompt.RequiresLineOfSight = false
	prompt.Parent = board
	CollectionService:AddTag(prompt, "ModeBoardPrompt")

	-- ═══ desk with laptop, lamp and the match forms against the end wall ═══
	local dx0, dx1, dz0, dz1 = hx - 0.85, hx - 0.05, -1.3, 0.9
	box("DeskTop", dx0, dx1, 0.72, 0.76, dz0, dz1, BIRCH, Enum.Material.Wood)
	for _, z in { dz0 + 0.05, dz1 - 0.05 } do
		box("DeskSide", dx0 + 0.05, dx1 - 0.05, 0.02, 0.72, z - 0.03, z + 0.03, ALU, Enum.Material.Metal)
	end
	box("Drawers", dx0 + 0.1, dx1 - 0.05, 0.02, 0.7, dz1 - 0.5, dz1 - 0.06, WHITE, Enum.Material.SmoothPlastic)
	box("LaptopBase", dx0 + 0.25, dx0 + 0.55, 0.76, 0.78, -0.4, 0.0, DARK, Enum.Material.Metal)
	local lid = part(
		room,
		"LaptopScreen",
		Vector3.new(0.02 * S, 0.26 * S, 0.4 * S),
		at(dx0 + 0.6, 0.9, -0.2) * CFrame.Angles(0, 0, math.rad(-12)),
		DARK,
		Enum.Material.Metal
	)
	quiet(lid)
	local lcd = quiet(
		part(
			room,
			"LaptopLcd",
			Vector3.new(0.005 * S, 0.22 * S, 0.36 * S),
			lid.CFrame * CFrame.new(-0.012 * S, 0, 0),
			Color3.fromRGB(40, 70, 140),
			Enum.Material.Neon
		)
	)
	Geo.label(lcd, Enum.NormalId.Left, "WEDSTRIJDZAKEN\nZaterdag: kerst-toernooi", WHITE, Enum.Font.GothamBold, 60)
	quiet(box("Forms", dx0 + 0.2, dx0 + 0.5, 0.76, 0.8, 0.2, 0.45, WHITE))
	quiet(box("Forms", dx0 + 0.22, dx0 + 0.52, 0.8, 0.81, 0.22, 0.47, Color3.fromRGB(255, 240, 150)))
	-- the whistle lies on the desk (the host gets a real one as a tool)
	ball("Whistle", 0.07, dx0 + 0.3, 0.8, 0.65, ALU, Enum.Material.Metal)
	quiet(cyl("WhistleCord", 0.25, 0.015, at(dx0 + 0.42, 0.77, 0.65), SVC_RED, Enum.Material.Fabric))
	-- desk lamp
	box("LampFoot", dx0 + 0.6, dx0 + 0.75, 0.76, 0.78, dz0 + 0.15, dz0 + 0.3, DARK, Enum.Material.Metal)
	quiet(box("LampArm", dx0 + 0.66, dx0 + 0.69, 0.78, 1.15, dz0 + 0.21, dz0 + 0.24, DARK, Enum.Material.Metal))
	local shade =
		quiet(box("LampShade", dx0 + 0.45, dx0 + 0.72, 1.1, 1.2, dz0 + 0.12, dz0 + 0.33, SVC_RED, Enum.Material.Metal))
	local bulb = Instance.new("PointLight")
	bulb.Color = WARM
	bulb.Range = 8
	bulb.Brightness = 0.8
	bulb.Parent = shade
	-- office chair facing the desk
	local chx = dx0 - 0.45
	box("ChairSeat", chx - 0.25, chx + 0.25, 0.45, 0.52, -0.45, 0.05, NAVY, Enum.Material.Fabric)
	box("ChairBack", chx - 0.3, chx - 0.24, 0.52, 1.05, -0.43, 0.03, NAVY, Enum.Material.Fabric)
	quiet(box("ChairPost", chx - 0.03, chx + 0.03, 0.08, 0.45, -0.23, -0.17, DARK, Enum.Material.Metal))
	for k = 0, 4 do
		local a = k / 5 * math.pi * 2
		local ex, ez = chx + math.cos(a) * 0.22, -0.2 + math.sin(a) * 0.22
		quiet(ball("ChairWheel", 0.06, ex, 0.04, ez, DARK, Enum.Material.Plastic))
	end

	-- ═══ trophy cabinet (prijzenkast) on the left wall ═══
	local kx0, kx1, kz0, kz1 = -hx + T, -hx + 0.5, -1.3, 1.1
	box("CabinetBack", kx0, kx0 + 0.04, 0.0, 2.1, kz0, kz1, WOOD, Enum.Material.Wood)
	box("CabinetBase", kx0, kx1, 0.0, 0.4, kz0, kz1, WOOD, Enum.Material.Wood)
	box("CabinetTop", kx0, kx1, 2.05, 2.1, kz0, kz1, WOOD, Enum.Material.Wood)
	for _, z in { kz0, kz1 - 0.04 } do
		box("CabinetSide", kx0, kx1, 0.4, 2.05, z, z + 0.04, WOOD, Enum.Material.Wood)
	end
	local glass = box("CabinetGlass", kx1 - 0.02, kx1, 0.4, 2.05, kz0 + 0.04, kz1 - 0.04, Color3.fromRGB(200, 220, 235))
	glass.Material = Enum.Material.Glass
	glass.Transparency = 0.75
	local shelves = { 0.4, 0.95, 1.5 }
	for si, sy in shelves do
		if si > 1 then
			quiet(
				box(
					"Shelf",
					kx0 + 0.04,
					kx1 - 0.03,
					sy - 0.02,
					sy,
					kz0 + 0.04,
					kz1 - 0.04,
					Color3.fromRGB(220, 230, 235),
					Enum.Material.Glass
				)
			)
		end
		for k = 0, 2 do
			local z = kz0 + 0.45 + k * 0.7
			local tall = 0.25 + ((si + k) % 3) * 0.08
			local col = if (si + k) % 4 == 0 then Color3.fromRGB(200, 200, 205) else GOLD
			local base = quiet(
				box("TrophyBase", kx0 + 0.12, kx0 + 0.3, sy, sy + 0.06, z - 0.09, z + 0.09, DARK, Enum.Material.Marble)
			)
			base.CastShadow = false
			quiet(
				cyl(
					"TrophyStem",
					tall * 0.6,
					0.05,
					at(kx0 + 0.21, sy + 0.06 + tall * 0.3, z) * CFrame.Angles(0, 0, math.rad(90)),
					col,
					Enum.Material.Metal
				)
			).Reflectance =
				0.3
			ball("TrophyCup", 0.18, kx0 + 0.21, sy + 0.06 + tall * 0.6 + 0.06, z, col, Enum.Material.Metal).Reflectance =
				0.3
		end
	end
	local plate = quiet(box("CabinetSign", kx1, kx1 + 0.01, 2.12, 2.3, -0.5, 0.3, NAVY))
	Geo.label(plate, Enum.NormalId.Right, "PRIJZENKAST", GOLD, Enum.Font.GothamBlack, 60)

	-- ═══ filing cabinets, coffee corner, club flag, Christmas tree, clock, photos ═══
	for k = 0, 1 do
		local fz = -hz + 0.15 + k * 0.5
		box("FilingCabinet", -hx + T, -hx + 0.6, 0, 1.3, fz, fz + 0.46, ALU, Enum.Material.Metal)
		for d = 0, 3 do
			quiet(
				box(
					"Drawer",
					-hx + 0.6,
					-hx + 0.61,
					0.1 + d * 0.31,
					0.38 + d * 0.31,
					fz + 0.03,
					fz + 0.43,
					Color3.fromRGB(170, 174, 178),
					Enum.Material.Metal
				)
			)
			quiet(
				box(
					"DrawerHandle",
					-hx + 0.61,
					-hx + 0.63,
					0.3 + d * 0.31,
					0.32 + d * 0.31,
					fz + 0.15,
					fz + 0.31,
					DARK,
					Enum.Material.Metal
				)
			)
		end
	end
	-- sideboard with a coffee machine and a tin of kerstkransjes (left of the door)
	local sx0, sx1 = -2.9, -1.3
	box("Sideboard", sx0, sx1, 0, 0.85, hz - 0.5, hz - T, WHITE, Enum.Material.SmoothPlastic)
	box("CoffeeMachine", sx0 + 0.15, sx0 + 0.5, 0.85, 1.25, hz - 0.42, hz - 0.1, DARK, Enum.Material.Metal)
	quiet(
		box(
			"CoffeeLight",
			sx0 + 0.25,
			sx0 + 0.4,
			1.12,
			1.16,
			hz - 0.43,
			hz - 0.42,
			Color3.fromRGB(90, 220, 120),
			Enum.Material.Neon
		)
	)
	for k = 0, 2 do
		local mx = sx0 + 0.7 + k * 0.16
		quiet(
			cyl(
				"Mug",
				0.1,
				0.08,
				at(mx, 0.9, hz - 0.3) * CFrame.Angles(0, 0, math.rad(90)),
				if k == 1 then SVC_RED else WHITE,
				Enum.Material.SmoothPlastic
			)
		)
	end
	quiet(
		cyl(
			"CookieTin",
			0.08,
			0.25,
			at(sx1 - 0.25, 0.89, hz - 0.28) * CFrame.Angles(0, 0, math.rad(90)),
			Color3.fromRGB(30, 90, 160),
			Enum.Material.Metal
		)
	)
	-- club flag on a little stand in the corner beside the board
	local fx, fz = hx - 0.35, -hz + 0.35
	box("FlagFoot", fx - 0.15, fx + 0.15, 0, 0.05, fz - 0.15, fz + 0.15, DARK, Enum.Material.Metal)
	quiet(box("FlagPole", fx - 0.02, fx + 0.02, 0.05, 2.4, fz - 0.02, fz + 0.02, GOLD, Enum.Material.Metal))
	for k, c in { SVC_RED, WHITE, SVC_RED } do
		quiet(
			box(
				"Flag",
				fx - 0.01,
				fx + 0.01,
				2.35 - k * 0.22,
				2.35 - (k - 1) * 0.22,
				fz + 0.02,
				fz + 0.75,
				c,
				Enum.Material.Fabric
			)
		)
	end
	-- small Christmas tree in a pot by the door
	local ctx_, ctz = hx - 0.45, hz - 0.5
	box("TreePot", ctx_ - 0.18, ctx_ + 0.18, 0, 0.3, ctz - 0.18, ctz + 0.18, SVC_RED, Enum.Material.SmoothPlastic)
	for k = 0, 3 do
		local r = 0.42 - k * 0.09
		local cone2 = part(
			room,
			"TreeLayer",
			Vector3.new(r * 2 * S, 0.35 * S, r * 2 * S),
			at(ctx_, 0.45 + k * 0.28, ctz),
			PINE,
			Enum.Material.Grass
		)
		cone2.Shape = Enum.PartType.Ball
		quiet(cone2)
	end
	ball("TreeStar", 0.12, ctx_, 1.45, ctz, GOLD, Enum.Material.Neon)
	for k = 0, 7 do
		local a = k / 8 * math.pi * 2
		local r = 0.36 - (k % 4) * 0.06
		ball(
			"TreeLight",
			0.05,
			ctx_ + math.cos(a) * r,
			0.5 + (k % 4) * 0.25,
			ctz + math.sin(a) * r,
			if k % 2 == 0 then GOLD else SVC_RED,
			Enum.Material.Neon
		)
	end
	-- wall clock over the desk
	local clock = quiet(cyl("Clock", 0.05, 0.4, at(hx - T - 0.025, 2.2, -0.2), DARK, Enum.Material.SmoothPlastic))
	clock.CastShadow = false
	quiet(cyl("ClockFace", 0.06, 0.34, at(hx - T - 0.03, 2.2, -0.2), WHITE, Enum.Material.SmoothPlastic))
	quiet(box("ClockHand", hx - T - 0.07, hx - T - 0.06, 2.2, 2.34, -0.21, -0.19, DARK))
	quiet(box("ClockHand", hx - T - 0.07, hx - T - 0.06, 2.19, 2.21, -0.2, -0.1, DARK))
	-- framed team photos on the left wall above the filing cabinets
	for k = 0, 1 do
		local pz = -hz + 0.25 + k * 0.6
		quiet(box("PhotoFrame", -hx + T, -hx + T + 0.03, 1.55, 2.0, pz, pz + 0.5, DARK, Enum.Material.Wood))
		quiet(
			box(
				"Photo",
				-hx + T + 0.03,
				-hx + T + 0.04,
				1.6,
				1.95,
				pz + 0.05,
				pz + 0.45,
				if k == 0 then Color3.fromRGB(70, 140, 70) else Color3.fromRGB(150, 60, 60)
			)
		)
	end

	-- ═══ the door: a hinged leaf in the corridor wall, opened by the runtime ═══
	local door = Geo.model(parent, "BoardRoomDoor")
	local wallZ = hz + 0.125 -- middle of the brick wall between room and corridor
	local hinge = at(doorX - doorHalf + 0.03, 0, wallZ)
	local leafW, leafH = doorHalf * 2 - 0.06, doorTop - 0.04
	local leaf = part(
		door,
		"DoorLeaf",
		Vector3.new(leafW * S, leafH * S, 0.05 * S),
		hinge * CFrame.new(leafW / 2 * S, leafH / 2 * S, 0),
		Color3.fromRGB(150, 110, 75),
		Enum.Material.Wood
	)
	for _, side in { -1, 1 } do
		local h = quiet(
			part(
				door,
				"DoorHandle",
				Vector3.new(0.14 * S, 0.04 * S, 0.04 * S),
				leaf.CFrame * CFrame.new((leafW / 2 - 0.12) * S, -0.05 * S, side * 0.05 * S),
				Color3.fromRGB(205, 208, 212),
				Enum.Material.Metal
			)
		)
		h.CastShadow = false
	end
	-- red name plate on the corridor side of the leaf
	local nameplate = quiet(
		part(
			door,
			"DoorPlate",
			Vector3.new((leafW - 0.2) * S, 0.22 * S, 0.01 * S),
			leaf.CFrame * CFrame.new(0, 0.55 * S, 0.031 * S),
			SVC_RED,
			Enum.Material.SmoothPlastic
		)
	)
	Geo.label(nameplate, Enum.NormalId.Back, "WEDSTRIJD-\nSECRETARIAAT", WHITE, Enum.Font.GothamBlack, 60)
	-- Christmas wreath on the door: the stored mesh, else a ring of balls
	local wreath = PropModels.place(
		door,
		"Wreath",
		leaf.CFrame * CFrame.new(0, -0.18 * S, 0.06 * S) * CFrame.Angles(0, math.pi, 0), -- bow side to the corridor
		{ height = 0.46 * S, shadow = false }
	)
	for k = 0, if wreath then -1 else 11 do
		local a = k / 12 * math.pi * 2
		local w = quiet(
			part(
				door,
				"Wreath",
				Vector3.new(0.1 * S, 0.1 * S, 0.1 * S),
				leaf.CFrame * CFrame.new(math.cos(a) * 0.17 * S, (0.05 + math.sin(a) * 0.17) * S, 0.06 * S),
				if k % 4 == 0 then SVC_RED else PINE,
				Enum.Material.Grass
			)
		)
		w.Shape = Enum.PartType.Ball
	end
	door.PrimaryPart = leaf
	door.WorldPivot = hinge
	door:SetAttribute("OpenAngle", 100) -- swings into the room
	CollectionService:AddTag(door, "OpenableDoor")
	return room
end

-- ── scoreboard beside the main pitch ──────────────────────────────────────

local function buildScoreboard(parent: Instance, opts: Options): (Model, Geo.Box)
	local sb = Geo.model(parent, "ModeScoreboard")
	local b = opts.pitchBox
	local farSide = -opts.clubSide
	local lz = farSide * (b.W / 2 + 7) -- metres from the pitch centre line, behind the far touchline
	local lx = -b.L / 4
	local baseCF = opts.pitchFrame * CFrame.new(lx * S, 0, lz * S)
	local towards = (opts.pitchFrame.Position - baseCF.Position) * Vector3.new(1, 0, 1)
	local face = CFrame.lookAt(baseCF.Position, baseCF.Position + towards.Unit) -- -Z (Front) faces the pitch
	local w, h, y0 = 7, 3.2, 3.2
	for _, side in { -1, 1 } do
		part(
			sb,
			"Post",
			Vector3.new(0.3 * S, (y0 + h) * S, 0.3 * S),
			face * CFrame.new(side * (w / 2 - 0.8) * S, (y0 + h) / 2 * S, 0.3 * S),
			DARK,
			Enum.Material.Metal
		)
	end
	part(
		sb,
		"Cabinet",
		Vector3.new(w * S, h * S, 0.5 * S),
		face * CFrame.new(0, (y0 + h / 2) * S, 0),
		DARK,
		Enum.Material.Metal
	)
	local top = part(
		sb,
		"Header",
		Vector3.new(w * S, 0.7 * S, 0.55 * S),
		face * CFrame.new(0, (y0 + h + 0.35) * S, 0),
		SVC_RED,
		Enum.Material.SmoothPlastic
	)
	Geo.label(top, Enum.NormalId.Front, "SVC '08", WHITE, Enum.Font.GothamBlack, 20)
	local display = part(
		sb,
		"ScoreboardDisplay",
		Vector3.new((w - 0.3) * S, (h - 0.3) * S, 0.05),
		face * CFrame.new(0, (y0 + h / 2) * S, -0.26 * S),
		Color3.fromRGB(10, 12, 20),
		Enum.Material.SmoothPlastic
	)
	display.CanCollide = false
	display:SetAttribute("ScreenFace", "Front")
	CollectionService:AddTag(display, "ModeScreen")
	-- string lights along the top
	for i = 0, 10 do
		local bulb = part(
			sb,
			"Bulb",
			Vector3.new(0.4, 0.4, 0.4),
			face * CFrame.new((-w / 2 + w * i / 10) * S, (y0 + h + 0.75) * S, -0.3 * S),
			if i % 2 == 0 then GOLD else SVC_RED,
			Enum.Material.Neon
		)
		bulb.Shape = Enum.PartType.Ball
		quiet(bulb)
	end
	local wp = face.Position
	return sb, { cx = wp.X / S, cy = -wp.Z / S, L = w + 2, W = 3, a = 0 }
end

-- Builds the office (needs Interior's "BoardRoom" marker under `clubhouse`) and the pitch scoreboard.
-- Returns blocker boxes (metres) so trees keep clear.
function ModeHub.Build(root: Instance, clubhouse: Instance, opts: Options): { Geo.Box }
	local hub = Geo.folder(root, "ModeHub")
	local blockers = {}
	local marker = clubhouse:FindFirstChild("BoardRoom", true)
	if marker and marker:IsA("BasePart") then
		buildOffice(hub, marker)
	else
		warn("ModeHub: BoardRoom marker not found, office skipped")
	end
	local _, box = buildScoreboard(hub, opts)
	table.insert(blockers, box)
	-- the canteen TV also shows the programme
	local screen = clubhouse:FindFirstChild("Canteen", true)
	local tv = screen and screen:FindFirstChild("Screen")
	if tv and tv:IsA("BasePart") then
		tv:SetAttribute("ScreenFace", "Right")
		CollectionService:AddTag(tv, "ModeScreen")
	end
	return blockers
end

return ModeHub
