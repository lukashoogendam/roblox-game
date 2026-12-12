--!strict
-- Shared settings for "Race door Wassenaar": car handling, liveries, names of remotes/folders/attributes, and the
-- replicated track info. Used by the server (Server.Race, Modes.Race) and the client (RaceDrive, RaceHud).
-- Units: studs, seconds; 3 studs = 1 m, so km/h = studs/s * 1.2.
--
-- Track contract (built by src/build/RaceTrack.luau): Workspace.ClubMap.RaceTrack with attributes IsLoop, Laps,
-- LengthStuds, TrackName; folders Checkpoints (CP001.. in driving order, LookVector = driving direction, spanning
-- the road), Grid (Slot1..Slot8) and Surface (all drivable road parts; a
-- Persistent Model, so it is loaded on every client with StreamingEnabled).
--
-- Player attributes while racing (set by the server, read by the HUD):
--   RaceKind "race" | "practice"      RaceGoAt     server time of GO (countdown before it)
--   RaceLap / RaceLaps               RaceNext     index of the next checkpoint to cross
--   RaceLast  index of the last checkpoint passed (0 = still on the grid; reset point)
--   RacePos / RaceCount              RaceLapStart server time the current lap began
--   RaceBestLap  seconds (0 = none)  RaceFinish   finish time in seconds (0 = still racing)
--   RacePlace    finishing place     RaceDeadline server time the race closes after the winner (0 = none)
--   RaceLivery   chosen livery index (kept between races)

local RaceConfig = {}

RaceConfig.STUDS_PER_METRE = 3
RaceConfig.KMH = 3.6 / 3 -- studs/s -> km/h

RaceConfig.REQUEST = "RaceRequest" -- client -> server: ("reset") | ("leave") | ("livery", index)
RaceConfig.EVENT = "RaceEvent" -- server -> client: (kind, data) banner / lap / finish / missed / results
RaceConfig.CARS = "RaceCars" -- Workspace folder holding every race car (Model, attribute OwnerId)
RaceConfig.INFO = "RaceTrackInfo" -- ReplicatedStorage folder: attributes Name, Laps, IsLoop, Length, Points (JSON)

RaceConfig.ATTRS = {
	"RaceKind",
	"RaceGoAt",
	"RaceLap",
	"RaceLaps",
	"RaceNext",
	"RaceLast",
	"RacePos",
	"RaceCount",
	"RaceLapStart",
	"RaceBestLap",
	"RaceFinish",
	"RacePlace",
	"RaceDeadline",
}

