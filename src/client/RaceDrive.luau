--!strict
-- Drives the local player's race car (the server gives this client network ownership at GO). Arcade raycast car:
--   * four suspension rays -> spring/damper forces, summed with their torques into one VectorForce + Torque
--   * drive, brake, sideways grip and a yaw-rate steering controller in the plane of the road; the wheel ramps
--     towards the input (no instant full lock), turns less the faster you go, and straightens the car's nose
--     towards where it is going when you let go (RaceConfig.Car steering block)
--   * handbrake drift (hold it, a tap only brakes) with a boost after it, nitro that fills from drifting and slipstream
--   * off the road (not RaceTrack.Surface, or grass/snow) the top speed drops hard
--   * auto recover when flipped or stuck; R / button resets to the last checkpoint
--   * chase camera with speed FOV
-- Tuning lives in Shared.RaceConfig.Car. RaceDrive.state is read by the HUD and the wheel/sound visuals.

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local Workspace = game:GetService("Workspace")

local RaceConfig = require(ReplicatedStorage.Shared.RaceConfig)
local RaceInput = require(script.Parent.RaceInput)
local Remotes = ReplicatedStorage:WaitForChild("ModeRemotes")

local RaceDrive = {}

local C = RaceConfig.Car
local P = RaceConfig.PARTS
local RIDE = RaceConfig.ride()
local player = Players.LocalPlayer

local OFFROAD_MATERIALS: { [Enum.Material]: boolean } = {
	[Enum.Material.Grass] = true,
	[Enum.Material.LeafyGrass] = true,
	[Enum.Material.Snow] = true,
	[Enum.Material.Sand] = true,
	[Enum.Material.Mud] = true,
	[Enum.Material.Ground] = true,
	[Enum.Material.Glacier] = true,
	[Enum.Material.Ice] = true,
}

local WHEELS = {
	Vector3.new(-C.wheelX, C.wheelY, -C.wheelZ), -- front left
	Vector3.new(C.wheelX, C.wheelY, -C.wheelZ), -- front right
	Vector3.new(-C.wheelX, C.wheelY, C.wheelZ), -- rear left
	Vector3.new(C.wheelX, C.wheelY, C.wheelZ), -- rear right
}

export type DriveState = {
	active: boolean,
	car: Model?,
	speed: number, -- forward studs/s
	steer: number, -- smoothed -1..1
	nitro: number, -- 0..1
	boosting: boolean, -- nitro or drift boost
	drifting: boolean,
	slip: number, -- sideways speed
	offroad: boolean,
	slipstream: boolean,
	wrongWay: boolean,
	compression: { number }, -- per wheel, studs of travel used (for the wheel visuals)
}

RaceDrive.state = {
	active = false,
	car = nil,
	speed = 0,
	steer = 0,
	nitro = 0,
	boosting = false,
	drifting = false,
	slip = 0,
	offroad = false,
	slipstream = false,
	wrongWay = false,
	compression = { 0, 0, 0, 0 },
} :: DriveState

local S = RaceDrive.state
local rayParams = RaycastParams.new()
rayParams.FilterType = Enum.RaycastFilterType.Exclude
local driftCharge = 0
local boostTime = 0
local boostAmount = 0
local flipTime = 0
local stuckTime = 0
local wrongTime = 0
local handbrakeHeld = 0 -- seconds the handbrake has been held with enough steering (drift needs C.driftHold)
local roadFeel = 1 -- share of the wheels on the road, slowed down when leaving it (offroadGrace)
local lastReset = 0
local cameraTaken = false
local camYaw: Vector3? = nil
local jumpWasEnabled = true
local requestRemote: RemoteEvent? = nil
local lastStreamAsk = 0
local streamBusy = false

local function now(): number
	return Workspace:GetServerTimeNow()
end

local function attr(name: string): any
	return player:GetAttribute(name)
end

