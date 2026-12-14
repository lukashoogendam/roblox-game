--!strict
-- Vegetation: the municipal tree register (SiteData `tree`) as snowy bare deciduous trees with a few
-- evergreen conifers, woodland fill inside OSM forest polygons and BGT wooded banks, clipped hedges with
-- a snow cap on the kerbed car-park islands (plus a young tree on the bigger ones).
-- Everything is deterministic: size, shape, rotation and species come from a hash of the position.
-- Trees keep clear of anything already built (surfaces, fences, furniture, pitches, buildings).

local Geo = require(script.Parent.Geo)
local PropModels = require(script.Parent.PropModels)

local S = Geo.S
local C = Geo.COLORS
local GROUND_Y = Geo.GROUND_Y
local part, folder, toWorld = Geo.part, Geo.folder, Geo.toWorld

export type Feature = { k: string, g: string, c: { Geo.Pt }, [string]: any }
export type Context = {
	site: { Feature },
	forests: { { Geo.Pt } }, -- OSM forest polygons
	water: { { Geo.Pt } },
	pitchBoxes: { Geo.Box },
	blockers: { Geo.Box }, -- everything (pitches with a wide margin, clubhouse, courts, houses)
	fixed: { Geo.Box }, -- buildings, courts, the Christmas tree: no tree at all inside
	covers: (number, number, number) -> boolean, -- surveyed paving + island beds
	lines: { { Geo.Pt } }, -- OSM roads/paths built outside the survey
	builtFolders: { Instance }, -- parts already placed (fences, furniture, surfaces): footprints to avoid
	mapRadius: number,
	spacing: number?,
	clearView: { number }?, -- x, y, r: only bare (see-through) trees here, e.g. around the Christmas tree
}

local Vegetation = {}

local BARK = Color3.fromRGB(84, 72, 62)
local FROST = Color3.fromRGB(225, 228, 236) -- snowy twig haze
local HEDGE = Color3.fromRGB(40, 78, 46)
local HEDGE_H = 1.15 -- metres above the bed
local HEDGE_ISLAND_MAX = 150 -- m²: larger kerbed beds are grass verges with mature trees, no hedge
local HEDGE_BAND = 1.3 -- metres: hedge depth along the kerb of wide beds
local BED_TOP = 0.6 -- studs, PlantingIsland bed top (Site)
local CONIFER_SHARE = 0.18
local REGISTER_CLEAR = 4 -- metres: woodland fill keeps this far from a registered tree
-- metres from the trunk centre to paving, kerbs and other built footprints (the trunk itself is ~0.5 m thick on
-- a mature tree, so the bark stays off the path; PropModels puts the trunk, not the mesh pivot, on the point)
local TRUNK_CLEAR = 0.8
local YOUNG_CLEAR = 0.4

-- explicit keep-outs (metres): x, y, radius
local KEEP_OUT: { { number } } = {
	{ -60, 87, 6 }, -- bike parking
	{ -121, 72.5, 3 }, -- welcome sign
	{ -127, 80.5, 3 }, -- utility kiosk
	{ -171, 55, 7 }, -- bridge
	{ -99.8, 24, 11 }, -- mini court
}
local CARPARK = { -140, 0, 25, 130 } -- x0, x1, y0, y1 (metres): car park and its aisles
local CARPARK_GATE: { Geo.Pt } = { { -45.6, 69.3 }, { -39.8, 65.7 } }

-- ── helpers ────────────────────────────────────────────────────────────────

local function hash(x: number, y: number, salt: number): number
	local v = math.sin(x * 12.9898 + y * 78.233 + salt * 37.719) * 43758.5453
	return v - math.floor(v)
end

local function noShadow(p: BasePart)
	p.CanCollide = false
	p.CanTouch = false
	p.CanQuery = false
	p.CastShadow = false
end

local function cylinder(parent: Instance, name: string, a: Vector3, b: Vector3, d: number, color: Color3): Part
	local dir = b - a
	local len = dir.Magnitude
	local up = if math.abs(dir.Y / len) > 0.97 then Vector3.xAxis else Vector3.yAxis
	local cf = CFrame.lookAt((a + b) / 2, b, up) * CFrame.Angles(0, math.pi / 2, 0)
	local p = Instance.new("Part")
	p.Name = name
	p.Shape = Enum.PartType.Cylinder
	p.Anchored = true
	p.Size = Vector3.new(len, d, d)
	p.CFrame = cf
	p.Color = color
	p.Material = Enum.Material.Wood
	p.CanCollide = false
	p.CanTouch = false
	p.Parent = parent
	return p
