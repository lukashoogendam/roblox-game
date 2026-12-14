--!strict
-- One race on the track: puts every racer in a car on the grid, counts down (cars held still), times laps and
-- checks checkpoints, ranks live positions, and ends when everybody finished, the others ran out of time after the
-- winner, or the time limit hit. Used by the Modes race (Modes/Race.luau) and the free practice pad (Race/init).
-- On a loop the grid stands behind CP001 (the start/finish line): crossing it at the start opens lap 1, every
-- later crossing ends a lap (see Track.sequence).
--
--   local s = Session.new(track, { players = {...}, kind = "race", ... })
--   local ranking = s:run()   -- yields until the race is over
--   s:destroy()               -- cars gone, players back where they were (safe to call more than once)
--
-- Checkpoints are crossed when the car's path goes through the checkpoint plane (forward) within the road width
-- plus a margin. Only the next checkpoint counts; skipping one is forgiven only if you passed close by it.

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local RaceConfig = require(ReplicatedStorage.Shared.RaceConfig)
local Car = require(script.Parent.Car)
local TrackMod = require(script.Parent.Track)

local Session = {}
Session.__index = Session

local CROSS_MARGIN = RaceConfig.Gates.crossMargin -- studs beyond the checkpoint's half width that still count
local SKIP_FORGIVE = RaceConfig.Gates.skipForgive -- passed this close to a missed checkpoint: it counts anyway
local TELEPORT = 120 -- studs in one step: a reset, not driving
local PREP = 4 -- seconds on the grid before the lights start (livery picking, streaming in)

export type Racer = {
	player: Player,
	name: string,
	slot: number,
	car: Car.Car?,
	home: CFrame?,
	k: number, -- index into seq of the next checkpoint to cross
	lap: number,
	lapStart: number,
	bestLap: number?,
	finish: number?, -- seconds from GO
	place: number?,
	lastPos: Vector3?,
	nearest: number,
	missedAt: number,
	seatCheck: number,
	gone: boolean,
}

export type Ranked = {
	player: Player,
	name: string,
	place: number,
	finish: number?,
	bestLap: number?,
	progress: number,
}

export type Options = {
	players: { Player },
	kind: string, -- "race" | "practice"
	slots: { [Player]: number }?, -- grid slot per player (default: in order)
	laps: number?,
	timeLimit: number?, -- seconds of racing after GO
	afterFirst: number?, -- seconds the others get after the winner (default RaceConfig.AFTER_FIRST; 0 = none)
	onFinish: ((r: Racer, place: number, seconds: number) -> ())?,
	onStatus: ((text: string) -> ())?,
}

export type Session = typeof(setmetatable(
	{} :: {
		track: TrackMod.Track,
		opts: Options,
		seq: TrackMod.Sequence,
		racers: { Racer },
		byPlayer: { [Player]: Racer },
		goAt: number,
		started: boolean,
		alive: boolean,
		finishedCount: number,
		firstAt: number?,
		event: RemoteEvent,
	},
	Session
))

local function now(): number
	return workspace:GetServerTimeNow()
end

local function clearAttrs(p: Player)
	for _, a in RaceConfig.ATTRS do
		p:SetAttribute(a, nil)
	end
end

-- the road under a grid slot (ignores cars and characters), so the car rests on its wheels
local function groundAt(cf: CFrame): CFrame
	local params = RaycastParams.new()
	local ignore: { Instance } = {}
	local cars = workspace:FindFirstChild(RaceConfig.CARS)
	if cars then
		table.insert(ignore, cars)
	end
	for _, p in Players:GetPlayers() do
		if p.Character then
			table.insert(ignore, p.Character)
		end
	end
	params.FilterDescendantsInstances = ignore
	local res = workspace:Raycast(cf.Position + Vector3.new(0, 12, 0), Vector3.new(0, -40, 0), params)
	local y = if res then res.Position.Y else cf.Position.Y
	local look = Vector3.new(cf.LookVector.X, 0, cf.LookVector.Z)
	if look.Magnitude < 0.1 then
		look = Vector3.new(0, 0, -1)
	end
	return CFrame.lookAlong(Vector3.new(cf.Position.X, y, cf.Position.Z), look.Unit)
end

