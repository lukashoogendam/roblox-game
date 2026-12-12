--!strict
-- Creates (once) the RemoteEvents the game-mode framework and coin economy use, in ReplicatedStorage.ModeRemotes.
--   ModeRequest  client -> server: (action: string, arg: any)   pick / vote / join / leave / stop
--   ModeEvent    server -> client: (kind: string, data: table)  pa / invite / tell / results
--   CoinPopup    server -> client: (amount: number, reason: string)
--   PresentEvent server -> client: (kind: string, data: table)  Cadeautjesjacht effects (see Server.Presents)
--   KerstwinkelRequest  client -> server: ("buy", upgradeId) | ("rebirth")
--   ObbyEvent    server -> client: (kind: string, data: table)  SVC Obby checkpoint / finish / respawn (Server.Obby)
--   ObbyRequest  client -> server: ("leave" | "restart" | "hit")

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local ModeShared = require(ReplicatedStorage.Shared.ModeShared)

local Remotes = {}

local function folder(): Folder
	local f = ReplicatedStorage:FindFirstChild(ModeShared.REMOTES_FOLDER)
	if f and f:IsA("Folder") then
		return f
	end
	local nf = Instance.new("Folder")
	nf.Name = ModeShared.REMOTES_FOLDER
	nf.Parent = ReplicatedStorage
	return nf
end

function Remotes.event(name: string): RemoteEvent
	local f = folder()
	local e = f:FindFirstChild(name)
	if e and e:IsA("RemoteEvent") then
		return e
	end
	local ne = Instance.new("RemoteEvent")
	ne.Name = name
	ne.Parent = f
	return ne
end

return Remotes
