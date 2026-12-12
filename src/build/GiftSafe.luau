--!strict
-- Festive steel gift safe under the Christmas tree: a hollow body with a red velvet lining, a hinged door with a
-- dial, a keypad and a handle wheel, wrapped in a red ribbon with a bow on top. Only the geometry is built here;
-- the server (Server.GiftSafe) adds the prompt and checks codes, the client (Client.GiftSafe) swings the door.
-- Named parts the scripts rely on: Door (Model, pivot = hinge axis), Body.PromptPoint, Body.CardStart.

local Geo = require(script.Parent.Geo)
local Props = require(script.Parent.Props)

local part = Geo.part

local GiftSafe = {}

local STEEL = Color3.fromRGB(62, 68, 76)
local STEEL_LIGHT = Color3.fromRGB(92, 99, 108)
local STEEL_DARK = Color3.fromRGB(34, 36, 40)
local BRASS = Color3.fromRGB(205, 165, 70)
local RIBBON = Color3.fromRGB(200, 16, 46)
local VELVET = Color3.fromRGB(120, 10, 28)

local W, H, D = 3.0, 3.4, 2.7 -- studs: body width, height, depth
local T = 0.3 -- wall thickness
local FEET = 0.25
local DOOR_T = 0.3

local function steel(parent: Instance, name: string, size: Vector3, cf: CFrame, color: Color3?): Part
	local p = part(parent, name, size, cf, color or STEEL, Enum.Material.Metal)
	p.Reflectance = 0.12
	return p
end

local function brass(parent: Instance, name: string, size: Vector3, cf: CFrame, shape: Enum.PartType?): Part
	local p = part(parent, name, size, cf, BRASS, Enum.Material.Metal)
	p.Reflectance = 0.25
	if shape then
		p.Shape = shape
	end
	return p
end

local function ribbon(parent: Instance, name: string, size: Vector3, cf: CFrame): Part
	local p = part(parent, name, size, cf, RIBBON, Enum.Material.Fabric)
	p.CanCollide = false
	return p
end

-- keypad face: a small green display over a 3x4 grid of keys
local function keypadGui(plate: BasePart)
	local gui = Instance.new("SurfaceGui")
	gui.Face = Enum.NormalId.Front
	gui.SizingMode = Enum.SurfaceGuiSizingMode.PixelsPerStud
	gui.PixelsPerStud = 120
	gui.LightInfluence = 0.5
	gui.Parent = plate
	local lcd = Instance.new("Frame")
	lcd.BackgroundColor3 = Color3.fromRGB(40, 90, 50)
	lcd.BorderSizePixel = 0
	lcd.Position = UDim2.fromScale(0.1, 0.06)
	lcd.Size = UDim2.fromScale(0.8, 0.16)
	lcd.Parent = gui
	local stars = Instance.new("TextLabel")
	stars.BackgroundTransparency = 1
	stars.Size = UDim2.fromScale(1, 1)
	stars.Text = "- - - -"
	stars.TextScaled = true
	stars.Font = Enum.Font.Code
	stars.TextColor3 = Color3.fromRGB(140, 255, 150)
	stars.Parent = lcd
	local grid = Instance.new("Frame")
	grid.BackgroundTransparency = 1
	grid.Position = UDim2.fromScale(0.1, 0.28)
	grid.Size = UDim2.fromScale(0.8, 0.68)
	grid.Parent = gui
	local layout = Instance.new("UIGridLayout")
	layout.CellSize = UDim2.fromScale(0.3, 0.22)
	layout.CellPadding = UDim2.fromScale(0.05, 0.04)
	layout.SortOrder = Enum.SortOrder.LayoutOrder
	layout.Parent = grid
	for i, k in { "1", "2", "3", "4", "5", "6", "7", "8", "9", "*", "0", "#" } do
		local key = Instance.new("TextLabel")
		key.LayoutOrder = i
		key.BackgroundColor3 = Color3.fromRGB(210, 212, 216)
		key.BorderSizePixel = 0
		key.Text = k
		key.TextScaled = true
		key.Font = Enum.Font.GothamBold
		key.TextColor3 = Color3.fromRGB(30, 30, 34)
		key.Parent = grid
		local corner = Instance.new("UICorner")
		corner.CornerRadius = UDim.new(0.2, 0)
		corner.Parent = key
	end
end

