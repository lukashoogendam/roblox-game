--!strict
-- Client entry point: cosmetic effects, driving and the gift safe for the local player.

local Driving = require(script.Driving)
local GiftSafe = require(script.GiftSafe)
local Snowfall = require(script.Snowfall)
local CoinHud = require(script.CoinHud)
local ModeUI = require(script.ModeUI)

Snowfall.Start()
Driving.Start()
GiftSafe.Start()
CoinHud.Start()
ModeUI.Start()
