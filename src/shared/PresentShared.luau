--!strict
-- Constants for "Cadeautjesjacht", the always-on present-collecting game, shared by server and client.
--
-- Loop: walk around the park picking up presents (each pays its coins at once and goes into your Kerstzak),
-- carry the full sack to the delivery spot under the Christmas tree for a delivery bonus of the same value,
-- and spend SVC-munten in the Kerstwinkel on upgrades. The server owns every present and every payout.
--
-- Player attributes (set by the server, read by the client):
--   KerstzakAantal, KerstzakMax, KerstzakWaarde     presents in the sack, capacity, coin value of the contents
--   Upg_zak, Upg_snel, Upg_magneet, Upg_rendier      upgrade levels (0 = not bought)
--   Kerststerren                                     rebirths; each makes every present worth more
--   KerstwinkelGeladen                               true once the saved upgrades are loaded
-- Present models are tagged PRESENT_TAG and carry the attribute Tier.

local PresentShared = {}

PresentShared.PRESENT_TAG = "Cadeautje"
PresentShared.PRESENT_FOLDER = "Cadeautjes"
PresentShared.SHOP_NAME = "Kerstwinkel" -- Workspace.ClubMap.Kerstwinkel (built by Build.Kerstwinkel)
PresentShared.DELIVERY_NAME = "Bezorgplek" -- Workspace.ClubMap.Bezorgplek.Zone
PresentShared.PROMPT_POINT = "PromptPoint"
PresentShared.EVENT = "PresentEvent" -- server -> client: (kind, data)
PresentShared.REQUEST = "KerstwinkelRequest" -- client -> server: ("buy", upgradeId) | ("rebirth")

PresentShared.SHOP_RANGE = 22 -- studs: the shop window closes when you walk further away

export type Tier = {
	id: string,
	name: string,
	value: number, -- coins at pickup (and again as delivery bonus)
	weight: number, -- relative spawn chance
	color: Color3,
}

PresentShared.TIERS = {
	{ id = "klein", name = "Cadeautje", value = 2, weight = 86, color = Color3.fromRGB(230, 40, 50) },
	{ id = "goud", name = "Gouden cadeau", value = 10, weight = 12.5, color = Color3.fromRGB(255, 200, 60) },
	{ id = "pakket", name = "SVC-kerstpakket", value = 60, weight = 1.5, color = Color3.fromRGB(200, 16, 46) },
} :: { Tier }

function PresentShared.tier(id: string): Tier?
	for _, t in PresentShared.TIERS do
		if t.id == id then
			return t
		end
	end
	return nil
end

-- every Kerstster (rebirth) makes presents 50% more valuable
function PresentShared.multiplier(stars: number): number
	return 1 + 0.5 * math.max(0, stars)
end

function PresentShared.presentValue(tierValue: number, stars: number): number
	return math.max(1, math.floor(tierValue * PresentShared.multiplier(stars) + 0.5))
end

-- ── upgrades ──────────────────────────────────────────────────────────────

export type Upgrade = {
	id: string,
	name: string,
	icon: string,
	description: string,
	max: number,
	basePrice: number,
	growth: number,
	effect: (level: number) -> string, -- short kid-friendly text of what this level gives
}

PresentShared.BASE_SACK = 10
PresentShared.BASE_SPEED = 16
PresentShared.BASE_PICKUP = 5 -- studs from the character's centre

function PresentShared.sackSize(level: number): number
	return PresentShared.BASE_SACK + 5 * level
end

function PresentShared.walkSpeed(level: number): number
	return math.min(25, PresentShared.BASE_SPEED + 1.5 * level)
end

function PresentShared.pickupRadius(level: number): number
	return PresentShared.BASE_PICKUP + 3 * level
end

-- reindeer: fetches the nearest present within `radius` of you every `interval` seconds (level 0 = no pet)
function PresentShared.petRadius(level: number): number
	return if level <= 0 then 0 else 20 + 6 * level
end

function PresentShared.petInterval(level: number): number
	return if level <= 0 then math.huge else math.max(1.2, 3.6 - 0.5 * (level - 1))
end

PresentShared.UPGRADES = {
	{
		id = "zak",
		name = "Grotere Kerstzak",
		icon = "🎒",
		description = "Er passen meer cadeautjes in je zak.",
		max = 12,
		basePrice = 60,
		growth = 1.55,
		effect = function(l: number): string
			return PresentShared.sackSize(l) .. " cadeautjes"
		end,
	},
	{
		id = "magneet",
		name = "Cadeaumagneet",
		icon = "🧲",
		description = "Pak cadeautjes van verder weg.",
		max = 8,
		basePrice = 80,
		growth = 1.6,
		effect = function(l: number): string
			return string.format("%d meter", math.floor(PresentShared.pickupRadius(l) / 3 + 0.5))
		end,
	},
	{
		id = "snel",
		name = "Snelle Sneeuwschoenen",
		icon = "👟",
		description = "Ren sneller over het sportpark.",
		max = 6,
		basePrice = 100,
		growth = 1.7,
		effect = function(l: number): string
			return string.format("snelheid %d", math.floor(PresentShared.walkSpeed(l) + 0.5))
		end,
	},
	{
		id = "rendier",
		name = "Rendier Rudolf",
		icon = "🦌",
		description = "Een rendiertje dat cadeautjes voor je ophaalt!",
		max = 5,
		basePrice = 600,
		growth = 1.8,
		effect = function(l: number): string
			if l <= 0 then
				return "nog geen rendier"
			end
			return string.format("haalt elke %.1f s een cadeautje", PresentShared.petInterval(l))
		end,
	},
} :: { Upgrade }

function PresentShared.upgrade(id: string): Upgrade?
	for _, u in PresentShared.UPGRADES do
		if u.id == id then
			return u
		end
	end
	return nil
end

-- price of buying the next level when you are at `level` (nil when maxed)
function PresentShared.price(u: Upgrade, level: number): number?
	if level >= u.max then
		return nil
	end
	local raw = u.basePrice * u.growth ^ level
	local step = if raw < 500 then 5 elseif raw < 5000 then 25 else 100
	return math.floor(raw / step + 0.5) * step
end

-- Kerstster (rebirth): costs coins, resets the four upgrades, and every present is worth 50% more for good
PresentShared.REBIRTH_BASE = 15000
PresentShared.MAX_STARS = 10

function PresentShared.rebirthPrice(stars: number): number?
	if stars >= PresentShared.MAX_STARS then
		return nil
	end
	return PresentShared.REBIRTH_BASE * (stars + 1)
end

return PresentShared
