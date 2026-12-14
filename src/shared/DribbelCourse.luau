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
	table.insert(Course.CONES, { x = 14 + (i - 1) * 10, z = 0, side = if i % 2 == 1 then 1 else -1 })
end

-- gates to dribble through (half = half the opening between the posts' centres; wide enough for kids)
Course.GATES = {
	{ x = 77, z = -4, half = 4 },
	{ x = 90, z = 4, half = 4 },
	{ x = 103, z = -3, half = 4 },
} :: { Gate }

-- zig-zag lane between boards (centre line). Gentle turns (65-83 degrees) and a corridor ZIG_HALF*2 wide; the
-- boards are mitred at the corners (Course.zigBoards), so the corridor keeps its width all the way through.
Course.ZIG = {
	Vector2.new(114, 0),
	Vector2.new(123, -4),
	Vector2.new(132, 4),
	Vector2.new(141, -4),
	Vector2.new(150, 0),
}
Course.ZIG_HALF = 4 -- half the width between the boards' inner faces
Course.ZIG_BOARD_T = 0.4 -- board thickness
Course.ZIG_BOARD_H = 1.8 -- board height (above the ball's centre, so it cannot hop over)

-- plank over the ice (half = half its width: 6.4 studs wide, the ball is 2.2)
Course.PLANK = { rampIn = 156, from = 161, to = 181, rampOut = 186, half = 3.2, top = 1.6 }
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

-- the zig-zag boards' centre lines for side s (-1 / +1): a polyline of points, one per ZIG point, where the
-- boards of neighbouring segments meet (mitred joins: no board sticks into the next segment, no gaps)
function Course.zigBoards(s: number): { Vector2 }
	local Z = Course.ZIG
	local off = (Course.ZIG_HALF + Course.ZIG_BOARD_T / 2) * s
	local out = {}
	for i, p in Z do
		local n: Vector2
		if i == 1 or i == #Z then
			local d = if i == 1 then (Z[2] - Z[1]).Unit else (Z[#Z] - Z[#Z - 1]).Unit
			n = Vector2.new(-d.Y, d.X)
		else
			local d1 = (p - Z[i - 1]).Unit
			local d2 = (Z[i + 1] - p).Unit
			local n1 = Vector2.new(-d1.Y, d1.X)
			local n2 = Vector2.new(-d2.Y, d2.X)
			local m = (n1 + n2).Unit
			n = m / m:Dot(n1)
		end
		table.insert(out, p + n * off)
	end
	return out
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
