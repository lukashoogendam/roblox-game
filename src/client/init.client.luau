--!strict
-- Client entry point: cosmetic effects, driving, the gift safe, game-mode UI (Penalties, Verstoppertje,
-- Voetbal) and the SVC Obby for the local player.

local Driving = require(script.Driving)
local GiftSafe = require(script.GiftSafe)
local Snowfall = require(script.Snowfall)
local CoinHud = require(script.CoinHud)
local ModeUI = require(script.ModeUI)
local Penalties = require(script.Penalties)
local Presents = require(script.Presents)
local Kerstwinkel = require(script.Kerstwinkel)
local Obby = require(script.Obby)
local Verstoppertje = require(script.Verstoppertje)
local Voetbal = require(script.Voetbal)

Snowfall.Start()
Driving.Start()
GiftSafe.Start()
CoinHud.Start()
ModeUI.Start()
Penalties.Start()
Presents.Start()
Kerstwinkel.Start()
Obby.Start()
Verstoppertje.Start()
Voetbal.Start()
