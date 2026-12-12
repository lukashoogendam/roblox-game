--!strict
-- Pitch surroundings from the measured site survey (SiteData): floodlight masts, fences with gates and
-- openings, dugouts, technical areas, movable goals, the training pitch's ball-stop nets, paved strips
-- between pitches, the mini court and the long-jump pit.

local Geo = require(script.Parent.Geo)
local Props = require(script.Parent.Props)
local PropModels = require(script.Parent.PropModels)

local S = Geo.S
local C = Geo.COLORS
local part, folder = Geo.part, Geo.folder

export type Feature = { k: string, g: string, c: { Geo.Pt }, [string]: any }
export type Pitch = { model: Model, box: Geo.Box, main: boolean }

local Grounds = {}

-- pitch centres as the survey labels them (feature field `pitch`), matched to the built pitches
local SURVEY_PITCH: { [string]: Geo.Pt } = {
	Pitch1 = { -39.5, 16.6 },
	Pitch2 = { 3.3, -44.8 },
	Pitch3 = { 46.7, -113.6 },
	Pitch4 = { 79.9, 45.9 },
}
-- the second artificial pitch is the training pitch: slim LED masts, very tall ball-stop nets (photos)
local TRAINING = "Pitch2"
local NET_HEIGHT = 9
local NET_SIDE = 20 -- metres of net continuing along the ditch side
-- mesh fence + swing gate between the clubhouse NE end and the hedge: car park -> pitch side
local CARPARK_GATE: { Geo.Pt } = { { -45.6, 69.3 }, { -39.8, 65.7 } }
local GATE_WIDTH = 2.5
local HALFWAY_OPENING = 3 -- metres, gap in pitch railings at the halfway line
local MESH_GREEN = Color3.fromRGB(52, 78, 60)
local SAND = Color3.fromRGB(214, 190, 140)

local DEFAULT_BOARD_COLORS = {
	{ Color3.fromRGB(255, 255, 255), Color3.fromRGB(180, 30, 35) },
	{ Color3.fromRGB(20, 60, 140), Color3.fromRGB(255, 255, 255) },
	{ C.clubOrange, Color3.fromRGB(255, 255, 255) },
	{ Color3.fromRGB(30, 30, 30), Color3.fromRGB(255, 210, 60) },
	{ Color3.fromRGB(180, 30, 35), Color3.fromRGB(255, 255, 255) },
}

local function byKind(site: { Feature }, kind: string): { Feature }
	local out = {}
	for _, f in site do
		if f.k == kind then
			table.insert(out, f)
		end
	end
	return out
end

