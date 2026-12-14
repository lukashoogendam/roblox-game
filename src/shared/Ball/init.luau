--!strict
-- Shared ball rules for every ball game (Wedstrijd op veld 1, Dribbelparcours): the FEEL tuning table, close control,
-- kick velocities, aim assist and pass targeting. Pure functions only, so the server (src/server/Ball) and the
-- client controller (src/client/Ball) compute exactly the same thing.
--
-- How a ball works:
--   * One unanchored physics ball. The server decides who has it (ball attribute Holder = UserId, negative for a
--     keeper bot, 0 = loose) and whose computer simulates it (Owner = UserId, 0 = server).
--   * While a player has the ball, their client owns it (SetNetworkOwner) and runs Ball.dribble every frame: a
--     continuous controller that keeps the ball just in front of the feet, curls it round you on sharp turns and
--     pulses it out a little on every "touch". Lag-free on their own screen.
--   * Possession only changes by a tackle, a kick (shot, pass, lob), a keeper, or a clear mistake (the ball gets
--     stuck, e.g. against a cone, and the client reports it). The server only checks loosely (a long leash and an
--     anti-teleport check), so lag never costs you the ball.
--   * Ownership changes hands as rarely as possible: the kicker keeps simulating his own shot or pass, a loose
--     slow ball is handed early to the nearest player (so his pickup needs no hand-off), a personal ball always
--     stays with its player (except for a moment after the server moves it).
--   * Whoever simulates a loose ball applies the rolling resistance (Ball.damp) and keeps the spin matching.
--   * Characters in a ball game and balls never collide (collision groups), so the ball only moves by these rules.
--
-- Player attributes a mode sets (server) for the client controller:
--   BalSpel      "voetbal" | "dribbel" | nil   controls on
--   BalActies    "shoot,pass,lob,sprint,tackle" (comma list)
--   BalId        id of the ball this player plays with (ball attribute BalId)
--   BalTeam      team number (pass targets: players with the same BalSpel and BalTeam)
--   BalDoel      CFrame of the goal mouth to aim at (looking into the field); BalDoelBreed = its half width
--   BalGestruikeld  server time until which this player stumbles after being tackled

local Ball = {}

Ball.SIZE = 2.2
Ball.RADIUS = Ball.SIZE / 2
Ball.TAG = "SvcBal"

-- collision groups (registered by the server; the course builder uses GROUP_ONLY for hurdles)
Ball.GROUP = "SvcBal" -- balls (do not collide with players or with each other)
Ball.GROUP_PLAYER = "SvcBalSpeler" -- characters while they play a ball game
Ball.GROUP_ONLY = "SvcBalAlleen" -- course pieces that stop the ball but not people

-- remotes (ReplicatedStorage.ModeRemotes)
-- client -> server: ("kick", kind, dir, power, loft) | ("tackle", dir) | ("claim") | ("lost")
Ball.INPUT_REMOTE = "BalInput"
Ball.EVENT_REMOTE = "BalEvent" -- server -> client: ("kick", { pos, power, kind }) | ("tackle", { pos, won })

-- ball part attributes
Ball.A_HOLDER = "Holder"
Ball.A_OWNER = "Owner"
Ball.A_ID = "BalId"
Ball.A_PERSONAL = "Persoonlijk" -- UserId of the player a personal ball belongs to (0 = a shared ball)

-- player attributes
Ball.P_PLAY = "BalSpel"
Ball.P_ACTIONS = "BalActies"
Ball.P_ID = "BalId"
Ball.P_TEAM = "BalTeam"
Ball.P_GOAL = "BalDoel"
Ball.P_GOAL_W = "BalDoelBreed"
Ball.P_STUN = "BalGestruikeld"

