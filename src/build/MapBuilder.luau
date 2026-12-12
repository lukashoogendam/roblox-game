--!strict
-- Builds the SVC '08 sports park into Workspace.ClubMap.
--   data:     ClubData (OpenStreetMap: pitches, roads, water, forest, parking)
--   options:  { bag = BagData (3D BAG buildings), personal = { boards, bannerText, logoImage },
--               mainPitchId = OSM way id, treeSpacing = metres, site = SiteData override }
-- Pitch surroundings (masts, fences, dugouts, goals) come from SiteData via Grounds.
-- Run from Studio edit mode; rebuilding replaces Workspace.ClubMap and resets Terrain.

local Geo = require(script.Parent.Geo)
local Clubhouse = require(script.Parent.Clubhouse)
local Grounds = require(script.Parent.Grounds)
local SiteData = require(script.Parent.SiteData)
local Houses = require(script.Parent.Houses)
local Site = require(script.Parent.Site)

local S = Geo.S
local C = Geo.COLORS
local GROUND_Y = Geo.GROUND_Y
local part, folder, strip, toWorld, obb = Geo.part, Geo.folder, Geo.strip, Geo.toWorld, Geo.obb

local MapBuilder = {}

local MAP_RADIUS = 250 -- metres from origin that get detail (trees, buildings)
local GROUND_HALF = 320 -- metres: half-size of the snowy ground square
local RAIL_MARGIN = 2 -- metres between touchline and railing
local CLUBHOUSE_BAG_ID = "0629100000020429"

local DEFAULT_BOARDS = {
	"SVC '08",
	"VROLIJK KERSTFEEST",
	"KERSTMAN TRANSPORT",
	"RENDIER EXPRESS",
	"SNEEUWPOP BV",
	"WARME CHOCOMEL",
	"OLIEBOLLEN KRAAM",
}

type Feature = { id: number, kind: string, closed: boolean, pts: { Geo.Pt }, levels: number?, surface: string? }

-- ── terrain ───────────────────────────────────────────────────────────────

local function buildGround(terrain: Terrain)
	terrain:Clear()
	local tile = 160
	for tx = -GROUND_HALF, GROUND_HALF - tile, tile do
		for ty = -GROUND_HALF, GROUND_HALF - tile, tile do
			local centre = toWorld(tx + tile / 2, ty + tile / 2, GROUND_Y - 10) -- top at -2: terrain voxels round the surface up by ~2 studs
			terrain:FillBlock(CFrame.new(centre), Vector3.new(tile * S, 16, tile * S), Enum.Material.Snow)
		end
	end
end

local function buildWater(terrain: Terrain, polys: { { Geo.Pt } })
	local cell = 4 / S
	local lim = GROUND_HALF - 4
	for y = -lim, lim, cell do
		local runStart: number? = nil
		local x = -lim
		while x <= lim + cell do
			local wet = false
			if x <= lim then
				for _, pts in polys do
					if Geo.pointInPoly(x, y, pts) then
						wet = true
						break
					end
				end
			end
			if wet and not runStart then
				runStart = x
			elseif not wet and runStart then
				local x0 = runStart
				local w = x - x0
				local centre = toWorld(x0 + w / 2 - cell / 2, y, GROUND_Y - 4)
				terrain:FillBlock(CFrame.new(centre), Vector3.new(w * S, 12, 4), Enum.Material.Air)
				terrain:FillBlock(
					CFrame.new(centre - Vector3.new(0, 2, 0)),
					Vector3.new(w * S, 8, 4),
					Enum.Material.Water
				)
				runStart = nil
			end
			x += cell
		end
	end
end

-- ── pitches ───────────────────────────────────────────────────────────────

