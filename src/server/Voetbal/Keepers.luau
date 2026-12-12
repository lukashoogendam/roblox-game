--!strict
-- The two bot goalkeepers of "Wedstrijd op veld 1": a snowman in the SVC goal and Santa in the Kerst-FC goal.
-- R15 rigs made from a HumanoidDescription (no assets needed), server-owned, walked with Humanoid:Move and kept
-- facing the field with an AlignOrientation.
--
-- Fair and beatable on purpose:
--   * he follows the ball with a delay (REACT seconds behind), and only covers the middle of the goal;
--   * a shot is read REACT seconds after it is struck, then he dives (the Penalties dive clips, sped up);
--   * his reach is limited (standing ~2 studs to each side, diving ~5), so a shot in the corner beats him;
--   * soft shots he catches, hard ones he only parries; he never takes the ball off a player's feet.
-- After a catch he rolls the ball out to the nearest team-mate (or long upfield).

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Players = game:GetService("Players")

local Ball = require(ReplicatedStorage.Shared.Ball)
local BallServer = require(script.Parent.Parent.Ball)

local Keepers = {}

local RUN_ANIM = "rbxassetid://507767714" -- Roblox's default R15 run
local IDLE_ANIM = "rbxassetid://507766388" -- Roblox's default R15 idle
-- dive clips made for the Penalties Santa (R15; peak = clip time at full stretch)
local DIVE = {
	left = { id = "rbxassetid://84323766225978", peak = 1.6 },
	right = { id = "rbxassetid://129511784362306", peak = 1.8 },
	catch = { id = "rbxassetid://112172592284858", peak = 1.1 },
	cheer = { id = "rbxassetid://120912938131488", peak = 1 },
}

local T = {
	REACT = 0.26, -- seconds before he reacts to a shot / follows the ball
	REACT_JITTER = 0.1,
	DIVE_TIME = 0.32, -- seconds to full stretch
	DIVE_SHIFT = 2.2, -- studs his body moves sideways in a dive
	HAND_REACH = 2.8, -- studs his hands reach beyond that at full stretch
	STAND_REACH = 2.0,
	STAND_HEIGHT = 6.0, -- highest ball (centre, above the turf) he can catch standing / jumping
	DIVE_HEIGHT = 4.6,
	CATCH_SPEED = 58, -- slower shots are caught, faster ones parried
	HOLD = 1.1, -- seconds he holds the ball before rolling it out
	SPEED = 12,
	COVER = 0.42, -- fraction of the goal half width he shifts towards the ball
}
Keepers.T = T

local WHITE = Color3.fromRGB(248, 248, 252)
local RED = Color3.fromRGB(200, 16, 46)
local SANTA_RED = Color3.fromRGB(196, 22, 28)
local BLACK = Color3.fromRGB(28, 28, 32)
local ORANGE = Color3.fromRGB(240, 130, 30)
local GLOVE = Color3.fromRGB(60, 170, 90)

Keepers.NAMES = { "Sneeuwpop de Keeper", "Kerstman" }

export type Keeper = {
	model: Model,
	humanoid: Humanoid,
	root: BasePart,
	actor: BallServer.Actor,
	team: number,
	side: number,
	run: AnimationTrack?,
	idle: AnimationTrack?,
	clips: { [string]: AnimationTrack },
	running: boolean,
	align: AlignOrientation,
	-- brain
	history: { { t: number, pos: Vector3 } },
	shotKick: number, -- kick id of the shot he is reading / has read
	reactAt: number,
	diveDir: number, -- -1 / 0 / 1 in field Z, 0 = not diving
	diveStart: number,
	diveFrom: number,
	saved: number, -- kick id he last saved
	heldAt: number,
	prevBall: Vector3?,
}

-- ── bodies ────────────────────────────────────────────────────────────────