end

local function ball(parent: Instance, name: string, centre: Vector3, d: number, color: Color3, transparency: number)
	local p = Instance.new("Part")
	p.Name = name
	p.Shape = Enum.PartType.Ball
	p.Anchored = true
	p.Size = Vector3.new(d, d, d)
	p.CFrame = CFrame.new(centre)
	p.Color = color
	p.Material = Enum.Material.Snow -- matte: no glossy bubble rim
	p.Transparency = transparency
	noShadow(p)
	p.Parent = parent
	return p
end

-- ── trees ──────────────────────────────────────────────────────────────────

-- Bare deciduous tree, height h metres: trunk, two low spreading limbs, two upper forks, a leader and a
-- faint frosted twig crown. 7 parts (`full`), or 5 (one limb per tier, no leader) for woodland fill.
local function buildBare(parent: Instance, x: number, y: number, h: number, full: boolean)
	local m = Geo.model(parent, "BareTree")
	local base = toWorld(x, y, GROUND_Y)
	local rot = hash(x, y, 1) * math.pi * 2
	local trunkH = h * (0.32 + 0.1 * hash(x, y, 2))
	local d = math.max(0.22, h * 0.04)
	local lean = h * 0.06
	local top = base + Vector3.new((hash(x, y, 3) - 0.5) * lean * S, trunkH * S, (hash(x, y, 4) - 0.5) * lean * S)
	local trunk = cylinder(m, "Trunk", base - Vector3.new(0, 0.5, 0), top, d * S, BARK)
	trunk.CanCollide = true
	local function limb(i: number, at: Vector3, az: number, tiltDeg: number, len: number, dd: number)
		local tilt = math.rad(tiltDeg)
		local dir = Vector3.new(math.sin(tilt) * math.cos(az), math.cos(tilt), math.sin(tilt) * math.sin(az))
		cylinder(m, if i > 0 then "Branch" else "Leader", at, at + dir * len * S, dd * S, BARK)
	end
	local n = if full then 2 else 1
	for i = 1, n do
		-- low limbs: wide-spreading from just below the fork
		local az = rot + i * math.pi + (hash(x, y, 4 + i) - 0.5) * 0.8
		local at = base:Lerp(top, 0.82 + 0.1 * hash(x, y, 6 + i))
		limb(i, at, az, 50 + 15 * hash(x, y, 8 + i), h * (0.34 + 0.1 * hash(x, y, 10 + i)), d * 0.6)
	end
	for i = 1, n do
		-- upper forks: steeper and longer, rotated against the low limbs
		local az = rot + math.pi / 2 + i * math.pi + (hash(x, y, 12 + i) - 0.5) * 0.8
		limb(i, top, az, 22 + 16 * hash(x, y, 14 + i), h * (0.45 + 0.12 * hash(x, y, 16 + i)), d * 0.62)
	end
	if full then
		limb(0, top, rot + math.pi / 3, 3 + 7 * hash(x, y, 21), h * 0.55, d * 0.5)
	end
	-- faint frosted crown: reads as a haze of snowy twigs in front of the branches
	ball(m, "Twigs", top + Vector3.new(0, h * 0.26 * S, 0), h * 0.6 * S, FROST, 0.8)
	-- pivot on the trunk foot (like the mesh trees), not the box centre: the race road clearance and the
	-- scenery tree checks go by the pivot
	m.WorldPivot = CFrame.new(base)
	return m
end

