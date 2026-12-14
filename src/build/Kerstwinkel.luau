--!strict
-- Cadeautjesjacht scenery by the Christmas tree:
--   * "Bezorgplek": a red-and-white delivery ring on the snow where you empty your Kerstzak, with a signpost and
--     a big open sack. Named part Bezorgplek.Zone (attribute Radius, studs) is read by Server.Presents.
--   * "Kerstwinkel": a festive market stall with a striped roof, string lights and a snowman shopkeeper.
--     Named part Kerstwinkel.PromptPoint gets the shop ProximityPrompt from Server.Upgrades.
-- Only geometry here; the names match Shared.PresentShared (SHOP_NAME, DELIVERY_NAME, PROMPT_POINT).

local Geo = require(script.Parent.Geo)
local Props = require(script.Parent.Props)

local part = Geo.part

local Kerstwinkel = {}

local RED = Color3.fromRGB(200, 16, 46)
local WHITE = Color3.fromRGB(248, 248, 250)
local NAVY = Color3.fromRGB(20, 28, 56)
local GOLD = Color3.fromRGB(255, 200, 60)
local WOOD = Color3.fromRGB(150, 100, 60)
local WOOD_DARK = Color3.fromRGB(105, 70, 45)
local GREEN = Color3.fromRGB(34, 100, 60)
local SACK = Color3.fromRGB(140, 95, 55)
local BULBS = {
	Color3.fromRGB(255, 60, 60),
	Color3.fromRGB(255, 210, 60),
	Color3.fromRGB(80, 170, 255),
	Color3.fromRGB(90, 220, 110),
}

local function deco(p: BasePart): BasePart
	p.CanCollide = false
	p.CanQuery = false
	p.CastShadow = false
	return p
end

local function ball(parent: Instance, name: string, d: number, cf: CFrame, color: Color3, mat: Enum.Material?): Part
	local p = part(parent, name, Vector3.new(d, d, d), cf, color, mat)
	p.Shape = Enum.PartType.Ball
	return p
end

-- a cylinder lying flat (axis up) of diameter d and height h, centred at cf
local function disc(parent: Instance, name: string, d: number, h: number, cf: CFrame, color: Color3): Part
	local p = part(parent, name, Vector3.new(h, d, d), cf * CFrame.Angles(0, 0, math.rad(90)), color)
	p.Shape = Enum.PartType.Cylinder
	return p
end

-- small wrapped box with a ribbon cross and a bow
local function present(parent: Instance, size: Vector3, cf: CFrame, color: Color3, ribbon: Color3)
	local box = part(parent, "Present", size, cf, color)
	local r = 0.22
	deco(part(parent, "Ribbon", Vector3.new(size.X + 0.04, size.Y + 0.04, r), cf, ribbon))
	deco(part(parent, "Ribbon", Vector3.new(r, size.Y + 0.04, size.Z + 0.04), cf, ribbon))
	for _, a in { 45, -45 } do
		deco(
			part(
				parent,
				"Bow",
				Vector3.new(0.5, 0.35, 0.2),
				cf * CFrame.new(0, size.Y / 2 + 0.18, 0) * CFrame.Angles(0, math.rad(a), math.rad(25)),
				ribbon
			)
		)
	end
	return box
end

