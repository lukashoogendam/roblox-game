--!strict
-- ModeManager: the registry and state machine every game mode plugs into.
--
--   Lobby --host picks--> Inschrijven (sign-up, SIGNUP_SECONDS) --> Bezig (mode runs) --> Uitslag --> Lobby
--
-- Only one mode runs at a time; players who do not sign up keep roaming freely.
--
-- ADDING A MODE: drop a ModuleScript into this folder (src/server/Modes/<Name>.luau) that returns:
--   {
--     id = "penalty",                       -- unique, stable
--     name = "Penalty's tegen de Kerstman", -- Dutch, shown everywhere
--     description = "Schiet zo vaak mogelijk raak!", -- one line
--     icon = "⚽",                           -- emoji, or "rbxassetid://..."
--     minPlayers = 1, maxPlayers = 8,
--     maxDuration = 300,                    -- optional safety limit in seconds (default 300)
--     order = 10,                           -- optional sort key on the board
--     start = function(ctx) ... end,        -- runs in its own thread; may yield
--     stop = function(ctx) ... end,         -- optional; called once when the mode ends (any reason)
--     onPlayerLeft = function(ctx, player) end, -- optional; a participant left the server / opted out
--     onSignup = function(joined) end,      -- optional; the sign-up list changed (also {} when it closes)
--     onSignupRequest = function(player, arg, isHost, joined) end, -- optional; ModeRequest("signup", arg)
--   }
-- It is registered automatically (ModuleScripts here that do not look like a mode are ignored).
-- When it starts, every participant is taken out of vehicle seats and the free-play Obby, and gets the
-- ModePauseExtras attribute until the mode ends or they leave it.
--
-- ctx (given to start/stop/onPlayerLeft):
--   ctx.mode                  the mode table
--   ctx.participants          { Player } still in the mode (kept up to date)
--   ctx.isParticipant(p)      boolean
--   ctx.award(player, coins)  give SVC-munten (also counted for the results screen)
--   ctx.endMode(resultsText)  finish: results screen, then back to the lobby (safe to call more than once)
--   ctx.active()              false once the mode has ended (stop your loops)
--   ctx.janitor               Janitor: ctx.janitor:add(partOrConnectionOrThreadOrFn), cleaned when the mode ends
--   ctx.announce(text)        stadium PA banner + ding for everyone
--   ctx.tell(player, text)    small toast for one player
--   ctx.setStatus(text)       live one-line status on the HUD pill and the screens

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local HttpService = game:GetService("HttpService")

local Janitor = require(ReplicatedStorage.Shared.Janitor)
local ModeShared = require(ReplicatedStorage.Shared.ModeShared)
local Economy = require(script.Parent.Economy)
local Hosts = require(script.Parent.Hosts)
local Obby = require(script.Parent.Obby)
local Remotes = require(script.Parent.Remotes)

local STATE = ModeShared.STATE

export type Ctx = {
	mode: Mode,
	participants: { Player },
	isParticipant: (p: Player) -> boolean,
	award: (p: Player, coins: number) -> (),
	endMode: (resultsText: string?) -> (),
	active: () -> boolean,
	janitor: Janitor.Janitor,
	announce: (text: string) -> (),
	tell: (p: Player, text: string) -> (),
	setStatus: (text: string) -> (),
}

export type Mode = {
	id: string,
	name: string,
	description: string,
	icon: string,
	minPlayers: number,
	maxPlayers: number,
	maxDuration: number?,
	order: number?,
	start: (ctx: Ctx) -> (),
	stop: ((ctx: Ctx) -> ())?,
	onPlayerLeft: ((ctx: Ctx, p: Player) -> ())?,
	onSignup: ((joined: { Player }) -> ())?,
	onSignupRequest: ((p: Player, arg: any, isHost: boolean, joined: { Player }) -> ())?,
}

local ModeManager = {}

local registry: { [string]: Mode } = {}
local ordered: { Mode } = {}
local stateFolder: Folder
local request: RemoteEvent
local event: RemoteEvent

local state = STATE.Lobby
local current: Mode? = nil
local ctx: Ctx? = nil
local joined: { Player } = {}
local votes: { [Player]: string } = {}
local phaseToken = 0 -- bumps on every phase change so stale timers do nothing
local lastRequest: { [Player]: number } = {}

-- ── replicated state ──────────────────────────────────────────────────────

local function set(name: string, value: any)
	stateFolder:SetAttribute(name, value)
end