local function myCar(): Model?
	local folder = Workspace:FindFirstChild(RaceConfig.CARS)
	local car = folder and folder:FindFirstChild("RaceCar_" .. player.UserId)
	if car and car:IsA("Model") then
		return car
	end
	return nil
end

local function surfaceFolder(): Instance?
	local map = Workspace:FindFirstChild("ClubMap")
	local track = (map and map:FindFirstChild("RaceTrack")) or Workspace:FindFirstChild("RaceTrack")
	return track and track:FindFirstChild("Surface")
end

local function isRoad(hit: RaycastResult, surface: Instance?): boolean
	if OFFROAD_MATERIALS[hit.Material] or hit.Instance:IsA("Terrain") then
		return false
	end
	-- no track built: every paved part counts as road; with a track only its Surface does
	return surface == nil or hit.Instance:IsDescendantOf(surface)
end

local function trackInfo(): RaceConfig.TrackInfo?
	return RaceConfig.readInfo(ReplicatedStorage:FindFirstChild(RaceConfig.INFO))
end

-- teleport the car to the last checkpoint passed (or keep it where it is, upright, if there is none)
local function resetCar(root: BasePart)
	if os.clock() - lastReset < 1.5 then
		return
	end
	lastReset = os.clock()
	local info = trackInfo()
	local last = attr("RaceLast")
	local target: CFrame
	if info and type(last) == "number" and last > 0 and info.points[last] then
		local pt = info.points[last]
		local look = if pt.look.Magnitude > 0.1 then pt.look.Unit else Vector3.new(0, 0, -1)
		local pos = pt.pos + look * 8
		local hit = Workspace:Raycast(pos + Vector3.new(0, 30, 0), Vector3.new(0, -80, 0), rayParams)
		local y = if hit then hit.Position.Y else pos.Y
		target = CFrame.lookAlong(Vector3.new(pos.X, y + RIDE + 0.5, pos.Z), look)
	else
		local look = Vector3.new(root.CFrame.LookVector.X, 0, root.CFrame.LookVector.Z)
		if look.Magnitude < 0.1 then
			look = Vector3.new(0, 0, -1)
		end
		target = CFrame.lookAlong(root.Position + Vector3.new(0, 4, 0), look.Unit)
	end
	local model = root.Parent
	if model and model:IsA("Model") then
		root.AssemblyLinearVelocity = Vector3.zero
		root.AssemblyAngularVelocity = Vector3.zero
		model:PivotTo(target)
	end
	flipTime, stuckTime = 0, 0
	driftCharge, boostTime = 0, 0
	if requestRemote then
		requestRemote:FireServer("reset")
	end
end

-- ask the server to stream in the world ahead of a fast car (the road itself is persistent; this brings the
-- barriers, buildings and scenery in before the car gets there)
local function streamAhead(root: BasePart)
	if streamBusy or os.clock() - lastStreamAsk < 0.6 then
		return
	end
	local vel = root.AssemblyLinearVelocity
	local flat = Vector3.new(vel.X, 0, vel.Z)
	if flat.Magnitude < 40 then
		return
	end
	lastStreamAsk = os.clock()
	streamBusy = true
	local at = root.Position + flat * 2.5
	task.spawn(function()
		pcall(function()
			player:RequestStreamAroundAsync(at, 2)
		end)
		streamBusy = false
	end)
end

local function approach(x: number, target: number, step: number): number
	if x < target then
		return math.min(x + step, target)
	end
	return math.max(x - step, target)
end

local function slipstreamFrom(root: BasePart, fwd: Vector3): boolean
	local folder = Workspace:FindFirstChild(RaceConfig.CARS)
	if not folder then
		return false
	end
	for _, other in folder:GetChildren() do
		if other:IsA("Model") and other ~= root.Parent and other.PrimaryPart then
			local rel = other.PrimaryPart.Position - root.Position
			local d = rel.Magnitude
			if d > 4 and d < C.slipstreamRange and rel.Unit:Dot(fwd) > C.slipstreamCone then
				return true
			end
		end
	end
	return false
end

