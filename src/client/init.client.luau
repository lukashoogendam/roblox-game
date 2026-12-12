--!strict
-- Client entry point: cosmetic effects, driving, the gift safe and game-mode UI for the local player.

local Driving = require(script.Driving)
local GiftSafe = require(script.GiftSafe)
local Snowfall = require(script.Snowfall)
local CoinHud = require(script.CoinHud)
local ModeUI = require(script.ModeUI)
local Penalties = require(script.Penalties)

Snowfall.Start()
Driving.Start()
GiftSafe.Start()
CoinHud.Start()
ModeUI.Start()
Penalties.Start()
