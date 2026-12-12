--!strict
-- SVC Obby, client side (the server decides checkpoints, respawns and coins; see Server.Obby):
--   * HUD while you are on the course: stage, obstacle name, progress bar to the trophy, "Terug naar de club"
--     and "Opnieuw" buttons (hidden while racing)
--   * banners for every new checkpoint and a confetti finish, a quick flash when you are sent back
--   * red cards: an overlap check around your own character; touching one asks the server to send you back
--   * sliding referee cards and blinking lights, animated from the shared server clock so every player sees
--     the same thing at the same moment
--   * slippery ice: on Ice floors your speed changes slowly, so you keep sliding
--   * "Stage N" flags turn green once you have reached them

local CollectionService = game:GetService("CollectionService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local TweenService = game:GetService("TweenService")
local Workspace = game:GetService("Workspace")

local ModeShared = require(ReplicatedStorage.Shared.ModeShared)
local ObbyShared = require(ReplicatedStorage.Shared.ObbyShared)
local UiSound = require(script.Parent.UiSound)

local C = ModeShared.COLORS

local Obby = {}

local player = Players.LocalPlayer
local request: RemoteEvent
local gui: ScreenGui
local panel: Frame
local titleText: TextLabel
local stageText: TextLabel
local obstacleText: TextLabel
local barFill: Frame
local buttons: Frame
local restartButton: TextButton
local panelStroke: UIStroke
local banner: Frame
local bannerTitle: TextLabel
local bannerLine: TextLabel
local bannerScale: UIScale
local flash: Frame

local killParts: { BasePart } = {}
local killDirty = true
local overlap = OverlapParams.new()
overlap.FilterType = Enum.RaycastFilterType.Include
local sliders: { [BasePart]: boolean } = {}
local blinkers: { [BasePart]: boolean } = {}
local flags: { [BasePart]: boolean } = {}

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

local function text(parent: Instance, props: { [string]: any }): TextLabel
	local base: { [string]: any } = {
		BackgroundTransparency = 1,
		TextScaled = true,
		Font = Enum.Font.GothamBold,
		TextColor3 = C.white,
		TextXAlignment = Enum.TextXAlignment.Left,
	}
	for k, v in props do
		base[k] = v
	end
	return new("TextLabel", base, parent)
end

local function button(parent: Instance, label: string, color: Color3, props: { [string]: any }): TextButton
	local b = new("TextButton", {
		BackgroundColor3 = color,
		Text = label,
		TextScaled = true,
		Font = Enum.Font.GothamBlack,
		TextColor3 = C.white,
		AutoButtonColor = true,
	}, parent)
	for k, v in props do
		(b :: any)[k] = v
	end
	round(b, 10)
	new("UIPadding", {
		PaddingTop = UDim.new(0, 5),
		PaddingBottom = UDim.new(0, 5),
		PaddingLeft = UDim.new(0, 6),
		PaddingRight = UDim.new(0, 6),
	}, b)
	local sc = new("UIScale", {}, b)
	b.MouseButton1Down:Connect(function()
		TweenService:Create(sc, TweenInfo.new(0.08), { Scale = 0.93 }):Play()
	end)
	b.MouseButton1Up:Connect(function()
		TweenService:Create(sc, TweenInfo.new(0.15, Enum.EasingStyle.Back), { Scale = 1 }):Play()
	end)
	b.MouseLeave:Connect(function()
		sc.Scale = 1
	end)
	return b
end

local function stages(): number
	local root = Workspace:FindFirstChild(ObbyShared.FOLDER)
	return if root then tonumber(root:GetAttribute("Stages")) or 28 else 28
end

local function attrNumber(name: string, default: number): number
	return tonumber(player:GetAttribute(name)) or default
end

-- ── HUD ───────────────────────────────────────────────────────────────────

local function refreshFlags()
	local racing = player:GetAttribute("ObbyRace") == true
	local reached = attrNumber("ObbyStage", 1)
	if not racing then
		reached = math.max(reached, attrNumber("ObbyBest", 1))
	end
	for f in flags do
		local index = tonumber(f:GetAttribute("Index")) or 99
		f.Color = if index <= reached then ObbyShared.FLAG_DONE else ObbyShared.FLAG_TODO
	end
end

local function refreshHud()
	local active = player:GetAttribute("ObbyActive") == true
	local racing = player:GetAttribute("ObbyRace") == true
	local n = stages()
	local stage = attrNumber("ObbyStage", 1)
	panel.Visible = active
	titleText.Text = if racing then "🏁 SVC Obby Race" else "⚽ SVC Obby"
	panelStroke.Color = if racing then C.gold else C.red
	if stage > n then
		stageText.Text = "🏆 Uitgespeeld!"
		obstacleText.Text = "Op de gouden beker"
	else
		stageText.Text = string.format("Stage %d / %d", stage, n)
		obstacleText.Text = tostring(player:GetAttribute("ObbyTitle") or "")
	end
	TweenService:Create(barFill, TweenInfo.new(0.5, Enum.EasingStyle.Quad), {
		Size = UDim2.fromScale(math.clamp((stage - 1) / n, 0.03, 1), 1),
	}):Play()
	buttons.Visible = not racing
	restartButton.Visible = stage > 1
	refreshFlags()
end

local bannerToken = 0
local function showBanner(title: string, line: string, color: Color3, seconds: number)
	bannerToken += 1
	local token = bannerToken
	bannerTitle.Text = title
	bannerLine.Text = line
	banner.BackgroundColor3 = color
	banner.Visible = true
	bannerScale.Scale = 0.3
	TweenService:Create(bannerScale, TweenInfo.new(0.35, Enum.EasingStyle.Back, Enum.EasingDirection.Out), {
		Scale = 1,
	}):Play()
	task.delay(seconds, function()
		if token ~= bannerToken then
			return
		end
		local tw = TweenService:Create(bannerScale, TweenInfo.new(0.25, Enum.EasingStyle.Quad), { Scale = 0 })
		tw:Play()
		tw.Completed:Once(function()
			if token == bannerToken then
				banner.Visible = false
			end
		end)
	end)
end

local function confetti()
	for _ = 1, 50 do
		local piece = new("Frame", {
			Size = UDim2.fromOffset(math.random(8, 14), math.random(10, 18)),
			Position = UDim2.new(math.random(), 0, 0, -20),
			BackgroundColor3 = ({ C.red, C.white, C.gold, C.green })[math.random(1, 4)],
			Rotation = math.random(0, 360),
			BorderSizePixel = 0,
			ZIndex = 3,
		}, gui)
		local dur = 1.6 + math.random() * 1.4
		TweenService:Create(piece, TweenInfo.new(dur, Enum.EasingStyle.Quad, Enum.EasingDirection.In), {
			Position = UDim2.new(math.random(), 0, 1, 20),
			Rotation = piece.Rotation + math.random(-360, 360),
		}):Play()
		task.delay(dur, function()
			piece:Destroy()
		end)
	end
end

local function flashScreen(color: Color3)
	flash.BackgroundColor3 = color
	flash.BackgroundTransparency = 0.35
	flash.Visible = true
	local tw = TweenService:Create(flash, TweenInfo.new(0.6, Enum.EasingStyle.Quad), { BackgroundTransparency = 1 })
	tw:Play()
	tw.Completed:Once(function()
		flash.Visible = false
	end)
end

local function buildHud()
	gui = new("ScreenGui", {
		Name = "ObbyHud",
		ResetOnSpawn = false,
		DisplayOrder = 7,
		ZIndexBehavior = Enum.ZIndexBehavior.Sibling,
	}, player:WaitForChild("PlayerGui"))

	panel = new("Frame", {
		Name = "Voortgang",
		Size = UDim2.fromOffset(252, 124),
		Position = UDim2.fromOffset(12, 146),
		BackgroundColor3 = C.navy,
		BackgroundTransparency = 0.08,
		Visible = false,
	}, gui)
	round(panel, 18)
	panelStroke = new("UIStroke", { Color = C.red, Thickness = 2 }, panel)
	titleText = text(panel, {
		Size = UDim2.new(1, -24, 0, 22),
		Position = UDim2.fromOffset(12, 6),
		Font = Enum.Font.GothamBlack,
		Text = "⚽ SVC Obby",
	})
	stageText = text(panel, {
		Size = UDim2.new(1, -24, 0, 18),
		Position = UDim2.fromOffset(12, 29),
		TextColor3 = C.gold,
		Font = Enum.Font.GothamBlack,
	})
	obstacleText = text(panel, {
		Size = UDim2.new(1, -24, 0, 16),
		Position = UDim2.fromOffset(12, 48),
		TextColor3 = Color3.fromRGB(210, 216, 235),
	})
	local barBack = new("Frame", {
		Size = UDim2.new(1, -50, 0, 12),
		Position = UDim2.fromOffset(12, 70),
		BackgroundColor3 = C.navyLight,
		BorderSizePixel = 0,
	}, panel)
	round(barBack)
	barFill = new("Frame", {
		Size = UDim2.fromScale(0.03, 1),
		BackgroundColor3 = C.white,
		BorderSizePixel = 0,
	}, barBack)
	round(barFill)
	new("UIGradient", { Color = ColorSequence.new(C.red, C.gold) }, barFill)
	text(panel, {
		Size = UDim2.fromOffset(26, 26),
		Position = UDim2.new(1, -36, 0, 63),
		Text = "🏆",
		TextXAlignment = Enum.TextXAlignment.Center,
	})

	buttons = new("Frame", {
		Size = UDim2.new(1, -24, 0, 30),
		Position = UDim2.fromOffset(12, 88),
		BackgroundTransparency = 1,
	}, panel)
	local back = button(buttons, "⬇ Terug naar de club", C.red, {
		Size = UDim2.new(0.66, -3, 1, 0),
	})
	back.Activated:Connect(function()
		UiSound.chime(0.9, 0.4)
		request:FireServer("leave")
	end)
	restartButton = button(buttons, "🔄 Opnieuw", C.navyLight, {
		Size = UDim2.new(0.34, -3, 1, 0),
		Position = UDim2.new(0.66, 3, 0, 0),
	})
	restartButton.Activated:Connect(function()
		UiSound.chime(1.1, 0.4)
		request:FireServer("restart")
	end)

	banner = new("Frame", {
		Size = UDim2.fromOffset(340, 86),
		AnchorPoint = Vector2.new(0.5, 0.5),
		Position = UDim2.fromScale(0.5, 0.34),
		BackgroundColor3 = C.red,
		Visible = false,
		ZIndex = 5,
	}, gui)
	round(banner, 22)
	new("UIStroke", { Color = C.white, Thickness = 3 }, banner)
	bannerScale = new("UIScale", { Scale = 1 }, banner)
	bannerTitle = text(banner, {
		Size = UDim2.new(1, -24, 0, 44),
		Position = UDim2.fromOffset(12, 6),
		Font = Enum.Font.GothamBlack,
		TextXAlignment = Enum.TextXAlignment.Center,
		ZIndex = 6,
	})
	bannerLine = text(banner, {
		Size = UDim2.new(1, -24, 0, 24),
		Position = UDim2.fromOffset(12, 52),
		TextXAlignment = Enum.TextXAlignment.Center,
		ZIndex = 6,
	})

	flash = new("Frame", {
		Size = UDim2.fromScale(1, 1),
		BackgroundColor3 = C.white,
		BackgroundTransparency = 1,
		Visible = false,
		ZIndex = 4,
	}, gui)
end

-- ── server events ─────────────────────────────────────────────────────────

local function onEvent(kind: any, data: any)
	if type(data) ~= "table" then
		return
	end
	if kind == "checkpoint" then
		local coins = tonumber(data.coins) or 0
		showBanner(
			string.format("⚑ Stage %d!", tonumber(data.index) or 0),
			tostring(data.title or "") .. (if coins > 0 then string.format("  •  +%d munten", coins) else ""),
			if data.race then C.navyLight else C.red,
			2.2
		)
		UiSound.chime(1.25, 0.5)
	elseif kind == "finish" then
		local coins = tonumber(data.coins) or 0
		showBanner(
			"🏆 KAMPIOEN! 🏆",
			if data.race
				then "Je bent boven!"
				elseif coins > 0 then string.format("Je hebt de SVC Obby uitgespeeld!  +%d munten", coins)
				else "Je hebt de SVC Obby uitgespeeld!",
			C.gold,
			4.5
		)
		bannerTitle.TextColor3 = C.navy
		bannerLine.TextColor3 = C.navy
		task.delay(4.8, function()
			bannerTitle.TextColor3 = C.white
			bannerLine.TextColor3 = C.white
		end)
		UiSound.dingDong()
		confetti()
	elseif kind == "respawn" then
		if data.reason == "card" then
			flashScreen(C.red)
			showBanner("🟥 Rode kaart!", "Terug naar je checkpoint", C.redDark, 1.6)
		else
			flashScreen(C.white)
		end
		UiSound.chime(0.7, 0.35)
	elseif kind == "enter" then
		flashScreen(C.white)
		if not data.race then
			showBanner("⚽ SVC Obby", "Spring naar de gouden beker!", C.red, 2.4)
		end
		UiSound.chime(1.5, 0.45)
	elseif kind == "leave" then
		flashScreen(C.white)
	elseif kind == "restart" then
		flashScreen(C.white)
		showBanner("🔄 Opnieuw!", "Terug naar stage 1", C.navyLight, 1.8)
	end
end

-- ── tagged course parts (they stream in and out) ──────────────────────────

local function watchTag(tag: string, set: { [BasePart]: boolean }?, onChange: (() -> ())?)
	local function added(inst: Instance)
		if inst:IsA("BasePart") and inst:IsDescendantOf(Workspace) then
			if set then
				set[inst] = true
			end
			if onChange then
				onChange()
			end
		end
	end
	for _, inst in CollectionService:GetTagged(tag) do
		added(inst)
	end
	CollectionService:GetInstanceAddedSignal(tag):Connect(added)
	CollectionService:GetInstanceRemovedSignal(tag):Connect(function(inst)
		if set then
			set[inst :: BasePart] = nil
		end
		if onChange then
			onChange()
		end
	end)
end

local function animate()
	local t = Workspace:GetServerTimeNow()
	for part in sliders do
		local base = part:GetAttribute("Base")
		if typeof(base) == "CFrame" then
			local amp = tonumber(part:GetAttribute("Amp")) or 5
			local period = tonumber(part:GetAttribute("Period")) or 3
			local phase = tonumber(part:GetAttribute("Phase")) or 0
			part.CFrame = base * CFrame.new(amp * math.sin(2 * math.pi * (t / period + phase)), 0, 0)
		end
	end
	for part in blinkers do
		local period = tonumber(part:GetAttribute("Period")) or 5
		local phase = tonumber(part:GetAttribute("Phase")) or 0
		local on = tonumber(part:GetAttribute("On")) or 0.7
		local ph = (t / period + phase) % 1
		local visible = ph < on
		local warning = visible and ph > on - 0.9 / period
		part.CanCollide = visible
		if not visible then
			part.Transparency = 0.85
		elseif warning then
			part.Transparency = if math.floor(t * 8) % 2 == 0 then 0.1 else 0.55
		else
			part.Transparency = 0
		end
	end
end

-- ── own character: red cards and ice ──────────────────────────────────────

local lastHit = 0
local slide = Vector3.zero

local function checkCards()
	if player:GetAttribute("ObbyActive") ~= true then
		return
	end
	local char = player.Character
	local hrp = char and char:FindFirstChild("HumanoidRootPart") :: BasePart?
	if not hrp then
		return
	end
	if killDirty then
		killDirty = false
		killParts = {}
		for _, p in CollectionService:GetTagged(ObbyShared.TAG_KILL) do
			if p:IsA("BasePart") and p:IsDescendantOf(Workspace) then
				table.insert(killParts, p)
			end
		end
		overlap.FilterDescendantsInstances = killParts
	end
	if #killParts == 0 then
		return
	end
	local now = os.clock()
	if now - lastHit < 1 then
		return
	end
	local hits = Workspace:GetPartBoundsInBox(hrp.CFrame * CFrame.new(0, -0.6, 0), Vector3.new(2.4, 5.6, 1.6), overlap)
	if #hits > 0 then
		lastHit = now
		request:FireServer("hit")
	end
end

local function iceSlide(dt: number)
	local char = player.Character
	local hum = char and char:FindFirstChildOfClass("Humanoid")
	local hrp = char and char:FindFirstChild("HumanoidRootPart") :: BasePart?
	if not hum or not hrp or player:GetAttribute("ObbyActive") ~= true then
		slide = Vector3.zero
		return
	end
	local v = hrp.AssemblyLinearVelocity
	if hum.FloorMaterial == Enum.Material.Ice and not hrp.Anchored then
		-- your speed follows the stick only slowly: you keep sliding and need room to turn
		local want = hum.MoveDirection * hum.WalkSpeed
		slide = slide:Lerp(want, 1 - math.exp(-dt * 1.4))
		hrp.AssemblyLinearVelocity = Vector3.new(slide.X, v.Y, slide.Z)
	else
		slide = Vector3.new(v.X, 0, v.Z)
	end
end

-- ── start ─────────────────────────────────────────────────────────────────

function Obby.Start()
	local remotes = ReplicatedStorage:WaitForChild(ModeShared.REMOTES_FOLDER)
	request = remotes:WaitForChild(ObbyShared.REQUEST) :: RemoteEvent
	local event = remotes:WaitForChild(ObbyShared.EVENT) :: RemoteEvent
	buildHud()
	event.OnClientEvent:Connect(onEvent)

	for _, name in { "ObbyActive", "ObbyStage", "ObbyBest", "ObbyTitle", "ObbyRace" } do
		player:GetAttributeChangedSignal(name):Connect(refreshHud)
	end
	refreshHud()

	watchTag(ObbyShared.TAG_KILL, nil, function()
		killDirty = true
	end)
	watchTag(ObbyShared.TAG_SLIDER, sliders)
	watchTag(ObbyShared.TAG_BLINK, blinkers)
	watchTag(ObbyShared.TAG_FLAG, flags, refreshFlags)

	RunService.PreSimulation:Connect(iceSlide)
	RunService.RenderStepped:Connect(animate)
	task.spawn(function()
		while true do
			task.wait(0.05)
			checkCards()
		end
	end)
end

return Obby
