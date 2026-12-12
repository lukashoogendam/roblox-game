--!strict
-- Builds a race car: one invisible collision box (the Chassis, PrimaryPart) with a seat, a VectorForce and a Torque
-- the driver's client steers through (raycast suspension in Client.RaceDrive), and a cosmetic look: the AI car
-- body stored under ServerStorage.Assets.Props (CarN, like the parked cars in Site.luau), a rear wing and a roof
-- number in the livery colours, and a name tag. Wheels, smoke and engine sound are client-side (Client.RaceCars).
-- Front = local -Z. The chassis centre rides RIDE studs above the road.

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local ServerStorage = game:GetService("ServerStorage")

local RaceConfig = require(ReplicatedStorage.Shared.RaceConfig)

local Car = {}

local C = RaceConfig.Car
local P = RaceConfig.PARTS
Car.RIDE = RaceConfig.ride()

export type Car = { model: Model, root: Part, seat: Seat, owner: Player, livery: number }

local PropModels: any = nil
do
	local build = ServerStorage:FindFirstChild("Build")
	local mod = build and build:FindFirstChild("PropModels")
	if mod and mod:IsA("ModuleScript") then
		local ok, res = pcall(require, mod)
		if ok then
			PropModels = res
		end
	end
end

local function folder(): Folder
	local f = workspace:FindFirstChild(RaceConfig.CARS)
	if f and f:IsA("Folder") then
		return f
	end
	local nf = Instance.new("Folder")
	nf.Name = RaceConfig.CARS
	nf.Parent = workspace
	return nf
end

local function weld(root: BasePart, p: BasePart)
	local w = Instance.new("WeldConstraint")
	w.Part0 = root
	w.Part1 = p
	w.Parent = p
end

local function cosmetic(p: BasePart)
	p.Anchored = false
	p.CanCollide = false
	p.CanTouch = false
	p.CanQuery = false
	p.Massless = true
end

local function block(
	parent: Instance,
	name: string,
	size: Vector3,
	cf: CFrame,
	color: Color3,
	mat: Enum.Material?
): Part
	local p = Instance.new("Part")
	p.Name = name
	p.Size = size
	p.CFrame = cf
	p.Color = color
	p.Material = mat or Enum.Material.SmoothPlastic
	p.TopSurface = Enum.SurfaceType.Smooth
	p.BottomSurface = Enum.SurfaceType.Smooth
	cosmetic(p)
	p.Parent = parent
	return p
end

-- height of the body's top surface above `foot` at local (x, z), or nil when the ray misses
local function bodyHeight(body: Instance, foot: CFrame, x: number, z: number): number?
	local params = RaycastParams.new()
	params.FilterType = Enum.RaycastFilterType.Include
	params.FilterDescendantsInstances = { body }
	local from = foot * CFrame.new(x, 12, z)
	local res = workspace:Raycast(from.Position, -foot.UpVector * 12, params)
	if not res then
		return nil
	end
	return foot:PointToObjectSpace(res.Position).Y
end