local function buildDoor(m: Model, base: CFrame): Model
	local door = Geo.model(m, "Door")
	local zc = -D / 2 - DOOR_T / 2 -- door slab centre
	local zf = -D / 2 - DOOR_T -- door front face
	local yc = FEET + H / 2
	local slab = steel(door, "Slab", Vector3.new(W - 0.1, H - 0.1, DOOR_T), base * CFrame.new(0, yc, zc))
	slab.Reflectance = 0.15
	steel(door, "Panel", Vector3.new(W - 0.7, H - 0.7, 0.06), base * CFrame.new(0, yc, zf - 0.03), STEEL_LIGHT)
	-- combination dial with a brass ring and a red marker
	local dialY = FEET + H * 0.7
	local face = CFrame.Angles(0, math.pi / 2, 0) -- cylinder axis (local X) along the door normal
	brass(
		door,
		"DialRing",
		Vector3.new(0.08, 1.05, 1.05),
		base * CFrame.new(-0.6, dialY, zf - 0.1) * face,
		Enum.PartType.Cylinder
	)
	steel(door, "Dial", Vector3.new(0.16, 0.85, 0.85), base * CFrame.new(-0.6, dialY, zf - 0.2) * face, STEEL_DARK).Shape =
		Enum.PartType.Cylinder
	brass(
		door,
		"DialKnob",
		Vector3.new(0.2, 0.35, 0.35),
		base * CFrame.new(-0.6, dialY, zf - 0.36) * face,
		Enum.PartType.Cylinder
	)
	local marker = part(
		door,
		"DialMarker",
		Vector3.new(0.06, 0.16, 0.04),
		base * CFrame.new(-0.6, dialY + 0.33, zf - 0.3),
		RIBBON,
		Enum.Material.Neon
	)
	marker.CanCollide = false
	for i = 0, 11 do
		local a = i * math.pi / 6
		local tick = brass(
			door,
			"DialTick",
			Vector3.new(0.03, if i % 3 == 0 then 0.1 else 0.06, 0.03),
			base * CFrame.new(-0.6, dialY, zf - 0.29) * CFrame.Angles(0, 0, a) * CFrame.new(0, 0.36, 0)
		)
		tick.CanCollide = false
	end
	-- keypad
	local pad =
		steel(door, "Keypad", Vector3.new(0.75, 1.0, 0.08), base * CFrame.new(0.65, dialY, zf - 0.04), STEEL_DARK)
	keypadGui(pad)
	-- handle wheel: hub and three spokes with ball ends
	local hubCF = base * CFrame.new(0, FEET + H * 0.4, zf - 0.15)
	brass(door, "Hub", Vector3.new(0.3, 0.4, 0.4), hubCF * face, Enum.PartType.Cylinder)
	for i = 0, 2 do
		local spoke = hubCF * CFrame.new(0, 0, -0.1) * CFrame.Angles(0, 0, i * 2 * math.pi / 3 + math.pi / 2)
		brass(door, "Spoke", Vector3.new(0.12, 0.6, 0.12), spoke * CFrame.new(0, 0.32, 0))
		brass(door, "SpokeEnd", Vector3.new(0.24, 0.24, 0.24), spoke * CFrame.new(0, 0.64, 0), Enum.PartType.Ball)
	end
	-- brass name plate
	local plate = brass(door, "Plate", Vector3.new(1.4, 0.35, 0.04), base * CFrame.new(0, FEET + 0.3, zf - 0.02))
	local label =
		Geo.label(plate, Enum.NormalId.Front, "SVC '08", Color3.fromRGB(60, 40, 10), Enum.Font.Merriweather, 80)
	label.Size = UDim2.fromScale(0.9, 0.8)
	label.Position = UDim2.fromScale(0.05, 0.1)
	-- pivot on the hinge axis (front edge of the right-hand side wall, seen from the front)
	door.WorldPivot = base * CFrame.new(W / 2 - 0.05, yc, zc)
	return door
end

