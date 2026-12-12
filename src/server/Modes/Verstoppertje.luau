--!strict
-- Game mode "Verstoppertje": hide and seek across the whole club grounds, indoors and outdoors.
--
--   kiezen (PICK_SECONDS, only when a host is online)  the host picks the Zoeker, or "Willekeurig"
--   verstoppen (HIDE_SECONDS)  everyone starts at the centre circle of pitch 1; the Zoeker is held there with a
--                              blacked-out screen and a big countdown, the Verstoppers run off and hide
--   zoeken (SEEK_SECONDS)      Zoekers tag Verstoppers by touching them (server, every tick) or with the TIK button /
--                              a click (client asks, the server checks range and line of sight). A tagged
--                              Verstopper becomes a Zoeker too (infection style), with a Santa hat and a red glow.
--                              Hints for a small Zoeker: every JINGLE_EVERY seconds a random Verstopper's bells ring
--                              (positional sound + sparkles); after WARMTE_AFTER seconds a warm/cold meter shows
--                              how close the nearest Verstopper is.
--   end   everyone found -> the Zoekers win; time up -> the remaining Verstoppers win.
-- Coins: Verstoppers HIDE_COINS per 30 s survived (+SURVIVE_BONUS if never found); Zoekers TAG_COINS per tag
-- (+ALL_FOUND_BONUS each when everyone is found).
--
-- While playing, the always-on extras leave participants alone (player attribute ModeShared.PAUSE_EXTRAS: no
-- vehicles, no Obby launch pad, no present pickups), Verstoppers' overhead names are hidden and their Rendier pet
-- is put away, and everyone must stay on the club grounds (an oriented box around pitches, clubhouse, car park and
-- the Christmas square, plus a margin): leaving it puts you back where you last stood.
--
-- Replicated state:
--   ModeState attributes  VerstopFase ("kiezen" | "verstoppen" | "zoeken" | "")  VerstopEinde (server time)
--   Player attributes     VerstopRol ("Zoeker" | "Verstopper" | nil)  VerstopWarmte (0 = off, 1 ijskoud .. 5 heet)
-- Remotes (ReplicatedStorage.ModeRemotes):
--   VerstopEvent  server -> client: ("pick", { options = {{userId, name}} }) | ("picked", {}) | ("jingle", { userId })
--                                   | ("found", { userId, by })
--   VerstopInput  client -> server: ("pick", userId | 0) | ("tag", targetUserId?)

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local ModeShared = require(ReplicatedStorage.Shared.ModeShared)
local Hosts = require(script.Parent.Parent.Hosts)
local Obby = require(script.Parent.Parent.Obby)
local Remotes = require(script.Parent.Parent.Remotes)
local Rendier = require(script.Parent.Parent.Rendier)
local Upgrades = require(script.Parent.Parent.Upgrades)

-- phase timings (a table so a quick test can shorten them)
local T = {
	PICK_SECONDS = 10,
	HIDE_SECONDS = 60,
	SEEK_SECONDS = 210,
	JINGLE_EVERY = 45,
	WARMTE_AFTER = 120,
}
local TICK = 0.1
local TOUCH_RANGE = 5 -- studs between root parts: a touch tags automatically
local TAG_RANGE = 11 -- studs: the TIK button / a click reaches this far
local TAG_GAP = 0.4 -- seconds between two tag requests from one Zoeker
local BOUNDS_MARGIN = 45 -- studs around the club grounds
local CEILING = 70 -- studs above the ground: higher is "in the sky" (the Obby)
local FLOOR = -25
local HIDE_COINS = 5
local SURVIVE_BONUS = 40
local TAG_COINS = 15
local ALL_FOUND_BONUS = 20

local ROLE_SEEKER = "Zoeker"
local ROLE_HIDER = "Verstopper"

local HINT = "Verstop je in de kleedkamers, de kantine, de dug-outs, tussen de auto's of achter de bomen..."

-- the parts of ClubMap that make up "the club grounds"
local GROUND_PARTS = {
	{ "Pitches" },
	{ "PitchSurroundings" },
	{ "Buildings", "Clubhouse" },
	{ "Buildings", "ClubExtras" },
	{ "ChristmasTree" },
	{ "ChampionStatue" },
	{ "GiftSafe" },
	{ "Kerstwinkel" },
	{ "Bezorgplek" },
	{ "ModeHub" },
	{ "Signposts" },
	{ "Site", "ParkedCars" },
	{ "Site", "Bicycles" },
	{ "Site", "Markings" },
}

