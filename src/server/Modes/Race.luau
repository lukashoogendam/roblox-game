--!strict
-- Game mode "Race door Wassenaar": every participant gets a race car on the start grid of the real-roads track
-- (Workspace.ClubMap.RaceTrack), 3-2-1-GO with traffic lights, then laps over the checkpoints. Live positions on
-- the HUD; after the first finisher the others get RaceConfig.AFTER_FIRST seconds. Coins by place (100/70/50/30,
-- then a little for finishing or taking part); alone it is a time trial. All-time best times go on the board.
-- The race engine (cars, checkpoints, ranking) is Server.Race.Session, shared with the free practice pad.

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local RaceConfig = require(ReplicatedStorage.Shared.RaceConfig)
local Race = require(script.Parent.Parent.Race)

local MEDALS = { "🥇", "🥈", "🥉" }

local Mode = {}
Mode.id = "race"
Mode.name = "Race door Wassenaar"
Mode.description = "Scheur in je raceauto over de echte wegen en de snelweg. Wie wint?"
Mode.icon = "🏎️"
Mode.minPlayers = 1
Mode.maxPlayers = 8
Mode.maxDuration = 480
Mode.order = 25

local session: any = nil

function Mode.start(ctx: any)
	local track = Race.track()
	if not track then
		ctx.endMode("Het racecircuit wordt nog aangelegd. Volgende keer racen we! 🚧")
		return
	end
	Race.stopPractice()
	local solo = #ctx.participants == 1
	local records: { [Player]: boolean } = {}
	local coins: { [Player]: number } = {}
	-- race time: about two and a half times a fast lap, within what the mode allows
	local fastLap = if track.length > 0 then track.length / 150 else 90
	local timeLimit = math.clamp(fastLap * track.laps * 2.2 + 30, 90, 420)

	local s = Race.newSession({
		players = table.clone(ctx.participants),
		kind = "race",
		timeLimit = timeLimit,
		onStatus = ctx.setStatus,
		onFinish = function(r: any, place: number, seconds: number)
			local p: Player = r.player
			local award = if solo
				then RaceConfig.SOLO_FINISH
				else (RaceConfig.REWARDS[place] or RaceConfig.FINISH_REWARD)
			coins[p] = award
			ctx.award(p, award)
			if place == 1 and not solo then
				ctx.announce(string.format("🏁 %s wint de race in %s!", r.name, RaceConfig.time(seconds)))
			end
			task.spawn(function()
				if Race.submitTime(p, seconds) then
					records[p] = true
					if ctx.active() then
						ctx.award(p, RaceConfig.RECORD_BONUS)
						coins[p] = (coins[p] or 0) + RaceConfig.RECORD_BONUS
						ctx.tell(p, "🏆 Nieuw persoonlijk record! +" .. RaceConfig.RECORD_BONUS .. " munten")
					end
				end
			end)
		end,
	})
	session = s
	ctx.janitor:add(function()
		Race.endSession(s)
		session = nil
	end)
	ctx.announce(
		string.format(
			"🏎️ Race door Wassenaar: %s, %d %s. Op je plaatsen!",
			track.name,
			s.seq.laps,
			if s.seq.laps == 1 then "ronde" else "rondes"
		)
	)
	ctx.setStatus("Op je plaatsen... 🚦")

	local ranking = s:run()
	if not ctx.active() then
		return
	end
	task.wait(1.5) -- let a record check finish
	local lines = {}
	for _, e in ranking do
		local p = e.player
		if e.finish then
			local medal = if solo then "⏱️" else (MEDALS[e.place] or (tostring(e.place) .. "."))
			table.insert(
				lines,
				string.format(
					"%s %s  %s  (+%d)%s",
					medal,
					e.name,
					RaceConfig.time(e.finish),
					coins[p] or 0,
					if records[p] then "  🏆 record!" else ""
				)
			)
		else
			if p.Parent then
				ctx.award(p, RaceConfig.PARTICIPATION)
			end
			table.insert(lines, string.format("%s  niet gefinisht  (+%d)", e.name, RaceConfig.PARTICIPATION))
		end
	end
	if #lines == 0 then
		ctx.endMode("Niemand heeft de finish gehaald. Volgende keer beter!")
		return
	end
	ctx.endMode(table.concat(lines, "\n"))
end

function Mode.onPlayerLeft(_ctx: any, p: Player)
	if session then
		session:remove(p)
	end
end

return Mode