local function wrongWayCheck(dt: number, vel: Vector3)
	local info = trackInfo()
	local nextCp = attr("RaceNext")
	if not info or type(nextCp) ~= "number" or nextCp <= 0 or not info.points[nextCp] then
		wrongTime = 0
		S.wrongWay = false
		return
	end
	local n = #info.points
	local prevIdx = if nextCp > 1 then nextCp - 1 else (if info.isLoop then n else 0)
	local a = info.points[nextCp].pos
	local dir: Vector3
	if prevIdx > 0 then
		dir = a - info.points[prevIdx].pos
	else
		dir = info.points[nextCp].look
	end
	dir = Vector3.new(dir.X, 0, dir.Z)
	local flat = Vector3.new(vel.X, 0, vel.Z)
	if dir.Magnitude < 1 or flat.Magnitude < 12 then
		wrongTime = math.max(0, wrongTime - dt)
	elseif flat.Unit:Dot(dir.Unit) < -0.35 then
		wrongTime += dt
	else
		wrongTime = math.max(0, wrongTime - dt * 2)
	end
	S.wrongWay = wrongTime > 1.2
end

local function physics(dt: number)
	local car = myCar()
	local char = player.Character
	local hum = char and char:FindFirstChildOfClass("Humanoid")
	local root = car and car.PrimaryPart
	local seat = car and car:FindFirstChild(P.seat)
	local active = car ~= nil and root ~= nil and hum ~= nil and hum.SeatPart == seat and attr("RaceKind") ~= nil
	S.active = active
	S.car = if active then car else nil
	RaceInput.setEnabled(active)
	if hum then
		if active and jumpWasEnabled then
			jumpWasEnabled = false
			hum:SetStateEnabled(Enum.HumanoidStateType.Jumping, false)
		elseif not active and not jumpWasEnabled then
			jumpWasEnabled = true
			hum:SetStateEnabled(Enum.HumanoidStateType.Jumping, true)
		end
	end
	if not active or not root or not car then
		S.speed, S.boosting, S.drifting, S.wrongWay = 0, false, false, false
		roadFeel = 1
		if attr("RaceKind") == nil then
			S.nitro = 0
		end
		return
	end
	local force = root:FindFirstChild(P.force) :: VectorForce?
	local torque = root:FindFirstChild(P.torque) :: Torque?
	if not force or not torque then
		return
	end
	if root.Anchored then
		force.Force, torque.Torque = Vector3.zero, Vector3.zero
		S.speed = 0
		return
	end

	streamAhead(root)
	local input = RaceInput.read()
	local goAt = attr("RaceGoAt")
	local finished = (attr("RaceFinish") or 0) > 0
	if type(goAt) ~= "number" or now() < goAt then
		input.throttle, input.brake, input.nitro = 0, 1, false
	elseif finished then
		input.throttle, input.brake, input.nitro, input.handbrake = 0, 0.35, false, false
	end

	local ignore: { Instance } = { Workspace:FindFirstChild(RaceConfig.CARS) :: Instance? or car }
	if char then
		table.insert(ignore, char)
	end
	local localVisuals = Workspace:FindFirstChild("RaceLocal")
	if localVisuals then
		table.insert(ignore, localVisuals)
	end
	rayParams.FilterDescendantsInstances = ignore

	local cf = root.CFrame
	local up = cf.UpVector
	local M = root.AssemblyMass
	local g = Workspace.Gravity
	local com = root.AssemblyCenterOfMass
	local vel = root.AssemblyLinearVelocity
	local ang = root.AssemblyAngularVelocity
	local k = M * g / 4 / C.restCompression
	local damp = 2 * C.damping * math.sqrt(k * M / 4)
	local Iy = M * (C.chassis.X ^ 2 + C.chassis.Z ^ 2) / 12
	local Irp = M * (C.chassis.Y ^ 2 + C.chassis.Z ^ 2) / 12
	local surface = surfaceFolder()

	local F = Vector3.zero
	local T = Vector3.zero
	local grounded = 0
	local road = 0
	local normal = Vector3.zero
	for i, offset in WHEELS do
		local mount = cf * offset
		local hit = Workspace:Raycast(mount, -up * (C.suspension + C.wheelRadius), rayParams)
		if hit then
			local travel = hit.Distance - C.wheelRadius
			local comp = math.clamp(C.suspension - travel, 0, C.suspension)
			local r = mount - com
			local pv = vel + ang:Cross(r)
			local compVel = -pv:Dot(up)
			local f = math.clamp(k * comp + damp * compVel, 0, M * g * 3)
			if comp > C.suspension * 0.92 then
				f += M * g * 0.6 -- bump stop
			end
			local fv = up * f
			F += fv
			T += r:Cross(fv)
			grounded += 1
			normal += hit.Normal
			if isRoad(hit, surface) then
				road += 1
			end
			S.compression[i] = comp
		else
			S.compression[i] = 0
		end
	end

	-- the wheel follows the input at a limited rate: turning in takes C.steerIn (a tap is a small correction, not
	-- full lock), centring and counter-steering use the quicker C.steerOut until the wheel passes the middle
	local steerTarget = input.steer
	local rate = if math.abs(steerTarget) > math.abs(S.steer) and steerTarget * S.steer >= 0
		then C.steerIn
		else C.steerOut
	S.steer = approach(S.steer, steerTarget, rate * dt)
	if input.handbrake and math.abs(S.steer) >= C.driftSteer then
		handbrakeHeld += dt
	elseif not input.handbrake then
		handbrakeHeld = 0
	end

	local speed = 0
	if grounded > 0 then
		local n = normal.Unit
		local look = cf.LookVector
		local fwd = (look - n * look:Dot(n))
		fwd = if fwd.Magnitude > 0.01 then fwd.Unit else look
		local right = fwd:Cross(n)
		local vF = vel:Dot(fwd)
		local vR = vel:Dot(right)
		speed = vF
		local gf = grounded / 4
		-- back on the road counts at once; leaving it fades in over offroadGrace, so clipping the verge or
		-- a 1-2 m excursion costs little while cutting across the grass is still slow
		local rawRoad = road / grounded
		if rawRoad >= roadFeel then
			roadFeel = rawRoad
		else
			roadFeel = math.max(rawRoad, roadFeel - dt / math.max(C.offroadGrace, 0.05))
		end
		local roadShare = roadFeel
		S.offroad = roadShare < 0.5

		-- nitro and boosts
		local nitroOn = input.nitro and S.nitro > 0 and input.throttle > 0
		if nitroOn then
			S.nitro = math.max(0, S.nitro - C.nitroDrain * dt)
		end
		boostTime = math.max(0, boostTime - dt)
		local boost = if boostTime > 0 then boostAmount else 0
		S.boosting = nitroOn or boostTime > 0
		local top = C.offroadSpeed + (C.topSpeed - C.offroadSpeed) * roadShare
		top += (if nitroOn then C.nitroSpeed else 0) + boost

		-- drive / brake
		local a = 0
		if input.throttle > 0 then
			if vF < -2 then
				a += C.brake * input.throttle
			else
				local share = math.max(vF, 0) / top
				a += input.throttle * (C.accel + (if nitroOn then C.nitroAccel else 0) + (if boost > 0
					then C.nitroAccel
					else 0)) * math.max(0, 1 - share ^ C.accelCurve)
			end
		end
		if input.brake > 0 then
			if vF > 2 then
				a -= C.brake * input.brake
			else
				a -= input.brake * C.accel * 0.6 * math.max(0, 1 - math.max(-vF, 0) / C.reverseSpeed)
			end
		end
		if input.throttle == 0 and input.brake == 0 then
			local decel = C.coast
			a -= math.sign(vF) * math.min(math.abs(vF) / math.max(dt, 1e-3), decel)
		end
		a -= C.airDrag * vF
		if vF > top then
			a -= (vF - top) * C.offroadDrag
		end

		-- drift: handbrake at speed while steering; keeps going while the car still slides
		local slipAngle = math.atan2(math.abs(vR), math.max(math.abs(vF), 1))
		local wasDrifting = S.drifting
		-- a drift starts only after holding the handbrake (with real steering) for C.driftHold: a quick tap brakes
		local drifting = input.handbrake
			and math.abs(vF) > C.driftMinSpeed
			and (
				(handbrakeHeld >= C.driftHold and math.abs(S.steer) >= C.driftSteer)
				or (wasDrifting and slipAngle > math.rad(6))
			)
		if input.handbrake and not drifting then
			a -= math.sign(vF) * math.min(math.abs(vF) / math.max(dt, 1e-3), 40)
		end
		if drifting then
			if slipAngle > math.rad(10) then
				driftCharge += dt
				S.nitro = math.min(1, S.nitro + C.nitroFromDrift * dt)
			end
		elseif wasDrifting then
			if driftCharge > 0.5 then
				boostAmount = math.clamp(driftCharge / 2.5, 0.3, 1) * C.driftBoostMax
				boostTime = C.driftBoostTime
			end
			driftCharge = 0
		end
		S.drifting = drifting

		-- slipstream: right behind another car
		S.slipstream = vF > C.slipstreamMin and slipstreamFrom(root, fwd)
		if S.slipstream then
			S.nitro = math.min(1, S.nitro + C.nitroFromSlipstream * dt)
		end

		local fDrive = fwd * M * a * gf
		F += fDrive

		-- sideways grip, applied low so the body rolls a little in corners
		local grip = if drifting then C.driftGrip else (C.offroadGrip + (C.grip - C.offroadGrip) * roadShare)
		local latA = math.clamp(-vR * grip, -C.maxSideAccel, C.maxSideAccel)
		local fLat = right * M * latA * gf
		F += fLat
		T += (-n * 0.9):Cross(fLat) * 0.6 + (-n * 0.6):Cross(fDrive) * 0.4

		-- steering: chase a yaw rate that is tight at low speed and calmer at mid and high speed
		local absV = math.abs(vF)
		local highShare = math.clamp((absV - C.highSpeedFrom) / math.max(C.topSpeed - C.highSpeedFrom, 1), 0, 1)
		local yawMax = math.min(absV / C.turnRadius, C.maxYaw) * (1 - (1 - C.highSpeedYaw) * highShare)
		local dir = if vF >= -1 then 1 else -1
		local targetYaw = -S.steer * yawMax * dir * (if drifting then C.driftYawBoost else 1)
		-- no steering: the nose gently turns to where the car is going (straightens a slide, no lane assist)
		if math.abs(input.steer) < 0.05 and not drifting and absV > 8 then
			local slip = math.atan2(vR, math.max(absV, 10))
			targetYaw -= math.clamp(slip, -0.5, 0.5) * C.autoStraighten * dir
		end
		local curYaw = ang:Dot(n)
		T += n * Iy * (targetYaw - curYaw) * C.yawResponse * gf

		-- calm roll/pitch wobble
		local rp = ang - n * curYaw
		T -= rp * Irp * 2.5

		-- standing still: don't creep down slopes
		if absV < 1.5 and input.throttle == 0 and input.brake == 0 then
			local planar = vel - n * vel:Dot(n)
			F -= planar * M * 6
		end
		S.slip = vR
	else
		-- in the air: turn upright, damp spinning
		S.offroad = false
		S.drifting = false
		local axis = up:Cross(Vector3.yAxis)
		T += axis * Irp * 18 - ang * Irp * 3
		speed = vel:Dot(cf.LookVector)
	end
	force.Force = F
	torque.Torque = T
	S.speed = speed

	-- never launch: cap rising speed and roll/pitch spin
	if vel.Y > C.maxRise then
		root.AssemblyLinearVelocity = Vector3.new(vel.X, C.maxRise, vel.Z)
	end
	local yawPart = up * ang:Dot(up)
	local spin = ang - yawPart
	if spin.Magnitude > C.maxSpin then
		root.AssemblyAngularVelocity = yawPart + spin.Unit * C.maxSpin
	end

	-- auto recover
	local started = type(goAt) == "number" and now() > goAt + 1 and not finished
	if up.Y < 0.25 then
		flipTime += dt
	else
		flipTime = 0
	end
	if started and input.throttle > 0.5 and math.abs(speed) < 3 then
		stuckTime += dt
	else
		stuckTime = 0
	end
	if flipTime > C.flipSeconds or stuckTime > C.stuckSeconds then
		resetCar(root)
	end
	if started then
		wrongWayCheck(dt, vel)
	else
		S.wrongWay = false
	end