local function publishCatalog()
	local list = {}
	for _, m in ordered do
		table.insert(list, {
			id = m.id,
			name = m.name,
			description = m.description,
			icon = m.icon,
			minPlayers = m.minPlayers,
			maxPlayers = m.maxPlayers,
		})
	end
	set("Catalog", HttpService:JSONEncode(list))
end

local function publishVotes()
	local counts: { [string]: number } = {}
	for p, id in votes do
		if p.Parent then
			counts[id] = (counts[id] or 0) + 1
		end
	end
	set("Votes", HttpService:JSONEncode(counts))
end

local function setJoined(p: Player, on: boolean)
	p:SetAttribute("ModeJoined", if on then true else nil)
end

-- get a participant out of whatever they were doing before the mode moves them: out of a vehicle seat (or
-- the mode's teleport drags the car along), off the free-play Obby (or its fall check pulls them back up to
-- the sky), and the always-on extras paused while the mode runs (cleared again in finish / drop)
local function prepare(p: Player, mode: Mode)
	p:SetAttribute(ModeShared.PAUSE_EXTRAS, true)
	local char = p.Character
	local hum = char and char:FindFirstChildOfClass("Humanoid")
	local seat = hum and hum.SeatPart
	if hum and seat then
		local weld = seat:FindFirstChild("SeatWeld")
		if weld then
			weld:Destroy()
		end
		hum.Sit = false
	end
	if mode.id ~= "obbyrace" and p:GetAttribute("ObbyActive") then
		local ok, err = pcall(Obby.leave, p, true)
		if not ok then
			warn("ModeManager: Obby.leave failed:", err)
		end
	end
end

local function enter(newState: string, mode: Mode?, seconds: number?)
	state = newState
	phaseToken += 1
	set("State", newState)
	set("ModeId", if mode then mode.id else "")
	set("ModeName", if mode then mode.name else "")
	set("ModeIcon", if mode then mode.icon else "")
	set("ModeDescription", if mode then mode.description else "")
	set("MinPlayers", if mode then mode.minPlayers else 0)
	set("MaxPlayers", if mode then mode.maxPlayers else 0)
	set("EndsAt", if seconds then workspace:GetServerTimeNow() + seconds else 0)
	if newState ~= STATE.Running then
		set("Status", "")
	end
end

-- ── helpers ───────────────────────────────────────────────────────────────

function ModeManager.announce(text: string)
	event:FireAllClients("pa", { text = text })
end

local function tell(p: Player, text: string)
	if p.Parent then
		event:FireClient(p, "tell", { text = text })
	end
end

-- tell the mode in sign-up that its list changed
local function signupChanged(mode: Mode?, list: { Player })
	local hook = mode and mode.onSignup
	if hook then
		local ok, err = pcall(hook, list)
		if not ok then
			warn("Mode " .. (mode :: Mode).id .. " onSignup failed:", err)
		end
	end
end

local function backToLobby(token: number)
	if token ~= phaseToken then
		return
	end
	if state == STATE.Signup then
		signupChanged(current, {})
	end
	for _, p in joined do
		setJoined(p, false)
	end
	joined = {}
	current = nil
	ctx = nil
	enter(STATE.Lobby)
	set("Joined", 0)
end

-- ── running a mode ────────────────────────────────────────────────────────

local function finish(c: Ctx, earned: { [Player]: number }, resultsText: string)
	local mode = c.mode
	if mode.stop then
		local ok, err = pcall(mode.stop :: any, c)
		if not ok then
			warn("Mode " .. mode.id .. " stop() failed:", err)
		end
	end
	c.janitor:cleanup()
	for _, p in joined do
		p:SetAttribute(ModeShared.PAUSE_EXTRAS, nil)
	end
	enter(STATE.Results, mode, ModeShared.RESULTS_SECONDS)
	set("Results", resultsText)
	for _, p in joined do
		if p.Parent then
			event:FireClient(p, "results", {
				name = mode.name,
				icon = mode.icon,
				text = resultsText,
				coins = earned[p] or 0,
			})
		end
	end
	local token = phaseToken
	task.delay(ModeShared.RESULTS_SECONDS, backToLobby, token)
end

