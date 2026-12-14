--!strict
-- Client side of the shared ball (rules: ReplicatedStorage.Shared.Ball, server: src/server/Ball). Switched on by
-- the player attribute BalSpel, for "Wedstrijd op veld 1" and the Dribbelparcours.
--
--   * Dribbling: while you have the ball your computer simulates it (the server gave you network ownership) and
--     Ball.dribble steers it every frame: just in front of your feet, a little touch out and back with every
--     step, curled round you on sharp turns. You lose it only by a tackle, a kick, or a clear mistake (it gets
--     stuck against a cone or board): then this client tells the server ("lost").
--   * Pickups: when a loose ball is at your feet on your own screen, this client claims it ("claim"). Your own
--     ball (Dribbelparcours) is dribbled at once; the server confirms.
--   * Actions (only the ones in BalActies):
--       SCHIET  hold for power (meter), aimed where the camera looks (look up to lift it); a little aim assist
--               towards the goal. Keyboard F / left click, gamepad R2, touch button.
--       PASS    to the best team-mate in the look direction. E / ButtonX.
--       LOB     tap = chip (over a hurdle), hold = long high ball. Q / L2.
--       SPRINT  hold, uses the stamina bar. Shift / L3 / L1.
--       TACKEL  sliding tackle when running fast, shoulder charge otherwise; short cooldown. R / ButtonB.
--   * Feedback: kick / touch / tackle sounds, a trail on hard shots (every ball, every client), an aim arrow
--     while charging, procedural leg swings (or the clips in Ball.ANIMS), a stumble after being tackled, and
--     BallClient.shake() for goals.

