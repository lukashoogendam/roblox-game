--!strict
-- Game mode "SVC Obby Race": everybody starts together at stage 1 of the SVC Obby in the sky; the first one on
-- the golden trophy wins. The others get AFTER_FIRST seconds to finish too. Falling or a red card only sends you
-- back to your own race checkpoint (handled by Server.Obby, which also keeps race progress apart from your saved
-- free-play progress). Coins by placement; racers who do not make it get a little for every stage they reached.

local Obby = require(script.Parent.Parent.Obby)

local REWARDS = { 120, 80, 50 } -- 1st, 2nd, 3rd
local FINISH_REWARD = 30 -- everyone else who finishes
local PER_STAGE = 2 -- non-finishers: per checkpoint past the start
local AFTER_FIRST = 75 -- seconds the others get once the winner is in
local TIME_LIMIT = 460 -- seconds of racing (after the countdown); ends with results before the maxDuration
local MEDALS = { "🥇", "🥈", "🥉" }

type Racer = { player: Player, name: string, cp: number, reachedAt: number, finishedAt: number? }

local function fmt(t: number): string
	return string.format("%d:%04.1f", t // 60, t % 60)
end

local Mode = {}
Mode.id = "obbyrace"
Mode.name = "SVC Obby Race"
Mode.description = "Race door de lucht! Wie staat als eerste bij de gouden beker?"
Mode.icon = "🏆"
Mode.minPlayers = 1
Mode.maxPlayers = 12
Mode.maxDuration = 480
Mode.order = 30

function Mode.start(ctx: any)
	if not Obby.ready() then
		ctx.endMode("De SVC Obby is niet gevonden, sorry!")
		return
	end
	local stages = Obby.stages()
	local finishIndex = stages + 1
	local racers: { [Player]: Racer } = {}
	local finished: { Racer } = {}
	local t0 = os.clock()
	local firstAt: number? = nil

	for _, p in ctx.participants do
		racers[p] = { player = p, name = p.DisplayName, cp = 1, reachedAt = 0 }
	end
	ctx.janitor:add(function()
		Obby.raceEnd()
	end)

	Obby.raceBegin(ctx.participants, function(p: Player, index: number)
		local r = racers[p]
		if not r or r.finishedAt or not ctx.active() then
			return
		end
		local now = os.clock()
		r.cp = index
		r.reachedAt = now
		if index < finishIndex then
			return
		end
		r.finishedAt = now
		table.insert(finished, r)
		local place = #finished
		ctx.award(p, REWARDS[place] or FINISH_REWARD)
		ctx.tell(p, string.format("🏆 FINISH! Plek %d in %s", place, fmt(now - t0)))
		if place == 1 then
			firstAt = now
			ctx.announce(string.format("%s wint de SVC Obby Race in %s! 🏆", p.DisplayName, fmt(now - t0)))
		end
	end)

	-- countdown on the start pad (everyone is held still by Server.Obby)
	ctx.announce("Iedereen naar de SVC Obby! Op je plaatsen...")
	task.wait(2)
	for n = 3, 1, -1 do
		if not ctx.active() then
			return
		end
		for _, p in ctx.participants do
			ctx.tell(p, tostring(n) .. "...")
		end
		ctx.setStatus("Start over " .. n .. "...")
		task.wait(1)
	end
	if not ctx.active() then
		return
	end
	Obby.raceRelease()
	t0 = os.clock()
	for _, p in ctx.participants do
		ctx.tell(p, "GO! Spring, klim en race naar de gouden beker! 🏆")
	end

	local function standings(): { Racer }
		local list = {}
		for _, p in ctx.participants do
			local r = racers[p]
			if r and not r.finishedAt then
				table.insert(list, r)
			end
		end
		table.sort(list, function(a, b)
			if a.cp ~= b.cp then
				return a.cp > b.cp
			end
			return a.reachedAt < b.reachedAt
		end)
		return list
	end

	local function results(): string
		local lines = {}
		for i, r in finished do
			table.insert(
				lines,
				string.format(
					"%s %s  %s  (+%d)",
					MEDALS[i] or (tostring(i) .. "."),
					r.name,
					fmt((r.finishedAt :: number) - t0),
					REWARDS[i] or FINISH_REWARD
				)
			)
		end
		for _, r in standings() do
			local coins = (r.cp - 1) * PER_STAGE
			if coins > 0 and r.player.Parent then
				ctx.award(r.player, coins)
			end
			table.insert(lines, string.format("%s  stage %d van %d  (+%d)", r.name, r.cp, stages, coins))
		end
		if #lines == 0 then
			return "Niemand heeft het gehaald. Volgende keer beter!"
		end
		return table.concat(lines, "\n")
	end

	while ctx.active() do
		task.wait(0.5)
		local now = os.clock()
		local running = standings()
		local leader = finished[1] or running[1]
		if finished[1] then
			ctx.setStatus(
				string.format(
					"🏆 Winnaar: %s  •  nog %d s voor de rest",
					finished[1].name,
					math.max(0, math.ceil(AFTER_FIRST - (now - (firstAt or now))))
				)
			)
		elseif leader then
			ctx.setStatus(
				string.format("Koploper: %s  •  stage %d/%d  •  %s", leader.name, leader.cp, stages, fmt(now - t0))
			)
		end
		if #running == 0 or (firstAt and now - firstAt > AFTER_FIRST) or now - t0 > TIME_LIMIT then
			ctx.endMode(results())
			return
		end
	end
end

function Mode.onPlayerLeft(_ctx: any, p: Player)
	Obby.raceDrop(p)
end

return Mode
