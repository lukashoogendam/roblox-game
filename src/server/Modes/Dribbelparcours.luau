--!strict
-- Game mode "Dribbelparcours": everybody races the dribble course on pitch 3 at the same time, each in a lane with
-- their own ball (two per lane from 5 players). Slalom, gates, zig-zag, the plank over the ice, hurdles to chip
-- over and a shot into the goal to stop the clock; a missed cone or gate costs 2 seconds. Fastest time wins.
-- The course rules and times live in src/server/Dribbel (also used for free practice on the start pads).

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Course = require(ReplicatedStorage.Shared.DribbelCourse)
local Dribbel = require(script.Parent.Parent.Dribbel)

local REWARDS = { 50, 30, 20 } -- 1st, 2nd, 3rd; everyone else who finishes gets FINISH_REWARD
local FINISH_REWARD = 10
local AFTER_FIRST = 75 -- seconds the others get once the winner is in
local MEDALS = { "🥇", "🥈", "🥉" }

local Mode = {}
Mode.id = "dribbel"
Mode.name = "Dribbelparcours"
Mode.description = "Dribbel zo snel je kan door het parcours op veld 3. Snelste tijd wint!"
Mode.icon = "🏅"
Mode.minPlayers = 1
Mode.maxPlayers = 8
Mode.maxDuration = 330
Mode.order = 90

function Mode.start(ctx: any)
	if not Dribbel.available() then
		ctx.endMode("Het Dribbelparcours is niet gevonden, sorry!")
		return
	end
	type Finish = { player: Player, time: number }
	local finished: { Finish } = {}
	local firstAt: number? = nil
	local t0 = os.clock()

	local function onFinish(run: any, time: number)
		if not ctx.active() then
			return
		end
		local p: Player = run.player
		table.insert(finished, { player = p, time = time })
		table.sort(finished, function(a, b)
			return a.time < b.time
		end)
		local place = #finished
		for i, f in finished do
			if f.player == p then
				place = i
			end
		end
		ctx.tell(p, string.format("FINISH! Plek %d in %s", place, Course.fmt(time)))
		if #finished == 1 then
			firstAt = os.clock()
			ctx.announce(p.DisplayName .. " is als eerste binnen in " .. Course.fmt(time) .. "!")
		end
	end

	ctx.janitor:add(function()
		Dribbel.raceEnd()
	end)
	Dribbel.raceBegin(ctx.participants, onFinish)
	ctx.announce("Dribbelparcours op veld 3! Op je plaatsen...")
	ctx.setStatus("Op je plaatsen...")
	task.wait(1.5) -- the "Baan N" splash first
	if not ctx.active() then
		return
	end
	for n = 3, 1, -1 do
		Dribbel.raceCount(n)
		ctx.setStatus("Start over " .. n .. "...")
		task.wait(1)
		if not ctx.active() then
			return
		end
	end
	Dribbel.raceGo()
	t0 = os.clock()
	for _, p in ctx.participants do
		ctx.tell(p, "GO! Slalom, poortjes, zigzag, plank, horden en dan scoren!")
	end

	local function results(): string
		local lines = {}
		for i, f in finished do
			local coins = REWARDS[i] or FINISH_REWARD
			table.insert(
				lines,
				string.format(
					"%s %s  %s  (+%d)",
					MEDALS[i] or (tostring(i) .. "."),
					f.player.DisplayName,
					Course.fmt(f.time),
					coins
				)
			)
		end
		for _, p in ctx.participants do
			local done = false
			for _, f in finished do
				if f.player == p then
					done = true
				end
			end
			if not done then
				local r = Dribbel.runOf(p)
				local cp = if r then Course.CHECKPOINTS[r.cp].name else "-"
				table.insert(lines, string.format("%s  niet gefinisht (tot: %s)", p.DisplayName, cp))
			end
		end
		if #lines == 0 then
			return "Niemand is gefinisht. Volgende keer beter!"
		end
		return table.concat(lines, "\n")
	end

	while ctx.active() do
		task.wait(0.2)
		local now = os.clock()
		local running = 0
		for _, p in ctx.participants do
			local r = Dribbel.runOf(p)
			if r and r.race and not r.finished then
				running += 1
			end
		end
		local leader = finished[1]
		if leader then
			ctx.setStatus(string.format("Snelste: %s  %s", leader.player.DisplayName, Course.fmt(leader.time)))
		else
			ctx.setStatus("Dribbelen maar! Tijd: " .. Course.fmt(now - t0))
		end
		if running == 0 or (firstAt and now - firstAt > AFTER_FIRST) then
			break
		end
	end
	if not ctx.active() then
		return
	end
	for i, f in finished do
		if f.player.Parent then
			ctx.award(f.player, REWARDS[i] or FINISH_REWARD)
		end
	end
	ctx.endMode(results())
end

function Mode.stop(_ctx: any)
	-- the runs (balls, anchors) are cleaned up by the janitor (Dribbel.raceEnd)
end

function Mode.onPlayerLeft(_ctx: any, p: Player)
	if p.Parent then
		Dribbel.cancel(p, "Je doet niet meer mee.")
	end
end

return Mode
