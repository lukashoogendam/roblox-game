--!strict
-- Race track on the real roads: from the SVC '08 car park along Van Brienenlaan, Waalsdorperlaan and the
-- Leidsestraatweg onto the N44 Rijksstraatweg past Wassenaar and up the A44 motorway (RaceTrackData, generated
-- by tools/race_to_luau.py from OpenStreetMap + 3D BAG). Builds Workspace.ClubMap.RaceTrack:
--   Surface      every drivable road part (route, other carriageway, side roads, viaduct decks); a Persistent
--                Model so the road is always loaded on every client
--   Checkpoints  CP001.. invisible gates in driving order (LookVector = driving direction), CP001 = start line
--   Grid         Slot1..Slot8 start positions behind CP001
--   StartLine    chequered start gantry at CP001 + finish gantry at the last checkpoint (sprint)
--   Markings, Barriers, Lights, Signs, Buildings, Trees, Fietspaden, Viaducts: decoration
-- Snow ground and water along the corridor go into Terrain. Attributes on the model: IsLoop, Laps,
-- LengthStuds, TrackName.

local Geo = require(script.Parent.Geo)
local PropModels = require(script.Parent.PropModels)
local Data: any = require(script.Parent.RaceTrackData)

local S = Geo.S
local C = Geo.COLORS
local part, wedge, folder = Geo.part, Geo.wedge, Geo.folder

local RaceTrack = {}

local ROAD_TOP = 0.52 -- studs: route surface top, just over the club's own paving (0.34) and snow banks (0.47)
local SIDE_TOP = 0.46 -- other roads sit a hair lower so the route wins where they overlap
local THICK = 1.2
local LINE_Y = 0.05 -- markings float this far over the surface
local MAX_PART = 1800 -- studs: longest single part
local START_S = 52 -- metres from the track's first point (just past the market stall) to the start line
local CP_SPACING = 250 -- studs between checkpoints on straights
local CP_TURN = math.rad(22) -- extra checkpoint when the road has turned this much since the last one
local CORRIDOR = 200 -- metres of snowy ground either side of the route
local CLUB_HALF = 320 -- metres: the club map's own terrain square

local ASPHALT = Color3.fromRGB(58, 60, 64)
local ASPHALT_SIDE = Color3.fromRGB(66, 68, 72)
local CYCLE_RED = Color3.fromRGB(148, 62, 54)
local WHITE = Color3.fromRGB(240, 240, 236)
local ANWB_BLUE = Color3.fromRGB(0, 72, 150)
local RAIL = Color3.fromRGB(176, 180, 184)
local CONCRETE = Color3.fromRGB(170, 168, 162)
local NAVY = Color3.fromRGB(20, 28, 48)
local BRICKS = {
	Color3.fromRGB(128, 64, 50),
	Color3.fromRGB(150, 82, 60),
	Color3.fromRGB(110, 58, 46),
	Color3.fromRGB(196, 170, 140),
	Color3.fromRGB(232, 228, 218),
	Color3.fromRGB(140, 100, 80),
}

type RoutePt = {
	pos: Vector3, -- world, on the road surface
	x: number,
	y: number,
	w: number, -- studs
	lanes: number,
	kind: string,
	lit: boolean,
	oneway: boolean,
	s: number, -- studs from the start
}

local function hash(x: number, y: number, salt: number): number
	local v = math.sin(x * 12.9898 + y * 78.233 + salt * 37.719) * 43758.5453
	return v - math.floor(v)
end

local function deco(p: BasePart): BasePart
	p.CanCollide = false
	p.CanQuery = false
	p.CanTouch = false
	p.CastShadow = false
	return p
end

local function solid(p: BasePart): BasePart
	p.CanTouch = false
	return p
end

-- ── route geometry ────────────────────────────────────────────────────────

local function loadRoute(): { RoutePt }
	local pts: { RoutePt } = {}
	local s = 0
	for i, r in Data.route do
		local pos = Vector3.new(r[1] * S, ROAD_TOP + r[5] * S, -r[2] * S)
		if i > 1 then
			s += (pos - pts[i - 1].pos).Magnitude
		end
		table.insert(pts, {
			pos = pos,
			x = r[1],
			y = r[2],
			w = r[3] * S,
			lanes = r[4],
			kind = r[6],
			lit = r[7] == 1,
			oneway = r[8] == 1,
			s = s,
		})
	end
	return pts
end

-- position (on the surface), flat forward direction, segment index and width at distance s (studs)
local function sample(pts: { RoutePt }, s: number): (Vector3, Vector3, number, number)
	local lo, hi = 1, #pts - 1
	while lo < hi do
		local mid = (lo + hi + 1) // 2
		if pts[mid].s <= s then
			lo = mid
		else
			hi = mid - 1
		end
	end
	local a, b = pts[lo], pts[lo + 1]
	local t = math.clamp((s - a.s) / math.max(b.s - a.s, 1e-6), 0, 1)
	local d = b.pos - a.pos
	local flat = Vector3.new(d.X, 0, d.Z)
	return a.pos:Lerp(b.pos, t), flat.Unit, lo, a.w
end

-- frame of segment i: origin at its start on the surface, -Z along the road (pitched with the ramp), +X right
local function segFrame(pts: { RoutePt }, i: number): (CFrame, number)
	local a, b = pts[i].pos, pts[i + 1].pos
	return CFrame.lookAt(a, b), (b - a).Magnitude
end

local function turnAt(pts: { RoutePt }, i: number): number
	if i <= 1 or i >= #pts then
		return 0
	end
	local d1 = pts[i].pos - pts[i - 1].pos
	local d2 = pts[i + 1].pos - pts[i].pos
	local a1 = math.atan2(-d1.Z, d1.X)
	local a2 = math.atan2(-d2.Z, d2.X)
	return (a2 - a1 + math.pi) % (2 * math.pi) - math.pi
end

-- a flat strip along a frame's -Z from distance z0 to z1, lateral offset x (studs), split into parts <= MAX_PART
local function stripAlong(
	parent: Instance,
	name: string,
	frame: CFrame,
	z0: number,
	z1: number,
	x: number,
	width: number,
	height: number,
	yTop: number,
	color: Color3,
	material: Enum.Material
): { BasePart }
	local out = {}
	local len = z1 - z0
	local n = math.max(1, math.ceil(len / MAX_PART))
	for k = 0, n - 1 do
		local a = z0 + len * k / n
		local l = len / n
		local p = part(
			parent,
			name,
			Vector3.new(width, height, l),
			frame * CFrame.new(x, yTop - height / 2, -(a + l / 2)),
			color,
			material
		)
		table.insert(out, p)
	end
	return out
end

-- ── road surfaces ─────────────────────────────────────────────────────────

local function buildRouteSurface(surface: Instance, pts: { RoutePt }): number
	local count = 0
	for i = 1, #pts - 1 do
		local frame, len = segFrame(pts, i)
		local w = pts[i].w
		-- extend both ends by the outside-of-curve gap so the joints close
		local e0 = math.min(w / 2 * math.tan(math.abs(turnAt(pts, i)) / 2), 40)
		local e1 = math.min(w / 2 * math.tan(math.abs(turnAt(pts, i + 1)) / 2), 40)
		for _, p in stripAlong(surface, "Road", frame, -e0, len + e1, 0, w, THICK, 0, ASPHALT, Enum.Material.Asphalt) do
			solid(p)
			p:SetAttribute("RoadKind", pts[i].kind)
			count += 1
		end
	end
	return count