local function weldPiece(
	char: Model,
	to: BasePart,
	name: string,
	shape: Enum.PartType,
	size: Vector3,
	cf: CFrame,
	color: Color3,
	mat: Enum.Material?
)
	local p = Instance.new("Part")
	p.Name = name
	p.Shape = shape
	p.Size = size
	p.Color = color
	p.Material = mat or Enum.Material.SmoothPlastic
	p.CanCollide = false
	p.CanQuery = false
	p.CanTouch = false
	p.Massless = true
	p.CFrame = to.CFrame * cf
	local w = Instance.new("WeldConstraint")
	w.Part0 = to
	w.Part1 = p
	w.Parent = p
	p.Parent = char
end

local function santaHat(char: Model)
	local head = char:FindFirstChild("Head")
	if not (head and head:IsA("BasePart")) then
		return
	end
	local w = math.max(head.Size.X, head.Size.Z) + 0.15
	local up = head.Size.Y / 2
	local vertical = CFrame.Angles(0, 0, math.rad(90))
	local cyl, ball = Enum.PartType.Cylinder, Enum.PartType.Ball
	local fab = Enum.Material.Fabric
	weldPiece(char, head, "Hat", cyl, Vector3.new(0.3, w, w), CFrame.new(0, up + 0.05, 0) * vertical, WHITE, fab)
	weldPiece(
		char,
		head,
		"Hat",
		cyl,
		Vector3.new(0.55, w * 0.8, w * 0.8),
		CFrame.new(0, up + 0.45, 0) * vertical,
		SANTA_RED,
		fab
	)
	weldPiece(
		char,
		head,
		"Hat",
		cyl,
		Vector3.new(0.5, w * 0.5, w * 0.5),
		CFrame.new(0.15, up + 0.85, -0.05) * CFrame.Angles(0, 0, math.rad(-18)) * vertical,
		SANTA_RED,
		fab
	)
	weldPiece(char, head, "PomPom", ball, Vector3.new(0.4, 0.4, 0.4), CFrame.new(0.5, up + 1.1, -0.1), WHITE, fab)
	weldPiece(char, head, "Beard", ball, Vector3.new(1.2, 1.1, 0.8), CFrame.new(0, -0.45, -0.45), WHITE, fab)
end

local function snowman(char: Model)
	local head = char:FindFirstChild("Head")
	local torso = char:FindFirstChild("UpperTorso")
	if not (head and head:IsA("BasePart") and torso and torso:IsA("BasePart")) then
		return
	end
	local cyl, ball, block = Enum.PartType.Cylinder, Enum.PartType.Ball, Enum.PartType.Block
	local up = head.Size.Y / 2
	local vertical = CFrame.Angles(0, 0, math.rad(90))
	-- black top hat with a red band
	weldPiece(char, head, "HatBrim", cyl, Vector3.new(0.15, 1.8, 1.8), CFrame.new(0, up + 0.05, 0) * vertical, BLACK)
	weldPiece(char, head, "Hat", cyl, Vector3.new(1.0, 1.15, 1.15), CFrame.new(0, up + 0.6, 0) * vertical, BLACK)
	weldPiece(char, head, "HatBand", cyl, Vector3.new(0.22, 1.18, 1.18), CFrame.new(0, up + 0.2, 0) * vertical, RED)
	-- carrot nose, coal eyes and buttons
	weldPiece(
		char,
		head,
		"Nose",
		cyl,
		Vector3.new(0.8, 0.22, 0.22),
		CFrame.new(0, 0, -head.Size.Z / 2 - 0.3) * CFrame.Angles(0, math.rad(90), 0),
		ORANGE
	)
	for _, s in { -1, 1 } do
		weldPiece(
			char,
			head,
			"Eye",
			ball,
			Vector3.new(0.22, 0.22, 0.22),
			CFrame.new(s * 0.25, 0.22, -head.Size.Z / 2),
			BLACK
		)
	end
	for i = 0, 2 do
		weldPiece(
			char,
			torso,
			"Button",
			ball,
			Vector3.new(0.28, 0.28, 0.28),
			CFrame.new(0, 0.5 - i * 0.45, -torso.Size.Z / 2),
			BLACK
		)
	end
	-- red scarf
	weldPiece(
		char,
		torso,
		"Scarf",
		block,
		Vector3.new(torso.Size.X + 0.1, 0.35, torso.Size.Z + 0.1),
		CFrame.new(0, torso.Size.Y / 2 - 0.1, 0),
		RED,
		Enum.Material.Fabric
	)
	weldPiece(
		char,
		torso,
		"ScarfEnd",
		block,
		Vector3.new(0.4, 1.0, 0.12),
		CFrame.new(0.45, torso.Size.Y / 2 - 0.65, -torso.Size.Z / 2 - 0.08),
		RED,
		Enum.Material.Fabric
	)
