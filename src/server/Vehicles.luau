--!strict
-- Turns the parked cars ("DrivableCar") and bikes ("Bicycle") the map builder placed into rideable vehicles.
-- Each vehicle is one welded body. It stays anchored while parked; when someone sits in it, it is unanchored and
-- the driver's client gets network ownership and steers it (client Driving module) with a planar LinearVelocity
-- (no sideways slip, gravity stays free) and an AlignOrientation that holds it upright. Wheels are frictionless
-- colliders, so the body slides over the ground and climbs kerbs. Left alone, it settles and re-anchors; after
-- VehicleConfig.RESET_AFTER seconds away from its spot (or at once if it fell off the map) it returns home.

local CollectionService = game:GetService("CollectionService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local ModeShared = require(ReplicatedStorage.Shared.ModeShared)
local VehicleConfig = require(ReplicatedStorage.Shared.VehicleConfig)
local Remotes = require(script.Parent.Remotes)

type Vehicle = {
	model: Model,
	root: BasePart,
	seat: VehicleSeat,
	prompt: ProximityPrompt,
	velocity: LinearVelocity,
	align: AlignOrientation,
	home: CFrame,
	lastUsed: number,
	occupied: boolean,
}

local Vehicles = {}

local SLIDE = PhysicalProperties.new(0.7, 0, 0, 100, 100) -- density, friction, elasticity, weights
local vehicles: { Vehicle } = {}

local function levelYaw(cf: CFrame): CFrame
	local look = cf.LookVector
	local flatLook = Vector3.new(look.X, 0, look.Z)
	if flatLook.Magnitude < 0.1 then
		return CFrame.new()
	end
	return CFrame.lookAlong(Vector3.zero, flatLook.Unit)
end

local function park(v: Vehicle, at: CFrame?)
	v.velocity.PlaneVelocity = Vector2.zero
	v.root.Anchored = true
	if at then
		v.model:PivotTo(at)
	end
	v.root.AssemblyLinearVelocity = Vector3.zero
	v.root.AssemblyAngularVelocity = Vector3.zero
	v.align.CFrame = levelYaw(v.root.CFrame)
end

local function onOccupant(v: Vehicle)
	local hum = v.seat.Occupant
	v.lastUsed = os.clock()
	v.prompt.Enabled = hum == nil
	if hum then
		v.occupied = true
		v.align.CFrame = levelYaw(v.root.CFrame)
		v.velocity.PlaneVelocity = Vector2.zero
		-- let the seat weld pull the rider onto the still-anchored seat first; unanchoring at once lets the
		-- light bike be yanked towards the rider instead
		task.delay(0.2, function()
			if v.seat.Occupant ~= hum then
				return
			end
			v.root.Anchored = false
			local player = Players:GetPlayerFromCharacter(hum.Parent)
			if player then
				v.root:SetNetworkOwner(player)
			end
		end)
	else
		v.occupied = false
		-- the client changed these locally; the server's copies take over again
		v.velocity.PlaneVelocity = Vector2.zero
		v.align.CFrame = levelYaw(v.root.CFrame)
		if not v.root.Anchored then
			v.root:SetNetworkOwner(nil)
		end
	end
end

local function setup(model: Instance, kind: VehicleConfig.Tuning)
	if not model:IsA("Model") or not model:IsDescendantOf(workspace) then
		return
	end
	local root = model.PrimaryPart
	local seat = model:FindFirstChild(kind.seat)
	if not root or not seat or not seat:IsA("VehicleSeat") or root:FindFirstChild(VehicleConfig.ATTACHMENT) then
		return
	end
	-- one rigid body: everything welded to the anchored root
	for _, d in model:GetDescendants() do
		if d:IsA("BasePart") and d ~= root then
			local w = Instance.new("WeldConstraint")
			w.Part0 = root
			w.Part1 = d
			w.Parent = d
			d.Anchored = false
			if d.CanCollide then
				d.CustomPhysicalProperties = SLIDE
			end
		end
	end
	root.CustomPhysicalProperties = SLIDE
	seat.Disabled = false
	seat.CanTouch = false -- sit through the prompt only, not by walking into a parked car

	local att = Instance.new("Attachment")
	att.Name = VehicleConfig.ATTACHMENT
	-- with RelativeTo = Attachment0 the velocity plane is the attachment's X (primary) and Y (secondary) axes:
	-- X = forward (the part's -Z), Y = right, so the plane is horizontal and gravity stays free
	att.CFrame = CFrame.fromMatrix(Vector3.zero, Vector3.new(0, 0, -1), Vector3.new(1, 0, 0))
	att.Parent = root

	-- AssemblyMass is infinite while anchored, so add up the parts (plus a seated character)
	local mass = 25
	for _, d in model:GetDescendants() do
		if d:IsA("BasePart") then
			mass += d:GetMass()
		end
	end
	local lv = Instance.new("LinearVelocity")
	lv.Name = VehicleConfig.VELOCITY
	lv.Attachment0 = att
	lv.RelativeTo = Enum.ActuatorRelativeTo.Attachment0
	lv.VelocityConstraintMode = Enum.VelocityConstraintMode.Plane
	lv.ForceLimitMode = Enum.ForceLimitMode.PerAxis
	lv.MaxPlanarAxesForce = Vector2.new(mass * 70, mass * 90)
	lv.PlaneVelocity = Vector2.zero -- (forward, sideways); sideways stays 0, so no drifting
	lv.Parent = root

	local alignAtt = Instance.new("Attachment") -- identity: the align target is the body's own frame
	alignAtt.Name = "AlignAttachment"
	alignAtt.Parent = root
	local ao = Instance.new("AlignOrientation")
	ao.Name = VehicleConfig.ALIGN
	ao.Mode = Enum.OrientationAlignmentMode.OneAttachment
	ao.Attachment0 = alignAtt
	ao.MaxTorque = math.huge
	ao.MaxAngularVelocity = math.huge
	ao.Responsiveness = 30
	ao.CFrame = levelYaw(root.CFrame)
	ao.Parent = root

	local prompt = Instance.new("ProximityPrompt")
	prompt.ActionText = kind.prompt
	prompt.ObjectText = kind.object
	prompt.HoldDuration = 0
	prompt.MaxActivationDistance = kind.promptDistance
	prompt.RequiresLineOfSight = false
	prompt.Parent = seat

	local v: Vehicle = {
		model = model,
		root = root,
		seat = seat,
		prompt = prompt,
		velocity = lv,
		align = ao,
		home = root.CFrame,
		lastUsed = 0,
		occupied = false,
	}
	table.insert(vehicles, v)

	prompt.Triggered:Connect(function(player: Player)
		if player:GetAttribute(ModeShared.PAUSE_EXTRAS) then
			-- a game mode (e.g. Verstoppertje) is on: no driving away
			Remotes.event("ModeEvent")
				:FireClient(player, "tell", { text = "Tijdens het spel mag je niet rijden! 🚫🚗" })
			return
		end
		local hum = player.Character and player.Character:FindFirstChildOfClass("Humanoid")
		if hum and hum.Health > 0 and not seat.Occupant and not hum.SeatPart then
			seat:Sit(hum)
		end
	end)
	seat:GetPropertyChangedSignal("Occupant"):Connect(function()
		onOccupant(v)
	end)
end

-- cheap housekeeping, once a second
local function tidy()
	local now = os.clock()
	for _, v in vehicles do
		if v.occupied or not v.model.Parent then
			continue
		end
		local root = v.root
		local pos = root.Position
		if pos.Y < v.home.Y - 40 then
			park(v, v.home) -- fell off the world
			continue
		end
		if not root.Anchored then
			-- settled after the driver got out: freeze it so nobody pushes it around
			local idle = now - v.lastUsed
			if idle > 2 and root.AssemblyLinearVelocity.Magnitude < 1.5 then
				park(
					v,
					if root.CFrame.UpVector.Y < 0.7 then levelYaw(root.CFrame) + pos + Vector3.new(0, 2, 0) else nil
				)
			end
		elseif now - v.lastUsed > VehicleConfig.RESET_AFTER and (pos - v.home.Position).Magnitude > 2 then
			park(v, v.home)
		end
	end
end

function Vehicles.Start()
	for _, kind in VehicleConfig.Kinds do
		for _, m in CollectionService:GetTagged(kind.tag) do
			setup(m, kind)
		end
		-- the map may be rebuilt while the server runs (Studio)
		CollectionService:GetInstanceAddedSignal(kind.tag):Connect(function(m)
			task.defer(setup, m, kind)
		end)
	end
	task.spawn(function()
		while true do
			task.wait(1)
			tidy()
		end
	end)
end

return Vehicles
