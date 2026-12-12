--!strict
-- Golden champion statue on a dark granite pedestal at the car-park entry: a young footballer raising a
-- trophy cup, the other fist clenched, one foot on a ball. Uses the generated mesh stored (outside Rojo) at
-- ServerStorage.Assets.ChampionStatue when present, else a stylised blocky figure. Plaque text comes from
-- Personal (optional).

local Geo = require(script.Parent.Geo)
local Props = require(script.Parent.Props)

local S = Geo.S
local part = Geo.part

local Statue = {}

local GOLD = Color3.fromRGB(212, 175, 55)
local GOLD_DARK = Color3.fromRGB(150, 116, 30)
local GRANITE = Color3.fromRGB(28, 28, 32)
local BRASS = Color3.fromRGB(186, 152, 78)
local PLAQUE_TEXT = Color3.fromRGB(40, 30, 12)
local PEDESTAL_H = 1.6 * S -- studs
local FIGURE_H = 9.5 -- studs, ball to trophy lid

local function finish(p: BasePart, reflectance: number)
	p.Reflectance = reflectance
	p.CastShadow = true
end

local function gold(parent: Instance, name: string, size: Vector3, cf: CFrame, shape: Enum.PartType?): Part
	local p = part(parent, name, size, cf, GOLD, Enum.Material.Metal)
	if shape then
		p.Shape = shape
	end
	finish(p, 0.3)
	return p
end

-- a limb segment from a to b (object space of `base`)
local function limb(parent: Instance, name: string, base: CFrame, a: Vector3, b: Vector3, w: number, d: number)
	local mid = (a + b) / 2
	local len = (b - a).Magnitude
	local cf = CFrame.lookAt(mid, b) * CFrame.Angles(math.pi / 2, 0, 0) -- local Y along the limb
	return gold(parent, name, Vector3.new(w, len + w * 0.5, d), base * cf)
end