local function isClosed(f: Feature): boolean
	local a, b = f.c[1], f.c[#f.c]
	return #f.c > 3 and a[1] == b[1] and a[2] == b[2]
end

local function unit(dx: number, dy: number): (number, number)
	local l = math.sqrt(dx * dx + dy * dy)
	if l < 1e-6 then
		return 1, 0
	end
	return dx / l, dy / l
end

-- top of the ground in studs: pitch surfaces are 1 stud high and reach 2 m past the lines
local function groundAt(pitches: { Pitch }, x: number, y: number): number
	for _, p in pitches do
		if Geo.inBox(p.box, x, y, 2) then
			return Geo.GROUND_Y + 1
		end
	end
	return Geo.GROUND_Y
end

local function surveyPitch(pitches: { Pitch }, label: string?): Pitch?
	local c = label and SURVEY_PITCH[label]
	if not c then
		return nil
	end
	local best, bestD = nil, math.huge
	for _, p in pitches do
		local d = (p.box.cx - c[1]) ^ 2 + (p.box.cy - c[2]) ^ 2
		if d < bestD then
			best, bestD = p, d
		end
	end
	return if bestD < 15 ^ 2 then best else nil
end

local function nearestPitch(pitches: { Pitch }, x: number, y: number): Pitch
	local best, bestD = pitches[1], math.huge
	for _, p in pitches do
		local d = (p.box.cx - x) ^ 2 + (p.box.cy - y) ^ 2
		if d < bestD then
			best, bestD = p, d
		end
	end
	return best
end

-- unit normal of a feature's long axis (rot, degrees CCW from east) that points towards (tx, ty)
local function normalTowards(f: Feature, tx: number, ty: number): (number, number)
	local a = math.rad(f.rot or 0)
	local nx, ny = -math.sin(a), math.cos(a)
	local cx, cy = f.ctr[1], f.ctr[2]
	if (tx - cx) * nx + (ty - cy) * ny < 0 then
		return -nx, -ny
	end
	return nx, ny
end

local FACES: { [string]: Geo.Pt } = {
	N = { 0, 1 },
	NE = { 1, 1 },
	E = { 1, 0 },
	SE = { 1, -1 },
	S = { 0, -1 },
	SW = { -1, -1 },
	W = { -1, 0 },
	NW = { -1, 1 },
}

-- Fill a polygon with strips in a frame rotated by `ang` (radians CCW from east); slab from ground to `top` studs.
local function fillPoly(
	parent: Instance,
	name: string,
	pts: { Geo.Pt },
	ang: number,
	cell: number,
	top: number,
	color: Color3,
	material: Enum.Material
)
	local c, s = math.cos(ang), math.sin(ang)
	local loc = {}
	local umin, umax, vmin, vmax = math.huge, -math.huge, math.huge, -math.huge
	for _, p in pts do
		local u, v = p[1] * c + p[2] * s, -p[1] * s + p[2] * c
		table.insert(loc, { u, v })
		umin, umax, vmin, vmax = math.min(umin, u), math.max(umax, u), math.min(vmin, v), math.max(vmax, v)
	end
	for v = vmin + cell / 2, vmax, cell do
		local runStart: number? = nil
		local u = umin + cell / 4
		while u <= umax + cell do
			local inside = u <= umax and Geo.pointInPoly(u, v, loc)
			if inside and not runStart then
				runStart = u
			elseif not inside and runStart then
				local u0, w = runStart, u - runStart
				local uc = u0 + w / 2 - cell / 4
				local x, y = uc * c - v * s, uc * s + v * c
				part(
					parent,
					name,
					Vector3.new(w * S, top, cell * S),
					CFrame.new(Geo.toWorld(x, y, top / 2)) * CFrame.Angles(0, ang, 0),
					color,
					material
				)
				runStart = nil
			end
			u += cell / 2
		end
	end
end

-- Does a measured pitch-side fence run along most of this pitch? (else MapBuilder keeps its generic railing)
function Grounds.HasMeasuredFence(site: { Feature }, box: Geo.Box): boolean
	local fences = byKind(site, "fence")
	local hits, total = 0, 0
	local c, s = math.cos(box.a), math.sin(box.a)
	for _, side in { { 1, 0 }, { -1, 0 }, { 0, 1 }, { 0, -1 } } do
		for k = -2, 2 do
			local u = if side[1] ~= 0 then side[1] * (box.L / 2 + 2) else k * box.L / 5
			local v = if side[2] ~= 0 then side[2] * (box.W / 2 + 2) else k * box.W / 5
			local x, y = box.cx + u * c - v * s, box.cy + u * s + v * c
			total += 1
			for _, f in fences do
				local found = false
				for i = 1, #f.c - 1 do
					local a, b = f.c[i], f.c[i + 1]
					if Geo.distToSegment(x, y, a[1], a[2], b[1], b[2]) < 6 then
						found = true
						break
					end
				end
				if found then
					hits += 1
					break
				end
			end
		end
	end
	return hits >= total * 0.4
end

type Cut = { p: Geo.Pt, half: number, reach: number }
type Piece = { a: Geo.Pt, b: Geo.Pt, h: number, ring: Feature? }

-- Kept intervals of segment a-b after removing every cut within `reach` of the line.
local function keptPieces(a: Geo.Pt, b: Geo.Pt, cuts: { Cut }): { { Geo.Pt } }
	local dx, dy = b[1] - a[1], b[2] - a[2]
	local len = math.sqrt(dx * dx + dy * dy)
	local ux, uy = unit(dx, dy)
	local gaps = {}
	for _, cut in cuts do
		local rx, ry = cut.p[1] - a[1], cut.p[2] - a[2]
		local t = rx * ux + ry * uy
		local d = math.abs(-rx * uy + ry * ux)
		if d <= cut.reach and t > -cut.half and t < len + cut.half then
			table.insert(gaps, { t - cut.half, t + cut.half })
		end
	end
	table.sort(gaps, function(g1, g2)
		return g1[1] < g2[1]
	end)
	local out = {}
	local pos = 0
	local function keep(t0: number, t1: number)
		if t1 - t0 >= 0.3 then
			table.insert(out, { { a[1] + ux * t0, a[2] + uy * t0 }, { a[1] + ux * t1, a[2] + uy * t1 } })
		end
	end
	for _, g in gaps do
		if g[1] > pos then
			keep(pos, math.min(g[1], len))
		end
		pos = math.max(pos, g[2])
	end
	if pos < len then
		keep(pos, len)
	end
	return out
end

-- Where the halfway line of `box` crosses segment a-b (within 10 m outside the touchline), if it does.
local function halfwayCrossing(box: Geo.Box, a: Geo.Pt, b: Geo.Pt): Geo.Pt?
	local ua = Geo.toBoxLocal(box, a[1], a[2])
	local ub, vb = Geo.toBoxLocal(box, b[1], b[2])
	local _, va = Geo.toBoxLocal(box, a[1], a[2])
	if (ua > 0) == (ub > 0) then
		return nil
	end
	local t = ua / (ua - ub)
	local v = va + (vb - va) * t
	if math.abs(v) < box.W / 2 or math.abs(v) > box.W / 2 + 10 then
		return nil
	end
	return { a[1] + (b[1] - a[1]) * t, a[2] + (b[2] - a[2]) * t }
end

function Grounds.Build(parent: Instance, site: { Feature }, pitches: { Pitch }, opts: { [string]: any }): string
	local root = folder(parent, "PitchSurroundings")
	local counts: { [string]: number } = {}
	local function count(k: string)
		counts[k] = (counts[k] or 0) + 1
	end

	-- ── artificial turf out to the fence ring (BGT kunststof polygons of the pitches) ──
	for _, f in byKind(site, "synthetic_surface") do
		local b = Geo.obb(f.c)
		if b.L * b.W > 3000 then
			part(
				root,
				"TurfApron",
				Vector3.new(b.L * S, 0.95, b.W * S),
				Geo.boxCFrame(b, 0.475),
				C.turf,
				Enum.Material.Grass
			)
			count("turf")
		end
	end

	-- ── floodlights: 24 measured masts, heads aimed at their pitch ──
	local lights = folder(root, "Floodlights")
	for _, f in byKind(site, "floodlight_mast") do
		local x, y = f.c[1][1], f.c[1][2]
		local p = surveyPitch(pitches, f.pitch) or nearestPitch(pitches, x, y)
		local b = p.box
		-- aim at the point of the long centre line closest to the mast (kept off the goal ends)
		local u = math.clamp((Geo.toBoxLocal(b, x, y)), -b.L / 4, b.L / 4)
		local tx, ty = b.cx + u * math.cos(b.a), b.cy + u * math.sin(b.a)
		Props.Floodlight(lights, x, y, f.h or 17, tx - x, ty - y, if f.pitch == TRAINING then "led" else "double")
		count("masts")
	end

	-- ── corner flags: only with a stored mesh (the blocky map never had them) ──
	if PropModels.has("CornerFlag") then
		local flags = folder(root, "CornerFlags")
		for _, p in pitches do
			local b = p.box
			local c, s = math.cos(b.a), math.sin(b.a)
			for _, su in { -1, 1 } do
				for _, sv in { -1, 1 } do
					local u, v = su * b.L / 2, sv * b.W / 2
					local x, y = b.cx + u * c - v * s, b.cy + u * s + v * c
					local at = Props.facing(x, y, groundAt(pitches, x, y), b.cx - x, b.cy - y)
					PropModels.place(flags, "CornerFlag", at, { height = 1.5 * S, shadow = false })
					count("cornerFlags")
				end
			end
		end
	end

	-- ── dugouts + technical areas ──
	local dugouts = byKind(site, "dugout")
	local furniture = folder(root, "Dugouts")
	for _, f in dugouts do
		local face = FACES[f.faces or ""] or { 0, 1 }
		local nx, ny = normalTowards(f, f.ctr[1] + face[1] * 10, f.ctr[2] + face[2] * 10)
		local cf = Props.facing(f.ctr[1], f.ctr[2], groundAt(pitches, f.ctr[1], f.ctr[2]), nx, ny)
		Props.Dugout(furniture, cf, f.len or 6, if f.pitch == "Pitch4" then "grey" else "clear")
		count("dugouts")
	end
	for _, f in byKind(site, "technical_area") do
		local x, y = f.ctr[1], f.ctr[2]
		local top = groundAt(pitches, x, y) + 0.06
		local cf = CFrame.new(Geo.toWorld(x, y, top / 2)) * CFrame.Angles(0, math.rad(f.rot or 0), 0)
		local L, W = f.len or 7, f.w or 4
		part(furniture, "TechnicalArea", Vector3.new(L * S, top, W * S), cf, C.turf, Enum.Material.Grass).CanCollide =
			true
		for _, e in { { L, 0.1, 0, W / 2 }, { L, 0.1, 0, -W / 2 }, { 0.1, W, L / 2, 0 }, { 0.1, W, -L / 2, 0 } } do
			part(
				furniture,
				"TechnicalLine",
				Vector3.new(e[1] * S, 0.05, e[2] * S),
				cf * CFrame.new(e[3] * S, top / 2 + 0.02, e[4] * S),
				C.line
			).CanCollide =
				false
		end
	end

	-- ── fences: measured polylines, gaps at dugouts and at the halfway line ──
	local cuts: { Cut } = {}
	for _, f in dugouts do
		table.insert(cuts, { p = f.ctr, half = (f.len or 6) / 2 + 0.4, reach = 1.2 })
	end
	-- footbridges over the ditches lead somewhere: open any fence at either end of a deck
	-- (the survey shows few gates as gaps; a bridge ending at a closed rail traps players)
	for _, f in byKind(site, "bridge_deck") do
		local b = Geo.obb(f.c)
		local ux, uy = math.cos(b.a), math.sin(b.a)
		for _, sgn in { -1, 1 } do
			local ex, ey = b.cx + sgn * ux * (b.L / 2 + 1), b.cy + sgn * uy * (b.L / 2 + 1)
			table.insert(cuts, { p = { ex, ey }, half = b.W / 2 + 0.8, reach = 3 })
		end
	end
	local fenceFolder = folder(root, "Fences")
	local pieces: { Piece } = {}
	for _, f in byKind(site, "fence") do
		local h = f.h or 2
		local ring: Feature? = if isClosed(f) and h <= 1.3 then f else nil
		for i = 1, #f.c - 1 do
			local a, b = f.c[i], f.c[i + 1]
			local segCuts = cuts
			if h <= 1.3 then
				segCuts = table.clone(cuts)
				for _, p in pitches do
					local x = halfwayCrossing(p.box, a, b)
					if x then
						table.insert(segCuts, { p = x, half = HALFWAY_OPENING / 2, reach = 0.5 })
					end
				end
			end
			for _, pc in keptPieces(a, b, segCuts) do
				Props.FenceRun(fenceFolder, pc[1], pc[2], h, Geo.GROUND_Y, if h > 1.3 then MESH_GREEN else nil)
				table.insert(pieces, { a = pc[1], b = pc[2], h = h, ring = ring })
			end
		end
		count("fences")
	end
	-- gate posts on the measured openings
	for _, f in byKind(site, "gate_or_opening") do
		for _, p in { f.c[1], f.c[#f.c] } do
			Props.post(fenceFolder, "GatePost", p[1], p[2], 2.1, 0.14, Props.GALVANISED)
		end
		count("openings")
	end
	-- car park -> pitch side: 2 m galvanised mesh with an open 2.5 m swing gate and a round sign
	do
		local a, b = CARPARK_GATE[1], CARPARK_GATE[2]
		local ux, uy = unit(b[1] - a[1], b[2] - a[2])
		local len = math.sqrt((b[1] - a[1]) ^ 2 + (b[2] - a[2]) ^ 2)
		local g0 = (len - GATE_WIDTH) / 2
		local p0 = { a[1] + ux * g0, a[2] + uy * g0 }
		local p1 = { a[1] + ux * (g0 + GATE_WIDTH), a[2] + uy * (g0 + GATE_WIDTH) }
		local gate = folder(fenceFolder, "CarParkGate")
		Props.FenceRun(gate, a, p0, 2, Geo.GROUND_Y)
		Props.FenceRun(gate, p1, b, 2, Geo.GROUND_Y)
		for _, p in { p0, p1 } do
			Props.post(gate, "GatePost", p[1], p[2], 2.1, 0.12, Props.GALVANISED)
		end
		-- leaf hinged on p1, swung open ~80 degrees towards the pitch side (away from the car park)
		local nx, ny = uy, -ux -- right-hand normal of a->b: points SE, to the pitch side
		local swing = math.rad(80)
		local dx, dy = -ux * math.cos(swing) + nx * math.sin(swing), -uy * math.cos(swing) + ny * math.sin(swing)
		local tip = { p1[1] + dx * (GATE_WIDTH - 0.1), p1[2] + dy * (GATE_WIDTH - 0.1) }
		local leaf = Props.span(
			gate,
			"GateLeaf",
			p1,
			tip,
			Geo.GROUND_Y,
			0.08,
			1.95,
			0.04,
			Props.GALVANISED,
			Enum.Material.DiamondPlate
		)
		leaf.Transparency = 0.5
		Props.span(gate, "GateFrame", p1, tip, Geo.GROUND_Y, 1.9, 2.0, 0.06, Props.GALVANISED, Enum.Material.Metal)
		Props.span(gate, "GateFrame", p1, tip, Geo.GROUND_Y, 0.05, 0.15, 0.06, Props.GALVANISED, Enum.Material.Metal)
		local mid = { (a[1] + p0[1]) / 2, (a[2] + p0[2]) / 2 }
		local sign = part(
			gate,
			"GateSign",
			Vector3.new(0.6 * S, 0.6 * S, 0.05 * S),
			Props.facing(mid[1], mid[2], 1.4 * S, -nx, -ny) * CFrame.new(0, 0, -0.05 * S),
			Color3.fromRGB(200, 30, 35)
		)
		sign.Shape = Enum.PartType.Cylinder
		sign.Size = Vector3.new(0.05 * S, 0.6 * S, 0.6 * S)
		sign.CFrame = sign.CFrame * CFrame.Angles(0, math.rad(90), 0)
		count("gates")
	end

	-- ── paved strips between parallel pitch fences (P1/P2 path, P2 dugout path) ──
	local strips = folder(root, "PavedStrips")
	local fences = byKind(site, "fence")
	for i, f in fences do
		if (f.h or 2) > 1.3 or not isClosed(f) then
			continue
		end
		for j, g in fences do
			if j == i then
				continue
			end
			for si = 1, #f.c - 1 do
				local a, b = f.c[si], f.c[si + 1]
				local ux, uy = unit(b[1] - a[1], b[2] - a[2])
				local len = math.sqrt((b[1] - a[1]) ^ 2 + (b[2] - a[2]) ^ 2)
				for sj = 1, #g.c - 1 do
					local c, d = g.c[sj], g.c[sj + 1]
					local vx, vy = unit(d[1] - c[1], d[2] - c[2])
					if math.abs(ux * vy - uy * vx) > 0.05 then
						continue
					end
					local off = -(c[1] - a[1]) * uy + (c[2] - a[2]) * ux
					if math.abs(off) > 4 or math.abs(off) < 1 then
						continue
					end
					-- only strips on the outside of this ring (not across the pitch)
					local mx, my = (a[1] + b[1]) / 2 - uy * off / 2, (a[2] + b[2]) / 2 + ux * off / 2
					if Geo.pointInPoly(mx, my, f.c) then
						continue
					end
					local t0 = math.max(
						0,
						math.min((c[1] - a[1]) * ux + (c[2] - a[2]) * uy, (d[1] - a[1]) * ux + (d[2] - a[2]) * uy)
					)
					local t1 = math.min(
						len,
						math.max((c[1] - a[1]) * ux + (c[2] - a[2]) * uy, (d[1] - a[1]) * ux + (d[2] - a[2]) * uy)
					)
					if t1 - t0 < 20 or (j < i and isClosed(g) and (g.h or 2) <= 1.3) then
						continue -- each ring pair once
					end
					local tm = (t0 + t1) / 2
					local cx, cy = a[1] + ux * tm - uy * off / 2, a[2] + uy * tm + ux * off / 2
					-- only the strips the survey shows as paths: the ones holding the dugouts
					local sbox = { cx = cx, cy = cy, L = t1 - t0, W = math.abs(off), a = math.atan2(uy, ux) }
					local used = false
					for _, dg in dugouts do
						used = used or Geo.inBox(sbox, dg.ctr[1], dg.ctr[2], 1)
					end
					if not used then
						continue
					end
					part(
						strips,
						"PavedPath",
						Vector3.new((t1 - t0) * S, 1.12, (math.abs(off) - 0.2) * S),
						CFrame.new(Geo.toWorld(cx, cy, 0.56)) * CFrame.Angles(0, math.atan2(uy, ux), 0),
						C.paving,
						Enum.Material.Pavement
					)
					count("strips")
				end
			end
		end
	end

	-- ── advertising boards on the main pitch's own railing (long sides, gaps kept clear) ──
	local main: Pitch? = nil
	for _, p in pitches do
		if p.main then
			main = p
		end
	end
	if main then
		local mb = main.box
		local boards = folder(main.model, "Boards")
		local texts: { string } = opts.boards
		local idx = 0
		for _, pc in pieces do
			local ring = pc.ring
			if not ring or not Geo.pointInPoly(mb.cx, mb.cy, ring.c) then
				continue
			end
			local ux, uy = unit(pc.b[1] - pc.a[1], pc.b[2] - pc.a[2])
			if math.abs(ux * math.sin(mb.a) - uy * math.cos(mb.a)) > 0.1 then
				continue -- short (goal) sides
			end
			local len = math.sqrt((pc.b[1] - pc.a[1]) ^ 2 + (pc.b[2] - pc.a[2]) ^ 2)
			local panel = 6
			local n = math.floor((len - 0.6) / panel)
			-- pitch side of the fence
			local nx, ny = -uy, ux
			if (mb.cx - pc.a[1]) * nx + (mb.cy - pc.a[2]) * ny < 0 then
				nx, ny = -nx, -ny
			end
			for k = 0, n - 1 do
				local t = (len - n * panel) / 2 + (k + 0.5) * panel
				local x, y = pc.a[1] + ux * t + nx * 0.2, pc.a[2] + uy * t + ny * 0.2
				idx += 1
				local colors = DEFAULT_BOARD_COLORS[(idx - 1) % #DEFAULT_BOARD_COLORS + 1]
				Props.Board(
					boards,
					Props.facing(x, y, groundAt(pitches, x, y), nx, ny),
					panel - 0.2,
					texts[(idx - 1) % #texts + 1],
					colors[1],
					colors[2]
				)
				count("boards")
			end
		end
	end

	-- ── movable goals (youth 5x2 m, spares) as photographed ──
	local goals = folder(root, "MobileGoals")
	for _, kind in { "small_goal", "spare_goal", "spare_goal_full", "goal_lying_flat" } do
		for _, f in byKind(site, kind) do
			local x, y = f.ctr[1], f.ctr[2]
			local p = nearestPitch(pitches, x, y)
			local nx, ny = normalTowards(f, p.box.cx, p.box.cy)
			local width = f.len or 5
			local height = f.h or 2
			local depth = if kind == "spare_goal_full" then 2 else math.min(f.w or 1.5, 1.5)
			-- f.ctr is the footprint centre: the goal line sits depth/2 towards the pitch
			local gx, gy = x + nx * depth / 2, y + ny * depth / 2
			-- level on the lower of goal line and back bar: a goal straddling the turf edge must not float
			local base = math.min(groundAt(pitches, gx, gy), groundAt(pitches, gx - nx * depth, gy - ny * depth))
			local cf = Props.facing(gx, gy, base, nx, ny)
			Props.MobileGoal(
				goals,
				cf,
				width,
				if kind == "spare_goal_full" then 2.44 else height,
				depth,
				kind == "goal_lying_flat"
			)
			count("goals")
		end
	end

	-- ── ball-stop nets: training pitch only (photos), along its NE end and part of the ditch side ──
	local training = surveyPitch(pitches, TRAINING)
	if training then
		local tb = training.box
		local ring: Feature? = nil
		for _, f in fences do
			if isClosed(f) and Geo.pointInPoly(tb.cx, tb.cy, f.c) then
				ring = f
			end
		end
		if ring then
			local pts = table.clone(ring.c)
			table.remove(pts) -- drop the closing duplicate
			-- the two ring corners beyond the NE end, and the ditch-side neighbour of the eastern one
			local endIdx = {}
			for i, p in pts do
				local u = Geo.toBoxLocal(tb, p[1], p[2])
				local ex = tb.cx + math.cos(tb.a) * (if u > 0 then 1 else -1)
				local ey = tb.cy + math.sin(tb.a) * (if u > 0 then 1 else -1)
				if math.abs(u) > tb.L / 2 and (ex + ey) > (tb.cx + tb.cy) then
					table.insert(endIdx, i)
				end
			end
			if #endIdx == 2 then
				local i1, i2 = endIdx[1], endIdx[2]
				local e, other = pts[i1], pts[i2]
				if other[2] < e[2] then
					i1, i2 = i2, i1
					e, other = other, e
				end
				local n = #pts
				local nb = pts[(i1 % n) + 1]
				if nb == other then
					nb = pts[((i1 - 2) % n) + 1]
				end
				local function out(p: Geo.Pt): Geo.Pt
					local ox, oy = unit(p[1] - tb.cx, p[2] - tb.cy)
					return { p[1] + ox * 0.6, p[2] + oy * 0.6 }
				end
				local nets = folder(root, "BallNets")
				local ce, co = out(e), out(other)
				Props.BallNet(nets, co, ce, NET_HEIGHT)
				local sx, sy = unit(nb[1] - e[1], nb[2] - e[2])
				Props.BallNet(nets, ce, { ce[1] + sx * NET_SIDE, ce[2] + sy * NET_SIDE }, NET_HEIGHT)
				count("ballNets")
			end
		end
	end

	-- ── mini court (asphalt, white lines, small goals) ──
	for _, f in byKind(site, "mini_court") do
		local court = Geo.model(root, "MiniCourt")
		local L, W = f.len or 17, f.w or 10
		local cf = CFrame.new(Geo.toWorld(f.ctr[1], f.ctr[2], 0.2)) * CFrame.Angles(0, math.rad(f.rot or 0), 0)
		part(court, "Asphalt", Vector3.new(L * S, 0.4, W * S), cf, C.asphalt, Enum.Material.Asphalt)
		local function line(x1: number, z1: number, x2: number, z2: number)
			Geo.strip(court, "Line", cf, x1, z1, x2, z2, 0.08, 0.05, 0.22, C.line)
		end
		local hl, hw = L / 2 - 0.3, W / 2 - 0.3
		line(-hl, -hw, hl, -hw)
		line(-hl, hw, hl, hw)
		line(-hl, -hw, -hl, hw)
		line(hl, -hw, hl, hw)
		line(0, -hw, 0, hw)
		for i = 0, 11 do
			local a1, a2 = i / 12 * math.pi * 2, (i + 1) / 12 * math.pi * 2
			line(math.cos(a1) * 1.5, math.sin(a1) * 1.5, math.cos(a2) * 1.5, math.sin(a2) * 1.5)
		end
		for _, side in { -1, 1 } do
			Props.MobileGoal(
				court,
				cf * CFrame.new(side * hl * S, 0.2, 0) * CFrame.Angles(0, math.rad(side * 90), 0),
				3,
				1,
				0.8
			)
		end
		count("courts")
	end

	-- ── long-jump pit: sand box + paved run-up at the P4 south corner ──
	for _, f in byKind(site, "unpaved") do
		if f.plus ~= "zand" then
			continue
		end
		local b = Geo.obb(f.c)
		local jump = folder(root, "LongJump")
		part(jump, "SandPit", Vector3.new(b.L * S, 0.5, b.W * S), Geo.boxCFrame(b, 0.25), SAND, Enum.Material.Sand)
		for _, g in byKind(site, "paved_open") do
			local inside = false
			for _, p in g.c do
				if (p[1] - b.cx) ^ 2 + (p[2] - b.cy) ^ 2 < 25 ^ 2 then
					inside = true
				end
			end
			if inside then
				fillPoly(jump, "RunUp", g.c, b.a, 0.6, 0.3, C.paving, Enum.Material.Pavement)
			end
		end
		count("jumpPits")
	end

	local parts = 0
	for _, d in root:GetDescendants() do
		if d:IsA("BasePart") then
			parts += 1
		end
	end
	local list = {}
	for k, v in counts do
		table.insert(list, k .. "=" .. v)
	end
	table.sort(list)
	return string.format("surroundings %d parts (%s)", parts, table.concat(list, " "))
end

return Grounds
