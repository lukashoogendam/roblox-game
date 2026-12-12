--!strict
-- Client UI of the game-mode framework (state from ReplicatedStorage.ModeState, remotes in ModeRemotes):
--   * stadium PA banner with a ding-dong ("Aandacht aub! ...")
--   * "Doe mee!" / "Nee, bedankt" invitation when a mode opens for sign-up
--   * status pill at the top while a mode is on (countdown / live status / opt in or out)
--   * the "Programma van vandaag" picker, opened from the board in the Wedstrijdsecretariaat or with the
--     Scheidsrechtersfluitje: hosts start a mode (or blow the whistle to end one), others suggest one
--   * results screen with the coins you earned, and small toasts
-- Works with mouse, touch and gamepad: big buttons, gamepad selection on the main button when the preferred
-- input is a gamepad, and ButtonB closes windows through an InputContext.

local CollectionService = game:GetService("CollectionService")
local GuiService = game:GetService("GuiService")
local HttpService = game:GetService("HttpService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local TweenService = game:GetService("TweenService")
local UserInputService = game:GetService("UserInputService")

local ModeShared = require(ReplicatedStorage.Shared.ModeShared)
local UiSound = require(script.Parent.UiSound)

local C = ModeShared.COLORS
local STATE = ModeShared.STATE

local ModeUI = {}

local player = Players.LocalPlayer
local stateFolder: Folder
local request: RemoteEvent
local gui: ScreenGui
local myVote: string? = nil

-- ── small helpers ─────────────────────────────────────────────────────────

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

local function round(parent: Instance, px: number?)
	new("UICorner", { CornerRadius = if px then UDim.new(0, px) else UDim.new(1, 0) }, parent)
end

local function label(parent: Instance, props: { [string]: any }): TextLabel
	local base: { [string]: any } = {
		BackgroundTransparency = 1,
		TextScaled = true,
		TextWrapped = true,
		Font = Enum.Font.GothamBold,
		TextColor3 = C.white,
	}
	for k, v in props do
		base[k] = v
	end
	return new("TextLabel", base, parent)
end

local function iconLabel(parent: Instance, value: string, props: { [string]: any }): GuiObject
	if ModeShared.isImage(value) then
		local img =
			new("ImageLabel", { BackgroundTransparency = 1, Image = value, ScaleType = Enum.ScaleType.Fit }, parent)
		for k, v in props do
			(img :: any)[k] = v
		end
		return img
	end
	local t = label(parent, props)
	t.Text = value
	t.Font = Enum.Font.GothamBlack
	return t
end

local function button(parent: Instance, text: string, color: Color3, props: { [string]: any }): TextButton
	local base: { [string]: any } = {
		BackgroundColor3 = color,
		Text = text,
		TextScaled = true,
		Font = Enum.Font.GothamBlack,
		TextColor3 = C.white,
		AutoButtonColor = true,
		Selectable = true,
	}
	for k, v in props do
		base[k] = v
	end
	local b = new("TextButton", base, parent)
	round(b, 14)
	new("UIPadding", {
		PaddingTop = UDim.new(0.18, 0),
		PaddingBottom = UDim.new(0.18, 0),
		PaddingLeft = UDim.new(0, 10),
		PaddingRight = UDim.new(0, 10),
	}, b)
	new("UIStroke", {
		ApplyStrokeMode = Enum.ApplyStrokeMode.Border,
		Color = C.white,
		Thickness = 2,
		Transparency = 0.6,
	}, b)
	-- squish on press
	local sc = new("UIScale", {}, b)
	b.MouseButton1Down:Connect(function()
		TweenService:Create(sc, TweenInfo.new(0.08), { Scale = 0.94 }):Play()
	end)
	b.MouseButton1Up:Connect(function()
		TweenService:Create(sc, TweenInfo.new(0.15, Enum.EasingStyle.Back), { Scale = 1 }):Play()
	end)
	b.MouseLeave:Connect(function()
		sc.Scale = 1
	end)
	return b
end

local function attr(name: string): any
	return stateFolder:GetAttribute(name)
end

local function decode(name: string): any
	local raw = attr(name)
	if type(raw) ~= "string" or raw == "" then
		return {}
	end
	local ok, res = pcall(HttpService.JSONDecode, HttpService, raw)
	return if ok then res else {}
end

local function isHost(): boolean
	return player:GetAttribute("IsHost") == true
end

local function usingGamepad(): boolean
	local ok, res = pcall(function()
		return UserInputService.PreferredInput == Enum.PreferredInput.Gamepad
	end)
	if ok then
		return res
	end
	return UserInputService.GamepadEnabled and not UserInputService.KeyboardEnabled
end

local function focus(obj: GuiObject?)
	if obj and usingGamepad() then
		GuiService.SelectedObject = obj
	end
end

local function send(action: string, arg: any?)
	request:FireServer(action, arg)
end

local function popIn(frame: GuiObject)
	local sc = frame:FindFirstChildOfClass("UIScale") or new("UIScale", {}, frame)
	sc.Scale = 0.6
	TweenService:Create(sc, TweenInfo.new(0.35, Enum.EasingStyle.Back, Enum.EasingDirection.Out), { Scale = 1 }):Play()
end

-- ── toasts ────────────────────────────────────────────────────────────────

local toastHolder: Frame

local function toast(text: string)
	local t = new("Frame", {
		Size = UDim2.new(1, 0, 0, 44),
		BackgroundColor3 = C.navy,
		BackgroundTransparency = 0.1,
	}, toastHolder)
	round(t, 22)
	new("UIStroke", { Color = C.red, Thickness = 2 }, t)
	local l = label(t, {
		Size = UDim2.new(1, -24, 1, -12),
		Position = UDim2.fromOffset(12, 6),
		Text = text,
	})
	popIn(t)
	task.delay(2.6, function()
		local info = TweenInfo.new(0.4)
		TweenService:Create(t, info, { BackgroundTransparency = 1 }):Play()
		TweenService:Create(l, info, { TextTransparency = 1 }):Play()
		local stroke = t:FindFirstChildOfClass("UIStroke")
		if stroke then
			TweenService:Create(stroke, info, { Transparency = 1 }):Play()
		end
		task.wait(0.4)
		t:Destroy()
	end)
end

-- ── PA banner ─────────────────────────────────────────────────────────────

local paQueue: { string } = {}
local paBusy = false

local function showPa(text: string)
	local banner = new("Frame", {
		Size = UDim2.new(0.92, 0, 0, 104),
		AnchorPoint = Vector2.new(0.5, 0),
		Position = UDim2.new(0.5, 0, 0, -140),
		BackgroundColor3 = C.navy,
		ZIndex = 20,
	}, gui)
	new("UISizeConstraint", { MaxSize = Vector2.new(720, 104) }, banner)
	round(banner, 18)
	new("UIStroke", { Color = C.gold, Thickness = 3 }, banner)
	local side = new("Frame", { Size = UDim2.new(0, 96, 1, 0), BackgroundColor3 = C.red, ZIndex = 21 }, banner)
	round(side, 18)
	new("Frame", {
		Size = UDim2.new(0, 20, 1, 0),
		Position = UDim2.new(1, -20, 0, 0),
		BackgroundColor3 = C.red,
		BorderSizePixel = 0,
		ZIndex = 21,
	}, side)
	local mega = label(
		side,
		{ Size = UDim2.fromScale(0.8, 0.7), Position = UDim2.fromScale(0.1, 0.15), Text = "📢", ZIndex = 22 }
	)
	label(banner, {
		Size = UDim2.new(1, -120, 0, 22),
		Position = UDim2.fromOffset(110, 10),
		Text = "STADIONOMROEPER  •  SVC '08  🎄",
		TextColor3 = C.gold,
		Font = Enum.Font.GothamBlack,
		TextXAlignment = Enum.TextXAlignment.Left,
		ZIndex = 21,
	})
	label(banner, {
		Size = UDim2.new(1, -124, 1, -44),
		Position = UDim2.fromOffset(110, 36),
		Text = text,
		Font = Enum.Font.GothamBlack,
		TextXAlignment = Enum.TextXAlignment.Left,
		ZIndex = 21,
	})
	UiSound.dingDong()
	TweenService:Create(
		banner,
		TweenInfo.new(0.5, Enum.EasingStyle.Back, Enum.EasingDirection.Out),
		{ Position = UDim2.new(0.5, 0, 0, 134) }
	):Play()
	-- the megaphone wiggles while the announcement is up
	task.spawn(function()
		for i = 1, 8 do
			mega.Rotation = if i % 2 == 0 then 12 else -12
			task.wait(0.15)
		end
		mega.Rotation = 0
	end)
	task.wait(4.5)
	TweenService:Create(
		banner,
		TweenInfo.new(0.4, Enum.EasingStyle.Quad, Enum.EasingDirection.In),
		{ Position = UDim2.new(0.5, 0, 0, -140) }
	):Play()
	task.wait(0.45)
	banner:Destroy()
end

local function pa(text: string)
	table.insert(paQueue, text)
	if paBusy then
		return
	end
	paBusy = true
	task.spawn(function()
		while #paQueue > 0 do
			showPa(table.remove(paQueue, 1) :: string)
		end
		paBusy = false
	end)
end

-- ── modal windows (one at a time) ─────────────────────────────────────────

local dim: Frame
local currentModal: Frame? = nil
local closeContext: Instance? = nil

local function closeModal()
	local m = currentModal
	if not m then
		return
	end
	currentModal = nil
	local sel = GuiService.SelectedObject
	if sel and sel:IsDescendantOf(m) then
		GuiService.SelectedObject = nil
	end
	dim.Visible = false
	if closeContext then
		(closeContext :: any).Enabled = false
	end
	m:Destroy()
end

local function openModal(width: number, height: number, accent: Color3): Frame
	closeModal()
	dim.Visible = true
	local m = new("Frame", {
		Size = UDim2.fromScale(0.94, 0.86),
		AnchorPoint = Vector2.new(0.5, 0.5),
		Position = UDim2.fromScale(0.5, 0.52),
		BackgroundColor3 = C.navy,
		ZIndex = 30,
		Active = true,
	}, gui)
	new("UISizeConstraint", { MaxSize = Vector2.new(width, height) }, m)
	round(m, 22)
	new("UIStroke", { Color = accent, Thickness = 4 }, m)
	new("UIGradient", { Color = ColorSequence.new(C.navyLight, C.navy), Rotation = 90 }, m)
	currentModal = m
	if closeContext then
		(closeContext :: any).Enabled = true
	end
	popIn(m)
	return m
end

local function header(m: Frame, text: string, color: Color3, withClose: boolean): Frame
	local h = new("Frame", { Size = UDim2.new(1, 0, 0, 64), BackgroundColor3 = color, ZIndex = 31 }, m)
	round(h, 22)
	new("Frame", {
		Size = UDim2.new(1, 0, 0, 22),
		Position = UDim2.new(0, 0, 1, -22),
		BackgroundColor3 = color,
		BorderSizePixel = 0,
		ZIndex = 31,
	}, h)
	label(h, {
		Size = UDim2.new(1, -100, 0, 40),
		Position = UDim2.fromOffset(20, 12),
		Text = text,
		Font = Enum.Font.GothamBlack,
		TextXAlignment = Enum.TextXAlignment.Left,
		ZIndex = 32,
	})
	-- festive snow dots on the header
	for i = 1, 7 do
		local d = new("Frame", {
			Size = UDim2.fromOffset(6, 6),
			Position = UDim2.new(0.12 * i, 0, 0, 4 + (i % 3) * 5),
			BackgroundColor3 = C.white,
			BackgroundTransparency = 0.4,
			ZIndex = 32,
		}, h)
		round(d)
	end
	if withClose then
		local x = button(h, "X", C.redDark, {
			Size = UDim2.fromOffset(48, 48),
			Position = UDim2.new(1, -58, 0, 8),
			ZIndex = 33,
		})
		x.Activated:Connect(closeModal)
	end
	return h
end

-- ── picker: "Programma van vandaag" ───────────────────────────────────────

local pickerOpen = false
local renderPicker: () -> ()

local function pickerCard(parent: Instance, e: ModeShared.CatalogEntry, votes: number, enabled: boolean, order: number)
	local host = isHost()
	local card = new("TextButton", {
		Name = e.id,
		LayoutOrder = order,
		Text = "",
		AutoButtonColor = enabled,
		BackgroundColor3 = C.paper,
		Selectable = enabled,
		ZIndex = 32,
	}, parent)
	round(card, 16)
	local stroke = new("UIStroke", {
		ApplyStrokeMode = Enum.ApplyStrokeMode.Border,
		Color = if myVote == e.id then C.gold else C.white,
		Thickness = if myVote == e.id then 4 else 2,
	}, card)
	local band = new("Frame", { Size = UDim2.new(1, 0, 0, 70), BackgroundColor3 = C.red, ZIndex = 33 }, card)
	round(band, 16)
	new("Frame", {
		Size = UDim2.new(1, 0, 0, 16),
		Position = UDim2.new(0, 0, 1, -16),
		BackgroundColor3 = C.red,
		BorderSizePixel = 0,
		ZIndex = 33,
	}, band)
	iconLabel(band, e.icon, { Size = UDim2.fromOffset(54, 54), Position = UDim2.fromOffset(8, 8), ZIndex = 34 })
	label(band, {
		Size = UDim2.new(1, -74, 1, -16),
		Position = UDim2.fromOffset(66, 8),
		Text = e.name,
		Font = Enum.Font.GothamBlack,
		TextXAlignment = Enum.TextXAlignment.Left,
		ZIndex = 34,
	})
	label(card, {
		Size = UDim2.new(1, -20, 0, 52),
		Position = UDim2.fromOffset(10, 78),
		Text = e.description,
		Font = Enum.Font.Gotham,
		TextColor3 = C.ink,
		TextXAlignment = Enum.TextXAlignment.Left,
		ZIndex = 33,
	})
	label(card, {
		Size = UDim2.new(1, -20, 0, 20),
		Position = UDim2.new(0, 10, 1, -58),
		Text = "👥 " .. ModeShared.playersText(e.minPlayers, e.maxPlayers),
		TextColor3 = C.navy,
		TextXAlignment = Enum.TextXAlignment.Left,
		ZIndex = 33,
	})
	local action = if host then "▶ Start dit spel!" elseif myVote == e.id then "✓ Jouw stem" else "🗳 Stem hierop"
	local pill = label(card, {
		Size = UDim2.new(1, -20, 0, 28),
		Position = UDim2.new(0, 10, 1, -34),
		Text = action,
		BackgroundTransparency = 0,
		BackgroundColor3 = if not enabled then C.grey elseif host then C.green else C.navy,
		Font = Enum.Font.GothamBlack,
		ZIndex = 33,
	})
	round(pill, 14)
	if votes > 0 then
		local badge = label(card, {
			Size = UDim2.fromOffset(46, 46),
			Position = UDim2.new(1, -30, 0, -14),
			Text = "🗳" .. votes,
			BackgroundTransparency = 0,
			BackgroundColor3 = C.gold,
			TextColor3 = C.ink,
			Font = Enum.Font.GothamBlack,
			ZIndex = 36,
		})
		round(badge)
		new("UIStroke", { Color = C.white, Thickness = 2 }, badge)
	end
	if not enabled then
		card.BackgroundColor3 = Color3.fromRGB(210, 210, 214)
	end
	card.SelectionGained:Connect(function()
		stroke.Color = C.gold
		stroke.Thickness = 5
	end)
	card.SelectionLost:Connect(function()
		stroke.Color = if myVote == e.id then C.gold else C.white
		stroke.Thickness = if myVote == e.id then 4 else 2
	end)
	card.Activated:Connect(function()
		if not enabled then
			return
		end
		if host then
			send("pick", e.id)
			closeModal()
		else
			myVote = e.id
			send("vote", e.id)
			renderPicker()
		end
	end)
	return card
end

renderPicker = function()
	local selectedId = nil
	local sel = GuiService.SelectedObject
	if currentModal and sel and sel:IsDescendantOf(currentModal) then
		selectedId = sel.Name
	end
	local m = openModal(820, 600, C.red)
	pickerOpen = true
	m.Destroying:Connect(function()
		if currentModal == nil then
			pickerOpen = false
		end
	end)
	header(m, "📋 Programma van vandaag", C.red, true)
	local host = isHost()
	local st = attr("State")
	local lobby = st == STATE.Lobby
	local sub = if not lobby
		then string.format("Nu bezig: %s %s", attr("ModeIcon") or "", attr("ModeName") or "")
		elseif host then "Jij bent de scheidsrechter! Kies het volgende spel."
		else "Welk spel wil jij spelen? Stem! De scheidsrechter kiest."
	label(m, {
		Size = UDim2.new(1, -40, 0, 30),
		Position = UDim2.fromOffset(20, 74),
		Text = sub,
		TextColor3 = C.gold,
		TextXAlignment = Enum.TextXAlignment.Left,
		ZIndex = 31,
	})
	local top = 112
	local firstButton: GuiObject? = nil
	if not lobby and host then
		local stop = button(m, "🛑 Fluit het spel af", C.red, {
			Size = UDim2.fromOffset(260, 50),
			Position = UDim2.fromOffset(20, top),
			ZIndex = 31,
		})
		stop.Activated:Connect(function()
			send("stop")
			closeModal()
		end)
		firstButton = stop
		top += 60
	elseif not lobby then
		label(m, {
			Size = UDim2.new(1, -40, 0, 22),
			Position = UDim2.fromOffset(20, top),
			Text = "Wacht tot dit spel klaar is, dan kun je weer stemmen.",
			Font = Enum.Font.Gotham,
			TextXAlignment = Enum.TextXAlignment.Left,
			ZIndex = 31,
		})
		top += 30
	end
	local scroll = new("ScrollingFrame", {
		Size = UDim2.new(1, -24, 1, -top - 12),
		Position = UDim2.fromOffset(12, top),
		BackgroundTransparency = 1,
		BorderSizePixel = 0,
		ScrollBarThickness = 8,
		ScrollBarImageColor3 = C.gold,
		CanvasSize = UDim2.new(),
		AutomaticCanvasSize = Enum.AutomaticSize.Y,
		ScrollingDirection = Enum.ScrollingDirection.Y,
		Selectable = false,
		ZIndex = 31,
	}, m)
	new("UIPadding", {
		PaddingTop = UDim.new(0, 16),
		PaddingLeft = UDim.new(0, 8),
		PaddingRight = UDim.new(0, 8),
		PaddingBottom = UDim.new(0, 8),
	}, scroll)
	new("UIGridLayout", {
		CellSize = UDim2.fromOffset(236, 220),
		CellPadding = UDim2.fromOffset(16, 18),
		HorizontalAlignment = Enum.HorizontalAlignment.Center,
		SortOrder = Enum.SortOrder.LayoutOrder,
	}, scroll)
	local catalog: { ModeShared.CatalogEntry } = decode("Catalog")
	local votes: { [string]: number } = decode("Votes")
	local toSelect: GuiObject? = nil
	for i, e in catalog do
		local card = pickerCard(scroll, e, votes[e.id] or 0, lobby, i)
		if lobby and (not toSelect or e.id == selectedId) then
			toSelect = card
		end
	end
	if #catalog == 0 then
		label(scroll, { Size = UDim2.fromOffset(300, 40), Text = "Nog geen spellen...", ZIndex = 32 })
	end
	focus(firstButton or toSelect)
end

local function openPicker()
	renderPicker()
end

-- ── invitation ────────────────────────────────────────────────────────────

local inviteCountdown: TextLabel? = nil

local function showInvite(data: { [string]: any })
	local m = openModal(460, 460, C.gold)
	header(m, "📢 Doe je mee?", C.red, false)
	iconLabel(m, tostring(data.icon or "⚽"), {
		Size = UDim2.fromOffset(90, 90),
		AnchorPoint = Vector2.new(0.5, 0),
		Position = UDim2.new(0.5, 0, 0, 72),
		ZIndex = 31,
	})
	label(m, {
		Size = UDim2.new(1, -40, 0, 40),
		Position = UDim2.fromOffset(20, 166),
		Text = tostring(data.name or ""),
		Font = Enum.Font.GothamBlack,
		ZIndex = 31,
	})
	label(m, {
		Size = UDim2.new(1, -40, 0, 44),
		Position = UDim2.fromOffset(20, 208),
		Text = tostring(data.description or ""),
		Font = Enum.Font.Gotham,
		ZIndex = 31,
	})
	inviteCountdown = label(m, {
		Size = UDim2.new(1, -40, 0, 30),
		Position = UDim2.fromOffset(20, 258),
		Text = "",
		TextColor3 = C.gold,
		Font = Enum.Font.GothamBlack,
		ZIndex = 31,
	})
	local yes = button(m, "Doe mee! ⚽", C.green, {
		Size = UDim2.new(0.5, -26, 0, 74),
		Position = UDim2.new(0, 20, 1, -96),
		ZIndex = 31,
	})
	local no = button(m, "Nee, bedankt", C.grey, {
		Size = UDim2.new(0.5, -26, 0, 74),
		Position = UDim2.new(0.5, 6, 1, -96),
		ZIndex = 31,
	})
	yes.Activated:Connect(function()
		send("join")
		closeModal()
	end)
	no.Activated:Connect(closeModal)
	focus(yes)
end

-- ── results ───────────────────────────────────────────────────────────────

local function showResults(data: { [string]: any })
	local m = openModal(560, 480, C.gold)
	header(m, "🏆 Uitslag: " .. tostring(data.name or ""), C.red, true)
	local scroll = new("ScrollingFrame", {
		Size = UDim2.new(1, -40, 1, -260),
		Position = UDim2.fromOffset(20, 80),
		BackgroundColor3 = C.navy,
		BackgroundTransparency = 0.3,
		BorderSizePixel = 0,
		AutomaticCanvasSize = Enum.AutomaticSize.Y,
		CanvasSize = UDim2.new(),
		ScrollBarThickness = 6,
		Selectable = false,
		ZIndex = 31,
	}, m)
	round(scroll, 12)
	new(
		"UIPadding",
		{ PaddingLeft = UDim.new(0, 12), PaddingTop = UDim.new(0, 10), PaddingRight = UDim.new(0, 12) },
		scroll
	)
	label(scroll, {
		Size = UDim2.fromScale(1, 0),
		AutomaticSize = Enum.AutomaticSize.Y,
		TextScaled = false,
		TextSize = 22,
		Text = tostring(data.text or ""),
		TextXAlignment = Enum.TextXAlignment.Left,
		TextYAlignment = Enum.TextYAlignment.Top,
		ZIndex = 32,
	})
	local coins = tonumber(data.coins) or 0
	local prize = label(m, {
		Size = UDim2.new(1, -40, 0, 56),
		Position = UDim2.new(0, 20, 1, -170),
		Text = if coins > 0
			then string.format("Jij verdiende +%d SVC-munten!", coins)
			else "Goed gespeeld! Volgende keer meer munten!",
		TextColor3 = C.gold,
		Font = Enum.Font.GothamBlack,
		ZIndex = 31,
	})
	popIn(prize)
	local ok = button(m, "Top! 👍", C.green, {
		Size = UDim2.new(1, -40, 0, 70),
		Position = UDim2.new(0, 20, 1, -92),
		ZIndex = 31,
	})
	ok.Activated:Connect(closeModal)
	focus(ok)
	-- confetti in club colours
	for i = 1, 26 do
		local c = new("Frame", {
			Size = UDim2.fromOffset(10, 16),
			Position = UDim2.new(math.random(), 0, 0, -20),
			Rotation = math.random(0, 180),
			BackgroundColor3 = if i % 3 == 0 then C.gold elseif i % 3 == 1 then C.red else C.white,
			ZIndex = 40,
		}, m)
		TweenService
			:Create(c, TweenInfo.new(1.4 + math.random() * 1.2, Enum.EasingStyle.Quad, Enum.EasingDirection.In), {
				Position = UDim2.new(math.random(), 0, 1, 20),
				Rotation = math.random(180, 720),
				BackgroundTransparency = 1,
			})
			:Play()
	end
	local mine = m
	task.delay(ModeShared.RESULTS_SECONDS, function()
		if currentModal == mine then
			closeModal()
		end
	end)
end

-- ── status pill ───────────────────────────────────────────────────────────

local pill: Frame
local pillTitle: TextLabel
local pillLine: TextLabel
local pillButton: TextButton
local pillAction: string? = nil

local function updatePill()
	local st = attr("State")
	if st == STATE.Lobby or st == nil then
		pill.Visible = false
		return
	end
	pill.Visible = true
	local joined = player:GetAttribute("ModeJoined") == true
	pillTitle.Text = string.format("%s  %s", attr("ModeIcon") or "", attr("ModeName") or "")
	local line, action, actionText = "", nil, ""
	if st == STATE.Signup then
		local left = (attr("EndsAt") or 0) - workspace:GetServerTimeNow()
		line = string.format("Inschrijven: start over %s  •  %d mee", ModeShared.clock(left), attr("Joined") or 0)
		if joined then
			action, actionText = "leave", "Afmelden"
		else
			action, actionText = "join", "Doe mee!"
		end
		if inviteCountdown and inviteCountdown.Parent then
			inviteCountdown.Text = "Start over " .. ModeShared.clock(left)
		end
	elseif st == STATE.Running then
		local s = attr("Status")
		line = if type(s) == "string" and s ~= "" then s else "Bezig!"
		if joined then
			action, actionText = "leave", "Stoppen"
		end
	elseif st == STATE.Results then
		local r = tostring(attr("Results") or "")
		line = "Uitslag: " .. (string.split(r, "\n")[1] or "")
	end
	pillLine.Text = line
	pillAction = action
	pillButton.Visible = action ~= nil
	pillButton.Text = actionText
	pillButton.BackgroundColor3 = if action == "join" then C.green else C.grey
end

-- ── whistle + board prompt ────────────────────────────────────────────────

local function hookWhistle(tool: Instance)
	if tool:IsA("Tool") and tool.Name == ModeShared.WHISTLE_NAME and not tool:GetAttribute("Hooked") then
		tool:SetAttribute("Hooked", true)
		tool.Activated:Connect(function()
			UiSound.chime(2.2, 0.5) -- a short "fweet"
			openPicker()
		end)
	end
end

local function watchContainer(container: Instance)
	for _, c in container:GetChildren() do
		hookWhistle(c)
	end
	container.ChildAdded:Connect(hookWhistle)
end

local function hookPrompt(prompt: Instance)
	if prompt:IsA("ProximityPrompt") then
		prompt.Triggered:Connect(function()
			openPicker()
		end)
	end
end

-- ── start ─────────────────────────────────────────────────────────────────

function ModeUI.Start()
	stateFolder = ReplicatedStorage:WaitForChild(ModeShared.STATE_FOLDER) :: Folder
	local remotes = ReplicatedStorage:WaitForChild(ModeShared.REMOTES_FOLDER)
	request = remotes:WaitForChild("ModeRequest") :: RemoteEvent
	local event = remotes:WaitForChild("ModeEvent") :: RemoteEvent

	gui = new("ScreenGui", {
		Name = "ModeUI",
		ResetOnSpawn = false,
		IgnoreGuiInset = true,
		DisplayOrder = 10,
		ZIndexBehavior = Enum.ZIndexBehavior.Sibling,
	}, player:WaitForChild("PlayerGui"))

	dim = new("Frame", {
		Size = UDim2.fromScale(1, 1),
		BackgroundColor3 = Color3.new(0, 0, 0),
		BackgroundTransparency = 0.45,
		Visible = false,
		Active = true,
		ZIndex = 25,
	}, gui)

	toastHolder = new("Frame", {
		Size = UDim2.new(0.8, 0, 0, 200),
		AnchorPoint = Vector2.new(0.5, 1),
		Position = UDim2.new(0.5, 0, 1, -120),
		BackgroundTransparency = 1,
		ZIndex = 50,
	}, gui)
	new("UISizeConstraint", { MaxSize = Vector2.new(460, 200) }, toastHolder)
	new("UIListLayout", {
		VerticalAlignment = Enum.VerticalAlignment.Bottom,
		HorizontalAlignment = Enum.HorizontalAlignment.Center,
		Padding = UDim.new(0, 6),
		SortOrder = Enum.SortOrder.LayoutOrder,
	}, toastHolder)

	-- status pill under the top bar
	pill = new("Frame", {
		Size = UDim2.new(0.9, 0, 0, 62),
		AnchorPoint = Vector2.new(0.5, 0),
		Position = UDim2.new(0.5, 0, 0, 62),
		BackgroundColor3 = C.navy,
		BackgroundTransparency = 0.08,
		Visible = false,
		ZIndex = 10,
	}, gui)
	new("UISizeConstraint", { MaxSize = Vector2.new(540, 62) }, pill)
	round(pill, 31)
	new("UIStroke", { Color = C.red, Thickness = 3 }, pill)
	pillTitle = label(pill, {
		Size = UDim2.new(1, -170, 0, 28),
		Position = UDim2.fromOffset(22, 5),
		Font = Enum.Font.GothamBlack,
		TextXAlignment = Enum.TextXAlignment.Left,
		ZIndex = 11,
	})
	pillLine = label(pill, {
		Size = UDim2.new(1, -170, 0, 20),
		Position = UDim2.fromOffset(22, 35),
		TextColor3 = C.gold,
		Font = Enum.Font.GothamBold,
		TextXAlignment = Enum.TextXAlignment.Left,
		ZIndex = 11,
	})
	pillButton = button(pill, "Doe mee!", C.green, {
		Size = UDim2.fromOffset(136, 48),
		Position = UDim2.new(1, -144, 0, 7),
		ZIndex = 11,
	})
	pillButton.Activated:Connect(function()
		if pillAction then
			send(pillAction)
		end
	end)

	-- ButtonB closes the open window (an InputContext that is only enabled while a window is open)
	pcall(function()
		local ctx = Instance.new("InputContext")
		ctx.Name = "ModeUIWindow"
		ctx.Priority = 2000
		ctx.Sink = true
		ctx.Enabled = false
		local closeAction = Instance.new("InputAction")
		closeAction.Name = "CloseWindow"
		closeAction.Parent = ctx
		local bind = Instance.new("InputBinding")
		bind.KeyCode = Enum.KeyCode.ButtonB
		bind.Parent = closeAction
		closeAction.Pressed:Connect(closeModal)
		ctx.Parent = gui
		closeContext = ctx
	end)

	event.OnClientEvent:Connect(function(kind: any, data: any)
		if type(data) ~= "table" then
			return
		end
		if kind == "pa" then
			pa(tostring(data.text))
		elseif kind == "tell" then
			toast(tostring(data.text))
		elseif kind == "invite" then
			myVote = nil
			showInvite(data)
		elseif kind == "results" then
			showResults(data)
		end
	end)

	stateFolder:GetAttributeChangedSignal("State"):Connect(function()
		local st = attr("State")
		if st ~= STATE.Signup and inviteCountdown then
			if inviteCountdown.Parent and currentModal and inviteCountdown:IsDescendantOf(currentModal) then
				closeModal()
			end
			inviteCountdown = nil
		end
		if pickerOpen and currentModal then
			renderPicker()
		end
		updatePill()
	end)
	for _, name in { "Votes", "Catalog" } do
		stateFolder:GetAttributeChangedSignal(name):Connect(function()
			if pickerOpen and currentModal then
				renderPicker()
			end
		end)
	end
	player:GetAttributeChangedSignal("ModeJoined"):Connect(updatePill)
	player:GetAttributeChangedSignal("IsHost"):Connect(function()
		if isHost() then
			toast("🎽 Jij bent de scheidsrechter! Gebruik je fluitje om een spel te kiezen.")
		end
		if pickerOpen and currentModal then
			renderPicker()
		end
	end)

	-- whistle tool, wherever it is (backpack or hand)
	watchContainer(player:WaitForChild("Backpack"))
	player.CharacterAdded:Connect(function(char)
		watchContainer(char)
		task.defer(function()
			local bp = player:FindFirstChildOfClass("Backpack")
			if bp then
				watchContainer(bp)
			end
		end)
	end)
	if player.Character then
		watchContainer(player.Character)
	end

	-- the board prompt in the Wedstrijdsecretariaat (streams in and out)
	for _, p in CollectionService:GetTagged("ModeBoardPrompt") do
		hookPrompt(p)
	end
	CollectionService:GetInstanceAddedSignal("ModeBoardPrompt"):Connect(hookPrompt)

	task.spawn(function()
		while true do
			updatePill()
			task.wait(0.25)
		end
	end)
	if isHost() then
		task.delay(3, toast, "🎽 Jij bent de scheidsrechter! Gebruik je fluitje om een spel te kiezen.")
	end
end

return ModeUI
