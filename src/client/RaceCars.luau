--!strict
-- Client-side looks for every race car in Workspace.RaceCars: wheels that spin, steer and follow the suspension,
-- tyre smoke when a car slides, a nitro flame on your own car, and engine sound with pitch by speed (your own car
-- in 2D, the others in 3D). All of it is local (Workspace.RaceLocal), so it costs no network traffic.

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local SoundService = game:GetService("SoundService")
local Workspace = game:GetService("Workspace")

local RaceConfig = require(ReplicatedStorage.Shared.RaceConfig)
local RaceDrive = require(script.Parent.RaceDrive)

local RaceCars = {}

local C = RaceConfig.Car
local ENGINE = "rbxassetid://80317022777602" -- "Car-Engine-Loop" (Roblox Resources, Creator Store)
local SKID = "rbxassetid://73429750798250" -- "Tire skid/screech sound" (Creator Store)
local SMOKE = "rbxasset://textures/particles/smoke_main.dds"
local SPARK = "rbxasset://textures/particles/sparkles_main.dds"
local MAX_STEER = math.rad(28)

local WHEELS = {
	Vector3.new(-C.wheelX, C.wheelY, -C.wheelZ),
	Vector3.new(C.wheelX, C.wheelY, -C.wheelZ),
	Vector3.new(-C.wheelX, C.wheelY, C.wheelZ),
	Vector3.new(C.wheelX, C.wheelY, C.wheelZ),
}

type Loop = { set: (pitch: number, volume: number) -> (), destroy: () -> () }

type Visual = {
	car: Model,
	wheels: { Model },
	smoke: { ParticleEmitter },
	flame: ParticleEmitter?,
	spin: number,
	comp: { number },
	engine: Loop?,
	skid: Loop?,
	mine: boolean,
}

local player = Players.LocalPlayer
local localFolder: Folder
local visuals: { [Model]: Visual } = {}
local rayParams = RaycastParams.new()
rayParams.FilterType = Enum.RaycastFilterType.Exclude

-- a looping sound: 2D through the Audio API for your own car, 3D on the car for the others; falls back to Sound
local function loop(asset: string, parent: BasePart?, maxDistance: number): Loop
	local ok, res = pcall(function(): Loop
		local ap = Instance.new("AudioPlayer")
		ap.Asset = asset
		ap.Looping = true
		ap.Volume = 0
		local target: Instance
		if parent then
			local emitter = Instance.new("AudioEmitter")
			emitter.Parent = parent
			target = emitter
			ap.Parent = parent
			-- quieter with distance
			pcall(function()
				emitter:SetDistanceAttenuation({ [0] = 1, [maxDistance * 0.3] = 0.5, [maxDistance] = 0 })
			end)
		else
			local out = SoundService:FindFirstChild("RaceOutput")
			if not out then
				out = Instance.new("AudioDeviceOutput")
				out.Name = "RaceOutput"
				out.Parent = SoundService
			end
			target = out :: Instance
			ap.Parent = SoundService
		end
		local wire = Instance.new("Wire")
		wire.SourceInstance = ap
		wire.TargetInstance = target
		wire.Parent = ap
		ap:Play()
		return {
			set = function(pitch: number, volume: number)
				ap.PlaybackSpeed = pitch
				ap.Volume = volume
			end,
			destroy = function()
				ap:Destroy()
				if parent then
					target:Destroy()
				end
			end,
		}
	end)
	if ok then
		return res
	end
	local s = Instance.new("Sound")
	s.SoundId = asset
	s.Looped = true
	s.Volume = 0
	s.RollOffMaxDistance = maxDistance
	s.Parent = parent or SoundService
	s:Play()
	return {
		set = function(pitch: number, volume: number)
			s.PlaybackSpeed = pitch
			s.Volume = volume
		end,
		destroy = function()
			s:Destroy()
		end,
	}
end

local function part(parent: Instance, name: string, size: Vector3, color: Color3, shape: Enum.PartType?): Part
	local p = Instance.new("Part")
	p.Name = name
	p.Size = size
	p.Color = color
	p.Material = Enum.Material.SmoothPlastic
	if shape then
		p.Shape = shape
	end
	p.Anchored = true
	p.CanCollide = false
	p.CanQuery = false
	p.CanTouch = false
	p.CastShadow = false
	p.Parent = parent
	return p
end