end

local function sideFrame(a: Vector3, b: Vector3): (CFrame, number)
	return CFrame.lookAt(a, b), (b - a).Magnitude
end

-- other roads: the opposite carriageway, slip roads, side streets (Surface), parallel cycle paths (Fietspaden),
-- viaducts over the route (deck in Surface, piers + parapets in Viaducts)
local function buildSideRoads(surface: Instance, cycle: Instance, viaducts: Instance, markings: Instance): number
	local count = 0
	for _, r in Data.side do
		local isCycle = r.k == "c"
		local w = r.w * S
		local hs: { number }? = r.h
		local top = if isCycle then SIDE_TOP - 0.08 else SIDE_TOP
		local world: { Vector3 } = {}
		for i, q in r.pts do
			local h = if hs then hs[i] * S else 0
			table.insert(world, Vector3.new(q[1] * S, top + h, -q[2] * S))
		end
		for i = 1, #world - 1 do
			local a, b = world[i], world[i + 1]
			if (b - a).Magnitude < 0.05 then
				continue
			end
			local frame, len = sideFrame(a, b)
			-- joint overlap like the route (small fixed extension; side roads are not raced on)
			local ext = math.min(w * 0.3, 6)
			local parent = if isCycle then cycle else surface
			for _, p in
				stripAlong(
					parent,
					if isCycle then "Fietspad" else "Road",
					frame,
					-ext,
					len + ext,
					0,
					w,
					if hs then 1.6 else THICK,
					0,
					if isCycle then CYCLE_RED else ASPHALT_SIDE,
					Enum.Material.Asphalt
				)
			do
				solid(p)
				count += 1
			end
			-- the other carriageway of the N44 / A44 gets its edge lines and lane dashes too
			if (r.k == "p" or r.k == "m") and r.w >= 7 and not hs then
				local laneW = (if r.k == "m" then 3.6 else 3.5) * S
				local lanes = if r.k == "m"
					then math.floor((r.w - 4.5) / 3.6 + 0.3)
					else math.floor((r.w - 1) / 3.5 + 0.3)
				local period = 12 * S
				for j = 1, lanes - 1 do
					local x = -w / 2 + 0.5 * S + j * laneW
					local z = 0
					while z + 3 * S < len do
						local d = part(
							markings,
							"Dash",
							Vector3.new(0.4, 0.06, 3 * S),
							frame * CFrame.new(x, LINE_Y - 0.03, -(z + 1.5 * S)),
							WHITE,
							Enum.Material.SmoothPlastic
						)
						deco(d)
						count += 1
						z += period
					end
				end
			end
			if (r.k == "p" or r.k == "m") and r.w >= 7 then
				for _, side in { -1, 1 } do
					for _, p in
						stripAlong(
							markings,
							"EdgeLine",
							frame,
							0,
							len,
							side * (w / 2 - 0.9),
							0.45,
							0.06,
							LINE_Y,
							WHITE,
							Enum.Material.SmoothPlastic
						)
					do
						deco(p)
						count += 1
					end
				end
			end
			if hs then
				-- viaduct: parapets on the deck, piers under it beside the route
				local ha, hb = hs[i], hs[i + 1]
				if ha > 5 and hb > 5 then
					for _, side in { -1, 1 } do
						local par = part(
							viaducts,
							"Parapet",
							Vector3.new(1.2, 3.5, len + 1),
							frame * CFrame.new(side * (w / 2 + 0.6), 1.75, -len / 2),
							CONCRETE,
							Enum.Material.Concrete
						)
						solid(par)
						count += 1
					end
				end
				local deck = 6.4
				if (ha >= deck) ~= (hb >= deck) then
					-- abutment where the deck meets the ramp
					local at = if ha >= deck then a else b
					local pier = part(
						viaducts,
						"Abutment",
						Vector3.new(w + 2.4, at.Y - 1.6, 5),
						CFrame.new(Vector3.new(at.X, (at.Y - 1.6) / 2, at.Z))
							* CFrame.lookAt(Vector3.zero, Vector3.new((b - a).X, 0, (b - a).Z)).Rotation,
						CONCRETE,
						Enum.Material.Concrete
					)
					solid(pier)
					count += 1
				elseif ha < deck and hb < deck and math.min(ha, hb) > 0.3 then
					-- snowy embankment under the ramp
					local fill = math.min(a.Y, b.Y) - 1.6
					local bank = part(
						viaducts,
						"Embankment",
						Vector3.new(w + 3, fill, len + 1),
						CFrame.new(Vector3.new((a.X + b.X) / 2, fill / 2, (a.Z + b.Z) / 2))
							* CFrame.lookAt(Vector3.zero, Vector3.new((b - a).X, 0, (b - a).Z)).Rotation,
						C.snow,
						Enum.Material.Snow
					)
					solid(bank)
					count += 1
				end
			end
		end
	end
	return count
end

-- ── markings ──────────────────────────────────────────────────────────────

-- lateral offsets (studs, + = right) of the lane dividers, the solid lines, and the hard-shoulder line
local function laneLayout(p: RoutePt): ({ number }, { number })
	local w = p.w
	local dashed, solidLines = {}, {}
	if p.kind == "r" then
		if not p.oneway then
			table.insert(dashed, 0)
		end
		return dashed, solidLines
	end
	local laneW = (if p.kind == "m" then 3.6 else 3.5) * S
	local left = -w / 2 + 0.5 * S
	for j = 1, p.lanes - 1 do
		table.insert(dashed, left + j * laneW)
	end
	table.insert(solidLines, -w / 2 + 0.35 * S)
	if p.kind == "m" then
		table.insert(solidLines, left + p.lanes * laneW) -- vluchtstrook (hard shoulder) line
	end
	table.insert(solidLines, w / 2 - 0.35 * S)
	return dashed, solidLines
end

local function buildMarkings(markings: Instance, pts: { RoutePt }): number
	local count = 0
	local DASH, GAP = 3 * S, 9 * S
	for i = 1, #pts - 1 do
		local frame, len = segFrame(pts, i)
		local p = pts[i]
		local dashed, solids = laneLayout(p)
		local lw = if p.kind == "m" then 0.15 * S else 0.12 * S
		for _, x in solids do
			for _, sp in
				stripAlong(markings, "Line", frame, 0, len, x, lw, 0.06, LINE_Y, WHITE, Enum.Material.SmoothPlastic)
			do
				deco(sp)
				count += 1
			end
		end
		if #dashed > 0 then
			-- dashes on a global rhythm so they run on across segment joints
			local period = DASH + GAP
			local first = math.ceil(p.s / period) * period
			local z = first - p.s
			while z < len do
				local z1 = math.min(z + DASH, len)
				if z1 - z > 0.5 then
					for _, x in dashed do
						local d = part(
							markings,
							"Dash",
							Vector3.new(lw, 0.06, z1 - z),
							frame * CFrame.new(x, LINE_Y - 0.03, -(z + z1) / 2),
							WHITE,
							Enum.Material.SmoothPlastic
						)
						deco(d)
						count += 1
					end
				end
				z += period
			end
		end
	end
	return count