-- Snowy pine (the original map design): trunk and three needle tiers, each with a snow cap. 7 parts.
local function buildPine(parent: Instance, x: number, y: number, scale: number)
	local m = Geo.model(parent, "Pine")
	local base = CFrame.new(toWorld(x, y, GROUND_Y)) * CFrame.Angles(0, hash(x, y, 30) * math.pi, 0)
	local trunkH = 2.5 * scale
	part(
		m,
		"Trunk",
		Vector3.new(0.5 * S * scale, trunkH * S, 0.5 * S * scale),
		base * CFrame.new(0, trunkH * S / 2, 0),
		C.trunk,
		Enum.Material.Wood
	)
	for i = 1, 3 do
		local w = (4.2 - i * 1.1) * scale
		local th = 2.2 * scale
		local cy = (trunkH + (i - 1) * th * 0.8 + th / 2) * S
		local layer = part(
			m,
			"Needles",
			Vector3.new(w * S, th * S, w * S),
			base * CFrame.new(0, cy, 0) * CFrame.Angles(0, math.rad(45 * i), 0),
			C.pine,
			Enum.Material.Grass
		)
		layer.CanCollide = false
		local snow = part(
			m,
			"Snow",
			Vector3.new(w * S * 0.8, 0.5, w * S * 0.8),
			layer.CFrame * CFrame.new(0, layer.Size.Y / 2 + 0.25, 0),
			C.snow,
			Enum.Material.Snow
		)
		noShadow(snow)
	end
	return m
end

-- A stored tree mesh (ServerStorage.Assets.Props.<prefix>N, see PropModels) of height h metres at (x, y), with a
-- random variant and yaw; one mesh plus an invisible trunk collider. Nil when no variant is stored.
local function meshTree(parent: Instance, x: number, y: number, prefix: string, h: number, name: string, far: boolean)
	-- far (woodland) trees only use the low-poly variants (attribute Lite on the stored model)
	local variant = PropModels.pick(prefix, hash(x, y, 60), if far then "Lite" else nil)
	if not variant then
		return nil
	end
	local at = CFrame.new(toWorld(x, y, GROUND_Y)) * CFrame.Angles(0, hash(x, y, 1) * math.pi * 2, 0)
	return PropModels.place(parent, variant, at, {
		height = h * S,
		collider = "trunk",
		sink = 0.4,
		name = name,
		shadow = not far,
		fidelity = if far then Enum.RenderFidelity.Performance else Enum.RenderFidelity.Automatic,
	})
end

-- A tree at (x, y): mature (registered/woodland) or young (car-park island). Real meshes when stored, else the
-- blocky versions above.
local function buildTree(parent: Instance, x: number, y: number, kind: string, conifer: boolean): string
	local far = kind == "wood"
	if kind == "young" then
		local h = 7 + 2 * hash(x, y, 40)
		if not meshTree(parent, x, y, "TreeYoung", h, "YoungTree", false) then
			buildBare(parent, x, y, h, true)
		end
		return "bare"
	end
	if conifer and hash(x, y, 41) < CONIFER_SHARE then
		local scale = 1.1 + 0.7 * hash(x, y, 42)
		if not meshTree(parent, x, y, "TreeConifer", 8.5 * scale, "Pine", far) then
			buildPine(parent, x, y, scale)
		end
		return "conifer"
	end
	local h = if kind == "register" then 10 + 7 * hash(x, y, 43) else 9 + 8 * hash(x, y, 43)
	if not meshTree(parent, x, y, "TreeBare", h, "BareTree", far) then
		buildBare(parent, x, y, h, kind ~= "wood")
	end
	return "bare"
end

-- ── footprints of already-built parts (map-metre OBBs in a coarse grid) ──

type Foot = { cx: number, cy: number, ux: number, uy: number, hu: number, hv: number }
local CELL = 6