local function makeWheel(parent: Instance, accent: Color3, rear: boolean): (Model, ParticleEmitter?)
	local m = Instance.new("Model")
	m.Name = "Wheel"
	local r = C.wheelRadius
	local tyre =
		part(m, "Tyre", Vector3.new(C.wheelWidth, r * 2, r * 2), Color3.fromRGB(28, 28, 30), Enum.PartType.Cylinder)
	tyre.CastShadow = true
	part(
		m,
		"Rim",
		Vector3.new(C.wheelWidth + 0.06, r * 1.25, r * 1.25),
		Color3.fromRGB(200, 205, 212),
		Enum.PartType.Cylinder
	)
	part(m, "SpokeA", Vector3.new(C.wheelWidth + 0.1, 0.28, r * 1.2), accent)
	part(m, "SpokeB", Vector3.new(C.wheelWidth + 0.1, r * 1.2, 0.28), accent)
	m.PrimaryPart = tyre
	local smoke: ParticleEmitter? = nil
	if rear then
		local pe = Instance.new("ParticleEmitter")
		pe.Texture = SMOKE
		pe.Color = ColorSequence.new(Color3.fromRGB(235, 235, 240))
		pe.Size = NumberSequence.new({ NumberSequenceKeypoint.new(0, 1.5), NumberSequenceKeypoint.new(1, 7) })
		pe.Transparency = NumberSequence.new({ NumberSequenceKeypoint.new(0, 0.45), NumberSequenceKeypoint.new(1, 1) })
		pe.Lifetime = NumberRange.new(0.8, 1.5)
		pe.Rate = 45
		pe.Speed = NumberRange.new(2, 5)
		pe.SpreadAngle = Vector2.new(40, 40)
		pe.Drag = 2
		pe.Acceleration = Vector3.new(0, 4, 0)
		pe.RotSpeed = NumberRange.new(-40, 40)
		pe.Enabled = false
		pe.Parent = tyre
		smoke = pe
	end
	m.Parent = parent
	return m, smoke
end

local function add(car: Instance)
	if not car:IsA("Model") or visuals[car] then
		return
	end
	local livery = RaceConfig.LIVERIES[car:GetAttribute("Livery") :: number? or 1] or RaceConfig.LIVERIES[1]
	local accent = livery.accent or Color3.new(1, 1, 1)
	local holder = Instance.new("Folder")
	holder.Name = car.Name
	holder.Parent = localFolder
	local wheels, smoke = {}, {}
	for i = 1, 4 do
		local w, pe = makeWheel(holder, accent, i > 2)
		table.insert(wheels, w)
		if pe then
			table.insert(smoke, pe)
		end
	end
	local mine = car:GetAttribute("OwnerId") == player.UserId
	local v: Visual = {
		car = car,
		wheels = wheels,
		smoke = smoke,
		flame = nil,
		spin = 0,
		comp = { 0, 0, 0, 0 },
		engine = nil,
		skid = nil,
		mine = mine,
	}
	local root = car.PrimaryPart
	if mine then
		v.engine = loop(ENGINE, nil, 0)
		v.skid = loop(SKID, nil, 0)
		local exhaust = part(holder, "Exhaust", Vector3.new(0.6, 0.6, 0.6), Color3.new(1, 1, 1))
		exhaust.Transparency = 1
		local flame = Instance.new("ParticleEmitter")
		flame.Texture = SPARK
		flame.Color = ColorSequence.new(Color3.fromRGB(120, 200, 255), Color3.fromRGB(255, 120, 30))
		flame.LightEmission = 1
		flame.Size = NumberSequence.new({ NumberSequenceKeypoint.new(0, 1.6), NumberSequenceKeypoint.new(1, 0.2) })
		flame.Transparency = NumberSequence.new(0.1, 1)
		flame.Lifetime = NumberRange.new(0.15, 0.3)
		flame.Rate = 90
		flame.Speed = NumberRange.new(14, 20)
		flame.EmissionDirection = Enum.NormalId.Back
		flame.Enabled = false
		flame.Parent = exhaust
		v.flame = flame
	elseif root then
		v.engine = loop(ENGINE, root, 160)
	end
	visuals[car] = v
	car.AncestryChanged:Connect(function()
		if not car:IsDescendantOf(Workspace) then
			local vis = visuals[car]
			if vis then
				visuals[car] = nil
				if vis.engine then
					vis.engine.destroy()
				end
				if vis.skid then
					vis.skid.destroy()
				end
			end
			holder:Destroy()
		end
	end)
	-- livery swaps (before the start) recolour the spokes
	car:GetAttributeChangedSignal("Livery"):Connect(function()
		local l = RaceConfig.LIVERIES[car:GetAttribute("Livery") :: number? or 1] or RaceConfig.LIVERIES[1]
		for _, w in wheels do
			for _, name in { "SpokeA", "SpokeB" } do
				local s = w:FindFirstChild(name)
				if s and s:IsA("BasePart") then
					s.Color = l.accent or Color3.new(1, 1, 1)
				end
			end
		end
	end)
