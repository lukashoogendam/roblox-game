--!strict
-- Pure rules of "Wedstrijd op veld 1" (no instances, no side effects), so they can be tested on their own:
-- team balance, field size, out-of-bounds restarts, goals, coins and the results text.
--
-- Field frame: X runs along the field (goal line to goal line), Z across it, origin on the centre spot.
-- Team 1 = SVC defends the goal at -X and attacks +X; team 2 = Kerst-FC the other way round.

local Logic = {}

Logic.TEAM_NAMES = { "SVC", "Kerst-FC" }
Logic.MAX_PER_TEAM = 5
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

-- field players per team (all real players; each team also has a bot keeper): the bigger team sets the size
function Logic.teamSize(humansA: number, humansB: number): number
	return math.clamp(math.max(humansA, humansB), 1, Logic.MAX_PER_TEAM)
end

-- half length / half width of the playing area in studs (3 studs = 1 m): small for 1 v 1, bigger with more players
function Logic.fieldSize(perTeam: number): (number, number)
	if perTeam <= 1 then
		return 45, 27 -- 30 x 18 m
	elseif perTeam == 2 then
		return 54, 33 -- 36 x 22 m
	elseif perTeam == 3 then
		return 63, 38 -- 42 x 25 m
	end
	return 69, 42 -- 46 x 28 m
end

-- Teams for the players signed up, honouring choices already made (`picked`: player -> 1 / 2, e.g. the host's
-- swaps). New players go to the smaller team. When one team ended up empty, one player moves over.
function Logic.assign<T>(list: { T }, picked: { [T]: number }): { [T]: number }
	local out: { [T]: number } = {}
	local count = { 0, 0 }
	for _, x in list do
		local t = picked[x]
		if t == 1 or t == 2 then
			out[x] = t
			count[t] += 1
		end
	end
	for _, x in list do
		if not out[x] then
			local t = Logic.smallerTeam(count[1], count[2])
			out[x] = t
			count[t] += 1
		end
	end
	if #list >= 2 then
		for t = 1, 2 do
			if count[t] == 0 then
				-- move the last listed player of the other team
				for i = #list, 1, -1 do
					local x = list[i]
					if out[x] ~= t then
						out[x] = t
						count[t] += 1
						count[Logic.other(t)] -= 1
						break
					end
				end
			end
		end
	end
	return out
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

return Logic
