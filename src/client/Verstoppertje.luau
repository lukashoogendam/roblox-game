--!strict
-- Client side of "Verstoppertje" (server: src/server/Modes/Verstoppertje.luau):
--   * the host picks the Zoeker (or "Willekeurig") in a small window
--   * the Zoeker counts to 60 behind a blacked-out screen ("Tel tot 10... nee, tot 60!"), the Verstoppers get a
--     timer and a hint
--   * while seeking, the Zoeker has a big TIK button (and E / gamepad X / a click on a Verstopper) through an
--     InputContext that is only enabled then; the server checks range and walls
--   * jingle bells: positional sound at a Verstopper (Audio API: AudioPlayer -> AudioEmitter on their root part)
--   * warm/cold meter for Zoekers once the server turns it on (player attribute VerstopWarmte)

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local TweenService = game:GetService("TweenService")
local UserInputService = game:GetService("UserInputService")

local ModeShared = require(ReplicatedStorage.Shared.ModeShared)
local UiSound = require(script.Parent.UiSound)

local C = ModeShared.COLORS

local BELLS = "rbxassetid://6974173557" -- "Sleigh Bells" (CC0) from the Creator Store
local CHIME = "rbxasset://sounds/electronicpingshort.wav" -- ships with the client: bright "ting" under the bells
local TAG_RANGE = 11 -- matches the server
local ROLE_SEEKER = "Zoeker"
local ROLE_HIDER = "Verstopper"

local FUN_LINES = {
	"Niet spieken! 🙈",
	"Hoor je ze rennen? 👟",
	"Ogen dicht, handen voor je ogen!",
	"De Kerstman telt ook mee... 🎅",
	"Zitten ze in de kantine? Of in de dug-out? 🤔",
	"Sneeuwpop ziet alles... jij nog niet! ⛄",
	"Langzaam tellen hoor, niet vals spelen!",
	"Ergens giechelt iemand achter een boom... 🌲",
}

local WARMTE = {
	{ text = "🧊 IJskoud", color = Color3.fromRGB(80, 150, 255) },
	{ text = "❄️ Koud", color = Color3.fromRGB(120, 190, 255) },
	{ text = "🌤️ Lauw", color = Color3.fromRGB(255, 200, 60) },
	{ text = "☀️ Warm!", color = Color3.fromRGB(255, 140, 40) },
	{ text = "🔥 HEET!", color = Color3.fromRGB(200, 16, 46) },
}

local Verstoppertje = {}

local player = Players.LocalPlayer
local stateFolder: Folder
local inputRemote: RemoteEvent
local gui: ScreenGui

local blackout: Frame
local countLabel: TextLabel
local funLabel: TextLabel
local hiderCard: Frame
local hiderTitle: TextLabel
local hiderLine: TextLabel
local tikButton: TextButton
local warmCard: Frame
local warmLabel: TextLabel
local trendLabel: TextLabel
local pickModal: Frame? = nil
local inputContext: InputContext? = nil

local lastRole: string? = nil
local lastWarmte = 0
local nextFun = 0
local funIndex = 0

-- ── helpers ───────────────────────────────────────────────────────────────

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
		Font = Enum.Font.GothamBlack,
		TextColor3 = C.white,
	}
	for k, v in props do
		base[k] = v
	end
	return new("TextLabel", base, parent)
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
		PaddingTop = UDim.new(0.15, 0),
		PaddingBottom = UDim.new(0.15, 0),
		PaddingLeft = UDim.new(0, 10),
		PaddingRight = UDim.new(0, 10),
	}, b)
	new("UIStroke", {
		ApplyStrokeMode = Enum.ApplyStrokeMode.Border,
		Color = C.white,
		Thickness = 2,
		Transparency = 0.5,
	}, b)
	local sc = new("UIScale", {}, b)
	b.MouseButton1Down:Connect(function()
		TweenService:Create(sc, TweenInfo.new(0.08), { Scale = 0.92 }):Play()
	end)
	b.MouseButton1Up:Connect(function()
		TweenService:Create(sc, TweenInfo.new(0.15, Enum.EasingStyle.Back), { Scale = 1 }):Play()
	end)
	b.MouseLeave:Connect(function()
		sc.Scale = 1
	end)
	return b
