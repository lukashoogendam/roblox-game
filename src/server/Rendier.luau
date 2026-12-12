--!strict
-- Rendier Rudolf: the Cadeautjesjacht pet, a little reindeer with a glowing red nose and an SVC scarf, built
-- from parts. It trots beside its owner with AlignPosition/AlignOrientation (physics owned by the owner's client
-- for smooth movement). It is cosmetic: the actual fetching is decided by Server.Presents from the owner's
-- position, so moving the pet does nothing for an exploiter.
--   Rendier.set(player, level)   0 removes the pet; >0 builds (or rescales) it

local Players = game:GetService("Players")
local Workspace = game:GetService("Workspace")

local Rendier = {}

local FUR = Color3.fromRGB(135, 88, 52)
local FUR_LIGHT = Color3.fromRGB(205, 170, 130)
local ANTLER = Color3.fromRGB(225, 205, 170)
local RED = Color3.fromRGB(200, 16, 46)
local WHITE = Color3.fromRGB(248, 248, 250)
local DARK = Color3.fromRGB(25, 25, 30)

local folder: Folder? = nil
local pets: { [Player]: { model: Model, level: number } } = {}
local levels: { [Player]: number } = {}

local function getFolder(): Folder
	if folder and folder.Parent then
		return folder
	end
	local f = Instance.new("Folder")
	f.Name = "Huisdieren"
	f.Parent = Workspace
	folder = f
	return f
end

local function piece(m: Model, body: BasePart?, name: string, size: Vector3, cf: CFrame, color: Color3): Part
	local p = Instance.new("Part")
	p.Name = name
	p.Size = size
	p.CFrame = cf
	p.Color = color
	p.Material = Enum.Material.SmoothPlastic
	p.TopSurface = Enum.SurfaceType.Smooth
	p.BottomSurface = Enum.SurfaceType.Smooth
	p.CanCollide = false
	p.CanQuery = false
	p.CanTouch = false
	p.CastShadow = name == "Body"
	p.Anchored = false
	if body then
		p.Massless = true
		local w = Instance.new("WeldConstraint")
		w.Part0 = body
		w.Part1 = p
		w.Parent = p
	end
	p.Parent = m
	return p
end

local function build(p: Player, level: number): Model
	local m = Instance.new("Model")
	m.Name = "Rudolf_" .. p.UserId
	local o = CFrame.new(0, 2, 0) -- built at the origin, moved next to the owner afterwards
	local body = piece(m, nil, "Body", Vector3.new(1.8, 1.4, 3.0), o, FUR)
	m.PrimaryPart = body
	piece(m, body, "Belly", Vector3.new(1.5, 0.3, 2.4), o * CFrame.new(0, -0.62, 0), FUR_LIGHT)
	piece(
		m,
		body,
		"Neck",
		Vector3.new(0.8, 1.2, 0.8),
		o * CFrame.new(0, 0.85, -1.25) * CFrame.Angles(math.rad(-20), 0, 0),
		FUR
	)
	local head = o * CFrame.new(0, 1.55, -1.65)
	piece(m, body, "Head", Vector3.new(1.1, 1.0, 1.3), head, FUR)
	piece(m, body, "Snout", Vector3.new(0.8, 0.6, 0.6), head * CFrame.new(0, -0.15, -0.8), FUR_LIGHT)
	local nose = piece(m, body, "Nose", Vector3.new(0.45, 0.45, 0.45), head * CFrame.new(0, -0.05, -1.15), RED)
	nose.Shape = Enum.PartType.Ball
	nose.Material = Enum.Material.Neon
	local glow = Instance.new("PointLight")
	glow.Color = RED
	glow.Range = 6
	glow.Brightness = 1.5
	glow.Parent = nose
	for _, side in { -1, 1 } do
		local eye =
			piece(m, body, "Eye", Vector3.new(0.18, 0.18, 0.18), head * CFrame.new(side * 0.3, 0.2, -0.62), DARK)
		eye.Shape = Enum.PartType.Ball
		piece(
			m,
			body,
			"Ear",
			Vector3.new(0.5, 0.18, 0.3),
			head * CFrame.new(side * 0.7, 0.3, 0.1) * CFrame.Angles(0, 0, side * math.rad(25)),
			FUR
		)
		-- antlers: a stem with two tines
		local stem = head * CFrame.new(side * 0.35, 0.95, 0.1) * CFrame.Angles(0, 0, side * math.rad(-20))
		piece(m, body, "Antler", Vector3.new(0.16, 1.0, 0.16), stem, ANTLER)
		piece(
			m,
			body,
			"Antler",
			Vector3.new(0.14, 0.55, 0.14),
			stem * CFrame.new(side * 0.2, 0.25, 0) * CFrame.Angles(0, 0, side * math.rad(-55)),
			ANTLER
		)
		piece(
			m,
			body,
			"Antler",
			Vector3.new(0.14, 0.45, 0.14),
			stem * CFrame.new(-side * 0.15, 0.4, 0) * CFrame.Angles(0, 0, side * math.rad(40)),
			ANTLER
		)
		for _, fz in { -1, 1 } do
			piece(m, body, "Leg", Vector3.new(0.35, 1.3, 0.35), o * CFrame.new(side * 0.6, -1.25, fz * 1.05), FUR)
			piece(m, body, "Hoof", Vector3.new(0.38, 0.2, 0.38), o * CFrame.new(side * 0.6, -1.95, fz * 1.05), DARK)
		end
	end
	local tail = piece(m, body, "Tail", Vector3.new(0.35, 0.35, 0.35), o * CFrame.new(0, 0.45, 1.55), WHITE)
	tail.Shape = Enum.PartType.Ball
	-- SVC scarf
	piece(m, body, "Scarf", Vector3.new(1.0, 0.35, 1.0), o * CFrame.new(0, 1.05, -1.3), RED)
	piece(m, body, "ScarfEnd", Vector3.new(0.3, 0.8, 0.12), o * CFrame.new(0.3, 0.7, -1.82), RED)
	piece(m, body, "ScarfStripe", Vector3.new(0.32, 0.14, 0.14), o * CFrame.new(0.3, 0.5, -1.82), WHITE)

	local bbPart = body
	local bb = Instance.new("BillboardGui")
	bb.Name = "NameTag"
	bb.Size = UDim2.fromOffset(110, 26)
	bb.StudsOffsetWorldSpace = Vector3.new(0, 3.6, 0)
	bb.MaxDistance = 70
	bb.Parent = bbPart
	local t = Instance.new("TextLabel")
	t.Name = "Label"
	t.Size = UDim2.fromScale(1, 1)
	t.BackgroundTransparency = 1
	t.Font = Enum.Font.GothamBlack
	t.TextScaled = true
	t.TextColor3 = WHITE
	t.Text = "🦌 Rudolf  ⭐" .. level
	t.Parent = bb
	local st = Instance.new("UIStroke")
	st.Color = RED
	st.Thickness = 2
	st.Parent = t

	m:ScaleTo(0.8 + 0.08 * level)
	return m
