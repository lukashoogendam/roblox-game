--!strict
-- Server entry point. The map is built at edit time (ServerStorage.Build); this makes its vehicles rideable
-- and runs the gift safe under the Christmas tree, game modes, the Dribbelparcours, the always-on
-- Cadeautjesjacht, the SVC Obby
-- and the race service (Race door Wassenaar: free practice pad, records board, race sessions).

local GiftSafe = require(script.GiftSafe)
local Vehicles = require(script.Vehicles)
local Economy = require(script.Economy)
local Hosts = require(script.Hosts)
local ModeManager = require(script.Modes)
local ModeHub = require(script.ModeHub)
local Upgrades = require(script.Upgrades)
local Presents = require(script.Presents)
local Obby = require(script.Obby)
local Dribbel = require(script.Dribbel)
local Race = require(script.Race)

Vehicles.Start()
GiftSafe.Start()
Economy.Start()
Hosts.Start()
ModeManager.Start()
ModeHub.Start()
Upgrades.Start()
Presents.Start()
Obby.Start()
Dribbel.Start()
Race.Start()