-- names of the parts/constraints in a race car model (server builds them, the driver's client drives them)
RaceConfig.PARTS = {
	root = "Chassis",
	seat = "DriverSeat",
	force = "DriveForce",
	torque = "DriveTorque",
	attachment = "DriveAttachment",
}

-- ── car handling ───────────────────────────────────────────────────────────
RaceConfig.Car = {
	chassis = Vector3.new(5.0, 1.6, 11.4), -- invisible collision box (body mesh is cosmetic)
	bodyFit = Vector3.new(5.5, 4.4, 12.6), -- AI car mesh stretched to this box (1.8 x 1.5 x 4.2 m)
	wheelX = 2.45, -- half track width
	wheelZ = 3.95, -- half wheelbase (front = -Z)
	wheelY = -0.3, -- suspension mount, relative to the chassis centre
	wheelRadius = 1.2,
	wheelWidth = 1.0,
	suspension = 1.9, -- max travel below the mount down to the wheel centre
	restCompression = 0.85, -- sag under the car's weight
	damping = 0.6, -- ratio of critical

	topSpeed = 200, -- on asphalt (240 km/h)
	reverseSpeed = 40,
	accel = 95, -- at standstill; fades towards top speed
	accelCurve = 1.7,
	brake = 170,
	coast = 14, -- engine braking (plus a little air drag)
	airDrag = 0.045,

	grip = 14, -- per second: share of sideways sliding removed (higher = more glued)
	maxSideAccel = 230,
	driftGrip = 1.6,
	driftMinSpeed = 45,
	driftYawBoost = 1.45,

	-- steering: yaw rate = steer * min(speed / turnRadius, maxYaw), reduced at high speed
	turnRadius = 17,
	maxYaw = 2.5,
	highSpeedYaw = 0.45, -- share of maxYaw left at top speed
	steerIn = 5.5, -- how fast the wheel turns in (per second)
	steerOut = 9,
	yawResponse = 9,

	offroadSpeed = 70, -- top speed with all wheels off the road
	offroadGrip = 6,
	offroadDrag = 2.4, -- per second, above the off-road top speed

	nitroSpeed = 50, -- extra top speed while boosting
	nitroAccel = 70,
	nitroDrain = 0.33, -- share of the bar per second
	nitroFromDrift = 0.14, -- per second of drifting
	nitroFromSlipstream = 0.1, -- per second in someone's slipstream
	slipstreamRange = 40,
	slipstreamCone = 0.95, -- dot product
	driftBoostMax = 45, -- studs/s burst after a long drift
	driftBoostTime = 0.9,

	maxRise = 30, -- vertical speed cap (cars never launch)
	maxSpin = 3.2, -- roll/pitch rate cap (rad/s)

	flipSeconds = 1.6, -- upside down this long -> auto recover
	stuckSeconds = 4, -- trying to drive but not moving this long -> auto recover
}

-- ── liveries ──────────────────────────────────────────────────────────────
-- body = stored mesh variant (ServerStorage.Assets.Props.CarN), accent = stripes, dot = minimap/HUD colour
export type Livery = { name: string, body: string, accent: Color3?, number: string?, dot: Color3 }

RaceConfig.LIVERIES = {
	{
		name = "SVC '08",
		body = "Car5",
		accent = Color3.fromRGB(255, 255, 255),
		number = "08",
		dot = Color3.fromRGB(200, 16, 46),
	},
	{
		name = "Blauwe Bliksem",
		body = "Car1",
		accent = Color3.fromRGB(255, 200, 60),
		dot = Color3.fromRGB(40, 90, 220),
	},
	{ name = "Sneeuwwit", body = "Car4", accent = Color3.fromRGB(200, 16, 46), dot = Color3.fromRGB(240, 240, 240) },
	{ name = "Zwarte Panter", body = "Car2", accent = Color3.fromRGB(255, 140, 0), dot = Color3.fromRGB(30, 30, 30) },
	{ name = "Zilverpijl", body = "Car3", accent = Color3.fromRGB(20, 28, 56), dot = Color3.fromRGB(170, 175, 185) },
	{ name = "Kerstrood", body = "Car5", accent = Color3.fromRGB(40, 140, 60), dot = Color3.fromRGB(230, 60, 60) },
	{ name = "IJsblauw", body = "Car1", accent = Color3.fromRGB(255, 255, 255), dot = Color3.fromRGB(120, 200, 255) },
	{ name = "Goudvis", body = "Car4", accent = Color3.fromRGB(255, 170, 0), dot = Color3.fromRGB(255, 200, 60) },
} :: { Livery }

-- ── coins ─────────────────────────────────────────────────────────────────
RaceConfig.REWARDS = { 100, 70, 50, 30 } -- places 1-4 in a race with others
RaceConfig.FINISH_REWARD = 20 -- 5th place and lower
RaceConfig.PARTICIPATION = 10 -- did not finish
RaceConfig.SOLO_FINISH = 60 -- solo time trial in the Modes race
RaceConfig.RECORD_BONUS = 40 -- beat your own all-time best
RaceConfig.AFTER_FIRST = 30 -- seconds the others get once the winner is in

-- chassis centre above the road with the car at rest: mount + (travel - sag) + wheel radius
function RaceConfig.ride(): number
	local c = RaceConfig.Car
	return -c.wheelY + (c.suspension - c.restCompression) + c.wheelRadius
end

function RaceConfig.kmh(studsPerSecond: number): number
	return math.floor(math.abs(studsPerSecond) * RaceConfig.KMH + 0.5)
end

-- seconds -> "1:23.45"
function RaceConfig.time(t: number): string
	t = math.max(0, t)
	return string.format("%d:%05.2f", t // 60, t % 60)
end

-- Dutch ordinal: 1 -> "1e"
function RaceConfig.place(n: number): string
	return tostring(n) .. "e"
end

export type Point = { pos: Vector3, look: Vector3, width: number }
export type TrackInfo = { name: string, laps: number, isLoop: boolean, length: number, points: { Point } }

local cachedRaw: string? = nil
local cachedInfo: TrackInfo? = nil

-- decode the replicated track info (ReplicatedStorage.RaceTrackInfo), or nil when there is none (cached)
function RaceConfig.readInfo(folder: Instance?): TrackInfo?
	if not folder then
		return nil
	end
	local raw = folder:GetAttribute("Points")
	if type(raw) ~= "string" or raw == "" then
		return nil
	end
	if raw == cachedRaw then
		return cachedInfo
	end
	cachedRaw = raw
	cachedInfo = nil
	local ok, list = pcall(function()
		return game:GetService("HttpService"):JSONDecode(raw)
	end)
	if not ok or type(list) ~= "table" then
		return nil
	end
	local points: { Point } = {}
	for _, p in list do
		table.insert(points, {
			pos = Vector3.new(p[1], p[2], p[3]),
			look = Vector3.new(p[4], 0, p[5]),
			width = p[6],
		})
	end
	cachedInfo = {
		name = folder:GetAttribute("Name") :: string? or "Circuit",
		laps = folder:GetAttribute("Laps") :: number? or 1,
		isLoop = folder:GetAttribute("IsLoop") == true,
		length = folder:GetAttribute("Length") :: number? or 0,
		points = points,
	}
	return cachedInfo
end

return RaceConfig