end

local function describe(team: number): HumanoidDescription
	local d = Instance.new("HumanoidDescription")
	if team == 1 then
		-- a snowman: white all over, green keeper gloves (hands are part of the arms on a plain rig)
		d.HeadColor, d.TorsoColor = WHITE, WHITE
		d.LeftArmColor, d.RightArmColor = GLOVE, GLOVE
		d.LeftLegColor, d.RightLegColor = WHITE, WHITE
		d.HeightScale, d.WidthScale, d.DepthScale, d.HeadScale = 0.95, 1.2, 1.15, 1.3
	else
		d.HeadColor = Color3.fromRGB(255, 220, 190)
		d.TorsoColor, d.LeftArmColor, d.RightArmColor = SANTA_RED, SANTA_RED, SANTA_RED
		d.LeftLegColor, d.RightLegColor = SANTA_RED, SANTA_RED
		d.HeightScale, d.WidthScale, d.DepthScale, d.HeadScale = 0.95, 1.15, 1.1, 1.1
	end
	return d
end

local function load(animator: Animator, id: string, looped: boolean): AnimationTrack?
	local ok, track = pcall(function()
		local a = Instance.new("Animation")
		a.AnimationId = id
		return animator:LoadAnimation(a)
	end)
	if ok and track then
		track.Looped = looped
		return track
	end
	return nil
end

-- ── one keeper ────────────────────────────────────────────────────────────

-- frame: field frame (X along the field); side: -1 / 1 = the end of the goal he keeps
function Keepers.new(parent: Instance, team: number, frame: CFrame, side: number, home: Vector3): Keeper?
	local ok, model = pcall(function()
		return Players:CreateHumanoidModelFromDescription(describe(team), Enum.HumanoidRigType.R15)
	end)
	if not ok or not model then
		warn("Voetbal: could not make a keeper:", model)
		return nil
	end
	local char = model :: Model
	local hum = char:FindFirstChildOfClass("Humanoid")
	local root = char:FindFirstChild("HumanoidRootPart")
	if not (hum and root and root:IsA("BasePart")) then
		char:Destroy()
		return nil
	end
	for _, d in char:GetDescendants() do
		if d:IsA("LuaSourceContainer") then
			d:Destroy()
		end
	end
	local name = Keepers.NAMES[team]
	char.Name = name
	char.ModelStreamingMode = Enum.ModelStreamingMode.Atomic
	hum.DisplayName = "🧤 " .. name
	hum.NameDisplayDistance = 90
	hum.HealthDisplayType = Enum.HumanoidHealthDisplayType.AlwaysOff
	hum.BreakJointsOnDeath = false
	hum.RequiresNeck = false
	hum.AutoRotate = false
	for _, st in
		{
			Enum.HumanoidStateType.Dead,
			Enum.HumanoidStateType.FallingDown,
			Enum.HumanoidStateType.Ragdoll,
			Enum.HumanoidStateType.Climbing,
			Enum.HumanoidStateType.Seated,
		}
	do
		hum:SetStateEnabled(st, false)
	end
	if team == 1 then
		snowman(char)
	else
		santaHat(char)
	end
	for _, d in char:GetDescendants() do
		if d:IsA("BasePart") then
			d.CollisionGroup = Ball.GROUP_PLAYER
		end
	end
	local face = frame:VectorToWorldSpace(Vector3.new(-side, 0, 0))
	local at = frame * CFrame.new(home.X, 3.4, home.Z)
	char:PivotTo(CFrame.lookAt(at.Position, at.Position + face))
	-- always face the field
	local att = Instance.new("Attachment")
	att.Name = "KeeperFacing"
	att.Parent = root
	local align = Instance.new("AlignOrientation")
	align.Mode = Enum.OrientationAlignmentMode.OneAttachment
	align.Attachment0 = att
	align.RigidityEnabled = false
	align.Responsiveness = 40
	align.MaxTorque = 1e6
	align.CFrame = CFrame.lookAt(Vector3.zero, face)
	align.Parent = root
	char.Parent = parent
	pcall(function()
		root:SetNetworkOwner(nil)
	end)
	local k: Keeper = {
		model = char,
		humanoid = hum,
		root = root,
		actor = {
			id = -team,
			player = nil,
			team = team,
			keeper = true,
			root = function(): BasePart?
				return if root.Parent then root else nil
			end,
		},
		team = team,
		side = side,
		clips = {},
		running = false,
		align = align,
		history = {},
		shotKick = -1,
		reactAt = 0,
		diveDir = 0,
		diveStart = 0,
		diveFrom = 0,
		saved = -1,
		heldAt = 0,
		prevBall = nil,
	}
	local animator = hum:FindFirstChildOfClass("Animator") or Instance.new("Animator")
	animator.Parent = hum
	k.run = load(animator, RUN_ANIM, true)
	k.idle = load(animator, IDLE_ANIM, true)
	for key, c in DIVE do
		local tr = load(animator, c.id, false)
		if tr then
			tr.Priority = Enum.AnimationPriority.Action
			k.clips[key] = tr
		end
	end
	if k.idle then
		k.idle:Play()
	end
	return k