local function makeCtx(mode: Mode, participants: { Player }): Ctx
	local janitor = Janitor.new()
	local earned: { [Player]: number } = {}
	local ended = false
	local c: Ctx
	c = {
		mode = mode,
		participants = participants,
		janitor = janitor,
		isParticipant = function(p: Player): boolean
			return table.find(c.participants, p) ~= nil
		end,
		award = function(p: Player, coins: number)
			local n = math.clamp(math.floor(tonumber(coins) or 0), 0, 1000)
			if n > 0 and p.Parent then
				earned[p] = (earned[p] or 0) + n
				Economy.add(p, n, mode.name)
			end
		end,
		endMode = function(resultsText: string?)
			if ended then
				return
			end
			ended = true
			-- deferred so a mode may call endMode from inside its own loops/threads
			task.defer(finish, c, earned, resultsText or "Afgelopen!")
		end,
		active = function(): boolean
			return not ended
		end,
		announce = ModeManager.announce,
		tell = tell,
		setStatus = function(text: string)
			if not ended then
				set("Status", text)
			end
		end,
	}
	return c
end

local function beginRunning(token: number)
	if token ~= phaseToken or state ~= STATE.Signup then
		return
	end
	local mode = current :: Mode
	local players = {}
	for _, p in joined do
		if p.Parent then
			table.insert(players, p)
		end
	end
	if #players < mode.minPlayers then
		ModeManager.announce(
			string.format(
				"Helaas, te weinig spelers voor %s (minstens %d). Volgende keer beter!",
				mode.name,
				mode.minPlayers
			)
		)
		backToLobby(phaseToken)
		return
	end
	joined = players
	for _, p in players do
		prepare(p, mode)
	end
	local c = makeCtx(mode, table.clone(players))
	ctx = c
	enter(STATE.Running, mode, nil)
	set("Joined", #players)
	ModeManager.announce("Aftrap! " .. mode.name .. " is begonnen. Veel plezier!")
	local maxDuration = mode.maxDuration or 300
	c.janitor:add(task.delay(maxDuration, function()
		c.endMode("De tijd is om!")
	end))
	c.janitor:add(task.spawn(function()
		local ok, err = pcall(mode.start, c)
		if not ok then
			warn("Mode " .. mode.id .. " start() failed:", err)
			c.endMode("Oeps, er ging iets mis met dit spel. Probeer het nog eens!")
		end
	end))
end

-- ── player actions ────────────────────────────────────────────────────────

function ModeManager.pick(p: Player?, id: string): (boolean, string?)
	if p and not Hosts.isHost(p) then
		return false, "Alleen de scheidsrechter kan een spel kiezen."
	end
	if state ~= STATE.Lobby then
		return false, "Er is al een spel bezig."
	end
	local mode = registry[id]
	if not mode then
		return false, "Dat spel bestaat niet."
	end
	current = mode
	joined = {}
	votes = {}
	publishVotes()
	set("Results", "")
	set("Joined", 0)
	enter(STATE.Signup, mode, ModeShared.SIGNUP_SECONDS)
	signupChanged(mode, joined)
	ModeManager.announce(
		string.format("Aandacht aub! Over %d seconden begint: %s!", ModeShared.SIGNUP_SECONDS, mode.name)
	)
	event:FireAllClients("invite", {
		id = mode.id,
		name = mode.name,
		icon = mode.icon,
		description = mode.description,
		minPlayers = mode.minPlayers,
		maxPlayers = mode.maxPlayers,
	})
	local token = phaseToken
	task.delay(ModeShared.SIGNUP_SECONDS, beginRunning, token)
	return true, nil
end

local function join(p: Player)
	if state ~= STATE.Signup or not current or table.find(joined, p) then
		return
	end
	if #joined >= current.maxPlayers then
		tell(p, "Helaas, het spel is vol!")
		return
	end
	table.insert(joined, p)
	setJoined(p, true)
	set("Joined", #joined)
	tell(p, "Je doet mee! Even wachten op de aftrap...")
	signupChanged(current, joined)
	-- everybody in: no need to wait for the full countdown
	if #joined >= #Players:GetPlayers() and #joined >= current.minPlayers then
		local remaining = (stateFolder:GetAttribute("EndsAt") :: number) - workspace:GetServerTimeNow()
		if remaining > 4 then
			local token = phaseToken + 1
			enter(STATE.Signup, current, 3) -- bumps phaseToken; the old timer becomes stale
			task.delay(3, beginRunning, token)
		end
	end
end

-- a participant leaves (opt-out or left the server)
local function drop(p: Player)
	local i = table.find(joined, p)
	if i then
		table.remove(joined, i)
	end
	setJoined(p, false)
	if state == STATE.Signup then
		set("Joined", #joined)
		signupChanged(current, joined)
	elseif state == STATE.Running and ctx then
		local c = ctx
		local j = table.find(c.participants, p)
		if j then
			table.remove(c.participants, j)
			set("Joined", #c.participants)
			local hook = c.mode.onPlayerLeft
			if hook then
				local ok, err = pcall(hook, c, p)
				if not ok then
					warn("Mode " .. c.mode.id .. " onPlayerLeft failed:", err)
				end
			end
			if #c.participants == 0 then
				c.endMode("Iedereen is gestopt, dus het spel is afgelopen.")
			end
		end
		if p.Parent then
			p:SetAttribute(ModeShared.PAUSE_EXTRAS, nil)
		end
	end
end

function ModeManager.stop(p: Player?): boolean
	if p and not Hosts.isHost(p) then
		return false
	end
	if state == STATE.Signup then
		ModeManager.announce("De scheidsrechter heeft het spel afgeblazen.")
		backToLobby(phaseToken)
		return true
	elseif state == STATE.Running and ctx then
		ModeManager.announce("Fluitsignaal! De scheidsrechter heeft het spel beëindigd.")
		ctx.endMode("Afgefloten door de scheidsrechter.")
		return true
	end
	return false
end

local function onRequest(p: Player, action: any, arg: any)
	if type(action) ~= "string" then
		return
	end
	local now = os.clock()
	if now - (lastRequest[p] or 0) < 0.25 then
		return
	end
	lastRequest[p] = now
	if action == "pick" and type(arg) == "string" then
		local ok, why = ModeManager.pick(p, arg)
		if not ok and why then
			tell(p, why)
		end
	elseif action == "vote" and type(arg) == "string" then
		if state == STATE.Lobby and registry[arg] then
			votes[p] = arg
			publishVotes()
			tell(p, "Bedankt! De scheidsrechter ziet jouw stem.")
		end
	elseif action == "join" then
		join(p)
	elseif action == "leave" then
		if table.find(joined, p) then
			drop(p)
			tell(p, "Je doet niet meer mee.")
		end
	elseif action == "stop" then
		ModeManager.stop(p)
	elseif action == "signup" and state == STATE.Signup and current and current.onSignupRequest then
		local mode = current :: Mode
		local ok, err = pcall(mode.onSignupRequest :: any, p, arg, Hosts.isHost(p), joined)
		if not ok then
			warn("Mode " .. mode.id .. " onSignupRequest failed:", err)
		end
	end
end

-- ── registry ──────────────────────────────────────────────────────────────

function ModeManager.register(mode: Mode)
	assert(type(mode.id) == "string" and mode.id ~= "", "mode needs an id")
	assert(type(mode.start) == "function", "mode " .. mode.id .. " needs start(ctx)")
	assert(not registry[mode.id], "duplicate mode id " .. mode.id)
	mode.name = mode.name or mode.id
	mode.description = mode.description or ""
	mode.icon = mode.icon or "⚽"
	mode.minPlayers = math.max(1, mode.minPlayers or 1)
	mode.maxPlayers = math.max(mode.minPlayers, mode.maxPlayers or 30)
	registry[mode.id] = mode
	table.insert(ordered, mode)
	table.sort(ordered, function(a, b)
		local oa, ob = a.order or 100, b.order or 100
		if oa ~= ob then
			return oa < ob
		end
		return a.name < b.name
	end)
	if stateFolder then
		publishCatalog()
	end
end

function ModeManager.getState(): string
	return state
end

function ModeManager.Start()
	local f = Instance.new("Folder")
	f.Name = ModeShared.STATE_FOLDER
	stateFolder = f
	request = Remotes.event("ModeRequest")
	event = Remotes.event("ModeEvent")

	for _, child in script:GetChildren() do
		if not child:IsA("ModuleScript") then
			continue
		end
		local ok, mod = pcall(require, child)
		if
			ok
			and type(mod) == "table"
			and type((mod :: any).id) == "string"
			and type((mod :: any).start) == "function"
		then
			local regOk, err = pcall(ModeManager.register, mod :: any)
			if not regOk then
				warn("ModeManager: could not register " .. child.Name .. ": " .. tostring(err))
			end
		elseif not ok then
			warn("ModeManager: " .. child.Name .. " failed to load: " .. tostring(mod))
		end
	end
	publishCatalog()
	publishVotes()
	enter(STATE.Lobby)
	set("Joined", 0)
	set("Results", "")
	f.Parent = ReplicatedStorage

	request.OnServerEvent:Connect(onRequest)
	Players.PlayerRemoving:Connect(function(p)
		lastRequest[p] = nil
		if votes[p] then
			votes[p] = nil
			publishVotes()
		end
		if table.find(joined, p) then
			drop(p)
		end
	end)
end

return ModeManager
