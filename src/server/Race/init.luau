--!strict
-- Clubronde (one lap around and through the SVC '08 club; the lap count comes from the track data): the shared
-- race service behind the Modes race (Modes/Race.luau) and free practice.
--   * keeps the track (Workspace.ClubMap.RaceTrack, see Shared.RaceConfig) loaded and published to the clients
--   * routes the racers' requests (reset, leave, livery) to their running Session
--   * the "Racen" pad by the club car park: a solo time trial any time, with the same cars and code (the
--     same lap count as a race, so practice times count on the same records board)
--   * the all-time records board beside the grid (Race/Leaderboard)
--
-- API (server):
--   Race.track()                 -> Track?        the current track (nil while it is not built)
--   Race.newSession(opts)        -> Session       a Session that receives its racers' requests
--   Race.endSession(session)                      destroy it and forget it (safe to call more than once)
--   Race.stopPractice()                           end every practice run (a Modes race is starting)
--   Race.submitTime(player, s, lap?) -> boolean   record a finish (and its best lap) on the board; true = personal
--                                                  best race time (yields)

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local ModeShared = require(ReplicatedStorage.Shared.ModeShared)
local RaceConfig = require(ReplicatedStorage.Shared.RaceConfig)
local Remotes = require(script.Parent.Remotes)
local Leaderboard = require(script.Leaderboard)
local Session = require(script.Session)
local Track = require(script.Track)

local Race = {}

-- On the paved service road from the car park to the pitches, east of the clubhouse: local (-44, 80.5) m, about
-- 55 m off the circuit and well clear of the side-road barriers (the nearest closes the car-park entrance off Van
-- Brienenlaan). World X = x*3, Z = -y*3.
local PAD_POS = Vector3.new(-132, 0, -241.5)

local current: Track.Track? = nil
local currentModel: Instance? = nil
local sessions: { [Player]: Session.Session } = {}
local practicing: { [Player]: Session.Session } = {}
local event: RemoteEvent
local modeEvent: RemoteEvent
local lastRequest: { [Player]: number } = {}

local function tell(p: Player, text: string)
	if p.Parent == Players then
		modeEvent:FireClient(p, "tell", { text = text })
	end
end

local function refreshTrack()
	local t = Track.load()
	local model = t and t.model
	if model == currentModel and (t == nil) == (current == nil) then
		return
	end
	current = t
	currentModel = model
	Track.publish(t)
	if t then
		Leaderboard.place(
			t.name,
			Leaderboard.key(t.name, t.laps, t.length),
			t.laps,
			t.grid[1],
			t.cps[1],
			t.sizes[1].X,
			t.board
		)
	else
		Leaderboard.remove()
	end
end

function Race.track(): Track.Track?
	refreshTrack()
	return current
end

function Race.newSession(opts: Session.Options): Session.Session
	local t = Race.track()
	assert(t, "no race track")
	local s = Session.new(t, opts, event)
	for _, p in opts.players do
		sessions[p] = s
	end
	return s
end

function Race.endSession(s: Session.Session)
	s:destroy()
	for p, other in sessions do
		if other == s then
			sessions[p] = nil
		end
	end
	for p, other in practicing do
		if other == s then
			practicing[p] = nil
		end
	end
end

function Race.submitTime(p: Player, seconds: number, bestLap: number?): boolean
	local t = current
	if not t then
		return false
	end
	local key = Leaderboard.key(t.name, t.laps, t.length)
	if bestLap and bestLap > 0 and t.laps > 1 then
		Leaderboard.submitLap(p, key, bestLap)
	end
	return Leaderboard.submit(p, key, seconds)
end

-- seconds of racing allowed for `laps` laps: generous at RaceConfig.PACE, within [lo, hi]
function Race.timeLimit(t: Track.Track, laps: number, lo: number, hi: number): number
	local lap = if t.length > 0 then t.length / RaceConfig.PACE else 90
	return math.clamp(lap * laps * 1.8 + 45, lo, hi)
end

-- ── free practice ──────────────────────────────────────────────────────────

local function modeState(): string
	local f = ReplicatedStorage:FindFirstChild(ModeShared.STATE_FOLDER)
	local s = f and f:GetAttribute("State")
	return if type(s) == "string" then s else ModeShared.STATE.Lobby
end

local function inMode(p: Player): boolean
	return p:GetAttribute("ModeJoined") == true and modeState() == ModeShared.STATE.Running
end

local function freeSlot(): number
	local used = {}
	for _, s in practicing do
		for _, r in s.racers do
			if not r.gone then
				used[r.slot] = true
			end
		end
	end
	local t = current
	for i = 1, (t and #t.grid or 8) do
		if not used[i] then
			return i
		end
	end
	return 0
end

local function startPractice(p: Player)
	if sessions[p] then
		return
	end
	local t = Race.track()
	if not t then
		tell(p, "Het racecircuit wordt nog aangelegd. Kom straks terug! 🚧")
		return
	end
	if p:GetAttribute(ModeShared.PAUSE_EXTRAS) or p:GetAttribute("ObbyActive") then
		tell(p, "Eerst je spel afmaken, dan mag je racen! 🏁")
		return
	end
	local st = modeState()
	if
		(st == ModeShared.STATE.Running or st == ModeShared.STATE.Signup)
		and ReplicatedStorage:FindFirstChild(ModeShared.STATE_FOLDER)
		and (ReplicatedStorage :: any)[ModeShared.STATE_FOLDER]:GetAttribute("ModeId") == "race"
	then
		tell(p, "Er is nu een echte race bezig. Doe mee met de volgende! 🏁")
		return
	end
	local slot = freeSlot()
	if slot == 0 then
		tell(p, "Het circuit is vol. Even wachten! 🚗🚗🚗")
		return
	end
	p:SetAttribute(ModeShared.PAUSE_EXTRAS, true)
	local s = Race.newSession({
		players = { p },
		kind = "practice",
		slots = { [p] = slot },
		timeLimit = Race.timeLimit(t, t.laps, 180, 600),
		afterFirst = 0,
	})
	practicing[p] = s
	tell(
		p,
		string.format(
			"Vrij trainen! Rij %d %s om de club, zo snel als je kunt. 🏎️",
			s.seq.laps,
			if s.seq.laps == 1 then "rondje" else "rondjes"
		)
	)
	task.spawn(function()
		-- a game mode starting for this player ends the practice run
		local watcher = task.spawn(function()
			while s.alive do
				task.wait(0.2)
				if inMode(p) then
					Race.endSession(s)
				end
			end
		end)
		local ok, res = pcall(s.run, s)
		task.cancel(watcher)
		local r = s.byPlayer[p]
		if ok and s.alive and r and r.finish and p.Parent == Players then
			local secs = r.finish :: number
			local track = current
			local before = track and Leaderboard.best(p, Leaderboard.key(track.name, track.laps, track.length))
			local record = Race.submitTime(p, secs, r.bestLap)
			event:FireClient(p, "results", {
				time = secs,
				best = if track and track.laps > 1 then r.bestLap else nil, -- 1 lap: the lap is the race time
				record = record,
				previous = before,
			})
			task.wait(5)
		elseif not ok then
			warn("Race practice failed:", res)
		end
		Race.endSession(s)
		if p.Parent == Players and not inMode(p) and p:GetAttribute("ModeJoined") ~= true then
			p:SetAttribute(ModeShared.PAUSE_EXTRAS, nil)
		end
	end)
end

function Race.stopPractice()
	for _, s in practicing do
		Race.endSession(s)
	end
	table.clear(practicing)
end

local function buildPad()
	local params = RaycastParams.new()
	params.FilterDescendantsInstances = {}
	local hit = workspace:Raycast(PAD_POS + Vector3.new(0, 100, 0), Vector3.new(0, -200, 0), params)
	local y = if hit then hit.Position.Y else PAD_POS.Y
	local C = ModeShared.COLORS
	local model = Instance.new("Model")
	model.Name = "RacePad"
	local pad = Instance.new("Part")
	pad.Name = "Pad"
	pad.Shape = Enum.PartType.Cylinder
	pad.Size = Vector3.new(0.6, 12, 12)
	pad.CFrame = CFrame.new(PAD_POS.X, y + 0.3, PAD_POS.Z) * CFrame.Angles(0, 0, math.rad(90))
	pad.Anchored = true
	pad.Color = C.red
	pad.Material = Enum.Material.Neon
	pad.Parent = model
	local ring = Instance.new("Part")
	ring.Name = "Ring"
	ring.Shape = Enum.PartType.Cylinder
	ring.Size = Vector3.new(0.4, 14, 14)
	ring.CFrame = pad.CFrame * CFrame.new(-0.15, 0, 0)
	ring.Anchored = true
	ring.Color = C.white
	ring.Material = Enum.Material.SmoothPlastic
	ring.Parent = model
	-- chequered flag sign on a pole
	local pole = Instance.new("Part")
	pole.Name = "Pole"
	pole.Size = Vector3.new(0.5, 12, 0.5)
	pole.CFrame = CFrame.new(PAD_POS.X + 7.5, y + 6, PAD_POS.Z)
	pole.Anchored = true
	pole.Color = C.white
	pole.Parent = model
	local sign = Instance.new("Part")
	sign.Name = "Sign"
	sign.Size = Vector3.new(0.3, 4, 7)
	sign.CFrame = CFrame.new(PAD_POS.X + 7.5, y + 10, PAD_POS.Z)
	sign.Anchored = true
	sign.Color = C.navy
	sign.Parent = model
	local bb = Instance.new("BillboardGui")
	bb.Size = UDim2.fromOffset(220, 80)
	bb.StudsOffset = Vector3.new(0, 4.5, 0)
	bb.MaxDistance = 140
	bb.Adornee = sign
	bb.Parent = sign
	local label = Instance.new("TextLabel")
	label.Size = UDim2.fromScale(1, 1)
	label.BackgroundColor3 = C.red
	label.TextColor3 = C.white
	label.Font = Enum.Font.GothamBlack
	label.TextScaled = true
	label.Text = "🏁 RACEN"
	label.Parent = bb
	local corner = Instance.new("UICorner")
	corner.CornerRadius = UDim.new(0.3, 0)
	corner.Parent = label
	local pd = Instance.new("UIPadding")
	pd.PaddingTop = UDim.new(0, 8)
	pd.PaddingBottom = UDim.new(0, 8)
	pd.Parent = label
	local prompt = Instance.new("ProximityPrompt")
	prompt.ActionText = "Racen"
	prompt.ObjectText = "Clubronde (vrij trainen)"
	prompt.HoldDuration = 0
	prompt.MaxActivationDistance = 12
	prompt.RequiresLineOfSight = false
	prompt.Parent = pad
	prompt.Triggered:Connect(startPractice)
	for _, d in model:GetDescendants() do
		if d:IsA("BasePart") then
			d.TopSurface = Enum.SurfaceType.Smooth
			d.CanCollide = d.Name ~= "Pad" and d.Name ~= "Ring"
		end
	end
	model.Parent = workspace
end

-- ── requests ───────────────────────────────────────────────────────────────

local function onRequest(p: Player, action: any, arg: any)
	if type(action) ~= "string" then
		return
	end
	local t = os.clock()
	if t - (lastRequest[p] or 0) < 0.3 then
		return
	end
	lastRequest[p] = t
	local s = sessions[p]
	if not s then
		return
	end
	if action == "reset" then
		s:resetCar(p)
	elseif action == "livery" and type(arg) == "number" then
		s:setLivery(p, arg)
	elseif action == "leave" and practicing[p] == s then
		Race.endSession(s)
		if not inMode(p) then
			p:SetAttribute(ModeShared.PAUSE_EXTRAS, nil)
		end
	end
end

function Race.Start()
	event = Remotes.event(RaceConfig.EVENT)
	modeEvent = Remotes.event("ModeEvent")
	Remotes.event(RaceConfig.REQUEST).OnServerEvent:Connect(onRequest)
	Players.PlayerRemoving:Connect(function(p)
		lastRequest[p] = nil
		local s = sessions[p]
		if s then
			s:remove(p)
			sessions[p] = nil
		end
		local pr = practicing[p]
		if pr then
			Race.endSession(pr)
		end
	end)
	buildPad()
	refreshTrack()
	-- the track may be (re)built while the server runs (Studio)
	task.spawn(function()
		while true do
			task.wait(5)
			refreshTrack()
		end
	end)
end

return Race
