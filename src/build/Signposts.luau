--!strict
-- Wayfinding to the Wedstrijdsecretariaat (the game-mode board room at the far end of the ground-floor corridor):
--   * a classic wooden fingerpost beside the spawn in front of the stand, with arms to the pitch-door passage
--     ("Wedstrijdsecretariaat") and to the stand stairway up to the canteen ("Kantine")
--   * one on the paved strip beside the main entrance path on the car-park side, both arms at the front door
--   * a small sign hanging in the corridor just past the pitch-door passage, pointing along the corridor
-- Everything is placed from named parts of the built clubhouse (Passage, Step, EntrancePath, MainEntrance,
-- CorridorWall, BoardRoom) and the spawn, so it follows the building if that moves. Thin, non-colliding arms;
-- the posts stand off the walking lines.

local Geo = require(script.Parent.Geo)

local S = Geo.S
local part = Geo.part

local Signposts = {}

local POST = Color3.fromRGB(110, 78, 50)
local BOARD = Color3.fromRGB(226, 196, 140)
local INK = Color3.fromRGB(20, 28, 56) -- SVC navy
local SVC_RED = Color3.fromRGB(200, 16, 46)
local SNOW = Color3.fromRGB(248, 250, 255)
local WHITE = Color3.fromRGB(246, 246, 242)

local UP = Vector3.yAxis
local POST_HEIGHT = 2.9 -- metres
local ARM_HEIGHT = 0.42
local ARM_THICK = 0.06

local function quiet(p: BasePart): BasePart
	p.CanCollide = false
	p.CanQuery = false
	p.CanTouch = false
	return p
end

local function flat(v: Vector3): Vector3
	local f = Vector3.new(v.X, 0, v.Z)
	return if f.Magnitude > 1e-3 then f.Unit else Vector3.xAxis
end

-- ground height under a point (ignoring the signposts themselves)
local function groundAt(pos: Vector3, ignore: { Instance }, from: number?): number
	local params = RaycastParams.new()
	params.FilterType = Enum.RaycastFilterType.Exclude
	params.FilterDescendantsInstances = ignore
	local hit = workspace:Raycast(Vector3.new(pos.X, from or (pos.Y + 6), pos.Z), Vector3.new(0, -40, 0), params)
	return if hit then hit.Position.Y else pos.Y
end

-- text on both faces of a board, with the arrow pointing at `dir` as each reader sees it
local function arrowText(board: BasePart, text: string, dir: Vector3?, color: Color3, ppS: number)
	for _, face in { Enum.NormalId.Front, Enum.NormalId.Back } do
		local n = board.CFrame:VectorToWorldSpace(Vector3.FromNormalId(face))
		local s = text
		if dir then
			local right = (-n):Cross(UP)
			s = if dir:Dot(right) >= 0 then text .. " →" else "← " .. text
		end
		local l = Geo.label(board, face, s, color, Enum.Font.GothamBlack, ppS)
		l.Size = UDim2.fromScale(0.92, 0.8)
		l.Position = UDim2.fromScale(0.04, 0.1)
	end
end

