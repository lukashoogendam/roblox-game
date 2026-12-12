--!strict
-- Gentle snowfall around the local camera: one invisible emitter part that follows the camera,
-- with particles in world space so flakes keep drifting as the player walks.

local RunService = game:GetService("RunService")

local Snowfall = {}

local AREA = 90 -- studs: square around the camera that gets flakes
local HEIGHT = 28 -- studs above the camera where flakes appear

function Snowfall.Start(): () -> ()
	local camera = workspace.CurrentCamera
	local cloud = Instance.new("Part")
	cloud.Name = "SnowCloud"
	cloud.Anchored = true
	cloud.CanCollide = false
	cloud.CanQuery = false
	cloud.CanTouch = false
	cloud.CastShadow = false
	cloud.Transparency = 1
	cloud.Size = Vector3.new(AREA, 1, AREA)

	local flakes = Instance.new("ParticleEmitter")
	flakes.Name = "Snow"
	flakes.Texture = "rbxasset://textures/particles/sparkles_main.dds"
	flakes.EmissionDirection = Enum.NormalId.Bottom
	flakes.Shape = Enum.ParticleEmitterShape.Box
	flakes.ShapeInOut = Enum.ParticleEmitterShapeInOut.Outward
	flakes.ShapeStyle = Enum.ParticleEmitterShapeStyle.Volume
	flakes.Rate = 220
	flakes.Lifetime = NumberRange.new(7, 9)
	flakes.Speed = NumberRange.new(3.5, 5)
	flakes.SpreadAngle = Vector2.new(12, 12)
	flakes.Acceleration = Vector3.new(0.6, 0, 0.3) -- a light breeze
	flakes.Drag = 0.2
	flakes.Rotation = NumberRange.new(0, 360)
	flakes.RotSpeed = NumberRange.new(-40, 40)
	flakes.Size = NumberSequence.new({
		NumberSequenceKeypoint.new(0, 0.45, 0.15),
		NumberSequenceKeypoint.new(1, 0.45, 0.15),
	})
	flakes.Transparency = NumberSequence.new({
		NumberSequenceKeypoint.new(0, 1),
		NumberSequenceKeypoint.new(0.08, 0.15),
		NumberSequenceKeypoint.new(0.85, 0.15),
		NumberSequenceKeypoint.new(1, 1),
	})
	flakes.Color = ColorSequence.new(Color3.fromRGB(255, 255, 255))
	flakes.LightEmission = 0.5
	flakes.LightInfluence = 0.6
	flakes.Parent = cloud
	cloud.Parent = camera

	local conn = RunService.RenderStepped:Connect(function()
		local cam = workspace.CurrentCamera
		if cloud.Parent ~= cam then
			cloud.Parent = cam
		end
		local p = cam.CFrame.Position
		-- lead the view a little so flakes fill what the player is looking at
		local look = cam.CFrame.LookVector
		cloud.CFrame = CFrame.new(p.X + look.X * 15, p.Y + HEIGHT, p.Z + look.Z * 15)
	end)
	return function()
		conn:Disconnect()
		cloud:Destroy()
	end
end

return Snowfall