local function footprintGrid(folders: { Instance }): (number, number, number) -> boolean
	local grid: { [number]: { Foot } } = {}
	local function key(i: number, j: number): number
		return (i + 1000) * 4000 + (j + 1000)
	end
	for _, f in folders do
		for _, d in f:GetDescendants() do
			if not d:IsA("BasePart") or d.Transparency >= 1 then
				continue
			end
			local p = d :: BasePart
			local cf, sz = p.CFrame, p.Size / 2
			-- project the three half-axes on the ground plane (map metres: x = X/S, y = -Z/S)
			local axes = {}
			local best, bx, by = -1, 1, 0
			for _, v in { cf.RightVector * sz.X, cf.UpVector * sz.Y, cf.LookVector * sz.Z } do
				local ax, ay = v.X / S, -v.Z / S
				table.insert(axes, { ax, ay })
				local l = ax * ax + ay * ay
				if l > best then
					best, bx, by = l, ax, ay
				end
			end
			local l = math.sqrt(bx * bx + by * by)
			local ux, uy = if l > 1e-6 then bx / l else 1, if l > 1e-6 then by / l else 0
			local hu, hv = 0, 0
			for _, a in axes do
				hu += math.abs(a[1] * ux + a[2] * uy)
				hv += math.abs(-a[1] * uy + a[2] * ux)
			end
			local foot = { cx = cf.Position.X / S, cy = -cf.Position.Z / S, ux = ux, uy = uy, hu = hu, hv = hv }
			local r = math.sqrt(hu * hu + hv * hv)
			for i = math.floor((foot.cx - r) / CELL), math.floor((foot.cx + r) / CELL) do
				for j = math.floor((foot.cy - r) / CELL), math.floor((foot.cy + r) / CELL) do
					local k = key(i, j)
					grid[k] = grid[k] or {}
					table.insert(grid[k], foot)
				end
			end
		end
	end
	return function(x: number, y: number, margin: number): boolean
		for i = math.floor((x - margin) / CELL), math.floor((x + margin) / CELL) do
			for j = math.floor((y - margin) / CELL), math.floor((y + margin) / CELL) do
				local list = grid[key(i, j)]
				if not list then
					continue
				end
				for _, ft in list do
					local dx, dy = x - ft.cx, y - ft.cy
					local u = dx * ft.ux + dy * ft.uy
					local v = -dx * ft.uy + dy * ft.ux
					if math.abs(u) <= ft.hu + margin and math.abs(v) <= ft.hv + margin then
						return true
					end
				end
			end
		end
		return false
	end
end

-- ── context checks ────────────────────────────────────────────────────────