-- safe at map point (x, y) metres, its door facing direction (dx, dy)
function GiftSafe.Build(parent: Instance, x: number, y: number, dx: number, dy: number): Model
	local m = Geo.model(parent, "GiftSafe")
	m.ModelStreamingMode = Enum.ModelStreamingMode.Persistent -- small, and the client animates it
	local base = Props.facing(x, y, 0, dx, dy)
	local yc = FEET + H / 2
	-- feet
	for _, sx in { -1, 1 } do
		for _, sz in { -1, 1 } do
			steel(
				m,
				"Foot",
				Vector3.new(0.45, FEET, 0.45),
				base * CFrame.new(sx * (W / 2 - 0.3), FEET / 2, sz * (D / 2 - 0.3)),
				STEEL_DARK
			)
		end
	end
	-- hollow body, open at the front
	local body = steel(m, "Body", Vector3.new(W, H, T), base * CFrame.new(0, yc, D / 2 - T / 2))
	for _, sx in { -1, 1 } do
		steel(m, "Side", Vector3.new(T, H, D - T), base * CFrame.new(sx * (W / 2 - T / 2), yc, -T / 2))
	end
	steel(m, "Top", Vector3.new(W - 2 * T, T, D - T), base * CFrame.new(0, FEET + H - T / 2, -T / 2))
	steel(m, "Bottom", Vector3.new(W - 2 * T, T, D - T), base * CFrame.new(0, FEET + T / 2, -T / 2))
	-- red velvet lining and a shelf
	local lining = part(
		m,
		"Lining",
		Vector3.new(W - 2 * T, H - 2 * T, 0.05),
		base * CFrame.new(0, yc, D / 2 - T - 0.03),
		VELVET,
		Enum.Material.Fabric
	)
	lining.CanCollide = false
	part(
		m,
		"Floor",
		Vector3.new(W - 2 * T, 0.05, D - T - 0.1),
		base * CFrame.new(0, FEET + T + 0.03, -T / 2),
		VELVET,
		Enum.Material.Fabric
	).CanCollide =
		false
	-- brass hinge barrels on the right-hand front edge (seen from the front)
	for _, hy in { FEET + 0.7, FEET + H - 0.7 } do
		brass(
			m,
			"Hinge",
			Vector3.new(0.7, 0.22, 0.22),
			base * CFrame.new(W / 2 + 0.03, hy, -D / 2 - DOOR_T / 2) * CFrame.Angles(0, 0, math.pi / 2),
			Enum.PartType.Cylinder
		)
	end
	buildDoor(m, base)
	-- ribbon: two bands crossing on the top and running down the sides and back, plus a bow
	local top = FEET + H
	ribbon(m, "RibbonTopX", Vector3.new(W + 0.04, 0.04, 0.45), base * CFrame.new(0, top + 0.02, 0.05))
	ribbon(m, "RibbonTopZ", Vector3.new(0.45, 0.04, D + 0.02), base * CFrame.new(0, top + 0.02, 0.01))
	for _, sx in { -1, 1 } do
		ribbon(m, "RibbonSide", Vector3.new(0.04, H, 0.45), base * CFrame.new(sx * (W / 2 + 0.02), yc, 0.05))
	end
	ribbon(m, "RibbonBack", Vector3.new(0.45, H, 0.04), base * CFrame.new(0, yc, D / 2 + 0.02))
	local bowCF = base * CFrame.new(0, top + 0.25, 0.05)
	ribbon(m, "BowKnot", Vector3.new(0.4, 0.4, 0.4), bowCF).Shape = Enum.PartType.Ball
	for _, sx in { -1, 1 } do
		local loop = ribbon(
			m,
			"BowLoop",
			Vector3.new(0.25, 0.9, 0.9),
			bowCF * CFrame.new(sx * 0.45, 0.2, 0) * CFrame.Angles(0, 0, sx * math.rad(-30))
		)
		loop.Shape = Enum.PartType.Cylinder
		ribbon(
			m,
			"BowTail",
			Vector3.new(0.18, 0.04, 0.8),
			bowCF * CFrame.new(sx * 0.25, -0.2, -0.45) * CFrame.Angles(0, sx * math.rad(25), 0)
		)
	end
	-- anchors for the scripts
	local prompt = Instance.new("Attachment")
	prompt.Name = "PromptPoint"
	prompt.Parent = body
	prompt.WorldCFrame = base * CFrame.new(0, yc, -D / 2 - 1)
	local cardStart = Instance.new("Attachment")
	cardStart.Name = "CardStart"
	cardStart.Parent = body
	cardStart.WorldCFrame = base * CFrame.new(0, yc, -0.1)
	m.PrimaryPart = body
	return m
end

return GiftSafe
