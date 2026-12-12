--!strict
-- Client side of "Penalty's tegen de Kerstman" (server: src/server/Modes/Penalties.luau):
--   * camera behind the shooter for everyone who plays
--   * the shooter aims in two taps: a reticle drifts over the goal (tap = aim), then a power bar swings
--     (tap in the green = power). Space / Enter / left click / gamepad A or R2 / the big SCHIET button, through
--     an InputContext that is only enabled while aiming
--   * the ball flight and Santa's dive are animated locally from the path the server sends, on every client
--   * "GOAL!" with confetti, a bulging net and a cheering crowd, or "Gered door de Kerstman! Ho ho ho!"
--   * a small scoreboard with a dot per penalty

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local SoundService = game:GetService("SoundService")
local TweenService = game:GetService("TweenService")
local UserInputService = game:GetService("UserInputService")

local ModeShared = require(ReplicatedStorage.Shared.ModeShared)
local UiSound = require(script.Parent.UiSound)

local C = ModeShared.COLORS

local CHEER = "rbxassetid://117750774203463" -- "crowd-cheering" from the Creator Store
local KICK = "rbxasset://sounds/action_jump_land.mp3" -- ships with the client
local SPLASH_RANGE = 220 -- non-players this close to the ball also see GOAL! / saved

local Penalties = {}

local player = Players.LocalPlayer
local gui: ScreenGui
local inputRemote: RemoteEvent