end

function Keepers.walk(k: Keeper, dir: Vector3, speed: number)
	local hum = k.humanoid
	hum.WalkSpeed = speed
	hum:Move(dir, false)
	local moving = dir.Magnitude > 0.05 and speed > 0
	if moving ~= k.running then
		k.running = moving
		if moving then
			if k.idle then
				k.idle:Stop(0.2)
			end
			if k.run then
				k.run:Play(0.15)
			end
		else
			if k.run then
				k.run:Stop(0.2)
			end
			if k.idle then
				k.idle:Play(0.2)
			end
		end
	end
	if moving and k.run then
		k.run:AdjustSpeed(math.clamp(speed / 16, 0.6, 1.2))
	end
end

local function clip(k: Keeper, key: string, toPeak: number)
	local tr = k.clips[key]
	if not tr then
		return
	end
	for name, other in k.clips do
		if name ~= key and other.IsPlaying then
			other:Stop(0.1)
		end
	end
	tr:Play(0.05)
	tr:AdjustSpeed(DIVE[key].peak / toPeak)
	-- hold the pose briefly at full stretch, then let it finish at normal speed
	task.delay(toPeak, function()
		if tr.IsPlaying then
			tr:AdjustSpeed(0)
			task.delay(0.35, function()
				if tr.IsPlaying then
					tr:AdjustSpeed(1.6)
				end
			end)
		end
	end)
end

function Keepers.cheer(k: Keeper)
	k.humanoid.Jump = true
	clip(k, "cheer", 0.6)
end

-- stand still at a field-local spot (kick-offs)
function Keepers.reset(k: Keeper, frame: CFrame, home: Vector3)
	Keepers.walk(k, Vector3.zero, 0)
	k.diveDir = 0
	k.history = {}
	k.prevBall = nil
	k.shotKick = -1
	local face = frame:VectorToWorldSpace(Vector3.new(-k.side, 0, 0))
	local hum = k.humanoid
	local h = hum.HipHeight + k.root.Size.Y / 2
	local p = (frame * CFrame.new(home.X, h + 0.2, home.Z)).Position
	k.model:PivotTo(CFrame.lookAt(p, p + face))
	k.root.AssemblyLinearVelocity = Vector3.zero
	pcall(function()
		k.root:SetNetworkOwner(nil)
	end)
end

export type Field = {
	frame: CFrame,
	halfL: number,
	goalHalfW: number,
	handle: BallServer.Handle,
	phase: string,
	canTake: (a: BallServer.Actor, now: number) -> boolean,
	mates: (team: number) -> { BasePart },
}

