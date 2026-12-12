--!strict
-- Santa's sleigh with flying reindeer as decoration by the big Christmas tree, from the stored Creator Store model
-- ServerStorage.Assets.KerstSlee (not in git, like ChampionStatue). Nothing is built when the asset is missing.
--
-- The spot is searched around the tree: ring positions at growing distances, the sleigh's long axis along the ring
-- (as if circling in to land), on the ground first and otherwise hovering a little higher. A spot is rejected when
-- it overlaps a part that is already built (cars, bins, lamp posts...) or comes near the gift safe, the statue,
-- the Kerstwinkel or the delivery ring. Returns a blocker box (map metres) so the woodland fill keeps clear.

local ServerStorage = game:GetService("ServerStorage")

local Geo = require(script.Parent.Geo)

local S = Geo.S

local Sleigh = {}

local RADII = { 24, 30, 36, 42, 48 } -- studs from the tree centre to the sleigh centre
local ANGLES = 16 -- candidate directions around the tree
local LIFTS = { 0, 3, 6, 10 } -- studs above the ground: sitting, then hovering as if landing
local KEEP_OUT = 4 -- studs of clearance around the protected landmarks
local PROTECTED = { "GiftSafe", "ChampionStatue", "Kerstwinkel", "Bezorgplek", "ChristmasTree" }

type Box = { cf: CFrame, size: Vector3 }

-- do two oriented boxes overlap? (separating axis test on the 15 axes)
local function boxesOverlap(a: Box, b: Box): boolean
	local axes = {
		a.cf.XVector,
		a.cf.YVector,
		a.cf.ZVector,
		b.cf.XVector,
		b.cf.YVector,
		b.cf.ZVector,
	}
	for _, u in { a.cf.XVector, a.cf.YVector, a.cf.ZVector } do
		for _, v in { b.cf.XVector, b.cf.YVector, b.cf.ZVector } do
			local c = u:Cross(v)
			if c.Magnitude > 1e-4 then
				table.insert(axes, c.Unit)
			end
		end
	end
	local d = b.cf.Position - a.cf.Position
	local function radius(box: Box, axis: Vector3): number
		local h = box.size / 2
		return math.abs(box.cf.XVector:Dot(axis)) * h.X
			+ math.abs(box.cf.YVector:Dot(axis)) * h.Y
			+ math.abs(box.cf.ZVector:Dot(axis)) * h.Z
	end
	for _, axis in axes do
		if math.abs(d:Dot(axis)) > radius(a, axis) + radius(b, axis) then
			return false
		end
	end
	return true
end

function Sleigh.Build(root: Instance, treeX: number, treeY: number): { Geo.Box }
	local assets = ServerStorage:FindFirstChild("Assets")
	local src = assets and assets:FindFirstChild("KerstSlee")
	if not (src and src:IsA("Model")) then
		return {} -- no stored model: no sleigh
	end
	local sleigh = src:Clone()
	sleigh.Name = "KerstSlee"
	for _, d in sleigh:GetDescendants() do
		-- it came from a "claim booth": drop its scripts, price/text signs, prompts and sounds
		if
			d:IsA("LuaSourceContainer")
			or d:IsA("LayerCollector")
			or d:IsA("ProximityPrompt")
			or d:IsA("ClickDetector")
			or d:IsA("Sound")
		then
			d:Destroy()
		elseif d:IsA("Seat") or d:IsA("VehicleSeat") then
			d.Disabled = true
		elseif d:IsA("Humanoid") then
			d.DisplayDistanceType = Enum.HumanoidDisplayDistanceType.None
		elseif d:IsA("BasePart") then
			d.Anchored = true
			d.CanCollide = false
			d.CanTouch = false
		end
	end
	-- the model's bounding box: long axis X, reindeer at -X (the front)
	local bbCF, size = sleigh:GetBoundingBox()
	local pivotInBox = bbCF:ToObjectSpace(sleigh:GetPivot())

	local centre = Geo.toWorld(treeX, treeY, 0)
	local ground = Vector3.new(centre.X, Geo.GROUND_Y, centre.Z)
	local protected: { Box } = {}
	local ignore: { Instance } = {}
	for _, name in PROTECTED do
		local m = root:FindFirstChild(name)
		if m and m:IsA("Model") then
			local cf, s = m:GetBoundingBox()
			table.insert(protected, { cf = cf, size = s + Vector3.one * (2 * KEEP_OUT) })
			table.insert(ignore, m)
		end
	end
	local groundFolder = root:FindFirstChild("Ground")
	if groundFolder then
		table.insert(ignore, groundFolder)
	end
	local site = root:FindFirstChild("Site")
	local params = OverlapParams.new()
	params.FilterType = Enum.RaycastFilterType.Exclude
	params.FilterDescendantsInstances = ignore
	params.RespectCanCollide = false

	local function free(box: Box): boolean
		for _, p in protected do
			if boxesOverlap(box, p) then
				return false
			end
		end
		-- nothing in the way at its height ..
		if #workspace:GetPartBoundsInBox(box.cf, box.size, params) > 0 then
			return false
		end
		-- .. and only grass or snow under it: no road, car park or footpath, even when it hovers
		if site then
			local bottom = box.cf.Position.Y - box.size.Y / 2
			local column = CFrame.new(box.cf.Position.X, (bottom + Geo.GROUND_Y - 2) / 2, box.cf.Position.Z)
				* box.cf.Rotation
			local colSize = Vector3.new(box.size.X, bottom - Geo.GROUND_Y + 2, box.size.Z)
			local siteOnly = OverlapParams.new()
			siteOnly.FilterType = Enum.RaycastFilterType.Include
			siteOnly.FilterDescendantsInstances = { site }
			siteOnly.RespectCanCollide = false
			if #workspace:GetPartBoundsInBox(column, colSize, siteOnly) > 0 then
				return false
			end
		end
		return true
	end

	local chosen: CFrame? = nil
	for _, lift in LIFTS do
		for _, r in RADII do
			for i = 0, ANGLES - 1 do
				local a = (i / ANGLES) * math.pi * 2
				local out = Vector3.new(math.cos(a), 0, math.sin(a))
				local along = Vector3.new(-out.Z, 0, out.X) -- tangent: circling round the tree
				local pos = ground + out * r + Vector3.new(0, lift + size.Y / 2 + 0.05, 0)
				-- box X along the tangent, with the reindeer (-X) leading
				local cf = CFrame.fromMatrix(pos, -along, Vector3.yAxis)
				local test: Box = { cf = cf, size = size + Vector3.new(1, -0.2, 1) }
				if free(test) then
					chosen = cf
					break
				end
			end
			if chosen then
				break
			end
		end
		if chosen then
			break
		end
	end
	if not chosen then
		-- nowhere free nearby: fly high over the tree instead
		chosen = CFrame.new(ground + Vector3.new(0, 44 + size.Y / 2, 0))
	end
	local place = chosen :: CFrame
	sleigh:PivotTo(place * pivotInBox)
	sleigh:SetAttribute("Lift", place.Position.Y - size.Y / 2 - Geo.GROUND_Y)
	sleigh.Parent = root

	local dir = place.XVector
	return {
		{
			cx = place.Position.X / S,
			cy = -place.Position.Z / S,
			L = size.X / S + 2,
			W = size.Z / S + 2,
			a = math.atan2(-dir.Z, dir.X),
		},
	}
end

return Sleigh