end

local function popIn(obj: GuiObject, from: number?)
	local sc = obj:FindFirstChildOfClass("UIScale") or new("UIScale", {}, obj)
	sc.Scale = from or 0.5
	TweenService:Create(sc, TweenInfo.new(0.35, Enum.EasingStyle.Back, Enum.EasingDirection.Out), { Scale = 1 }):Play()
end

local function role(): string?
	local r = player:GetAttribute("VerstopRol")
	return if type(r) == "string" then r else nil
end

local function phase(): string
	local f = stateFolder:GetAttribute("VerstopFase")
	return if type(f) == "string" then f else ""
end

local function remaining(): number
	local t = stateFolder:GetAttribute("VerstopEinde")
	return if type(t) == "number" and t > 0 then t - workspace:GetServerTimeNow() else 0
end

local function rootOf(p: Player): BasePart?
	local char = p.Character
	local hrp = char and char:FindFirstChild("HumanoidRootPart")
	return if hrp and hrp:IsA("BasePart") then hrp else nil
end

-- the nearest Verstopper within reach of the TIK button
local function hiderInReach(): Player?
	local me = rootOf(player)
	if not me then
		return nil
	end
	local best, bestD = nil, TAG_RANGE
	for _, p in Players:GetPlayers() do
		if p ~= player and p:GetAttribute("VerstopRol") == ROLE_HIDER then
			local hrp = rootOf(p)
			if hrp then
				local d = (hrp.Position - me.Position).Magnitude
				if d <= bestD then
					best, bestD = p, d
				end
			end
		end
	end
	return best
end

local function seeking(): boolean
	return role() == ROLE_SEEKER and phase() == "zoeken"
end

-- ── tagging ───────────────────────────────────────────────────────────────

local function tik(target: Player?)
	if not seeking() then
		return
	end
	local t = target or hiderInReach()
	if t then
		inputRemote:FireServer("tag", t.UserId)
	end
end

-- a click on a Verstopper's character
local function clickTarget(): Player?
	local cam = workspace.CurrentCamera
	if not cam then
		return nil
	end
	local m = UserInputService:GetMouseLocation()
	local ray = cam:ViewportPointToRay(m.X, m.Y)
	local params = RaycastParams.new()
	params.FilterType = Enum.RaycastFilterType.Exclude
	params.FilterDescendantsInstances = { player.Character :: Instance }
	local hit = workspace:Raycast(ray.Origin, ray.Direction * 200, params)
	local model = hit and hit.Instance:FindFirstAncestorOfClass("Model")
	while model do
		local p = Players:GetPlayerFromCharacter(model)
		if p then
			return if p:GetAttribute("VerstopRol") == ROLE_HIDER then p else nil
		end
		model = model:FindFirstAncestorOfClass("Model")
	end
	return nil
end

local function buildInput()
	local ok, err = pcall(function()
		local ctx = Instance.new("InputContext")
		ctx.Name = "VerstopTik"
		ctx.Priority = 1200
		ctx.Sink = false
		ctx.Enabled = false
		local action = Instance.new("InputAction")
		action.Name = "Tik"
		action.Parent = ctx
		for _, key in { "E", "ButtonX", "ButtonR2" } do
			local b = Instance.new("InputBinding")
			b.KeyCode = (Enum.KeyCode :: any)[key]
			b.Parent = action
		end
		local tb = Instance.new("InputBinding")
		tb.UIButton = tikButton
		tb.Parent = action
		action.Pressed:Connect(function()
			tik(nil)
		end)
		local click = Instance.new("InputAction")
		click.Name = "Klik"
		click.Parent = ctx
		local cb = Instance.new("InputBinding")
		cb.KeyCode = Enum.KeyCode.MouseLeftButton
		cb.Parent = click
		click.Pressed:Connect(function()
			local target = clickTarget()
			if target then
				tik(target)
			end
		end)
		ctx.Parent = gui
		inputContext = ctx
	end)
	if not ok then
		warn("Verstoppertje: InputContext unavailable, using button + UserInputService fallback:", err)
		tikButton.Activated:Connect(function()
			tik(nil)
		end)
		UserInputService.InputBegan:Connect(function(input, processed)
			if not seeking() then
				return
			end
			local k = input.KeyCode
			if k == Enum.KeyCode.E or k == Enum.KeyCode.ButtonX or k == Enum.KeyCode.ButtonR2 then
				tik(nil)
			elseif not processed and input.UserInputType == Enum.UserInputType.MouseButton1 then
				local target = clickTarget()
				if target then
					tik(target)
				end
			end
		end)
	end
