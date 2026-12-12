--!strict
-- Server entry point. The map is built at edit time (ServerStorage.Build); this makes its vehicles rideable
-- and runs the gift safe under the Christmas tree.

local GiftSafe = require(script.GiftSafe)
local Vehicles = require(script.Vehicles)
local Economy = require(script.Economy)
local Hosts = require(script.Hosts)
local ModeManager = require(script.Modes)
local ModeHub = require(script.ModeHub)

Vehicles.Start()
GiftSafe.Start()
Economy.Start()
Hosts.Start()
ModeManager.Start()
ModeHub.Start()
