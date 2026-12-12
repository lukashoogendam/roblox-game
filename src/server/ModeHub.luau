--!strict
-- Runtime of the map-side mode hub (scenery from src/build/ModeHub.luau, found by CollectionService tags):
--   * draws the "Programma van vandaag" cards on the magnetic board (ModeBoard) from the mode catalog + votes
--   * shows the current mode, sign-up countdown and status on every ModeScreen (canteen TV, pitch scoreboard)
--   * makes OpenableDoor models (the Wedstrijdsecretariaat door) open and close with a ProximityPrompt
-- The board prompt itself is handled on the client (it opens the picker UI).

local CollectionService = game:GetService("CollectionService")
local HttpService = game:GetService("HttpService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local TweenService = game:GetService("TweenService")

local ModeShared = require(ReplicatedStorage.Shared.ModeShared)

local C = ModeShared.COLORS
local STATE = ModeShared.STATE

local ModeHub = {}

local stateFolder: Folder

local function attr(name: string): any
	return stateFolder:GetAttribute(name)
end

local function new(className: string, props: { [string]: any }, parent: Instance?): any
	local inst = Instance.new(className)
	for k, v in props do
		(inst :: any)[k] = v
	end
	if parent then
		inst.Parent = parent
	end
	return inst
end

local function corner(parent: Instance, r: number?)
	new("UICorner", { CornerRadius = if r then UDim.new(0, r) else UDim.new(0.12, 0) }, parent)
end

local function text(parent: Instance, props: { [string]: any }): TextLabel
	local base: { [string]: any } = {
		BackgroundTransparency = 1,
		TextScaled = true,
		TextWrapped = true,
		Font = Enum.Font.GothamBold,
		TextColor3 = C.ink,
	}
	for k, v in props do
		base[k] = v
	end
	return new("TextLabel", base, parent)
end

local function icon(parent: Instance, value: string, props: { [string]: any }): GuiObject
	if ModeShared.isImage(value) then
		local img =
			new("ImageLabel", { BackgroundTransparency = 1, Image = value, ScaleType = Enum.ScaleType.Fit }, parent)
		for k, v in props do
			(img :: any)[k] = v
		end
		return img
	end
	local t = text(parent, props)
	t.Text = value
	t.Font = Enum.Font.GothamBlack
	return t
end

local function decode(name: string): any
	local raw = attr(name)
	if type(raw) ~= "string" or raw == "" then
		return {}
	end
	local ok, res = pcall(HttpService.JSONDecode, HttpService, raw)
	return if ok then res else {}
end

local function surfaceGui(p: BasePart, name: string, width: number): SurfaceGui
	local old = p:FindFirstChild(name)
	if old then
		old:Destroy()
	end
	local face = p:GetAttribute("ScreenFace")
	local faceEnum = Enum.NormalId.Front
	if type(face) == "string" then
		local ok, e = pcall(function()
			return (Enum.NormalId :: any)[face]
		end)
		if ok and e then
			faceEnum = e
		end
	end
	local faceWidth = if faceEnum == Enum.NormalId.Left or faceEnum == Enum.NormalId.Right then p.Size.Z else p.Size.X
	return new("SurfaceGui", {
		Name = name,
		Face = faceEnum,
		SizingMode = Enum.SurfaceGuiSizingMode.PixelsPerStud,
		PixelsPerStud = width / faceWidth,
		LightInfluence = 0,
		Brightness = 1.4,
		ZOffset = 1,
		ClipsDescendants = true,
		MaxDistance = 400,
	}, p)
end

-- ── the magnetic board ────────────────────────────────────────────────────

local function boardCard(parent: Instance, i: number, entry: ModeShared.CatalogEntry?, votes: number, live: boolean)
	local card = new("Frame", {
		Name = "Card" .. i,
		BackgroundColor3 = if entry then C.paper else Color3.fromRGB(236, 236, 236),
		BackgroundTransparency = if entry then 0 else 0.3,
		Rotation = ((i * 37) % 7 - 3) * 0.6, -- slightly crooked, like a real magnetic card
	}, parent)
	corner(card, 10)
	new(
		"UIStroke",
		{ Color = if live then C.gold else Color3.fromRGB(200, 200, 200), Thickness = if live then 5 else 2 },
		card
	)
	-- magnet on top
	local magnet = new("Frame", {
		Size = UDim2.fromOffset(22, 22),
		Position = UDim2.new(0.5, -11, 0, -9),
		BackgroundColor3 = if i % 2 == 0 then C.navy else C.red,
		ZIndex = 3,
	}, card)
	corner(magnet, 11)
	if not entry then
		text(card, {
			Size = UDim2.fromScale(0.9, 0.5),
			Position = UDim2.fromScale(0.05, 0.25),
			Text = "Binnenkort...\n🎁",
			TextColor3 = C.grey,
			Font = Enum.Font.GothamBold,
		})
		return
	end
	local band = new("Frame", { Size = UDim2.fromScale(1, 0.36), BackgroundColor3 = C.red }, card)
	corner(band, 10)
	new("Frame", {
		Size = UDim2.fromScale(1, 0.3),
		Position = UDim2.fromScale(0, 0.7),
		BackgroundColor3 = C.red,
		BorderSizePixel = 0,
	}, band)
	icon(
		band,
		entry.icon,
		{ Size = UDim2.fromScale(0.3, 0.8), Position = UDim2.fromScale(0.03, 0.1), TextColor3 = C.white }
	)
	text(band, {
		Size = UDim2.fromScale(0.64, 0.8),
		Position = UDim2.fromScale(0.34, 0.1),
		Text = entry.name,
		TextColor3 = C.white,
		Font = Enum.Font.GothamBlack,
		TextXAlignment = Enum.TextXAlignment.Left,
	})
	text(card, {
		Size = UDim2.fromScale(0.9, 0.34),
		Position = UDim2.fromScale(0.05, 0.4),
		Text = entry.description,
		Font = Enum.Font.Gotham,
		TextXAlignment = Enum.TextXAlignment.Left,
	})
	local foot = "👥 " .. ModeShared.playersText(entry.minPlayers, entry.maxPlayers)
	if votes > 0 then
		foot ..= string.format("   🗳 %d %s", votes, if votes == 1 then "stem" else "stemmen")
	end
	text(card, {
		Size = UDim2.fromScale(0.9, 0.16),
		Position = UDim2.fromScale(0.05, 0.8),
		Text = foot,
		TextColor3 = C.navy,
		TextXAlignment = Enum.TextXAlignment.Left,
	})
	if live then
		local stamp = text(card, {
			Size = UDim2.fromScale(0.42, 0.2),
			Position = UDim2.fromScale(0.56, 0.62),
			Rotation = -12,
			Text = "NU!",
			TextColor3 = C.white,
			BackgroundTransparency = 0,
			BackgroundColor3 = C.green,
			Font = Enum.Font.GothamBlack,
			ZIndex = 4,
		})
		corner(stamp, 8)
	end
end

local function renderBoard(board: BasePart)
	local gui = surfaceGui(board, "Programma", 900)
	gui.Brightness = 1
	gui.LightInfluence = 0.4
	local catalog: { ModeShared.CatalogEntry } = decode("Catalog")
	local votes: { [string]: number } = decode("Votes")
	local liveId = if attr("State") ~= STATE.Lobby then attr("ModeId") else ""
	-- cards on the left ~73% of the board, under the header; the drawn tactics pitch is on the right
	local area = new("Frame", {
		BackgroundTransparency = 1,
		Size = UDim2.fromScale(0.72, 0.7),
		Position = UDim2.fromScale(0.02, 0.255),
	}, gui)
	local slots = math.clamp(math.ceil(#catalog / 3) * 3, 3, 6)
	local rows = slots // 3 -- one row of big cards, or two smaller rows once there are more than three modes
	new("UIGridLayout", {
		CellSize = UDim2.fromScale(0.31, if rows == 1 then 0.8 else 0.46),
		CellPadding = UDim2.fromScale(0.025, 0.07),
		HorizontalAlignment = Enum.HorizontalAlignment.Center,
		VerticalAlignment = Enum.VerticalAlignment.Center,
		SortOrder = Enum.SortOrder.LayoutOrder,
	}, area)
	for i = 1, slots do
		local e = catalog[i]
		boardCard(area, i, e, if e then votes[e.id] or 0 else 0, e ~= nil and e.id == liveId)
	end
	if #catalog > 6 then
		text(gui, {
			Size = UDim2.fromScale(0.3, 0.06),
			Position = UDim2.fromScale(0.43, 0.93),
			Text = string.format("+%d meer: kijk op het fluitje!", #catalog - 6),
			TextColor3 = C.navy,
		})
	end
end

-- ── screens (canteen TV, pitch scoreboard) ────────────────────────────────

type Screen = { part: BasePart, gui: SurfaceGui?, countdown: TextLabel?, status: TextLabel? }
local screens: { Screen } = {}

local function renderScreen(s: Screen)
	local p = s.part
	local st = attr("State")
	-- the TV keeps its normal programme in the lobby
	local isTv = p.Name == "Screen"
	for _, g in p:GetChildren() do
		if g:IsA("SurfaceGui") and g.Name ~= "ModeScreenGui" then
			g.Enabled = st == STATE.Lobby
		end
	end
	if st == STATE.Lobby and isTv then
		if s.gui then
			s.gui:Destroy()
		end
		s.gui, s.countdown, s.status = nil, nil, nil
		return
	end
	local gui = surfaceGui(p, "ModeScreenGui", 600)
	s.gui = gui
	local bg = new("Frame", { Size = UDim2.fromScale(1, 1), BackgroundColor3 = C.navy }, gui)
	new("UIGradient", {
		Color = ColorSequence.new(C.navyLight, C.navy),
		Rotation = 90,
	}, bg)
	if st == STATE.Lobby then
		text(bg, {
			Size = UDim2.fromScale(0.9, 0.42),
			Position = UDim2.fromScale(0.05, 0.08),
			Text = "SVC '08  ⚽  0 - 0",
			TextColor3 = C.white,
			Font = Enum.Font.GothamBlack,
		})
		text(bg, {
			Size = UDim2.fromScale(0.9, 0.3),
			Position = UDim2.fromScale(0.05, 0.6),
			Text = "🎄 Kies een spel in het Wedstrijdsecretariaat!",
			TextColor3 = C.gold,
		})
		s.countdown, s.status = nil, nil
		return
	end
	local stateColor = if st == STATE.Signup then C.red elseif st == STATE.Running then C.green else C.gold
	local bar = new("Frame", { Size = UDim2.fromScale(1, 0.2), BackgroundColor3 = stateColor }, bg)
	text(bar, {
		Size = UDim2.fromScale(0.96, 0.8),
		Position = UDim2.fromScale(0.02, 0.1),
		Text = if st == STATE.Signup then "INSCHRIJVEN" elseif st == STATE.Running then "BEZIG" else "UITSLAG",
		TextColor3 = if st == STATE.Results then C.ink else C.white,
		Font = Enum.Font.GothamBlack,
	})
	icon(bg, attr("ModeIcon") or "", {
		Size = UDim2.fromScale(0.2, 0.36),
		Position = UDim2.fromScale(0.02, 0.24),
		TextColor3 = C.white,
	})
	text(bg, {
		Size = UDim2.fromScale(0.74, 0.32),
		Position = UDim2.fromScale(0.24, 0.26),
		Text = attr("ModeName") or "",
		TextColor3 = C.white,
		Font = Enum.Font.GothamBlack,
		TextXAlignment = Enum.TextXAlignment.Left,
	})
	if st == STATE.Results then
		local res = tostring(attr("Results") or "")
		local first = string.split(res, "\n")[1] or ""
		text(bg, {
			Size = UDim2.fromScale(0.94, 0.3),
			Position = UDim2.fromScale(0.03, 0.64),
			Text = first,
			TextColor3 = C.gold,
		})
		s.countdown, s.status = nil, nil
		return
	end
	s.countdown = text(bg, {
		Size = UDim2.fromScale(0.94, 0.22),
		Position = UDim2.fromScale(0.03, 0.6),
		Text = "",
		TextColor3 = C.gold,
		Font = Enum.Font.GothamBlack,
	})
	s.status = text(bg, {
		Size = UDim2.fromScale(0.94, 0.13),
		Position = UDim2.fromScale(0.03, 0.84),
		Text = "",
		TextColor3 = C.white,
		Font = Enum.Font.Gotham,
	})
end

local function tickScreens()
	local st = attr("State")
	for _, s in screens do
		local cd, status = s.countdown, s.status
		if not cd or not status then
			continue
		end
		local joined = attr("Joined") or 0
		if st == STATE.Signup then
			local left = (attr("EndsAt") or 0) - workspace:GetServerTimeNow()
			cd.Text = "Start over " .. ModeShared.clock(left)
			status.Text = string.format("%d ingeschreven  •  Doe mee via het scherm!", joined)
		elseif st == STATE.Running then
			local line = attr("Status")
			cd.Text = if type(line) == "string" and line ~= "" then line else "Het spel is bezig!"
			status.Text = string.format("%d %s doen mee", joined, if joined == 1 then "speler" else "spelers")
		end
	end
end

local function renderAll()
	for _, b in CollectionService:GetTagged("ModeBoard") do
		if b:IsA("BasePart") then
			renderBoard(b)
		end
	end
	for _, s in screens do
		renderScreen(s)
	end
	tickScreens()
end

-- ── doors ─────────────────────────────────────────────────────────────────

local function setupDoor(door: Instance)
	if not door:IsA("Model") or not door.PrimaryPart then
		return
	end
	local leaf = door.PrimaryPart :: BasePart
	local closed = door:GetPivot()
	local openAngle = math.rad(tonumber(door:GetAttribute("OpenAngle")) or 95)
	local angle = Instance.new("NumberValue")
	angle.Name = "Angle"
	angle.Parent = door
	angle.Changed:Connect(function(a: number)
		door:PivotTo(closed * CFrame.Angles(0, a, 0))
	end)
	local prompt = Instance.new("ProximityPrompt")
	prompt.ObjectText = "Deur"
	prompt.KeyboardKeyCode = Enum.KeyCode.E
	prompt.HoldDuration = 0
	prompt.MaxActivationDistance = 9
	prompt.RequiresLineOfSight = false
	prompt.Parent = leaf
	local isOpen = false
	local function apply(open: boolean)
		isOpen = open
		prompt.ActionText = if open then "Sluiten" else "Openen"
		TweenService:Create(
			angle,
			TweenInfo.new(0.7, Enum.EasingStyle.Quad, Enum.EasingDirection.Out),
			{ Value = if open then openAngle else 0 }
		):Play()
	end
	prompt.Triggered:Connect(function()
		apply(not isOpen)
	end)
	apply(true) -- welcome: the Wedstrijdsecretariaat door starts open
end

function ModeHub.Start()
	stateFolder = ReplicatedStorage:WaitForChild(ModeShared.STATE_FOLDER) :: Folder

	for _, d in CollectionService:GetTagged("OpenableDoor") do
		setupDoor(d)
	end
	for _, p in CollectionService:GetTagged("ModeScreen") do
		if p:IsA("BasePart") then
			table.insert(screens, { part = p })
		end
	end

	local pending = false
	local function schedule()
		if pending then
			return
		end
		pending = true
		task.defer(function()
			pending = false
			renderAll()
		end)
	end
	for _, name in { "State", "ModeId", "Catalog", "Votes", "Results" } do
		stateFolder:GetAttributeChangedSignal(name):Connect(schedule)
	end
	renderAll()
	task.spawn(function()
		while true do
			task.wait(0.5)
			tickScreens()
		end
	end)
end

return ModeHub
