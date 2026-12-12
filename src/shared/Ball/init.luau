--!strict
-- Shared ball rules for every ball game (Wedstrijd op veld 1, Dribbelparcours): constants, the dribble touch,
-- kick velocities, aim assist and pass targeting. Pure functions only, so the server (src/server/Ball) and the
-- client controller (src/client/Ball) compute exactly the same thing.
--
-- How a ball works:
--   * One unanchored physics ball. The server decides who has it (ball attribute Holder = UserId, negative for a
--     keeper bot, 0 = loose) and whose computer simulates it (Owner = UserId, 0 = server).
--   * While a player has the ball, their client owns it (SetNetworkOwner) and runs the dribble below every frame,
--     so close control is lag-free on their screen. The server checks distance and speed and takes it back when
--     something is off. A loose ball goes back to the server (match) or stays with its player (personal ball).
--   * Whoever simulates a loose ball applies the rolling resistance (Ball.damp) and keeps the spin matching.
--   * Characters and balls never collide (collision groups), so the ball only moves by these rules.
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
Ball.INPUT_REMOTE = "BalInput" -- client -> server: ("kick", kind, dir, power, loft) | ("tackle", dir)
Ball.EVENT_REMOTE = "BalEvent" -- server -> client: ("kick", { pos, power, kind }) | ("tackle", { pos, won })

-- ball part attributes
Ball.A_HOLDER = "Holder"
Ball.A_OWNER = "Owner"
Ball.A_ID = "BalId"

-- player attributes
Ball.P_PLAY = "BalSpel"
Ball.P_ACTIONS = "BalActies"
Ball.P_ID = "BalId"
Ball.P_TEAM = "BalTeam"
Ball.P_GOAL = "BalDoel"
Ball.P_GOAL_W = "BalDoelBreed"
Ball.P_STUN = "BalGestruikeld"

-- movement (studs/s); the controller sets WalkSpeed itself while you play, so shop speed upgrades do not count
Ball.WALK = 16
Ball.SPRINT = 22.5
Ball.WITH_BALL = 0.94 -- a little slower with the ball at your feet, so defenders can catch up
Ball.STUN_SPEED = 5
Ball.STUN_SECONDS = 0.9
Ball.STAMINA_DRAIN = 0.26 -- per second of sprinting (full bar = ~4 s)
Ball.STAMINA_REGEN = 0.2
Ball.STAMINA_DELAY = 0.6 -- seconds after sprinting before the bar refills
Ball.STAMINA_MIN = 0.12 -- below this you cannot start a sprint

-- dribbling
Ball.FEET = 2.4 -- distance from the root where a touch happens
Ball.REACH = 3.4 -- flat distance within which the holder can touch the ball
Ball.LOSE = 11 -- holder further than this from the ball: it is loose
Ball.PICKUP = 3.4 -- take a loose ball this close
Ball.KICK_RANGE = 6 -- a loose ball this close can be kicked straight away (one-touch)
Ball.STEAL = 2.6 -- an opponent this close to the ball (and closer than the holder) intercepts a heavy touch
Ball.STEAL_GRACE = 0.6
Ball.HELD_DAMP = 1.2 -- rolling resistance between touches (per s, exponential)
Ball.ROLL_DAMP = 0.85 -- rolling resistance of a loose ball
Ball.TOUCH_BOOST = 1.6 -- a touch sends the ball this many times the run speed ahead
Ball.KICK_GAP = 0.3
Ball.KEEP_AFTER_KICK = 0.3 -- the kicker's client keeps simulating a kicked ball this long (smooth start)
Ball.MAX_SPEED = 125 -- server clamp

-- tackling
Ball.TACKLE_COOLDOWN = 1.4
Ball.TACKLE_WINDOW = 0.45 -- seconds a tackle can win the ball
Ball.TACKLE_RANGE = 5
Ball.SLIDE_SPEED = 34
Ball.SHOULDER_SPEED = 24

-- shooting
Ball.FULL_CHARGE = 0.9 -- seconds of holding for full power
Ball.AUTO_RELEASE = 1.8
Ball.ASSIST_ANGLE = math.rad(22)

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

-- Seconds between touches at least, by run speed: quicker little touches when running fast.
local function touchGap(speed: number): number
	return math.clamp(0.45 - speed * 0.01, 0.2, 0.45)
end

-- One frame of dribbling for the holder's client.
--   ballPos/ballVel  the ball; rootPos/rootVel  the holder's HumanoidRootPart
--   moveDir  where the player wants to go (Humanoid.MoveDirection), lookDir  where the character faces
--   sinceTouch  seconds since the last touch; grounded  the ball is on (or just above) the ground
-- Returns the new ball velocity (nil = leave it rolling) and whether this was a touch.
function Ball.dribble(
	ballPos: Vector3,
	ballVel: Vector3,
	rootPos: Vector3,
	rootVel: Vector3,
	moveDir: Vector3,
	lookDir: Vector3,
	sinceTouch: number,
	grounded: boolean,
	dt: number
): (Vector3?, boolean)
	local rel = flat(ballPos - rootPos)
	local dist = rel.Magnitude
	local v = flat(rootVel)
	local speed = v.Magnitude
	local fwd = flatUnit(moveDir)
	if fwd == Vector3.zero then
		fwd = flatUnit(lookDir)
	end
	if not grounded or dist > Ball.REACH + 3 then
		return nil, false
	end
	local ahead = rel:Dot(fwd)
	local side = rel - fwd * ahead
	local bv = flat(ballVel)
	if speed < 3.5 then
		-- (almost) standing: settle the ball softly just in front of the feet
		local err = fwd * Ball.FEET - rel
		local want = v + err * 5
		if want.Magnitude > 18 then
			want = want.Unit * 18
		end
		local newV = bv:Lerp(want, 1 - math.exp(-10 * dt))
		return Vector3.new(newV.X, ballVel.Y, newV.Z), false
	end
	-- running: little touches that push the ball ahead; between touches it rolls and you catch up
	local reach = Ball.REACH + speed * 0.03
	local behindOk = ahead > -0.5 or dist < 2.4 -- a ball behind you only at your heels (drag it along)
	if dist <= reach and behindOk and ahead < Ball.FEET + speed * 0.04 and sinceTouch >= touchGap(speed) then
		local push = speed * Ball.TOUCH_BOOST + 2
		local newV = fwd * push - side * 5
		return Vector3.new(newV.X, math.min(ballVel.Y, 0), newV.Z), true
	end
	return nil, false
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