end

local function update(dt: number)
	local S = RaceDrive.state
	local ignore: { Instance } = { localFolder }
	local cars = Workspace:FindFirstChild(RaceConfig.CARS)
	if cars then
		table.insert(ignore, cars)
	end
	for _, p in Players:GetPlayers() do
		if p.Character then
			table.insert(ignore, p.Character)
		end
	end
	rayParams.FilterDescendantsInstances = ignore
	local cam = Workspace.CurrentCamera
	for car, v in visuals do
		local root = car.PrimaryPart
		if not root then
			continue
		end
		local cf = root.CFrame
		local vel = root.AssemblyLinearVelocity
		local vF = vel:Dot(cf.LookVector)
		local vR = vel:Dot(cf.RightVector)
		local mineActive = v.mine and S.car == car
		local near = not cam or (cam.CFrame.Position - cf.Position).Magnitude < 400
		-- suspension: own car from the physics, others with their own rays (only when near)
		for i, offset in WHEELS do
			local comp = 0
			if mineActive then
				comp = S.compression[i]
			elseif near then
				local mount = cf * offset
				local hit = Workspace:Raycast(mount, -cf.UpVector * (C.suspension + C.wheelRadius), rayParams)
				if hit then
					comp = math.clamp(C.suspension - (hit.Distance - C.wheelRadius), 0, C.suspension)
				else
					comp = 0
				end
			else
				comp = C.restCompression
			end
			v.comp[i] += (comp - v.comp[i]) * math.min(1, dt * 20)
		end
		local steer: number
		if mineActive then
			steer = S.steer
		else
			local yawRate = root.AssemblyAngularVelocity:Dot(cf.UpVector)
			local yawMax = math.max(math.min(math.abs(vF) / C.turnRadius, C.maxYaw), 0.5)
			steer = math.clamp(-yawRate / yawMax, -1, 1) * (if vF < -1 then -1 else 1)
		end
		v.spin = (v.spin - vF / C.wheelRadius * dt) % (math.pi * 2)
		if near then
			for i, w in v.wheels do
				local offset = WHEELS[i]
				local y = offset.Y - (C.suspension - v.comp[i])
				local angle = if i <= 2 then -steer * MAX_STEER else 0
				local outward = if offset.X < 0 then -0.15 else 0.15
				w:PivotTo(
					cf
						* CFrame.new(offset.X + outward, y, offset.Z)
						* CFrame.Angles(0, angle, 0)
						* CFrame.Angles(v.spin, 0, 0)
				)
			end
		end
		local sliding = if mineActive then S.drifting else (math.abs(vR) > 16 and math.abs(vF) > 30)
		for _, pe in v.smoke do
			pe.Enabled = near and sliding
		end
		local speedShare = math.clamp(math.abs(vF) / C.topSpeed, 0, 1.3)
		if v.engine then
			local throttleish = if mineActive then 0.55 + 0.25 * (if S.boosting then 1 else 0) else 0.5
			v.engine.set(0.75 + 1.15 * speedShare, if v.mine then throttleish * 0.7 else 0.6)
		end
		if v.skid then
			v.skid.set(1, if mineActive and (S.drifting or (math.abs(vR) > 20 and math.abs(vF) > 25)) then 0.5 else 0)
		end
		if v.flame then
			local ex = v.flame.Parent :: BasePart
			ex.CFrame = cf * CFrame.new(0, -0.9, C.bodyFit.Z / 2)
			v.flame.Enabled = mineActive and S.boosting
		end
	end
end

function RaceCars.Start()
	localFolder = Instance.new("Folder")
	localFolder.Name = "RaceLocal"
	localFolder.Parent = Workspace
	local function watch(folder: Instance)
		for _, c in folder:GetChildren() do
			task.defer(add, c)
		end
		folder.ChildAdded:Connect(function(c)
			-- wait for the body to stream in
			task.wait(0.2)
			if c:IsA("Model") then
				c:WaitForChild(RaceConfig.PARTS.root, 5)
			end
			add(c)
		end)
	end
	local existing = Workspace:FindFirstChild(RaceConfig.CARS)
	if existing then
		watch(existing)
	end
	Workspace.ChildAdded:Connect(function(c)
		if c.Name == RaceConfig.CARS then
			watch(c)
		end
	end)
	RunService.RenderStepped:Connect(function(dt)
		local ok, err = pcall(update, dt)
		if not ok then
			warn("RaceCars:", err)
		end
	end)
end

return RaceCars
