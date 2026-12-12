--!strict
-- Client side of "Wedstrijd op veld 1" (server: src/server/Modes/Voetbal.luau):
--   * score bar under the status pill: SVC  2 - 1  Kerst-FC with the match clock (and "Gouden goal!")
--   * a big SCHIET button and a smaller LOB button; hold longer = harder (power bar). Keyboard F / left click,
--     Q for a lob; gamepad R2, L2 for a lob. One InputContext, only enabled while you play
--   * the kick goes where the camera looks; the server adds a little aim assist towards the goal
--   * "GOAAAL!" with confetti, a cheering crowd and the scorer's name; kick-off countdown; out / corner texts
--   * a gold "SCOOR HIER" sign over the goal you attack

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local SoundService = game:GetService("SoundService")
local TweenService = game:GetService("TweenService")
local UserInputService = game:GetService("UserInputService")

local ModeShared = require(ReplicatedStorage.Shared.ModeShared)
local UiSound = require(script.Parent.UiSound)

local C = ModeShared.COLORS
local TEAM_COLOR = { C.red, C.green }
local TEAM_NAMES = { "SVC", "Kerst-FC" }

local CHEER = "rbxassetid://117750774203463" -- "crowd-cheering" from the Creator Store (also used by Penalties)
local KICK = "rbxasset://sounds/action_jump_land.mp3" -- ships with the client
local FULL_CHARGE = 1.0 -- seconds of holding for a full-power kick
local AUTO_KICK = 2.0 -- held this long: kick anyway
local SPLASH_RANGE = 300 -- non-players this close to a goal also see the celebration

local Voetbal = {}

local player = Players.LocalPlayer
local stateFolder: Folder
local inputRemote: RemoteEvent
local gui: ScreenGui

local scoreBar: Frame
local scoreA: TextLabel
local scoreB: TextLabel
local clockLabel: TextLabel
local teamLabel: TextLabel
local shootButton: TextButton
local lobButton: TextButton
local powerBar: Frame
local powerFill: Frame
local splashHolder: Frame
local hintLabel: TextLabel
local inputContext: InputContext? = nil

local charging = false
local chargeLob = false
local chargeStart = 0
local signPart: Part? = nil
local hintUntil = 0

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
	}
	for k, v in props do
		base[k] = v
	end
	local b = new("TextButton", base, parent)
	round(b)
	new("UIPadding", {
		PaddingTop = UDim.new(0.22, 0),
		PaddingBottom = UDim.new(0.22, 0),
		PaddingLeft = UDim.new(0.12, 0),
		PaddingRight = UDim.new(0.12, 0),
	}, b)
	new("UIStroke", { Color = C.white, Thickness = 4, ApplyStrokeMode = Enum.ApplyStrokeMode.Border }, b)
	new("UIScale", { Scale = 1 }, b)
	return b
end

local function pop(obj: GuiObject, from: number)
	local sc = obj:FindFirstChildOfClass("UIScale") or new("UIScale", {}, obj)
	sc.Scale = from
	TweenService:Create(sc, TweenInfo.new(0.35, Enum.EasingStyle.Back, Enum.EasingDirection.Out), { Scale = 1 }):Play()
end

local function myTeam(): number?
	local t = player:GetAttribute("VoetbalTeam")
	return if type(t) == "number" then t else nil
end

local function playing(): boolean
	return myTeam() ~= nil and stateFolder:GetAttribute("State") == ModeShared.STATE.Running
end

