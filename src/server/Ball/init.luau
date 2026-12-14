--!strict
-- Server side of the shared ball (rules and constants: ReplicatedStorage.Shared.Ball). Used by "Wedstrijd op
-- veld 1" (one ball for the match) and the Dribbelparcours (a personal ball per player).
--
--   local h = BallServer.create({ parent = folder, cframe = cf, actors = fn, canTake = fn, personal = player })
--   BallServer.enable(player, h, actor, { actions = "shoot,pass,lob,sprint,tackle", team = 1, goal = cf, goalW = 9 })
--   h:setHolder(actor) / h:freeze(cf) / h:release() / h:place(cf) / h:deflect(velocity) / h:destroy()
--   BallServer.disable(player)
--
-- Possession: a player's client claims a loose ball at its feet ("claim"; the server accepts it with a lag margin
-- if opts.canTake allows), and the server also gives it to the nearest actor in PICKUP range as a fallback. The
-- ball is only lost by a tackle, a kick, a keeper, a clear mistake the holder's client reports ("lost"), a ball
-- far from its holder for a while (LEASH), or a really heavy touch an opponent runs onto (STEAL). A keeper (bot
-- actor) is given the ball by the mode with h:setHolder; the ball then sits in his hands (anchored).
-- Ownership (who simulates it) changes as rarely as possible: the holder; after a kick the kicker until the ball
-- is slow and away from him; a slow loose ball the nearest player; a personal ball always its player. The server
-- only simulates it for SERVER_HOLD seconds after it moved it itself (place, deflect, release), for restarts and
-- for keeper actions.
-- Validation is loose on purpose: a client ball that jumps further than MAX_SPEED allows, or goes far faster
-- than MAX_SPEED, is taken back and put where it last was.
-- All feel numbers: Ball.FEEL in ReplicatedStorage.Shared.Ball.