-- where the ball was REACT seconds ago (field-local)
local function delayed(k: Keeper, now: number, current: Vector3): Vector3
	local want = now - T.REACT
	local best = current
	for i = #k.history, 1, -1 do
		local e = k.history[i]
		best = e.pos
		if e.t <= want then
			break
		end
	end
	return best
end

local function distribute(k: Keeper, f: Field, now: number)
	local h = f.handle
	local frame = f.frame
	local me = k.root.Position
	local inward = frame:VectorToWorldSpace(Vector3.new(-k.side, 0, 0))
	local best: BasePart? = nil
	local bestD = math.huge
	for _, r in f.mates(k.team) do
		local d = (r.Position - me).Magnitude
		if d < bestD and d > 8 then
			best, bestD = r, d
		end
	end
	local v: Vector3
	if best then
		local target = best.Position + best.AssemblyLinearVelocity * 0.5
		local to = Ball.flat(target - me)
		v = Ball.kickVelocity("pass", to, Ball.passPower(to.Magnitude), 0)
	else
		local z = (math.random() * 2 - 1) * 0.5
		v = Ball.kickVelocity("lob", inward + frame:VectorToWorldSpace(Vector3.new(0, 0, z)), 0.6, 0)
	end
	local start = me + inward * 3
	h.part.CFrame = CFrame.new(Vector3.new(start.X, frame.Position.Y + Ball.RADIUS + 0.1, start.Z))
	h:deflect(v)
	h.lastTouch = k.actor
	h.lastKicker = k.actor
	h.kickedAt = now
	h.kickKind = "pass"
	h.kickId += 1
end

local function save(k: Keeper, f: Field, now: number, lateral: number, speed: number)
	local h = f.handle
	k.saved = h.kickId
	if speed < T.CATCH_SPEED then
		h:setHolder(k.actor)
		k.heldAt = now
		return
	end
	-- parry: back into the field, away from the goal centre
	local push = if lateral >= 0 then 1 else -1
	local lv = Vector3.new(-k.side * speed * 0.28, 12, push * (10 + math.random() * 8))
	h:deflect(f.frame:VectorToWorldSpace(lv))
	h.lastTouch = k.actor
	h.lastKicker = k.actor
	h.kickedAt = now
end