-- current turn (from the server's "turn" event)
local turn: { [string]: any }? = nil
local phase = "idle" -- idle | aim | power | sent
local phaseStart = 0
local lockedU, lockedV = 0, 0.5
local lastPress = 0

local santaSway: RBXScriptConnection? = nil
local animConn: RBXScriptConnection? = nil
local aimConn: RBXScriptConnection? = nil
local animToken = 0
local savedFov: number? = nil
local cameraTaken = false

-- UI pieces
local reticle: Frame
local hint: TextLabel
local powerFrame: Frame
local powerMarker: Frame
local shootButton: TextButton
local turnBanner: Frame
local turnText: TextLabel
local boardFrame: Frame
local inputContext: InputContext? = nil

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

local function popIn(obj: GuiObject, from: number?)
	local sc = obj:FindFirstChildOfClass("UIScale") or new("UIScale", {}, obj)
	sc.Scale = from or 0.5
	TweenService:Create(sc, TweenInfo.new(0.35, Enum.EasingStyle.Back, Enum.EasingDirection.Out), { Scale = 1 }):Play()
end

local function preferred(): string
	local ok, res = pcall(function()
		return UserInputService.PreferredInput
	end)
	if ok then
		if res == Enum.PreferredInput.Gamepad then
			return "gamepad"
		elseif res == Enum.PreferredInput.Touch then
			return "touch"
		end
		return "keyboard"
	end
	if UserInputService.GamepadEnabled and not UserInputService.KeyboardEnabled then
		return "gamepad"
	end
	return if UserInputService.TouchEnabled and not UserInputService.KeyboardEnabled then "touch" else "keyboard"
end

local function pressWord(): string
	local kind = preferred()
	if kind == "gamepad" then
		return "Druk op A"
	elseif kind == "touch" then
		return "Tik op SCHIET"
	end
	return "Klik (of spatie)"
end

local function isPlaying(): boolean
	return player:GetAttribute("ModeJoined") == true
end

local function nearSpot(t: { [string]: any }?): boolean
	if isPlaying() then
		return true
	end
	local char = player.Character
	local hrp = char and char:FindFirstChild("HumanoidRootPart")
	local home = t and t.ballHome
	if hrp and hrp:IsA("BasePart") and typeof(home) == "CFrame" then
		return (hrp.Position - home.Position).Magnitude < SPLASH_RANGE
	end
	return false
end

-- 2D sound through the Audio API, with a Sound fallback
local function playSound(asset: string, speed: number, volume: number, fadeAfter: number?)
	local ok = pcall(function()
		local out = SoundService:FindFirstChild("PenaltyOutput")
		if not out then
			out = Instance.new("AudioDeviceOutput")
			out.Name = "PenaltyOutput"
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
		task.delay((fadeAfter or 3) + 1.5, function()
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
		task.delay((fadeAfter or 3) + 1.5, function()
			s:Destroy()
		end)
	end
end

local function fanfare()
	for i, pitch in { 1.0, 1.26, 1.5, 2.0 } do
		task.delay((i - 1) * 0.11, UiSound.chime, pitch, 0.55)
	end
end

local function hoHoHo()
	for i = 0, 2 do
		task.delay(i * 0.22, UiSound.chime, 0.62 - i * 0.04, 0.55)
	end
end

-- ── camera ────────────────────────────────────────────────────────────────

local function takeCamera(cf: CFrame)
	local cam = workspace.CurrentCamera
	if not cameraTaken then
		savedFov = cam.FieldOfView
		cameraTaken = true
		cam.CameraType = Enum.CameraType.Scriptable
		TweenService:Create(
			cam,
			TweenInfo.new(0.8, Enum.EasingStyle.Quad, Enum.EasingDirection.Out),
			{ CFrame = cf, FieldOfView = 42 }
		):Play()
	else
		cam.CameraType = Enum.CameraType.Scriptable
		TweenService:Create(cam, TweenInfo.new(0.4, Enum.EasingStyle.Quad), { CFrame = cf, FieldOfView = 42 }):Play()
	end
end

local function giveCameraBack()
	if not cameraTaken then
		return
	end
	cameraTaken = false
	local cam = workspace.CurrentCamera
	cam.CameraType = Enum.CameraType.Custom
	cam.FieldOfView = savedFov or 70
	local char = player.Character
	local hum = char and char:FindFirstChildOfClass("Humanoid")
	if hum then
		cam.CameraSubject = hum
	end
end

-- ── goal geometry (same maths as the server) ─────────────────────────────

local function goalPoint(t: { [string]: any }, u: number, v: number): Vector3
	return (t.mouth :: Vector3) + (t.r :: Vector3) * (u * t.halfW) + Vector3.yAxis * (v * t.height)
end

-- ── Santa + ball animation ────────────────────────────────────────────────

-- the detailed keeper's clips (the built fallback Santa has no Animator and just tilts)
local santaAnimator: Animator? = nil
local santaTracks: { [string]: AnimationTrack } = {}

local function santaTrack(santa: Model, id: string): AnimationTrack?
	local hum = santa:FindFirstChildOfClass("Humanoid")
	local animator = hum and hum:FindFirstChildOfClass("Animator")
	if not animator then
		return nil
	end
	if animator ~= santaAnimator then
		santaAnimator = animator
		santaTracks = {}
	end
	local tr = santaTracks[id]
	if not tr then
		local ok, res = pcall(function()
			local a = Instance.new("Animation")
			a.AnimationId = id
			return (animator :: Animator):LoadAnimation(a)
		end)
		if not ok then
			return nil
		end
		tr = res
		tr.Looped = false
		santaTracks[id] = tr
	end
	return tr
end

local function stopSantaClips(fade: number)
	for _, tr in santaTracks do
		if tr.IsPlaying then
			tr:Stop(fade)
		end
	end
end

local function stopSway()
	if santaSway then
		santaSway:Disconnect()
		santaSway = nil
	end
end

local function startSway(santa: Model?, home: CFrame)
	stopSway()
	if not santa then
		return
	end
	local t0 = os.clock()
	santaSway = RunService.RenderStepped:Connect(function()
		if not santa.Parent then
			stopSway()
			return
		end
		local t = os.clock() - t0
		local x = math.sin(t * 2.2) * 1.6
		local hop = math.abs(math.sin(t * 4.4)) * 0.25
		santa:PivotTo(home * CFrame.new(x, hop, 0) * CFrame.Angles(0, 0, math.sin(t * 2.2) * -0.06))
	end)
end

local function bezier(a: Vector3, c: Vector3, b: Vector3, t: number): Vector3
	local s = 1 - t
	return a * (s * s) + c * (2 * s * t) + b * (t * t)
end

local function bulgeNet(net: BasePart?, dir: Vector3)
	if not net or not net.Parent then
		return
	end
	local orig = net:GetAttribute("PenaltyOrigin")
	if typeof(orig) ~= "CFrame" then
		orig = net.CFrame
		net:SetAttribute("PenaltyOrigin", orig)
	end
	local o = orig :: CFrame
	local out = TweenService:Create(net, TweenInfo.new(0.1, Enum.EasingStyle.Quad), { CFrame = o - dir * 1.6 })
	out:Play()
	out.Completed:Once(function()
		TweenService:Create(net, TweenInfo.new(0.7, Enum.EasingStyle.Elastic, Enum.EasingDirection.Out), { CFrame = o })
			:Play()
	end)
end

-- ── UI: splash, banner, board ─────────────────────────────────────────────

local function splash(text: string, kind: string)
	local isGoal = kind == "goal"
	local holder = new("Frame", {
		AnchorPoint = Vector2.new(0.5, 0.5),
		Position = UDim2.fromScale(0.5, 0.4),
		Size = UDim2.fromScale(if isGoal then 0.6 else 0.8, if isGoal then 0.22 else 0.2),
		BackgroundTransparency = 1,
		ZIndex = 30,
	}, gui)
	local l = label(holder, {
		Size = UDim2.fromScale(1, 1),
		Text = text,
		TextColor3 = if isGoal then C.gold else C.white,
		ZIndex = 31,
	})
	local stroke = new("UIStroke", { Color = if isGoal then C.red else C.navy, Thickness = 5 }, l)
	popIn(holder, 0.3)
	if isGoal then
		task.spawn(function()
			for i = 1, 6 do
				holder.Rotation = if i % 2 == 0 then 4 else -4
				task.wait(0.08)
			end
			holder.Rotation = 0
		end)
	end
	task.delay(2.2, function()
		local info = TweenInfo.new(0.4)
		TweenService:Create(l, info, { TextTransparency = 1 }):Play()
		TweenService:Create(stroke, info, { Transparency = 1 }):Play()
		task.wait(0.45)
		holder:Destroy()
	end)
end

local function showBanner(text: string)
	turnText.Text = text
	turnBanner.Visible = true
	popIn(turnBanner, 0.7)
end

local function drawBoard(list: { any }?, shots: number)
	for _, c in boardFrame:GetChildren() do
		if c:IsA("Frame") and c.Name == "Row" then
			c:Destroy()
		end
	end
	if type(list) ~= "table" or #list == 0 or not isPlaying() then
		boardFrame.Visible = false
		return
	end
	boardFrame.Visible = true
	for i, entry in list do
		local row = new("Frame", {
			Name = "Row",
			LayoutOrder = i,
			Size = UDim2.new(1, 0, 0, 30),
			BackgroundColor3 = if entry.userId == player.UserId then C.navyLight else C.navy,
			BackgroundTransparency = 0.1,
		}, boardFrame)
		round(row, 10)
		label(row, {
			Size = UDim2.new(0.42, -8, 1, -8),
			Position = UDim2.fromOffset(8, 4),
			Text = tostring(entry.name) .. (if entry.left then " (weg)" else ""),
			Font = Enum.Font.GothamBold,
			TextXAlignment = Enum.TextXAlignment.Left,
			TextTransparency = if entry.left then 0.5 else 0,
		})
		local dots = new("Frame", {
			Size = UDim2.new(0.58, -8, 1, -8),
			Position = UDim2.new(0.42, 0, 0, 4),
			BackgroundTransparency = 1,
		}, row)
		new("UIListLayout", {
			FillDirection = Enum.FillDirection.Horizontal,
			Padding = UDim.new(0, 4),
			VerticalAlignment = Enum.VerticalAlignment.Center,
			SortOrder = Enum.SortOrder.LayoutOrder,
		}, dots)
		local marks: { string } = {}
		for n = 1, shots do
			marks[n] = (entry.shots and entry.shots[n]) or ""
		end
		for _, m in (entry.sd or {}) do
			table.insert(marks, "S" .. m)
		end
		for n, m in marks do
			local scored = m == "G" or m == "SG"
			local missed = m == "M" or m == "SM"
			local dot = new("Frame", {
				LayoutOrder = n,
				Size = UDim2.fromOffset(20, 20),
				BackgroundColor3 = if scored then C.green elseif missed then C.red else C.grey,
				BackgroundTransparency = if m == "" then 0.5 else 0,
			}, dots)
			round(dot)
			if string.sub(m, 1, 1) == "S" then
				new("UIStroke", { Color = C.gold, Thickness = 2 }, dot)
			end
			label(dot, {
				Size = UDim2.fromScale(0.8, 0.8),
				Position = UDim2.fromScale(0.1, 0.1),
				Text = if scored then "✓" elseif missed then "✕" else "",
			})
		end
	end
end

-- ── aiming ────────────────────────────────────────────────────────────────

local function setAimUi(on: boolean)
	reticle.Visible = on
	hint.Visible = on
	powerFrame.Visible = on and phase == "power"
	shootButton.Visible = on
	if inputContext then
		inputContext.Enabled = on
	end
end

local function stopAim()
	if aimConn then
		aimConn:Disconnect()
		aimConn = nil
	end
	phase = "idle"
	setAimUi(false)
end

local function powerAt(t: number): number
	local period = 1.5
	local x = (t / period) % 1
	return if x < 0.5 then x * 2 else 2 - x * 2
end

local function aimAt(t: number, tr: { [string]: any }): (number, number)
	local u = math.sin(t * 1.5) * tr.uMax
	local mid = (tr.vMin + tr.vMax) / 2
	local amp = (tr.vMax - tr.vMin) / 2
	local v = mid + math.sin(t * 2.05 + 0.7) * amp
	return u, v
end

local function onPress()
	local now = os.clock()
	if now - lastPress < 0.3 then
		return
	end
	local tr = turn
	if not tr then
		return
	end
	if phase == "aim" then
		lastPress = now
		lockedU, lockedV = aimAt(now - phaseStart, tr)
		phase = "power"
		phaseStart = now
		UiSound.chime(1.3, 0.5)
		popIn(reticle, 1.4)
		local stroke = reticle:FindFirstChildOfClass("UIStroke")
		if stroke then
			stroke.Color = C.gold
		end
		hint.Text = "Kracht! " .. pressWord() .. " als het streepje in het GROENE stuk staat"
		powerFrame.Visible = true
		popIn(powerFrame, 0.8)
	elseif phase == "power" then
		lastPress = now
		local p = powerAt(now - phaseStart)
		phase = "sent"
		UiSound.chime(1.7, 0.5)
		inputRemote:FireServer("shoot", lockedU, lockedV, p)
		-- keep the locked reticle up until the kick; the rest goes away
		hint.Visible = false
		powerFrame.Visible = false
		shootButton.Visible = false
		if inputContext then
			inputContext.Enabled = false
		end
	end
end

local function startAim(tr: { [string]: any })
	stopAim()
	phase = "aim"
	phaseStart = os.clock()
	lastPress = os.clock()
	local stroke = reticle:FindFirstChildOfClass("UIStroke")
	if stroke then
		stroke.Color = C.red
	end
	hint.Text = "Richten! " .. pressWord() .. " als het rondje goed staat"
	setAimUi(true)
	shootButton.Text = if preferred() == "gamepad" then "Ⓐ\nSCHIET!" else "⚽\nSCHIET!"
	popIn(shootButton, 0.6)
	local green = tr.green :: Vector3
	local greenZone = powerFrame:FindFirstChild("Green") :: Frame
	greenZone.Position = UDim2.fromScale(green.X, 0)
	greenZone.Size = UDim2.fromScale(green.Y - green.X, 1)
	local over = powerFrame:FindFirstChild("Over") :: Frame
	over.Position = UDim2.fromScale(green.Z, 0)
	over.Size = UDim2.fromScale(1 - green.Z, 1)
	aimConn = RunService.RenderStepped:Connect(function()
		local now = os.clock()
		local u, v = lockedU, lockedV
		if phase == "aim" then
			u, v = aimAt(now - phaseStart, tr)
		elseif phase == "power" then
			powerMarker.Position = UDim2.fromScale(powerAt(now - phaseStart), 0.5)
		end
		local cam = workspace.CurrentCamera
		local sp, onScreen = cam:WorldToViewportPoint(goalPoint(tr, u, v))
		reticle.Visible = onScreen and phase ~= "idle"
		reticle.Position = UDim2.fromOffset(sp.X, sp.Y)
	end)
end

-- ── events ────────────────────────────────────────────────────────────────

local function onTurn(data: { [string]: any })
	turn = data
	animToken += 1
	if animConn then
		animConn:Disconnect()
		animConn = nil
	end
	-- fresh ball on the spot, Santa back in the middle
	local ball = data.ball
	if typeof(ball) == "Instance" and ball:IsA("BasePart") then
		ball.CFrame = data.ballHome
		local trail = ball:FindFirstChildOfClass("Trail")
		if trail then
			trail.Enabled = false
		end
	end
	local santa = data.santa
	stopSantaClips(0.2)
	startSway(if typeof(santa) == "Instance" and santa:IsA("Model") then santa else nil, data.santaHome)

	drawBoard(data.board, data.shots)
	if not isPlaying() then
		return
	end
	takeCamera(data.camera)
	local mine = data.shooterId == player.UserId
	local what = if data.sudden
		then "Sudden death!"
		elseif data.solo then string.format("Penalty %d van %d", data.round, data.shots)
		else string.format("Ronde %d van %d", data.round, data.shots)
	if mine then
		showBanner(what .. "  •  Jij bent!")
		startAim(data)
	else
		stopAim()
		showBanner(what .. "  •  " .. tostring(data.shooterName) .. " schiet")
	end
end

local function onKick(data: { [string]: any })
	if phase ~= "idle" then
		stopAim()
	end
	stopSway()
	animToken += 1
	local token = animToken
	if animConn then
		animConn:Disconnect()
		animConn = nil
	end
	local ball = if typeof(data.ball) == "Instance" and data.ball:IsA("BasePart") then data.ball :: BasePart else nil
	local santa = if typeof(data.santa) == "Instance" and data.santa:IsA("Model") then data.santa :: Model else nil
	local segments = data.segments :: { { Vector3 } }
	local santaFrom = if santa then santa:GetPivot() else data.santaHome :: CFrame
	local santaTo = data.santaTarget :: CFrame
	local santaHome = data.santaHome :: CFrame
	local flight = data.flight :: number
	local react = 0.12
	local dive = if santa and type(data.santaAnim) == "string" then santaTrack(santa, data.santaAnim) else nil
	local cheer = if santa and type(data.santaCheer) == "string" then santaTrack(santa, data.santaCheer) else nil
	local diveStarted, gotUp, cheered = false, false, false
	local close = nearSpot(data)
	if close then
		playSound(KICK, 1.5, 0.8)
	end
	local trail = ball and ball:FindFirstChildOfClass("Trail")
	if trail then
		trail.Enabled = true
	end

	local t0 = os.clock()
	local hitDone = false
	local spin = 0
	animConn = RunService.RenderStepped:Connect(function(dt)
		if token ~= animToken then
			return
		end
		local t = os.clock() - t0
		-- ball along its segments
		if ball and ball.Parent then
			local acc = 0
			local pos = segments[#segments][3]
			for _, s in segments do
				local dur = s[4].X
				if t < acc + dur then
					pos = bezier(s[1], s[2], s[3], math.clamp((t - acc) / dur, 0, 1))
					break
				end
				acc += dur
			end
			spin += dt * 14
			ball.CFrame = CFrame.new(pos) * CFrame.Angles(spin, spin * 0.3, 0)
		end
		-- Santa: wait a moment, dive (the clip's reach lands when the ball arrives), lie there, get up, maybe cheer
		if dive and not diveStarted and t >= react then
			diveStarted = true
			stopSantaClips(0.1)
			dive:Play(0.1)
			dive:AdjustSpeed((tonumber(data.santaPeak) or 1.5) / math.max(flight - react, 0.2))
		end
		if dive and not gotUp and t >= flight + 1.3 then
			gotUp = true
			dive:Stop(0.4)
		end
		if cheer and not cheered and t >= flight + 1.6 then
			cheered = true
			cheer:Play(0.2)
			cheer:AdjustSpeed(1.3)
		end
		if santa and santa.Parent then
			local cf
			if t < react then
				cf = santaFrom
			elseif t < flight then
				local a = math.clamp((t - react) / math.max(flight - react, 0.05), 0, 1)
				a = 1 - (1 - a) * (1 - a)
				cf = santaFrom:Lerp(santaTo, a)
			elseif t < flight + 1.3 then
				cf = santaTo
			else
				local a = math.clamp((t - flight - 1.3) / 0.6, 0, 1)
				a = a * a * (3 - 2 * a)
				cf = santaTo:Lerp(santaHome, a)
			end
			santa:PivotTo(cf)
		end
		if not hitDone and t >= flight then
			hitDone = true
			if trail then
				trail.Enabled = false
			end
			if data.outcome == "goal" then
				bulgeNet(
					if typeof(data.netBack) == "Instance" then data.netBack :: BasePart else nil,
					data.goalDir :: Vector3
				)
				local c = data.confetti
				if typeof(c) == "Instance" then
					local e = c:FindFirstChildOfClass("ParticleEmitter")
					if e then
						e:Emit(90)
					end
				end
			end
			if close then
				if data.outcome == "goal" then
					splash(data.text, "goal")
					playSound(CHEER, 1, 0.9, 2.4)
					fanfare()
				else
					splash(data.text, data.outcome)
					if data.outcome == "save" then
						hoHoHo()
					else
						UiSound.chime(0.7, 0.5)
					end
				end
			end
			drawBoard(data.board, (turn and turn.shots) or 5)
		end
		if t > flight + 2.6 and animConn then
			animConn:Disconnect()
			animConn = nil
			-- put the ball back on the spot (the server copy never left it)
			if ball and ball.Parent and turn then
				ball.CFrame = turn.ballHome
			end
		end
	end)
end

local function onDone()
	turn = nil
	animToken += 1
	if animConn then
		animConn:Disconnect()
		animConn = nil
	end
	stopAim()
	stopSway()
	stopSantaClips(0)
	santaAnimator = nil
	santaTracks = {}
	turnBanner.Visible = false
	boardFrame.Visible = false
	giveCameraBack()
end

-- ── build UI ──────────────────────────────────────────────────────────────

local function buildUi()
	gui = new("ScreenGui", {
		Name = "Penalties",
		ResetOnSpawn = false,
		IgnoreGuiInset = true,
		DisplayOrder = 8,
		ZIndexBehavior = Enum.ZIndexBehavior.Sibling,
	}, player:WaitForChild("PlayerGui"))

	-- reticle: red ring with a white dot, centred on its position
	reticle = new("Frame", {
		AnchorPoint = Vector2.new(0.5, 0.5),
		Size = UDim2.fromOffset(58, 58),
		BackgroundColor3 = C.white,
		BackgroundTransparency = 0.75,
		Visible = false,
		ZIndex = 5,
	}, gui)
	round(reticle)
	new("UIStroke", { Color = C.red, Thickness = 5 }, reticle)
	local dot = new("Frame", {
		AnchorPoint = Vector2.new(0.5, 0.5),
		Position = UDim2.fromScale(0.5, 0.5),
		Size = UDim2.fromOffset(12, 12),
		BackgroundColor3 = C.white,
		ZIndex = 6,
	}, reticle)
	round(dot)
	new("UIStroke", { Color = C.red, Thickness = 2 }, dot)

	-- instruction pill near the bottom
	hint = label(gui, {
		AnchorPoint = Vector2.new(0.5, 1),
		Position = UDim2.new(0.5, 0, 1, -150),
		Size = UDim2.new(0.8, 0, 0, 44),
		BackgroundTransparency = 0.1,
		BackgroundColor3 = C.navy,
		Text = "",
		Visible = false,
		ZIndex = 5,
	})
	new("UISizeConstraint", { MaxSize = Vector2.new(640, 44) }, hint)
	round(hint, 22)
	new("UIStroke", { Color = C.red, Thickness = 2, ApplyStrokeMode = Enum.ApplyStrokeMode.Border }, hint)
	new("UIPadding", {
		PaddingTop = UDim.new(0, 8),
		PaddingBottom = UDim.new(0, 8),
		PaddingLeft = UDim.new(0, 16),
		PaddingRight = UDim.new(0, 16),
	}, hint)

	-- power bar: red (soft) .. green (good) .. red (too hard)
	powerFrame = new("Frame", {
		AnchorPoint = Vector2.new(0.5, 1),
		Position = UDim2.new(0.5, 0, 1, -90),
		Size = UDim2.new(0.6, 0, 0, 40),
		BackgroundColor3 = Color3.fromRGB(230, 140, 40),
		Visible = false,
		ZIndex = 5,
	}, gui)
	new("UISizeConstraint", { MaxSize = Vector2.new(460, 40) }, powerFrame)
	round(powerFrame, 12)
	new("UIStroke", { Color = C.white, Thickness = 3 }, powerFrame)
	local soft = new("Frame", {
		Name = "Soft",
		Size = UDim2.fromScale(0.3, 1),
		BackgroundColor3 = C.redDark,
		ZIndex = 6,
	}, powerFrame)
	round(soft, 12)
	local green =
		new("Frame", { Name = "Green", BackgroundColor3 = C.green, BorderSizePixel = 0, ZIndex = 6 }, powerFrame)
	label(green, { Size = UDim2.fromScale(1, 0.7), Position = UDim2.fromScale(0, 0.15), Text = "GOED!", ZIndex = 7 })
	local over = new("Frame", { Name = "Over", BackgroundColor3 = C.red, ZIndex = 6 }, powerFrame)
	round(over, 12)
	label(powerFrame, {
		Size = UDim2.fromScale(0.28, 0.6),
		Position = UDim2.fromScale(0.01, 0.2),
		Text = "zacht",
		Font = Enum.Font.GothamBold,
		ZIndex = 7,
	})
	powerMarker = new("Frame", {
		AnchorPoint = Vector2.new(0.5, 0.5),
		Position = UDim2.fromScale(0, 0.5),
		Size = UDim2.new(0, 10, 1, 16),
		BackgroundColor3 = C.white,
		ZIndex = 8,
	}, powerFrame)
	round(powerMarker, 5)
	new("UIStroke", { Color = C.navy, Thickness = 2 }, powerMarker)

	-- big round SCHIET button (touch, but clickable for everyone)
	shootButton = new("TextButton", {
		AnchorPoint = Vector2.new(1, 1),
		Position = UDim2.new(1, -28, 1, -60),
		Size = UDim2.fromOffset(128, 128),
		BackgroundColor3 = C.red,
		Text = "⚽\nSCHIET!",
		TextScaled = true,
		Font = Enum.Font.GothamBlack,
		TextColor3 = C.white,
		AutoButtonColor = true,
		Visible = false,
		ZIndex = 9,
	}, gui)
	round(shootButton)
	new("UIStroke", { Color = C.white, Thickness = 4, ApplyStrokeMode = Enum.ApplyStrokeMode.Border }, shootButton)
	new("UIPadding", {
		PaddingTop = UDim.new(0, 22),
		PaddingBottom = UDim.new(0, 22),
		PaddingLeft = UDim.new(0, 16),
		PaddingRight = UDim.new(0, 16),
	}, shootButton)

	-- whose turn
	turnBanner = new("Frame", {
		AnchorPoint = Vector2.new(0.5, 1),
		Position = UDim2.new(0.5, 0, 1, -204),
		Size = UDim2.new(0.7, 0, 0, 46),
		BackgroundColor3 = C.red,
		Visible = false,
		ZIndex = 5,
	}, gui)
	new("UISizeConstraint", { MaxSize = Vector2.new(520, 46) }, turnBanner)
	round(turnBanner, 23)
	new("UIStroke", { Color = C.white, Thickness = 3 }, turnBanner)
	turnText = label(turnBanner, {
		Size = UDim2.new(1, -24, 1, -12),
		Position = UDim2.fromOffset(12, 6),
		Text = "",
		ZIndex = 6,
	})

	-- scoreboard on the left
	boardFrame = new("Frame", {
		AnchorPoint = Vector2.new(0, 0.5),
		Position = UDim2.new(0, 12, 0.62, 0),
		Size = UDim2.fromOffset(300, 0),
		AutomaticSize = Enum.AutomaticSize.Y,
		BackgroundColor3 = C.navy,
		BackgroundTransparency = 0.15,
		Visible = false,
		ZIndex = 4,
	}, gui)
	round(boardFrame, 16)
	new("UIStroke", { Color = C.red, Thickness = 2 }, boardFrame)
	new("UIPadding", {
		PaddingTop = UDim.new(0, 8),
		PaddingBottom = UDim.new(0, 8),
		PaddingLeft = UDim.new(0, 8),
		PaddingRight = UDim.new(0, 8),
	}, boardFrame)
	new("UIListLayout", { Padding = UDim.new(0, 5), SortOrder = Enum.SortOrder.LayoutOrder }, boardFrame)
	label(boardFrame, {
		LayoutOrder = 0,
		Size = UDim2.new(1, 0, 0, 26),
		Text = "🎅 Penalty's tegen de Kerstman",
		TextColor3 = C.gold,
	})
end

-- one InputContext for every device while aiming; the SCHIET button is a UIButton binding
local function buildInput()
	local ok, err = pcall(function()
		local ctx = Instance.new("InputContext")
		ctx.Name = "PenaltyShoot"
		ctx.Priority = 1500
		ctx.Sink = true
		ctx.Enabled = false
		local action = Instance.new("InputAction")
		action.Name = "Shoot"
		action.Parent = ctx
		for _, key in { "Space", "Return", "ButtonA", "ButtonR2", "MouseLeftButton" } do
			pcall(function()
				local b = Instance.new("InputBinding")
				b.KeyCode = (Enum.KeyCode :: any)[key]
				b.Parent = action
			end)
		end
		local tb = Instance.new("InputBinding")
		tb.UIButton = shootButton
		tb.Parent = action
		action.Pressed:Connect(onPress)
		ctx.Parent = gui
		inputContext = ctx
	end)
	if not ok then
		warn("Penalties: InputContext unavailable, using button + UserInputService fallback:", err)
		shootButton.Activated:Connect(onPress)
		UserInputService.InputBegan:Connect(function(input, processed)
			if phase ~= "aim" and phase ~= "power" then
				return
			end
			local k = input.KeyCode
			if
				k == Enum.KeyCode.Space
				or k == Enum.KeyCode.ButtonA
				or k == Enum.KeyCode.ButtonR2
				or (not processed and input.UserInputType == Enum.UserInputType.MouseButton1)
			then
				onPress()
			end
		end)
	end
end

function Penalties.Start()
	local remotes = ReplicatedStorage:WaitForChild(ModeShared.REMOTES_FOLDER)
	local eventRemote = remotes:WaitForChild("PenaltyEvent") :: RemoteEvent
	inputRemote = remotes:WaitForChild("PenaltyInput") :: RemoteEvent
	buildUi()
	buildInput()
	eventRemote.OnClientEvent:Connect(function(kind: string, data: any)
		if type(data) ~= "table" then
			return
		end
		if kind == "turn" then
			onTurn(data)
		elseif kind == "kick" then
			onKick(data)
		elseif kind == "done" then
			onDone()
		end
	end)
	-- safety net: whatever happens, give the camera back once no mode is running or we left it
	local stateFolder = ReplicatedStorage:WaitForChild(ModeShared.STATE_FOLDER)
	stateFolder:GetAttributeChangedSignal("State"):Connect(function()
		if stateFolder:GetAttribute("State") ~= ModeShared.STATE.Running then
			onDone()
		end
	end)
	player:GetAttributeChangedSignal("ModeJoined"):Connect(function()
		if not isPlaying() then
			onDone()
		end
	end)
end

return Penalties
