--!strict
-- Server side of the shared ball (rules and constants: ReplicatedStorage.Shared.Ball). Used by "Wedstrijd op
-- veld 1" (one ball for the match) and the Dribbelparcours (a personal ball per player).
--
--   local h = BallServer.create({ parent = folder, cframe = cf, actors = fn, canTake = fn, personal = player })
--   BallServer.enable(player, h, actor, { actions = "shoot,pass,lob,sprint,tackle", team = 1, goal = cf, goalW = 9 })
--   h:setHolder(actor) / h:freeze(cf) / h:release() / h:deflect(velocity) / h:destroy()
--   BallServer.disable(player)
--
-- Possession: a loose ball is taken by the nearest actor (from opts.actors) in PICKUP range that opts.canTake
-- allows; an opponent can intercept a heavy touch (STEAL) or win the ball with a tackle. A keeper (bot actor)
-- is given the ball by the mode with h:setHolder; the ball then sits in his hands (anchored).
-- Ownership: the holder's client simulates the ball (smooth dribbling); the kicker keeps it KEEP_AFTER_KICK
-- seconds after a kick; otherwise the server (or, for a personal ball, always its player).
-- Validation: the holder must stay within LOSE studs, and nothing goes faster than MAX_SPEED.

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
	part:SetAttribute(Ball.A_OWNER, if p then p.UserId else 0)
end

local function flatDist(a: Vector3, b: Vector3): number
	return Vector3.new(a.X - b.X, 0, a.Z - b.Z).Magnitude
end

-- ── handle methods ────────────────────────────────────────────────────────

local function setHolder(self: Handle, a: Actor?)
	local prev = self.holder
	self.holder = a
	self.holdSince = os.clock()
	if a then
		self.lastTouch = a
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
		part.Anchored = false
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
	setOwner(self, nil)
	local trail = part:FindFirstChildOfClass("Trail")
	if trail then
		trail.Enabled = false
	end
end

local function release(self: Handle)
	self.paused = false
	self.part.Anchored = false
	setOwner(self, nil)
end

-- move a loose ball (keeps it running) and stop it
local function place(self: Handle, cf: CFrame)
	local part = self.part
	setOwner(self, nil)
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
	part.Anchored = false
	setOwner(self, nil)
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
		return
	end
	local pos = part.Position
	local vel = part.AssemblyLinearVelocity
	if vel.X ~= vel.X or vel.Y ~= vel.Y or vel.Z ~= vel.Z then
		h:deflect(Vector3.zero)
		vel = Vector3.zero
	end
	-- the holder keeps it?
	if holder then
		local r = holder.root()
		if not r or flatDist(r.Position, pos) > Ball.LOSE then
			h:setHolder(nil)
			holder = nil
		end
	end
	local personal = h.opts.personal
	-- pickups and interceptions
	if personal then
		local a = h.opts.personalActor
		if a and not holder then
			local r = a.root()
			if r and flatDist(r.Position, pos) < Ball.PICKUP and pos.Y - r.Position.Y < 2.5 and canTake(h, a, now) then
				h:setHolder(a)
				holder = a
			end
		end
	elseif h.opts.actors then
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
			local height = pos.Y - r.Position.Y
			if height > 2.5 then
				continue
			end
			if holder then
				-- intercept a heavy touch: closer to the ball than the holder, and an opponent
				if
					d < Ball.STEAL
					and holder.team ~= a.team
					and now - h.holdSince > Ball.STEAL_GRACE
					and canTake(h, a, now)
				then
					local hr = holder.root()
					local hd = if hr then flatDist(hr.Position, pos) else math.huge
					if d < hd - 0.4 and d < bestD then
						best, bestD = a, d
					end
				end
			elseif d < Ball.PICKUP and d < bestD and canTake(h, a, now) then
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
	local owner: Player? = nil
	if personal then
		owner = personal
	elseif holder and holder.player then
		owner = holder.player
	elseif h.lastKicker and h.lastKicker.player and now - h.kickedAt < Ball.KEEP_AFTER_KICK then
		owner = if h.ownerPlayer == h.lastKicker.player then h.ownerPlayer else nil
	end
	setOwner(h, owner)
	-- speed check
	local speed = vel.Magnitude
	if speed > Ball.MAX_SPEED then
		setOwner(h, nil)
		part.AssemblyLinearVelocity = vel.Unit * Ball.MAX_SPEED
		vel = part.AssemblyLinearVelocity
	end
	-- the server simulates a loose ball: rolling resistance and matching spin on the ground
	if h.ownerPlayer == nil then
		local flatV = Vector3.new(vel.X, 0, vel.Z)
		if math.abs(vel.Y) < 3 and flatV.Magnitude > 0.05 then
			local nv = Ball.damp(vel, dt, Ball.ROLL_DAMP)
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
	if now - b.lastKick < Ball.KICK_GAP - 0.08 then
		return
	end
	local h = b.handle
	local me = b.actor
	local r = me.root()
	if not r or h.paused or h.destroyed then
		return
	end
	local pos = h.part.Position
	if h.holder ~= me then
		local d = flatDist(r.Position, pos)
		local loose = h.holder == nil
		local mine = h.opts.personal == p
		if not (loose and (mine or canTake(h, me, now)) and d < Ball.KICK_RANGE + 1.5 and pos.Y - r.Position.Y < 4) then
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
	if not clientSim then
		-- the server simulates this ball: it applies the kick (the client could not)
		local part = h.part
		local start = r.Position + dir * Ball.FEET
		local y = math.max(pos.Y, r.Position.Y - 1.5)
		if flatDist(pos, start) > 1.5 then
			part.CFrame = CFrame.new(Vector3.new(start.X, y, start.Z))
		end
		part.AssemblyLinearVelocity = v
		part.AssemblyAngularVelocity = Ball.spin(v)
	end
	fire("kick", { pos = pos, power = power, kind = kind, by = p.UserId })
	if h.opts.onKick then
		task.spawn(h.opts.onKick :: any, me, kind, power)
	end
end

local function onTackle(p: Player)
	local b = bound[p]
	if not b then
		return
	end
	local now = os.clock()
	if now - b.lastTackle < Ball.TACKLE_COOLDOWN - 0.2 then
		return
	end
	local stun = p:GetAttribute(Ball.P_STUN)
	if type(stun) == "number" and serverNow() < stun then
		return
	end
	b.lastTackle = now
	b.tackleUntil = now + Ball.TACKLE_WINDOW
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
	local last: { [Player]: number } = {}
	input.OnServerEvent:Connect(function(p: Player, action: any, a1: any, a2: any, a3: any, a4: any)
		local now = os.clock()
		if now - (last[p] or 0) < 0.08 then
			return
		end
		last[p] = now
		if action == "kick" then
			onKick(p, a1, a2, a3, a4)
		elseif action == "tackle" then
			onTackle(p)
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