-- (re)build the cosmetic look of the car for livery `index`
function Car.dress(car: Car, index: number)
	local livery = RaceConfig.LIVERIES[index] or RaceConfig.LIVERIES[1]
	car.livery = index
	local old = car.model:FindFirstChild("Look")
	if old then
		old:Destroy()
	end
	local look = Instance.new("Model")
	look.Name = "Look"
	local root = car.root
	local foot = root.CFrame * CFrame.new(0, -Car.RIDE, 0)
	local body: Instance? = nil
	if PropModels and PropModels.has(livery.body) then
		body = PropModels.place(look, livery.body, foot, { fit = C.bodyFit, name = "Body" })
	end
	if body then
		for _, d in body:GetDescendants() do
			if d:IsA("BasePart") then
				d.CanQuery = true -- for the height probes below; cosmetic() turns it off again
			end
		end
		look.Parent = workspace -- raycasts need it in the world for a moment
	else
		-- blocky fallback: a low body and a glass cabin
		body = block(look, "Body", Vector3.new(C.bodyFit.X, 1.6, C.bodyFit.Z), foot * CFrame.new(0, 1.5, 0), livery.dot)
		block(
			look,
			"Cabin",
			Vector3.new(C.bodyFit.X - 0.6, 1.4, 6),
			foot * CFrame.new(0, 3.0, 0.6),
			Color3.fromRGB(40, 48, 58),
			Enum.Material.Glass
		).Transparency =
			0.3
		look.Parent = workspace
	end
	assert(body, "car body")
	local roofY = bodyHeight(body, foot, 0, 0.8) or 4.2
	local trunkY = bodyHeight(body, foot, 0, C.bodyFit.Z / 2 - 1.0) or 3.2
	local accent = livery.accent or Color3.new(1, 1, 1)
	-- rear wing on two posts
	local wingY = trunkY + 0.9
	local wingZ = C.bodyFit.Z / 2 - 0.9
	block(look, "Wing", Vector3.new(C.bodyFit.X - 0.3, 0.18, 1.3), foot * CFrame.new(0, wingY, wingZ), accent)
	for _, sx in { -1, 1 } do
		block(
			look,
			"WingPost",
			Vector3.new(0.2, 0.95, 0.5),
			foot * CFrame.new(sx * 1.4, trunkY + 0.42, wingZ),
			Color3.fromRGB(25, 25, 30)
		)
		block(
			look,
			"WingPlate",
			Vector3.new(0.12, 0.6, 1.4),
			foot * CFrame.new(sx * (C.bodyFit.X / 2 - 0.15), wingY + 0.15, wingZ),
			accent
		)
	end
	-- roof number board
	local board = block(
		look,
		"RoofNumber",
		Vector3.new(2.2, 0.12, 1.6),
		foot * CFrame.new(0, roofY + 0.04, 0.8),
		Color3.new(1, 1, 1)
	)
	local gui = Instance.new("SurfaceGui")
	gui.Face = Enum.NormalId.Top
	gui.CanvasSize = Vector2.new(220, 160)
	gui.LightInfluence = 0.5
	gui.Parent = board
	local label = Instance.new("TextLabel")
	label.Size = UDim2.fromScale(1, 1)
	label.BackgroundColor3 = Color3.new(1, 1, 1)
	label.TextColor3 = livery.dot
	label.Font = Enum.Font.GothamBlack
	label.TextScaled = true
	label.Text = livery.number or tostring(index)
	label.Rotation = 180 -- readable from behind the car
	label.Parent = gui
	-- name tag for the other racers
	local owner = car.owner
	local tag = Instance.new("BillboardGui")
	tag.Name = "NameTag"
	tag.Size = UDim2.fromOffset(160, 30)
	tag.StudsOffsetWorldSpace = Vector3.new(0, roofY + 2.5, 0)
	tag.MaxDistance = 260
	tag.AlwaysOnTop = false
	tag.Adornee = root
	tag.Parent = look
	local name = Instance.new("TextLabel")
	name.Size = UDim2.fromScale(1, 1)
	name.BackgroundColor3 = Color3.fromRGB(20, 28, 56)
	name.BackgroundTransparency = 0.25
	name.TextColor3 = Color3.new(1, 1, 1)
	name.Font = Enum.Font.GothamBold
	name.TextScaled = true
	name.Text = owner.DisplayName
	name.Parent = tag
	local corner = Instance.new("UICorner")
	corner.CornerRadius = UDim.new(0.5, 0)
	corner.Parent = name
	local stroke = Instance.new("UIStroke")
	stroke.Color = livery.dot
	stroke.Thickness = 2
	stroke.ApplyStrokeMode = Enum.ApplyStrokeMode.Border
	stroke.Parent = name
	for _, d in look:GetDescendants() do
		if d:IsA("BasePart") then
			cosmetic(d)
			d.Anchored = false
			weld(root, d)
		end
	end
	look.Parent = car.model
	car.model:SetAttribute("Livery", index)
	car.model:SetAttribute("Color", livery.dot)
end

