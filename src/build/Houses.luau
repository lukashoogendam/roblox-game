--!strict
-- Surrounding buildings from 3D BAG: real footprints (as oriented boxes; L, U and T shapes as a few boxes),
-- eave/ridge heights and roof type. Slanted roofs become snowy gable roofs along the long axis; flat roofs get a
-- snow slab.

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

-- shoelace area (metres^2) of a closed ring
local function ringArea(pts: { Geo.Pt }): number
	local a = 0
	for i = 1, #pts - 1 do
		a += pts[i][1] * pts[i + 1][2] - pts[i + 1][1] * pts[i][2]
	end
	return math.abs(a) / 2
end

-- the part of a closed ring on the side nx*x + ny*y <= c (Sutherland-Hodgman), closed again
local function clipRing(pts: { Geo.Pt }, nx: number, ny: number, c: number): { Geo.Pt }
	local out: { Geo.Pt } = {}
	for i = 1, #pts - 1 do
		local p, q = pts[i], pts[i + 1]
		local dp, dq = p[1] * nx + p[2] * ny - c, q[1] * nx + q[2] * ny - c
		if dp <= 0 then
			table.insert(out, p)
		end
		if (dp < 0 and dq > 0) or (dp > 0 and dq < 0) then
			local t = dp / (dp - dq)
			table.insert(out, { p[1] + (q[1] - p[1]) * t, p[2] + (q[2] - p[2]) * t })
		end
	end
	if #out > 0 then
		table.insert(out, out[1])
	end
	return out
end

local FILL_MIN = 0.75 -- a footprint filling less of its oriented box (L, U, T shapes) is split in two, up to twice

-- oriented boxes that follow the footprint: one for a near-rectangular footprint, else the box is cut across its
-- long axis and each half gets its own box (so the corner of a U-shaped building does not reach out over a road)
local function footprintBoxes(pts: { Geo.Pt }, depth: number): { Geo.Box }
	local b = Geo.obb(pts)
	if depth >= 2 or ringArea(pts) >= FILL_MIN * b.L * b.W then
		return { b }
	end
	local ux, uy = math.cos(b.a), math.sin(b.a)
	local c = b.cx * ux + b.cy * uy
	local boxes: { Geo.Box } = {}
	for _, side in { 1, -1 } do
		local half = clipRing(pts, ux * side, uy * side, c * side)
		if #half >= 4 and ringArea(half) > 4 then
			for _, hb in footprintBoxes(half, depth + 1) do
				table.insert(boxes, hb)
			end
		end
	end
	return if #boxes > 0 then boxes else { b }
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
		local whole = Geo.obb(bld.pts)
		if math.sqrt(whole.cx ^ 2 + whole.cy ^ 2) > radius or whole.L < 2 then
			continue
		end
		count += 1
		local m = Geo.model(parent, "Building_" .. bld.id)
		m:SetAttribute("BagId", bld.id)
		if bld.year then
			m:SetAttribute("Year", bld.year)
		end
		local slanted = bld.roof == "slanted"
		local wallColor = BRICKS[hash(bld.id) % #BRICKS + 1]
		for _, b in footprintBoxes(bld.pts, 0) do
			local eave = if slanted then math.max(2.6, bld.hMin or 3) else math.max(2.6, bld.h70 or bld.h50 or 3)
			local ridge = if slanted then math.max(eave + 1.2, bld.hMax or eave + 3) else eave
			ridge = math.min(ridge, eave + b.W * 0.9) -- keep roofs plausible for narrow footprints
			local frame = Geo.boxCFrame(b, Geo.GROUND_Y)
			local body = part(
				m,
				"Walls",
				Vector3.new(b.L * S, eave * S, b.W * S),
				frame * CFrame.new(0, eave * S / 2, 0),
				wallColor,
				Enum.Material.Brick
			)
			m.PrimaryPart = m.PrimaryPart or body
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
	end
	return blockers
end

return Houses