-- stylised blocky figure, feet at base (local -Z faces the viewer, +X is the figure's right)
local function blockyFigure(m: Model, base: CFrame)
	local v = Vector3.new
	-- football under the right foot
	gold(m, "Ball", v(1.7, 1.7, 1.7), base * CFrame.new(0.95, 0.85, -0.7), Enum.PartType.Ball)
	-- left (standing) leg
	gold(m, "LeftBoot", v(0.8, 0.5, 1.2), base * CFrame.new(-0.55, 0.25, -0.15))
	limb(m, "LeftShin", base, v(-0.55, 0.5, 0), v(-0.55, 2.0, 0), 0.7, 0.75)
	limb(m, "LeftThigh", base, v(-0.55, 2.0, 0), v(-0.5, 3.7, 0), 0.8, 0.85)
	-- right leg: thigh forward, shin down to the ball
	limb(m, "RightThigh", base, v(0.5, 3.7, 0), v(0.8, 2.8, -1.1), 0.8, 0.85)
	limb(m, "RightShin", base, v(0.8, 2.8, -1.1), v(0.95, 1.95, -0.75), 0.7, 0.75)
	gold(m, "RightBoot", v(0.8, 0.5, 1.2), base * CFrame.new(0.95, 1.85, -0.85) * CFrame.Angles(math.rad(10), 0, 0))
	-- shorts with the number 8
	local shorts = gold(m, "Shorts", v(2.0, 1.1, 1.15), base * CFrame.new(0, 3.75, 0))
	local gui = Instance.new("SurfaceGui")
	gui.Face = Enum.NormalId.Front
	gui.SizingMode = Enum.SurfaceGuiSizingMode.PixelsPerStud
	gui.PixelsPerStud = 50
	gui.Parent = shorts
	local num = Instance.new("TextLabel")
	num.BackgroundTransparency = 1
	num.Position = UDim2.fromScale(0.08, 0.15)
	num.Size = UDim2.fromScale(0.3, 0.75)
	num.Text = "8"
	num.TextScaled = true
	num.Font = Enum.Font.GothamBlack
	num.TextColor3 = GOLD_DARK
	num.Parent = gui
	-- shirt + club badge, sleeves
	local shirt = gold(m, "Shirt", v(2.1, 2.1, 1.2), base * CFrame.new(0, 5.35, 0))
	part(m, "Badge", v(0.45, 0.5, 0.05), shirt.CFrame * CFrame.new(-0.55, 0.45, -0.62), GOLD_DARK, Enum.Material.Metal).Reflectance =
		0.3
	gold(m, "Collar", v(0.9, 0.2, 0.9), base * CFrame.new(0, 6.45, 0))
	gold(m, "Neck", v(0.55, 0.4, 0.55), base * CFrame.new(0, 6.6, 0))
	-- head (generic, stylised) with short hair cap
	gold(m, "Head", v(1.45, 1.45, 1.45), base * CFrame.new(0, 7.4, 0), Enum.PartType.Ball)
	gold(m, "Hair", v(1.35, 0.45, 1.3), base * CFrame.new(0, 7.95, 0.08))
	-- right arm raised, trophy above the hand
	local rs, re, rh = v(1.2, 6.1, 0), v(1.65, 7.4, -0.1), v(1.75, 8.6, -0.1)
	limb(m, "RightUpperArm", base, rs, re, 0.6, 0.6)
	limb(m, "RightForearm", base, re, rh, 0.5, 0.5)
	gold(m, "RightHand", v(0.6, 0.6, 0.6), base * CFrame.new(rh), Enum.PartType.Ball)
	local cup = base * CFrame.new(rh + v(0, 0.3, 0))
	local up = CFrame.Angles(0, 0, math.pi / 2) -- cylinders along Y
	gold(m, "CupStem", v(1.0, 0.25, 0.25), cup * CFrame.new(0, 0.35, 0) * up, Enum.PartType.Cylinder)
	gold(m, "CupFoot", v(0.2, 0.7, 0.7), cup * CFrame.new(0, -0.15, 0) * up, Enum.PartType.Cylinder)
	gold(m, "CupKnop", v(0.4, 0.4, 0.4), cup * CFrame.new(0, 0.85, 0), Enum.PartType.Ball)
	gold(m, "CupBowl", v(1.3, 1.25, 1.25), cup * CFrame.new(0, 1.65, 0) * up, Enum.PartType.Cylinder)
	gold(m, "CupBottom", v(1.0, 1.0, 1.0), cup * CFrame.new(0, 1.05, 0), Enum.PartType.Ball)
	gold(m, "CupRim", v(0.15, 1.45, 1.45), cup * CFrame.new(0, 2.32, 0) * up, Enum.PartType.Cylinder)
	gold(m, "CupLid", v(0.5, 0.5, 0.5), cup * CFrame.new(0, 2.6, 0), Enum.PartType.Ball)
	for _, sx in { -1, 1 } do
		-- two loop handles: top bar, outer bar, bottom bar
		gold(m, "Handle", v(0.55, 0.15, 0.15), cup * CFrame.new(sx * 0.85, 2.05, 0))
		gold(m, "Handle", v(0.15, 0.9, 0.15), cup * CFrame.new(sx * 1.1, 1.65, 0))
		gold(m, "Handle", v(0.45, 0.15, 0.15), cup * CFrame.new(sx * 0.85, 1.25, 0))
	end
	-- left arm flexed, fist up in a cheer
	local ls, le, lh = v(-1.2, 6.1, 0), v(-2.05, 5.6, -0.25), v(-2.0, 6.9, -0.35)
	limb(m, "LeftUpperArm", base, ls, le, 0.6, 0.6)
	limb(m, "LeftForearm", base, le, lh, 0.5, 0.5)
	gold(m, "LeftFist", v(0.65, 0.65, 0.65), base * CFrame.new(lh + Vector3.new(0, 0.2, 0)), Enum.PartType.Ball)
end

-- the stored generated statue, scaled so its height is FIGURE_H and its base stands on `base`
local function meshFigure(m: Model, base: CFrame): boolean
	local ss = game:GetService("ServerStorage")
	local assets = ss:FindFirstChild("Assets")
	local src = assets and assets:FindFirstChild("ChampionStatue")
	if not src then
		return false
	end
	local fig: Model
	if src:IsA("Model") then
		fig = src:Clone()
	else
		fig = Instance.new("Model")
		src:Clone().Parent = fig
	end
	fig.Name = "Figure"
	local _, size = fig:GetBoundingBox()
	if size.Y > 0 then
		fig:ScaleTo(fig:GetScale() * FIGURE_H / size.Y)
	end
	local yaw = fig:GetAttribute("YawDeg")
	local turn = CFrame.Angles(0, math.rad(if type(yaw) == "number" then yaw else 0), 0)
	-- orient the pivot like the pedestal, then move the bounding box bottom-centre onto the top
	fig:PivotTo(base * turn)
	local cf2, size2 = fig:GetBoundingBox()
	local dy = base.Y - (cf2.Y - size2.Y / 2)
	local dxz = base.Position - cf2.Position
	fig:PivotTo(fig:GetPivot() + Vector3.new(dxz.X, dy, dxz.Z))
	for _, d in fig:GetDescendants() do
		if d:IsA("BasePart") then
			d.Anchored = true
			d.Color = GOLD
			d.Material = Enum.Material.Metal
			d.Reflectance = 0.3
			if d:IsA("MeshPart") then
				d.TextureID = ""
			end
		elseif d:IsA("SurfaceAppearance") or d:IsA("Decal") or d:IsA("Texture") then
			d:Destroy()
		end
	end
	fig.Parent = m
	return true
end

-- statue at map point (x, y) metres, facing direction (dx, dy). Returns "mesh" or "blocky".
function Statue.Build(parent: Instance, x: number, y: number, dx: number, dy: number, plaque: { string }?): string
	local m = Geo.model(parent, "ChampionStatue")
	local base = Props.facing(x, y, 0, dx, dy)
	-- stepped granite pedestal: base slab, step, block, cap
	local function granite(name: string, w: number, h: number, y0: number): Part
		local p =
			part(m, name, Vector3.new(w, h, w), base * CFrame.new(0, y0 + h / 2, 0), GRANITE, Enum.Material.Marble)
		finish(p, 0.12)
		return p
	end
	granite("Plinth", 6.4, 0.6, 0)
	granite("Step", 5.4, 0.6, 0.6)
	local block = granite("Block", 4.4, PEDESTAL_H - 1.8, 1.2)
	granite("Cap", 4.9, 0.6, PEDESTAL_H - 0.6)
	-- brass plaque on the front of the block
	local lines = plaque or { "KAMPIOEN", "SVC '08" }
	local plate = part(
		m,
		"Plaque",
		Vector3.new(3.4, 1.9, 0.08),
		block.CFrame * CFrame.new(0, 0.05, -block.Size.Z / 2 - 0.04),
		BRASS,
		Enum.Material.Metal
	)
	finish(plate, 0.2)
	local gui = Instance.new("SurfaceGui")
	gui.Face = Enum.NormalId.Front
	gui.SizingMode = Enum.SurfaceGuiSizingMode.PixelsPerStud
	gui.PixelsPerStud = 90
	gui.LightInfluence = 0.8
	gui.Parent = plate
	local n = #lines
	for i, line in lines do
		local t = Instance.new("TextLabel")
		t.BackgroundTransparency = 1
		local h = 0.8 / n
		t.Position = UDim2.fromScale(0.06, 0.1 + (i - 1) * h)
		t.Size = UDim2.fromScale(0.88, h * (if i == n and n > 2 then 0.7 else 0.92))
		t.Text = line
		t.TextScaled = true
		t.Font = Enum.Font.Merriweather
		t.TextColor3 = PLAQUE_TEXT
		t.Parent = gui
	end
	-- the figure
	local top = base * CFrame.new(0, PEDESTAL_H, 0)
	local kind = "mesh"
	if not meshFigure(m, top) then
		kind = "blocky"
		local fig = Geo.model(m, "Figure")
		blockyFigure(fig, top * CFrame.new(-0.3, 0, 0.3))
	end
	-- warm uplight from a small ground fitting in front
	local fitting = part(
		m,
		"Uplight",
		Vector3.new(0.6, 0.3, 0.6),
		CFrame.lookAt((base * CFrame.new(0, 0.15, -5)).Position, (top * CFrame.new(0, 4, 0)).Position),
		Color3.fromRGB(40, 40, 44),
		Enum.Material.Metal
	)
	fitting.CanCollide = false
	local light = Instance.new("SpotLight")
	light.Face = Enum.NormalId.Front
	light.Angle = 40
	light.Range = 18
	light.Brightness = 2.5
	light.Color = Color3.fromRGB(255, 220, 160)
	light.Shadows = false
	light.Parent = fitting
	-- a few slow gold sparkles around the figure
	local aura = part(
		m,
		"Sparkles",
		Vector3.new(4, FIGURE_H, 3),
		top * CFrame.new(0, FIGURE_H / 2, 0),
		GOLD,
		Enum.Material.SmoothPlastic
	)
	aura.Transparency = 1
	aura.CanCollide = false
	aura.CanQuery = false
	aura.CanTouch = false
	aura.CastShadow = false
	local pe = Instance.new("ParticleEmitter")
	pe.Shape = Enum.ParticleEmitterShape.Box
	pe.Color = ColorSequence.new(Color3.fromRGB(255, 215, 90))
	pe.LightEmission = 0.8
	pe.Size = NumberSequence.new({
		NumberSequenceKeypoint.new(0, 0),
		NumberSequenceKeypoint.new(0.5, 0.18),
		NumberSequenceKeypoint.new(1, 0),
	})
	pe.Transparency = NumberSequence.new(0.2)
	pe.Lifetime = NumberRange.new(1.5, 2.5)
	pe.Rate = 5
	pe.Speed = NumberRange.new(0.2, 0.6)
	pe.SpreadAngle = Vector2.new(180, 180)
	pe.Texture = "rbxasset://textures/particles/sparkles_main.dds"
	pe.Parent = aura
	return kind
end

return Statue