-- build a car for `owner` with its chassis centre at `cf` (anchored until the race starts)
function Car.build(owner: Player, cf: CFrame, liveryIndex: number): Car
	local model = Instance.new("Model")
	model.Name = "RaceCar_" .. owner.UserId
	model.ModelStreamingMode = Enum.ModelStreamingMode.Persistent

	local root = Instance.new("Part")
	root.Name = P.root
	root.Size = C.chassis
	root.CFrame = cf
	root.Transparency = 1
	root.CastShadow = false
	root.CanTouch = false
	root.Anchored = true
	-- light, frictionless and dead (no bounce): the client's forces do the driving, bumps never launch anyone
	root.CustomPhysicalProperties = PhysicalProperties.new(0.6, 0, 0, 100, 100)
	root.Parent = model
	model.PrimaryPart = root

	local seat = Instance.new("Seat")
	seat.Name = P.seat
	seat.Size = Vector3.new(1.6, 0.2, 1.6)
	seat.CFrame = cf * CFrame.new(-1.05, -Car.RIDE + 0.4, 0.6)
	seat.Transparency = 1
	seat.CanCollide = false
	seat.CanTouch = false -- sitting is done by the server only
	seat.CanQuery = false
	seat.Massless = true
	seat.Anchored = false
	seat.Parent = model
	weld(root, seat)

	local att = Instance.new("Attachment")
	att.Name = P.attachment
	att.Parent = root
	local force = Instance.new("VectorForce")
	force.Name = P.force
	force.Attachment0 = att
	force.RelativeTo = Enum.ActuatorRelativeTo.World
	force.ApplyAtCenterOfMass = true
	force.Force = Vector3.zero
	force.Parent = root
	local torque = Instance.new("Torque")
	torque.Name = P.torque
	torque.Attachment0 = att
	torque.RelativeTo = Enum.ActuatorRelativeTo.World
	torque.Torque = Vector3.zero
	torque.Parent = root

	model:SetAttribute("OwnerId", owner.UserId)
	local car: Car = { model = model, root = root, seat = seat, owner = owner, livery = liveryIndex }
	model.Parent = folder()
	Car.dress(car, liveryIndex)
	return car
end

-- put the owner's character in the driver's seat (from anywhere)
function Car.seat(car: Car): boolean
	local char = car.owner.Character
	local hum = char and char:FindFirstChildOfClass("Humanoid")
	if not char or not hum or hum.Health <= 0 then
		return false
	end
	if hum.SeatPart == car.seat then
		return true
	end
	local old = hum.SeatPart
	if old then
		local w = old:FindFirstChild("SeatWeld")
		if w then
			w:Destroy()
		end
	end
	for _, d in char:GetDescendants() do
		if d:IsA("BasePart") then
			-- the driver adds no weight (keeps the handling the same for everyone) and no collisions
			if d:GetAttribute("RaceMassless") == nil then
				d:SetAttribute("RaceMassless", d.Massless)
			end
			d.Massless = true
		end
	end
	char:PivotTo(car.seat.CFrame * CFrame.new(0, 2.5, 0))
	car.seat:Sit(hum)
	return true
end

-- give the driver's client the physics (after the car is unanchored)
function Car.handOver(car: Car)
	if car.root.Anchored or not car.root:IsDescendantOf(workspace) then
		return
	end
	if car.owner.Parent == Players then
		pcall(function()
			car.root:SetNetworkOwner(car.owner)
		end)
	end
end

-- take the driver out and undo the character tweaks
function Car.release(car: Car)
	local char = car.owner.Character
	local hum = char and char:FindFirstChildOfClass("Humanoid")
	local w = car.seat:FindFirstChild("SeatWeld")
	if w then
		w:Destroy()
	end
	if hum then
		hum.Sit = false
	end
	if char then
		for _, d in char:GetDescendants() do
			if d:IsA("BasePart") then
				local m = d:GetAttribute("RaceMassless")
				if m ~= nil then
					d.Massless = m == true
					d:SetAttribute("RaceMassless", nil)
				end
			end
		end
	end
end

function Car.destroy(car: Car)
	Car.release(car)
	car.model:Destroy()
end

return Car
