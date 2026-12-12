--!strict
-- Server entry point. The map is built at edit time (ServerStorage.Build); this makes its vehicles rideable
-- and runs the gift safe under the Christmas tree.

local GiftSafe = require(script.GiftSafe)
local Vehicles = require(script.Vehicles)

Vehicles.Start()
GiftSafe.Start()