local function snowman(parent: Instance, cf: CFrame)
	local m = Geo.model(parent, "Sneeuwman")
	ball(m, "Bottom", 3.2, cf * CFrame.new(0, 1.6, 0), WHITE, Enum.Material.Snow)
	ball(m, "Middle", 2.4, cf * CFrame.new(0, 3.9, 0), WHITE, Enum.Material.Snow)
	ball(m, "Head", 1.8, cf * CFrame.new(0, 5.7, 0), WHITE, Enum.Material.Snow)
	local nose =
		deco(part(m, "Nose", Vector3.new(0.3, 0.3, 0.9), cf * CFrame.new(0, 5.7, -1.2), Color3.fromRGB(255, 130, 30)))
	nose.Shape = Enum.PartType.Wedge
	for _, side in { -1, 1 } do
		deco(ball(m, "Eye", 0.25, cf * CFrame.new(side * 0.35, 6.0, -0.82), NAVY))
	end
	-- SVC scarf, red with a white stripe
	deco(disc(m, "Scarf", 2.0, 0.45, cf * CFrame.new(0, 4.85, 0), RED))
	deco(part(m, "ScarfEnd", Vector3.new(0.5, 1.2, 0.15), cf * CFrame.new(0.5, 4.3, -1.0), RED))
	deco(part(m, "ScarfStripe", Vector3.new(0.52, 0.18, 0.17), cf * CFrame.new(0.5, 4.05, -1.0), WHITE))
	-- top hat
	deco(disc(m, "HatBrim", 1.9, 0.15, cf * CFrame.new(0, 6.5, 0), NAVY))
	deco(disc(m, "Hat", 1.2, 1.1, cf * CFrame.new(0, 7.1, 0), NAVY))
	deco(disc(m, "HatBand", 1.24, 0.22, cf * CFrame.new(0, 6.75, 0), RED))
end

-- ── delivery spot ─────────────────────────────────────────────────────────