end

-- ── jingle bells ──────────────────────────────────────────────────────────

local function jingle(userId: number)
	local p = Players:GetPlayerByUserId(userId)
	local hrp = p and rootOf(p)
	if not hrp then
		return
	end
	local ok = pcall(function()
		local emitter = Instance.new("AudioEmitter")
		emitter.Name = "VerstopBelletjes"
		emitter:SetDistanceAttenuation({ [0] = 1, [60] = 0.8, [200] = 0.4, [450] = 0.12, [700] = 0 })
		emitter.Parent = hrp
		local function playThrough(asset: string, speed: number, volume: number, delay: number)
			task.delay(delay, function()
				if not emitter.Parent then
					return
				end
				local ap = Instance.new("AudioPlayer")
				ap.Asset = asset
				ap.PlaybackSpeed = speed
				ap.Volume = volume
				ap.Parent = emitter
				local wire = Instance.new("Wire")
				wire.SourceInstance = ap
				wire.TargetInstance = emitter
				wire.Parent = ap
				ap:Play()
			end)
		end
		playThrough(BELLS, 1, 1.6, 0)
		for i = 0, 5 do
			playThrough(CHIME, if i % 2 == 0 then 2.2 else 2.6, 0.7, 0.18 * i)
		end
		task.delay(7, function()
			emitter:Destroy()
		end)
	end)
	if not ok then
		local s = Instance.new("Sound")
		s.SoundId = BELLS
		s.Volume = 1.5
		s.RollOffMode = Enum.RollOffMode.InverseTapered
		s.RollOffMaxDistance = 700
		s.Parent = hrp
		s:Play()
		task.delay(7, function()
			s:Destroy()
		end)
	end
end

-- ── host: pick the Zoeker ────────────────────────────────────────────────

local function closePick()
	if pickModal then
		pickModal:Destroy()
		pickModal = nil
	end
end

local function openPick(data: { [string]: any })
	closePick()
	local options = if type(data.options) == "table" then data.options else {}
	local n = #options + 1
	local height = 130 + n * 58
	local m = new("Frame", {
		Size = UDim2.fromOffset(380, height),
		AnchorPoint = Vector2.new(0.5, 0.5),
		Position = UDim2.fromScale(0.5, 0.5),
		BackgroundColor3 = C.navy,
		ZIndex = 40,
	}, gui)
	new("UISizeConstraint", { MaxSize = Vector2.new(380, height) }, m)
	round(m, 22)
	new("UIStroke", { Color = C.red, Thickness = 4 }, m)
	pickModal = m
	local head = new("Frame", { Size = UDim2.new(1, 0, 0, 60), BackgroundColor3 = C.red, ZIndex = 41 }, m)
	round(head, 22)
	label(head, {
		Size = UDim2.new(1, -30, 0, 38),
		Position = UDim2.fromOffset(15, 11),
		Text = "🙈 Wie wordt de Zoeker?",
		ZIndex = 42,
	})
	local timer = label(m, {
		Size = UDim2.new(1, -30, 0, 26),
		Position = UDim2.fromOffset(15, 68),
		Text = "",
		Font = Enum.Font.GothamBold,
		TextColor3 = C.gold,
		ZIndex = 41,
	})
	local y = 102
	local function choice(text: string, color: Color3, id: number)
		local b = button(m, text, color, {
			Size = UDim2.new(1, -30, 0, 48),
			Position = UDim2.fromOffset(15, y),
			ZIndex = 41,
		})
		b.Activated:Connect(function()
			inputRemote:FireServer("pick", id)
			UiSound.chime(1.3, 0.5)
			closePick()
		end)
		y += 58
	end
	for _, o in options do
		if type(o) == "table" and type(o.userId) == "number" then
			choice("🎅 " .. tostring(o.name), C.navyLight, o.userId)
		end
	end
	choice("🎲 Willekeurig", C.red, 0)
	popIn(m)
	local seconds = tonumber(data.seconds) or 10
	local t0 = os.clock()
	task.spawn(function()
		while pickModal == m do
			local left = seconds - (os.clock() - t0)
			if left <= 0 then
				closePick()
				break
			end
			timer.Text = string.format("Nog %d seconden, anders kiest de computer", math.ceil(left))
			task.wait(0.2)
		end
	end)
