--!strict
-- Steers the car or bike the local player sits in. The server gives this client network ownership of the vehicle,
-- so the constraint values set here drive the local physics directly. Input comes from the VehicleSeat's
-- ThrottleFloat/SteerFloat, which the default control scripts fill from WASD / arrow keys, a gamepad or the
-- mobile thumbstick; jumping gets you out.

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local VehicleConfig = require(ReplicatedStorage.Shared.VehicleConfig)

local Driving = {}

type Ride = {
	seat: VehicleSeat,
	root: BasePart,
	velocity: LinearVelocity,
	align: AlignOrientation,
	kind: VehicleConfig.Tuning,
	speed: number,
	yaw: number,
	lean: number,
}

local player = Players.LocalPlayer
local ride: Ride? = nil

local function yawOf(cf: CFrame): number
	local look = cf.LookVector
	return math.atan2(-look.X, -look.Z)
end

local function wrap(a: number): number
	return (a + math.pi) % (2 * math.pi) - math.pi
end

local function approach(x: number, target: number, step: number): number
	if x < target then
		return math.min(x + step, target)
	end
	return math.max(x - step, target)
end

local function currentRide(): Ride?
	local char = player.Character
	local hum = char and char:FindFirstChildOfClass("Humanoid")
	local seat = hum and hum.SeatPart
	if not seat or not seat:IsA("VehicleSeat") then
		return nil
	end
	if ride and ride.seat == seat then
		return ride
	end
	local model = seat.Parent
	local kind = model and VehicleConfig.ForModel(model)
	local root = model and model:IsA("Model") and model.PrimaryPart
	if not kind or not root then
		return nil
	end
	local lv = root:FindFirstChild(VehicleConfig.VELOCITY)
	local ao = root:FindFirstChild(VehicleConfig.ALIGN)
	if not lv or not lv:IsA("LinearVelocity") or not ao or not ao:IsA("AlignOrientation") then
		return nil
	end
	return {
		seat = seat,
		root = root,
		velocity = lv,
		align = ao,
		kind = kind,
		speed = 0,
		yaw = yawOf(root.CFrame),
		lean = 0,
	}
end

local function step(dt: number)
	ride = currentRide()
	local r = ride
	if not r or r.root.Anchored then
		return
	end
	local k = r.kind
	local throttle = r.seat.ThrottleFloat
	local steer = r.seat.SteerFloat

	-- speed along the nose, with gentle acceleration; never far ahead of what the body actually does (walls)
	local target = if throttle > 0 then throttle * k.maxSpeed else throttle * k.reverseSpeed
	local rate = if throttle == 0 then k.coast elseif target * r.speed < 0 then k.brake else k.accel
	r.speed = approach(r.speed, target, rate * dt)
	local actual = r.root.AssemblyLinearVelocity:Dot(r.root.CFrame.LookVector)
	if r.speed > 0 then
		r.speed = math.min(r.speed, math.max(actual, 0) + 8)
	else
		r.speed = math.max(r.speed, math.min(actual, 0) - 8)
	end
	r.velocity.PlaneVelocity = Vector2.new(r.speed, 0)

	-- steering: only while rolling, reversed when backing up, like a real car
	local roll = math.clamp(r.speed / k.turnFullSpeed, -1, 1)
	r.yaw = wrap(r.yaw - steer * k.turnRate * roll * dt)
	local behind = wrap(yawOf(r.root.CFrame) - r.yaw)
	if math.abs(behind) > 0.6 then -- blocked by something: don't wind up
		r.yaw = wrap(yawOf(r.root.CFrame) - math.sign(behind) * 0.6)
	end
	r.lean = approach(r.lean, -steer * k.lean * math.abs(roll), k.lean * 4 * dt)
	r.align.CFrame = CFrame.Angles(0, r.yaw, 0) * CFrame.Angles(0, 0, r.lean)
end

function Driving.Start()
	RunService.Heartbeat:Connect(step)
end

return Driving