type Checker = {
	footprint: (number, number, number) -> boolean,
	islands: { { Geo.Pt } },
	islandOf: (number, number) -> { Geo.Pt }?,
	blocked: (number, number, number, boolean) -> boolean,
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

local function centroid(pts: { Geo.Pt }): (number, number)
	local sx, sy = 0, 0
	for _, p in pts do
		sx += p[1]
		sy += p[2]
	end
	return sx / #pts, sy / #pts
end

local function polyArea(pts: { Geo.Pt }): number
	local a = 0
	for i = 1, #pts do
		local p, q = pts[i], pts[(i % #pts) + 1]
		a += p[1] * q[2] - q[1] * p[2]
	end
	return math.abs(a) / 2
end

local function inPolys(polys: { { Geo.Pt } }, x: number, y: number): boolean
	for _, pts in polys do
		if Geo.pointInPoly(x, y, pts) then
			return true
		end
	end
	return false
end

local function nearLines(lines: { { Geo.Pt } }, x: number, y: number, dist: number): boolean
	for _, pts in lines do
		for i = 1, #pts - 1 do
			local a, b = pts[i], pts[i + 1]
			if Geo.distToSegment(x, y, a[1], a[2], b[1], b[2]) < dist then
				return true
			end
		end
	end
	return false
end

local function makeChecker(ctx: Context, islandsFolder: Instance?): Checker
	local footprint = footprintGrid(ctx.builtFolders)
	-- island polygons = planting_or_grass polygons Site turned into kerbed beds (matched by centroid)
	local islands: { { Geo.Pt } } = {}
	if islandsFolder then
		local polys = byKind(ctx.site, "planting_or_grass")
		for _, im in islandsFolder:GetChildren() do
			local ix, iy = im:GetAttribute("CentreX"), im:GetAttribute("CentreY")
			if type(ix) ~= "number" or type(iy) ~= "number" then
				continue
			end
			for _, f in polys do
				local cx, cy = centroid(f.c)
				if math.abs(cx - ix) < 0.05 and math.abs(cy - iy) < 0.05 then
					table.insert(islands, f.c)
				end
			end
		end
	end
	local function islandOf(x: number, y: number): { Geo.Pt }?
		for _, pts in islands do
			if Geo.pointInPoly(x, y, pts) then
				return pts
			end
		end
		return nil
	end
	local gateA, gateB = CARPARK_GATE[1], CARPARK_GATE[2]
	-- strict = woodland/open-ground rules; otherwise the lighter rules for surveyed tree positions
	local function blocked(x: number, y: number, margin: number, strict: boolean): boolean
		if x * x + y * y > ctx.mapRadius * ctx.mapRadius then
			return true
		end
		for _, k in KEEP_OUT do
			if (x - k[1]) ^ 2 + (y - k[2]) ^ 2 < (k[3] + margin) ^ 2 then
				return true
			end
		end
		if Geo.distToSegment(x, y, gateA[1], gateA[2], gateB[1], gateB[2]) < 2 + margin then
			return true
		end
		for _, b in ctx.fixed do
			if Geo.inBox(b, x, y, margin) then
				return true
			end
		end
		for _, b in ctx.pitchBoxes do
			if Geo.inBox(b, x, y, 1 + margin) then
				return true
			end
		end
		if strict then
			for _, b in ctx.blockers do
				if Geo.inBox(b, x, y, 0) then
					return true
				end
			end
			if ctx.covers(x, y, margin) or nearLines(ctx.lines, x, y, margin + 1) then
				return true
			end
		end
		for _, o in { { 0, 0 }, { 1, 0 }, { -1, 0 }, { 0, 1 }, { 0, -1 } } do
			if inPolys(ctx.water, x + o[1], y + o[2]) then
				return true -- the terrain water raster is coarse: keep trunks off the bank edge
			end
		end
		return footprint(x, y, margin)
	end
	return { footprint = footprint, islands = islands, islandOf = islandOf, blocked = blocked }
end

-- ── hedges ─────────────────────────────────────────────────────────────────

-- Fill an island polygon (inset by `inset` metres, minus the gate) with clipped hedge boxes + snow caps.
local function buildHedge(parent: Instance, pts: { Geo.Pt }, inset: number): number
	local b = Geo.obb(pts)
	local c, s = math.cos(b.a), math.sin(b.a)
	local gateA, gateB = CARPARK_GATE[1], CARPARK_GATE[2]
	local function inside(u: number, v: number): boolean
		local x, y = u * c - v * s, u * s + v * c
		if Geo.distToSegment(x, y, gateA[1], gateA[2], gateB[1], gateB[2]) < 1.2 then
			return false
		end
		for _, o in { { 0, 0 }, { inset, 0 }, { -inset, 0 }, { 0, inset }, { 0, -inset } } do
			local ou, ov = u + o[1], v + o[2]
			if not Geo.pointInPoly(ou * c - ov * s, ou * s + ov * c, pts) then
				return false
			end
		end
		-- only a band along the kerb: wide beds get a hedge ring with snowy grass inside
		local deep = inset + HEDGE_BAND
		for _, o in { { deep, 0 }, { -deep, 0 }, { 0, deep }, { 0, -deep } } do
			local ou, ov = u + o[1], v + o[2]
			if not Geo.pointInPoly(ou * c - ov * s, ou * s + ov * c, pts) then
				return true
			end
		end
		return false
	end
	local umin, umax, vmin, vmax = math.huge, -math.huge, math.huge, -math.huge
	for _, p in pts do
		local u, v = p[1] * c + p[2] * s, -p[1] * s + p[2] * c
		umin, umax, vmin, vmax = math.min(umin, u), math.max(umax, u), math.min(vmin, v), math.max(vmax, v)
	end
	local n = 0
	local function emit(r: { number })
		local du, dv = r[2] - r[1], r[4] - r[3]
		if du < 0.5 or dv < 0.4 then
			return
		end
		local uc, vc = (r[1] + r[2]) / 2, (r[3] + r[4]) / 2
		local cf = CFrame.new(toWorld(uc * c - vc * s, uc * s + vc * c, BED_TOP + HEDGE_H * S / 2))
			* CFrame.Angles(0, b.a, 0)
		local hedge = part(parent, "Hedge", Vector3.new(du * S, HEDGE_H * S, dv * S), cf, HEDGE, Enum.Material.Grass)
		hedge.CastShadow = true
		local cap = part(
			parent,
			"HedgeSnow",
			Vector3.new(du * S - 0.15, 0.4, dv * S - 0.15),
			cf * CFrame.new(0, HEDGE_H * S / 2 + 0.2, 0),
			C.snow,
			Enum.Material.Snow
		)
		noShadow(cap)
		n += 2
	end
	-- row scan along u (step 0.25 m), rows of 0.5 m in v; identical runs on consecutive rows merge
	local cell, step = 0.5, 0.25
	local open: { [string]: { number } } = {}
	local v = vmin + cell / 2
	while v < vmax do
		local nextOpen: { [string]: { number } } = {}
		local runStart: number? = nil
		local u = umin + step / 2
		while u <= umax + step do
			local isIn = u <= umax and inside(u, v)
			if isIn and not runStart then
				runStart = u - step / 2
			elseif not isIn and runStart then
				local key = string.format("%.2f:%.2f", runStart, u - step / 2)
				local r = open[key]
				if r then
					r[4] = v + cell / 2
					open[key] = nil
				else
					r = { runStart, u - step / 2, v - cell / 2, v + cell / 2 }
				end
				nextOpen[key] = r
				runStart = nil
			end
			u += step
		end
		for _, r in open do
			emit(r)
		end
		open = nextOpen
		v += cell
	end
	for _, r in open do
		emit(r)
	end
	return n
end

-- ── public ─────────────────────────────────────────────────────────────────

-- Nearest open spot (spiral search from x0, y0) with `clear` metres free of paving and parts, and
-- `treeGap` metres from registered trees (relaxed to 2 m if nothing fits within 40 m).
function Vegetation.FindOpenSpot(
	ctx: Context,
	islandsFolder: Instance?,
	x0: number,
	y0: number,
	clear: number,
	treeGap: number
): (number, number)
	local chk = makeChecker(ctx, islandsFolder)
	local trees = byKind(ctx.site, "tree")
	local function free(x: number, y: number, gap: number): boolean
		if chk.blocked(x, y, clear, false) or ctx.covers(x, y, clear) or nearLines(ctx.lines, x, y, clear + 1) then
			return false
		end
		for _, t in trees do
			local p = t.c[1]
			if (p[1] - x) ^ 2 + (p[2] - y) ^ 2 < gap * gap then
				return false
			end
		end
		return true
	end
	for _, gap in { treeGap, 2 } do
		for r = 0, 40, 0.5 do
			local n = math.max(1, math.floor(2 * math.pi * r / 0.75))
			for i = 0, n - 1 do
				local a = i / n * math.pi * 2
				local x, y = x0 + r * math.cos(a), y0 + r * math.sin(a)
				if free(x, y, gap) then
					return x, y
				end
			end
		end
	end
	return x0, y0
end

function Vegetation.Build(root: Instance, ctx: Context, islandsFolder: Instance?): string
	local veg = folder(root, "Vegetation")
	local treeFolder = folder(veg, "Trees")
	local woodFolder = folder(veg, "Woodland")
	local hedgeFolder = folder(veg, "Hedges")
	local chk = makeChecker(ctx, islandsFolder)
	local view = ctx.clearView
	local function coniferOk(x: number, y: number): boolean
		return not view or (x - view[1]) ^ 2 + (y - view[2]) ^ 2 > view[3] * view[3]
	end
	local counts = { bare = 0, conifer = 0, young = 0, skipped = 0, wood = 0, hedgeParts = 0 }

	-- registered trees (exact positions); young trees on the car-park islands
	local placed: { [number]: { Geo.Pt } } = {}
	local function cellKey(x: number, y: number): number
		return (math.floor(x / REGISTER_CLEAR) + 1000) * 4000 + math.floor(y / REGISTER_CLEAR) + 1000
	end
	local function remember(x: number, y: number)
		local k = cellKey(x, y)
		placed[k] = placed[k] or {}
		table.insert(placed[k], { x, y })
	end
	local function nearPlaced(x: number, y: number, r: number): boolean
		for dx = -1, 1 do
			for dy = -1, 1 do
				local list = placed[cellKey(x + dx * REGISTER_CLEAR, y + dy * REGISTER_CLEAR)]
				if list then
					for _, p in list do
						if (p[1] - x) ^ 2 + (p[2] - y) ^ 2 < r * r then
							return true
						end
					end
				end
			end
		end
		return false
	end
	local islandHasTree: { [{ Geo.Pt }]: boolean } = {}
	for _, f in byKind(ctx.site, "tree") do
		local x, y = f.c[1][1], f.c[1][2]
		local island = chk.islandOf(x, y)
		if island and polyArea(island) > HEDGE_ISLAND_MAX then
			-- a wide grass verge with a kerb: mature trees, like the rest of the register
			if chk.blocked(x, y, TRUNK_CLEAR, false) then
				counts.skipped += 1
				continue
			end
			local kind = buildTree(treeFolder, x, y, "register", coniferOk(x, y))
			counts[kind] += 1
		elseif island then
			if chk.blocked(x, y, YOUNG_CLEAR, false) then
				counts.skipped += 1
				continue
			end
			islandHasTree[island] = true
			buildTree(treeFolder, x, y, "young", false)
			counts.young += 1
		else
			local inCarPark = x > CARPARK[1] and x < CARPARK[2] and y > CARPARK[3] and y < CARPARK[4]
			local young = inCarPark and ctx.covers(x, y, 3)
			local clear = if young then YOUNG_CLEAR else TRUNK_CLEAR
			if chk.blocked(x, y, clear, false) or ctx.covers(x, y, clear) then
				counts.skipped += 1
				continue
			end
			if young then
				-- the young trees planted in rows along the car-park aisles (photos)
				buildTree(treeFolder, x, y, "young", false)
				counts.young += 1
			else
				local kind = buildTree(treeFolder, x, y, "register", coniferOk(x, y))
				counts[kind] += 1
			end
		end
		remember(x, y)
	end

	-- hedges on the island beds, a young tree on the larger ones that have none
	for _, pts in chk.islands do
		local area = polyArea(pts)
		if area > HEDGE_ISLAND_MAX then
			continue -- a wide grass verge, not a hedge island
		end
		counts.hedgeParts += buildHedge(hedgeFolder, pts, 0.35)
		if area >= 35 and not islandHasTree[pts] then
			local cx, cy = centroid(pts)
			if not Geo.pointInPoly(cx, cy, pts) then
				-- L-shaped bed: use the vertex-nearest interior point along the longest edge midpoint
				local best = 0
				for i = 1, #pts - 1 do
					local a, b = pts[i], pts[i + 1]
					local l = (a[1] - b[1]) ^ 2 + (a[2] - b[2]) ^ 2
					local mx, my = (a[1] + b[1]) / 2, (a[2] + b[2]) / 2
					for _, o in { { 0.8, 0 }, { -0.8, 0 }, { 0, 0.8 }, { 0, -0.8 } } do
						if l > best and Geo.pointInPoly(mx + o[1], my + o[2], pts) then
							best, cx, cy = l, mx + o[1], my + o[2]
						end
					end
				end
			end
			if not chk.blocked(cx, cy, YOUNG_CLEAR, false) then
				buildTree(treeFolder, cx, cy, "young", false)
				counts.young += 1
				remember(cx, cy)
			end
		end
	end

	-- woodland: jittered grid inside OSM forest polygons and BGT wooded banks
	local woods: { { Geo.Pt } } = table.clone(ctx.forests)
	for _, f in byKind(ctx.site, "wooded_bank") do
		table.insert(woods, f.c)
	end
	local spacing = ctx.spacing or 10
	local R = ctx.mapRadius
	for gx = -R, R, spacing do
		for gy = -R, R, spacing do
			local x = gx + (hash(gx, gy, 50) - 0.5) * spacing * 0.8
			local y = gy + (hash(gx, gy, 51) - 0.5) * spacing * 0.8
			if not inPolys(woods, x, y) or nearPlaced(x, y, REGISTER_CLEAR) or chk.blocked(x, y, 3, true) then
				continue
			end
			buildTree(woodFolder, x, y, "wood", coniferOk(x, y))
			counts.wood += 1
		end
	end

	return string.format(
		"vegetation: %d register trees (%d bare, %d conifer, %d skipped), %d young, %d woodland, %d hedge parts",
		counts.bare + counts.conifer,
		counts.bare,
		counts.conifer,
		counts.skipped,
		counts.young,
		counts.wood,
		counts.hedgeParts
	)
end

return Vegetation