local function buildGoal(parent: Instance, frame: CFrame, endX: number, dir: number, name: string)
	local goal = Geo.model(parent, name)
	local w, h, depth, post = 7.32, 2.44, 2.0, 0.12
	local base = frame * CFrame.new(endX * S, 0, 0)
	for _, side in { -1, 1 } do
		part(
			goal,
			"Post",
			Vector3.new(post * S, h * S, post * S),
			base * CFrame.new(0, h * S / 2 + 1, side * w / 2 * S),
			C.line,
			Enum.Material.Metal
		)
	end
	part(
		goal,
		"Crossbar",
		Vector3.new(post * S, post * S, w * S + post * S),
		base * CFrame.new(0, h * S + 1, 0),
		C.line,
		Enum.Material.Metal
	)
	local netColor = Color3.fromRGB(235, 235, 235)
	local function net(nm: string, size: Vector3, offset: CFrame)
		local n = part(goal, nm, size, base * offset, netColor, Enum.Material.Fabric)
		n.Transparency = 0.55
	end
	net("NetBack", Vector3.new(0.2, h * S, w * S), CFrame.new(dir * depth * S, h * S / 2 + 1, 0))
	net("NetTop", Vector3.new(depth * S, 0.2, w * S), CFrame.new(dir * depth / 2 * S, h * S + 1, 0))
	for _, side in { -1, 1 } do
		net(
			"NetSide",
			Vector3.new(depth * S, h * S, 0.2),
			CFrame.new(dir * depth / 2 * S, h * S / 2 + 1, side * w / 2 * S)
		)
	end
	local zone = part(
		goal,
		"GoalZone",
		Vector3.new(depth * S * 0.8, h * S - 0.5, w * S - 0.5),
		base * CFrame.new(dir * depth * 0.5 * S, h * S / 2 + 1, 0),
		C.line
	)
	zone.Transparency = 1
	zone.CanCollide = false
	zone.CanQuery = false
	goal:SetAttribute("Direction", dir)
end

local function buildPitch(parent: Instance, f: Feature, index: number, railing: boolean): (Model, Geo.Box, CFrame)
	local b = obb(f.pts)
	local model = Geo.model(parent, "Pitch" .. index)
	model:SetAttribute("OsmId", f.id)
	local frame = Geo.boxCFrame(b, GROUND_Y)
	local L, W = b.L, b.W
	local turf = f.surface == "artificial_turf"
	local m = RAIL_MARGIN
	local surface = part(
		model,
		"Surface",
		Vector3.new((L + 2 * m) * S, 1, (W + 2 * m) * S),
		frame * CFrame.new(0, 0.5, 0),
		if turf then C.turf else C.grass,
		Enum.Material.Grass
	)
	surface:SetAttribute("Surface", f.surface)
	model.PrimaryPart = surface

	local lines = folder(model, "Lines")
	local lw, lh, ly = 0.12, 0.05, 1.03
	local hl, hw = L / 2, W / 2
	local function line(x1: number, z1: number, x2: number, z2: number)
		strip(lines, "Line", frame, x1, z1, x2, z2, lw, lh, ly, C.line)
	end
	line(-hl, -hw, hl, -hw)
	line(-hl, hw, hl, hw)
	line(-hl, -hw, -hl, hw)
	line(hl, -hw, hl, hw)
	line(0, -hw, 0, hw)
	local r, segs = 9.15, 36
	for i = 0, segs - 1 do
		local a1, a2 = i / segs * math.pi * 2, (i + 1) / segs * math.pi * 2
		line(math.cos(a1) * r, math.sin(a1) * r, math.cos(a2) * r, math.sin(a2) * r)
	end
	for _, side in { -1, 1 } do
		local gx = side * hl
		for _, bx in { { 16.5, 20.16 }, { 5.5, 9.16 } } do
			local d, half = bx[1], bx[2]
			line(gx, -half, gx - side * d, -half)
			line(gx, half, gx - side * d, half)
			line(gx - side * d, -half, gx - side * d, half)
		end
		part(
			lines,
			"PenaltySpot",
			Vector3.new(0.4 * S, lh, 0.4 * S),
			frame * CFrame.new((gx - side * 11) * S, ly, 0),
			C.line
		).CanCollide =
			false
		buildGoal(model, frame, gx, side, if side < 0 then "GoalWest" else "GoalEast")
	end
	part(lines, "CentreSpot", Vector3.new(0.4 * S, lh, 0.4 * S), frame * CFrame.new(0, ly, 0), C.line).CanCollide =
		false

	if not railing then
		return model, b, frame
	end
	-- generic perimeter railing (pitches without a measured fence), opening in the middle of each long side
	local rails = folder(model, "Railing")
	local rl, rw = hl + m, hw + m
	local function rail(x1: number, z1: number, x2: number, z2: number)
		local p = strip(rails, "Rail", frame, x1, z1, x2, z2, 0.08, 0.3, 1.1 * S + 1, C.fence, Enum.Material.Metal)
		p.CanCollide = true
		local len = math.sqrt((x2 - x1) ^ 2 + (z2 - z1) ^ 2)
		local n = math.max(1, math.floor(len / 4))
		for i = 0, n do
			local t = i / n
			local px, pz = x1 + (x2 - x1) * t, z1 + (z2 - z1) * t
			part(
				rails,
				"RailPost",
				Vector3.new(0.25, 1.1 * S, 0.25),
				frame * CFrame.new(px * S, 1.1 * S / 2 + 1, pz * S),
				C.fence,
				Enum.Material.Metal
			)
		end
	end
	for _, side in { -1, 1 } do
		rail(-rl, side * rw, -3, side * rw)
		rail(3, side * rw, rl, side * rw)
	end
	rail(-rl, -rw, -rl, rw)
	rail(rl, -rw, rl, rw)
	return model, b, frame