function Session.new(track: TrackMod.Track, opts: Options, event: RemoteEvent): Session
	local self = setmetatable({
		track = track,
		opts = opts,
		seq = TrackMod.sequence(track, track.grid[1], opts.laps),
		racers = {},
		byPlayer = {},
		goAt = math.huge,
		started = false,
		alive = true,
		finishedCount = 0,
		firstAt = nil,
		event = event,
	}, Session)
	for i, p in opts.players do
		local slot = (opts.slots and opts.slots[p]) or i
		local r: Racer = {
			player = p,
			name = p.DisplayName,
			slot = math.clamp(slot, 1, #track.grid),
			car = nil,
			home = nil,
			k = 1,
			lap = 1,
			lapStart = 0,
			bestLap = nil,
			finish = nil,
			place = nil,
			lastPos = nil,
			nearest = math.huge,
			missedAt = 0,
			seatCheck = 0,
			gone = false,
		}
		table.insert(self.racers, r)
		self.byPlayer[p] = r
	end
	return self
end

function Session.fire(self: Session, r: Racer, kind: string, data: any)
	if r.player.Parent == Players then
		self.event:FireClient(r.player, kind, data)
	end
end

function Session.setLivery(self: Session, p: Player, index: number)
	local r = self.byPlayer[p]
	if not r or not r.car or self.started then
		return
	end
	index = math.clamp(math.floor(index), 1, #RaceConfig.LIVERIES)
	p:SetAttribute("RaceLivery", index)
	Car.dress(r.car, index)
end

-- put one racer on the grid: car, seat, attributes
function Session.place(self: Session, r: Racer)
	local p = r.player
	local slotCF = groundAt(self.track.grid[r.slot])
	local char = p.Character
	local hrp = char and char:FindFirstChild("HumanoidRootPart")
	if hrp and hrp:IsA("BasePart") then
		r.home = hrp.CFrame
	end
	pcall(function()
		p:RequestStreamAroundAsync(slotCF.Position, 8)
	end)
	if not self.alive or r.gone then
		return
	end
	local livery = p:GetAttribute("RaceLivery")
	if type(livery) ~= "number" then
		livery = if r.slot == 1 then 1 else ((r.slot - 1) % #RaceConfig.LIVERIES) + 1
	end
	local car = Car.build(p, slotCF * CFrame.new(0, Car.RIDE + 0.1, 0), livery :: number)
	r.car = car
	p:SetAttribute("RaceLivery", livery)
	Car.seat(car)
	r.lastPos = car.root.Position
	p:SetAttribute("RaceKind", self.opts.kind)
	p:SetAttribute("RaceLaps", self.seq.laps)
	p:SetAttribute("RaceLap", 1)
	p:SetAttribute("RaceNext", self.seq.seq[1])
	p:SetAttribute("RaceLast", 0)
	p:SetAttribute("RaceCount", #self.racers)
	p:SetAttribute("RacePos", r.slot)
	p:SetAttribute("RaceBestLap", 0)
	p:SetAttribute("RaceFinish", 0)
	p:SetAttribute("RacePlace", 0)
	p:SetAttribute("RaceDeadline", 0)
end

function Session.remove(self: Session, p: Player)
	local r = self.byPlayer[p]
	if not r or r.gone then
		return
	end
	r.gone = true
	if r.car then
		Car.destroy(r.car)
		r.car = nil
	end
	if p.Parent == Players then
		clearAttrs(p)
		local home = r.home
		local char = p.Character
		if home and char then
			-- twice: the first move can be lost while the client still simulates the old car assembly
			local function goHome()
				if char.Parent and (char:GetPivot().Position - home.Position).Magnitude > 20 then
					char:PivotTo(home + Vector3.new(0, 3, 0))
				end
			end
			task.delay(0.2, goHome)
			task.delay(1, goHome)
		end
	end
end

function Session.destroy(self: Session)
	self.alive = false
	for _, r in self.racers do
		self:remove(r.player)
	end
end

local function racing(r: Racer): boolean
	return not r.gone and r.finish == nil and r.car ~= nil
end

-- crossing test of the segment a -> b against checkpoint index i (forward only)
function Session.crosses(self: Session, i: number, a: Vector3, b: Vector3): boolean
	local cf = self.track.cps[i]
	local size = self.track.sizes[i]
	local la, lb = cf:PointToObjectSpace(a), cf:PointToObjectSpace(b)
	if not (la.Z > 0 and lb.Z <= 0) then
		return false
	end
	local t = la.Z / (la.Z - lb.Z)
	local hit = la:Lerp(lb, t)
	return math.abs(hit.X) <= size.X / 2 + CROSS_MARGIN and math.abs(hit.Y) <= math.max(size.Y / 2, 6) + 20
end

function Session.finishRacer(self: Session, r: Racer, t: number)
	self.finishedCount += 1
	local place = self.finishedCount
	local seconds = t - self.goAt
	r.finish = seconds
	r.place = place
	local p = r.player
	p:SetAttribute("RaceFinish", seconds)
	p:SetAttribute("RacePlace", place)
	if place == 1 then
		self.firstAt = t
		local after = self.opts.afterFirst or RaceConfig.AFTER_FIRST
		if after > 0 and #self.racers > 1 then
			for _, o in self.racers do
				if not o.gone then
					o.player:SetAttribute("RaceDeadline", t + after)
				end
			end
		end
	end
	if self.opts.onFinish then
		local ok, err = pcall(self.opts.onFinish :: any, r, place, seconds)
		if not ok then
			warn("Race onFinish failed:", err)
		end
	end
end

-- r passed the checkpoint it needed (seq index r.k) at time t
function Session.pass(self: Session, r: Racer, t: number)
	local k = r.k
	local seq = self.seq
	local p = r.player
	p:SetAttribute("RaceLast", seq.seq[k])
	r.k = k + 1
	r.nearest = math.huge
	if seq.lapEnd[k] then
		local lapTime = t - r.lapStart
		local best = r.bestLap
		local isBest = best == nil or lapTime < best
		if isBest then
			r.bestLap = lapTime
			p:SetAttribute("RaceBestLap", lapTime)
		end
		if k >= #seq.seq then
			p:SetAttribute("RaceNext", 0)
			self:finishRacer(r, t)
			return
		end
		r.lap += 1
		r.lapStart = t
		p:SetAttribute("RaceLap", r.lap)
		p:SetAttribute("RaceLapStart", t)
		self:fire(r, "lap", { lap = r.lap, laps = seq.laps, time = lapTime, best = isBest })
	end
	p:SetAttribute("RaceNext", seq.seq[r.k] or 0)
end

function Session.check(self: Session, r: Racer, t: number)
	local car = r.car
	if not car then
		return
	end
	local pos = car.root.Position
	local prev = r.lastPos or pos
	r.lastPos = pos
	if (pos - prev).Magnitude > TELEPORT then
		return -- reset / teleport: no crossings
	end
	local seq = self.seq.seq
	local need = seq[r.k]
	if not need then
		return
	end
	local cp = self.track.cps[need]
	local flat = Vector3.new(pos.X - cp.Position.X, 0, pos.Z - cp.Position.Z).Magnitude
	r.nearest = math.min(r.nearest, flat)
	if self:crosses(need, prev, pos) then
		self:pass(r, t)
		return
	end
	local after = seq[r.k + 1]
	if after and self:crosses(after, prev, pos) then
		if r.nearest <= self.track.sizes[need].X / 2 + SKIP_FORGIVE then
			self:pass(r, t)
			if racing(r) then
				self:pass(r, t)
			end
		elseif t - r.missedAt > 3 then
			r.missedAt = t
			self:fire(r, "missed", { cp = need })
		end
	end
end

-- how far along the race: checkpoints done plus the share of the way to the next one
function Session.progress(self: Session, r: Racer): number
	if r.place then
		return 1e6 - r.place
	end
	local car = r.car
	if not car or r.gone then
		return -1
	end
	local seq = self.seq.seq
	local need = seq[r.k]
	if not need then
		return r.k
	end
	local target = self.track.cps[need].Position
	local from = if r.k > 1 then self.track.cps[seq[r.k - 1]].Position else self.track.grid[1].Position
	local seg = math.max((target - from).Magnitude, 1)
	local d = (car.root.Position - target).Magnitude
	return (r.k - 1) + math.clamp(1 - d / seg, 0, 0.999)
end

function Session.ranking(self: Session): { Ranked }
	local list: { Ranked } = {}
	for _, r in self.racers do
		if not r.gone or r.place then
			table.insert(list, {
				player = r.player,
				name = r.name,
				place = 0,
				finish = r.finish,
				bestLap = r.bestLap,
				progress = self:progress(r),
			})
		end
	end
	table.sort(list, function(a, b)
		return a.progress > b.progress
	end)
	for i, e in list do
		e.place = i
	end
	return list
end

function Session.resetCar(self: Session, p: Player)
	local r = self.byPlayer[p]
	if not r or not r.car or not self.started or r.finish then
		return
	end
	local last = p:GetAttribute("RaceLast")
	local cf: CFrame
	if type(last) == "number" and last > 0 and self.track.cps[last] then
		cf = groundAt(self.track.cps[last] * CFrame.new(0, 0, -8))
	else
		cf = groundAt(self.track.grid[r.slot])
	end
	local car = r.car
	car.root.AssemblyLinearVelocity = Vector3.zero
	car.root.AssemblyAngularVelocity = Vector3.zero
	car.model:PivotTo(cf * CFrame.new(0, Car.RIDE + 0.5, 0))
	r.lastPos = car.root.Position
end

-- one racer, one step: checkpoints, keep them in the seat, rescue cars that fell off the world
function Session.tick(self: Session, r: Racer, t: number)
	self:check(r, t)
	local car = r.car
	if not car or os.clock() - r.seatCheck < 1 then
		return
	end
	r.seatCheck = os.clock()
	local hum = r.player.Character and r.player.Character:FindFirstChildOfClass("Humanoid")
	if not hum or hum.SeatPart ~= car.seat then
		if Car.seat(car) then
			task.delay(0.3, Car.handOver, car)
		end
	elseif not car.root.Anchored and car.root:GetNetworkOwner() ~= r.player then
		Car.handOver(car)
	end
	if car.root.Position.Y < self.track.lowest - 150 then
		self:resetCar(r.player)
	end
end

-- yields until the race is over; returns the final ranking
function Session.run(self: Session): { Ranked }
	-- 1. everybody onto the grid (in parallel: streaming requests yield)
	local pending = #self.racers
	for _, r in self.racers do
		task.spawn(function()
			local ok, err = pcall(self.place, self, r)
			if not ok then
				warn("Race: could not place " .. r.name .. ": " .. tostring(err))
			end
			pending -= 1
		end)
	end
	local waitUntil = os.clock() + 8
	while pending > 0 and os.clock() < waitUntil and self.alive do
		task.wait(0.1)
	end
	if not self.alive then
		return {}
	end
	-- 2. lights: PREP seconds to settle, then 3-2-1-GO (shown by the HUD from RaceGoAt)
	self.goAt = now() + PREP + 3
	for _, r in self.racers do
		if not r.gone then
			r.player:SetAttribute("RaceGoAt", self.goAt)
			r.player:SetAttribute("RaceLapStart", self.goAt)
		end
	end
	while now() < self.goAt and self.alive do
		for _, r in self.racers do
			if r.car and not r.gone then
				Car.seat(r.car)
			end
		end
		task.wait(0.25)
	end
	if not self.alive then
		return {}
	end
	-- 3. GO
	self.started = true
	for _, r in self.racers do
		r.lapStart = self.goAt
		local car = r.car
		if car and not r.gone then
			car.root.Anchored = false
			Car.handOver(car)
			r.lastPos = car.root.Position
		end
	end
	local limit = self.goAt + (self.opts.timeLimit or 600)
	local lastRank = 0
	while self.alive do
		RunService.Heartbeat:Wait()
		local t = now()
		local anyRacing = false
		for _, r in self.racers do
			if racing(r) then
				anyRacing = true
				local ok, err = pcall(self.tick, self, r, t)
				if not ok then
					warn("Race: " .. tostring(err))
				end
			end
		end
		if os.clock() - lastRank > 0.25 then
			lastRank = os.clock()
			local list = self:ranking()
			for _, e in list do
				e.player:SetAttribute("RacePos", e.place)
				e.player:SetAttribute("RaceCount", #list)
			end
			if self.opts.onStatus and list[1] then
				local lead = self.byPlayer[list[1].player]
				local lapText = if self.seq.laps > 1
					then string.format("  •  ronde %d/%d", math.min(lead.lap, self.seq.laps), self.seq.laps)
					else ""
				self.opts.onStatus(
					string.format("🏁 Koploper: %s%s  •  %s", list[1].name, lapText, RaceConfig.time(t - self.goAt))
				)
			end
		end
		local after = self.opts.afterFirst or RaceConfig.AFTER_FIRST
		if not anyRacing then
			break
		end
		if self.firstAt and after > 0 and t > self.firstAt + after then
			break
		end
		if t > limit then
			break
		end
	end
	return self:ranking()
end

return Session