end

local function remove(p: Player)
	local pet = pets[p]
	if pet then
		pet.model:Destroy()
		pets[p] = nil
	end
	local char = p.Character
	local hrp = char and char:FindFirstChild("HumanoidRootPart")
	local att = hrp and hrp:FindFirstChild("RendierVolg")
	if att then
		att:Destroy()
	end
end

local function spawnPet(p: Player)
	remove(p)
	local level = levels[p] or 0
	local char = p.Character
	local hrp = char and char:FindFirstChild("HumanoidRootPart")
	if level <= 0 or not (hrp and hrp:IsA("BasePart")) then
		return
	end
	local m = build(p, level)
	local body = m.PrimaryPart :: BasePart
	local follow = Instance.new("Attachment")
	follow.Name = "RendierVolg"
	follow.CFrame = CFrame.new(3.5, -1.3, 2.5)
	follow.Parent = hrp
	local a0 = Instance.new("Attachment")
	a0.Parent = body
	local ap = Instance.new("AlignPosition")
	ap.Attachment0 = a0
	ap.Attachment1 = follow
	ap.Responsiveness = 18
	ap.MaxForce = 1e6
	ap.MaxVelocity = 90
	ap.Parent = body
	local ao = Instance.new("AlignOrientation")
	ao.Attachment0 = a0
	ao.Attachment1 = follow
	ao.Responsiveness = 12
	ao.MaxTorque = 1e6
	ao.Parent = body
	m:PivotTo(hrp.CFrame * CFrame.new(3.5, -1.3, 2.5))
	m.ModelStreamingMode = Enum.ModelStreamingMode.Atomic
	m.Parent = getFolder()
	pcall(function()
		m:AddPersistentPlayer(p)
	end)
	pcall(function()
		body:SetNetworkOwner(p)
	end)
	pets[p] = { model = m, level = level }
end

function Rendier.set(p: Player, level: number)
	local old = levels[p] or 0
	levels[p] = level
	if level ~= old or not pets[p] then
		spawnPet(p)
	end
end

function Rendier.Start()
	local function watch(p: Player)
		p.CharacterAdded:Connect(function(char)
			char:WaitForChild("HumanoidRootPart", 10)
			if p.Parent then
				spawnPet(p)
			end
		end)
		p.CharacterRemoving:Connect(function()
			remove(p)
		end)
	end
	Players.PlayerAdded:Connect(watch)
	for _, p in Players:GetPlayers() do
		watch(p)
	end
	Players.PlayerRemoving:Connect(function(p)
		remove(p)
		levels[p] = nil
	end)
	-- catch-up: if the pet got stuck far away (teleport, seat, streaming), put it back by its owner
	task.spawn(function()
		while true do
			task.wait(1)
			for p, pet in pets do
				local char = p.Character
				local hrp = char and char:FindFirstChild("HumanoidRootPart")
				local body = pet.model.PrimaryPart
				if hrp and hrp:IsA("BasePart") and body then
					if (body.Position - hrp.Position).Magnitude > 60 then
						pet.model:PivotTo(hrp.CFrame * CFrame.new(3.5, -1.3, 2.5))
					end
				end
			end
		end
	end)
end

return Rendier
