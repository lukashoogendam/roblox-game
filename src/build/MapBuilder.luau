--!strict
-- Builds the SVC '08 sports park into Workspace.ClubMap.
--   data:     ClubData (OpenStreetMap: pitches, roads, water, forest, parking)
--   options:  { bag = BagData (3D BAG buildings), personal = { boards, bannerText, logoImage, statuePlaque },
--               mainPitchId = OSM way id, treeSpacing = woodland spacing in metres, site = SiteData override }
-- Pitch surroundings (masts, fences, dugouts, goals) come from SiteData via Grounds.
-- Run from Studio edit mode; rebuilding replaces Workspace.ClubMap and resets Terrain.

local Geo = require(script.Parent.Geo)
local PropModels = require(script.Parent.PropModels)
local Clubhouse = require(script.Parent.Clubhouse)
local Grounds = require(script.Parent.Grounds)
local SiteData = require(script.Parent.SiteData)
local Houses = require(script.Parent.Houses)
local Site = require(script.Parent.Site)
local Vegetation = require(script.Parent.Vegetation)
local Statue = require(script.Parent.Statue)
local ModeHub = require(script.Parent.ModeHub)
local GiftSafe = require(script.Parent.GiftSafe)
local Signposts = require(script.Parent.Signposts)
local Sleigh = require(script.Parent.Sleigh)
local Kerstwinkel = require(script.Parent.Kerstwinkel)
local Obby = require(script.Parent.Obby)
local Dribbelparcours = require(script.Parent.Dribbelparcours)

local S = Geo.S
local C = Geo.COLORS
local GROUND_Y = Geo.GROUND_Y
local part, folder, strip, toWorld, obb = Geo.part, Geo.folder, Geo.strip, Geo.toWorld, Geo.obb

local MapBuilder = {}

local MAP_RADIUS = 250 -- metres from origin that get detail (trees, buildings)
local GROUND_HALF = 320 -- metres: half-size of the snowy ground square
local RAIL_MARGIN = 2 -- metres between touchline and railing
local CLUBHOUSE_BAG_ID = "0629100000020429"
local CHRISTMAS_NEAR = { -111, 83 } -- metres: grass clearing at the car-park entry (search starts here)
local STATUE_NEAR = { -116.5, 77 } -- metres: champion statue, between the welcome sign and the tree
local STATUE_FACE = { -10, 7.5 } -- towards the arrivals, like the welcome sign
local SAFE_FROM_TREE = 4.3 -- metres from the tree's centre towards the statue: at the edge of the lowest branches
-- snowmen (stored mesh only): search starts (metres) by the tree, the playground, the obby launch pad, the
-- mini court and the bike parking
local SNOWMEN: { Geo.Pt } = { { -104, 90 }, { -84, 40 }, { -66, 76 }, { -92, 22 }, { -54, 92 } }
local LAUNCH_NEAR = { -70, 81.5 } -- metres: SVC Obby launch pad, open snow between the clubhouse front and the car park
local SHOP_DIR = { 0, 1 } -- Kerstwinkel + delivery ring: north of the tree (open grass), away from the safe and statue
-- Kerstwinkel stall: NE of the delivery ring (unit direction from the tree, metres), clear of Van Brienenlaan's brick
-- lane north of the tree, which is the race road
local STALL_AT = { 0.41, 0.91, 11.6 }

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
	local lim = GROUND_HALF - 4 -- lim * S is a multiple of 4: cell centres half a cell in sit on the voxel centres
	-- (a block straddling the 4-stud voxels leaves them part-filled, and thin part-filled water renders as blobs)
	for y = -lim + cell / 2, lim, cell do
		local runStart: number? = nil
		local x = -lim + cell / 2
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