local function buildDelivery(root: Instance, x: number, y: number, dx: number, dy: number, treeDist: number): Model
	local m = Geo.model(root, "Bezorgplek")
	local base = Props.facing(x, y, 0, -dx, -dy) -- -Z towards the tree
	local radius = 7.5
	local zone = disc(m, "Zone", radius * 2, 0.3, base * CFrame.new(0, 0.2, 0), RED)
	zone.Material = Enum.Material.SmoothPlastic
	zone.CanCollide = false
	zone:SetAttribute("Radius", radius)
	local inner = deco(disc(m, "Inner", radius * 2 - 2.2, 0.32, base * CFrame.new(0, 0.2, 0), WHITE))
	inner.Material = Enum.Material.SmoothPlastic
	-- candy-cane dashes on the red ring
	for i = 0, 15 do
		local a = i / 16 * math.pi * 2
		deco(
			part(
				m,
				"Dash",
				Vector3.new(1.2, 0.34, 0.5),
				base * CFrame.Angles(0, a, 0) * CFrame.new(0, 0.2, -(radius - 0.55)),
				WHITE
			)
		)
	end
	local centre = deco(disc(m, "Centre", 4, 0.36, base * CFrame.new(0, 0.2, 0), GOLD))
	centre.Material = Enum.Material.Neon
	-- a Top-face SurfaceGui runs its width along the part's Z axis: turn the part a quarter so the text runs
	-- across the ring and reads upright for someone walking up from the tree
	local floorText = deco(
		part(
			m,
			"FloorText",
			Vector3.new(3, 0.37, 9),
			base * CFrame.new(0, 0.2, 4.4) * CFrame.Angles(0, math.rad(90), 0),
			WHITE
		)
	)
	floorText.Transparency = 1
	Geo.label(floorText, Enum.NormalId.Top, "ZAK HIER LEGEN", RED, Enum.Font.GothamBlack, 30)

	local sparkle = Instance.new("ParticleEmitter")
	sparkle.Texture = "rbxasset://textures/particles/sparkles_main.dds"
	sparkle.Rate = 6
	sparkle.Lifetime = NumberRange.new(1.2, 2)
	sparkle.Speed = NumberRange.new(1.5, 3)
	sparkle.EmissionDirection = Enum.NormalId.Right -- the cylinder's axis points up
	sparkle.SpreadAngle = Vector2.new(25, 25)
	sparkle.Size = NumberSequence.new(0.5, 0)
	sparkle.Color = ColorSequence.new(GOLD)
	sparkle.LightEmission = 1
	sparkle.Parent = centre

	-- signpost at the side of the ring, its board turned square to the tree (where everyone walks up from)
	local postPos = (base * CFrame.new(radius + 2.5, 0, 0)).Position
	local treePos = (base * CFrame.new(0, 0, -treeDist)).Position
	local postCF = CFrame.lookAt(postPos, Vector3.new(treePos.X, postPos.Y, treePos.Z))
	part(m, "Post", Vector3.new(0.5, 9, 0.5), postCF * CFrame.new(0, 4.5, 0), WOOD_DARK, Enum.Material.Wood)
	local board = part(m, "Sign", Vector3.new(7, 3.4, 0.3), postCF * CFrame.new(0, 7.6, 0), NAVY)
	local stripe = deco(part(m, "SignTrim", Vector3.new(7.3, 3.7, 0.25), postCF * CFrame.new(0, 7.6, 0.06), RED))
	stripe.CastShadow = false
	for _, face in { Enum.NormalId.Front, Enum.NormalId.Back } do
		Geo.label(board, face, "🎁 Kerstzak\ninleveren", WHITE, Enum.Font.GothamBlack, 40)
	end
	deco(part(m, "SignSnow", Vector3.new(7.2, 0.35, 0.6), postCF * CFrame.new(0, 9.45, 0), WHITE, Enum.Material.Snow))

	-- big open sack full of presents on the other side
	local sackCF = base * CFrame.new(-(radius + 2.8), 0, 0.5)
	local sack = ball(m, "Sack", 4.4, sackCF * CFrame.new(0, 2.0, 0), SACK, Enum.Material.Fabric)
	sack.Size = Vector3.new(4.4, 4.2, 4.4)
	deco(disc(m, "SackRim", 3.2, 0.5, sackCF * CFrame.new(0, 3.9, 0), Color3.fromRGB(120, 80, 45)))
	present(m, Vector3.new(1.4, 1.4, 1.4), sackCF * CFrame.new(-0.5, 4.3, 0.2) * CFrame.Angles(0, 0.4, 0.2), RED, GOLD)
	present(
		m,
		Vector3.new(1.2, 1.0, 1.2),
		sackCF * CFrame.new(0.7, 4.2, -0.3) * CFrame.Angles(0, -0.3, -0.2),
		GREEN,
		RED
	)
	present(m, Vector3.new(1.0, 1.3, 1.0), sackCF * CFrame.new(0.1, 4.5, 0.8) * CFrame.Angles(0.2, 0.9, 0), GOLD, RED)

	-- floating marker so you can find the spot from across the car park
	local bbPart = deco(part(m, "Marker", Vector3.new(1, 1, 1), base * CFrame.new(0, 13, 0), WHITE))
	bbPart.Transparency = 1
	local bb = Instance.new("BillboardGui")
	bb.Size = UDim2.fromOffset(210, 54)
	bb.MaxDistance = 260
	bb.LightInfluence = 0
	bb.Parent = bbPart
	local tag = Instance.new("TextLabel")
	tag.Size = UDim2.fromScale(1, 1)
	tag.BackgroundColor3 = RED
	tag.TextColor3 = WHITE
	tag.Font = Enum.Font.GothamBlack
	tag.TextScaled = true
	tag.Text = "🎄 Kerstzak inleveren"
	tag.Parent = bb
	local corner = Instance.new("UICorner")
	corner.CornerRadius = UDim.new(1, 0)
	corner.Parent = tag
	local pad = Instance.new("UIPadding")
	pad.PaddingLeft = UDim.new(0, 12)
	pad.PaddingRight = UDim.new(0, 12)
	pad.PaddingTop = UDim.new(0, 6)
	pad.PaddingBottom = UDim.new(0, 6)
	pad.Parent = tag
	local stroke = Instance.new("UIStroke")
	stroke.Color = WHITE
	stroke.Thickness = 3
	stroke.ApplyStrokeMode = Enum.ApplyStrokeMode.Border
	stroke.Parent = tag
	return m
end

-- ── market stall ──────────────────────────────────────────────────────────