end

local function buildPolygonFlat(
	parent: Instance,
	name: string,
	pts: { Geo.Pt },
	y: number,
	color: Color3,
	material: Enum.Material
)
	local minX, maxX, minY, maxY = math.huge, -math.huge, math.huge, -math.huge
	for _, p in pts do
		minX, maxX = math.min(minX, p[1]), math.max(maxX, p[1])
		minY, maxY = math.min(minY, p[2]), math.max(maxY, p[2])
	end
	local cell = 1
	for yy = minY + cell / 2, maxY, cell do
		local runStart: number? = nil
		local xx = minX + cell / 2
		while xx <= maxX + cell do
			local inside = xx <= maxX and Geo.pointInPoly(xx, yy, pts)
			if inside and not runStart then
				runStart = xx
			elseif not inside and runStart then
				local x0 = runStart - cell / 2
				local w = xx - cell / 2 - x0
				part(
					parent,
					name,
					Vector3.new(w * S, 0.4, cell * S),
					CFrame.new(toWorld(x0 + w / 2, yy, y)),
					color,
					material
				)
				runStart = nil
			end
			xx += cell
		end
	end
end

local function buildRoads(parent: Instance, features: { Feature }, covers: (number, number, number) -> boolean)
	for _, f in features do
		local road = f.kind == "road"
		local width = if road then 5 else 2.2
		local color = if road then C.asphalt else C.path
		local function piece(ax: number, ay: number, bx: number, by: number)
			local p = strip(
				parent,
				if road then "Road" else "Path",
				CFrame.new(),
				ax,
				-ay,
				bx,
				-by,
				width,
				0.3,
				GROUND_Y + 0.1,
				color,
				if road then Enum.Material.Asphalt else Enum.Material.Ground
			)
			p.CanCollide = true
		end
		for i = 1, #f.pts - 1 do
			local a, b = f.pts[i], f.pts[i + 1]
			local len = math.sqrt((b[1] - a[1]) ^ 2 + (b[2] - a[2]) ^ 2)
			local n = math.max(1, math.ceil(len / 2))
			local runStart: number? = nil
			for k = 0, n do
				local t = (k + 0.5) / n
				local keep = k < n and not covers(a[1] + (b[1] - a[1]) * t, a[2] + (b[2] - a[2]) * t, 0)
				if keep and not runStart then
					runStart = k / n
				elseif not keep and runStart then
					local t0, t1 = runStart, k / n
					piece(
						a[1] + (b[1] - a[1]) * t0,
						a[2] + (b[2] - a[2]) * t0,
						a[1] + (b[1] - a[1]) * t1,
						a[2] + (b[2] - a[2]) * t1
					)
					runStart = nil
				end
			end
		end
	end
end

-- ── trees ─────────────────────────────────────────────────────────────────