-- Trees whose trunk foot ended up above a ditch bank (the water carved after the trees were placed rounds the bank
-- off next to the trunk): sink the tree to the lowest ground right around its trunk, so none floats.
local TREE_SINK = 0.4 -- studs below the ground at the trunk (Vegetation/RaceScenery place trees with this sink)
local function settleTrees(root: Instance): number
	local rp = RaycastParams.new()
	rp.FilterType = Enum.RaycastFilterType.Include
	rp.FilterDescendantsInstances = { workspace.Terrain }
	local function ground(p: Vector3): number?
		local r = workspace:Raycast(p + Vector3.new(0, 40, 0), Vector3.new(0, -80, 0), rp)
		return r and r.Position.Y
	end
	local n = 0
	for _, d in root:GetDescendants() do
		local m = d.Parent
		if d.Name ~= "TrunkCollider" or not (m and m:IsA("Model")) or m.Name == "StreetLight" then
			continue
		end
		local at = m:GetPivot().Position
		local low = ground(at)
		if not low then
			continue
		end
		for k = 0, 5 do
			local a = k * math.pi / 3
			local g = ground(at + Vector3.new(math.cos(a), 0, math.sin(a)) * 1.5)
			if g then
				low = math.min(low, g)
			end
		end
		local drop = at.Y - TREE_SINK - low
		if drop > 0.3 then
			m:PivotTo(m:GetPivot() - Vector3.new(0, math.min(drop, 3), 0))
			n += 1
		end
	end
	return n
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
				GROUND_Y + (if road then 0.1 else 0.08), -- paths tuck under roads where they cross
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

-- ── christmas tree ──────────────────────────────────────────────────────