-- one think step (Heartbeat)
function Keepers.step(k: Keeper, f: Field, now: number)
	if not k.model.Parent then
		return
	end
	local h = f.handle
	local frame = f.frame
	local goalX = k.side * f.halfL
	local homeX = k.side * (f.halfL - 2.5)
	local hw = f.goalHalfW
	local me = frame:PointToObjectSpace(k.root.Position)
	local bl = frame:PointToObjectSpace(h.part.Position)
	local bv = frame:VectorToObjectSpace(h.part.AssemblyLinearVelocity)
	table.insert(k.history, { t = now, pos = bl })
	while #k.history > 0 and now - k.history[1].t > 1 do
		table.remove(k.history, 1)
	end
	local prev = k.prevBall or bl
	k.prevBall = bl

	if f.phase ~= "spel" then
		Keepers.walk(k, Vector3.zero, 0)
		return
	end

	-- holding the ball: roll it out after a moment
	if h.holder == k.actor then
		Keepers.walk(k, Vector3.zero, 0)
		if now - k.heldAt > T.HOLD then
			distribute(k, f, now)
		end
		return
	end

	-- a shot coming at the goal? (read it once per kick, after the reaction time)
	local towards = bv.X * k.side
	if h.holder == nil and towards > 22 and math.abs(goalX - bl.X) < 50 and k.saved ~= h.kickId then
		if k.shotKick ~= h.kickId then
			k.shotKick = h.kickId
			k.reactAt = now + T.REACT + math.random() * T.REACT_JITTER
			k.diveDir = 0
		elseif k.diveDir == 0 and now >= k.reactAt then
			local t = (me.X - bl.X) / bv.X
			if t > 0 then
				local cz = bl.Z + bv.Z * t
				local dz = cz - me.Z
				if math.abs(dz) > T.STAND_REACH then
					k.diveDir = if dz > 0 then 1 else -1
					k.diveStart = now
					k.diveFrom = me.Z
					-- his own right is field -Z * side
					local toHisRight = -k.side * k.diveDir > 0
					clip(k, if toHisRight then "right" else "left", T.DIVE_TIME)
				else
					k.diveDir = 2 -- a catch in front of him
					k.diveStart = now
					clip(k, "catch", 0.3)
				end
			end
		end
	end

	-- the save: the ball passes through his plane within reach
	local dx0, dx1 = (prev.X - me.X) * k.side, (bl.X - me.X) * k.side
	if h.holder == nil and k.saved ~= h.kickId and dx0 < 0.8 and dx1 >= -1.2 and towards > 0 then
		local span = bl.X - prev.X
		local a = if math.abs(span) > 1e-3 then math.clamp((me.X - prev.X) / span, 0, 1) else 1
		local cz = prev.Z + (bl.Z - prev.Z) * a
		local cy = prev.Y + (bl.Y - prev.Y) * a
		local lateral = cz - me.Z
		local speed = Vector3.new(bv.X, 0, bv.Z).Magnitude
		local ok = false
		local dd = k.diveDir
		if dd == 1 or dd == -1 then
			local p = math.clamp((now - k.diveStart) / T.DIVE_TIME, 0, 1)
			local along = lateral * dd
			ok = along > -1.5 and along < T.HAND_REACH * p + 1.2 + Ball.RADIUS and cy < T.DIVE_HEIGHT
		else
			ok = math.abs(lateral) < T.STAND_REACH + Ball.RADIUS and cy < T.STAND_HEIGHT
		end
		if ok and f.canTake(k.actor, now) then
			save(k, f, now, lateral, speed)
			Keepers.walk(k, Vector3.zero, 0)
			return
		end
	end

	-- diving: slide sideways, then get up again
	if k.diveDir == 1 or k.diveDir == -1 then
		local t = now - k.diveStart
		if t < T.DIVE_TIME then
			local dir = frame:VectorToWorldSpace(Vector3.new(0, 0, k.diveDir))
			Keepers.walk(k, dir, T.DIVE_SHIFT / T.DIVE_TIME)
			return
		elseif t < T.DIVE_TIME + 0.75 then
			Keepers.walk(k, Vector3.zero, 0)
			return
		end
		k.diveDir = 0
	elseif k.diveDir == 2 and now - k.diveStart > 0.7 then
		k.diveDir = 0
	end

	-- a slow loose ball in his area: go and pick it up (seen with the delay)
	local seen = delayed(k, now, bl)
	local target: Vector3
	local speed = T.SPEED
	local flatSpeed = Vector3.new(bv.X, 0, bv.Z).Magnitude
	local inArea = math.abs(seen.X - goalX) < 13 and math.abs(seen.Z) < hw + 7
	if h.holder == nil and flatSpeed < 22 and inArea and f.canTake(k.actor, now) then
		target = Vector3.new(seen.X, 0, seen.Z)
		local d = Vector3.new(bl.X - me.X, 0, bl.Z - me.Z).Magnitude
		if d < 3.2 and bl.Y < 3.5 then
			h:setHolder(k.actor)
			k.heldAt = now
			Keepers.walk(k, Vector3.zero, 0)
			return
		end
	else
		-- guard the middle of the goal, shifted a little towards where the ball was
		local z = math.clamp(seen.Z * 0.45, -hw * T.COVER, hw * T.COVER)
		target = Vector3.new(homeX, 0, z)
	end
	-- stay in front of his own goal
	local lo, hi = math.min(goalX, goalX - k.side * 16), math.max(goalX, goalX - k.side * 16)
	target = Vector3.new(math.clamp(target.X, lo, hi), 0, math.clamp(target.Z, -hw - 8, hw + 8))
	local delta = Vector3.new(target.X - me.X, 0, target.Z - me.Z)
	if delta.Magnitude < 0.8 then
		Keepers.walk(k, Vector3.zero, 0)
	else
		Keepers.walk(k, frame:VectorToWorldSpace(delta.Unit), speed * math.clamp(delta.Magnitude / 3, 0.4, 1))
	end
end

return Keepers