local eventRemote = Remotes.event("VerstopEvent")
local inputRemote = Remotes.event("VerstopInput")

-- ── pure logic (also used by the quick tests through Mode._logic) ─────────

type Bounds = { cf: CFrame, halfX: number, halfZ: number, minY: number, maxY: number }

export type Entry = {
	name: string,
	role: string, -- final role
	startedAs: string,
	tags: number,
	survived: number, -- seconds hidden during the seek phase (Verstoppers, also once found)
	found: boolean,
	coins: number,
}

local Logic = {}

-- pick the Zoeker: never the previous one if anyone else can do it
function Logic.chooseSeeker<T>(candidates: { T }, lastId: number?, idOf: (T) -> number, rng: Random): T?
	if #candidates == 0 then
		return nil
	end
	local pool = {}
	for _, c in candidates do
		if idOf(c) ~= lastId then
			table.insert(pool, c)
		end
	end
	if #pool == 0 then
		pool = candidates
	end
	return pool[rng:NextInteger(1, #pool)]
end

function Logic.hiderCoins(survived: number, found: boolean): number
	return math.floor(math.max(0, survived) / 30) * HIDE_COINS + (if found then 0 else SURVIVE_BONUS)
end

function Logic.warmte(distance: number?): number
	if not distance then
		return 0
	elseif distance < 40 then
		return 5
	elseif distance < 90 then
		return 4
	elseif distance < 160 then
		return 3
	elseif distance < 260 then
		return 2
	end
	return 1
end

function Logic.inside(b: Bounds, pos: Vector3): boolean
	local lp = b.cf:PointToObjectSpace(pos)
	return math.abs(lp.X) <= b.halfX and math.abs(lp.Z) <= b.halfZ and pos.Y >= b.minY and pos.Y <= b.maxY
end

local function clock(t: number): string
	return ModeShared.clock(t)
end

function Logic.results(entries: { Entry }, allFound: boolean): string
	local lines = {}
	if allFound then
		table.insert(lines, "🎅 De Zoekers winnen! Iedereen is gevonden.")
	else
		local left = 0
		for _, e in entries do
			if e.startedAs == ROLE_HIDER and not e.found then
				left += 1
			end
		end
		table.insert(
			lines,
			string.format("🤫 De Verstoppers winnen! %d %s niet gevonden.", left, if left == 1 then "is" else "zijn")
		)
	end
	-- longest hidden
	local best: Entry? = nil
	for _, e in entries do
		if e.startedAs == ROLE_HIDER and (not best or e.survived > best.survived) then
			best = e
		end
	end
	if best then
		table.insert(
			lines,
			string.format(
				"🏆 Langst verstopt: %s (%s%s)",
				best.name,
				clock(best.survived),
				if best.found then "" else ", nooit gevonden!"
			)
		)
	end
	local sorted = table.clone(entries)
	table.sort(sorted, function(a, b)
		if a.coins ~= b.coins then
			return a.coins > b.coins
		end
		return a.name < b.name
	end)
	for _, e in sorted do
		if e.startedAs == ROLE_HIDER then
			local how = if e.found then "gevonden na " .. clock(e.survived) else "niet gevonden!"
			local extra = if e.tags > 0 then string.format(", daarna %d gevonden", e.tags) else ""
			table.insert(lines, string.format("🤫 %s: %s%s  (+%d)", e.name, how, extra, e.coins))
		else
			table.insert(
				lines,
				string.format(
					"🎅 %s: %d %s gevonden  (+%d)",
					e.name,
					e.tags,
					if e.tags == 1 then "verstopper" else "verstoppers",
					e.coins
				)
			)
		end
	end
	return table.concat(lines, "\n")
end

-- ── world helpers ─────────────────────────────────────────────────────────

local function rootOf(p: any): BasePart?
	local char = p.Character
	local hrp = char and char:FindFirstChild("HumanoidRootPart")
	return if hrp and hrp:IsA("BasePart") then hrp else nil
end

local function humanoidOf(p: any): Humanoid?
	local char = p.Character
	return char and char:FindFirstChildOfClass("Humanoid")
end

local function isPlayer(p: any): boolean
	return typeof(p) == "Instance" and p:IsA("Player") and p.Parent ~= nil
end

local function fire(p: any, kind: string, data: { [string]: any })
	if isPlayer(p) then
		eventRemote:FireClient(p, kind, data)
	end
end

local function pitchSurface(): BasePart?
	local map = workspace:FindFirstChild("ClubMap")
	local pitches = map and map:FindFirstChild("Pitches")
	if not pitches then
		return nil
	end
	for _, m in pitches:GetChildren() do
		if m:GetAttribute("Main") then
			local s = m:FindFirstChild("Surface")
			if s and s:IsA("BasePart") then
				return s
			end
		end
	end
	return nil
end

-- an oriented box (aligned with pitch 1) around everything that belongs to the club
local function computeBounds(centre: CFrame): Bounds
	local frame = CFrame.new(centre.Position) * centre.Rotation
	local map = workspace:FindFirstChild("ClubMap")
	local lo, hi = Vector3.new(math.huge, 0, math.huge), Vector3.new(-math.huge, 0, -math.huge)
	local count = 0
	if map then
		for _, path in GROUND_PARTS do
			local node: Instance? = map
			for _, name in path do
				node = node and node:FindFirstChild(name)
			end
			if not node then
				continue
			end
			for _, d in node:GetDescendants() do
				if d:IsA("BasePart") then
					local lp = frame:PointToObjectSpace(d.Position)
					lo = Vector3.new(math.min(lo.X, lp.X), 0, math.min(lo.Z, lp.Z))
					hi = Vector3.new(math.max(hi.X, lp.X), 0, math.max(hi.Z, lp.Z))
					count += 1
				end
			end
		end
	end
	local groundY = centre.Position.Y
	if count == 0 then
		return { cf = frame, halfX = 600, halfZ = 600, minY = groundY + FLOOR, maxY = groundY + CEILING }
	end
	local mid = (lo + hi) / 2
	local half = (hi - lo) / 2
	return {
		cf = frame * CFrame.new(mid.X, 0, mid.Z),
		halfX = half.X + BOUNDS_MARGIN,
		halfZ = half.Z + BOUNDS_MARGIN,
		minY = groundY + FLOOR,
		maxY = groundY + CEILING,
	}
end

local function teleport(p: any, cf: CFrame)
	if isPlayer(p) then
		pcall(function()
			p:RequestStreamAroundAsync(cf.Position, 3)
		end)
	end
	local char = p.Character
	local hrp = rootOf(p)
	if char and hrp then
		char:PivotTo(cf)
		hrp.AssemblyLinearVelocity = Vector3.zero
		hrp.AssemblyAngularVelocity = Vector3.zero
	end
end

-- get out of a car or off a bike
local function unseat(p: any)
	local hum = humanoidOf(p)
	local seat = hum and hum.SeatPart
	if hum and seat then
		local weld = seat:FindFirstChild("SeatWeld")
		if weld then
			weld:Destroy()
		end
		hum.Sit = false
	end
end

local function quietPart(p: BasePart)
	p.Anchored = false
	p.CanCollide = false
	p.CanQuery = false
	p.CanTouch = false
	p.Massless = true
	p.CastShadow = false
end

-- Santa hat on the head plus a red glow: you are a Zoeker
local function dressSeeker(p: any)
	local char = p.Character
	local head = char and char:FindFirstChild("Head")
	if not (char and head and head:IsA("BasePart")) or char:FindFirstChild("VerstopMuts") then
		return
	end
	local hat = Instance.new("Model")
	hat.Name = "VerstopMuts"
	local top = head.CFrame * CFrame.new(0, head.Size.Y / 2, 0)
	local vertical = CFrame.Angles(0, 0, math.rad(90))
	local function piece(size: Vector3, offset: CFrame, color: Color3, shape: Enum.PartType)
		local part = Instance.new("Part")
		part.Shape = shape
		part.Size = size
		part.Color = color
		part.Material = Enum.Material.Fabric
		quietPart(part)
		part.CFrame = top * offset
		local w = Instance.new("WeldConstraint")
		w.Part0 = head
		w.Part1 = part
		w.Parent = part
		part.Parent = hat
	end
	local red, white = Color3.fromRGB(196, 22, 28), Color3.fromRGB(250, 250, 246)
	local w = math.max(head.Size.X, head.Size.Z) + 0.15
	piece(Vector3.new(0.3, w, w), CFrame.new(0, 0.05, 0) * vertical, white, Enum.PartType.Cylinder)
	piece(Vector3.new(0.55, w * 0.85, w * 0.85), CFrame.new(0, 0.45, 0) * vertical, red, Enum.PartType.Cylinder)
	piece(
		Vector3.new(0.5, w * 0.55, w * 0.55),
		CFrame.new(0.12, 0.85, -0.08) * CFrame.Angles(0, 0, math.rad(-15)) * vertical,
		red,
		Enum.PartType.Cylinder
	)
	piece(
		Vector3.new(0.4, w * 0.3, w * 0.3),
		CFrame.new(0.38, 1.12, -0.18) * CFrame.Angles(0, 0, math.rad(-40)) * vertical,
		red,
		Enum.PartType.Cylinder
	)
	piece(Vector3.new(0.4, 0.4, 0.4), CFrame.new(0.62, 1.2, -0.22), white, Enum.PartType.Ball)
	hat.Parent = char
	local glow = Instance.new("Highlight")
	glow.Name = "VerstopGloed"
	glow.FillColor = ModeShared.COLORS.red
	glow.FillTransparency = 0.7
	glow.OutlineColor = ModeShared.COLORS.red
	glow.OutlineTransparency = 0.2
	glow.DepthMode = Enum.HighlightDepthMode.Occluded
	glow.Parent = char
	local hrp = rootOf(p)
	if hrp then
		local light = Instance.new("PointLight")
		light.Name = "VerstopLicht"
		light.Color = ModeShared.COLORS.red
		light.Brightness = 1.5
		light.Range = 10
		light.Parent = hrp
	end
end

local function undress(p: any)
	local char = p.Character
	if not char then
		return
	end
	for _, name in { "VerstopMuts", "VerstopGloed" } do
		local x = char:FindFirstChild(name)
		if x then
			x:Destroy()
		end
	end
	local hrp = rootOf(p)
	local light = hrp and hrp:FindFirstChild("VerstopLicht")
	if light then
		light:Destroy()
	end
end

local function burst(hrp: BasePart, color: Color3, seconds: number, rate: number)
	local e = Instance.new("ParticleEmitter")
	e.Name = "VerstopSparkle"
	e.Texture = "rbxasset://textures/particles/sparkles_main.dds"
	e.Color = ColorSequence.new(color, Color3.new(1, 1, 1))
	e.LightEmission = 1
	e.Size = NumberSequence.new({ NumberSequenceKeypoint.new(0, 0.9), NumberSequenceKeypoint.new(1, 0) })
	e.Lifetime = NumberRange.new(1, 1.8)
	e.Speed = NumberRange.new(4, 9)
	e.SpreadAngle = Vector2.new(180, 180)
	e.Acceleration = Vector3.new(0, 4, 0)
	e.Rate = rate
	e.Parent = hrp
	task.delay(seconds, function()
		e.Enabled = false
		task.wait(2)
		e:Destroy()
	end)
end

-- ── the mode ──────────────────────────────────────────────────────────────

local Mode = {}
Mode.id = "verstoppertje"
Mode.name = "Verstoppertje"
Mode.description = "Verstop je op de hele club! De Zoeker telt tot 60..."
Mode.icon = "🙈"
Mode.minPlayers = 2
Mode.maxPlayers = 12
Mode.maxDuration = T.PICK_SECONDS + T.HIDE_SECONDS + T.SEEK_SECONDS + 60
Mode.order = 40
Mode._logic = Logic
Mode._timing = T

type PState = {
	player: any,
	name: string,
	role: string,
	startedAs: string,
	tags: number,
	foundAt: number?,
	displayType: Enum.HumanoidDisplayDistanceType?,
	lastGood: CFrame?,
	lastTag: number,
	warmte: number,
	outAt: number,
}

type Run = {
	ctx: any,
	states: { [any]: PState },
	phase: string,
	seekStart: number,
	pickFor: { [Player]: boolean },
	picked: number?, -- userId, 0 = random
	centre: CFrame,
	bounds: Bounds,
	tag: (seeker: any, target: any, via: string) -> (),
}

local run: Run? = nil
Mode._run = function(): any -- quick tests only
	return run
end
local lastSeekerId: number? = nil
local rng = Random.new()

local function setPhase(phase: string, seconds: number?)
	local f = ReplicatedStorage:FindFirstChild(ModeShared.STATE_FOLDER)
	if f then
		f:SetAttribute("VerstopFase", phase)
		f:SetAttribute("VerstopEinde", if seconds then workspace:GetServerTimeNow() + seconds else 0)
	end
end

-- apply what a role means to a character (also after a respawn)
local function applyRole(r: Run, st: PState)
	local p = st.player
	p:SetAttribute("VerstopRol", st.role)
	local hum = humanoidOf(p)
	if hum then
		if st.displayType == nil then
			st.displayType = hum.DisplayDistanceType
		end
		hum.DisplayDistanceType = if st.role == ROLE_HIDER
			then Enum.HumanoidDisplayDistanceType.None
			else st.displayType :: Enum.HumanoidDisplayDistanceType
	end
	if st.role == ROLE_SEEKER then
		dressSeeker(p)
		Rendier.set(p, Upgrades.level(p, "rendier"))
	else
		undress(p)
		Rendier.set(p, 0) -- a reindeer with a glowing nose gives every hiding spot away
	end
	local hrp = rootOf(p)
	if hrp then
		hrp.Anchored = st.role == ROLE_SEEKER and r.phase ~= "zoeken" and r.phase ~= "einde"
	end
end

-- give a player back exactly as they were
local function restore(st: PState)
	local p = st.player
	p:SetAttribute("VerstopRol", nil)
	p:SetAttribute("VerstopWarmte", nil)
	p:SetAttribute(ModeShared.PAUSE_EXTRAS, nil)
	local hum = humanoidOf(p)
	if hum then
		hum.DisplayDistanceType = st.displayType or Enum.HumanoidDisplayDistanceType.Viewer
	end
	undress(p)
	local hrp = rootOf(p)
	if hrp then
		hrp.Anchored = false
	end
	if p.Parent then
		Rendier.set(p, Upgrades.level(p, "rendier"))
	end
end

local function count(r: Run, role: string): number
	local n = 0
	for _, st in r.states do
		if st.role == role then
			n += 1
		end
	end
	return n
end

local function list(r: Run, role: string): { PState }
	local out = {}
	for _, st in r.states do
		if st.role == role then
			table.insert(out, st)
		end
	end
	return out
end

-- park a Zoeker on the centre circle (held still while the others hide)
local function toCentre(r: Run, st: PState, slot: number, total: number)
	local angle = (slot - 1) / math.max(1, total) * math.pi * 2
	local radius = if total <= 1 then 0 else 8
	local offset = Vector3.new(math.cos(angle) * radius, 0, math.sin(angle) * radius)
	local pos = r.centre.Position + offset + Vector3.new(0, 3.5, 0)
	-- face the middle of the circle (or along the pitch when standing on the spot itself: lookAt needs two points)
	local look = if radius > 0 then -offset.Unit else r.centre.LookVector
	teleport(st.player, CFrame.lookAlong(pos, look))
	applyRole(r, st)
end

local function seekersLine(r: Run): string
	local names = {}
	for _, st in list(r, ROLE_SEEKER) do
		table.insert(names, st.name)
	end
	return table.concat(names, " en ")
end

function Mode.start(ctx: any)
	local surface = pitchSurface()
	if not surface then
		ctx.endMode("Veld 1 is niet gevonden, sorry!")
		return
	end
	local top = surface.Position.Y + surface.Size.Y / 2
	local centre = CFrame.new(surface.Position.X, top, surface.Position.Z) * surface.CFrame.Rotation
	local r: Run = {
		ctx = ctx,
		states = {},
		phase = "kiezen",
		seekStart = 0,
		pickFor = {},
		picked = nil,
		centre = centre,
		bounds = computeBounds(centre),
		tag = function() end,
	}
	run = r
	ctx.janitor:add(function()
		run = nil
		setPhase("", nil)
		for _, st in r.states do
			pcall(restore, st)
		end
	end)

	for _, p in ctx.participants do
		local st: PState = {
			player = p,
			name = p.DisplayName,
			role = ROLE_HIDER,
			startedAs = ROLE_HIDER,
			tags = 0,
			foundAt = nil,
			displayType = nil,
			lastGood = nil,
			lastTag = 0,
			warmte = 0,
			outAt = 0,
		}
		r.states[p] = st
		p:SetAttribute(ModeShared.PAUSE_EXTRAS, true)
		unseat(p)
		if p:GetAttribute("ObbyActive") then
			Obby.leave(p)
		end
		ctx.janitor:add(p.CharacterAdded:Connect(function(char: Model)
			char:WaitForChild("HumanoidRootPart", 5)
			char:WaitForChild("Humanoid", 5)
			if run ~= r or not r.states[p] then
				return
			end
			st.displayType = nil
			if st.role == ROLE_SEEKER and r.phase ~= "zoeken" then
				toCentre(r, st, 1, 1)
			else
				applyRole(r, st)
			end
		end))
	end

	-- ── who seeks? ──
	local hosts = Hosts.list()
	if #hosts > 0 then
		setPhase("kiezen", T.PICK_SECONDS)
		local options = {}
		for _, p in ctx.participants do
			table.insert(options, { userId = p.UserId, name = p.DisplayName })
		end
		for _, h in hosts do
			r.pickFor[h] = true
			fire(h, "pick", { options = options, seconds = T.PICK_SECONDS })
		end
		ctx.setStatus("De scheidsrechter kiest de Zoeker...")
		local t0 = os.clock()
		while ctx.active() and r.picked == nil and os.clock() - t0 < T.PICK_SECONDS do
			task.wait(0.1)
		end
		for h in r.pickFor do
			fire(h, "picked", {})
		end
		r.pickFor = {}
		if not ctx.active() then
			return
		end
	end
	local candidates = table.clone(ctx.participants)
	local seeker: any = nil
	if r.picked and r.picked ~= 0 then
		for _, p in candidates do
			if p.UserId == r.picked then
				seeker = p
			end
		end
	end
	seeker = seeker
		or Logic.chooseSeeker(candidates, lastSeekerId, function(p: any): number
			return p.UserId
		end, rng)
	if not seeker or #candidates < 2 then
		ctx.endMode("Te weinig spelers voor verstoppertje. Volgende keer beter!")
		return
	end
	lastSeekerId = seeker.UserId
	local sst = r.states[seeker]
	sst.role, sst.startedAs = ROLE_SEEKER, ROLE_SEEKER

	-- ── hiding phase ──
	r.phase = "verstoppen"
	setPhase("verstoppen", T.HIDE_SECONDS)
	ctx.announce(string.format("Verstoppertje! %s is de Zoeker en telt tot 60... Verstop je snel!", seeker.DisplayName))
	local hiders = list(r, ROLE_HIDER)
	for i, st in hiders do
		task.spawn(toCentre, r, st, i, #hiders + 1)
		ctx.tell(st.player, "🤫 Verstop je! " .. HINT)
	end
	toCentre(r, sst, 1, 1)
	ctx.tell(seeker, "🎅 Jij bent de Zoeker! Ogen dicht en tellen maar...")

	-- the server loop: bounds, touches, status, hints
	local function onOut(st: PState)
		local now = os.clock()
		if now - st.outAt < 1 then
			return
		end
		st.outAt = now
		unseat(st.player)
		local back = st.lastGood or (r.centre + Vector3.new(0, 3.5, 0))
		task.spawn(teleport, st.player, back)
		ctx.tell(st.player, "Oeps! Je mag je alleen op de club verstoppen. Terug naar het sportpark! ⚽")
	end

	local function tag(seekerSt: PState, target: PState, via: string)
		if r.phase ~= "zoeken" or seekerSt.role ~= ROLE_SEEKER or target.role ~= ROLE_HIDER then
			return
		end
		local now = os.clock()
		target.role = ROLE_SEEKER
		target.foundAt = now
		seekerSt.tags += 1
		ctx.award(seekerSt.player, TAG_COINS)
		applyRole(r, target)
		local hrp = rootOf(target.player)
		if hrp then
			burst(hrp, ModeShared.COLORS.red, 1.5, 60)
		end
		for _, st in r.states do
			fire(st.player, "found", { userId = target.player.UserId, by = seekerSt.player.UserId, via = via })
		end
		ctx.tell(seekerSt.player, string.format("Gevonden: %s! 🎉 +%d", target.name, TAG_COINS))
		ctx.tell(target.player, string.format("%s heeft je gevonden! Nu ben jij ook een Zoeker 🎅", seekerSt.name))
		local left = count(r, ROLE_HIDER)
		if left > 0 then
			ctx.announce(string.format("%s is gevonden door %s! Nog %d verstopt.", target.name, seekerSt.name, left))
		end
	end
	r.tag = function(seekerP: any, targetP: any, via: string)
		local a, b = r.states[seekerP], r.states[targetP]
		if a and b then
			tag(a, b, via)
		end
	end

	local lastStatus = ""
	local function status(text: string)
		if text ~= lastStatus then
			lastStatus = text
			ctx.setStatus(text)
		end
	end

	local function guard()
		for _, st in r.states do
			local hrp = rootOf(st.player)
			local hum = humanoidOf(st.player)
			if not hrp or not hum or hum.Health <= 0 then
				continue
			end
			if hum.SeatPart and hum.SeatPart:IsA("VehicleSeat") then
				unseat(st.player)
			end
			if hrp.Anchored then
				continue
			end
			if Logic.inside(r.bounds, hrp.Position) then
				if hum.FloorMaterial ~= Enum.Material.Air and not hum.SeatPart then
					st.lastGood = hrp.CFrame
				end
			else
				onOut(st)
			end
		end
	end

	local hideEnd = os.clock() + T.HIDE_SECONDS
	while ctx.active() and os.clock() < hideEnd do
		task.wait(TICK)
		guard()
		status(
			string.format("🙈 %s telt... nog %s om je te verstoppen!", seekersLine(r), clock(hideEnd - os.clock()))
		)
	end
	if not ctx.active() then
		return
	end

	-- ── seeking phase ──
	r.phase = "zoeken"
	r.seekStart = os.clock()
	setPhase("zoeken", T.SEEK_SECONDS)
	for _, st in list(r, ROLE_SEEKER) do
		applyRole(r, st) -- unanchors
		ctx.tell(st.player, "Wie niet weg is, is gezien... IK KOM! 🔎 Tik de Verstoppers aan!")
	end
	for _, st in list(r, ROLE_HIDER) do
		ctx.tell(st.player, "De Zoeker komt eraan! Stil blijven... 🤫")
	end
	ctx.announce("Wie niet weg is, is gezien! De Zoeker komt eraan!")

	local seekEnd = r.seekStart + T.SEEK_SECONDS
	local nextJingle = r.seekStart + T.JINGLE_EVERY
	local lastJingled: any = nil
	local warmteOn = false
	local nextWarmte = 0
	while ctx.active() do
		task.wait(TICK)
		local now = os.clock()
		guard()
		-- touches
		local seekers, hidden = list(r, ROLE_SEEKER), list(r, ROLE_HIDER)
		for _, s in seekers do
			local a = rootOf(s.player)
			if not a then
				continue
			end
			for _, h in hidden do
				local b = rootOf(h.player)
				if b and h.role == ROLE_HIDER and (a.Position - b.Position).Magnitude <= TOUCH_RANGE then
					tag(s, h, "touch")
				end
			end
		end
		hidden = list(r, ROLE_HIDER)
		if #hidden == 0 then
			break
		end
		if now >= seekEnd then
			break
		end
		if #list(r, ROLE_SEEKER) == 0 then
			continue -- onPlayerLeft promotes a new Zoeker
		end
		status(string.format("🔎 Nog %d verstopt  •  %s", #hidden, clock(seekEnd - now)))
		-- jingle bells hint
		if now >= nextJingle then
			nextJingle = now + T.JINGLE_EVERY
			local pool = {}
			for _, h in hidden do
				if h.player ~= lastJingled or #hidden == 1 then
					table.insert(pool, h)
				end
			end
			local h = pool[rng:NextInteger(1, #pool)]
			lastJingled = h.player
			local hrp = rootOf(h.player)
			if hrp then
				burst(hrp, ModeShared.COLORS.gold, 3, 25)
			end
			for _, st in r.states do
				fire(st.player, "jingle", { userId = h.player.UserId })
			end
			ctx.tell(h.player, "🔔 Jouw belletjes rinkelen! Iedereen kan ze horen...")
			for _, s in list(r, ROLE_SEEKER) do
				ctx.tell(s.player, "🔔 Hoor je dat? Ergens rinkelen belletjes!")
			end
		end
		-- warm / cold meter
		if now - r.seekStart >= T.WARMTE_AFTER and now >= nextWarmte then
			nextWarmte = now + 0.5
			if not warmteOn then
				warmteOn = true
				for _, s in list(r, ROLE_SEEKER) do
					ctx.tell(s.player, "🔥 Warm of koud? Kijk naar de meter!")
				end
			end
			for _, s in list(r, ROLE_SEEKER) do
				local a = rootOf(s.player)
				local best: number? = nil
				if a then
					for _, h in hidden do
						local b = rootOf(h.player)
						if b then
							local d = (a.Position - b.Position).Magnitude
							best = if best then math.min(best, d) else d
						end
					end
				end
				local w = Logic.warmte(best)
				if w ~= s.warmte then
					s.warmte = w
					s.player:SetAttribute("VerstopWarmte", w)
				end
			end
		end
	end
	if not ctx.active() then
		return
	end

	-- ── the end ──
	r.phase = "einde"
	local finishedAt = os.clock()
	local allFound = count(r, ROLE_HIDER) == 0
	local entries: { Entry } = {}
	for _, st in r.states do
		if not st.player.Parent then
			continue
		end
		local coins = st.tags * TAG_COINS
		local survived = 0
		if st.startedAs == ROLE_HIDER then
			survived = (st.foundAt or finishedAt) - r.seekStart
			local extra = Logic.hiderCoins(survived, st.foundAt ~= nil)
			ctx.award(st.player, extra)
			coins += extra
		end
		if allFound and st.role == ROLE_SEEKER then
			ctx.award(st.player, ALL_FOUND_BONUS)
			coins += ALL_FOUND_BONUS
		end
		table.insert(entries, {
			name = st.name,
			role = st.role,
			startedAs = st.startedAs,
			tags = st.tags,
			survived = survived,
			found = st.foundAt ~= nil,
			coins = coins,
		})
	end
	if allFound then
		ctx.announce(string.format("Iedereen gevonden! De Zoekers winnen! 🎅 (%s)", seekersLine(r)))
	else
		ctx.announce("De tijd is om! De Verstoppers winnen! 🤫")
	end
	ctx.endMode(Logic.results(entries, allFound))
end

function Mode.onPlayerLeft(ctx: any, p: Player)
	local r = run
	if not r or r.ctx ~= ctx then
		return
	end
	local st = r.states[p]
	if not st then
		return
	end
	r.states[p] = nil
	if p.Parent then
		pcall(restore, st)
	end
	local seekers, hiders = count(r, ROLE_SEEKER), count(r, ROLE_HIDER)
	if seekers + hiders < 2 and r.phase ~= "kiezen" then
		ctx.endMode("Er zijn te weinig spelers over, dus verstoppertje is afgelopen.")
		return
	end
	if r.phase == "kiezen" or seekers > 0 or hiders == 0 then
		return
	end
	-- the (last) Zoeker left: a random Verstopper takes over
	local pool = list(r, ROLE_HIDER)
	local nst = pool[rng:NextInteger(1, #pool)]
	nst.role = ROLE_SEEKER
	nst.startedAs = if r.phase == "verstoppen" then ROLE_SEEKER else nst.startedAs
	if r.phase == "verstoppen" then
		task.spawn(toCentre, r, nst, 1, 1)
	else
		applyRole(r, nst)
	end
	ctx.announce(string.format("De Zoeker is weg! Nu zoekt %s. 🎅", nst.name))
	ctx.tell(nst.player, "🎅 Jij bent nu de Zoeker!")
end

inputRemote.OnServerEvent:Connect(function(p: Player, action: any, arg: any)
	local r = run
	if not r or type(action) ~= "string" then
		return
	end
	if action == "pick" then
		if r.pickFor[p] and r.picked == nil and type(arg) == "number" then
			r.picked = arg
		end
	elseif action == "tag" then
		local st = r.states[p]
		local now = os.clock()
		if not st or st.role ~= ROLE_SEEKER or r.phase ~= "zoeken" or now - st.lastTag < TAG_GAP then
			return
		end
		st.lastTag = now
		local a = rootOf(p)
		if not a then
			return
		end
		-- the asked-for target if it is in reach, else the nearest Verstopper in reach
		local params = RaycastParams.new()
		params.FilterType = Enum.RaycastFilterType.Exclude
		local chars = {}
		for _, other in Players:GetPlayers() do
			if other.Character then
				table.insert(chars, other.Character)
			end
		end
		params.FilterDescendantsInstances = chars
		local best: PState? = nil
		local bestD = TAG_RANGE
		for _, h in r.states do
			if h.role ~= ROLE_HIDER then
				continue
			end
			local b = rootOf(h.player)
			if not b then
				continue
			end
			local d = (a.Position - b.Position).Magnitude
			if d > TAG_RANGE then
				continue
			end
			local hit = workspace:Raycast(a.Position, b.Position - a.Position, params)
			if hit and hit.Instance.CanCollide and hit.Instance.Transparency < 0.9 then
				continue -- a wall in between
			end
			if type(arg) == "number" and h.player.UserId == arg then
				best, bestD = h, -1
			elseif d < bestD then
				best, bestD = h, d
			end
		end
		if best then
			r.tag(p, best.player, "tik")
		end
	end
end)

return Mode