-- one fingerpost: arms = { { text, target position, length in metres } }, top arm first
local function fingerpost(parent: Instance, name: string, base: Vector3, arms: { { any } }): Model
	local m = Geo.model(parent, name)
	local post = part(
		m,
		"Post",
		Vector3.new(0.16 * S, POST_HEIGHT * S, 0.16 * S),
		CFrame.new(base + UP * (POST_HEIGHT * S / 2)),
		POST,
		Enum.Material.Wood
	)
	post.CanCollide = true -- a real post, but thin
	-- little pyramid cap with snow, red band under the arms
	part(
		m,
		"Cap",
		Vector3.new(0.24 * S, 0.08 * S, 0.24 * S),
		CFrame.new(base + UP * ((POST_HEIGHT + 0.04) * S)),
		POST,
		Enum.Material.Wood
	)
	quiet(
		part(
			m,
			"Snow",
			Vector3.new(0.22 * S, 0.05 * S, 0.22 * S),
			CFrame.new(base + UP * ((POST_HEIGHT + 0.1) * S)),
			SNOW,
			Enum.Material.Snow
		)
	)
	quiet(
		part(
			m,
			"Band",
			Vector3.new(0.17 * S, 0.12 * S, 0.17 * S),
			CFrame.new(base + UP * ((POST_HEIGHT - 1.15 - 0.4 * (#arms - 1)) * S)),
			SVC_RED,
			Enum.Material.SmoothPlastic
		)
	)
	for i, arm in arms do
		local text, target, len = arm[1] :: string, arm[2] :: Vector3, arm[3] :: number
		local y = (POST_HEIGHT - 0.35 - (i - 1) * 0.52) * S
		local dir = flat(target - base)
		local mid = base + UP * y + dir * ((len / 2 + 0.05) * S)
		-- board: X along the arm, Z = its faces
		local cf = CFrame.fromMatrix(mid, dir, UP)
		local board =
			quiet(part(m, "Arm", Vector3.new(len * S, ARM_HEIGHT * S, ARM_THICK * S), cf, BOARD, Enum.Material.Wood))
		arrowText(board, text, dir, INK, 40)
		-- pointed tip: a square turned 45 degrees, half sticking out past the end of the board
		local tipSize = ARM_HEIGHT / math.sqrt(2) * S
		quiet(
			part(
				m,
				"ArmTip",
				Vector3.new(tipSize, tipSize, ARM_THICK * 0.9 * S),
				cf * CFrame.new(len * S / 2, 0, 0) * CFrame.Angles(0, 0, math.rad(45)),
				BOARD,
				Enum.Material.Wood
			)
		)
		-- a thin red edge along the top
		quiet(
			part(
				m,
				"ArmEdge",
				Vector3.new(len * S, 0.04 * S, ARM_THICK * 1.2 * S),
				cf * CFrame.new(0, (ARM_HEIGHT / 2 - 0.02) * S, 0),
				SVC_RED,
				Enum.Material.SmoothPlastic
			)
		)
	end
	return m
end

-- all BaseParts named `name` under `root`
local function named(root: Instance, name: string): { BasePart }
	local out = {}
	for _, d in root:GetDescendants() do
		if d.Name == name and d:IsA("BasePart") then
			table.insert(out, d)
		end
	end
	return out
end

local function centre(parts: { BasePart }): Vector3?
	if #parts == 0 then
		return nil
	end
	local sum = Vector3.zero
	for _, p in parts do
		sum += p.Position
	end
	return sum / #parts
end

-- returns small blocker boxes (map metres) so trees keep clear
function Signposts.Build(root: Instance, clubhouse: Instance, spawnCF: CFrame): { Geo.Box }
	local folder = Geo.folder(root, "Signposts")
	local blockers: { Geo.Box } = {}
	if not clubhouse:IsA("Model") then
		warn("Signposts: no clubhouse model")
		return blockers
	end
	local ch = clubhouse :: Model
	local frame = ch:GetPivot() -- X along the building, +Z towards the pitch
	local function L(v: Vector3): Vector3
		return frame:PointToObjectSpace(v)
	end
	local function W(x: number, z: number): Vector3
		return frame:PointToWorldSpace(Vector3.new(x, 0, z))
	end
	local function block(pos: Vector3)
		table.insert(blockers, { cx = pos.X / S, cy = -pos.Z / S, L = 1.5, W = 1.5, a = 0 })
	end
	local ignore: { Instance } = { folder }

	-- where the office door is (along the building)
	local office = named(ch, "BoardRoom")[1]
	local officeX = if office then L(office.Position).X else nil

	-- ── 1: beside the spawn, between it and the nearest stand stairway ──
	local passage = named(ch, "Passage")[1]
	local spawnL = L(spawnCF.Position)
	local foot: Vector3? = nil
	do
		local best = math.huge
		for _, st in named(ch, "Step") do
			local l = L(st.Position)
			if l.Z > 2 * S and st.Size.Y < 0.4 * S then -- the bottom step of a stand stairway
				local d = math.abs(l.X - spawnL.X)
				if d < best then
					best = d
					foot = l
				end
			end
		end
	end
	if passage then
		local pl = L(passage.Position)
		local passageEnd = W(pl.X, pl.Z + passage.Size.Z / 2)
		local px = if foot then (spawnL.X + foot.X) / 2 else spawnL.X + 4.5 * S
		local base = W(px, spawnL.Z + 0.3 * S)
		base = Vector3.new(base.X, groundAt(base, ignore), base.Z)
		local arms = { { "Wedstrijdsecretariaat", passageEnd, 2.5 } }
		if foot then
			table.insert(arms, { "Kantine", W(foot.X, foot.Z), 1.3 })
		end
		fingerpost(folder, "WegwijzerVeld", base, arms)
		block(base)
	else
		warn("Signposts: stand passage not found, spawn signpost skipped")
	end

	-- ── 2: car-park side, on the paved strip beside the entrance path ──
	local path = named(ch, "EntrancePath")[1]
	local door = centre(named(ch, "MainEntrance"))
	if path and door then
		local pl, dl = L(path.Position), L(door)
		local side = if officeX and officeX < pl.X then 1 else -1 -- stand on the side away from the office end
		local x = pl.X + side * (path.Size.X / 2 + 1.3 * S)
		local z = (pl.Z + dl.Z) / 2
		local base = W(x, z)
		base = Vector3.new(base.X, groundAt(base, ignore), base.Z)
		fingerpost(folder, "WegwijzerIngang", base, {
			{ "Wedstrijdsecretariaat", door, 2.5 },
			{ "Kantine", door, 1.3 },
		})
		block(base)
	else
		warn("Signposts: main entrance not found, entrance signpost skipped")
	end

	-- ── 3: hanging corridor sign just past the pitch-door passage ──
	local walls = named(ch, "CorridorWall")
	if passage and officeX and #walls > 0 then
		local zMin, zMax = math.huge, -math.huge
		for _, w in walls do
			local z = L(w.Position).Z
			zMin, zMax = math.min(zMin, z), math.max(zMax, z)
		end
		local pl = L(passage.Position)
		local towards = if officeX > pl.X then 1 else -1
		local width = 2.4 * S
		local x = pl.X + towards * (passage.Size.X / 2 + width / 2 + 0.1 * S)
		local z = (zMin + zMax) / 2
		local probe = W(x, z)
		local floorY = groundAt(Vector3.new(probe.X, frame.Position.Y, probe.Z), ignore, frame.Position.Y + 1 * S)
		local params = RaycastParams.new()
		params.FilterType = Enum.RaycastFilterType.Exclude
		params.FilterDescendantsInstances = ignore
		local up = workspace:Raycast(Vector3.new(probe.X, floorY + 1, probe.Z), Vector3.new(0, 4 * S, 0), params)
		local ceilY = if up then up.Position.Y else floorY + 2.85 * S
		local signY = math.min(floorY + 2.4 * S, ceilY - 0.35 * S)
		local m = Geo.model(folder, "GangBord")
		local cf = CFrame.fromMatrix(Vector3.new(probe.X, signY, probe.Z), frame.XVector, UP)
		local plate =
			quiet(part(m, "Plate", Vector3.new(width, 0.42 * S, 0.05 * S), cf, INK, Enum.Material.SmoothPlastic))
		arrowText(plate, "Wedstrijdsecretariaat", frame.XVector * towards, WHITE, 40)
		quiet(
			part(
				m,
				"Stripe",
				Vector3.new(width, 0.05 * S, 0.06 * S),
				cf * CFrame.new(0, -0.21 * S, 0),
				SVC_RED,
				Enum.Material.SmoothPlastic
			)
		)
		local rodLen = math.max(ceilY - (signY + 0.21 * S), 0.1)
		for _, dx in { -0.4, 0.4 } do
			quiet(
				part(
					m,
					"Rod",
					Vector3.new(0.03 * S, rodLen, 0.03 * S),
					cf * CFrame.new(dx * width, 0.21 * S + rodLen / 2, 0),
					Color3.fromRGB(150, 150, 155),
					Enum.Material.Metal
				)
			)
		end
	end

	for _, d in folder:GetDescendants() do
		if d:IsA("BasePart") then
			d.CastShadow = d.Name == "Post" or d.Name == "Arm"
		end
	end
	return blockers
end

return Signposts