local function buildPine(parent: Instance, x: number, y: number, scale: number, rng: Random)
	local m = Geo.model(parent, "Pine")
	local base = CFrame.new(toWorld(x, y, GROUND_Y)) * CFrame.Angles(0, rng:NextNumber(0, math.pi), 0)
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
		local h = 2.2 * scale
		local cy = (trunkH + (i - 1) * h * 0.8 + h / 2) * S
		local layer = part(
			m,
			"Needles",
			Vector3.new(w * S, h * S, w * S),
			base * CFrame.new(0, cy, 0) * CFrame.Angles(0, math.rad(45 * i), 0),
			C.pine,
			Enum.Material.Grass
		)
		part(
			m,
			"Snow",
			Vector3.new(w * S * 0.8, 0.5, w * S * 0.8),
			layer.CFrame * CFrame.new(0, layer.Size.Y / 2 + 0.25, 0),
			C.snow,
			Enum.Material.Snow
		).CanCollide =
			false
	end
end

local function buildChristmasTree(parent: Instance, x: number, y: number)
	local m = Geo.model(parent, "ChristmasTree")
	local base = CFrame.new(toWorld(x, y, GROUND_Y))
	part(m, "Trunk", Vector3.new(1.4 * S, 2 * S, 1.4 * S), base * CFrame.new(0, S, 0), C.trunk, Enum.Material.Wood)
	local palette = {
		Color3.fromRGB(230, 30, 40),
		Color3.fromRGB(255, 200, 40),
		Color3.fromRGB(60, 140, 255),
		Color3.fromRGB(240, 240, 255),
	}
	local rng = Random.new(8)
	local top = 0
	for i = 1, 5 do
		local w = (7.5 - i * 1.3) * S
		local h = 2.4 * S
		local cy = 2 * S + (i - 1) * h * 0.75 + h / 2
		top = cy + h / 2
		local layer = part(
			m,
			"Needles",
			Vector3.new(w, h, w),
			base * CFrame.new(0, cy, 0) * CFrame.Angles(0, math.rad(45 * i), 0),
			C.pine,
			Enum.Material.Grass
		)
		for _ = 1, 7 - i do
			local ang = rng:NextNumber(0, math.pi * 2)
			local ball = part(
				m,
				"Ornament",
				Vector3.new(1.2, 1.2, 1.2),
				layer.CFrame * CFrame.new(math.cos(ang) * w * 0.55, rng:NextNumber(-h / 3, 0), math.sin(ang) * w * 0.55),
				palette[rng:NextInteger(1, #palette)],
				Enum.Material.Neon
			)
			ball.Shape = Enum.PartType.Ball
			ball.CanCollide = false
		end
	end
	local star = part(
		m,
		"Star",
		Vector3.new(2.2, 2.2, 2.2),
		base * CFrame.new(0, top + 1.2, 0) * CFrame.Angles(0, 0, math.rad(45)),
		Color3.fromRGB(255, 215, 60),
		Enum.Material.Neon
	)
	local glow = Instance.new("PointLight")
	glow.Color = star.Color
	glow.Range = 24
	glow.Brightness = 2
	glow.Parent = star
end

-- ── entry point ───────────────────────────────────────────────────────────

function MapBuilder.Build(data: { Feature }, options: { [string]: any }?): string
	local opts = options or {}
	local personal = opts.personal or {}
	local started = os.clock()
	local old = workspace:FindFirstChild("ClubMap")
	if old then
		old:Destroy()
	end
	local baseplate = workspace:FindFirstChild("Baseplate")
	if baseplate then
		baseplate:Destroy()
	end
	local root = folder(workspace, "ClubMap")

	local byKind: { [string]: { Feature } } = {}
	for _, f in data do
		byKind[f.kind] = byKind[f.kind] or {}
		table.insert(byKind[f.kind], f)
	end
	local function list(kind: string): { Feature }
		return byKind[kind] or {}
	end

	-- terrain
	local terrain = workspace.Terrain
	buildGround(terrain)
	local waterPolys = {}
	for _, f in list("water") do
		if f.closed then
			table.insert(waterPolys, f.pts)
		end
	end
	buildWater(terrain, waterPolys)

	-- clubhouse footprint: 3D BAG if available, else the largest OSM building near the origin
	local clubFootprint: { Geo.Pt }? = nil
	if opts.bag then
		for _, bld in opts.bag do
			if bld.id == CLUBHOUSE_BAG_ID then
				clubFootprint = bld.pts
			end
		end
	end
	if not clubFootprint then
		local bestArea = 0
		for _, f in list("building") do
			local b = obb(f.pts)
			if math.sqrt(b.cx ^ 2 + b.cy ^ 2) < 120 and b.L * b.W > bestArea and b.L > 40 then
				bestArea = b.L * b.W
				clubFootprint = f.pts
			end
		end
	end
	assert(clubFootprint, "clubhouse footprint not found")
	local chBox = obb(clubFootprint)

	-- pitches, nearest to the clubhouse first (Pitch1 = main pitch)
	local soccer = table.clone(list("pitch_soccer"))
	table.sort(soccer, function(a, b)
		local ba, bb = obb(a.pts), obb(b.pts)
		return (ba.cx - chBox.cx) ^ 2 + (ba.cy - chBox.cy) ^ 2 < (bb.cx - chBox.cx) ^ 2 + (bb.cy - chBox.cy) ^ 2
	end)
	local blockers: { Geo.Box } = {}
	local pitches = folder(root, "Pitches")
	local mainBox: Geo.Box? = nil
	local mainFrame: CFrame? = nil
	local mainModel: Model? = nil
	local site = opts.site or SiteData
	local built: { Grounds.Pitch } = {}
	for i, f in soccer do
		local railing = not Grounds.HasMeasuredFence(site, obb(f.pts))
		local model, b, frame = buildPitch(pitches, f, i, railing)
		table.insert(blockers, { cx = b.cx, cy = b.cy, L = b.L + 12, W = b.W + 12, a = b.a })
		local isMain = if opts.mainPitchId then f.id == opts.mainPitchId else i == 1
		table.insert(built, { model = model, box = b, main = isMain })
		if isMain then
			model:SetAttribute("Main", true)
			mainBox, mainFrame, mainModel = b, frame, model
		end
	end
	assert(mainBox and mainFrame and mainModel, "no main pitch")

	-- clubhouse + surroundings
	local buildings = folder(root, "Buildings")
	local club = Clubhouse.Build(buildings, clubFootprint, mainBox, personal)
	for _, bl in club.blockers do
		table.insert(blockers, bl)
	end

	-- measured pitch surroundings: masts, fences + gates, dugouts, goals, nets; boards on the main pitch railing
	local surroundings = Grounds.Build(root, site, built, { boards = personal.boards or DEFAULT_BOARDS })
	local _, chV = Geo.toBoxLocal(mainBox, chBox.cx, chBox.cy)
	local clubSide = if chV > 0 then -1 else 1 -- local Z sign of the clubhouse side
	-- club logo painted in the centre circle of the main pitch
	if personal.logoImage then
		local logo = part(
			mainModel,
			"CentreLogo",
			Vector3.new(12 * S, 0.05, 12 * S),
			mainFrame * CFrame.new(0, 1.04, 0) * CFrame.Angles(0, math.rad(if clubSide < 0 then 270 else 90), 0),
			C.line
		) -- readable from the stand
		logo.Transparency = 1
		logo.CanCollide = false
		logo.CanQuery = false
		Geo.decal(logo, Enum.NormalId.Top, personal.logoImage)
	end

	-- other sports surfaces
	local courts = folder(root, "Courts")
	for _, kind in { "pitch_tennis", "pitch_basketball" } do
		for _, f in list(kind) do
			local b = obb(f.pts)
			part(
				courts,
				kind,
				Vector3.new(b.L * S, 0.6, b.W * S),
				Geo.boxCFrame(b, GROUND_Y + 0.3),
				if kind == "pitch_tennis" then C.clay else C.asphalt,
				Enum.Material.Slate
			)
			table.insert(blockers, { cx = b.cx, cy = b.cy, L = b.L + 4, W = b.W + 4, a = b.a })
		end
	end

	-- surrounding buildings (3D BAG), or OSM boxes as a fallback
	local houseCount = 0
	if opts.bag then
		local hb = Houses.Build(buildings, opts.bag, { [CLUBHOUSE_BAG_ID] = true }, MAP_RADIUS)
		houseCount = #hb
		for _, bl in hb do
			table.insert(blockers, bl)
		end
	end

	-- measured car park, access road, paths, street furniture (SiteData); OSM only where the survey has nothing
	local pitchBoxes = {}
	for _, p in built do
		table.insert(pitchBoxes, p.box)
	end
	local siteResult = Site.Build(root, site, { pitchBoxes = pitchBoxes, logoImage = personal.logoImage })
	local covers = siteResult.covers
	local ground = folder(root, "Ground")
	for _, f in list("parking") do
		if not f.closed then
			continue
		end
		local inside = 0
		for _, p in f.pts do
			if covers(p[1], p[2], 3) then
				inside += 1
			end
		end
		if inside < #f.pts / 2 then
			buildPolygonFlat(ground, "Parking", f.pts, GROUND_Y + 0.1, C.asphalt, Enum.Material.Asphalt)
		end
	end
	local lines = {}
	for _, f in list("road") do
		table.insert(lines, f)
	end
	for _, f in list("path") do
		table.insert(lines, f)
	end
	buildRoads(ground, lines, covers)

	-- christmas tree at the car-park entrance, spawn on the forecourt
	buildChristmasTree(root, club.treeSpot[1], club.treeSpot[2])
	table.insert(blockers, { cx = club.treeSpot[1], cy = club.treeSpot[2], L = 10, W = 10, a = 0 })
	local spawn = workspace:FindFirstChildOfClass("SpawnLocation")
	if spawn then
		spawn.CFrame = club.spawnCFrame
		spawn.Size = Vector3.new(10, 1, 10)
		spawn.Transparency = 1
		spawn.Neutral = true
		local decal = spawn:FindFirstChildOfClass("Decal")
		if decal then
			decal:Destroy()
		end
	end

	-- forest: snowy pines on a jittered grid inside forest polygons, clear of everything else
	local forests = {}
	for _, f in list("forest") do
		if f.closed then
			table.insert(forests, f.pts)
		end
	end
	local trees = folder(root, "Trees")
	local rng = Random.new(2008)
	local spacing = opts.treeSpacing or 11
	local treeCount = 0
	for gx = -MAP_RADIUS, MAP_RADIUS, spacing do
		for gy = -MAP_RADIUS, MAP_RADIUS, spacing do
			local x = gx + rng:NextNumber(-spacing * 0.4, spacing * 0.4)
			local y = gy + rng:NextNumber(-spacing * 0.4, spacing * 0.4)
			if x * x + y * y > MAP_RADIUS * MAP_RADIUS then
				continue
			end
			local ok = false
			for _, pts in forests do
				if Geo.pointInPoly(x, y, pts) then
					ok = true
					break
				end
			end
			if ok then
				for _, pts in waterPolys do
					if Geo.pointInPoly(x, y, pts) then
						ok = false
						break
					end
				end
			end
			if ok then
				for _, bl in blockers do
					if Geo.inBox(bl, x, y, 0) then
						ok = false
						break
					end
				end
			end
			if ok and covers(x, y, 3) then
				ok = false
			end
			if ok then
				for _, f in lines do
					for i = 1, #f.pts - 1 do
						local a, c = f.pts[i], f.pts[i + 1]
						if Geo.distToSegment(x, y, a[1], a[2], c[1], c[2]) < 4 then
							ok = false
							break
						end
					end
					if not ok then
						break
					end
				end
			end
			if ok then
				buildPine(trees, x, y, rng:NextNumber(1.1, 1.8), rng)
				treeCount += 1
			end
		end
	end

	local parts = 0
	for _, d in root:GetDescendants() do
		if d:IsA("BasePart") then
			parts += 1
		end
	end
	return string.format(
		"Built ClubMap: %d pitches, clubhouse, %d houses, %d trees, %d parts in %.1fs; %s; %s",
		#soccer,
		houseCount,
		treeCount,
		parts,
		os.clock() - started,
		surroundings,
		siteResult.summary
	)
end

return MapBuilder
