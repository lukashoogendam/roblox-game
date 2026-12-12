--!strict
-- Pure rules of "Wedstrijd op veld 1" (no instances, no side effects), so they can be tested on their own:
-- team balance, bot fill, field size, out-of-bounds restarts, goals, coins and the results text.
--
-- Field frame: X runs along the field (goal line to goal line), Z across it, origin on the centre spot.
-- Team 1 = SVC defends the goal at -X and attacks +X; team 2 = Kerst-FC the other way round.

local Logic = {}

Logic.TEAM_NAMES = { "SVC", "Kerst-FC" }
Logic.MAX_PER_TEAM = 4
Logic.GOAL_COINS = 15
Logic.WIN_BONUS = 30
Logic.DRAW_BONUS = 15
Logic.PLAY_REWARD = 10

-- split humans over two teams as evenly as possible (order of `list` decides, so shuffle it first)
function Logic.balance<T>(list: { T }): ({ T }, { T })
	local a, b = {}, {}
	for i, x in list do
		if i % 2 == 1 then
			table.insert(a, x)
		else
			table.insert(b, x)
		end
	end
	return a, b
end

-- which team a newcomer should join (the smaller one, SVC on a tie)
function Logic.smallerTeam(sizeA: number, sizeB: number): number
	return if sizeB < sizeA then 2 else 1
end

-- field players per team (humans + bots), not counting the bot keepers:
-- a solo player gets a bot buddy against two bots; otherwise the bigger team sets the size
function Logic.teamSize(humansA: number, humansB: number): number
	local total = humansA + humansB
	if total <= 1 then
		return 2
	end
	return math.clamp(math.max(humansA, humansB), 1, Logic.MAX_PER_TEAM)
end

-- half length / half width of the playing area in studs (3 studs = 1 m)
function Logic.fieldSize(perTeam: number): (number, number)
	if perTeam <= 2 then
		return 54, 33 -- 36 x 22 m
	end
	return 69, 42 -- 46 x 28 m
end

-- the team whose goal is at this end of the field (sign of X)
function Logic.defenderOf(sideSign: number): number
	return if sideSign < 0 then 1 else 2
end

function Logic.other(team: number): number
	return if team == 1 then 2 else 1
end

export type Restart = {
	kind: string, -- "ingooi" | "hoekschop" | "doeltrap"
	team: number, -- the team that takes it
	x: number,
	z: number,
}

-- Where the ball goes back in after it left the field at (x, z), last touched by `lastTeam` (nil = nobody).
-- halfL/halfW: the lines; inset: how far inside the lines the ball is put down.
function Logic.restart(x: number, z: number, halfL: number, halfW: number, lastTeam: number?, inset: number): Restart?
	local overEnd = math.abs(x) > halfL
	local overSide = math.abs(z) > halfW
	if not overEnd and not overSide then
		return nil
	end
	local last = lastTeam or 1
	if overEnd and not (overSide and math.abs(z) - halfW > math.abs(x) - halfL) then
		local sideSign = if x < 0 then -1 else 1
		local defender = Logic.defenderOf(sideSign)
		if last == defender then
			-- the defenders put it out over their own line: corner for the attackers
			local zs = if z < 0 then -1 else 1
			return {
				kind = "hoekschop",
				team = Logic.other(defender),
				x = sideSign * (halfL - inset),
				z = zs * (halfW - inset),
			}
		end
		return { kind = "doeltrap", team = defender, x = sideSign * (halfL - inset * 3), z = 0 }
	end
	local zs = if z < 0 then -1 else 1
	return {
		kind = "ingooi",
		team = Logic.other(last),
		x = math.clamp(x, -halfL + inset, halfL - inset),
		z = zs * (halfW - inset),
	}
end

function Logic.restartText(r: Restart): string
	local team = Logic.TEAM_NAMES[r.team]
	if r.kind == "hoekschop" then
		return "Hoekschop voor " .. team .. "! 🚩"
	elseif r.kind == "doeltrap" then
		return "Uit! Doeltrap voor " .. team .. "."
	end
	return "Uit! Ingooi voor " .. team .. "."
end

-- the team that scores when the ball ends up in the goal at this end
function Logic.scorerTeam(goalSideSign: number): number
	return Logic.other(Logic.defenderOf(goalSideSign))
end

-- 1 / 2 for a winner, 0 for a draw
function Logic.winner(score: { number }): number
	if score[1] > score[2] then
		return 1
	elseif score[2] > score[1] then
		return 2
	end
	return 0
end

-- coins for one human at the end of the match (goal coins are paid when scored, so not included here)
function Logic.endCoins(team: number, winner: number): number
	if winner == 0 then
		return Logic.PLAY_REWARD + Logic.DRAW_BONUS
	elseif winner == team then
		return Logic.PLAY_REWARD + Logic.WIN_BONUS
	end
	return Logic.PLAY_REWARD
end

export type Line = { name: string, team: number, goals: number, coins: number, left: boolean, bot: boolean? }

function Logic.results(score: { number }, winner: number, golden: boolean, lines: { Line }): string
	local out = {}
	local s = string.format("SVC %d - %d Kerst-FC", score[1], score[2])
	if winner == 0 then
		table.insert(out, "🤝 Gelijkspel!  " .. s)
		table.insert(out, "Iedereen heeft super gespeeld!")
	else
		local name = Logic.TEAM_NAMES[winner]
		local how = if golden then " met een gouden goal" else ""
		table.insert(out, string.format("🏆 %s wint%s!  %s", name, how, s))
	end
	local sorted = table.clone(lines)
	table.sort(sorted, function(a, b)
		if a.goals ~= b.goals then
			return a.goals > b.goals
		end
		return a.name < b.name
	end)
	for _, l in sorted do
		local badge = if l.team == 1 then "🔴" else "🎄"
		local goals = if l.goals == 1 then "1 goal" else string.format("%d goals", l.goals)
		local tag = if l.bot then "" elseif l.left then "  (gestopt)" else string.format("  (+%d)", l.coins)
		table.insert(out, string.format("%s %s: %s%s", badge, l.name, goals, tag))
	end
	return table.concat(out, "\n")
end

-- a gentle aim assist for young players: a kick roughly towards the goal is bent towards the goal mouth
-- dir: flat unit direction (x, z); from: kicker position; goal: centre of the goal line; halfWidth: goal half width
function Logic.assist(
	dirX: number,
	dirZ: number,
	fromX: number,
	fromZ: number,
	goalX: number,
	goalZ: number,
	halfWidth: number,
	maxAngle: number
): (number, number)
	local tx, tz = goalX - fromX, goalZ - fromZ
	local dist = math.sqrt(tx * tx + tz * tz)
	if dist < 1 or dist > 160 then
		return dirX, dirZ
	end
	tx, tz = tx / dist, tz / dist
	local cos = math.clamp(dirX * tx + dirZ * tz, -1, 1)
	if math.acos(cos) > maxAngle then
		return dirX, dirZ
	end
	-- where the kick would cross the goal line; pull it inside the posts
	local alongX = goalX - fromX
	if math.abs(dirX) < 1e-3 or alongX * dirX <= 0 then
		return dirX, dirZ
	end
	local t = alongX / dirX
	local crossZ = fromZ + dirZ * t
	local aimZ = math.clamp(crossZ, goalZ - halfWidth * 0.75, goalZ + halfWidth * 0.75)
	local ax, az = goalX - fromX, aimZ - fromZ
	local m = math.sqrt(ax * ax + az * az)
	return ax / m, az / m
end

return Logic
