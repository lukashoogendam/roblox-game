--!strict
-- Constants shared by the game-mode framework on server and client.
-- Replicated state lives as attributes on ReplicatedStorage.ModeState (see the list below); remotes live in
-- ReplicatedStorage.ModeRemotes. Nothing secret is ever written to either.
--
-- ModeState attributes:
--   State        "Lobby" | "Inschrijven" | "Bezig" | "Uitslag"
--   ModeId, ModeName, ModeIcon, ModeDescription, MinPlayers, MaxPlayers   (current mode, "" in the lobby)
--   EndsAt       workspace:GetServerTimeNow() when the sign-up / results phase ends (0 = no countdown)
--   Joined       number of players signed up / playing
--   Status       live one-line status from the running mode
--   Results      results text of the last mode
--   Catalog      JSON list of { id, name, description, icon, minPlayers, maxPlayers }
--   Votes        JSON map modeId -> number of suggestions
-- Player attributes: IsHost (boolean), ModeJoined (boolean),
--   ModePauseExtras (boolean, see PAUSE_EXTRAS)

local ModeShared = {}

ModeShared.STATE = {
	Lobby = "Lobby",
	Signup = "Inschrijven",
	Running = "Bezig",
	Results = "Uitslag",
}

ModeShared.SIGNUP_SECONDS = 20
ModeShared.RESULTS_SECONDS = 12

ModeShared.STATE_FOLDER = "ModeState"
ModeShared.REMOTES_FOLDER = "ModeRemotes"
ModeShared.WHISTLE_NAME = "Scheidsrechtersfluitje"
-- player attribute a running mode sets on its participants to make the always-on extras leave them alone: no
-- vehicles (Server.Vehicles), no Obby launch pad (Server.Obby), no present pickups (Server.Presents)
ModeShared.PAUSE_EXTRAS = "ModePauseExtras"

ModeShared.COLORS = {
	red = Color3.fromRGB(200, 16, 46), -- SVC red #C8102E
	redDark = Color3.fromRGB(150, 10, 34),
	white = Color3.fromRGB(255, 255, 255),
	navy = Color3.fromRGB(20, 28, 56),
	navyLight = Color3.fromRGB(38, 50, 92),
	gold = Color3.fromRGB(255, 200, 60),
	green = Color3.fromRGB(46, 160, 80),
	grey = Color3.fromRGB(120, 124, 138),
	paper = Color3.fromRGB(250, 248, 240),
	ink = Color3.fromRGB(30, 30, 40),
}

export type CatalogEntry = {
	id: string,
	name: string,
	description: string,
	icon: string,
	minPlayers: number,
	maxPlayers: number,
}

-- "1-12 spelers" / "2 spelers" / "1 speler"
function ModeShared.playersText(minP: number, maxP: number): string
	if minP == maxP then
		return string.format("%d %s", minP, if minP == 1 then "speler" else "spelers")
	end
	return string.format("%d-%d spelers", minP, maxP)
end

-- seconds -> "0:07"
function ModeShared.clock(seconds: number): string
	local s = math.max(0, math.ceil(seconds))
	return string.format("%d:%02d", s // 60, s % 60)
end

-- true when the icon is an image asset rather than an emoji / text
function ModeShared.isImage(icon: string): boolean
	return string.sub(icon, 1, 13) == "rbxassetid://" or string.sub(icon, 1, 11) == "rbxasset://"
end

return ModeShared