-- ── FEEL: every number that changes how the ball plays, in one place ─────────────────────────────────
-- Distances in studs, speeds in studs/s, times in seconds. Tune these in playtests.
local FEEL = {
	-- running (the controller sets WalkSpeed itself while you play, so shop speed upgrades do not count)
	WALK = 16,
	SPRINT = 22.5,
	WITH_BALL = 0.94, -- a little slower with the ball at your feet, so defenders can catch up
	STUN_SPEED = 5,
	STUN_SECONDS = 0.9,
	STAMINA_DRAIN = 0.26, -- per second of sprinting (full bar = ~4 s)
	STAMINA_REGEN = 0.2,
	STAMINA_DELAY = 0.6, -- seconds after sprinting before the bar refills
	STAMINA_MIN = 0.12, -- below this you cannot start a sprint

	-- close control (client, every frame while you have the ball)
	LEAD = 2.1, -- ball centre this far in front of your root when standing (2.1 = touching the toes)
	LEAD_PER_SPEED = 0.02, -- + this much per stud/s of run speed (a bit further ahead at sprint)
	FOOT_SIDE = 0.35, -- shifted this much towards the right foot
	TOUCH_LEN_MIN = 0.25, -- each touch pushes the ball this much further out, and then it comes back ...
	TOUCH_LEN_PER_SPEED = 0.045, -- ... + this per stud/s of run speed ...
	TOUCH_LEN_MAX = 1.3, -- ... but never more than this (so walk ~2.4-3.3, sprint ~2.5-3.8 from the root)
	TOUCH_MIN_SPEED = 4, -- slower than this: no touches, the ball rests in front of the feet
	TOUCH_PERIOD_MAX = 0.5, -- seconds between touches at a slow jog ...
	TOUCH_PERIOD_PER_SPEED = 0.01, -- ... minus this per stud/s ...
	TOUCH_PERIOD_MIN = 0.3, -- ... quickest touches when sprinting
	TURN_RATE = 720, -- degrees/s the "ball direction" follows your move direction (lower = wider arcs)
	ARC_STEP = 55, -- degrees: the ball is steered round you along a circle, never through you
	KP = 11, -- how hard the ball is pulled to its spot (1/s); higher = tighter, lower = looser
	CATCHUP_MAX = 30, -- the ball moves at most this much faster than you to get back to its spot
	ACCEL = 320, -- max change of ball velocity (studs/s per s) when walking ...
	ACCEL_SPRINT = 260, -- ... and when sprinting (a bit less agile)
	AIR_CONTROL = 0.3, -- fraction of that while the ball is off the ground
	MISTAKE_OFF = 4.5, -- the ball is this far from its spot ...
	MISTAKE_TIME = 0.6, -- ... this long (blocked by a cone or a board): you lose it
	MISTAKE_HIGH = 3, -- the ball is this much above your root ...
	MISTAKE_AIR_TIME = 0.8, -- ... this long: you lose it
	MISTAKE_GRACE = 0.4, -- no mistake checks right after you get the ball (it is still being curled round)
	HOLD_KICK_RANGE = 5, -- you can only shoot/pass/lob a ball you hold when it is this close

	-- possession (server, and the client's pickup claim)
	PICKUP = 3.4, -- a loose ball this close to your feet is yours (your client claims it)
	KICK_RANGE = 6, -- a loose ball this close can be kicked straight away (one-touch)
	CLAIM_SLACK = 3, -- the server accepts a claim this much further (lag) ...
	CLAIM_PER_SPEED = 0.12, -- ... + this per stud/s of ball + player speed ...
	CLAIM_MAX = 12, -- ... up to this
	CLAIM_GAP = 0.2, -- seconds between claims
	CLAIM_PREDICT = 0.5, -- personal ball: start dribbling right away, the server confirms within this time
	LEASH = 16, -- the server drops possession when the ball is further than this from the holder ...
	LEASH_PER_SPEED = 0.25, -- ... + this per stud/s of the holder's speed (lag margin) ...
	LEASH_TIME = 0.75, -- ... for this long (normally the client reports a mistake long before that)
	STEAL_RANGE = 2.2, -- an opponent this close to a ball that is ...
	STEAL_LOOSE = 4.6, -- ... further than this from its holder (a really heavy touch) can take it
	STEAL_GRACE = 0.6, -- not in the first moments after a pickup

	-- ownership (server)
	SERVER_HOLD = 0.5, -- after the server moves the ball (reset, keeper, release) it simulates it this long
	KICK_KEEP_MAX = 6, -- the kicker keeps simulating his own kick at most this long ...
	KICK_KEEP_SLOW = 15, -- ... or until the ball is slower than this ...
	KICK_KEEP_FAR = 15, -- ... and this far from him
	PREOWN_RADIUS = 9, -- a slow loose ball is handed to the nearest player within this distance ...
	PREOWN_MAX_SPEED = 18, -- ... when it is slower than this (a hand-off of a fast ball would jump)
	OWNER_MIN_TIME = 0.3, -- no ownership switch within this time of the last one (except for possession)
	MAX_SPEED = 125, -- nothing goes faster; a client ball much faster than this is taken back
	TELEPORT_SLACK = 10, -- a client ball that jumps further than MAX_SPEED allows + this is put back

	-- rolling
	ROLL_DAMP = 0.85, -- rolling resistance of a loose ball (per s, exponential)
	KICK_GAP = 0.3, -- seconds between kicks

	-- tackling
	TACKLE_COOLDOWN = 1.4,
	TACKLE_WINDOW = 0.45, -- seconds a tackle can win the ball
	TACKLE_RANGE = 5,
	SLIDE_SPEED = 34,
	SHOULDER_SPEED = 24,

	-- shooting
	FULL_CHARGE = 0.9, -- seconds of holding for full power
	AUTO_RELEASE = 1.8,
	ASSIST_ANGLE = 22, -- degrees: shots this close to the goal direction are bent inside the posts
}
Ball.FEEL = FEEL

-- the same numbers under their old names (other code uses these)
Ball.WALK = FEEL.WALK
Ball.SPRINT = FEEL.SPRINT
Ball.WITH_BALL = FEEL.WITH_BALL
Ball.STUN_SPEED = FEEL.STUN_SPEED
Ball.STUN_SECONDS = FEEL.STUN_SECONDS
Ball.STAMINA_DRAIN = FEEL.STAMINA_DRAIN
Ball.STAMINA_REGEN = FEEL.STAMINA_REGEN
Ball.STAMINA_DELAY = FEEL.STAMINA_DELAY
Ball.STAMINA_MIN = FEEL.STAMINA_MIN
Ball.FEET = FEEL.LEAD
Ball.REACH = FEEL.HOLD_KICK_RANGE
Ball.LOSE = FEEL.LEASH -- (no longer an instant drop: see LEASH_TIME)
Ball.STEAL = FEEL.STEAL_RANGE
Ball.STEAL_GRACE = FEEL.STEAL_GRACE
Ball.PICKUP = FEEL.PICKUP
Ball.KICK_RANGE = FEEL.KICK_RANGE
Ball.ROLL_DAMP = FEEL.ROLL_DAMP
Ball.KICK_GAP = FEEL.KICK_GAP
Ball.MAX_SPEED = FEEL.MAX_SPEED
Ball.TACKLE_COOLDOWN = FEEL.TACKLE_COOLDOWN
Ball.TACKLE_WINDOW = FEEL.TACKLE_WINDOW
Ball.TACKLE_RANGE = FEEL.TACKLE_RANGE
Ball.SLIDE_SPEED = FEEL.SLIDE_SPEED
Ball.SHOULDER_SPEED = FEEL.SHOULDER_SPEED
Ball.FULL_CHARGE = FEEL.FULL_CHARGE
Ball.AUTO_RELEASE = FEEL.AUTO_RELEASE
Ball.ASSIST_ANGLE = math.rad(FEEL.ASSIST_ANGLE)

-- Animation clips (R15, made with Studio's animation generator). Empty = the client swings the body
-- procedurally (only the local player sees that; clips replicate to everyone).
Ball.ANIMS = {
	kick = "rbxassetid://71610821063866",
	pass = "rbxassetid://117392998248250",
	chip = "rbxassetid://71610821063866",
	slide = "rbxassetid://76933962980255",
	shoulder = "",
}

local function flat(v: Vector3): Vector3
	return Vector3.new(v.X, 0, v.Z)
end
Ball.flat = flat

local function flatUnit(v: Vector3): Vector3
	local f = Vector3.new(v.X, 0, v.Z)
	return if f.Magnitude > 1e-3 then f.Unit else Vector3.zero
end
Ball.flatUnit = flatUnit

-- spin that matches rolling along the ground with velocity v
function Ball.spin(v: Vector3): Vector3
	return Vector3.new(v.Z, 0, -v.X) / Ball.RADIUS
end

-- rolling resistance: the flat velocity after dt seconds
function Ball.damp(v: Vector3, dt: number, k: number): Vector3
	local f = math.exp(-k * dt)
	return Vector3.new(v.X * f, v.Y, v.Z * f)
end

-- rotate a flat vector about +Y
local function rotY(v: Vector3, a: number): Vector3
	local c, s = math.cos(a), math.sin(a)
	return Vector3.new(v.X * c + v.Z * s, 0, -v.X * s + v.Z * c)
end

-- the right-hand side of a flat direction
local function rightOf(v: Vector3): Vector3
	return Vector3.new(-v.Z, 0, v.X)
end

-- Turn flat unit `from` towards flat unit `to` by at most maxAngle (radians). When they point opposite ways it
-- goes round via `prefer` (default: the right).
local function turnToward(from: Vector3, to: Vector3, maxAngle: number, prefer: Vector3?): Vector3
	local ang = math.acos(math.clamp(from:Dot(to), -1, 1))
	if ang <= maxAngle then
		return to
	end
	local side = from.Z * to.X - from.X * to.Z
	if math.abs(side) < 1e-3 then
		local p = prefer or rightOf(from)
		side = from.Z * p.X - from.X * p.Z
		if side == 0 then
			side = 1
		end
	end
	return rotY(from, if side > 0 then maxAngle else -maxAngle)
end
Ball.turnToward = turnToward

-- Close-control state of the holder's client. Reset it (Ball.newCarry) whenever you get the ball.
export type Carry = {
	heading: Vector3, -- where the ball goes: follows the move direction at TURN_RATE
	phase: number, -- 0..1 through the current touch
	farFor: number, -- seconds the ball has been far from its spot
	airFor: number, -- seconds the ball has been high in the air
	age: number, -- seconds since you got the ball
}

function Ball.newCarry(): Carry
	return { heading = Vector3.zero, phase = 0.999, farFor = 0, airFor = 0, age = 0 }
end

-- One frame of close control for the holder's client.
--   c         the Carry state (updated)
--   ballPos/ballVel  the ball; rootPos/rootVel  the holder's HumanoidRootPart
--   moveDir   where the player wants to go (Humanoid.MoveDirection), lookDir  where the character faces
--   grounded  the ball is on (or just above) the ground; sprinting  the sprint is on
-- Returns the new ball velocity, whether this frame was a touch (sound), and whether the ball is lost (a clear
-- mistake: stuck against something, or high in the air for too long).
function Ball.dribble(
	c: Carry,
	ballPos: Vector3,
	ballVel: Vector3,
	rootPos: Vector3,
	rootVel: Vector3,
	moveDir: Vector3,
	lookDir: Vector3,
	grounded: boolean,
	sprinting: boolean,
	dt: number
): (Vector3, boolean, boolean)
	local F = FEEL
	c.age += dt
	local rv = flat(rootVel)
	local speed = rv.Magnitude
	local rel = flat(ballPos - rootPos)
	local dist = rel.Magnitude

	-- the ball's direction follows where you run (or face), quickly but not instantly: on a turn you see it curl
	local want = if moveDir.Magnitude > 0.1 then flatUnit(moveDir) else flatUnit(lookDir)
	if want == Vector3.zero then
		want = if c.heading ~= Vector3.zero then c.heading else Vector3.new(0, 0, -1)
	end
	local prevHeading = c.heading
	if prevHeading == Vector3.zero then
		c.heading = want
		prevHeading = want
	else
		c.heading = turnToward(prevHeading, want, math.rad(F.TURN_RATE) * dt)
	end
	local h = c.heading
	local right = rightOf(h)

	-- the touch rhythm: each touch pushes the spot out a little, then it comes back to the feet
	local touched = false
	local pulse = 0
	if speed > F.TOUCH_MIN_SPEED then
		local period = math.clamp(F.TOUCH_PERIOD_MAX - speed * F.TOUCH_PERIOD_PER_SPEED, F.TOUCH_PERIOD_MIN, 1)
		c.phase += dt / period
		if c.phase >= 1 then
			c.phase -= math.floor(c.phase)
			touched = true
		end
		local len = math.clamp(F.TOUCH_LEN_MIN + speed * F.TOUCH_LEN_PER_SPEED, 0, F.TOUCH_LEN_MAX)
		pulse = len * (1 - c.phase) ^ 2
	else
		c.phase = 0.999 -- the first step after standing is a touch straight away
	end
	local lead = F.LEAD + math.min(speed, 30) * F.LEAD_PER_SPEED

	-- the spot: in front of the feet in the ball's direction. A ball beside or behind you is steered round you
	-- along the circle (at most ARC_STEP ahead of where it is now), so it never cuts through your legs.
	local aim = h
	if dist > 0.4 then
		aim = turnToward(rel / dist, h, math.rad(F.ARC_STEP), right)
	end
	local front = math.max(aim:Dot(h), 0)
	local target = flat(rootPos) + aim * (lead + pulse * front) + right * (F.FOOT_SIDE * front)

	-- velocity steering: run with the player, plus a pull towards the spot, plus the spot's own swing on a turn
	local err = target - flat(ballPos)
	local pull = err * F.KP
	if pull.Magnitude > F.CATCHUP_MAX then
		pull = pull.Unit * F.CATCHUP_MAX
	end
	local swing = Vector3.zero
	if dt > 0 then
		swing = (h - prevHeading) * (lead / dt) * front
		if swing.Magnitude > 40 then
			swing = swing.Unit * 40
		end
	end
	local desired = rv + pull + swing
	local bv = flat(ballVel)
	local accel = if sprinting then F.ACCEL_SPRINT else F.ACCEL
	if not grounded then
		accel *= F.AIR_CONTROL
	end
	local dv = desired - bv
	local maxDv = accel * dt
	if dv.Magnitude > maxDv then
		dv = dv.Unit * maxDv
	end
	local nv = bv + dv

	-- a clear mistake? (the ball is held back by a cone or board, or flies off)
	local off = err.Magnitude
	if off > F.MISTAKE_OFF then
		c.farFor += dt
	elseif off < F.MISTAKE_OFF * 0.7 then
		c.farFor = 0
	end
	if not grounded and ballPos.Y - rootPos.Y > F.MISTAKE_HIGH then
		c.airFor += dt
	else
		c.airFor = 0
	end
	local lost = c.age > F.MISTAKE_GRACE and (c.farFor > F.MISTAKE_TIME or c.airFor > F.MISTAKE_AIR_TIME)
	return Vector3.new(nv.X, ballVel.Y, nv.Z), touched, lost
end

-- Velocity for a kick. kind: "shoot" | "pass" | "lob"; dir: flat unit direction; power 0..1; loft 0..1 (camera
-- pitch: look up to lift a shot).
--   shoot  hard and low, up to ~110 studs/s
--   pass   along the ground; power maps to the pass speed (see Ball.passPower)
--   lob    a little power = a chip over a hurdle, more = a long high ball
function Ball.kickVelocity(kind: string, dir: Vector3, power: number, loft: number): Vector3
	local d = flatUnit(dir)
	local p = math.clamp(power, 0, 1)
	local l = math.clamp(loft, 0, 1)
	if kind == "pass" then
		return d * (26 + p * 52) + Vector3.yAxis * 1.5
	elseif kind == "lob" then
		if p < 0.35 then
			-- chip: short and steep
			return d * (18 + p * 30) + Vector3.yAxis * (37 + p * 12)
		end
		return d * (26 + p * 48) + Vector3.yAxis * (38 + p * 22)
	end
	local h = 36 + p * 74
	return d * h + Vector3.yAxis * (3 + p * 8 + l * (12 + p * 18))
end

-- the pass power that makes a ground pass arrive at about walking pace after `dist` studs
function Ball.passPower(dist: number): number
	local u0 = dist * Ball.ROLL_DAMP + 12
	return math.clamp((u0 - 26) / 52, 0, 1)
end

-- Gentle aim assist for young players: a shot roughly at the goal is bent so it crosses the goal line inside the
-- posts (at most 80% of the half width out). Shots already inside that are left alone, so corners stay corners.
--   mouth: CFrame on the goal line, looking into the field (its +Z points behind the goal); halfW: half width
function Ball.assist(dir: Vector3, from: Vector3, mouth: CFrame, halfW: number, maxAngle: number): Vector3
	local d = flatUnit(dir)
	local lp = mouth:PointToObjectSpace(from)
	local ld = mouth:VectorToObjectSpace(d)
	local dist = math.sqrt(lp.X * lp.X + lp.Z * lp.Z)
	if lp.Z > -1 or dist > 170 or ld.Z <= 1e-3 then
		return d
	end
	-- angle between the kick and the line to the goal centre
	local tx, tz = -lp.X / dist, -lp.Z / dist
	local cos = math.clamp(ld.X * tx + ld.Z * tz, -1, 1)
	if math.acos(cos) > maxAngle then
		return d
	end
	local t = -lp.Z / ld.Z
	local crossX = lp.X + ld.X * t
	local aimX = math.clamp(crossX, -halfW * 0.8, halfW * 0.8)
	if aimX == crossX then
		return d
	end
	local target = mouth:PointToWorldSpace(Vector3.new(aimX, 0, 0))
	return flatUnit(target - from)
end

export type Mate = { pos: Vector3, vel: Vector3 }

-- The team-mate a pass in `look` direction goes to: the best one within ~55 degrees, nearer and straighter is
-- better. Returns the (led) target point, or nil when nobody is in that direction.
function Ball.passTarget(from: Vector3, look: Vector3, mates: { Mate }): Vector3?
	local l = flatUnit(look)
	local best: Vector3? = nil
	local bestScore = math.huge
	for _, m in mates do
		local to = flat(m.pos - from)
		local dist = to.Magnitude
		if dist < 5 or dist > 130 then
			continue
		end
		local ang = math.acos(math.clamp(to.Unit:Dot(l), -1, 1))
		if ang > math.rad(55) then
			continue
		end
		local score = dist * (1 + ang * 2.5)
		if score < bestScore then
			bestScore = score
			-- lead the run a little: the ball takes roughly dist / 45 seconds
			local lead = flat(m.vel) * math.clamp(dist / 45, 0.1, 1.2)
			best = m.pos + lead
		end
	end
	return best
end

-- comma list -> set
function Ball.actions(list: any): { [string]: boolean }
	local set = {}
	if type(list) == "string" then
		for _, a in string.split(list, ",") do
			set[a] = true
		end
	end
	return set
end

return Ball
