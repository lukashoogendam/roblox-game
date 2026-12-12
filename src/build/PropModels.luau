--!strict
-- Real 3D props for the builders: meshes stored in the place under ServerStorage.Assets.Props (not in git; AI
-- generations and Creator Store models, scripts stripped). Builders keep the placement logic and ask for a model
-- by name, with their old blocky build as the fallback when the asset is missing:
--
--     PropModels.build(parent, "Bench", cf, { height = 0.85 * S, collide = true }, function()
--         return oldBlockyBench(parent, cf)
--     end)
--
-- Stored props are Models whose pivot sits at the foot of the object (upright, ground contact), with optional
-- attributes: Height (studs at stored scale), TrunkRadius (for trees: the invisible trunk collider).
-- Placing a prop: clone, scale to the requested size, anchor, set collision/shadows, and put its lowest point
-- on the target CFrame (which carries the position on the ground and the yaw).

local ServerStorage = game:GetService("ServerStorage")

local PropModels = {}

export type Options = {
	height: number?, -- target height in studs (bounding box)
	width: number?, -- target largest horizontal size in studs (used when height is not given)
	scale: number?, -- extra factor on top of height/width (or on the stored size)
	collide: boolean?, -- every part collides (default false: decoration only)
	collider: string?, -- "trunk": an invisible collision cylinder up the trunk (TrunkRadius attribute)
	shadow: boolean?, -- cast shadows (default true)
	fidelity: Enum.RenderFidelity?, -- lower detail for far/many items
	sink: number?, -- studs pushed into the ground (roots, uneven bases)
	name: string?, -- instance name of the clone (default: the prop name)
}

type Info = { src: Model, h: number, w: number, bottom: number }

local cache: { [string]: Info | false } = {}
local variantCache: { [string]: { string } } = {}

local function propsFolder(): Instance?
	local assets = ServerStorage:FindFirstChild("Assets")
	return assets and assets:FindFirstChild("Props")
end

local function info(name: string): Info?
	local c = cache[name]
	if c ~= nil then
		return c or nil
	end
	local folder = propsFolder()
	local src = folder and folder:FindFirstChild(name)
	if not (src and src:IsA("Model") and src:FindFirstChildWhichIsA("BasePart", true)) then
		cache[name] = false
		return nil
	end
	local bb, size = src:GetBoundingBox()
	local rel = src:GetPivot():PointToObjectSpace(bb.Position)
	local i: Info = {
		src = src,
		h = size.Y,
		w = math.max(size.X, size.Z),
		bottom = rel.Y - size.Y / 2,
	}
	cache[name] = i
	return i
end

-- forget what was looked up (the rebuild runs on a fresh require, but a long session may swap assets)
function PropModels.reset()
	table.clear(cache)
	table.clear(variantCache)
end

function PropModels.has(name: string): boolean
	return info(name) ~= nil
end

-- names of the stored variants `<prefix>1`, `<prefix>2`, ... in order
function PropModels.variants(prefix: string): { string }
	local v = variantCache[prefix]
	if v then
		return v
	end
	v = {}
	local folder = propsFolder()
	if folder then
		for _, c in folder:GetChildren() do
			if c:IsA("Model") and string.match(c.Name, "^" .. prefix .. "%d+$") then
				table.insert(v, c.Name)
			end
		end
		table.sort(v)
	end
	variantCache[prefix] = v
	return v
end

-- a variant chosen by r in [0, 1) (deterministic: pass a hash of the position), or nil if none is stored
function PropModels.pick(prefix: string, r: number): string?
	local v = PropModels.variants(prefix)
	if #v == 0 then
		return nil
	end
	return v[math.clamp(math.floor(r * #v) + 1, 1, #v)]
end

-- Clone prop `name` into `parent` standing on `at` (position on the ground, yaw). Returns nil when not stored.
function PropModels.place(parent: Instance, name: string, at: CFrame, opts: Options?): Model?
	local i = info(name)
	if not i then
		return nil
	end
	local o: Options = opts or {}
	local k = o.scale or 1
	if o.height then
		k *= o.height / i.h
	elseif o.width then
		k *= o.width / i.w
	end
	local m = i.src:Clone()
	m.Name = o.name or name
	for _, d in m:GetDescendants() do
		if d:IsA("LuaSourceContainer") or d:IsA("PackageLink") then
			d:Destroy()
		end
	end
	if math.abs(k - 1) > 1e-3 then
		m:ScaleTo(m:GetScale() * k)
	end
	local collide = o.collide == true
	local shadow = o.shadow ~= false
	for _, d in m:GetDescendants() do
		if d:IsA("BasePart") then
			d.Anchored = true
			d.CanCollide = collide
			d.CanTouch = false
			d.CanQuery = collide
			d.CastShadow = shadow
			if o.fidelity and d:IsA("MeshPart") then
				pcall(function()
					(d :: MeshPart).RenderFidelity = o.fidelity :: Enum.RenderFidelity
				end)
			end
		end
	end
	m:PivotTo(at * CFrame.new(0, -i.bottom * k - (o.sink or 0), 0))
	if o.collider == "trunk" then
		local r = (i.src:GetAttribute("TrunkRadius") :: number? or i.h * 0.03) * k
		local h = i.h * k * 0.3
		local trunk = Instance.new("Part")
		trunk.Name = "TrunkCollider"
		trunk.Shape = Enum.PartType.Cylinder
		trunk.Size = Vector3.new(h, r * 2, r * 2)
		trunk.CFrame = at * CFrame.new(0, h / 2, 0) * CFrame.Angles(0, 0, math.pi / 2)
		trunk.Anchored = true
		trunk.Transparency = 1
		trunk.CastShadow = false
		trunk.CanTouch = false
		trunk.Parent = m
	end
	m.Parent = parent
	return m
end

-- "use model X here, else build the old blocky version": the prop when stored, otherwise the fallback's result
function PropModels.build(
	parent: Instance,
	name: string,
	at: CFrame,
	opts: Options?,
	fallback: () -> Instance?
): Instance?
	local m = PropModels.place(parent, name, at, opts)
	if m then
		return m
	end
	return fallback()
end

return PropModels