local CollectionService = game:GetService("CollectionService")
local HttpService = game:GetService("HttpService")
local PhysicsService = game:GetService("PhysicsService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local Ball = require(ReplicatedStorage.Shared.Ball)
local Remotes = require(script.Parent.Remotes)

local BallServer = {}

export type Actor = {
	id: number, -- UserId, or negative for bots
	player: Player?,
	team: number?,
	keeper: boolean?,
	root: () -> BasePart?,
}

export type Options = {
	parent: Instance,
	cframe: CFrame,
	name: string?,
	accent: Color3?,
	actors: (() -> { Actor })?, -- who may take a loose ball / intercept (not needed for a personal ball)
	canTake: ((a: Actor, now: number) -> boolean)?,
	personal: Player?, -- a ball that belongs to one player: always simulated by them, nobody else can take it
	personalActor: Actor?,
	onKick: ((a: Actor, kind: string, power: number) -> ())?,
	onPossess: ((a: Actor?, previous: Actor?) -> ())?,
	onTackle: ((winner: Actor, victim: Actor) -> ())?,
}

export type Handle = {
	part: Part,
	id: string,
	opts: Options,
	holder: Actor?,
	holdSince: number,
	lastTouch: Actor?,
	lastKicker: Actor?,
	kickedAt: number,
	kickKind: string,
	kickId: number,
	ownerPlayer: Player?,
	ownerSince: number, -- os.clock() of the last ownership switch
	serverUntil: number, -- os.clock() until which the server simulates the ball (after it moved it)
	kickOwner: Actor?, -- the kicker who simulates his own kick
	leashSince: number?, -- the ball has been far from the holder since then
	goodPos: Vector3, -- last plausible position (anti-teleport)
	goodT: number,
	noTake: { [number]: number }, -- actor id -> os.clock() until which they cannot take the ball
	paused: boolean,
	destroyed: boolean,
	setHolder: (self: Handle, a: Actor?) -> (),
	freeze: (self: Handle, cf: CFrame) -> (),
	release: (self: Handle) -> (),
	deflect: (self: Handle, v: Vector3) -> (),
	place: (self: Handle, cf: CFrame) -> (),
	destroy: (self: Handle) -> (),
}

type Binding = {
	handle: Handle,
	actor: Actor,
	groups: { [BasePart]: string },
	conns: { RBXScriptConnection },
	lastKick: number,
	lastTackle: number,
	tackleUntil: number,
}

local WHITE = Color3.fromRGB(245, 245, 245)
local RED = Color3.fromRGB(200, 16, 46)

local F = Ball.FEEL

local balls: { Handle } = {}
local bound: { [Player]: Binding } = {}
local eventRemote: RemoteEvent? = nil
local started = false

-- ── setup ─────────────────────────────────────────────────────────────────

function BallServer.setupGroups()
	pcall(function()
		for _, g in { Ball.GROUP, Ball.GROUP_PLAYER, Ball.GROUP_ONLY } do
			if not PhysicsService:IsCollisionGroupRegistered(g) then
				PhysicsService:RegisterCollisionGroup(g)
			end
		end
		PhysicsService:CollisionGroupSetCollidable(Ball.GROUP, Ball.GROUP_PLAYER, false)
		PhysicsService:CollisionGroupSetCollidable(Ball.GROUP, Ball.GROUP, false)
		PhysicsService:CollisionGroupSetCollidable(Ball.GROUP_ONLY, "Default", false)
		PhysicsService:CollisionGroupSetCollidable(Ball.GROUP_ONLY, Ball.GROUP_PLAYER, false)
		PhysicsService:CollisionGroupSetCollidable(Ball.GROUP_ONLY, Ball.GROUP_ONLY, false)
	end)
end

local function serverNow(): number
	return workspace:GetServerTimeNow()
end

local function fire(kind: string, data: { [string]: any })
	if eventRemote then
		eventRemote:FireAllClients(kind, data)
	end
end

-- ── the ball part ─────────────────────────────────────────────────────────

local function makePart(parent: Instance, cf: CFrame, name: string, accent: Color3): Part
	local d = Ball.SIZE
	local ball = Instance.new("Part")
	ball.Name = name
	ball.Shape = Enum.PartType.Ball
	ball.Size = Vector3.new(d, d, d)
	ball.Color = WHITE
	ball.Material = Enum.Material.SmoothPlastic
	ball.CFrame = cf
	ball.CanCollide = true
	ball.CanQuery = false
	ball.CanTouch = false
	ball.CollisionGroup = Ball.GROUP
	ball.CustomPhysicalProperties = PhysicalProperties.new(0.3, 0.5, 0.5, 1, 1)
	-- coloured bands so the spin shows
	for i, rot in { CFrame.identity, CFrame.Angles(0, 0, math.pi / 2), CFrame.Angles(math.pi / 2, 0, 0) } do
		local band = Instance.new("Part")
		band.Name = "Band" .. i
		band.Shape = Enum.PartType.Cylinder
		band.Size = Vector3.new(0.3, d + 0.04, d + 0.04)
		band.Color = if i == 1 then accent else Color3.fromRGB(30, 30, 40)
		band.Material = Enum.Material.SmoothPlastic
		band.CFrame = cf * rot
		band.CanCollide = false
		band.CanQuery = false
		band.CanTouch = false
		band.Massless = true
		band.CollisionGroup = Ball.GROUP
		band.Parent = ball
		local w = Instance.new("WeldConstraint")
		w.Part0 = ball
		w.Part1 = band
		w.Parent = band
	end
	local a0 = Instance.new("Attachment")
	a0.Name = "TrailTop"
	a0.Position = Vector3.new(0, 0.5, 0)
	a0.Parent = ball
	local a1 = Instance.new("Attachment")
	a1.Name = "TrailBottom"
	a1.Position = Vector3.new(0, -0.5, 0)
	a1.Parent = ball
	local trail = Instance.new("Trail")
	trail.Attachment0 = a0
	trail.Attachment1 = a1
	trail.Lifetime = 0.35
	trail.Color = ColorSequence.new(WHITE, accent)
	trail.Transparency = NumberSequence.new(0.25, 1)
	trail.LightEmission = 0.5
	trail.FaceCamera = true
	trail.Enabled = false -- the clients switch it on for hard shots
	trail.Parent = ball
	-- a bouncing marker so you can always find the ball
	local bb = Instance.new("BillboardGui")
	bb.Name = "Marker"
	bb.Size = UDim2.fromOffset(30, 30)
	bb.StudsOffsetWorldSpace = Vector3.new(0, 2.8, 0)
	bb.AlwaysOnTop = true
	bb.MaxDistance = 400
	bb.LightInfluence = 0
	bb.Parent = ball
	local t = Instance.new("TextLabel")
	t.Name = "Arrow"
	t.Size = UDim2.fromScale(1, 1)
	t.BackgroundTransparency = 1
	t.TextColor3 = Color3.fromRGB(255, 200, 60)
	t.TextStrokeTransparency = 0.2
	t.Font = Enum.Font.GothamBlack
	t.TextScaled = true
	t.Text = "▼"
	t.Parent = bb
	ball.Parent = parent
	return ball
end

-- ── ownership ─────────────────────────────────────────────────────────────

local function setOwner(h: Handle, p: Player?)
	local part = h.part
	if part.Anchored or not part.Parent then
		h.ownerPlayer = nil
		part:SetAttribute(Ball.A_OWNER, 0)
		return
	end
	if p and not p.Parent then
		p = nil
	end
	if h.ownerPlayer == p and part:GetAttribute(Ball.A_OWNER) == (if p then p.UserId else 0) then
		return
	end
	local ok = pcall(function()
		part:SetNetworkOwner(p)
	end)
	if not ok then
		p = nil
		pcall(function()
			part:SetNetworkOwner(nil)
		end)
	end
	h.ownerPlayer = p
	h.ownerSince = os.clock()
	h.goodPos = part.Position
	h.goodT = os.clock()
	part:SetAttribute(Ball.A_OWNER, if p then p.UserId else 0)
end

-- unanchor the ball and give it to the server explicitly: an unanchored part falls back to automatic ownership,
-- and setOwner skips the call when the server already "owns" it
local function unanchor(h: Handle)
	local part = h.part
	if not part.Anchored then
		return
	end
	part.Anchored = false
	if part.Parent then
		pcall(function()
			part:SetNetworkOwner(nil)
		end)
	end
	h.ownerPlayer = nil
	part:SetAttribute(Ball.A_OWNER, 0)
end

-- the server simulates the ball for a moment (it just moved it itself)
local function serverHold(h: Handle, seconds: number)
	h.serverUntil = math.max(h.serverUntil, os.clock() + seconds)
	h.kickOwner = nil
	setOwner(h, nil)
end

local function flatDist(a: Vector3, b: Vector3): number
	return Vector3.new(a.X - b.X, 0, a.Z - b.Z).Magnitude
end

-- ── handle methods ────────────────────────────────────────────────────────

local function setHolder(self: Handle, a: Actor?)
	local prev = self.holder
	self.holder = a
	self.holdSince = os.clock()
	self.leashSince = nil
	if a then
		self.lastTouch = a
		self.kickOwner = nil
	end
	self.part:SetAttribute(Ball.A_HOLDER, if a then a.id else 0)
	local part = self.part
	if a and a.player == nil then
		-- a keeper: the ball sits in his hands
		part.Anchored = true
		part.AssemblyLinearVelocity = Vector3.zero
		part.AssemblyAngularVelocity = Vector3.zero
		setOwner(self, nil)
	elseif prev and prev.player == nil and not self.paused then
		unanchor(self)
	end
	if self.opts.onPossess and prev ~= a then
		task.spawn(self.opts.onPossess :: any, a, prev)
	end
end

local function freeze(self: Handle, cf: CFrame)
	local part = self.part
	part.Anchored = true
	part.AssemblyLinearVelocity = Vector3.zero
	part.AssemblyAngularVelocity = Vector3.zero
	part.CFrame = cf
	self.paused = true
	self.kickOwner = nil
	setOwner(self, nil)
	local trail = part:FindFirstChildOfClass("Trail")
	if trail then
		trail.Enabled = false
	end
end

local function release(self: Handle)
	self.paused = false
	unanchor(self)
	serverHold(self, F.SERVER_HOLD * 0.6)
end

-- move the ball, loose, and stop it (a reset). The server simulates it for SERVER_HOLD seconds, so the player's
-- client has the new position before it simulates the ball again (no snap back), and nobody drags it back.
local function place(self: Handle, cf: CFrame)
	local part = self.part
	if self.holder and self.holder.player then
		self:setHolder(nil)
	end
	serverHold(self, F.SERVER_HOLD)
	part.AssemblyLinearVelocity = Vector3.zero
	part.AssemblyAngularVelocity = Vector3.zero
	part.CFrame = cf
end

-- the server takes the ball back and sends it off with velocity v (keeper saves, clearances, resets)
local function deflect(self: Handle, v: Vector3)
	local part = self.part
	if self.holder and self.holder.player == nil then
		self.holder = nil
		self.part:SetAttribute(Ball.A_HOLDER, 0)
	end
	unanchor(self)
	serverHold(self, F.SERVER_HOLD)
	part.AssemblyLinearVelocity = v
	part.AssemblyAngularVelocity = Ball.spin(v)
end

local function destroy(self: Handle)
	if self.destroyed then
		return
	end
	self.destroyed = true
	local i = table.find(balls, self)
	if i then
		table.remove(balls, i)
	end
	for p, b in bound do
		if b.handle == self then
			BallServer.disable(p)
		end
	end
	self.part:Destroy()
end

local nextId = 0

function BallServer.create(opts: Options): Handle
	BallServer.Start()
	nextId += 1
	local id = HttpService:GenerateGUID(false):sub(1, 8) .. tostring(nextId)
	local part = makePart(opts.parent, opts.cframe, opts.name or "Voetbal", opts.accent or RED)
	part:SetAttribute(Ball.A_ID, id)
	part:SetAttribute(Ball.A_HOLDER, 0)
	part:SetAttribute(Ball.A_OWNER, 0)
	part:SetAttribute(Ball.A_PERSONAL, if opts.personal then opts.personal.UserId else 0)
	CollectionService:AddTag(part, Ball.TAG)
	local h: Handle = {
		part = part,
		id = id,
		opts = opts,
		holder = nil,
		holdSince = 0,
		lastTouch = nil,
		lastKicker = nil,
		kickedAt = 0,
		kickKind = "",
		kickId = 0,
		ownerPlayer = nil,
		ownerSince = 0,
		serverUntil = 0,
		kickOwner = nil,
		leashSince = nil,
		goodPos = opts.cframe.Position,
		goodT = os.clock(),
		noTake = {},
		paused = false,
		destroyed = false,
		setHolder = setHolder,
		freeze = freeze,
		release = release,
		deflect = deflect,
		place = place,
		destroy = destroy,
	}
	pcall(function()
		part:SetNetworkOwner(nil)
	end)
	table.insert(balls, h)
	return h
end

-- ── players in a ball game ────────────────────────────────────────────────

local function setGroup(b: Binding, d: Instance)
	if d:IsA("BasePart") and b.groups[d] == nil then
		b.groups[d] = d.CollisionGroup
		d.CollisionGroup = Ball.GROUP_PLAYER
	end
end

local function hookCharacter(b: Binding, char: Model)
	for _, d in char:GetDescendants() do
		setGroup(b, d)
	end
	table.insert(
		b.conns,
		char.DescendantAdded:Connect(function(d)
			setGroup(b, d)
		end)
	)
end

export type Config = {
	actions: string,
	team: number?,
	goal: CFrame?,
	goalW: number?,
	play: string?,
}

-- turn the ball controls on for a player (and take their character out of the ball's collisions)
function BallServer.enable(p: Player, h: Handle, actor: Actor, cfg: Config)
	BallServer.disable(p)
	local b: Binding = {
		handle = h,
		actor = actor,
		groups = {},
		conns = {},
		lastKick = 0,
		lastTackle = 0,
		tackleUntil = 0,
	}
	bound[p] = b
	if p.Character then
		hookCharacter(b, p.Character)
	end
	table.insert(
		b.conns,
		p.CharacterAdded:Connect(function(char)
			b.groups = {}
			hookCharacter(b, char)
		end)
	)
	p:SetAttribute(Ball.P_ID, h.id)
	p:SetAttribute(Ball.P_ACTIONS, cfg.actions)
	p:SetAttribute(Ball.P_TEAM, cfg.team)
	p:SetAttribute(Ball.P_GOAL, cfg.goal)
	p:SetAttribute(Ball.P_GOAL_W, cfg.goalW)
	p:SetAttribute(Ball.P_STUN, nil)
	p:SetAttribute(Ball.P_PLAY, cfg.play or "bal")
end

function BallServer.disable(p: Player)
	local b = bound[p]
	if not b then
		return
	end
	bound[p] = nil
	for _, c in b.conns do
		c:Disconnect()
	end
	for part, group in b.groups do
		if part.Parent then
			part.CollisionGroup = group
		end
	end
	local h = b.handle
	if h.holder == b.actor then
		h:setHolder(nil)
	end
	if h.kickOwner == b.actor then
		h.kickOwner = nil
	end
	if h.ownerPlayer == p then
		setOwner(h, nil)
	end
	if p.Parent then
		for _, a in { Ball.P_PLAY, Ball.P_ID, Ball.P_ACTIONS, Ball.P_TEAM, Ball.P_GOAL, Ball.P_GOAL_W, Ball.P_STUN } do
			p:SetAttribute(a, nil)
		end
	end
end

function BallServer.actorOf(p: Player): Actor?
	local b = bound[p]
	return if b then b.actor else nil
end

-- ── per-frame rules ───────────────────────────────────────────────────────

local function canTake(h: Handle, a: Actor, now: number): boolean
	if a == h.lastKicker and now - h.kickedAt < 0.35 then
		return false
	end
	local until_ = h.noTake[a.id]
	if until_ and now < until_ then
		return false
	end
	local p = a.player
	if p then
		local stun = p:GetAttribute(Ball.P_STUN)
		if type(stun) == "number" and serverNow() < stun then
			return false
		end
	end
	local f = h.opts.canTake
	return f == nil or f(a, now)
end

-- a client ball did something impossible (teleported, far too fast): put it back where it last was
local function takeBack(h: Handle, why: string)
	local part = h.part
	-- remember it first: setOwner (in serverHold) resets goodPos to the current, bad position
	local back = h.goodPos
	warn(("Ball: %s (%s); the server takes the ball back"):format(why, h.ownerPlayer and h.ownerPlayer.Name or "?"))
	if h.holder then
		h:setHolder(nil)
	end
	serverHold(h, 1)
	part.AssemblyLinearVelocity = Vector3.zero
	part.AssemblyAngularVelocity = Vector3.zero
	part.CFrame = CFrame.new(back)
	h.goodPos, h.goodT = back, os.clock()
end

-- who should simulate the ball now
local function chooseOwner(h: Handle, now: number, pos: Vector3, vel: Vector3, holder: Actor?): Player?
	if h.part.Anchored or now < h.serverUntil then
		return nil
	end
	local personal = h.opts.personal
	if personal then
		return personal
	end
	if holder then
		return holder.player -- nil for a keeper (anchored anyway)
	end
	local flatSpeed = Vector3.new(vel.X, 0, vel.Z).Magnitude
	-- the kicker keeps simulating his own shot or pass until it is slow and away from him
	local ko = h.kickOwner
	if ko then
		local kp = ko.player
		local r = ko.root()
		if
			kp
			and kp.Parent
			and r
			and now - h.kickedAt < F.KICK_KEEP_MAX
			and not (flatSpeed < F.KICK_KEEP_SLOW and flatDist(r.Position, pos) > F.KICK_KEEP_FAR)
		then
			return kp
		end
		h.kickOwner = nil
	end
	local cur = h.ownerPlayer
	if flatSpeed > F.PREOWN_MAX_SPEED or not h.opts.actors then
		return cur -- never hand over a fast ball (everyone would see it jump)
	end
	-- a slow loose ball: the nearest player who could take it simulates it already, so his pickup is smooth
	local best: Actor? = nil
	local bestD = math.huge
	local curD = math.huge
	for _, a in h.opts.actors() do
		local p = a.player
		if not p or not p.Parent then
			continue
		end
		local r = a.root()
		if not r then
			continue
		end
		local d = flatDist(r.Position, pos)
		if p == cur then
			curD = d
		end
		if d < F.PREOWN_RADIUS and d < bestD and pos.Y - r.Position.Y < 4 and canTake(h, a, now) then
			best, bestD = a, d
		end
	end
	if cur and curD < F.PREOWN_RADIUS + 3 and (best == nil or bestD > curD - 2.5) then
		return cur
	end
	if now - h.ownerSince < F.OWNER_MIN_TIME then
		return cur
	end
	return if best then best.player else nil
end

local function stepBall(h: Handle, dt: number, now: number)
	local part = h.part
	if h.destroyed or not part.Parent then
		return
	end
	if h.paused then
		return
	end
	local holder = h.holder
	-- a keeper holds it: follow his hands
	if holder and holder.player == nil then
		local r = holder.root()
		if r then
			part.CFrame = CFrame.new(r.Position + r.CFrame.LookVector * 1.6 + Vector3.new(0, 0.2, 0))
		end
		h.goodPos, h.goodT = part.Position, now
		return
	end
	local pos = part.Position
	local vel = part.AssemblyLinearVelocity
	if vel.X ~= vel.X or vel.Y ~= vel.Y or vel.Z ~= vel.Z or pos.X ~= pos.X or pos.Y ~= pos.Y or pos.Z ~= pos.Z then
		takeBack(h, "NaN")
		return
	end
	-- loose anti-cheat for a ball a client simulates: no teleports, nothing far faster than MAX_SPEED
	if h.ownerPlayer then
		local moved = (pos - h.goodPos).Magnitude
		if moved > F.MAX_SPEED * 1.15 * math.min(now - h.goodT, 1) + F.TELEPORT_SLACK then
			takeBack(h, "ball teleported")
			return
		elseif vel.Magnitude > F.MAX_SPEED * 1.3 then
			takeBack(h, "ball too fast")
			return
		end
		if moved > 0.01 then
			h.goodPos, h.goodT = pos, now
		end
	else
		h.goodPos, h.goodT = pos, now
	end
	-- the holder keeps it unless it stays far away for a while (normally his client reports a mistake first)
	if holder then
		local r = holder.root()
		local far = r == nil
		if r then
			local limit = F.LEASH
				+ Vector3.new(r.AssemblyLinearVelocity.X, 0, r.AssemblyLinearVelocity.Z).Magnitude
					* F.LEASH_PER_SPEED
			far = flatDist(r.Position, pos) > limit or pos.Y - r.Position.Y > 25
		end
		if far then
			h.leashSince = h.leashSince or now
			if r == nil or now - (h.leashSince :: number) > F.LEASH_TIME then
				h:setHolder(nil)
				holder = nil
			end
		else
			h.leashSince = nil
		end
	end
	local personal = h.opts.personal
	-- pickups (fallback for the client's claim) and interceptions of a really heavy touch
	if personal then
		local a = h.opts.personalActor
		if a and not holder then
			local r = a.root()
			if r and flatDist(r.Position, pos) < F.PICKUP and pos.Y - r.Position.Y < 2.5 and canTake(h, a, now) then
				h:setHolder(a)
				holder = a
			end
		end
	elseif h.opts.actors then
		local hr = if holder then holder.root() else nil
		local hd = if hr then flatDist(hr.Position, pos) else math.huge
		local best: Actor? = nil
		local bestD = math.huge
		for _, a in h.opts.actors() do
			if a == holder or not a.player then
				continue
			end
			local r = a.root()
			if not r then
				continue
			end
			local d = flatDist(r.Position, pos)
			if pos.Y - r.Position.Y > 2.5 then
				continue
			end
			if holder then
				if
					d < F.STEAL_RANGE
					and hd > F.STEAL_LOOSE
					and d < hd - 0.4
					and d < bestD
					and holder.team ~= a.team
					and now - h.holdSince > F.STEAL_GRACE
					and canTake(h, a, now)
				then
					best, bestD = a, d
				end
			elseif d < F.PICKUP and d < bestD and canTake(h, a, now) then
				best, bestD = a, d
			end
		end
		if best then
			if holder then
				h.noTake[holder.id] = now + 0.5
			end
			h:setHolder(best)
			holder = best
		end
	end
	-- who simulates it
	setOwner(h, chooseOwner(h, now, pos, vel, holder))
	-- the server simulates it: speed limit, rolling resistance and matching spin on the ground
	if h.ownerPlayer == nil and not part.Anchored then
		if vel.Magnitude > F.MAX_SPEED then
			vel = vel.Unit * F.MAX_SPEED
			part.AssemblyLinearVelocity = vel
		end
		local flatV = Vector3.new(vel.X, 0, vel.Z)
		if math.abs(vel.Y) < 3 and flatV.Magnitude > 0.05 then
			local nv = Ball.damp(vel, dt, F.ROLL_DAMP)
			part.AssemblyLinearVelocity = nv
			part.AssemblyAngularVelocity = Ball.spin(nv)
		end
	end
end

local function stepTackles(now: number)
	for p, b in bound do
		if now >= b.tackleUntil then
			continue
		end
		local h = b.handle
		local victim = h.holder
		local me = b.actor
		local r = me.root()
		if not r then
			continue
		end
		local pos = h.part.Position
		if victim == nil then
			-- slide onto a loose ball
			if not h.paused and flatDist(r.Position, pos) < Ball.TACKLE_RANGE and canTake(h, me, now) then
				b.tackleUntil = 0
				h:setHolder(me)
			end
		elseif victim ~= me and victim.player and victim.team ~= me.team and not victim.keeper then
			local vr = victim.root()
			local near = flatDist(r.Position, pos) < Ball.TACKLE_RANGE
				or (vr ~= nil and flatDist(r.Position, vr.Position) < Ball.TACKLE_RANGE - 0.8)
			if near and canTake(h, me, now) then
				b.tackleUntil = 0
				h.noTake[victim.id] = now + Ball.STUN_SECONDS
				local vp = victim.player :: Player
				vp:SetAttribute(Ball.P_STUN, serverNow() + Ball.STUN_SECONDS)
				h:setHolder(me)
				fire("tackle", { pos = pos, won = true, by = p.UserId, victim = vp.UserId })
				if h.opts.onTackle then
					task.spawn(h.opts.onTackle :: any, me, victim)
				end
			end
		end
	end
end

-- ── input ─────────────────────────────────────────────────────────────────

local KINDS = { shoot = true, pass = true, lob = true }

local function validDir(v: any): Vector3?
	if typeof(v) ~= "Vector3" then
		return nil
	end
	if v.X ~= v.X or v.Y ~= v.Y or v.Z ~= v.Z or v.Magnitude > 1e4 then
		return nil
	end
	local f = Ball.flatUnit(v)
	return if f == Vector3.zero then nil else f
end

local function onKick(p: Player, kind: any, dirAny: any, powerAny: any, loftAny: any)
	local b = bound[p]
	if not b or type(kind) ~= "string" or not KINDS[kind] then
		return
	end
	local dir = validDir(dirAny)
	local power = tonumber(powerAny)
	local loft = tonumber(loftAny) or 0
	if not dir or not power or power ~= power or loft ~= loft then
		return
	end
	local now = os.clock()
	if now - b.lastKick < F.KICK_GAP - 0.08 then
		return
	end
	local h = b.handle
	local me = b.actor
	local r = me.root()
	if not r or h.paused or h.destroyed or h.part.Anchored then
		return
	end
	local part = h.part
	local pos = part.Position
	local d = flatDist(r.Position, pos)
	if h.holder == me then
		-- the ball must be at your feet (no kicking it through a hurdle from the other side)
		if d > F.HOLD_KICK_RANGE + 3 then
			return
		end
	else
		local loose = h.holder == nil
		local mine = h.opts.personal == p
		local v = part.AssemblyLinearVelocity
		local slack = 2 + Vector3.new(v.X, 0, v.Z).Magnitude * 0.1
		if not (loose and (mine or canTake(h, me, now)) and d < F.KICK_RANGE + slack and pos.Y - r.Position.Y < 4) then
			return
		end
	end
	b.lastKick = now
	local v = Ball.kickVelocity(kind, dir, math.clamp(power, 0, 1), math.clamp(loft, 0, 1))
	local clientSim = h.ownerPlayer == p
	h:setHolder(nil)
	h.lastTouch = me
	h.lastKicker = me
	h.kickedAt = now
	h.kickKind = kind
	h.kickId += 1
	if clientSim then
		-- the kicker's client already applied it; it keeps simulating its own kick (smooth for him, no hand-off)
		h.kickOwner = me
	else
		-- the server (or someone else's client) simulates this ball: the server applies the kick and keeps it
		-- for a moment, so nobody resumes from an old copy without the kick
		serverHold(h, F.SERVER_HOLD)
		part.AssemblyLinearVelocity = v
		part.AssemblyAngularVelocity = Ball.spin(v)
	end
	fire("kick", { pos = pos, power = power, kind = kind, by = p.UserId })
	if h.opts.onKick then
		task.spawn(h.opts.onKick :: any, me, kind, power)
	end
end

-- the client says the loose ball is at its feet (its own copy, so no lag); accepted with a lag margin
local function onClaim(p: Player)
	local b = bound[p]
	if not b then
		return
	end
	local h = b.handle
	local me = b.actor
	local r = me.root()
	if not r or h.holder ~= nil or h.paused or h.destroyed or h.part.Anchored then
		return
	end
	local personal = h.opts.personal
	if personal and personal ~= p then
		return
	end
	local now = os.clock()
	if not canTake(h, me, now) then
		return
	end
	local part = h.part
	local pos = part.Position
	local bv = part.AssemblyLinearVelocity
	local rv = r.AssemblyLinearVelocity
	local speeds = Vector3.new(bv.X, 0, bv.Z).Magnitude + Vector3.new(rv.X, 0, rv.Z).Magnitude
	local tolerance = math.min(F.PICKUP + F.CLAIM_SLACK + speeds * F.CLAIM_PER_SPEED, F.CLAIM_MAX)
	if flatDist(r.Position, pos) > tolerance or pos.Y - r.Position.Y > 4 then
		return
	end
	h:setHolder(me)
end

-- the holder's client lost the ball by a clear mistake (it got stuck, or flew off)
local function onLost(p: Player)
	local b = bound[p]
	if b and b.handle.holder == b.actor then
		b.handle:setHolder(nil)
	end
end

local function onTackle(p: Player)
	local b = bound[p]
	if not b then
		return
	end
	local now = os.clock()
	if now - b.lastTackle < F.TACKLE_COOLDOWN - 0.2 then
		return
	end
	local stun = p:GetAttribute(Ball.P_STUN)
	if type(stun) == "number" and serverNow() < stun then
		return
	end
	b.lastTackle = now
	b.tackleUntil = now + F.TACKLE_WINDOW
end

-- ── loop ──────────────────────────────────────────────────────────────────

function BallServer.Start()
	if started then
		return
	end
	started = true
	BallServer.setupGroups()
	eventRemote = Remotes.event(Ball.EVENT_REMOTE)
	local input = Remotes.event(Ball.INPUT_REMOTE)
	-- per player and per action: a claim right before a kick must not swallow the kick
	local GAPS: { [string]: number } = { kick = 0.08, tackle = 0.08, claim = 0.1, lost = 0.1 }
	local last: { [Player]: { [string]: number } } = {}
	input.OnServerEvent:Connect(function(p: Player, action: any, a1: any, a2: any, a3: any, a4: any)
		local gap = if type(action) == "string" then GAPS[action] else nil
		if not gap then
			return
		end
		local now = os.clock()
		local mine = last[p]
		if not mine then
			mine = {}
			last[p] = mine
		end
		if now - (mine[action] or 0) < gap then
			return
		end
		mine[action] = now
		if action == "kick" then
			onKick(p, a1, a2, a3, a4)
		elseif action == "tackle" then
			onTackle(p)
		elseif action == "claim" then
			onClaim(p)
		elseif action == "lost" then
			onLost(p)
		end
	end)
	Players.PlayerRemoving:Connect(function(p)
		last[p] = nil
		BallServer.disable(p)
	end)
	RunService.Heartbeat:Connect(function(dt)
		local now = os.clock()
		for _, h in table.clone(balls) do
			local ok, err = pcall(stepBall, h, dt, now)
			if not ok then
				warn("Ball: step failed:", err)
			end
		end
		local ok, err = pcall(stepTackles, now)
		if not ok then
			warn("Ball: tackles failed:", err)
		end
	end)
end

return BallServer
