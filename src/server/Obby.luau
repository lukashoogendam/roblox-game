--!strict
-- SVC Obby, server side: the course itself is built at edit time (Build.Obby -> Workspace.SVCObby).
--
-- Free play: step on the glowing launch pad in front of the clubhouse and you are sent up to the checkpoint you
-- reached last (saved per player by ObbyProgress). A 10 Hz loop checks every player on the course against the
-- checkpoint pads (by position, no Touched), and against the fall plane FALL_DEPTH below their checkpoint. The
-- first time you reach a checkpoint you earn SVC-munten; the golden trophy pays a finish bonus (smaller on
-- repeats). "Terug naar de club" (HUD) or the blue pad on the trophy platform takes you back down.
-- Red cards are detected by each client (they slide/blink on the client clock) and reported with "hit"; that
-- only ever sends you back to your own checkpoint, so it needs no further checks.
--
-- Moving obstacles: dug-outs and sleighs are PrismaticConstraint servos this module drives back and forth;
-- candy canes and the centre circle are HingeConstraint motors. The server keeps network ownership of all of
-- them so they move the same for everybody and carry players. Footballs roll down the two ramps (LinearVelocity
-- along the slope, so they never get faster than a kid can dodge) and only while someone is close by.
--
-- Race API (Modes.ObbyRace):
--   Obby.ready() -> boolean            the course exists
--   Obby.stages() -> number            obstacle stages (the finish is checkpoint stages + 1)
--   Obby.raceBegin(players, onReach)   everyone to stage 1, held still until raceRelease; onReach(player, index)
--   Obby.raceRelease()                 let them go
--   Obby.raceStage(player) -> number   race checkpoint
--   Obby.raceDrop(player)              one racer out (back down to the club)
--   Obby.raceEnd()                     race over: every racer back down to the club
--   Obby.leave(player, stay?)          out of free play (stay = no teleport down; used when a game mode starts)