end

-- ── roadside furniture ────────────────────────────────────────────────────

local function guardRail(parent: Instance, frame: CFrame, z0: number, z1: number, x: number): number
	local n = 0
	for _, p in stripAlong(parent, "GuardRail", frame, z0, z1, x, 0.5, 1.1, 2.6, RAIL, Enum.Material.Metal) do
		solid(p)
		n += 1
	end
	for _, p in stripAlong(parent, "RailPosts", frame, z0, z1, x + 0.3, 0.3, 1.6, 1.6, NAVY, Enum.Material.Metal) do
		deco(p)
		n += 1
	end
	return n
end

-- nearest route distance (studs, flat) and s there for a world point
local function projectWorld(pts: { RoutePt }, world: Vector3): (number, number)
	local p = Vector3.new(world.X, 0, world.Z)
	local best, bestS = math.huge, 0
	for i = 1, #pts - 1 do
		local a = Vector3.new(pts[i].pos.X, 0, pts[i].pos.Z)
		local b = Vector3.new(pts[i + 1].pos.X, 0, pts[i + 1].pos.Z)
		local ab = b - a
		local t = math.clamp((p - a):Dot(ab) / math.max(ab:Dot(ab), 1e-6), 0, 1)
		local d = (a + ab * t - p).Magnitude
		if d < best then
			best, bestS = d, pts[i].s + t * (pts[i + 1].s - pts[i].s)
		end
	end
	return best, bestS
end

-- the same for a map-metre point
local function project(pts: { RoutePt }, x: number, y: number): (number, number)
	return projectWorld(pts, Vector3.new(x * S, 0, -y * S))
end

-- true when a world point is off the route's asphalt by at least `margin` studs (barriers must not stand on it)
local function offRoute(pts: { RoutePt }, world: Vector3, margin: number): boolean
	local d, s = projectWorld(pts, world)
	local _, _, _, w = sample(pts, s)
	return d >= w / 2 + margin
end

-- pieces [t0, t1] (studs from a) of the line a -> c that stay off the route asphalt
local function clearRuns(pts: { RoutePt }, a: Vector3, c: Vector3, margin: number): { { number } }
	local len = (c - a).Magnitude
	local steps = math.max(1, math.ceil(len / 4))
	local runs = {}
	local start: number? = nil
	for k = 0, steps do
		local t = len * k / steps
		local clear = offRoute(pts, a:Lerp(c, k / steps), margin)
		if clear and not start then
			start = t
		elseif not clear and start then
			table.insert(runs, { start, math.max(start, t - len / steps) })
			start = nil
		end
	end
	if start then
		table.insert(runs, { start, len })
	end
	return runs
end