local function buildStall(root: Instance, x: number, y: number, dx: number, dy: number): Model
	local m = Geo.model(root, "Kerstwinkel")
	local base = Props.facing(x, y, 0, -dx, -dy) -- -Z (front, counter) towards the tree
	local W, D = 15, 8.4
	local counterH = 3.4
	local backH, frontH = 11.5, 9.2

	part(m, "Floor", Vector3.new(W, 0.4, D), base * CFrame.new(0, 0.2, 0), WOOD_DARK, Enum.Material.WoodPlanks)
	-- counter: red front with white planks, light wooden top
	part(
		m,
		"Counter",
		Vector3.new(W - 1.2, counterH, 1.2),
		base * CFrame.new(0, 0.4 + counterH / 2, -D / 2 + 0.9),
		RED,
		Enum.Material.WoodPlanks
	)
	for i = -2, 2 do
		deco(
			part(
				m,
				"CounterStripe",
				Vector3.new(0.5, counterH - 0.4, 0.1),
				base * CFrame.new(i * 2.8, 0.4 + counterH / 2, -D / 2 + 0.27),
				WHITE
			)
		)
	end
	part(
		m,
		"CounterTop",
		Vector3.new(W - 0.6, 0.3, 2.2),
		base * CFrame.new(0, 0.4 + counterH + 0.15, -D / 2 + 1.0),
		WOOD,
		Enum.Material.Wood
	)
	-- posts and walls
	for _, sx in { -1, 1 } do
		for _, sz in { -1, 1 } do
			local h = if sz < 0 then frontH else backH
			part(
				m,
				"Post",
				Vector3.new(0.6, h, 0.6),
				base * CFrame.new(sx * (W / 2 - 0.3), h / 2, sz * (D / 2 - 0.3)),
				WOOD,
				Enum.Material.Wood
			)
		end
		part(
			m,
			"SideWall",
			Vector3.new(0.3, counterH, D - 1.2),
			base * CFrame.new(sx * (W / 2 - 0.3), 0.4 + counterH / 2, 0),
			GREEN,
			Enum.Material.WoodPlanks
		)
	end
	part(
		m,
		"BackWall",
		Vector3.new(W - 0.6, backH - 0.4, 0.3),
		base * CFrame.new(0, 0.4 + (backH - 0.4) / 2, D / 2 - 0.3),
		GREEN,
		Enum.Material.WoodPlanks
	)
	-- shelves with presents on the back wall
	for row = 0, 1 do
		local sy = 4.6 + row * 2.6
		part(m, "Shelf", Vector3.new(W - 2, 0.25, 1.2), base * CFrame.new(0, sy, D / 2 - 1.0), WOOD, Enum.Material.Wood)
		for i = -2, 2 do
			local c = BULBS[(i + row * 2) % #BULBS + 1]
			present(
				m,
				Vector3.new(1.3, 1.1 + (i % 2) * 0.4, 1.0),
				base * CFrame.new(i * 2.4 + row * 0.6, sy + 0.7 + (i % 2) * 0.2, D / 2 - 1.0),
				c,
				if c == BULBS[2] then RED else WHITE
			)
		end
	end
	-- presents and a mini tree on the counter
	local top = 0.4 + counterH + 0.3
	present(m, Vector3.new(1.6, 1.2, 1.4), base * CFrame.new(-4.5, top + 0.6, -D / 2 + 1.0), RED, GOLD)
	present(m, Vector3.new(1.2, 1.6, 1.2), base * CFrame.new(-2.6, top + 0.8, -D / 2 + 1.1), GOLD, RED)
	local mini = base * CFrame.new(4.6, top, -D / 2 + 1.0)
	for i = 0, 2 do
		local w = 1.8 - i * 0.5
		deco(
			part(
				m,
				"MiniTree",
				Vector3.new(w, 0.8, w),
				mini * CFrame.new(0, 0.5 + i * 0.6, 0) * CFrame.Angles(0, math.rad(45 * i), 0),
				Color3.fromRGB(34, 86, 52),
				Enum.Material.Grass
			)
		)
	end
	deco(ball(m, "MiniStar", 0.5, mini * CFrame.new(0, 2.3, 0), GOLD, Enum.Material.Neon))

	-- striped roof sloping down towards the front
	local zBack, zFront = D / 2 + 0.6, -D / 2 - 1.6
	local yBack, yFront = backH + 0.2, frontH - 0.2
	local run, rise = zBack - zFront, yBack - yFront
	local len = math.sqrt(run * run + rise * rise)
	local tilt = -math.atan2(rise, run)
	local stripes = 8
	local sw = (W + 1.6) / stripes
	for i = 0, stripes - 1 do
		local sxp = -(W + 1.6) / 2 + sw * (i + 0.5)
		part(
			m,
			"Roof",
			Vector3.new(sw + 0.02, 0.4, len),
			base * CFrame.new(sxp, (yBack + yFront) / 2, (zBack + zFront) / 2) * CFrame.Angles(tilt, 0, 0),
			if i % 2 == 0 then RED else WHITE,
			Enum.Material.Fabric
		)
		-- scalloped valance along the front edge
		local v = deco(
			part(
				m,
				"Valance",
				Vector3.new(sw - 0.1, 0.9, 0.15),
				base * CFrame.new(sxp, yFront - 0.55, zFront + 0.1),
				if i % 2 == 0 then WHITE else RED,
				Enum.Material.Fabric
			)
		)
		v.CastShadow = false
	end
	deco(
		part(
			m,
			"RoofSnow",
			Vector3.new(W + 1.4, 0.25, len * 0.92),
			base * CFrame.new(0, (yBack + yFront) / 2 + 0.3, (zBack + zFront) / 2) * CFrame.Angles(tilt, 0, 0),
			WHITE,
			Enum.Material.Snow
		)
	).Transparency =
		0.35

	-- sign on the roof's front edge
	local sign = part(
		m,
		"Sign",
		Vector3.new(11, 2.6, 0.35),
		base * CFrame.new(0, yFront + 1.6, zFront + 0.9),
		NAVY,
		Enum.Material.SmoothPlastic
	)
	deco(part(m, "SignTrim", Vector3.new(11.4, 3.0, 0.3), base * CFrame.new(0, yFront + 1.6, zFront + 1.0), GOLD))
	Geo.label(sign, Enum.NormalId.Front, "🎄 KERSTWINKEL 🎄", WHITE, Enum.Font.GothamBlack, 40)
	Geo.label(sign, Enum.NormalId.Back, "KERSTWINKEL", WHITE, Enum.Font.GothamBlack, 40)

	-- string lights under the front edge
	for i = 0, 12 do
		local bx = -W / 2 + 0.4 + i * (W - 0.8) / 12
		deco(
			ball(
				m,
				"Bulb",
				0.45,
				base * CFrame.new(bx, yFront - 1.15 - (i % 2) * 0.25, zFront + 0.25),
				BULBS[i % #BULBS + 1],
				Enum.Material.Neon
			)
		)
	end
	local lamp = deco(
		ball(
			m,
			"Lantern",
			0.8,
			base * CFrame.new(0, frontH - 1.6, 0),
			Color3.fromRGB(255, 220, 150),
			Enum.Material.Neon
		)
	)
	local light = Instance.new("PointLight")
	light.Color = Color3.fromRGB(255, 210, 150)
	light.Range = 18
	light.Brightness = 1.6
	light.Parent = lamp

	snowman(m, base * CFrame.new(-1.2, 0.4, 0.6)) -- behind the counter, nose towards the customers

	local prompt = deco(part(m, "PromptPoint", Vector3.new(1, 1, 1), base * CFrame.new(0, 3.2, -D / 2 - 0.6), WHITE))
	prompt.Transparency = 1
	return m
end

-- Builds both by the tree at map (tx, ty), along the unit map direction (dx, dy) away from the tree:
-- the delivery ring 7 m out, the stall 13.5 m out, or `stall` = { dx, dy, metres } from the tree when given (front
-- towards the tree). Returns blocker boxes (metres) for the vegetation pass.
function Kerstwinkel.Build(
	root: Instance,
	tx: number,
	ty: number,
	dx: number,
	dy: number,
	stall: { number }?
): { Geo.Box }
	local px, py = tx + dx * 7, ty + dy * 7
	local sdx, sdy, sd = dx, dy, 13.5
	if stall then
		sdx, sdy, sd = stall[1], stall[2], stall[3]
	end
	local sx, sy = tx + sdx * sd, ty + sdy * sd
	buildDelivery(root, px, py, dx, dy, 7 * Geo.S)
	buildStall(root, sx, sy, sdx, sdy)
	local a = math.atan2(sdy, sdx)
	return {
		{ cx = px, cy = py, L = 6, W = 6, a = 0 },
		{ cx = sx, cy = sy, L = 4, W = 6.5, a = a },
	}
end

return Kerstwinkel