end

-- ── UI ────────────────────────────────────────────────────────────────────

local function banner(text: string, sub: string, color: Color3)
	local f = new("Frame", {
		Size = UDim2.new(0.86, 0, 0, 150),
		AnchorPoint = Vector2.new(0.5, 0.5),
		Position = UDim2.fromScale(0.5, 0.42),
		BackgroundColor3 = color,
		ZIndex = 60,
	}, gui)
	new("UISizeConstraint", { MaxSize = Vector2.new(560, 150) }, f)
	round(f, 26)
	new("UIStroke", { Color = C.white, Thickness = 4 }, f)
	label(f, { Size = UDim2.new(1, -30, 0, 76), Position = UDim2.fromOffset(15, 12), Text = text, ZIndex = 61 })
	label(f, {
		Size = UDim2.new(1, -30, 0, 44),
		Position = UDim2.fromOffset(15, 94),
		Text = sub,
		Font = Enum.Font.GothamBold,
		ZIndex = 61,
	})
	popIn(f, 0.3)
	task.delay(3.2, function()
		local sc = f:FindFirstChildOfClass("UIScale")
		if sc then
			TweenService:Create(sc, TweenInfo.new(0.25, Enum.EasingStyle.Back, Enum.EasingDirection.In), { Scale = 0 })
				:Play()
		end
		task.wait(0.3)
		f:Destroy()
	end)
end

local function onRoleChanged()
	local r = role()
	if r == lastRole then
		return
	end
	local before = lastRole
	lastRole = r
	lastWarmte = 0
	if r == ROLE_SEEKER then
		if before == ROLE_HIDER and phase() == "zoeken" then
			banner("Gevonden! 🎅", "Nu ben jij ook een Zoeker. Zoek de rest!", C.red)
		else
			banner("Jij bent de ZOEKER! 🎅", "Ogen dicht... tel tot 60!", C.red)
		end
		UiSound.chime(0.8, 0.7)
	elseif r == ROLE_HIDER then
		banner("Verstop je! 🤫", "De Zoeker telt tot 60. Rennen!", C.navyLight)
		UiSound.chime(1.4, 0.6)
	end
end