-- 2D sound through the Audio API, with a Sound fallback
local function playSound(asset: string, speed: number, volume: number, fadeAfter: number?)
	local ok = pcall(function()
		local out = SoundService:FindFirstChild("VoetbalOutput")
		if not out then
			out = Instance.new("AudioDeviceOutput")
			out.Name = "VoetbalOutput"
			out.Parent = SoundService
		end
		local ap = Instance.new("AudioPlayer")
		ap.Asset = asset
		ap.PlaybackSpeed = speed
		ap.Volume = volume
		ap.Parent = SoundService
		local wire = Instance.new("Wire")
		wire.SourceInstance = ap
		wire.TargetInstance = out
		wire.Parent = ap
		ap:Play()
		if fadeAfter then
			task.delay(fadeAfter, function()
				if ap.Parent then
					TweenService:Create(ap, TweenInfo.new(1.2), { Volume = 0 }):Play()
				end
			end)
		end
		task.delay((fadeAfter or 2) + 1.5, function()
			ap:Destroy()
		end)
	end)
	if not ok then
		local s = Instance.new("Sound")
		s.SoundId = asset
		s.PlaybackSpeed = speed
		s.Volume = volume
		s.Parent = SoundService
		s:Play()
		task.delay((fadeAfter or 2) + 1.5, function()
			s:Destroy()
		end)
	end
end

local function whistle(times: number)
	for i = 0, times - 1 do
		task.delay(i * 0.32, UiSound.chime, 2.4, 0.6)
		task.delay(i * 0.32 + 0.08, UiSound.chime, 2.2, 0.5)
	end
end

local function fanfare()
	for i, pitch in { 1.0, 1.26, 1.5, 2.0 } do
		task.delay((i - 1) * 0.11, UiSound.chime, pitch, 0.55)
	end
end

-- ── splash texts and confetti ─────────────────────────────────────────────

local function splash(title: string, sub: string?, color: Color3, seconds: number, big: boolean)
	for _, c in splashHolder:GetChildren() do
		c:Destroy()
	end
	local t = label(splashHolder, {
		Size = UDim2.fromScale(1, if big then 0.62 else 0.4),
		Position = UDim2.fromScale(0, 0),
		Text = title,
		TextColor3 = C.white,
	})
	new("UIStroke", { Color = color, Thickness = if big then 6 else 4 }, t)
	pop(t, 0.3)
	local s: TextLabel? = nil
	if sub then
		local sl = label(splashHolder, {
			Size = UDim2.fromScale(0.9, 0.22),
			Position = UDim2.fromScale(0.05, if big then 0.66 else 0.44),
			Text = sub,
			TextColor3 = C.gold,
			Font = Enum.Font.GothamBold,
		})
		new("UIStroke", { Color = C.navy, Thickness = 3 }, sl)
		s = sl
	end
	task.delay(seconds, function()
		if t.Parent then
			local info = TweenInfo.new(0.4)
			TweenService:Create(t, info, { TextTransparency = 1 }):Play()
			local st = t:FindFirstChildOfClass("UIStroke")
			if st then
				TweenService:Create(st, info, { Transparency = 1 }):Play()
			end
			if s then
				TweenService:Create(s, info, { TextTransparency = 1 }):Play()
				local ss = s:FindFirstChildOfClass("UIStroke")
				if ss then
					TweenService:Create(ss, info, { Transparency = 1 }):Play()
				end
			end
			task.wait(0.45)
			t:Destroy()
			if s then
				s:Destroy()
			end
		end
	end)
end

