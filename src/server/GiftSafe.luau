--!strict
-- Gift safe under the Christmas tree (built by ServerStorage.Build.GiftSafe). The safe code and the gift card
-- code are read here, on the server only, from ServerStorage.Build.Personal (gitignored); they are never put in
-- ReplicatedStorage, attributes or anything else a client can read. A client sends a guess through the
-- ReplicatedStorage.GiftSafeRemote RemoteFunction; the server checks the player is allowed, rate-limits wrong
-- guesses, and only then returns the gift card code, to that player alone. Once a player has opened the safe,
-- asking again returns the card straight away (remembered for this server session only).

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local ServerStorage = game:GetService("ServerStorage")

local GiftSafe = {}

local MAX_WRONG = 5 -- wrong guesses in a row before a cooldown
local COOLDOWN = 30 -- seconds
local MIN_INTERVAL = 0.4 -- seconds between any two requests from one player
local MAX_DISTANCE = 30 -- studs: must be standing near the safe
local MAX_DIGITS = 10

local NOT_ALLOWED = "Deze kluis is alleen voor de kampioen!"
local WRONG = "Dat is niet de goede code. Probeer het nog eens!"

type Secrets = { safeCode: string, giftCardCode: string, giftCardTitle: string }
type PlayerState = { wrong: number, lockedUntil: number, lastRequest: number }

local states: { [number]: PlayerState } = {}
local opened: { [number]: boolean } = {} -- userIds that opened the safe this session
local allowedIds: { [number]: boolean } = {} -- from Personal.safeUserIds (gitignored)

local function loadSecrets(): Secrets
	local secrets: Secrets = { safeCode = "2512", giftCardCode = "XXXX-XXXX-XXXX-XXXX", giftCardTitle = "Cadeaukaart" }
	local build = ServerStorage:FindFirstChild("Build")
	local module = build and build:FindFirstChild("Personal")
	if not (module and module:IsA("ModuleScript")) then
		warn("GiftSafe: ServerStorage.Build.Personal is missing; using placeholder codes")
		return secrets
	end
	local ok, personal = pcall(require, module)
	if not ok or type(personal) ~= "table" then
		warn("GiftSafe: could not read Personal; using placeholder codes")
		return secrets
	end
	local code = personal.safeCode
	if type(code) == "number" then
		code = string.format("%d", code)
	end
	if type(code) == "string" then
		local digits = string.gsub(code, "%D", "")
		if #digits > 0 and #digits <= MAX_DIGITS then
			secrets.safeCode = digits
		else
			warn("GiftSafe: safeCode must be 1-" .. MAX_DIGITS .. " digits; using the placeholder")
		end
	end
	if type(personal.giftCardCode) == "string" and personal.giftCardCode ~= "" then
		secrets.giftCardCode = personal.giftCardCode
	end
	if type(personal.giftCardTitle) == "string" and personal.giftCardTitle ~= "" then
		secrets.giftCardTitle = personal.giftCardTitle
	end
	if type(personal.safeUserIds) == "table" then
		for _, id in personal.safeUserIds do
			if type(id) == "number" then
				allowedIds[id] = true
			end
		end
	end
	return secrets
end

local function isAllowed(player: Player): boolean
	if RunService:IsStudio() then
		return true -- testing in Studio
	end
	if allowedIds[player.UserId] then
		return true
	end
	return game.CreatorType == Enum.CreatorType.User and player.UserId == game.CreatorId
end

local function findSafe(): Model?
	local map = workspace:FindFirstChild("ClubMap")
	local safe = map and map:FindFirstChild("GiftSafe")
	return if safe and safe:IsA("Model") then safe else nil
end

local function nearSafe(player: Player, safe: Model?): boolean
	local char = player.Character
	local root = char and char:FindFirstChild("HumanoidRootPart")
	if not (safe and root and root:IsA("BasePart")) then
		return false
	end
	return (root.Position - safe:GetPivot().Position).Magnitude <= MAX_DISTANCE
end

local function stateOf(player: Player): PlayerState
	local s = states[player.UserId]
	if not s then
		s = { wrong = 0, lockedUntil = 0, lastRequest = 0 }
		states[player.UserId] = s
	end
	return s
end

function GiftSafe.Start()
	local secrets = loadSecrets()
	local safe = findSafe()
	if not safe then
		warn("GiftSafe: Workspace.ClubMap.GiftSafe not found (rebuild the map)")
	end

	local remote = Instance.new("RemoteFunction")
	remote.Name = "GiftSafeRemote"
	remote.Parent = ReplicatedStorage

	if safe then
		local body = safe:FindFirstChild("Body")
		local point = body and body:FindFirstChild("PromptPoint")
		local prompt = Instance.new("ProximityPrompt")
		prompt.Name = "GiftSafePrompt"
		prompt.ActionText = "Open kluis"
		prompt.ObjectText = "Kerstkluis"
		prompt.HoldDuration = 0
		prompt.MaxActivationDistance = 10
		prompt.RequiresLineOfSight = false
		prompt.KeyboardKeyCode = Enum.KeyCode.E
		prompt.GamepadKeyCode = Enum.KeyCode.ButtonX
		prompt.Parent = point or body or safe
	end

	local function card(): { [string]: any }
		return { ok = true, title = secrets.giftCardTitle, code = secrets.giftCardCode }
	end

	-- requests: ("status") -> { allowed, opened?, title?, code?, message? }
	--           ("guess", digits) -> { ok, title?, code?, message?, wait? }
	remote.OnServerInvoke = function(player: Player, action: unknown, guess: unknown): { [string]: any }
		if not isAllowed(player) then
			return { ok = false, allowed = false, message = NOT_ALLOWED }
		end
		local s = stateOf(player)
		local now = os.clock()
		if now - s.lastRequest < MIN_INTERVAL then
			return { ok = false, allowed = true, message = "Rustig aan!" }
		end
		s.lastRequest = now
		if action == "status" then
			if opened[player.UserId] then
				local result = card()
				result.allowed = true
				result.opened = true
				return result
			end
			return { ok = true, allowed = true, opened = false }
		elseif action ~= "guess" then
			return { ok = false, allowed = true, message = "?" }
		end
		if opened[player.UserId] then
			return card()
		end
		if now < s.lockedUntil then
			local wait = math.ceil(s.lockedUntil - now)
			return { ok = false, wait = wait, message = "Even wachten... nog " .. wait .. " seconden." }
		end
		if not nearSafe(player, safe) then
			return { ok = false, message = "Loop eerst naar de kluis!" }
		end
		if type(guess) ~= "string" or #guess > MAX_DIGITS or string.find(guess, "%D") then
			return { ok = false, message = WRONG }
		end
		if guess == secrets.safeCode then
			s.wrong = 0
			opened[player.UserId] = true
			return card()
		end
		s.wrong += 1
		if s.wrong >= MAX_WRONG then
			s.wrong = 0
			s.lockedUntil = now + COOLDOWN
			return {
				ok = false,
				wait = COOLDOWN,
				message = "Te vaak fout. Wacht " .. COOLDOWN .. " seconden en probeer het opnieuw.",
			}
		end
		return { ok = false, message = WRONG, triesLeft = MAX_WRONG - s.wrong }
	end

	-- states and `opened` are kept for the whole server session (a rejoin neither resets the cooldown nor
	-- asks for the code again); they hold one small entry per allowed player
end

return GiftSafe