-- s-ranges (studs) where the crash barriers stop: side roads joining, and the turn onto a dual carriageway
local function railGaps(pts: { RoutePt }): { { number } }
	local gaps = {}
	for _, r in Data.side do
		if r.k == "c" or r.h then
			continue
		end
		for _, q in { r.pts[1], r.pts[#r.pts] } do
			local d, s = project(pts, q[1], q[2])
			if d < 20 * S then
				table.insert(gaps, { s - 30 * S, s + 30 * S })
			end
		end
	end
	for i = 2, #pts do
		if pts[i].kind ~= pts[i - 1].kind then
			table.insert(gaps, { pts[i].s - 20 * S, pts[i].s + 70 * S })
		end
	end
	return gaps
end

-- pieces [z0, z1] of segment i (distances from its start) outside the gaps
local function railRuns(pts: { RoutePt }, i: number, gaps: { { number } }): { { number } }
	local runs = { { pts[i].s, pts[i + 1].s } }
	for _, g in gaps do
		local nextRuns = {}
		for _, r in runs do
			if g[2] <= r[1] or g[1] >= r[2] then
				table.insert(nextRuns, r)
			else
				if g[1] > r[1] then
					table.insert(nextRuns, { r[1], g[1] })
				end
				if g[2] < r[2] then
					table.insert(nextRuns, { g[2], r[2] })
				end
			end
		end
		runs = nextRuns
	end
	local out = {}
	for _, r in runs do
		if r[2] - r[1] > 4 then
			table.insert(out, { r[1] - pts[i].s, r[2] - pts[i].s })
		end
	end
	return out
end

-- true when a world point stands on the asphalt of route segment j (rectangle of its width, ends padded)
local function onSegment(pts: { RoutePt }, j: number, world: Vector3): boolean
	if j < 1 or j >= #pts then
		return false
	end
	local frame, len = segFrame(pts, j)
	local l = frame:PointToObjectSpace(world)
	return math.abs(l.X) < pts[j].w / 2 + 0.6 and l.Z <= 3 and l.Z >= -len - 3
end

-- route rail of segment i at lateral x, run [z0, z1]: the pieces that do not stick into a wider neighbour's
-- asphalt where the road widens (slip lanes joining)
local function railPieces(pts: { RoutePt }, i: number, frame: CFrame, z0: number, z1: number, x: number): { { number } }
	local steps = math.max(1, math.ceil((z1 - z0) / 2))
	local out = {}
	local start: number? = nil
	for k = 0, steps do
		local z = z0 + (z1 - z0) * k / steps
		local w = frame * Vector3.new(x, 0, -z)
		local clear = not onSegment(pts, i - 1, w) and not onSegment(pts, i + 1, w)
		if clear and not start then
			start = z
		elseif not clear and start then
			table.insert(out, { start, z - (z1 - z0) / steps })
			start = nil
		end
	end
	if start then
		table.insert(out, { start, z1 })
	end
	return out
end

local function routeRail(
	barriers: Instance,
	pts: { RoutePt },
	i: number,
	frame: CFrame,
	z0: number,
	z1: number,
	x: number
): number
	local n = 0
	for _, piece in railPieces(pts, i, frame, z0, z1, x) do
		if piece[2] - piece[1] > 1 then
			n += guardRail(barriers, frame, piece[1], piece[2], x)
		end
	end
	return n
end

local function buildBarriers(barriers: Instance, pts: { RoutePt }): number
	local count = 0
	local gaps = railGaps(pts)
	-- crash barriers: median side of the dual carriageways, both sides on the motorway and on bridges
	for i = 1, #pts - 1 do
		local p = pts[i]
		local frame = segFrame(pts, i)
		local bridge = p.pos.Y > ROAD_TOP + 0.5 or pts[i + 1].pos.Y > ROAD_TOP + 0.5
		for _, run in railRuns(pts, i, if bridge then {} else gaps) do
			local z0, z1 = run[1], run[2]
			if p.oneway and p.kind ~= "r" then
				count += routeRail(barriers, pts, i, frame, z0, z1, -p.w / 2 - 1.5)
			end
			if p.kind == "m" or bridge then
				count += routeRail(barriers, pts, i, frame, z0, z1, p.w / 2 + 1.5)
				if bridge and not p.oneway then
					count += routeRail(barriers, pts, i, frame, z0, z1, -p.w / 2 - 1.5)
				end
			end
		end
	end
	-- low snow banks along both verges (ploughed off the road), open where side roads join
	for i = 1, #pts - 1 do
		local p = pts[i]
		if p.pos.Y > ROAD_TOP + 0.5 then
			continue
		end
		local frame = segFrame(pts, i)
		for _, run in railRuns(pts, i, gaps) do
			for _, side in { -1, 1 } do
				for _, b in
					stripAlong(
						barriers,
						"SnowBank",
						frame,
						run[1],
						run[2],
						side * (p.w / 2 + (if p.kind == "m" or (p.oneway and side < 0) then 3.2 else 1.6) * S),
						1.6 * S,
						0.9,
						0.5,
						C.snow,
						Enum.Material.Snow
					)
				do
					deco(b)
					count += 1
				end
			end
		end
	end
	-- OSM noise barriers and guard rails
	for _, b in Data.barriers do
		for i = 1, #b.pts - 1 do
			local a = Vector3.new(b.pts[i][1] * S, 0, -b.pts[i][2] * S)
			local c = Vector3.new(b.pts[i + 1][1] * S, 0, -b.pts[i + 1][2] * S)
			if (c - a).Magnitude < 0.5 then
				continue
			end
			local frame = CFrame.lookAt(a, c)
			-- OSM lines are drawn straight between nodes, so on a bend they can cut across the (wider) race
			-- asphalt: only build the pieces that stay off it
			for _, run in clearRuns(pts, a, c, 1.2) do
				local z0, z1 = run[1], run[2]
				local len = z1 - z0
				if len < 1 then
					continue
				end
				if b.k == "g" then
					count += guardRail(barriers, frame, z0, z1, 0)
				else
					local h = b.h * S
					local wall = part(
						barriers,
						"NoiseBarrier",
						Vector3.new(0.8, h, len + 0.8),
						frame * CFrame.new(0, h / 2, -(z0 + len / 2)),
						Color3.fromRGB(110, 84, 62),
						Enum.Material.WoodPlanks
					)
					solid(wall)
					local cap = part(
						barriers,
						"Snow",
						Vector3.new(1.2, 0.4, len + 0.8),
						frame * CFrame.new(0, h + 0.2, -(z0 + len / 2)),
						C.snow,
						Enum.Material.Snow
					)
					deco(cap)
					count += 2
				end
			end
		end
	end
	return count
end

local function lampAt(parent: Instance, pos: Vector3, towards: Vector3, h: number): number
	local at = CFrame.lookAt(pos, pos + towards)
	local m = PropModels.place(parent, "StreetLight", at, {
		height = h,
		shadow = false,
		fidelity = Enum.RenderFidelity.Performance,
		name = "StreetLight",
	})
	if m then
		return #m:GetDescendants()
	end
	local pole = part(
		parent,
		"LampPole",
		Vector3.new(0.6, h, 0.6),
		at * CFrame.new(0, h / 2, 0),
		Color3.fromRGB(150, 154, 158),
		Enum.Material.Metal
	)
	solid(pole)
	local arm = part(
		parent,
		"LampArm",
		Vector3.new(0.5, 0.5, 6),
		at * CFrame.new(0, h - 0.3, -3),
		Color3.fromRGB(150, 154, 158),
		Enum.Material.Metal
	)
	deco(arm)
	return 2
end

local function buildLights(lights: Instance, pts: { RoutePt }): number
	local count = 0
	local spacing = 50 * S
	local total = pts[#pts].s
	local s = 20 * S
	while s < total do
		local pos, fwd, i, w = sample(pts, s)
		local p = pts[i]
		if p.lit then
			local right = fwd:Cross(Vector3.yAxis)
			local side = if p.oneway and p.kind ~= "r" then -1 else 1 -- median on the dual carriageways
			local h = (if p.kind == "r" then 7 else 11) * S
			local foot = Vector3.new(pos.X, 0, pos.Z) + right * side * (w / 2 + (if p.kind == "r" then 1.2 else 3) * S)
			count += lampAt(lights, foot, -right * side, h)
		end
		s += spacing
	end
	return count
end

-- ── signs ─────────────────────────────────────────────────────────────────

local function signBoard(
	parent: Instance,
	at: CFrame,
	size: Vector2,
	color: Color3,
	text: string,
	textColor: Color3
): BasePart
	local board = part(parent, "Board", Vector3.new(size.X, size.Y, 0.4), at, color, Enum.Material.SmoothPlastic)
	solid(board)
	board.CanCollide = false
	local gui = Instance.new("SurfaceGui")
	gui.Face = Enum.NormalId.Front
	gui.SizingMode = Enum.SurfaceGuiSizingMode.PixelsPerStud
	gui.PixelsPerStud = 12
	gui.LightInfluence = 0.3
	gui.Parent = board
	local frame = Instance.new("Frame")
	frame.Size = UDim2.new(1, -16, 1, -16)
	frame.Position = UDim2.fromOffset(8, 8)
	frame.BackgroundTransparency = 1
	frame.Parent = gui
	local stroke = Instance.new("UIStroke")
	stroke.Color = textColor
	stroke.Thickness = 4
	stroke.Parent = frame
	local corner = Instance.new("UICorner")
	corner.CornerRadius = UDim.new(0, 10)
	corner.Parent = frame
	local label = Instance.new("TextLabel")
	label.Size = UDim2.new(1, -20, 1, -12)
	label.Position = UDim2.fromOffset(10, 6)
	label.BackgroundTransparency = 1
	label.Text = text
	label.TextScaled = true
	label.TextWrapped = true
	label.Font = Enum.Font.GothamBold
	label.TextColor3 = textColor
	label.Parent = frame
	return board
end

-- Dutch road number shields: A roads red/white, N roads yellow/black, S (city) routes white/black
local function shield(parent: Instance, at: CFrame, ref: string): BasePart
	local first = string.sub(ref, 1, 1)
	local bg = if first == "A"
		then Color3.fromRGB(200, 30, 30)
		elseif first == "N" then Color3.fromRGB(250, 200, 20)
		else Color3.fromRGB(245, 245, 245)
	local fg = if first == "A" then WHITE else Color3.fromRGB(10, 10, 10)
	return signBoard(parent, at, Vector2.new(5.5, 3.2), bg, ref, fg)
end

-- a sign on two posts beside the road (right side), face towards the oncoming drivers
local function roadsideSign(
	parent: Instance,
	pts: { RoutePt },
	s: number,
	lines: string,
	ref: string?,
	color: Color3?,
	textColor: Color3?
): number
	local pos, fwd, _, w = sample(pts, s)
	local right = fwd:Cross(Vector3.yAxis)
	local foot = Vector3.new(pos.X, 0, pos.Z) + right * (w / 2 + 3 * S)
	local face = CFrame.lookAt(foot, foot - fwd)
	local m = Geo.model(parent, "Sign")
	local bw, bh = 16, 8
	local y0 = 7
	for _, dx in { -bw / 3, bw / 3 } do
		local post = part(
			m,
			"Post",
			Vector3.new(0.5, y0 + bh, 0.5),
			face * CFrame.new(dx, (y0 + bh) / 2, 0.4),
			RAIL,
			Enum.Material.Metal
		)
		solid(post)
	end
	signBoard(
		m,
		face * CFrame.new(0, y0 + bh / 2, 0),
		Vector2.new(bw, bh),
		color or ANWB_BLUE,
		lines,
		textColor or WHITE
	)
	local n = 3
	if ref and ref ~= "" then
		shield(m, face * CFrame.new(0, y0 + bh + 2, -0.05), ref)
		n += 1
	end
	return n
end

-- an overhead gantry across the carriageway at s; returns its model and the beam frame
local function gantry(
	parent: Instance,
	pts: { RoutePt },
	s: number,
	name: string,
	beamH: number
): (Model, CFrame, number)
	local pos, fwd, _, w = sample(pts, s)
	local base = CFrame.lookAt(Vector3.new(pos.X, 0, pos.Z), Vector3.new(pos.X, 0, pos.Z) - fwd) -- faces drivers
	local span = w + 6 * S
	local m = Geo.model(parent, name)
	for _, side in { -1, 1 } do
		local post = part(
			m,
			"Post",
			Vector3.new(1.4, beamH + 2, 1.4),
			base * CFrame.new(side * span / 2, (beamH + 2) / 2, 0),
			RAIL,
			Enum.Material.Metal
		)
		solid(post)
	end
	local beam = part(
		m,
		"Beam",
		Vector3.new(span + 1.4, 1.6, 1.6),
		base * CFrame.new(0, beamH + 1.2, 0.8),
		RAIL,
		Enum.Material.Metal
	)
	deco(beam)
	return m, base, span
end

local function buildSigns(signs: Instance, pts: { RoutePt }): number
	local count = 0
	local total = pts[#pts].s
	local function ok(s: number): boolean
		return s > (START_S + 40) * S and s < total - 40 * S
	end
	-- exits with their real destinations: advance sign 300 m before + one at the exit
	for _, g in Data.signs do
		local s = g.s * S
		if g.junction then
			continue
		end
		if ok(s - 300 * S) then
			count += roadsideSign(signs, pts, s - 300 * S, g.text .. "\n300 m", g.ref)
		end
		if ok(s - 30 * S) then
			count += roadsideSign(signs, pts, s - 30 * S, g.text, g.ref)
		end
	end
	-- route shields where a numbered road starts, then every 2 km
	local lastRef, lastAt = "", -math.huge
	for _, st in Data.stretches do
		local s = st.s * S + 40 * S
		if st.ref ~= "" and (st.ref ~= lastRef or s - lastAt > 2000 * S) and ok(s) then
			local pos, fwd, _, w = sample(pts, s)
			local right = fwd:Cross(Vector3.yAxis)
			local foot = Vector3.new(pos.X, 0, pos.Z) + right * (w / 2 + 2.5 * S)
			local face = CFrame.lookAt(foot, foot - fwd)
			local post = part(signs, "ShieldPost", Vector3.new(0.4, 9, 0.4), face * CFrame.new(0, 4.5, 0.3), RAIL)
			solid(post)
			shield(signs, face * CFrame.new(0, 8, 0), st.ref)
			lastRef, lastAt = st.ref, s
			count += 2
		end
	end
	-- N44 shields every 2 km (the stretch list only marks where it starts)
	for _, st in Data.stretches do
		if st.ref == "N44" and st.name == "Rijksstraatweg" then
			local s = st.s * S + 2000 * S
			while ok(s) and s < (Data.stretches[#Data.stretches].s - 200) * S do
				local pos, fwd, _, w = sample(pts, s)
				local right = fwd:Cross(Vector3.yAxis)
				local foot = Vector3.new(pos.X, 0, pos.Z) + right * (w / 2 + 2.5 * S)
				local face = CFrame.lookAt(foot, foot - fwd)
				local post = part(signs, "ShieldPost", Vector3.new(0.4, 9, 0.4), face * CFrame.new(0, 4.5, 0.3), RAIL)
				solid(post)
				shield(signs, face * CFrame.new(0, 8, 0), "N44")
				count += 2
				s += 2000 * S
			end
		end
	end
	-- place-name board entering Wassenaar (just past the Wassenaar-Zuid interchange)
	local wassenaar: number? = nil
	for _, o in Data.overpasses do
		if o.name == "Zijdeweg" then
			wassenaar = math.max(wassenaar or 0, o.s)
		end
	end
	if wassenaar and ok((wassenaar + 120) * S) then
		count += roadsideSign(signs, pts, (wassenaar + 120) * S, "Wassenaar", nil)
	end
	-- motorway: "Autosnelweg" sign at the start of the A44, matrix gantries every 500 m, ANWB portal
	local a44: number? = nil
	for _, st in Data.stretches do
		if st.ref == "A44" then
			a44 = st.s * S
		end
	end
	if a44 then
		if ok(a44 + 20 * S) then
			count += roadsideSign(signs, pts, a44 + 20 * S, "AUTOSNELWEG\nA44", "A44")
		end
		local s = a44 + 250 * S
		local k = 0
		while ok(s) and s < total - 250 * S do
			k += 1
			local _, _, i = sample(pts, s)
			local p = pts[i]
			local m, base, span = gantry(signs, pts, s, "MatrixGantry", 7 * S)
			local laneW = 3.6 * S
			local left = p.w / 2 - 0.5 * S -- the gantry faces the drivers, so its local +X is the road's left
			for j = 1, p.lanes do
				local x = left - (j - 0.5) * laneW
				local box = part(
					m,
					"MSI",
					Vector3.new(6, 6, 1.2),
					base * CFrame.new(x, 7 * S - 2.2, 0),
					Color3.fromRGB(16, 16, 18),
					Enum.Material.SmoothPlastic
				)
				deco(box)
				local gui = Instance.new("SurfaceGui")
				gui.Face = Enum.NormalId.Front
				gui.SizingMode = Enum.SurfaceGuiSizingMode.PixelsPerStud
				gui.PixelsPerStud = 20
				gui.LightInfluence = 0
				gui.Parent = box
				local ring = Instance.new("TextLabel")
				ring.Size = UDim2.fromScale(0.8, 0.8)
				ring.Position = UDim2.fromScale(0.1, 0.1)
				ring.BackgroundTransparency = 1
				ring.Text = "100"
				ring.TextScaled = true
				ring.Font = Enum.Font.GothamBold
				ring.TextColor3 = WHITE
				ring.Parent = gui
				local rc = Instance.new("UICorner")
				rc.CornerRadius = UDim.new(1, 0)
				rc.Parent = ring
				local rs = Instance.new("UIStroke")
				rs.Color = Color3.fromRGB(230, 40, 40)
				rs.Thickness = 8
				rs.ApplyStrokeMode = Enum.ApplyStrokeMode.Border
				rs.Parent = ring
				count += 1
			end
			-- every other gantry carries the blue ANWB route board instead of only matrix signs
			if k % 2 == 0 or s > total - 800 * S then
				signBoard(
					m,
					base * CFrame.new(0, 7 * S + 7, -0.2),
					Vector2.new(math.min(span - 6, 40), 9),
					ANWB_BLUE,
					"A44  Leiden · Katwijk     Knp. Ommedijk  N434",
					WHITE
				)
				count += 1
			end
			count += 3
			s += 500 * S
		end
	end
	return count
end

-- ── start / finish ────────────────────────────────────────────────────────

local function chequer(parent: Instance, at: CFrame, size: Vector3, face: Enum.NormalId, cols: number, rows: number)
	local p = part(parent, "Chequer", size, at, WHITE, Enum.Material.SmoothPlastic)
	local gui = Instance.new("SurfaceGui")
	gui.Face = face
	gui.SizingMode = Enum.SurfaceGuiSizingMode.PixelsPerStud
	gui.PixelsPerStud = 8
	gui.LightInfluence = 0.5
	gui.Parent = p
	local grid = Instance.new("UIGridLayout")
	grid.CellPadding = UDim2.fromOffset(0, 0)
	grid.CellSize = UDim2.fromScale(1 / cols, 1 / rows)
	grid.SortOrder = Enum.SortOrder.LayoutOrder
	grid.Parent = gui
	for r = 1, rows do
		for c = 1, cols do
			local f = Instance.new("Frame")
			f.BorderSizePixel = 0
			f.LayoutOrder = (r - 1) * cols + c
			f.BackgroundColor3 = if (r + c) % 2 == 0 then Color3.new(0.05, 0.05, 0.05) else WHITE
			f.Parent = gui
		end
	end
	return p
end

local function startGantry(parent: Instance, pts: { RoutePt }, s: number, title: string): number
	local m, base, span = gantry(parent, pts, s, if title == "FINISH" then "FinishGantry" else "StartGantry", 6 * S)
	-- banner: chequered band + title (both faces)
	local banner =
		chequer(m, base * CFrame.new(0, 6 * S + 4.2, 0.8), Vector3.new(span, 3, 0.6), Enum.NormalId.Front, 24, 2)
	deco(banner)
	local textBoard = signBoard(
		m,
		base * CFrame.new(0, 6 * S + 9, 0.8),
		Vector2.new(math.min(span * 0.6, 40), 6),
		Color3.fromRGB(200, 16, 46),
		title,
		WHITE
	)
	deco(textBoard)
	-- chequered line painted across the road
	local pos, fwd, _, w = sample(pts, s)
	local line = chequer(
		m,
		CFrame.lookAt(pos, pos + fwd) * CFrame.new(0, LINE_Y - 0.03, 0),
		Vector3.new(w, 0.06, 2 * S),
		Enum.NormalId.Top,
		math.floor(w / 3),
		2
	)
	deco(line)
	return 7
end

-- ── checkpoints + grid ────────────────────────────────────────────────────

local function gate(parent: Instance, name: string, pos: Vector3, fwd: Vector3, w: number)
	local cp = Instance.new("Part")
	cp.Name = name
	cp.Anchored = true
	cp.CanCollide = false
	cp.CanTouch = false
	cp.CanQuery = false
	cp.CastShadow = false
	cp.Transparency = 1
	cp.Size = Vector3.new(w + 6, 30, 4)
	cp.CFrame = CFrame.lookAt(pos + Vector3.new(0, 15, 0), pos + Vector3.new(0, 15, 0) + fwd)
	cp.Parent = parent
	return cp
end

local function buildCheckpoints(model: Model, pts: { RoutePt }): (number, number, number)
	local cps = folder(model, "Checkpoints")
	local startS = START_S * S
	local finishS = pts[#pts].s - 15 * S
	local list = { startS }
	local s = startS
	local lastS = startS
	local _, lastFwd = sample(pts, startS)
	while true do
		s += 10
		if s >= finishS then
			break
		end
		local _, fwd = sample(pts, s)
		local turned = math.acos(math.clamp(fwd:Dot(lastFwd), -1, 1))
		if (s - lastS >= CP_SPACING) or (turned >= CP_TURN and s - lastS >= 120) then
			table.insert(list, s)
			lastS, lastFwd = s, fwd
		end
	end
	if #list > 1 and finishS - lastS < 80 then
		table.remove(list) -- keep the last gate clear of the finish
	end
	table.insert(list, finishS)
	for k, gs in list do
		local pos, fwd, _, w = sample(pts, gs)
		gate(cps, string.format("CP%03d", k), pos, fwd, w)
	end
	-- grid: 2 wide, staggered, behind the start line, facing the driving direction
	local grid = folder(model, "Grid")
	local marks = model:FindFirstChild("Markings") or folder(model, "Markings")
	for k = 1, 8 do
		local row = (k - 1) // 2
		local col = (k - 1) % 2 -- 0 = left, 1 = right
		local back = 22 + row * 26 + col * 13
		local pos, fwd, _, w = sample(pts, startS - back)
		local right = fwd:Cross(Vector3.yAxis)
		local at = pos + right * (if col == 0 then -1 else 1) * math.min(w / 4, 8)
		local slot = Instance.new("Part")
		slot.Name = "Slot" .. k
		slot.Anchored = true
		slot.CanCollide = false
		slot.CanTouch = false
		slot.CanQuery = false
		slot.CastShadow = false
		slot.Transparency = 1
		slot.Size = Vector3.new(6, 1, 11)
		slot.CFrame = CFrame.lookAt(at + Vector3.new(0, 0.5, 0), at + Vector3.new(0, 0.5, 0) + fwd)
		slot.Parent = grid
		-- painted grid box on the road
		local box = part(
			marks,
			"GridMark",
			Vector3.new(6.5, 0.06, 0.4),
			CFrame.lookAt(at, at + fwd) * CFrame.new(0, LINE_Y - 0.03, -5.5),
			WHITE,
			Enum.Material.SmoothPlastic
		)
		deco(box)
	end
	return #list, startS, finishS
end

-- ── buildings + trees ─────────────────────────────────────────────────────

local function buildBuildings(parent: Instance): number
	local count = 0
	for _, b in Data.buildings do
		local cx, cy, L, W, a, eave, ridge, roof = b[1], b[2], b[3], b[4], b[5], b[6], b[7], b[8]
		eave = math.max(2.6, eave)
		local frame = CFrame.new(cx * S, 0, -cy * S) * CFrame.Angles(0, a, 0)
		local color = BRICKS[math.floor(hash(cx, cy, 7) * #BRICKS) + 1]
		local m = Geo.model(parent, "Building")
		local walls = part(
			m,
			"Walls",
			Vector3.new(L * S, eave * S, W * S),
			frame * CFrame.new(0, eave * S / 2, 0),
			color,
			Enum.Material.Brick
		)
		solid(walls)
		count += 1
		if roof == "s" and ridge > eave + 0.8 then
			local rh = math.min(ridge - eave, W * 0.9) * S
			local half = (W / 2 + 0.3) * S
			local len = (L + 0.4) * S
			local roofBase = frame * CFrame.new(0, eave * S + rh / 2, 0)
			local ra = wedge(
				m,
				"RoofA",
				Vector3.new(len, rh, half),
				roofBase * CFrame.new(0, 0, -half / 2),
				C.snow,
				Enum.Material.Snow
			)
			local rb = wedge(
				m,
				"RoofB",
				Vector3.new(len, rh, half),
				roofBase * CFrame.new(0, 0, half / 2) * CFrame.Angles(0, math.pi, 0),
				C.snow,
				Enum.Material.Snow
			)
			solid(ra)
			solid(rb)
			count += 2
		else
			local top = part(
				m,
				"SnowRoof",
				Vector3.new(L * S + 0.6, 0.8, W * S + 0.6),
				frame * CFrame.new(0, eave * S + 0.4, 0),
				C.snow,
				Enum.Material.Snow
			)
			deco(top)
			count += 1
		end
	end
	return count
end

local function buildTrees(parent: Instance): number
	local count = 0
	for _, t in Data.trees do
		local x, y, conifer, close = t[1], t[2], t[3] == 1, t[4] == 1
		local prefix = if conifer then "TreeConifer" else "TreeBare"
		local variant = PropModels.pick(prefix, hash(x, y, 60), "Lite")
		local h = (if conifer then 9 else 10) + 6 * hash(x, y, 43)
		local at = CFrame.new(x * S, 0, -y * S) * CFrame.Angles(0, hash(x, y, 1) * math.pi * 2, 0)
		if variant then
			local m = PropModels.place(parent, variant, at, {
				height = h * S,
				collider = if close then "trunk" else nil, -- only trees a car can reach get a trunk collider
				sink = 0.4,
				shadow = false,
				fidelity = Enum.RenderFidelity.Performance,
			})
			if m then
				count += #m:GetChildren()
			end
		else
			-- blocky fallback: trunk + snowy cone-ish crown
			local trunk = part(
				parent,
				"Trunk",
				Vector3.new(1.5, h * S * 0.5, 1.5),
				at * CFrame.new(0, h * S * 0.25, 0),
				C.trunk,
				Enum.Material.Wood
			)
			solid(trunk)
			local crown = part(
				parent,
				"Crown",
				Vector3.new(h * 1.2, h * S * 0.6, h * 1.2),
				at * CFrame.new(0, h * S * 0.65, 0),
				if conifer then C.pine else C.snow,
				Enum.Material.Snow
			)
			deco(crown)
			count += 2
		end
	end
	return count
end

-- ── terrain: snow corridor + water ────────────────────────────────────────

local function buildTerrain(pts: { RoutePt }): string
	local terrain = workspace.Terrain
	local tile = 64 -- metres; the club square (±320) is a whole number of tiles
	local cells: { [number]: boolean } = {}
	local function key(i: number, j: number): number
		return (i + 2000) * 5000 + (j + 2000)
	end
	local reach = math.ceil(CORRIDOR / tile)
	for _, p in pts do
		local ci, cj = math.floor(p.x / tile), math.floor(p.y / tile)
		for di = -reach, reach do
			for dj = -reach, reach do
				local cxm, cym = (ci + di + 0.5) * tile, (cj + dj + 0.5) * tile
				if math.abs(cxm - p.x) <= CORRIDOR + tile / 2 and math.abs(cym - p.y) <= CORRIDOR + tile / 2 then
					cells[key(ci + di, cj + dj)] = true
				end
			end
		end
	end
	-- densify along long straights (points can be far apart)
	for i = 1, #pts - 1 do
		local a, b = pts[i], pts[i + 1]
		local L = math.sqrt((b.x - a.x) ^ 2 + (b.y - a.y) ^ 2)
		local n = math.floor(L / (tile / 2))
		for q = 1, n do
			local x = a.x + (b.x - a.x) * q / (n + 1)
			local y = a.y + (b.y - a.y) * q / (n + 1)
			local ci, cj = math.floor(x / tile), math.floor(y / tile)
			for di = -reach, reach do
				for dj = -reach, reach do
					cells[key(ci + di, cj + dj)] = true
				end
			end
		end
	end
	local function inClub(i: number, j: number): boolean
		local x0, y0 = i * tile, j * tile
		return x0 >= -CLUB_HALF and x0 + tile <= CLUB_HALF and y0 >= -CLUB_HALF and y0 + tile <= CLUB_HALF
	end
	local nTiles = 0
	for k in cells do
		local i, j = k // 5000 - 2000, k % 5000 - 2000
		if inClub(i, j) then
			continue
		end
		local centre = Vector3.new((i + 0.5) * tile * S, -10, -(j + 0.5) * tile * S)
		terrain:FillBlock(CFrame.new(centre), Vector3.new(tile * S, 16, tile * S), Enum.Material.Snow)
		nTiles += 1
	end
	local function corridor(x: number, y: number): boolean
		local i, j = math.floor(x / tile), math.floor(y / tile)
		return cells[key(i, j)] == true and not inClub(i, j)
	end
	-- water polygons, scanned in 3 m rows inside the corridor
	local cell = 3
	local runs = 0
	for _, poly in Data.water do
		local xmin, xmax, ymin, ymax = math.huge, -math.huge, math.huge, -math.huge
		for _, q in poly do
			xmin, xmax = math.min(xmin, q[1]), math.max(xmax, q[1])
			ymin, ymax = math.min(ymin, q[2]), math.max(ymax, q[2])
		end
		local y = ymin + cell / 2
		while y < ymax do
			local runStart: number? = nil
			local x = xmin
			while x <= xmax + cell do
				local wet = x <= xmax and corridor(x, y) and Geo.pointInPoly(x, y, poly)
				if wet and not runStart then
					runStart = x
				elseif not wet and runStart then
					local x0 = runStart
					local w = x - x0
					local centre = Vector3.new((x0 + w / 2 - cell / 2) * S, -4, -y * S)
					terrain:FillBlock(CFrame.new(centre), Vector3.new(w * S, 12, cell * S), Enum.Material.Air)
					terrain:FillBlock(
						CFrame.new(centre - Vector3.new(0, 2, 0)),
						Vector3.new(w * S, 8, cell * S),
						Enum.Material.Water
					)
					runStart = nil
					runs += 1
				end
				x += cell
			end
			y += cell
		end
	end
	-- canals and ditches as strips
	for _, wl in Data.waterLines do
		for i = 1, #wl.pts - 1 do
			local a, b = wl.pts[i], wl.pts[i + 1]
			if not corridor((a[1] + b[1]) / 2, (a[2] + b[2]) / 2) then
				continue
			end
			local pa = Vector3.new(a[1] * S, -4, -a[2] * S)
			local pb = Vector3.new(b[1] * S, -4, -b[2] * S)
			local len = (pb - pa).Magnitude
			if len < 0.5 then
				continue
			end
			local cf = CFrame.lookAt((pa + pb) / 2, pb)
			terrain:FillBlock(cf, Vector3.new(wl.w * S, 12, len + wl.w * S), Enum.Material.Air)
			terrain:FillBlock(cf - Vector3.new(0, 2, 0), Vector3.new(wl.w * S, 8, len + wl.w * S), Enum.Material.Water)
		end
	end
	return string.format("%d snow tiles, %d water runs", nTiles, runs)
end

-- warn about club-map houses whose walls stand on the race road (a misplaced footprint would block the track)
local function checkClubBuildings(root: Instance, surface: Instance): number
	local buildings = root:FindFirstChild("Buildings")
	if not buildings then
		return 0
	end
	local params = OverlapParams.new()
	params.FilterType = Enum.RaycastFilterType.Include
	params.FilterDescendantsInstances = { buildings }
	local found: { [Instance]: boolean } = {}
	for _, road in surface:GetChildren() do
		if not road:IsA("BasePart") or road.Position.Magnitude > CLUB_HALF * S * 1.5 then
			continue
		end
		-- a slab just above the road, a little narrower than it: only walls standing on the asphalt count
		local probe = CFrame.new(road.Position + Vector3.new(0, 3, 0)) * road.CFrame.Rotation
		local size = Vector3.new(math.max(road.Size.X - 3, 1), 2, road.Size.Z)
		for _, hit in workspace:GetPartBoundsInBox(probe, size, params) do
			local m = hit:FindFirstAncestorWhichIsA("Model")
			if m and m.Parent == buildings and hit.Name == "Walls" and not found[m] then
				found[m] = true
				warn("RaceTrack: " .. m.Name .. " stands on the race road")
			end
		end
	end
	local n = 0
	for _ in found do
		n += 1
	end
	-- the survey's single "poller" (removable post) in the middle of Waalsdorperlaan is down for the race
	local furniture = root:FindFirstChild("Site") and root.Site:FindFirstChild("Furniture")
	if furniture then
		local fparams = OverlapParams.new()
		fparams.FilterType = Enum.RaycastFilterType.Include
		fparams.FilterDescendantsInstances = { furniture }
		for _, road in surface:GetChildren() do
			if not road:IsA("BasePart") or road.Position.Magnitude > CLUB_HALF * S * 1.5 then
				continue
			end
			local probe = CFrame.new(road.Position + Vector3.new(0, 2, 0)) * road.CFrame.Rotation
			for _, hit in workspace:GetPartBoundsInBox(probe, Vector3.new(road.Size.X * 0.6, 2, road.Size.Z), fparams) do
				local m = hit:FindFirstAncestorWhichIsA("Model")
				if m and m.Name == "Bollard" and m.Parent == furniture then
					m:Destroy()
				end
			end
		end
	end
	return n
end

-- deepest sideways intrusion (studs) of part `hit` into the drivable width of `road`, between 0.3 and 8 studs over
-- its top (where a car body is); <= 0 when it stays off the road
local function intrusion(road: BasePart, hit: BasePart): (number, number)
	local top = road.CFrame * CFrame.new(0, road.Size.Y / 2, 0)
	local hw, hl = road.Size.X / 2, road.Size.Z / 2
	local size = hit.Size
	local nx = math.clamp(math.ceil(size.X / 1.5), 1, 24)
	local ny = math.clamp(math.ceil(size.Y / 1.5), 1, 12)
	local nz = math.clamp(math.ceil(size.Z / 1.5), 1, 24)
	local deepest, side = -math.huge, 1
	for ix = 0, nx do
		for iy = 0, ny do
			for iz = 0, nz do
				local lp = Vector3.new((ix / nx - 0.5) * size.X, (iy / ny - 0.5) * size.Y, (iz / nz - 0.5) * size.Z)
				local r = top:PointToObjectSpace(hit.CFrame:PointToWorldSpace(lp))
				if r.Y > 0.3 and r.Y < 8 and math.abs(r.Z) < hl then
					local depth = hw - math.abs(r.X)
					if depth > deepest then
						deepest, side = depth, if r.X >= 0 then 1 else -1
					end
				end
			end
		end
	end
	return deepest, side
end

-- club-map props (street lights, trees, bollards, hedges) whose colliders stand on the race asphalt: shift them
-- sideways off it, so nothing solid sits in the road (the club map's own kerb lines differ from the OSM widths)
local function clearClubProps(root: Instance, model: Model, surface: Instance): number
	local params = OverlapParams.new()
	params.FilterType = Enum.RaycastFilterType.Exclude
	local exclude: { Instance } = { model }
	local houses = root:FindFirstChild("Buildings")
	if houses then
		table.insert(exclude, houses) -- houses are reported by checkClubBuildings, never moved
	end
	params.FilterDescendantsInstances = exclude
	params.RespectCanCollide = true
	local moved: { [Instance]: boolean } = {}
	local n = 0
	for _ = 1, 3 do
		local again = false
		for _, road in surface:GetChildren() do
			if not road:IsA("BasePart") or road:GetAttribute("RoadKind") == nil then
				continue
			end
			local top = road.CFrame * CFrame.new(0, road.Size.Y / 2, 0)
			for _, hit in
				workspace:GetPartBoundsInBox(top * CFrame.new(0, 4.2, 0), road.Size + Vector3.new(0, 8, 0), params)
			do
				if hit:IsA("Terrain") or not hit:IsDescendantOf(root) then
					continue
				end
				local depth, side = intrusion(road, hit)
				if depth <= 0 then
					continue
				end
				-- move the whole prop: the outermost model under a folder, else the loose part
				local unit: PVInstance = hit
				local up = hit.Parent
				while up and up:IsA("Model") and up ~= root do
					unit = up
					up = up.Parent
				end
				unit:PivotTo(unit:GetPivot() + road.CFrame.RightVector * side * (depth + 1))
				if not moved[unit] then
					moved[unit] = true
					n += 1
				end
				again = true
			end
		end
		if not again then
			break
		end
	end
	return n
end

-- ── entry point ───────────────────────────────────────────────────────────

function RaceTrack.Build(root: Instance): string
	local started = os.clock()
	local old = root:FindFirstChild("RaceTrack")
	if old then
		old:Destroy()
	end
	local model = Instance.new("Model")
	model.Name = "RaceTrack"
	local pts = loadRoute()

	local terrainSummary = buildTerrain(pts)
	-- the drivable road is a Persistent model: a car at 200 studs/s can outrun streaming, and the raycast
	-- suspension needs the road under it on the driver's client, whatever has streamed in around it
	local surface = Instance.new("Model")
	surface.Name = "Surface"
	surface.ModelStreamingMode = Enum.ModelStreamingMode.Persistent
	surface.Parent = model
	local markings = folder(model, "Markings")
	local n = 0
	n += buildRouteSurface(surface, pts)
	n += buildSideRoads(surface, folder(model, "Fietspaden"), folder(model, "Viaducts"), markings)
	n += buildMarkings(markings, pts)
	n += buildBarriers(folder(model, "Barriers"), pts)
	n += buildLights(folder(model, "Lights"), pts)
	n += buildSigns(folder(model, "Signs"), pts)
	local nb = buildBuildings(folder(model, "Buildings"))
	local nt = buildTrees(folder(model, "Trees"))

	local nCP, startS, finishS = buildCheckpoints(model, pts)
	local startLine = folder(model, "StartLine")
	startGantry(startLine, pts, startS, "START")
	if not Data.isLoop then
		startGantry(startLine, pts, finishS, "FINISH")
	end

	model:SetAttribute("IsLoop", Data.isLoop == true)
	model:SetAttribute("Laps", Data.laps or 1)
	model:SetAttribute("LengthStuds", math.floor(finishS - startS))
	model:SetAttribute("TrackName", Data.name)
	model.Parent = root
	local blocked = checkClubBuildings(root, surface)
	local shifted = clearClubProps(root, model, surface)

	local parts = 0
	for _, d in model:GetDescendants() do
		if d:IsA("BasePart") then
			parts += 1
		end
	end
	return string.format(
		"RaceTrack '%s': %.0f m (%.0f studs, start->finish), %d checkpoints, %d parts (%d surface, %d road/deco, %d buildings, %d trees), %s, %d club houses on the road, %d props moved off it, %.1fs",
		Data.name,
		(finishS - startS) / S,
		finishS - startS,
		nCP,
		parts,
		#surface:GetChildren(),
		n,
		nb,
		nt,
		terrainSummary,
		blocked,
		shifted,
		os.clock() - started
	)
end

return RaceTrack