local function confetti()
	local colors = { C.red, C.white, C.gold, C.green }
	for i = 1, 70 do
		local size = math.random(8, 16)
		local f = new("Frame", {
			Size = UDim2.fromOffset(size, size * 0.6),
			Position = UDim2.new(math.random(), 0, -0.05, -math.random(0, 200)),
			BackgroundColor3 = colors[i % #colors + 1],
			Rotation = math.random(0, 360),
			BorderSizePixel = 0,
			ZIndex = 30,
		}, gui)
		local dur = 1.8 + math.random() * 1.4
		TweenService:Create(f, TweenInfo.new(dur, Enum.EasingStyle.Quad, Enum.EasingDirection.In), {
			Position = UDim2.fromScale(f.Position.X.Scale + (math.random() - 0.5) * 0.2, 1.05),
			Rotation = f.Rotation + math.random(-540, 540),
		}):Play()
		task.delay(dur, function()
			f:Destroy()
		end)
	end
end

-- ── the "SCOOR HIER" sign ─────────────────────────────────────────────────

local function clearSign()
	if signPart then
		signPart:Destroy()
		signPart = nil
	end
end

local function makeSign(pos: Vector3)
	clearSign()
	local p = new("Part", {
		Name = "VoetbalScoorHier",
		Size = Vector3.new(1, 1, 1),
		Transparency = 1,
		Anchored = true,
		CanCollide = false,
		CanQuery = false,
		CanTouch = false,
		CFrame = CFrame.new(pos + Vector3.new(0, 13, 0)),
	}, workspace)
	local bb = new("BillboardGui", {
		Size = UDim2.fromOffset(200, 70),
		AlwaysOnTop = true,
		MaxDistance = 600,
		LightInfluence = 0,
	}, p)
	local t = label(bb, {
		Name = "Text",
		Size = UDim2.fromScale(1, 1),
		Text = "⬇ SCOOR HIER ⬇",
		TextColor3 = C.gold,
	})
	new("UIStroke", { Color = C.navy, Thickness = 3 }, t)
	signPart = p
end

-- ── kicking ───────────────────────────────────────────────────────────────

local function power(): number
	return math.clamp((os.clock() - chargeStart) / FULL_CHARGE, 0, 1)
end

local function beginCharge(lob: boolean)
	if not playing() or charging then
		return
	end
	charging = true
	chargeLob = lob
	chargeStart = os.clock()
end

local function release()
	if not charging then
		return
	end
	charging = false
	local cam = workspace.CurrentCamera
	local look = if cam then cam.CFrame.LookVector else Vector3.new(0, 0, -1)
	local dir = Vector3.new(look.X, 0, look.Z)
	if dir.Magnitude < 0.05 then
		local char = player.Character
		local hrp = char and char:FindFirstChild("HumanoidRootPart")
		dir = if hrp and hrp:IsA("BasePart") then hrp.CFrame.LookVector else Vector3.new(0, 0, -1)
	end
	-- a quick tap is a gentle pass, holding makes it a shot
	local p = 0.15 + 0.85 * power()
	inputRemote:FireServer("kick", dir.Unit, p, chargeLob)
end

local function onAction(lob: boolean, down: boolean)
	if down then
		beginCharge(lob)
	elseif chargeLob == lob then
		release()
	end
end

local function buildInput()
	local ok, err = pcall(function()
		local ctx = Instance.new("InputContext")
		ctx.Name = "VoetbalTrap"
		ctx.Priority = 1300
		ctx.Sink = false
		ctx.Enabled = false
		local function action(name: string, keys: { string }, uiButton: GuiButton, lob: boolean)
			local a = Instance.new("InputAction")
			a.Name = name
			a.Parent = ctx
			for _, key in keys do
				pcall(function()
					local b = Instance.new("InputBinding")
					b.KeyCode = (Enum.KeyCode :: any)[key]
					b.Parent = a
				end)
			end
			local ub = Instance.new("InputBinding")
			ub.UIButton = uiButton
			ub.Parent = a
			a.StateChanged:Connect(function(state: any)
				onAction(lob, state == true)
			end)
		end
		action("Schiet", { "F", "MouseLeftButton", "ButtonR2" }, shootButton, false)
		action("Lob", { "Q", "ButtonL2" }, lobButton, true)
		ctx.Parent = gui
		inputContext = ctx
	end)
	if not ok then
		warn("Voetbal: InputContext unavailable, using buttons + UserInputService fallback:", err)
		shootButton.MouseButton1Down:Connect(function()
			onAction(false, true)
		end)
		shootButton.MouseButton1Up:Connect(function()
			onAction(false, false)
		end)
		lobButton.MouseButton1Down:Connect(function()
			onAction(true, true)
		end)
		lobButton.MouseButton1Up:Connect(function()
			onAction(true, false)
		end)
		local function isShoot(input: InputObject, processed: boolean): boolean
			local k = input.KeyCode
			return k == Enum.KeyCode.F
				or k == Enum.KeyCode.ButtonR2
				or (not processed and input.UserInputType == Enum.UserInputType.MouseButton1)
		end
		local function isLob(input: InputObject): boolean
			return input.KeyCode == Enum.KeyCode.Q or input.KeyCode == Enum.KeyCode.ButtonL2
		end
		UserInputService.InputBegan:Connect(function(input, processed)
			if isShoot(input, processed) then
				onAction(false, true)
			elseif isLob(input) then
				onAction(true, true)
			end
		end)
		UserInputService.InputEnded:Connect(function(input, processed)
			if isShoot(input, processed) then
				onAction(false, false)
			elseif isLob(input) then
				onAction(true, false)
			end
		end)
	end
end

local function controlsHint(): string
	local pref = UserInputService.PreferredInput
	if pref == Enum.PreferredInput.Touch then
		return "Loop tegen de bal om te dribbelen. Houd SCHIET ingedrukt voor een harde trap!"
	elseif pref == Enum.PreferredInput.Gamepad then
		return "Loop tegen de bal om te dribbelen. Houd R2 in voor een harde trap, L2 = lob!"
	end
	return "Loop tegen de bal om te dribbelen. Houd F of de muis in voor een harde trap, Q = lob!"
end

-- ── UI ────────────────────────────────────────────────────────────────────

local function buildUi()
	gui = new("ScreenGui", {
		Name = "Voetbal",
		ResetOnSpawn = false,
		IgnoreGuiInset = true,
		DisplayOrder = 4,
		Enabled = false,
		ZIndexBehavior = Enum.ZIndexBehavior.Sibling,
	}, player:WaitForChild("PlayerGui"))

	-- score bar under the status pill
	scoreBar = new("Frame", {
		Size = UDim2.fromOffset(380, 58),
		AnchorPoint = Vector2.new(0.5, 0),
		Position = UDim2.new(0.5, 0, 0, 132),
		BackgroundColor3 = C.navy,
		BackgroundTransparency = 0.05,
	}, gui)
	round(scoreBar, 18)
	new("UIStroke", { Color = C.white, Thickness = 2, Transparency = 0.2 }, scoreBar)
	local left = new("Frame", { Size = UDim2.fromScale(0.38, 1), BackgroundColor3 = C.red }, scoreBar)
	round(left, 18)
	label(left, {
		Size = UDim2.new(0.6, -8, 0.6, 0),
		Position = UDim2.new(0, 10, 0.2, 0),
		Text = "SVC",
		TextXAlignment = Enum.TextXAlignment.Left,
	})
	scoreA = label(left, { Size = UDim2.fromScale(0.35, 0.8), Position = UDim2.fromScale(0.62, 0.1), Text = "0" })
	local right = new("Frame", {
		Size = UDim2.fromScale(0.38, 1),
		Position = UDim2.fromScale(0.62, 0),
		BackgroundColor3 = C.green,
	}, scoreBar)
	round(right, 18)
	scoreB = label(right, { Size = UDim2.fromScale(0.35, 0.8), Position = UDim2.fromScale(0.03, 0.1), Text = "0" })
	label(right, {
		Size = UDim2.new(0.6, -8, 0.5, 0),
		Position = UDim2.fromScale(0.4, 0.25),
		Text = "Kerst-FC",
		TextXAlignment = Enum.TextXAlignment.Right,
	})
	clockLabel = label(scoreBar, {
		Size = UDim2.fromScale(0.22, 0.62),
		Position = UDim2.fromScale(0.39, 0.19),
		Text = "5:00",
		TextColor3 = C.gold,
	})
	teamLabel = label(gui, {
		Size = UDim2.fromOffset(380, 24),
		AnchorPoint = Vector2.new(0.5, 0),
		Position = UDim2.new(0.5, 0, 0, 194),
		Text = "",
		Font = Enum.Font.GothamBold,
	})
	new("UIStroke", { Color = C.navy, Thickness = 2 }, teamLabel)
	hintLabel = label(gui, {
		Size = UDim2.new(0.8, 0, 0, 30),
		AnchorPoint = Vector2.new(0.5, 1),
		Position = UDim2.new(0.5, 0, 1, -24),
		Text = "",
		Font = Enum.Font.GothamBold,
		Visible = false,
	})
	new("UIStroke", { Color = C.navy, Thickness = 3 }, hintLabel)

	-- kick buttons, bottom right (above the jump button area on phones)
	shootButton = button(gui, "⚽ SCHIET", C.red, {
		Size = UDim2.fromOffset(150, 150),
		AnchorPoint = Vector2.new(1, 1),
		Position = UDim2.new(1, -24, 1, -190),
	})
	lobButton = button(gui, "⤴ LOB", C.navyLight, {
		Size = UDim2.fromOffset(96, 96),
		AnchorPoint = Vector2.new(1, 1),
		Position = UDim2.new(1, -190, 1, -200),
	})
	powerBar = new("Frame", {
		Size = UDim2.fromOffset(150, 18),
		AnchorPoint = Vector2.new(1, 1),
		Position = UDim2.new(1, -24, 1, -352),
		BackgroundColor3 = C.navy,
		Visible = false,
	}, gui)
	round(powerBar, 9)
	new("UIStroke", { Color = C.white, Thickness = 2 }, powerBar)
	powerFill = new("Frame", {
		Size = UDim2.fromScale(0, 1),
		BackgroundColor3 = C.gold,
	}, powerBar)
	round(powerFill, 9)

	splashHolder = new("Frame", {
		Size = UDim2.fromScale(0.8, 0.3),
		AnchorPoint = Vector2.new(0.5, 0.5),
		Position = UDim2.fromScale(0.5, 0.42),
		BackgroundTransparency = 1,
		ZIndex = 20,
	}, gui)
	new("UISizeConstraint", { MaxSize = Vector2.new(900, 280) }, splashHolder)
end

-- ── updates ───────────────────────────────────────────────────────────────

local lastA, lastB = 0, 0

local function update()
	local on = playing()
	if gui.Enabled ~= on then
		gui.Enabled = on
		if not on then
			charging = false
			clearSign()
		end
	end
	local ctx = inputContext
	local live = on and stateFolder:GetAttribute("VoetbalFase") ~= "einde"
	if ctx and ctx.Enabled ~= live then
		ctx.Enabled = live
	end
	if not on then
		return
	end
	local a = stateFolder:GetAttribute("VoetbalSVC") or 0
	local b = stateFolder:GetAttribute("VoetbalKerst") or 0
	scoreA.Text = tostring(a)
	scoreB.Text = tostring(b)
	if a ~= lastA then
		pop(scoreA, 1.8)
	end
	if b ~= lastB then
		pop(scoreB, 1.8)
	end
	lastA, lastB = a, b
	local k = stateFolder:GetAttribute("VoetbalKlok") or 0
	local golden = stateFolder:GetAttribute("VoetbalGouden") == true
	clockLabel.Text = if golden then "⭐" .. ModeShared.clock(k) else ModeShared.clock(k)
	local team = myTeam() :: number
	local hasBall = stateFolder:GetAttribute("VoetbalBalId") == player.UserId
	teamLabel.Text = string.format(
		"Jij speelt voor %s%s%s",
		TEAM_NAMES[team],
		if golden then "  •  GOUDEN GOAL!" else "",
		if hasBall then "  •  ⚽ Jij hebt de bal!" else ""
	)
	teamLabel.TextColor3 = if hasBall then C.gold else C.white
	shootButton.BackgroundColor3 = if hasBall then C.green else C.red
	-- charging
	powerBar.Visible = charging
	if charging then
		local p = power()
		powerFill.Size = UDim2.fromScale(p, 1)
		powerFill.BackgroundColor3 = if p > 0.85 then C.red elseif p > 0.45 then C.gold else C.white
		local btn = if chargeLob then lobButton else shootButton
		local sc = btn:FindFirstChildOfClass("UIScale")
		if sc then
			sc.Scale = 1 + 0.12 * p
		end
		if os.clock() - chargeStart > AUTO_KICK then
			release()
		end
	else
		for _, btn in { shootButton, lobButton } do
			local sc = btn:FindFirstChildOfClass("UIScale")
			if sc and sc.Scale ~= 1 then
				sc.Scale = 1
			end
		end
	end
	hintLabel.Visible = os.clock() < hintUntil
end

local function near(pos: any): boolean
	if myTeam() then
		return true
	end
	local char = player.Character
	local hrp = char and char:FindFirstChild("HumanoidRootPart")
	return typeof(pos) == "Vector3"
		and hrp ~= nil
		and hrp:IsA("BasePart")
		and (hrp.Position - pos).Magnitude < SPLASH_RANGE
end

local function onEvent(kind: string, data: any)
	if kind == "start" then
		local team = data.team
		if typeof(data.attack) == "Vector3" then
			makeSign(data.attack)
		end
		hintLabel.Text = controlsHint()
		hintUntil = os.clock() + 14
		gui.Enabled = true
		splash(
			"Jij speelt voor " .. tostring(data.teamName or ""),
			"Scoor in het doel met het gouden bord! ⚽",
			TEAM_COLOR[team] or C.red,
			3,
			false
		)
	elseif kind == "countdown" then
		local n = tonumber(data.n) or 0
		if n > 0 then
			splash(tostring(n), tostring(data.text or ""), C.red, 0.85, true)
			UiSound.chime(1.2, 0.5)
		else
			splash(tostring(data.text or "AFTRAP!"), nil, C.green, 1.2, true)
			whistle(1)
		end
	elseif kind == "goal" then
		if not near(data.pos) then
			return
		end
		local team = tonumber(data.team) or 1
		local mine = myTeam() == team
		local sub
		if data.own then
			sub = string.format("Oeps, eigen doelpunt... punt voor %s!", tostring(data.teamName))
		elseif data.scorerId == player.UserId then
			sub = "JIJ scoort voor " .. tostring(data.teamName) .. "! 🎉"
		else
			sub = string.format("%s scoort voor %s!", tostring(data.scorer), tostring(data.teamName))
		end
		local score = data.score
		if type(score) == "table" then
			sub ..= string.format("   %d - %d", score[1] or 0, score[2] or 0)
		end
		splash(if data.golden then "GOUDEN GOAAAL!" else "GOAAAL!", sub, TEAM_COLOR[team] or C.red, 3.6, true)
		confetti()
		playSound(CHEER, 1, if mine or not myTeam() then 0.9 else 0.5, 2.6)
		fanfare()
	elseif kind == "out" then
		splash(tostring(data.text or "Uit!"), nil, C.navyLight, 1.4, false)
		whistle(1)
	elseif kind == "kick" then
		local p = tonumber(data.power) or 0.5
		playSound(KICK, 1.3 - p * 0.4, 0.4 + p * 0.5, nil)
	elseif kind == "end" then
		splash(tostring(data.text or "Fluitsignaal!"), "Goed gespeeld allemaal!", C.gold, 2.8, true)
		whistle(3)
		if myTeam() and data.winner == myTeam() then
			confetti()
			fanfare()
		end
	elseif kind == "done" then
		charging = false
		clearSign()
		gui.Enabled = false
	end
end

function Voetbal.Start()
	stateFolder = ReplicatedStorage:WaitForChild(ModeShared.STATE_FOLDER) :: Folder
	local remotes = ReplicatedStorage:WaitForChild(ModeShared.REMOTES_FOLDER)
	inputRemote = remotes:WaitForChild("VoetbalInput") :: RemoteEvent
	local eventRemote = remotes:WaitForChild("VoetbalEvent") :: RemoteEvent
	buildUi()
	buildInput()
	eventRemote.OnClientEvent:Connect(function(kind: string, data: any)
		if type(data) ~= "table" then
			return
		end
		local ok, err = pcall(onEvent, kind, data)
		if not ok then
			warn("Voetbal: event " .. tostring(kind) .. " failed:", err)
		end
	end)
	-- cheap: only does work while you play (or right after, to switch the UI off)
	RunService.Heartbeat:Connect(function()
		if gui.Enabled or myTeam() ~= nil then
			update()
		end
	end)
end

return Voetbal