local function buildUi()
	gui = new("ScreenGui", {
		Name = "Verstoppertje",
		ResetOnSpawn = false,
		IgnoreGuiInset = true,
		DisplayOrder = 5, -- under ModeUI, so the status pill and toasts stay visible over the blackout
		ZIndexBehavior = Enum.ZIndexBehavior.Sibling,
	}, player:WaitForChild("PlayerGui"))

	-- the Zoeker's blackout while counting
	blackout = new("Frame", {
		Size = UDim2.fromScale(1, 1),
		BackgroundColor3 = Color3.fromRGB(8, 10, 24),
		Visible = false,
		Active = true,
		ZIndex = 1,
	}, gui)
	label(blackout, {
		Size = UDim2.new(0.9, 0, 0, 64),
		AnchorPoint = Vector2.new(0.5, 0),
		Position = UDim2.fromScale(0.5, 0.2),
		Text = "Tel tot 10... nee, tot 60! 🙈",
		TextColor3 = C.gold,
		ZIndex = 2,
	})
	countLabel = label(blackout, {
		Size = UDim2.fromScale(0.6, 0.32),
		AnchorPoint = Vector2.new(0.5, 0.5),
		Position = UDim2.fromScale(0.5, 0.5),
		Text = "1",
		ZIndex = 2,
	})
	new("UIStroke", { Color = C.red, Thickness = 6 }, countLabel)
	funLabel = label(blackout, {
		Size = UDim2.new(0.8, 0, 0, 40),
		AnchorPoint = Vector2.new(0.5, 0),
		Position = UDim2.fromScale(0.5, 0.72),
		Text = FUN_LINES[1],
		Font = Enum.Font.GothamBold,
		ZIndex = 2,
	})

	-- the Verstoppers' card: timer + hint
	hiderCard = new("Frame", {
		Size = UDim2.new(0.9, 0, 0, 84),
		AnchorPoint = Vector2.new(0.5, 0),
		Position = UDim2.new(0.5, 0, 0, 134),
		BackgroundColor3 = C.navy,
		BackgroundTransparency = 0.08,
		Visible = false,
	}, gui)
	new("UISizeConstraint", { MaxSize = Vector2.new(520, 84) }, hiderCard)
	round(hiderCard, 20)
	new("UIStroke", { Color = C.white, Thickness = 2, Transparency = 0.3 }, hiderCard)
	hiderTitle = label(hiderCard, {
		Size = UDim2.new(1, -24, 0, 36),
		Position = UDim2.fromOffset(12, 6),
		Text = "",
		TextColor3 = C.gold,
	})
	hiderLine = label(hiderCard, {
		Size = UDim2.new(1, -24, 0, 34),
		Position = UDim2.fromOffset(12, 44),
		Text = "",
		Font = Enum.Font.GothamBold,
	})

	-- the Zoeker's TIK button
	tikButton = button(gui, "👋 TIK!", C.red, {
		Size = UDim2.fromOffset(150, 150),
		AnchorPoint = Vector2.new(1, 0.5),
		Position = UDim2.new(1, -24, 0.58, 0),
		Visible = false,
	})
	round(tikButton)

	-- warm / cold meter
	warmCard = new("Frame", {
		Size = UDim2.fromOffset(210, 84),
		AnchorPoint = Vector2.new(0.5, 0),
		Position = UDim2.new(0.5, 0, 0, 134),
		BackgroundColor3 = C.navy,
		BackgroundTransparency = 0.05,
		Visible = false,
	}, gui)
	round(warmCard, 20)
	new("UIStroke", { Name = "Rand", Color = C.white, Thickness = 4 }, warmCard)
	warmLabel = label(warmCard, { Size = UDim2.new(1, -20, 0, 44), Position = UDim2.fromOffset(10, 6), Text = "" })
	trendLabel = label(warmCard, {
		Size = UDim2.new(1, -20, 0, 26),
		Position = UDim2.fromOffset(10, 52),
		Text = "",
		Font = Enum.Font.GothamBold,
	})
end

