--!strict
-- Surrounding buildings from 3D BAG: real footprints (as oriented boxes), eave/ridge heights and
-- roof type. Slanted roofs become snowy gable roofs along the long axis; flat roofs get a snow slab.

local Geo = require(script.Parent.Geo)

local S = Geo.S
local C = Geo.COLORS
local part, wedge = Geo.part, Geo.wedge

local Houses = {}

export type BagBuilding = {
	id: string,
	year: number?,
	roof: string,
	hMin: number?,
	h50: number?,
	h70: number?,
	hMax: number?,
	pts: { Geo.Pt },
}

local BRICKS = {
	Color3.fromRGB(128, 64, 50),
	Color3.fromRGB(150, 82, 60),
	Color3.fromRGB(110, 58, 46),
	Color3.fromRGB(196, 170, 140),
	Color3.fromRGB(232, 228, 218),
	Color3.fromRGB(140, 100, 80),
}

local function hash(s: string): number
	local h = 0
	for i = 1, #s do
		h = (h * 31 + string.byte(s, i)) % 2147483647
	end
	return h
end

function Houses.Build(
	parent: Instance,
	buildings: { BagBuilding },
	skip: { [string]: boolean },
	radius: number
): { Geo.Box }
	local blockers: { Geo.Box } = {}
	local count = 0
	for _, bld in buildings do
		if skip[bld.id] then
			continue
		end
		local b = Geo.obb(bld.pts)
		if math.sqrt(b.cx ^ 2 + b.cy ^ 2) > radius or b.L < 2 then
			continue
		end
		count += 1
		local m = Geo.model(parent, "Building_" .. bld.id)
		m:SetAttribute("BagId", bld.id)
		if bld.year then
			m:SetAttribute("Year", bld.year)
		end
		local slanted = bld.roof == "slanted"
		local eave = if slanted then math.max(2.6, bld.hMin or 3) else math.max(2.6, bld.h70 or bld.h50 or 3)
		local ridge = if slanted then math.max(eave + 1.2, bld.hMax or eave + 3) else eave
		ridge = math.min(ridge, eave + b.W * 0.9) -- keep roofs plausible for narrow footprints
		local frame = Geo.boxCFrame(b, Geo.GROUND_Y)
		local wallColor = BRICKS[hash(bld.id) % #BRICKS + 1]
		local body = part(
			m,
			"Walls",
			Vector3.new(b.L * S, eave * S, b.W * S),
			frame * CFrame.new(0, eave * S / 2, 0),
			wallColor,
			Enum.Material.Brick
		)
		m.PrimaryPart = body
		-- a window band per storey on both long sides
		local storeys = math.max(1, math.floor(eave / 2.8))
		for st = 0, storeys - 1 do
			local y = st * 2.8 + 1.5
			for _, side in { -1, 1 } do
				local win = part(
					m,
					"Windows",
					Vector3.new(math.max(1, b.L - 1.6) * S, 1.2 * S, 0.2),
					frame * CFrame.new(0, y * S, side * (b.W / 2 * S + 0.05)),
					C.glass,
					Enum.Material.Glass
				)
				win.Reflectance = 0.15
				win.CanCollide = false
			end
		end
		if slanted then
			local rh = (ridge - eave) * S
			local half = (b.W / 2 + 0.35) * S
			local len = (b.L + 0.5) * S
			local roofBase = frame * CFrame.new(0, eave * S + rh / 2, 0)
			-- WedgePart: tall edge at its +Z (back) side, sloping down towards -Z
			wedge(
				m,
				"RoofA",
				Vector3.new(len, rh, half),
				roofBase * CFrame.new(0, 0, -half / 2),
				C.snow,
				Enum.Material.Snow
			)
			wedge(
				m,
				"RoofB",
				Vector3.new(len, rh, half),
				roofBase * CFrame.new(0, 0, half / 2) * CFrame.Angles(0, math.pi, 0),
				C.snow,
				Enum.Material.Snow
			)
		else
			part(
				m,
				"SnowRoof",
				Vector3.new(b.L * S + 0.6, 0.8, b.W * S + 0.6),
				frame * CFrame.new(0, eave * S + 0.4, 0),
				C.snow,
				Enum.Material.Snow
			)
		end
		table.insert(blockers, { cx = b.cx, cy = b.cy, L = b.L + 5, W = b.W + 5, a = b.a })
	end
	return blockers
end

return Houses
