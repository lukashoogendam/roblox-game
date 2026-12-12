--!strict
-- Layout of the Dribbelparcours on pitch 3, shared by the edit-time builder (src/build/Dribbelparcours.luau), the
-- server runs (src/server/Dribbel) and the client HUD (src/client/Dribbel.luau).
--
-- Lane frame: X runs along the course from the start pad (x = 0) to the finish goal, Z across the lane (0 = the
-- middle), Y up from the turf; studs. LANES identical lanes side by side; lane i is at Z = laneZ(i) in the course
-- frame. The course frame is stored on the built model as the CFrame attribute "Frame" (Model
-- ClubMap.Dribbelparcours).
--
-- Order of play: start -> cone slalom -> gates -> zig-zag -> plank over the ice -> hurdles (chip the ball over)
-- -> shoot it into the goal from behind the line. Checkpoints between the sections (splits, and where a lost ball
-- goes back to).

local Course = {}

Course.MODEL = "Dribbelparcours"
Course.LANES = 4
Course.LANE_SPACING = 26
Course.LANE_HALF = 10 -- half the width of a lane's playing strip
Course.START_X = -128 -- course frame: x of the start pads from the pitch centre
Course.PENALTY = 2 -- seconds for a missed cone or gate

function Course.laneZ(i: number): number
	return (i - (Course.LANES + 1) / 2) * Course.LANE_SPACING
end

export type Cone = { x: number, z: number, side: number } -- pass the cone on this side (+1 = +Z, -1 = -Z)
export type Gate = { x: number, z: number, half: number }
export type Checkpoint = { x: number, name: string }

-- cone slalom
Course.CONES = {} :: { Cone }
for i = 1, 6 do
	table.insert(Course.CONES, { x = 16 + (i - 1) * 9, z = 0, side = if i % 2 == 1 then 1 else -1 })
end

-- gates to dribble through
Course.GATES = {
	{ x = 78, z = -4, half = 3.5 },
	{ x = 90, z = 4, half = 3.5 },
	{ x = 102, z = -3, half = 3.5 },
} :: { Gate }

-- zig-zag lane between low boards (centre line)
Course.ZIG = {
	Vector2.new(114, 0),
	Vector2.new(122, -5.5),
	Vector2.new(130, 5.5),
	Vector2.new(138, -5.5),
	Vector2.new(146, 0),
}
Course.ZIG_HALF = 3.6 -- half the width between the boards

-- plank over the ice
Course.PLANK = { rampIn = 156, from = 161, to = 181, rampOut = 186, half = 2.6, top = 1.6 }
Course.ICE_HALF = 8

-- hurdles the ball has to be chipped over
Course.HURDLES = { 200, 212, 224 }
Course.HURDLE_H = 1.3

-- the finish: shoot from behind the line into the goal
Course.SHOOT_LINE = 238
Course.GOAL_X = 256 -- goal line
Course.GOAL_HALF = 4.5 -- half the width of the mouth (inside the posts)
Course.GOAL_H = 4.5
Course.GOAL_D = 4

Course.CHECKPOINTS = {
	{ x = 6, name = "Start" },
	{ x = 68, name = "Slalom" },
	{ x = 110, name = "Poortjes" },
	{ x = 152, name = "Zigzag" },
	{ x = 192, name = "Plank" },
	{ x = 232, name = "Horden" },
} :: { Checkpoint }

-- the leaderboard beside the start (course frame, studs)
Course.BOARD = Vector3.new(4, 0, -(Course.LANE_SPACING * (Course.LANES / 2) + 6))

-- distance from a point (x, z) to the zig-zag centre line
function Course.zigDistance(x: number, z: number): number
	local best = math.huge
	local p = Vector2.new(x, z)
	for i = 1, #Course.ZIG - 1 do
		local a, b = Course.ZIG[i], Course.ZIG[i + 1]
		local ab = b - a
		local t = math.clamp((p - a):Dot(ab) / ab:Dot(ab), 0, 1)
		local d = (p - (a + ab * t)).Magnitude
		if d < best then
			best = d
		end
	end
	return best
end

-- the frame of lane i (X along the course, origin on the start pad)
function Course.laneFrame(courseFrame: CFrame, i: number): CFrame
	return courseFrame * CFrame.new(0, 0, Course.laneZ(i))
end

-- "0:42.37"
function Course.fmt(t: number): string
	local s = math.max(0, t)
	return string.format("%d:%05.2f", s // 60, s % 60)
end

return Course
