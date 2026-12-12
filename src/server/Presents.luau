--!strict
-- Cadeautjesjacht: always-on present collecting all over the sports park (not a Modes entry, so it never blocks
-- a game mode).
--   * spots: at start the server samples the map with raycasts (outdoors from the sky down, indoors inside the
--     IndoorZones) and keeps floor spots with nothing solid above or around them, so presents never end up in
--     walls, trees, cars, ditches or on roofs
--   * spawning: the server alone creates presents (common / gold / one rare SVC-kerstpakket at a time), at a
--     steady rate up to a cap that grows a little with the player count
--   * collecting: a 10 Hz server loop checks each player's own position against the presents (pickup radius =
--     magnet upgrade). There is no client "I collected it" remote at all. Each present pays its value at once and
--     goes into the Kerstzak; a full sack stops collecting until it is emptied at the delivery ring under the
--     tree, which pays the sack's value again as a delivery bonus
--   * Rendier Rudolf (pet upgrade) fetches the nearest present near you every few seconds
-- Client effects (pop, sparkle, magnet fly-in) come from PresentEvent "pop".

local CollectionService = game:GetService("CollectionService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local Workspace = game:GetService("Workspace")

local Economy = require(script.Parent.Economy)
local Remotes = require(script.Parent.Remotes)
local Rendier = require(script.Parent.Rendier)
local Upgrades = require(script.Parent.Upgrades)
local ModeShared = require(ReplicatedStorage.Shared.ModeShared)
local PresentShared = require(ReplicatedStorage.Shared.PresentShared)

local Presents = {}

local TICK = 0.1
local BASE_CAP = 50 -- presents in the world with one player
local PER_PLAYER = 6
local MAX_CAP = 75
local SPAWN_INTERVAL = 2.2 -- seconds between spawns with one player (faster with more players)
local COMMON_LIFETIME = 8 * 60 -- unpicked presents move elsewhere after this, so none stay stuck forever
local PAKKET_LIFETIME = 4 * 60
local PAKKET_GAP = 4 * 60 -- at least this long between two kerstpakketten
local MIN_GAP = 22 -- studs between presents
local PLAYER_GAP = 18 -- don't pop a present right under someone's nose
local TELEPORT = 70 -- studs in one tick: a teleport/respawn, skip collecting for that tick
local VERTICAL = 7 -- studs of height difference allowed when picking up (floors are ~10 studs apart)
local FULL_NAG = 8 -- seconds between "your sack is full" toasts
local SAMPLES = 5000 -- outdoor sample points when building the spot list
local INDOOR_SAMPLES = 260
local HUB_FALLOFF = 650 -- studs: spots further from the tree are picked less often

type Tier = PresentShared.Tier
type Spot = { pos: Vector3, weight: number, busy: boolean }
type Present = { model: Model, pos: Vector3, tier: Tier, spot: Spot, born: number, reach: number }
type Sack = { count: number, value: number, nagAt: number, petAt: number, lastPos: Vector3? }

local spots: { Spot } = {}
local presents: { Present } = {}
local sacks: { [Player]: Sack } = {}
local presentFolder: Folder
local event: RemoteEvent
local modeEvent: RemoteEvent
local hub = Vector3.new(-333, 0, -249) -- the Christmas tree; replaced by the delivery ring once found
local deliveryRadius = 7.5
local lastPakket = -math.huge
local rng = Random.new()

local PALETTE = {
	{ Color3.fromRGB(220, 40, 50), Color3.fromRGB(255, 215, 80) },
	{ Color3.fromRGB(40, 150, 80), Color3.fromRGB(230, 40, 50) },
	{ Color3.fromRGB(60, 120, 230), Color3.fromRGB(250, 250, 255) },
	{ Color3.fromRGB(250, 250, 255), Color3.fromRGB(200, 16, 46) },
	{ Color3.fromRGB(150, 70, 200), Color3.fromRGB(255, 215, 80) },
}

-- ── spots ─────────────────────────────────────────────────────────────────

local function queryParams(): (RaycastParams, OverlapParams)
	local exclude = { presentFolder }
	local pets = Workspace:FindFirstChild("Huisdieren")
	if pets then
		table.insert(exclude, pets)
	end
	for _, p in Players:GetPlayers() do
		if p.Character then
			table.insert(exclude, p.Character)
		end
	end
	local rp = RaycastParams.new()
	rp.FilterType = Enum.RaycastFilterType.Exclude
	rp.FilterDescendantsInstances = exclude
	rp.RespectCanCollide = true
	rp.IgnoreWater = false
	local op = OverlapParams.new()
	op.FilterType = Enum.RaycastFilterType.Exclude
	op.FilterDescendantsInstances = exclude
	op.RespectCanCollide = true
	return rp, op
end

-- a floor point at (x, z) found by casting down from `top`; nil unless it is flat, low enough and has room
local function probe(
	x: number,
	z: number,
	top: number,
	maxFloor: number,
	rp: RaycastParams,
	op: OverlapParams
): Vector3?
	local hit = Workspace:Raycast(Vector3.new(x, top, z), Vector3.new(0, -(top + 30), 0), rp)
	if not hit or hit.Normal.Y < 0.85 or hit.Position.Y > maxFloor or hit.Position.Y < -6 then
		return nil
	end
	if hit.Instance == Workspace.Terrain and hit.Material == Enum.Material.Water then
		return nil
	end
	local floor = hit.Position
	local around =
		Workspace:GetPartBoundsInBox(CFrame.new(floor + Vector3.new(0, 2.8, 0)), Vector3.new(4.5, 4.6, 4.5), op)
	if #around > 0 then
		return nil
	end
	return floor
end

local function sampleRegion(): (Vector3, Vector3)
	local mn, mx = hub - Vector3.new(120, 0, 120), hub + Vector3.new(120, 0, 120)
	local map = Workspace:FindFirstChild("ClubMap")
	local pitches = map and map:FindFirstChild("Pitches")
	if pitches then
		for _, m in pitches:GetChildren() do
			local s = m:FindFirstChild("Surface")
			if s and s:IsA("BasePart") then
				for _, sx in { -0.5, 0.5 } do
					for _, sz in { -0.5, 0.5 } do
						local c = s.CFrame:PointToWorldSpace(Vector3.new(s.Size.X * sx, 0, s.Size.Z * sz))
						mn, mx = mn:Min(c), mx:Max(c)
					end
				end
			end
		end
	end
	local pad = Vector3.new(70, 0, 70) -- a strip of woods and paths around the pitches
	return mn - pad, mx + pad
end

local function addSpot(pos: Vector3)
	local d = Vector2.new(pos.X - hub.X, pos.Z - hub.Z).Magnitude
	table.insert(spots, { pos = pos, weight = math.clamp(1.25 - d / HUB_FALLOFF, 0.3, 1), busy = false })
end

local function findSpots()
	local started = os.clock()
	local rp, op = queryParams()
	local mn, mx = sampleRegion()
	local outdoor, indoor = 0, 0
	for i = 1, SAMPLES do
		local x = rng:NextNumber(mn.X, mx.X)
		local z = rng:NextNumber(mn.Z, mx.Z)
		local pos = probe(x, z, 160, 3, rp, op)
		if pos then
			addSpot(pos)
			outdoor += 1
		end
		if i % 150 == 0 then
			task.wait()
		end
	end
	-- canteen, corridor and the upstairs rooms: sample inside each zone, below its ceiling
	local map = Workspace:FindFirstChild("ClubMap")
	if map then
		for _, d in map:GetDescendants() do
			if d:IsA("BasePart") and d:GetAttribute("Indoor") == true then
				local cf, size = d.CFrame, d.Size
				local bottom = cf.Position.Y - size.Y / 2
				for i = 1, INDOOR_SAMPLES do
					local lp = Vector3.new(
						rng:NextNumber(-0.5, 0.5) * size.X,
						size.Y / 2 - 0.4,
						rng:NextNumber(-0.5, 0.5) * size.Z
					)
					local w = cf:PointToWorldSpace(lp)
					local pos = probe(w.X, w.Z, w.Y, bottom + 1.6, rp, op)
					if pos and pos.Y > bottom - 1.5 then
						addSpot(pos)
						indoor += 1
					end
					if i % 100 == 0 then
						task.wait()
					end
				end
			end
		end
	end
	print(
		string.format(
			"Cadeautjesjacht: %d present spots (%d outdoors, %d indoors) in %.1fs",
			#spots,
			outdoor,
			indoor,
			os.clock() - started
		)
	)
end

-- ── present models ────────────────────────────────────────────────────────

local function boxPart(m: Model, name: string, size: Vector3, cf: CFrame, color: Color3, mat: Enum.Material?): Part
	local p = Instance.new("Part")
	p.Name = name
	p.Size = size
	p.CFrame = cf
	p.Color = color
	p.Material = mat or Enum.Material.SmoothPlastic
	p.TopSurface = Enum.SurfaceType.Smooth
	p.BottomSurface = Enum.SurfaceType.Smooth
	p.Anchored = true
	p.CanCollide = false
	p.CanQuery = false
	p.CanTouch = false
	p.CastShadow = name == "Box"
	p.Parent = m
	return p
end

local function wrap(m: Model, size: Vector3, cf: CFrame, color: Color3, ribbon: Color3, mat: Enum.Material?)
	local box = boxPart(m, "Box", size, cf, color, mat)
	m.PrimaryPart = box
	local r = math.max(0.25, size.X * 0.12)
	boxPart(m, "Ribbon", Vector3.new(size.X + 0.06, size.Y + 0.06, r), cf, ribbon)
	boxPart(m, "Ribbon", Vector3.new(r, size.Y + 0.06, size.Z + 0.06), cf, ribbon)
	local bow = size.X * 0.32
	for _, a in { 45, -45 } do
		boxPart(
			m,
			"Bow",
			Vector3.new(bow, bow * 0.7, bow * 0.35),
			cf * CFrame.new(0, size.Y / 2 + bow * 0.3, 0) * CFrame.Angles(0, math.rad(a), math.rad(28)),
			ribbon
		)
	end
	return box
end

local function sparkles(parent: BasePart, color: Color3, rate: number, size: number)
	local e = Instance.new("ParticleEmitter")
	e.Texture = "rbxasset://textures/particles/sparkles_main.dds"
	e.Rate = rate
	e.Lifetime = NumberRange.new(0.8, 1.4)
	e.Speed = NumberRange.new(1, 2.5)
	e.SpreadAngle = Vector2.new(180, 180)
	e.Size = NumberSequence.new(size, 0)
	e.Color = ColorSequence.new(color)
	e.LightEmission = 1
	e.Parent = parent
end

local function makeModel(tier: Tier, floor: Vector3): (Model, Vector3, number)
	local m = Instance.new("Model")
	m.Name = tier.name
	m:SetAttribute("Tier", tier.id)
	local yaw = CFrame.Angles(0, rng:NextNumber(0, math.pi * 2), 0)
	local centre: Vector3
	local reach: number
	if tier.id == "pakket" then
		local size = Vector3.new(5, 4, 5)
		centre = floor + Vector3.new(0, size.Y / 2 + 0.3, 0)
		local box = wrap(m, size, CFrame.new(centre) * yaw, tier.color, Color3.fromRGB(250, 250, 255))
		for _, face in { Enum.NormalId.Front, Enum.NormalId.Back, Enum.NormalId.Left, Enum.NormalId.Right } do
			local gui = Instance.new("SurfaceGui")
			gui.Face = face
			gui.SizingMode = Enum.SurfaceGuiSizingMode.PixelsPerStud
			gui.PixelsPerStud = 30
			gui.Parent = box
			local t = Instance.new("TextLabel")
			t.Size = UDim2.fromScale(1, 0.5)
			t.Position = UDim2.fromScale(0, 0.06)
			t.BackgroundTransparency = 1
			t.Font = Enum.Font.GothamBlack
			t.TextScaled = true
			t.TextColor3 = Color3.fromRGB(255, 215, 80)
			t.Text = "SVC '08"
			t.Parent = gui
		end
		sparkles(box, Color3.fromRGB(255, 215, 80), 14, 0.9)
		local light = Instance.new("PointLight")
		light.Color = Color3.fromRGB(255, 200, 120)
		light.Range = 16
		light.Brightness = 2
		light.Parent = box
		-- golden light beam into the sky so everyone can find it
		local beam = boxPart(
			m,
			"Beacon",
			Vector3.new(1.4, 160, 1.4),
			CFrame.new(centre + Vector3.new(0, 82, 0)),
			Color3.fromRGB(255, 210, 80),
			Enum.Material.Neon
		)
		beam.Transparency = 0.45
		local bb = Instance.new("BillboardGui")
		bb.Size = UDim2.fromOffset(200, 46)
		bb.StudsOffsetWorldSpace = Vector3.new(0, 6, 0)
		bb.AlwaysOnTop = true
		bb.MaxDistance = 1500
		bb.Parent = box
		local t = Instance.new("TextLabel")
		t.Size = UDim2.fromScale(1, 1)
		t.BackgroundColor3 = tier.color
		t.TextColor3 = Color3.new(1, 1, 1)
		t.Font = Enum.Font.GothamBlack
		t.TextScaled = true
		t.Text = "🎁 SVC-kerstpakket!"
		t.Parent = bb
		local corner = Instance.new("UICorner")
		corner.CornerRadius = UDim.new(1, 0)
		corner.Parent = t
		reach = 3
		m.ModelStreamingMode = Enum.ModelStreamingMode.Persistent
	elseif tier.id == "goud" then
		local size = Vector3.new(2.6, 2.3, 2.6)
		centre = floor + Vector3.new(0, size.Y / 2 + 0.6, 0)
		local box =
			wrap(m, size, CFrame.new(centre) * yaw, tier.color, Color3.fromRGB(200, 16, 46), Enum.Material.Metal)
		box.Reflectance = 0.3
		sparkles(box, Color3.fromRGB(255, 240, 150), 8, 0.6)
		local light = Instance.new("PointLight")
		light.Color = tier.color
		light.Range = 10
		light.Brightness = 1.5
		light.Parent = box
		reach = 1.5
	else
		local s = rng:NextNumber(1.7, 2.3)
		local size = Vector3.new(s, s * rng:NextNumber(0.75, 1.1), s)
		centre = floor + Vector3.new(0, size.Y / 2 + 0.5, 0)
		local colors = PALETTE[rng:NextInteger(1, #PALETTE)]
		wrap(m, size, CFrame.new(centre) * yaw, colors[1], colors[2])
		reach = 1
	end
	if tier.id ~= "pakket" then
		m.ModelStreamingMode = Enum.ModelStreamingMode.Atomic
	end
	CollectionService:AddTag(m, PresentShared.PRESENT_TAG)
	m.Parent = presentFolder
	return m, centre, reach
end

-- ── spawning ──────────────────────────────────────────────────────────────

local function cap(): number
	return math.min(MAX_CAP, BASE_CAP + PER_PLAYER * math.max(0, #Players:GetPlayers() - 1))
end

local function pickTier(now: number): Tier
	local hasPakket = false
	for _, pr in presents do
		if pr.tier.id == "pakket" then
			hasPakket = true
		end
	end
	local total = 0
	for _, t in PresentShared.TIERS do
		total += t.weight
	end
	local roll = rng:NextNumber(0, total)
	for _, t in PresentShared.TIERS do
		roll -= t.weight
		if roll <= 0 then
			if t.id == "pakket" and (hasPakket or now - lastPakket < PAKKET_GAP) then
				return PresentShared.TIERS[2]
			end
			return t
		end
	end
	return PresentShared.TIERS[1]
end

local function playerPositions(): { Vector3 }
	local list = {}
	for _, p in Players:GetPlayers() do
		local char = p.Character
		local hrp = char and char:FindFirstChild("HumanoidRootPart")
		if hrp and hrp:IsA("BasePart") then
			table.insert(list, hrp.Position)
		end
	end
	return list
end

local function pickSpot(): Spot?
	if #spots == 0 then
		return nil
	end
	local others = playerPositions()
	for _ = 1, 40 do
		local s = spots[rng:NextInteger(1, #spots)]
		if s.busy or rng:NextNumber() > s.weight then
			continue
		end
		local ok = true
		for _, pr in presents do
			if (pr.pos - s.pos).Magnitude < MIN_GAP then
				ok = false
				break
			end
		end
		if ok then
			for _, pp in others do
				if (pp - s.pos).Magnitude < PLAYER_GAP then
					ok = false
					break
				end
			end
		end
		if ok then
			return s
		end
	end
	return nil
end

local function spawnOne(now: number)
	local spot = pickSpot()
	if not spot then
		return
	end
	local tier = pickTier(now)
	local model, centre, reach = makeModel(tier, spot.pos)
	spot.busy = true
	table.insert(presents, { model = model, pos = centre, tier = tier, spot = spot, born = now, reach = reach })
	if tier.id == "pakket" then
		lastPakket = now
		event:FireAllClients("pakket", { pos = centre })
	end
end

local function removeAt(i: number)
	local pr = table.remove(presents, i)
	if pr then
		pr.spot.busy = false
		pr.model:Destroy()
	end
end

-- ── sack + collecting ─────────────────────────────────────────────────────

local function tell(p: Player, text: string)
	modeEvent:FireClient(p, "tell", { text = text })
end

local function mirrorSack(p: Player, sack: Sack)
	p:SetAttribute("KerstzakAantal", sack.count)
	p:SetAttribute("KerstzakMax", PresentShared.sackSize(Upgrades.level(p, "zak")))
	p:SetAttribute("KerstzakWaarde", sack.value)
end

-- returns the coins earned (0 when it could not be taken)
local function collect(p: Player, sack: Sack, index: number, via: string, now: number): number
	local pr = presents[index]
	local max = PresentShared.sackSize(Upgrades.level(p, "zak"))
	if pr.tier.id ~= "pakket" and sack.count >= max then
		if now >= sack.nagAt then
			sack.nagAt = now + FULL_NAG
			tell(p, "Je Kerstzak is vol! Breng hem naar de kerstboom 🎄")
			event:FireClient(p, "full", {})
		end
		return 0
	end
	local value = PresentShared.presentValue(pr.tier.value, Upgrades.stars(p))
	sack.count += 1
	sack.value += value
	event:FireAllClients("pop", { pos = pr.pos, tier = pr.tier.id, userId = p.UserId, via = via, value = value })
	if pr.tier.id == "pakket" then
		event:FireAllClients("pakketFound", { name = p.DisplayName, userId = p.UserId })
	end
	removeAt(index)
	return value
end

local function rootOf(p: Player): (BasePart?, Humanoid?)
	local char = p.Character
	local hrp = char and char:FindFirstChild("HumanoidRootPart")
	local hum = char and char:FindFirstChildOfClass("Humanoid")
	if hrp and hrp:IsA("BasePart") and hum and hum.Health > 0 then
		return hrp, hum
	end
	return nil, nil
end

local function flatDist(a: Vector3, b: Vector3): number
	local dx, dz = a.X - b.X, a.Z - b.Z
	return math.sqrt(dx * dx + dz * dz)
end

local function tickPlayer(p: Player, sack: Sack, now: number)
	local hrp = rootOf(p)
	if not hrp or p:GetAttribute(ModeShared.PAUSE_EXTRAS) then -- a game mode (e.g. Verstoppertje) has the player
		sack.lastPos = nil
		return
	end
	local pos = hrp.Position
	local last = sack.lastPos
	sack.lastPos = pos
	if last and (pos - last).Magnitude > TELEPORT then
		return
	end
	local earned, best = 0, "Cadeautje!"
	-- own pickups within the magnet radius
	local radius = PresentShared.pickupRadius(Upgrades.level(p, "magneet"))
	for i = #presents, 1, -1 do
		local pr = presents[i]
		if math.abs(pr.pos.Y - pos.Y) <= VERTICAL + pr.reach and flatDist(pr.pos, pos) <= radius + pr.reach then
			local tierName = pr.tier.name
			local got = collect(p, sack, i, "zelf", now)
			if got > 0 then
				earned += got
				best = if pr.tier.id ~= "klein" then tierName .. "!" else best
			end
		end
	end
	-- Rendier Rudolf fetches the nearest present around you
	local petLevel = Upgrades.level(p, "rendier")
	if petLevel > 0 and now >= sack.petAt then
		sack.petAt = now + PresentShared.petInterval(petLevel)
		local petRadius = PresentShared.petRadius(petLevel)
		local bestI, bestD = nil, math.huge
		for i, pr in presents do
			local d = flatDist(pr.pos, pos)
			if d <= petRadius and d < bestD and math.abs(pr.pos.Y - pos.Y) <= VERTICAL + 3 then
				bestI, bestD = i, d
			end
		end
		if bestI then
			local got = collect(p, sack, bestI, "rendier", now)
			if got > 0 then
				earned += got
				best = "Rudolf vond een cadeautje!"
			end
		end
	end
	if earned > 0 then
		Economy.add(p, earned, best)
		mirrorSack(p, sack)
	end
	-- emptying the sack at the delivery ring
	if sack.count > 0 and flatDist(pos, hub) <= deliveryRadius + 2 and math.abs(pos.Y - hub.Y) < 10 then
		local bonus = sack.value
		local count = sack.count
		sack.count, sack.value = 0, 0
		mirrorSack(p, sack)
		Economy.add(p, bonus, "Kerstzak bezorgd! 🎄")
		event:FireClient(p, "delivered", { count = count, bonus = bonus })
	end
end

-- ── start ─────────────────────────────────────────────────────────────────

local function onPlayerAdded(p: Player)
	local sack: Sack = { count = 0, value = 0, nagAt = 0, petAt = 0, lastPos = nil }
	sacks[p] = sack
	mirrorSack(p, sack)
	Rendier.set(p, Upgrades.level(p, "rendier"))
end

local function locateDelivery()
	local map = Workspace:WaitForChild("ClubMap", 30)
	local spot = map and map:WaitForChild(PresentShared.DELIVERY_NAME, 30)
	local zone = spot and spot:WaitForChild("Zone", 10)
	if zone and zone:IsA("BasePart") then
		hub = zone.Position
		deliveryRadius = tonumber(zone:GetAttribute("Radius")) or deliveryRadius
	else
		warn("Cadeautjesjacht: Bezorgplek not found in ClubMap; rebuild the map. Delivering at the tree for now.")
		local tree = map and map:FindFirstChild("ChristmasTree")
		if tree and tree:IsA("Model") then
			hub = tree:GetPivot().Position
			deliveryRadius = 16
		end
	end
end

function Presents.Start()
	event = Remotes.event(PresentShared.EVENT)
	modeEvent = Remotes.event("ModeEvent")
	local old = Workspace:FindFirstChild(PresentShared.PRESENT_FOLDER)
	if old then
		old:Destroy()
	end
	presentFolder = Instance.new("Folder")
	presentFolder.Name = PresentShared.PRESENT_FOLDER
	presentFolder.Parent = Workspace

	Rendier.Start()
	Upgrades.changed:Connect(function(p: Player, id: string)
		local sack = sacks[p]
		if id == "zak" and sack then
			mirrorSack(p, sack)
		elseif id == "rendier" then
			Rendier.set(p, Upgrades.level(p, "rendier"))
		end
	end)
	Players.PlayerAdded:Connect(onPlayerAdded)
	Players.PlayerRemoving:Connect(function(p)
		sacks[p] = nil
	end)
	for _, p in Players:GetPlayers() do
		onPlayerAdded(p)
	end

	task.spawn(function()
		locateDelivery()
		findSpots()
		if #spots == 0 then
			warn("Cadeautjesjacht: no present spots found; is the map built?")
			return
		end
		local now = os.clock()
		for _ = 1, cap() do
			spawnOne(now)
		end
		local acc, spawnAcc = 0, 0
		RunService.Heartbeat:Connect(function(dt)
			acc += dt
			spawnAcc += dt
			if acc < TICK then
				return
			end
			acc = 0
			local t = os.clock()
			for p, sack in sacks do
				if p.Parent then
					tickPlayer(p, sack, t)
				end
			end
			-- steady respawn, quicker with more players
			local interval = SPAWN_INTERVAL / math.max(1, #Players:GetPlayers() * 0.7)
			if spawnAcc >= interval then
				spawnAcc = 0
				if #presents < cap() then
					spawnOne(t)
				end
				-- recycle one stale present (unreachable spots don't keep a present forever)
				for i, pr in presents do
					local life = if pr.tier.id == "pakket" then PAKKET_LIFETIME else COMMON_LIFETIME
					if t - pr.born > life then
						removeAt(i)
						break
					end
				end
			end
		end)
	end)
end

return Presents