end

-- ── camera ─────────────────────────────────────────────────────────────────

local function camera(dt: number)
	local cam = Workspace.CurrentCamera
	if not cam then
		return
	end
	local car = S.car
	local root = car and car.PrimaryPart
	if not S.active or not root then
		if cameraTaken then
			cameraTaken = false
			camYaw = nil
			cam.CameraType = Enum.CameraType.Custom
			cam.FieldOfView = 70
			local hum = player.Character and player.Character:FindFirstChildOfClass("Humanoid")
			if hum then
				cam.CameraSubject = hum
			end
		end
		return
	end
	cameraTaken = true
	cam.CameraType = Enum.CameraType.Scriptable
	local cf = root.CFrame
	local look = Vector3.new(cf.LookVector.X, 0, cf.LookVector.Z)
	if look.Magnitude < 0.05 then
		look = camYaw or Vector3.new(0, 0, -1)
	end
	look = look.Unit
	-- follow the heading, lean a little towards where the car is actually going (shows drift)
	local vel = root.AssemblyLinearVelocity
	local flatVel = Vector3.new(vel.X, 0, vel.Z)
	if flatVel.Magnitude > 20 and flatVel.Unit:Dot(look) > 0 then
		look = (look * 0.75 + flatVel.Unit * 0.25).Unit
	end
	local alpha = 1 - math.exp(-dt * 6)
	camYaw = if camYaw then (camYaw:Lerp(look, alpha)).Unit else look
	local yaw = camYaw :: Vector3
	local speedShare = math.clamp(math.abs(S.speed) / C.topSpeed, 0, 1.3)
	local back = 17 + speedShare * 4
	local height = 6.2
	local focus = root.Position + Vector3.new(0, 2.6, 0) + yaw * 6
	local pos = root.Position - yaw * back + Vector3.new(0, height, 0)
	-- keep the camera out of walls and hills
	local params = RaycastParams.new()
	params.FilterDescendantsInstances = { Workspace:FindFirstChild(RaceConfig.CARS) :: Instance? or car :: Instance }
	local hit = Workspace:Raycast(focus, pos - focus, params)
	if hit then
		pos = hit.Position + (focus - pos).Unit * 1.5
	end
	cam.CFrame = CFrame.lookAt(pos, focus)
	local fov = 70 + 22 * math.min(speedShare, 1) + (if S.boosting then 8 else 0)
	cam.FieldOfView += (fov - cam.FieldOfView) * (1 - math.exp(-dt * 4))
end

function RaceDrive.Start()
	RaceInput.Start()
	task.spawn(function()
		requestRemote = Remotes:WaitForChild(RaceConfig.REQUEST, 60) :: RemoteEvent?
	end)
	RaceInput.onReset(function()
		local car = S.car
		local root = car and car.PrimaryPart
		if root and S.active and not root.Anchored then
			resetCar(root)
		end
	end)
	RunService.PreSimulation:Connect(function(dt)
		local ok, err = pcall(physics, dt)
		if not ok then
			warn("RaceDrive:", err)
		end
	end)
	RunService:BindToRenderStep("RaceCamera", Enum.RenderPriority.Camera.Value + 1, camera)
end

return RaceDrive