local CollectionService = game:GetService("CollectionService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Workspace = game:GetService("Workspace")

local Economy = require(script.Parent.Economy)
local ObbyProgress = require(script.Parent.ObbyProgress)
local Remotes = require(script.Parent.Remotes)
local ModeShared = require(ReplicatedStorage.Shared.ModeShared)
local ObbyShared = require(ReplicatedStorage.Shared.ObbyShared)

local Obby = {}

local TICK = 0.1
local LAUNCH_COOLDOWN = 4 -- seconds after coming down before the launch pad works again
local GRACE = 1.2 -- seconds after a teleport before the fall plane can fire
local HIT_GAP = 0.8 -- seconds between two red-card respawns
local FINISH_FIRST = 150
local FINISH_AGAIN = 25
local BALL_NEAR = 260 -- studs: footballs only roll while someone on the course is this close
local BALL_LIFETIME = 14

type Pad = { index: number, top: Vector3, radius: number, title: string, spawn: CFrame }
type Race = { cp: number, holding: boolean }
type PState = {
	active: boolean,
	race: Race?,
	lastTp: number,
	lastLeft: number,
	lastHit: number,
	lastRequest: number,
}
type Ball = { part: BasePart, start: Vector3, dir: Vector3, length: number, born: number }

local pads: { Pad } = {}
local stageCount = 0
local launchPad: BasePart? = nil
local returnPad: BasePart? = nil
local states: { [Player]: PState } = {}
local balls: { Ball } = {}
local ballFolder: Folder? = nil
local event: RemoteEvent
local raceHook: ((Player, number) -> ())? = nil

-- coins for reaching checkpoint k for the first time: 4 at the start, up to 12 near the top
local function coinsFor(k: number): number
	return 3 + k // 3
end

local function rootOf(p: Player): BasePart?
	local char = p.Character
	local hrp = char and char:FindFirstChild("HumanoidRootPart")
	return if hrp and hrp:IsA("BasePart") then hrp else nil
end

local function state(p: Player): PState
	local st = states[p]
	if not st then
		st = { active = false, race = nil, lastTp = 0, lastLeft = 0, lastHit = 0, lastRequest = 0 }
		states[p] = st
	end
	return st
end

local function stageOf(p: Player): number
	local st = states[p]
	if st and st.race then
		return st.race.cp
	end
	local rec = ObbyProgress.get(p)
	return math.clamp(if rec then rec.current else 1, 1, math.max(1, #pads))
end

local function publish(p: Player)
	local st = state(p)
	local cp = stageOf(p)
	local rec = ObbyProgress.get(p)
	p:SetAttribute("ObbyActive", st.active)
	p:SetAttribute("ObbyStage", cp)
	p:SetAttribute("ObbyBest", if rec then rec.best else 1)
	p:SetAttribute("ObbyTitle", if pads[cp] then pads[cp].title else "")
	p:SetAttribute("ObbyRace", st.race ~= nil)
end

-- move a character (streams the area in first); blocks the fall plane until it is done
local function teleport(p: Player, cf: CFrame, hold: boolean?)
	local st = state(p)
	st.lastTp = os.clock() + 30
	local char = p.Character
	pcall(function()
		p:RequestStreamAroundAsync(cf.Position, 4)
	end)
	local hrp = rootOf(p)
	if not char or p.Character ~= char or not hrp then
		st.lastTp = os.clock()
		return
	end
	char:PivotTo(cf)
	hrp.AssemblyLinearVelocity = Vector3.zero
	hrp.AssemblyAngularVelocity = Vector3.zero
	if hold then
		local race = st.race
		hrp.Anchored = race ~= nil and race.holding
	end
	st.lastTp = os.clock()
end

local function groundSpot(): CFrame
	local pad = launchPad
	local back = pad and pad:GetAttribute("Return")
	if typeof(back) == "CFrame" then
		return back
	end
	return CFrame.new(0, 10, 0)
end

local function respawn(p: Player, reason: string)
	local pad = pads[stageOf(p)]
	if not pad then
		return
	end
	event:FireClient(p, "respawn", { reason = reason })
	task.spawn(teleport, p, pad.spawn)
end

-- ── free play ─────────────────────────────────────────────────────────────

function Obby.enter(p: Player)
	local st = state(p)
	local rec = ObbyProgress.get(p)
	-- wait for the saved progress: before it is in, best = 1 and every checkpoint would pay out again
	if st.active or #pads == 0 or not rec or not rec.isLoaded then
		return
	end
	st.active = true
	publish(p)
	local cp = stageOf(p)
	event:FireClient(p, "enter", { stage = cp, race = st.race ~= nil })
	task.spawn(teleport, p, pads[cp].spawn)
end

-- stay: leave the course where you are (a game mode is about to move the player itself)
function Obby.leave(p: Player, stay: boolean?)
	local st = state(p)
	if not st.active then
		return
	end
	st.active = false
	st.lastLeft = os.clock()
	publish(p)
	event:FireClient(p, "leave", {})
	local hrp = rootOf(p)
	if hrp then
		hrp.Anchored = false
	end
	if stay then
		st.lastTp = os.clock()
	else
		task.spawn(teleport, p, groundSpot())
	end
end

local function reach(p: Player, index: number)
	local st = state(p)
	local final = index == stageCount + 1
	local race = st.race
	if race then
		if index <= race.cp then
			return
		end
		race.cp = index
		publish(p)
		event:FireClient(
			p,
			if final then "finish" else "checkpoint",
			{ index = index, title = pads[index].title, coins = 0, race = true }
		)
		local hook = raceHook
		if hook then
			task.spawn(hook, p, index)
		end
		return
	end
	local rec = ObbyProgress.get(p)
	if not rec or index <= rec.current then
		return
	end
	rec.current = index
	local coins = 0
	if index > rec.best then
		for k = rec.best + 1, math.min(index, stageCount) do
			coins += coinsFor(k)
		end
		rec.best = index
	end
	local first = false
	if final then
		first = rec.finishes == 0
		coins += if first then FINISH_FIRST else FINISH_AGAIN
	end
	ObbyProgress.markDirty(p, if final then 1 else 0)
	publish(p)
	if coins > 0 then
		Economy.add(p, coins, if final then "SVC Obby uitgespeeld!" else "SVC Obby")
	end
	if final then
		event:FireClient(p, "finish", { index = index, coins = coins, first = first, finishes = rec.finishes })
	else
		event:FireClient(p, "checkpoint", { index = index, title = pads[index].title, coins = coins })
	end
end

local function onRequest(p: Player, action: any)
	local st = state(p)
	local now = os.clock()
	if type(action) ~= "string" or now - st.lastRequest < 0.25 then
		return
	end
	st.lastRequest = now
	if action == "leave" then
		if not st.race then
			Obby.leave(p)
		end
	elseif action == "restart" then
		local rec = ObbyProgress.get(p)
		if st.active and not st.race and rec and rec.current > 1 then
			rec.current = 1
			ObbyProgress.markDirty(p)
			publish(p)
			event:FireClient(p, "restart", {})
			task.spawn(teleport, p, pads[1].spawn)
		end
	elseif action == "hit" then
		if st.active and now - st.lastTp > HIT_GAP and now - st.lastHit > HIT_GAP then
			st.lastHit = now
			respawn(p, "card")
		end
	end
end

-- ── race ──────────────────────────────────────────────────────────────────

function Obby.ready(): boolean
	return #pads > 0
end

function Obby.stages(): number
	return stageCount
end

function Obby.raceStage(p: Player): number
	local st = states[p]
	return if st and st.race then st.race.cp else 0
end

function Obby.raceBegin(players: { Player }, onReach: (Player, number) -> ())
	raceHook = onReach
	for i, p in players do
		local st = state(p)
		st.race = { cp = 1, holding = true }
		st.active = true
		publish(p)
		event:FireClient(p, "enter", { stage = 1, race = true })
		-- line up in rows of four on the start pad, behind the spawn point
		local col, row = (i - 1) % 4, (i - 1) // 4
		local cf = pads[1].spawn * CFrame.new((col - 1.5) * 4, 0, row * 4 - 2)
		task.spawn(teleport, p, cf, true)
	end
end

function Obby.raceRelease()
	for p, st in states do
		local race = st.race
		if race and race.holding then
			race.holding = false
			local hrp = rootOf(p)
			if hrp then
				hrp.Anchored = false
			end
		end
	end
end

function Obby.raceDrop(p: Player)
	local st = states[p]
	if not st or not st.race then
		return
	end
	st.race = nil
	if p.Parent then
		Obby.leave(p)
		publish(p)
	end
end

function Obby.raceEnd()
	raceHook = nil
	for p, st in states do
		if st.race then
			Obby.raceDrop(p)
		end
	end
end

-- ── moving things ─────────────────────────────────────────────────────────

local function driveMover(c: Instance)
	if not c:IsA("PrismaticConstraint") then
		return
	end
	local travel = tonumber(c:GetAttribute("Travel")) or 10
	local dwell = tonumber(c:GetAttribute("Dwell")) or 2
	task.spawn(function()
		local target = -travel / 2
		while c.Parent do
			-- go once the platform has (almost) arrived, after a little pause for getting on and off
			local t0 = os.clock()
			while c.Parent and math.abs(c.CurrentPosition - target) > 0.3 and os.clock() - t0 < travel / c.Speed + 3 do
				task.wait(0.1)
			end
			task.wait(dwell)
			target = -target
			c.TargetPosition = target
		end
	end)
end

local function keepOwnership(part: Instance)
	if part:IsA("BasePart") and not part.Anchored then
		pcall(function()
			part:SetNetworkOwner(nil)
		end)
	end
end

local function anyoneNear(pos: Vector3, range: number): boolean
	for p, st in states do
		if st.active then
			local hrp = rootOf(p)
			if hrp and (hrp.Position - pos).Magnitude < range then
				return true
			end
		end
	end
	return false
end

local function spawnBall(lane: BasePart)
	local d = tonumber(lane:GetAttribute("Diameter")) or 6
	local spread = tonumber(lane:GetAttribute("Spread")) or 2
	local speed = tonumber(lane:GetAttribute("Speed")) or 12
	local cf = lane.CFrame * CFrame.new((math.random() * 2 - 1) * spread, 0, 0)
	local b = Instance.new("Part")
	b.Name = "Voetbal"
	b.Shape = Enum.PartType.Ball
	b.Size = Vector3.new(d, d, d)
	b.CFrame = cf * CFrame.Angles(math.random() * 6, math.random() * 6, 0)
	b.Color = Color3.fromRGB(250, 250, 250)
	b.Material = Enum.Material.SmoothPlastic
	b.TopSurface = Enum.SurfaceType.Smooth
	b.BottomSurface = Enum.SurfaceType.Smooth
	-- black patches so it reads as a football
	for _, dir in { Vector3.xAxis, -Vector3.xAxis, Vector3.yAxis, -Vector3.yAxis, Vector3.zAxis, -Vector3.zAxis } do
		local patch = Instance.new("Part")
		patch.Name = "Vlak"
		patch.Shape = Enum.PartType.Ball
		patch.Size = Vector3.one * d * 0.36
		patch.CFrame = b.CFrame * CFrame.new(dir * d * 0.36)
		patch.Color = Color3.fromRGB(25, 25, 30)
		patch.Material = Enum.Material.SmoothPlastic
		patch.CanCollide = false
		patch.CanQuery = false
		patch.CanTouch = false
		patch.Massless = true
		local w = Instance.new("WeldConstraint")
		w.Part0 = b
		w.Part1 = patch
		w.Parent = patch
		patch.Parent = b
	end
	local att = Instance.new("Attachment")
	att.Parent = b
	local lv = Instance.new("LinearVelocity")
	lv.Attachment0 = att
	lv.RelativeTo = Enum.ActuatorRelativeTo.World
	lv.VelocityConstraintMode = Enum.VelocityConstraintMode.Line
	lv.LineDirection = lane.CFrame.LookVector
	lv.LineVelocity = speed
	lv.MaxForce = 2e5
	lv.Parent = b
	b.Parent = ballFolder
	keepOwnership(b)
	b.AssemblyLinearVelocity = lane.CFrame.LookVector * speed
	table.insert(balls, {
		part = b,
		start = cf.Position,
		dir = lane.CFrame.LookVector,
		length = tonumber(lane:GetAttribute("Length")) or 40,
		born = os.clock(),
	})
end

local function runLane(lane: Instance)
	if not lane:IsA("BasePart") then
		return
	end
	local interval = tonumber(lane:GetAttribute("Interval")) or 2.5
	task.spawn(function()
		task.wait(math.random() * interval)
		while lane.Parent do
			if anyoneNear(lane.Position, BALL_NEAR) then
				spawnBall(lane)
			end
			task.wait(interval * (0.8 + math.random() * 0.4))
		end
	end)
end

local function updateBalls()
	local now = os.clock()
	for i = #balls, 1, -1 do
		local b = balls[i]
		local along = (b.part.Position - b.start):Dot(b.dir)
		if
			not b.part.Parent
			or along > b.length
			or now - b.born > BALL_LIFETIME
			or b.part.Position.Y < b.start.Y - 80
		then
			b.part:Destroy()
			table.remove(balls, i)
		end
	end
end

-- ── main loop ─────────────────────────────────────────────────────────────

local function onPad(pad: Pad, pos: Vector3): boolean
	local dy = pos.Y - pad.top.Y
	if dy < 0 or dy > 8 then
		return false
	end
	local dx, dz = pos.X - pad.top.X, pos.Z - pad.top.Z
	return dx * dx + dz * dz <= (pad.radius + 0.5) ^ 2
end

local function onGlow(part: BasePart?, pos: Vector3): boolean
	if not part then
		return false
	end
	local r = tonumber(part:GetAttribute("Radius")) or 5
	local c = part.Position
	local dx, dz = pos.X - c.X, pos.Z - c.Z
	return math.abs(pos.Y - c.Y) < 6 and dx * dx + dz * dz <= r * r
end

local function tick()
	local now = os.clock()
	for _, p in Players:GetPlayers() do
		local st = states[p]
		local hrp = rootOf(p)
		if not st or not hrp then
			continue
		end
		local pos = hrp.Position
		if st.active then
			if now - st.lastTp < GRACE then
				continue
			end
			local cp = stageOf(p)
			local pad = pads[cp]
			if pad and pos.Y < pad.top.Y - ObbyShared.FALL_DEPTH then
				respawn(p, "fall")
				continue
			end
			for k = cp + 1, #pads do
				if onPad(pads[k], pos) then
					reach(p, k)
					break
				end
			end
			if not st.race and onGlow(returnPad, pos) then
				Obby.leave(p)
			end
		elseif
			now - st.lastLeft > LAUNCH_COOLDOWN
			and now - st.lastTp > GRACE
			and not p:GetAttribute(ModeShared.PAUSE_EXTRAS)
			and onGlow(launchPad, pos)
		then
			Obby.enter(p)
		end
	end
	updateBalls()
end

-- ── start ─────────────────────────────────────────────────────────────────

local function loadCourse(root: Instance)
	stageCount = tonumber(root:GetAttribute("Stages")) or 0
	local cpFolder = root:FindFirstChild("Checkpoints")
	if cpFolder then
		for _, part in cpFolder:GetDescendants() do
			if part:IsA("BasePart") and CollectionService:HasTag(part, ObbyShared.TAG_CHECKPOINT) then
				local index = tonumber(part:GetAttribute("Index")) or 0
				local spawn = part:GetAttribute("Spawn")
				if index > 0 and typeof(spawn) == "CFrame" then
					pads[index] = {
						index = index,
						top = part.Position + Vector3.new(0, part.Size.X / 2, 0), -- an upright cylinder: X is up
						radius = tonumber(part:GetAttribute("Radius")) or 8,
						title = tostring(part:GetAttribute("Title") or ""),
						spawn = spawn,
					}
				end
			end
		end
		returnPad = cpFolder:FindFirstChild("TerugPad", true) :: BasePart?
	end
	local launch = root:FindFirstChild("Lanceerplatform")
	launchPad = launch and launch:FindFirstChild("Pad") :: BasePart?
	if #pads ~= stageCount + 1 then
		warn(string.format("Obby: found %d checkpoints for %d stages", #pads, stageCount))
	end

	local bf = Instance.new("Folder")
	bf.Name = "Ballen"
	bf.Parent = root
	ballFolder = bf
	for _, c in CollectionService:GetTagged(ObbyShared.TAG_MOVER) do
		if c:IsDescendantOf(root) then
			driveMover(c)
		end
	end
	for _, part in CollectionService:GetTagged(ObbyShared.TAG_PHYSICS) do
		if part:IsDescendantOf(root) then
			keepOwnership(part)
		end
	end
	for _, lane in CollectionService:GetTagged(ObbyShared.TAG_BALL_LANE) do
		if lane:IsDescendantOf(root) then
			runLane(lane)
		end
	end
end

function Obby.Start()
	event = Remotes.event(ObbyShared.EVENT)
	local request = Remotes.event(ObbyShared.REQUEST)
	ObbyProgress.Start()

	local root = Workspace:FindFirstChild(ObbyShared.FOLDER)
	if not root then
		warn("Obby: Workspace." .. ObbyShared.FOLDER .. " not found; rebuild the map to add the SVC Obby")
		return
	end
	loadCourse(root)

	request.OnServerEvent:Connect(onRequest)
	ObbyProgress.loaded:Connect(function(p: Player)
		if p.Parent then
			publish(p)
		end
	end)
	local function onPlayer(p: Player)
		state(p)
		publish(p)
		p.CharacterAdded:Connect(function(char)
			local st = state(p)
			if not st.active then
				return
			end
			-- died on the course (or reset): straight back to your checkpoint
			st.lastTp = os.clock() + 30
			task.spawn(function()
				char:WaitForChild("HumanoidRootPart", 10)
				task.wait(0.1)
				local pad = pads[stageOf(p)]
				if pad and p.Character == char then
					teleport(p, pad.spawn, true)
				else
					st.lastTp = os.clock()
				end
			end)
		end)
	end
	Players.PlayerAdded:Connect(onPlayer)
	for _, p in Players:GetPlayers() do
		onPlayer(p)
	end
	Players.PlayerRemoving:Connect(function(p)
		states[p] = nil
	end)

	task.spawn(function()
		while true do
			task.wait(TICK)
			local ok, err = pcall(tick)
			if not ok then
				warn("Obby: " .. tostring(err))
			end
		end
	end)
end

return Obby