local function buildChristmasTree(parent: Instance, x: number, y: number)
	local base = CFrame.new(toWorld(x, y, GROUND_Y))
	-- the stored decorated tree mesh (with its own star), plus a glow at the top; else the blocky tree below
	local mesh = PropModels.place(parent, "ChristmasTree", base, { height = 12.5 * S, collider = "trunk" })
	if mesh then
		local _, size = mesh:GetBoundingBox()
		local star = Instance.new("Part")
		star.Name = "StarGlow"
		star.Size = Vector3.new(1, 1, 1)
		star.CFrame = base * CFrame.new(0, size.Y - 1.5, 0)
		star.Transparency = 1
		star.Anchored = true
		star.CanCollide = false
		star.CanQuery = false
		star.CastShadow = false
		local glow = Instance.new("PointLight")
		glow.Color = Color3.fromRGB(255, 215, 60)
		glow.Range = 24
		glow.Brightness = 2
		glow.Parent = star
		star.Parent = mesh
		return
	end
	local m = Geo.model(parent, "ChristmasTree")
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
		-- baubles on the four faces of each (square) layer so they all show
		local perFace = if i <= 2 then 3 elseif i <= 4 then 2 else 1
		for face = 0, 3 do
			local faceCF = layer.CFrame * CFrame.Angles(0, face * math.pi / 2, 0)
			for k = 1, perFace do
				local along = ((k - 0.5) / perFace - 0.5) * w * 0.8 + rng:NextNumber(-0.6, 0.6)
				local ball = part(
					m,
					"Ornament",
					Vector3.new(1.4, 1.4, 1.4),
					faceCF * CFrame.new(along, rng:NextNumber(-h / 5, h / 4), -w / 2 - 0.3),
					palette[rng:NextInteger(1, #palette)],
					Enum.Material.Neon
				)
				ball.Shape = Enum.PartType.Ball
				ball.CanCollide = false
			end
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

-- ── performance pass ──────────────────────────────────────────────────────
-- The map is static scenery: nothing listens for touches, small or flat parts add shadow-map work
-- without a visible shadow, and tiny decor (bulbs, baubles, chains) need no collision or queries.

local function optimise(root: Instance): string
	local touch, shadow, collide, query = 0, 0, 0, 0
	for _, d in root:GetDescendants() do
		if not d:IsA("BasePart") then
			continue
		end
		local keep = d.Name == "GoalZone" -- reserved for goal detection
		if d.CanTouch and not keep then
			d.CanTouch = false
			touch += 1
		end
		local sz = d.Size
		local maxDim = math.max(sz.X, sz.Y, sz.Z)
		local _, _, _, _, _, _, r10, r11, r12 = d.CFrame:GetComponents()
		local height = math.abs(r10) * sz.X + math.abs(r11) * sz.Y + math.abs(r12) * sz.Z
		local top = d.Position.Y + height / 2
		local flatOnGround = height < 0.8 and top < 1.6
		if
			d.CastShadow and (maxDim < 2 or flatOnGround or d.Transparency > 0.5 or d.Material == Enum.Material.Neon)
		then
			d.CastShadow = false
			shadow += 1
		end
		if d.CanCollide and maxDim < 1 then
			d.CanCollide = false
			collide += 1
		end
		if not d.CanCollide and d.CanQuery and not keep then
			d.CanQuery = false
			query += 1
		end
	end
	return string.format("perf: -%d touch, -%d shadow, -%d collide, -%d query", touch, shadow, collide, query)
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
	local pitchBlockers = #blockers -- the first entries are pitches (wide margin, woodland only)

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

	-- vegetation context: everything built so far is a footprint to keep trees off
	local forests = {}
	for _, f in list("forest") do
		if f.closed then
			table.insert(forests, f.pts)
		end
	end
	local linePts = {}
	for _, f in lines do
		table.insert(linePts, f.pts)
	end
	local siteFolder = root:FindFirstChild("Site")
	local builtFolders: { Instance } = {}
	for _, name in { "PitchSurroundings", "Ground", "Courts", "Buildings" } do
		local f = root:FindFirstChild(name)
		if f then
			table.insert(builtFolders, f)
		end
	end
	if siteFolder then
		for _, f in siteFolder:GetChildren() do
			if f.Name ~= "PlantingIslands" and f.Name ~= "SnowBanks" then
				table.insert(builtFolders, f)
			end
		end
	end
	local fixed: { Geo.Box } = table.move(blockers, pitchBlockers + 1, #blockers, 1, {})
	local vegCtx: Vegetation.Context = {
		site = site,
		forests = forests,
		water = waterPolys,
		pitchBoxes = pitchBoxes,
		blockers = blockers,
		fixed = fixed,
		covers = covers,
		lines = linePts,
		builtFolders = builtFolders,
		mapRadius = MAP_RADIUS,
		spacing = opts.treeSpacing,
	}
	local islands = siteFolder and siteFolder:FindFirstChild("PlantingIslands")

	-- christmas tree in the clearing on the grass at the car-park entry (between the access road, the
	-- welcome sign and the first parking rows): seen on arrival, clear of paving, paths and the lane
	local tx, ty = Vegetation.FindOpenSpot(vegCtx, islands, CHRISTMAS_NEAR[1], CHRISTMAS_NEAR[2], 3.5, 4.5)
	buildChristmasTree(root, tx, ty)
	local treeBox = { cx = tx, cy = ty, L = 10, W = 10, a = 0 } -- a small clearing around it
	table.insert(blockers, treeBox)
	table.insert(fixed, treeBox)
	vegCtx.clearView = { tx, ty, 16 }
	-- golden champion statue between the welcome sign and the tree, facing the arrivals like the sign
	local sx, sy = Vegetation.FindOpenSpot(vegCtx, islands, STATUE_NEAR[1], STATUE_NEAR[2], 2.5, 3)
	Statue.Build(root, sx, sy, STATUE_FACE[1], STATUE_FACE[2], personal.statuePlaque)
	local statueBox = { cx = sx, cy = sy, L = 6, W = 6, a = 0 }
	table.insert(blockers, statueBox)
	table.insert(fixed, statueBox)
	-- game-mode hub: Wedstrijdsecretariaat in the board room + scoreboard by the main pitch
	for _, bl in
		ModeHub.Build(root, buildings:FindFirstChild("Clubhouse") :: Instance, {
			pitchFrame = mainFrame,
			pitchBox = mainBox,
			clubSide = clubSide,
		})
	do
		table.insert(blockers, bl)
		table.insert(fixed, bl)
	end
	-- fingerposts to the Wedstrijdsecretariaat (spawn, main entrance) + a hanging sign in the corridor
	for _, bl in Signposts.Build(root, buildings:FindFirstChild("Clubhouse") :: Instance, club.spawnCFrame) do
		table.insert(blockers, bl)
		table.insert(fixed, bl)
	end
	-- Dribbelparcours on pitch 3: four lanes, practice pads and the leaderboard
	print(Dribbelparcours.Build(root, if built[3] then built[3].model else nil))
	-- gift safe under the tree on the statue side, door facing the statue (and the arrivals)
	local ddx, ddy = sx - tx, sy - ty
	local dlen = math.max(math.sqrt(ddx * ddx + ddy * ddy), 0.01)
	ddx, ddy = ddx / dlen, ddy / dlen
	local gx, gy = tx + ddx * SAFE_FROM_TREE, ty + ddy * SAFE_FROM_TREE
	GiftSafe.Build(root, gx, gy, ddx, ddy)
	local safeBox = { cx = gx, cy = gy, L = 3, W = 3, a = 0 }
	table.insert(blockers, safeBox)
	table.insert(fixed, safeBox)
	-- Cadeautjesjacht: delivery ring and Kerstwinkel market stall on the open grass north of the tree
	for _, bl in Kerstwinkel.Build(root, tx, ty, SHOP_DIR[1], SHOP_DIR[2], STALL_AT) do
		table.insert(blockers, bl)
		table.insert(fixed, bl)
	end
	-- Santa's sleigh with reindeer by the tree (stored Creator Store model; skipped when it is missing)
	for _, bl in Sleigh.Build(root, tx, ty) do
		table.insert(blockers, bl)
		table.insert(fixed, bl)
	end
	-- winter decor from stored meshes: snowmen facing the arrivals, present piles under the tree
	local decor = folder(root, "WinterDecor")
	if PropModels.has("Snowman") then
		local face = club.spawnCFrame.Position
		for i, near in SNOWMEN do
			local x, y = Vegetation.FindOpenSpot(vegCtx, islands, near[1], near[2], 1.5, 3)
			local p = toWorld(x, y, GROUND_Y)
			local at = CFrame.lookAt(p, Vector3.new(face.X, p.Y, face.Z + 0.01))
			PropModels.place(decor, "Snowman", at, { height = (1.45 + 0.15 * (i % 3)) * S, collide = true })
			local box = { cx = x, cy = y, L = 2.5, W = 2.5, a = 0 }
			table.insert(blockers, box)
			table.insert(fixed, box)
		end
	end
	if PropModels.has("Presents") then
		local safeAng = math.atan2(ddy, ddx)
		for i, turn in { 110, -105, 180 } do
			local a = safeAng + math.rad(turn)
			local x, y = tx + math.cos(a) * 3.2, ty + math.sin(a) * 3.2
			local p = toWorld(x, y, GROUND_Y)
			local at = CFrame.lookAt(p, toWorld(tx, ty, GROUND_Y)) * CFrame.Angles(0, math.rad(20 * i), 0)
			PropModels.place(decor, "Presents", at, { height = (0.9 - 0.15 * i) * S, shadow = false })
		end
	end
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

	-- trees from the municipal register, woodland fill, hedges on the car-park islands
	local vegSummary = Vegetation.Build(root, vegCtx, islands)
	local perfSummary = optimise(root)
	print(require(script.Parent.RaceTrack).Build(root)) -- race track on the real roads (own terrain + parts)
	-- roadside scenery along the circuit, outside the race road it reads from ClubMap.RaceTrack.Surface (own terrain
	-- for the SE corner + parts); a failure here must not stop the rest of the map
	local sceneryOk, sceneryResult = pcall(function()
		return require(script.Parent.RaceScenery).Build(root)
	end)
	if sceneryOk then
		print(sceneryResult)
	else
		warn("RaceScenery failed: " .. tostring(sceneryResult))
	end

	local settled = settleTrees(root)
	if settled > 0 then
		print(string.format("Trees: %d lowered onto a ditch bank", settled))
	end

	-- SVC Obby high above the club (its own Workspace folder, so the performance pass above leaves it alone);
	-- built last so its launch pad can look for a spot clear of everything else
	local obbySummary = Obby.Build({
		centre = mainFrame.Position,
		launchNear = toWorld(LAUNCH_NEAR[1], LAUNCH_NEAR[2], GROUND_Y),
		launchFace = club.spawnCFrame.Position,
	})

	local parts = 0
	for _, d in root:GetDescendants() do
		if d:IsA("BasePart") then
			parts += 1
		end
	end
	return string.format(
		"Built ClubMap: %d pitches, clubhouse, %d houses, %d parts in %.1fs; %s; %s; %s; %s; %s",
		#soccer,
		houseCount,
		parts,
		os.clock() - started,
		surroundings,
		siteResult.summary,
		vegSummary,
		perfSummary,
		obbySummary
	)
end

return MapBuilder