local CollectionService = game:GetService("CollectionService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local TweenService = game:GetService("TweenService")
local UserInputService = game:GetService("UserInputService")

local Ball = require(ReplicatedStorage.Shared.Ball)
local ModeShared = require(ReplicatedStorage.Shared.ModeShared)
local UiSound = require(script.Parent.UiSound)

local C = ModeShared.COLORS

local KICK_SOUND = "rbxasset://sounds/action_jump_land.mp3"
local WHOOSH = "rbxasset://sounds/swordlunge.wav"
local STUMBLE = "rbxasset://sounds/action_get_up.mp3"
local TRAIL_SPEED = 58

local BallClient = {}

local player = Players.LocalPlayer
local inputRemote: RemoteEvent
local gui: ScreenGui

-- ui
local touchHolder: Frame
local hintStrip: TextLabel
local staminaBar: Frame
local staminaFill: Frame
local powerBar: Frame
local powerFill: Frame
local powerText: TextLabel
local buttons: { [string]: TextButton } = {}
local tackleShade: Frame? = nil
local inputContext: InputContext? = nil

-- state
local active = false
local actions: { [string]: boolean } = {}
local ball: BasePart? = nil
local ballId = ""
local stamina = 1
local sprintHeld = false
local sprinting = false
local lastSprintAt = 0
local charging: string? = nil
local chargeStart = 0
local carry = Ball.newCarry()
local wasHolding = false
local lastHolderAttr: any = nil
local releaseUntil = 0 -- after my kick or a mistake: hands off, although the Holder attribute still says me
local predictUntil = 0 -- my own ball: dribble it already, the server confirms the claim within this time
local noClaimUntil = 0
local lastClaim = 0
local lastKick = 0
local lastTackle = -99
local tackleMover: Instance? = nil
local savedWalk: number? = nil
local walkHum: Humanoid? = nil
local wasStunned = false
local arrow: Part? = nil
local rayParams = RaycastParams.new()
rayParams.FilterType = Enum.RaycastFilterType.Exclude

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

local function character(): (Model?, Humanoid?, BasePart?)
	local char = player.Character
	local hum = char and char:FindFirstChildOfClass("Humanoid")
	local root = char and char:FindFirstChild("HumanoidRootPart")
	if char and hum and root and root:IsA("BasePart") and hum.Health > 0 then
		return char, hum, root
	end
	return nil, nil, nil
end

local function serverNow(): number
	return workspace:GetServerTimeNow()
end

local function stunned(): boolean
	local s = player:GetAttribute(Ball.P_STUN)
	return type(s) == "number" and serverNow() < s
end

local function findBall(): BasePart?
	local id = player:GetAttribute(Ball.P_ID)
	if type(id) ~= "string" then
		return nil
	end
	if ball and ball.Parent and ballId == id then
		return ball
	end
	ball = nil
	ballId = id
	for _, b in CollectionService:GetTagged(Ball.TAG) do
		if b:IsA("BasePart") and b:GetAttribute(Ball.A_ID) == id then
			ball = b
			break
		end
	end
	return ball
end

local function iHold(b: BasePart): boolean
	return b:GetAttribute(Ball.A_HOLDER) == player.UserId
end

local function iSimulate(b: BasePart): boolean
	return b:GetAttribute(Ball.A_OWNER) == player.UserId and not b.Anchored
end

-- do I have the ball on this screen? (held and not just released, or my own ball claimed a moment ago)
local function holdingNow(b: BasePart): boolean
	local now = os.clock()
	if iHold(b) then
		return now >= releaseUntil
	end
	return b:GetAttribute(Ball.A_HOLDER) == 0 and now < predictUntil
end

-- follow the server's Holder attribute
local trackedBall: BasePart? = nil
local function trackHolder(b: BasePart)
	if b ~= trackedBall then
		-- a new ball (e.g. a new Dribbelparcours run): nothing of the old ball's hand-off state carries over
		trackedBall = b
		lastHolderAttr = nil
		wasHolding = false
		releaseUntil, predictUntil, noClaimUntil = 0, 0, 0
	end
	local hv = b:GetAttribute(Ball.A_HOLDER)
	local now = os.clock()
	if hv ~= lastHolderAttr then
		lastHolderAttr = hv
		if hv == player.UserId then
			predictUntil = 0
		else
			releaseUntil = 0 -- my kick / mistake is confirmed, or someone else has it
			if hv ~= 0 then
				predictUntil = 0
			end
		end
	end
	if predictUntil > 0 and now >= predictUntil and hv ~= player.UserId then
		-- the server did not confirm my claim: wait a little before trying again
		predictUntil = 0
		noClaimUntil = now + 0.8
	end
end

-- hands off the ball for now (after a kick or a mistake)
local function letGo(now: number, noClaim: number)
	releaseUntil = now + 1.5
	predictUntil = 0
	noClaimUntil = now + noClaim
end

local function play3(asset: string, pitch: number, volume: number)
	UiSound.play(asset, pitch, volume)
end

-- ── camera shake ──────────────────────────────────────────────────────────

local shakeUntil = 0
local shakeMag = 0
local shakeLen = 1

function BallClient.shake(magnitude: number, seconds: number)
	shakeMag = math.max(shakeMag, magnitude)
	shakeLen = seconds
	shakeUntil = os.clock() + seconds
end

local function applyShake()
	local left = shakeUntil - os.clock()
	if left <= 0 then
		shakeMag = 0
		return
	end
	local cam = workspace.CurrentCamera
	if not cam then
		return
	end
	local k = shakeMag * (left / shakeLen)
	local t = os.clock() * 38
	cam.CFrame *= CFrame.Angles(
		math.noise(t, 0.3) * k * 0.04,
		math.noise(0.7, t) * k * 0.04,
		math.noise(t, 2.1) * k * 0.02
	)
end

-- ── animations ────────────────────────────────────────────────────────────

local tracks: { [string]: AnimationTrack } = {}
local trackHum: Humanoid? = nil
type Proc = { kind: string, t0: number, len: number }
local procs: { Proc } = {}

local function loadTrack(name: string): AnimationTrack?
	local id = (Ball.ANIMS :: any)[name]
	if type(id) ~= "string" or id == "" then
		return nil
	end
	local _, hum = character()
	if not hum then
		return nil
	end
	if trackHum ~= hum then
		tracks = {}
		trackHum = hum
	end
	if tracks[name] then
		return tracks[name]
	end
	local animator = hum:FindFirstChildOfClass("Animator")
	if not animator then
		return nil
	end
	local ok, track = pcall(function()
		local a = Instance.new("Animation")
		a.AnimationId = id
		return animator:LoadAnimation(a)
	end)
	if ok and track then
		track.Priority = Enum.AnimationPriority.Action2
		track.Looped = false
		tracks[name] = track
		return track
	end
	return nil
end

-- play a clip, or the procedural version of it
local function animate(name: string, len: number)
	local track = loadTrack(name)
	if track then
		track:Play(0.05)
		-- the clips are ~1 s long: squeeze them into the action's own length
		local length = if track.Length > 0 then track.Length else 1
		track:AdjustSpeed(length / len)
		return
	end
	for i = #procs, 1, -1 do
		if procs[i].kind == name then
			table.remove(procs, i)
		end
	end
	table.insert(procs, { kind = name, t0 = os.clock(), len = len })
end

local function joint(char: Model, partName: string, jointName: string): any
	local p = char:FindFirstChild(partName)
	local j = p and p:FindFirstChild(jointName)
	if j and (j:IsA("Motor6D") or j:IsA("AnimationConstraint")) then
		return j
	end
	return nil
end

-- 0 -> 1 -> 0 bump over t in [a, b]
local function bump(t: number, a: number, b: number): number
	if t <= a or t >= b then
		return 0
	end
	return math.sin((t - a) / (b - a) * math.pi)
end

local function applyProcs()
	if #procs == 0 then
		return
	end
	local char = player.Character
	if not char then
		procs = {}
		return
	end
	local hip = joint(char, "RightUpperLeg", "RightHip")
	local knee = joint(char, "RightLowerLeg", "RightKnee")
	local lhip = joint(char, "LeftUpperLeg", "LeftHip")
	local rootJ = joint(char, "LowerTorso", "Root")
	local waist = joint(char, "UpperTorso", "Waist")
	local now = os.clock()
	for i = #procs, 1, -1 do
		local pr = procs[i]
		local t = (now - pr.t0) / pr.len
		if t >= 1 then
			table.remove(procs, i)
			continue
		end
		local function add(j: any, cf: CFrame)
			if j then
				j.Transform = cf * j.Transform
			end
		end
		if pr.kind == "kick" or pr.kind == "pass" or pr.kind == "chip" then
			-- back-swing, then the leg whips through and follows on
			local back = bump(t, 0, 0.4)
			local through = bump(t, 0.3, 1)
			local big = if pr.kind == "kick" then 1 elseif pr.kind == "chip" then 0.85 else 0.6
			add(hip, CFrame.Angles(math.rad(-45 * back + 85 * big * through), 0, 0))
			add(knee, CFrame.Angles(math.rad(-70 * back), 0, 0))
			add(waist, CFrame.Angles(math.rad(-8 * through), math.rad(10 * back), 0))
		elseif pr.kind == "slide" then
			local k = bump(t, 0, 1) ^ 0.5
			add(rootJ, CFrame.new(0, -1.6 * k, 0) * CFrame.Angles(math.rad(62 * k), 0, math.rad(-8 * k)))
			add(hip, CFrame.Angles(math.rad(25 * k), 0, 0))
			add(lhip, CFrame.Angles(math.rad(-10 * k), 0, 0))
		elseif pr.kind == "shoulder" then
			local k = bump(t, 0, 1)
			add(waist, CFrame.Angles(math.rad(-22 * k), math.rad(-25 * k), math.rad(14 * k)))
		elseif pr.kind == "stumble" then
			local k = bump(t, 0, 1)
			add(waist, CFrame.Angles(math.rad(-25 * k), 0, math.rad(math.sin(t * 18) * 14 * k)))
		end
	end
end

-- ── kicking ───────────────────────────────────────────────────────────────

local function camLook(): Vector3
	local cam = workspace.CurrentCamera
	return if cam then cam.CFrame.LookVector else Vector3.new(0, 0, -1)
end

-- where a kick goes: the camera; on touch while running, where you run
local function aimDir(hum: Humanoid, root: BasePart): Vector3
	local d = Ball.flatUnit(camLook())
	if UserInputService.PreferredInput == Enum.PreferredInput.Touch and hum.MoveDirection.Magnitude > 0.3 then
		d = Ball.flatUnit(hum.MoveDirection)
	end
	if d == Vector3.zero then
		d = Ball.flatUnit(root.CFrame.LookVector)
	end
	return d
end

local function mates(): { Ball.Mate }
	local list = {}
	local mode = player:GetAttribute(Ball.P_PLAY)
	local team = player:GetAttribute(Ball.P_TEAM)
	for _, p in Players:GetPlayers() do
		if p ~= player and p:GetAttribute(Ball.P_PLAY) == mode and p:GetAttribute(Ball.P_TEAM) == team then
			local char = p.Character
			local r = char and char:FindFirstChild("HumanoidRootPart")
			if r and r:IsA("BasePart") then
				table.insert(list, { pos = r.Position, vel = r.AssemblyLinearVelocity })
			end
		end
	end
	return list
end

-- the kick that would happen now: kind, direction, power, loft
local function plan(kind: string, power: number, b: BasePart, hum: Humanoid, root: BasePart): (Vector3, number, number)
	local dir = aimDir(hum, root)
	local loft = 0
	if kind == "shoot" then
		loft = math.clamp(camLook().Y * 2.2 + 0.15, 0, 1)
		local goal = player:GetAttribute(Ball.P_GOAL)
		local halfW = player:GetAttribute(Ball.P_GOAL_W)
		if typeof(goal) == "CFrame" and type(halfW) == "number" then
			dir = Ball.assist(dir, b.Position, goal, halfW, Ball.ASSIST_ANGLE)
		end
	elseif kind == "pass" then
		local target = Ball.passTarget(b.Position, dir, mates())
		if target then
			local to = Ball.flat(target - b.Position)
			dir = Ball.flatUnit(to)
			power = Ball.passPower(to.Magnitude)
		else
			power = 0.3
		end
	end
	return dir, power, loft
end

local function canKickNow(b: BasePart, root: BasePart): boolean
	local d = Ball.flat(b.Position - root.Position).Magnitude
	if holdingNow(b) then
		return d < Ball.FEEL.HOLD_KICK_RANGE
	end
	local holder = b:GetAttribute(Ball.A_HOLDER)
	return holder == 0 and d < Ball.KICK_RANGE and b.Position.Y - root.Position.Y < 4
end

local function kick(kind: string, power: number)
	local now = os.clock()
	if now - lastKick < Ball.KICK_GAP or stunned() then
		return
	end
	local b = findBall()
	local _, hum, root = character()
	if not b or not hum or not root then
		return
	end
	lastKick = now
	local animName = if kind == "pass" then "pass" elseif kind == "lob" then "chip" else "kick"
	animate(animName, if kind == "shoot" then 0.5 else 0.42)
	if not canKickNow(b, root) then
		return -- a swing at thin air
	end
	local dir, p, loft = plan(kind, power, b, hum, root)
	if iSimulate(b) then
		-- straight from where the ball is (it is at your feet; your body does not touch it)
		local v = Ball.kickVelocity(kind, dir, p, loft)
		b.AssemblyLinearVelocity = v
		b.AssemblyAngularVelocity = Ball.spin(v)
	end
	letGo(now, 0.45)
	inputRemote:FireServer("kick", kind, dir, p, loft)
	play3(KICK_SOUND, 1.35 - p * 0.45, 0.35 + p * 0.5)
end

-- ── tackling ──────────────────────────────────────────────────────────────

local function tackle()
	local now = os.clock()
	if now - lastTackle < Ball.TACKLE_COOLDOWN or stunned() then
		return
	end
	local _, hum, root = character()
	if not hum or not root then
		return
	end
	lastTackle = now
	local speed = Ball.flat(root.AssemblyLinearVelocity).Magnitude
	local slide = speed > 17 or sprinting
	local dir = Ball.flatUnit(hum.MoveDirection)
	if dir == Vector3.zero then
		dir = Ball.flatUnit(root.CFrame.LookVector)
	end
	inputRemote:FireServer("tackle", dir)
	animate(if slide then "slide" else "shoulder", if slide then 0.7 else 0.3)
	play3(WHOOSH, if slide then 0.9 else 1.3, 0.35)
	-- a short burst forward (no ragdoll: the humanoid stays on its feet)
	if tackleMover then
		tackleMover:Destroy()
	end
	local att = Instance.new("Attachment")
	att.Name = "BalTackle"
	att.Parent = root
	local lv = Instance.new("LinearVelocity")
	lv.Attachment0 = att
	lv.VelocityConstraintMode = Enum.VelocityConstraintMode.Plane
	lv.PrimaryTangentAxis = Vector3.xAxis
	lv.SecondaryTangentAxis = Vector3.zAxis
	lv.RelativeTo = Enum.ActuatorRelativeTo.World
	lv.PlaneVelocity = Vector2.new(dir.X, dir.Z) * (if slide then Ball.SLIDE_SPEED else Ball.SHOULDER_SPEED)
	lv.MaxForce = 60000
	lv.Parent = att
	tackleMover = att
	hum.AutoRotate = false
	root.CFrame = CFrame.lookAt(root.Position, root.Position + dir)
	task.delay(if slide then 0.38 else 0.18, function()
		att:Destroy()
		if tackleMover == att then
			tackleMover = nil
		end
		if hum.Parent then
			hum.AutoRotate = true
		end
	end)
end

-- ── input ─────────────────────────────────────────────────────────────────

local function beginCharge(kind: string)
	if not active or charging or not actions[kind] then
		return
	end
	charging = kind
	chargeStart = os.clock()
end

local function chargePower(): number
	return math.clamp((os.clock() - chargeStart) / Ball.FULL_CHARGE, 0, 1)
end

local function releaseCharge(kind: string)
	if charging ~= kind then
		return
	end
	charging = nil
	local p = chargePower()
	if kind == "shoot" then
		p = 0.12 + 0.88 * p
	end
	kick(kind, p)
end

local function onAction(name: string, down: boolean)
	if not active then
		return
	end
	if name == "shoot" or name == "lob" then
		if down then
			beginCharge(name)
		else
			releaseCharge(name)
		end
	elseif name == "pass" then
		if down and actions.pass then
			kick("pass", 0.5)
		end
	elseif name == "sprint" then
		sprintHeld = down and actions.sprint == true
	elseif name == "tackle" then
		if down and actions.tackle then
			tackle()
		end
	end
end

local BINDINGS: { { name: string, action: string, keys: { string } } } = {
	{ name = "BalSchiet", action = "shoot", keys = { "F", "ButtonR2" } },
	{ name = "BalSchietMuis", action = "shoot", keys = { "MouseLeftButton" } },
	{ name = "BalPass", action = "pass", keys = { "E", "ButtonX" } },
	{ name = "BalLob", action = "lob", keys = { "Q", "ButtonL2" } },
	{ name = "BalSprint", action = "sprint", keys = { "LeftShift", "ButtonL3", "ButtonL1" } },
	{ name = "BalTackel", action = "tackle", keys = { "R", "ButtonB" } },
}

local function buildInput()
	local ok, err = pcall(function()
		local ctx = Instance.new("InputContext")
		ctx.Name = "BalControls"
		ctx.Priority = 1300
		ctx.Sink = false
		ctx.Enabled = false
		for _, def in BINDINGS do
			local a = Instance.new("InputAction")
			a.Name = def.name
			a.Parent = ctx
			for _, key in def.keys do
				pcall(function()
					local b = Instance.new("InputBinding")
					b.KeyCode = (Enum.KeyCode :: any)[key]
					b.Parent = a
				end)
			end
			local mouseOnly = def.name == "BalSchietMuis"
			a.StateChanged:Connect(function(state: any)
				-- a tap on a touch button can also look like a mouse click: ignore the mouse on touch screens
				if mouseOnly and UserInputService.PreferredInput == Enum.PreferredInput.Touch then
					return
				end
				onAction(def.action, state == true)
			end)
		end
		ctx.Parent = gui
		inputContext = ctx
	end)
	if not ok then
		warn("Ball: InputContext unavailable, using UserInputService:", err)
		local map: { [Enum.KeyCode]: string } = {
			[Enum.KeyCode.F] = "shoot",
			[Enum.KeyCode.ButtonR2] = "shoot",
			[Enum.KeyCode.E] = "pass",
			[Enum.KeyCode.ButtonX] = "pass",
			[Enum.KeyCode.Q] = "lob",
			[Enum.KeyCode.ButtonL2] = "lob",
			[Enum.KeyCode.LeftShift] = "sprint",
			[Enum.KeyCode.ButtonL3] = "sprint",
			[Enum.KeyCode.ButtonL1] = "sprint",
			[Enum.KeyCode.R] = "tackle",
			[Enum.KeyCode.ButtonB] = "tackle",
		}
		local function which(input: InputObject, processed: boolean): string?
			local a = map[input.KeyCode]
			if a then
				return a
			end
			if
				not processed
				and input.UserInputType == Enum.UserInputType.MouseButton1
				and UserInputService.PreferredInput ~= Enum.PreferredInput.Touch
			then
				return "shoot"
			end
			return nil
		end
		UserInputService.InputBegan:Connect(function(input, processed)
			local a = which(input, processed)
			if a then
				onAction(a, true)
			end
		end)
		UserInputService.InputEnded:Connect(function(input, processed)
			local a = which(input, processed)
			if a then
				onAction(a, false)
			end
		end)
	end
	-- touch buttons always work through their own events (also when the InputContext exists)
	for action, btn in buttons do
		btn.InputBegan:Connect(function(io: InputObject)
			if io.UserInputType == Enum.UserInputType.Touch or io.UserInputType == Enum.UserInputType.MouseButton1 then
				onAction(action, true)
			end
		end)
		btn.InputEnded:Connect(function(io: InputObject)
			if io.UserInputType == Enum.UserInputType.Touch or io.UserInputType == Enum.UserInputType.MouseButton1 then
				onAction(action, false)
			end
		end)
	end
end

-- ── UI ────────────────────────────────────────────────────────────────────

local function bigButton(action: string, text: string, color: Color3, size: number, pos: UDim2)
	local b = new("TextButton", {
		Name = action,
		Size = UDim2.fromOffset(size, size),
		AnchorPoint = Vector2.new(1, 1),
		Position = pos,
		BackgroundColor3 = color,
		BackgroundTransparency = 0.1,
		Text = text,
		TextScaled = true,
		Font = Enum.Font.GothamBlack,
		TextColor3 = C.white,
		AutoButtonColor = true,
		Active = true,
	}, touchHolder)
	round(b)
	new("UIPadding", {
		PaddingTop = UDim.new(0.24, 0),
		PaddingBottom = UDim.new(0.24, 0),
		PaddingLeft = UDim.new(0.12, 0),
		PaddingRight = UDim.new(0.12, 0),
	}, b)
	new("UIStroke", { Color = C.white, Thickness = 3, ApplyStrokeMode = Enum.ApplyStrokeMode.Border }, b)
	new("UIScale", { Scale = 1 }, b)
	buttons[action] = b
	return b
end

local function buildUi()
	gui = new("ScreenGui", {
		Name = "Bal",
		ResetOnSpawn = false,
		IgnoreGuiInset = true,
		DisplayOrder = 5,
		Enabled = false,
		ZIndexBehavior = Enum.ZIndexBehavior.Sibling,
	}, player:WaitForChild("PlayerGui"))

	touchHolder = new("Frame", { Size = UDim2.fromScale(1, 1), BackgroundTransparency = 1, Visible = false }, gui)
	bigButton("shoot", "⚽ SCHIET", C.red, 132, UDim2.new(1, -22, 1, -178))
	bigButton("lob", "⤴ LOB", C.navyLight, 88, UDim2.new(1, -166, 1, -160))
	bigButton("pass", "➜ PASS", C.green, 88, UDim2.new(1, -166, 1, -258))
	bigButton("tackle", "💥 TACKEL", C.navy, 88, UDim2.new(1, -44, 1, -322))
	bigButton("sprint", "⚡ SPRINT", Color3.fromRGB(230, 150, 30), 88, UDim2.new(1, -264, 1, -168))
	local shade = new("Frame", {
		Name = "Cooldown",
		Size = UDim2.fromScale(1, 0),
		AnchorPoint = Vector2.new(0, 1),
		Position = UDim2.fromScale(0, 1),
		BackgroundColor3 = Color3.new(0, 0, 0),
		BackgroundTransparency = 0.45,
		ZIndex = 3,
	}, buttons.tackle)
	round(shade)
	tackleShade = shade

	hintStrip = new("TextLabel", {
		Size = UDim2.new(0.9, 0, 0, 24),
		AnchorPoint = Vector2.new(0.5, 1),
		Position = UDim2.new(0.5, 0, 1, -8),
		BackgroundTransparency = 1,
		TextScaled = true,
		Font = Enum.Font.GothamBold,
		TextColor3 = C.white,
		Text = "",
	}, gui)
	new("UISizeConstraint", { MaxSize = Vector2.new(820, 24) }, hintStrip)
	new("UIStroke", { Color = C.navy, Thickness = 2 }, hintStrip)

	staminaBar = new("Frame", {
		Size = UDim2.fromOffset(240, 14),
		AnchorPoint = Vector2.new(0.5, 1),
		Position = UDim2.new(0.5, 0, 1, -40),
		BackgroundColor3 = C.navy,
		BackgroundTransparency = 0.15,
	}, gui)
	round(staminaBar, 7)
	new("UIStroke", { Color = C.white, Thickness = 2, Transparency = 0.2 }, staminaBar)
	staminaFill =
		new("Frame", { Size = UDim2.fromScale(1, 1), BackgroundColor3 = Color3.fromRGB(230, 150, 30) }, staminaBar)
	round(staminaFill, 7)
	new("TextLabel", {
		Size = UDim2.new(0, 60, 1, 4),
		Position = UDim2.fromOffset(-66, -2),
		BackgroundTransparency = 1,
		Text = "⚡",
		TextScaled = true,
		TextXAlignment = Enum.TextXAlignment.Right,
		TextColor3 = C.white,
	}, staminaBar)

	powerBar = new("Frame", {
		Size = UDim2.fromOffset(300, 26),
		AnchorPoint = Vector2.new(0.5, 1),
		Position = UDim2.new(0.5, 0, 1, -66),
		BackgroundColor3 = C.navy,
		Visible = false,
	}, gui)
	round(powerBar, 13)
	new("UIStroke", { Color = C.white, Thickness = 3 }, powerBar)
	powerFill = new("Frame", { Size = UDim2.fromScale(0, 1), BackgroundColor3 = C.gold }, powerBar)
	round(powerFill, 13)
	powerText = new("TextLabel", {
		Size = UDim2.fromScale(1, 1),
		BackgroundTransparency = 1,
		Text = "",
		TextScaled = true,
		Font = Enum.Font.GothamBlack,
		TextColor3 = C.white,
		ZIndex = 3,
	}, powerBar)
	new("UIStroke", { Color = C.navy, Thickness = 2 }, powerText)
end

local function hintText(): string
	local pref = UserInputService.PreferredInput
	local parts = {}
	local gp = pref == Enum.PreferredInput.Gamepad
	if actions.shoot then
		table.insert(parts, if gp then "R2 schiet (vasthouden)" else "F / klik: schiet (vasthouden)")
	end
	if actions.pass then
		table.insert(parts, if gp then "X pass" else "E pass")
	end
	if actions.lob then
		table.insert(parts, if gp then "L2 lob" else "Q lob")
	end
	if actions.sprint then
		table.insert(parts, if gp then "L3 sprint" else "Shift sprint")
	end
	if actions.tackle then
		table.insert(parts, if gp then "B tackel" else "R tackel")
	end
	return table.concat(parts, "   •   ")
end

local function refreshLayout()
	local touch = UserInputService.PreferredInput == Enum.PreferredInput.Touch
	touchHolder.Visible = touch
	hintStrip.Visible = not touch
	hintStrip.Text = hintText()
	for action, btn in buttons do
		btn.Visible = actions[action] == true
	end
end

-- ── aim arrow ─────────────────────────────────────────────────────────────

local function updateArrow(b: BasePart?, hum: Humanoid?, root: BasePart?)
	if not (charging and b and hum and root and canKickNow(b, root)) then
		if arrow then
			arrow:Destroy()
			arrow = nil
		end
		return
	end
	if not arrow then
		arrow = new("Part", {
			Name = "BalRichting",
			Anchored = true,
			CanCollide = false,
			CanQuery = false,
			CanTouch = false,
			CastShadow = false,
			Material = Enum.Material.Neon,
			Color = C.gold,
			Transparency = 0.25,
			Size = Vector3.new(0.5, 0.12, 6),
		}, workspace)
	end
	local p = chargePower()
	local dir = plan(charging, p, b, hum, root)
	local len = 5 + p * 12
	local from = Vector3.new(b.Position.X, b.Position.Y - Ball.RADIUS + 0.15, b.Position.Z)
	local a = arrow :: Part
	a.Size = Vector3.new(0.5, 0.12, len)
	a.CFrame = CFrame.lookAt(from + dir * (len / 2 + 1.2), from + dir * (len + 2))
	a.Color = if p > 0.85 then C.red elseif p > 0.45 then C.gold else C.white
end

-- ── per frame ─────────────────────────────────────────────────────────────

local function setActive(on: boolean)
	if active == on then
		return
	end
	active = on
	gui.Enabled = on
	if inputContext then
		inputContext.Enabled = on
	end
	charging = nil
	sprintHeld = false
	sprinting = false
	stamina = 1
	if on then
		actions = Ball.actions(player:GetAttribute(Ball.P_ACTIONS))
		refreshLayout()
	else
		if walkHum and walkHum.Parent and savedWalk then
			walkHum.WalkSpeed = savedWalk
		end
		walkHum, savedWalk = nil, nil
		ball = nil
		wasHolding = false
		lastHolderAttr = nil
		releaseUntil, predictUntil, noClaimUntil = 0, 0, 0
		updateArrow(nil, nil, nil)
	end
end

local function grounded(b: BasePart, char: Model?): boolean
	rayParams.FilterDescendantsInstances = if char then { b, char } else { b }
	rayParams.CollisionGroup = Ball.GROUP
	local hit = workspace:Raycast(b.Position, Vector3.new(0, -(Ball.RADIUS + 0.7), 0), rayParams)
	return hit ~= nil
end

local function stepMovement(dt: number, hum: Humanoid, holding: boolean)
	if walkHum ~= hum then
		if walkHum and walkHum.Parent and savedWalk then
			walkHum.WalkSpeed = savedWalk
		end
		walkHum = hum
		savedWalk = hum.WalkSpeed
	end
	local now = os.clock()
	local moving = hum.MoveDirection.Magnitude > 0.1
	if sprintHeld and moving and (sprinting or stamina > Ball.STAMINA_MIN) and stamina > 0 then
		sprinting = true
		stamina = math.max(0, stamina - Ball.STAMINA_DRAIN * dt)
		lastSprintAt = now
	else
		sprinting = false
		if now - lastSprintAt > Ball.STAMINA_DELAY then
			stamina = math.min(1, stamina + Ball.STAMINA_REGEN * dt)
		end
	end
	local speed = if sprinting then Ball.SPRINT else Ball.WALK
	if holding then
		speed *= Ball.WITH_BALL
	end
	local st = stunned()
	if st then
		speed = Ball.STUN_SPEED
		if not wasStunned then
			animate("stumble", Ball.STUN_SECONDS)
			play3(STUMBLE, 1.1, 0.5)
		end
	end
	wasStunned = st
	if hum.WalkSpeed ~= speed then
		hum.WalkSpeed = speed
	end
end

-- a loose ball at my feet (on my screen, so without lag): ask the server for it
local function tryClaim(b: BasePart, root: BasePart, now: number)
	if
		b:GetAttribute(Ball.A_HOLDER) ~= 0
		or b.Anchored
		or now < noClaimUntil
		or now - lastClaim < Ball.FEEL.CLAIM_GAP
		or stunned()
	then
		return
	end
	local rel = b.Position - root.Position
	if Ball.flat(rel).Magnitude > Ball.FEEL.PICKUP or rel.Y > 2.5 then
		return
	end
	lastClaim = now
	inputRemote:FireServer("claim")
	if b:GetAttribute(Ball.A_PERSONAL) == player.UserId and iSimulate(b) then
		predictUntil = now + Ball.FEEL.CLAIM_PREDICT
	end
end

local function stepBall(dt: number, b: BasePart, char: Model, hum: Humanoid, root: BasePart)
	trackHolder(b)
	local now = os.clock()
	local holding = holdingNow(b)
	if holding ~= wasHolding then
		wasHolding = holding
		if holding then
			carry = Ball.newCarry()
		end
	end
	if not holding then
		tryClaim(b, root, now)
	end
	if not iSimulate(b) then
		return
	end
	local vel = b.AssemblyLinearVelocity
	local onGround = grounded(b, char)
	if holding then
		local newV, touched, lost = Ball.dribble(
			carry,
			b.Position,
			vel,
			root.Position,
			root.AssemblyLinearVelocity,
			hum.MoveDirection,
			root.CFrame.LookVector,
			onGround,
			sprinting,
			dt
		)
		b.AssemblyLinearVelocity = newV
		b.AssemblyAngularVelocity = Ball.spin(newV)
		if touched then
			play3(KICK_SOUND, 1.9, 0.1)
		end
		if lost then
			letGo(now, 0.6)
			inputRemote:FireServer("lost")
		end
		return
	end
	if onGround and math.abs(vel.Y) < 3 then
		-- a loose ball this computer simulates (just kicked, or a personal ball): rolling resistance
		local nv = Ball.damp(vel, dt, Ball.ROLL_DAMP)
		b.AssemblyLinearVelocity = nv
		b.AssemblyAngularVelocity = Ball.spin(nv)
	end
end

local function updateHud()
	staminaBar.Visible = actions.sprint == true
	staminaFill.Size = UDim2.fromScale(stamina, 1)
	staminaFill.BackgroundColor3 = if stamina < Ball.STAMINA_MIN
		then C.red
		elseif sprinting then C.gold
		else Color3.fromRGB(230, 150, 30)
	powerBar.Visible = charging ~= nil
	if charging then
		local p = chargePower()
		powerFill.Size = UDim2.fromScale(math.max(p, 0.04), 1)
		powerFill.BackgroundColor3 = if p > 0.85 then C.red elseif p > 0.45 then C.gold else C.white
		if charging == "lob" then
			powerText.Text = if p < 0.35 then "CHIP" else "LOB"
		else
			powerText.Text = if p > 0.85 then "KNAL!" elseif p > 0.45 then "HARD" else "ZACHT"
		end
		local btn = buttons[charging]
		local sc = btn and btn:FindFirstChildOfClass("UIScale")
		if sc then
			sc.Scale = 1 + 0.12 * p
		end
		if os.clock() - chargeStart > Ball.AUTO_RELEASE then
			releaseCharge(charging)
		end
	else
		for _, btn in buttons do
			local sc = btn:FindFirstChildOfClass("UIScale")
			if sc and sc.Scale ~= 1 then
				sc.Scale = 1
			end
		end
	end
	local cd = math.clamp(1 - (os.clock() - lastTackle) / Ball.TACKLE_COOLDOWN, 0, 1)
	if tackleShade then
		tackleShade.Size = UDim2.fromScale(1, cd)
	end
	local b = ball
	local shoot = buttons.shoot
	if b and shoot then
		shoot.BackgroundColor3 = if holdingNow(b) then C.green else C.red
	end
	local sprintBtn = buttons.sprint
	if sprintBtn then
		sprintBtn.BackgroundTransparency = if sprinting then 0 else 0.25
	end
end

local function updateTrails()
	for _, b in CollectionService:GetTagged(Ball.TAG) do
		if b:IsA("BasePart") then
			local trail = b:FindFirstChildOfClass("Trail")
			if trail then
				local on = not b.Anchored and b.AssemblyLinearVelocity.Magnitude > TRAIL_SPEED
				if trail.Enabled ~= on then
					trail.Enabled = on
				end
			end
		end
	end
end

local function preSim(dt: number)
	setActive(type(player:GetAttribute(Ball.P_PLAY)) == "string")
	updateTrails()
	if not active then
		return
	end
	local char, hum, root = character()
	local b = findBall()
	if hum then
		stepMovement(dt, hum, b ~= nil and holdingNow(b))
	end
	if b and char and hum and root then
		stepBall(dt, b, char, hum, root)
	end
	applyProcs()
	updateArrow(b, hum, root)
	updateHud()
end

function BallClient.active(): boolean
	return active
end

function BallClient.Start()
	local remotes = ReplicatedStorage:WaitForChild(ModeShared.REMOTES_FOLDER)
	inputRemote = remotes:WaitForChild(Ball.INPUT_REMOTE) :: RemoteEvent
	local eventRemote = remotes:WaitForChild(Ball.EVENT_REMOTE) :: RemoteEvent
	buildUi()
	buildInput()
	eventRemote.OnClientEvent:Connect(function(kind: string, data: any)
		if type(data) ~= "table" or data.by == player.UserId then
			return
		end
		local _, _, root = character()
		local pos = data.pos
		if not root or typeof(pos) ~= "Vector3" then
			return
		end
		local d = (root.Position - pos).Magnitude
		if d > 160 then
			return
		end
		local vol = math.clamp(1 - d / 160, 0.1, 1)
		if kind == "kick" then
			local p = tonumber(data.power) or 0.5
			play3(KICK_SOUND, 1.35 - p * 0.45, (0.3 + p * 0.5) * vol)
		elseif kind == "tackle" then
			play3(KICK_SOUND, 0.8, 0.5 * vol)
		end
	end)
	UserInputService:GetPropertyChangedSignal("PreferredInput"):Connect(function()
		if active then
			refreshLayout()
		end
	end)
	player:GetAttributeChangedSignal(Ball.P_ACTIONS):Connect(function()
		if active then
			actions = Ball.actions(player:GetAttribute(Ball.P_ACTIONS))
			refreshLayout()
		end
	end)
	RunService.PreSimulation:Connect(function(dt)
		local ok, err = pcall(preSim, dt)
		if not ok then
			warn("Ball: frame failed:", err)
		end
	end)
	RunService:BindToRenderStep("BalShake", Enum.RenderPriority.Camera.Value + 1, applyShake)
	-- a pop when buttons appear
	gui:GetPropertyChangedSignal("Enabled"):Connect(function()
		if gui.Enabled then
			for _, btn in buttons do
				local sc = btn:FindFirstChildOfClass("UIScale")
				if sc then
					sc.Scale = 0.4
					TweenService:Create(sc, TweenInfo.new(0.35, Enum.EasingStyle.Back), { Scale = 1 }):Play()
				end
			end
		end
	end)
end

return BallClient