local function updateWarmte()
	local w = tonumber(player:GetAttribute("VerstopWarmte")) or 0
	local on = role() == ROLE_SEEKER and phase() == "zoeken" and w > 0
	warmCard.Visible = on
	if not on then
		lastWarmte = 0
		return
	end
	local info = WARMTE[math.clamp(w, 1, #WARMTE)]
	warmLabel.Text = info.text
	local stroke = warmCard:FindFirstChild("Rand") :: UIStroke
	stroke.Color = info.color
	if lastWarmte > 0 and w > lastWarmte then
		trendLabel.Text = "Warmer! 👍"
		UiSound.chime(1.2 + w * 0.1, 0.35)
	elseif lastWarmte > 0 and w < lastWarmte then
		trendLabel.Text = "Kouder... 👎"
		UiSound.chime(0.7, 0.3)
	elseif lastWarmte == 0 then
		trendLabel.Text = "Warm of koud?"
	end
	if w ~= lastWarmte then
		popIn(warmCard, 0.85)
	end
	lastWarmte = w
end

local function update()
	local r, ph = role(), phase()
	local left = remaining()
	-- blackout: the Zoeker counts up to 60
	local counting = r == ROLE_SEEKER and ph == "verstoppen"
	blackout.Visible = counting
	if counting then
		local total = 60
		local n = math.clamp(total - math.ceil(left) + 1, 1, total)
		local text = tostring(n)
		if countLabel.Text ~= text then
			countLabel.Text = text
			popIn(countLabel, 1.25)
		end
		local now = os.clock()
		if now >= nextFun then
			nextFun = now + 4
			funIndex = funIndex % #FUN_LINES + 1
			funLabel.Text = FUN_LINES[funIndex]
		end
		if left <= 3 then
			funLabel.Text = "Wie niet weg is, is gezien... IK KOM! 🔎"
		end
	end
	-- the Verstoppers' card
	if r == ROLE_HIDER and (ph == "verstoppen" or ph == "zoeken") then
		hiderCard.Visible = true
		if ph == "verstoppen" then
			hiderTitle.Text = string.format("🤫 Verstop je!  %s", ModeShared.clock(left))
			hiderLine.Text = "Kleedkamers, kantine, dug-outs, auto's, bomen..."
		else
			hiderTitle.Text = string.format("🤫 Stil blijven!  %s", ModeShared.clock(left))
			hiderLine.Text = "Volhouden tot de tijd om is! Zoekers dragen een kerstmuts 🎅"
		end
	else
		hiderCard.Visible = false
	end
	-- TIK button
	local seek = r == ROLE_SEEKER and ph == "zoeken"
	tikButton.Visible = seek
	local ctx = inputContext
	if ctx and ctx.Enabled ~= seek then
		ctx.Enabled = seek
	end
	if seek then
		local near = hiderInReach() ~= nil
		tikButton.BackgroundColor3 = if near then C.green else C.red
		tikButton.Text = if near then "👋 TIK!\nGevonden?" else "👋 TIK!"
		local sc = tikButton:FindFirstChildOfClass("UIScale")
		if sc and near then
			sc.Scale = 1 + 0.06 * math.sin(os.clock() * 10)
		end
	end
	updateWarmte()
end

function Verstoppertje.Start()
	stateFolder = ReplicatedStorage:WaitForChild(ModeShared.STATE_FOLDER) :: Folder
	local remotes = ReplicatedStorage:WaitForChild(ModeShared.REMOTES_FOLDER)
	inputRemote = remotes:WaitForChild("VerstopInput") :: RemoteEvent
	local eventRemote = remotes:WaitForChild("VerstopEvent") :: RemoteEvent
	buildUi()
	buildInput()
	eventRemote.OnClientEvent:Connect(function(kind: string, data: any)
		if type(data) ~= "table" then
			return
		end
		if kind == "pick" then
			openPick(data)
		elseif kind == "picked" then
			closePick()
		elseif kind == "jingle" and type(data.userId) == "number" then
			jingle(data.userId)
		elseif kind == "found" then
			if data.by == player.UserId then
				UiSound.chime(1.5, 0.7)
				task.delay(0.12, UiSound.chime, 1.9, 0.7)
			end
		end
	end)
	player:GetAttributeChangedSignal("VerstopRol"):Connect(onRoleChanged)
	-- cheap: only does work while a round of Verstoppertje is on
	RunService.Heartbeat:Connect(function()
		if role() ~= nil or blackout.Visible or hiderCard.Visible or tikButton.Visible or warmCard.Visible then
			update()
		end
	end)
end

return Verstoppertje
