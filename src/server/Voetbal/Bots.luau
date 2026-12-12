--!strict
-- NPC footballers for "Wedstrijd op veld 1": R15 rigs made from a HumanoidDescription (no assets needed) in the
-- team colours, server-owned and walked with Humanoid:Move. Kerst-FC players are Christmas elves with a pointy
-- hat; the keepers are a snowman-white SVC keeper and Santa himself for Kerst-FC.
-- The thinking (chase, dribble, shoot) lives in the mode; this module only makes and animates the bodies.

local Players = game:GetService("Players")

local Bots = {}

local RUN_ANIM = "rbxassetid://507767714" -- Roblox's default R15 run
local IDLE_ANIM = "rbxassetid://507766388" -- Roblox's default R15 idle

local RED = Color3.fromRGB(200, 16, 46)
local WHITE = Color3.fromRGB(245, 245, 245)
local GREEN = Color3.fromRGB(46, 160, 80)
local DARK_GREEN = Color3.fromRGB(24, 100, 50)
local SKINS = {
	Color3.fromRGB(255, 220, 190),
	Color3.fromRGB(234, 184, 146),
	Color3.fromRGB(198, 140, 100),
	Color3.fromRGB(140, 94, 64),
}

Bots.NAMES = {
	{ "Robo-Rood", "Robo-Flits", "Robo-Turbo", "Robo-Wit" },
	{ "Elf Twinkel", "Elf Pepernoot", "Elf Hulst", "Elf Sneeuwvlok" },
}
Bots.KEEPER_NAMES = { "Sneeuwpop de Keeper", "Kerstman" }

export type Body = {
	model: Model,
	humanoid: Humanoid,
	root: BasePart,
	run: AnimationTrack?,
	idle: AnimationTrack?,
	running: boolean,
}

local function hat(char: Model, color: Color3, tip: Color3)
	local head = char:FindFirstChild("Head")
	if not (head and head:IsA("BasePart")) then
		return
	end
	local top = head.CFrame * CFrame.new(0, head.Size.Y / 2, 0)
	local w = math.max(head.Size.X, head.Size.Z) + 0.15
	local vertical = CFrame.Angles(0, 0, math.rad(90))
	local function piece(shape: Enum.PartType, size: Vector3, offset: CFrame, c: Color3)
		local p = Instance.new("Part")
		p.Name = "BotHat"
		p.Shape = shape
		p.Size = size
		p.Color = c
		p.Material = Enum.Material.Fabric
		p.CanCollide = false
		p.CanQuery = false
		p.CanTouch = false
		p.Massless = true
		p.CFrame = top * offset
		local weld = Instance.new("WeldConstraint")
		weld.Part0 = head
		weld.Part1 = p
		weld.Parent = p
		p.Parent = char
	end
	local cyl, ball = Enum.PartType.Cylinder, Enum.PartType.Ball
	piece(cyl, Vector3.new(0.3, w, w), CFrame.new(0, 0.05, 0) * vertical, WHITE)
	piece(cyl, Vector3.new(0.55, w * 0.8, w * 0.8), CFrame.new(0, 0.45, 0) * vertical, color)
	piece(
		cyl,
		Vector3.new(0.5, w * 0.5, w * 0.5),
		CFrame.new(0.15, 0.85, -0.05) * CFrame.Angles(0, 0, math.rad(-18)) * vertical,
		color
	)
	piece(
		cyl,
		Vector3.new(0.4, w * 0.28, w * 0.28),
		CFrame.new(0.42, 1.1, -0.1) * CFrame.Angles(0, 0, math.rad(-42)) * vertical,
		color
	)
	piece(ball, Vector3.new(0.4, 0.4, 0.4), CFrame.new(0.66, 1.2, -0.12), tip)
end

local function beard(char: Model)
	local head = char:FindFirstChild("Head")
	if not (head and head:IsA("BasePart")) then
		return
	end
	local p = Instance.new("Part")
	p.Name = "BotBeard"
	p.Shape = Enum.PartType.Ball
	p.Size = Vector3.new(1.2, 1.1, 0.8)
	p.Color = WHITE
	p.Material = Enum.Material.Fabric
	p.CanCollide = false
	p.CanQuery = false
	p.CanTouch = false
	p.Massless = true
	p.CFrame = head.CFrame * CFrame.new(0, -0.45, -0.45)
	local weld = Instance.new("WeldConstraint")
	weld.Part0 = head
	weld.Part1 = p
	weld.Parent = p
	p.Parent = char
end

local function describe(team: number, keeper: boolean, index: number): HumanoidDescription
	local d = Instance.new("HumanoidDescription")
	local skin = SKINS[(index - 1) % #SKINS + 1]
	d.HeadColor = skin
	local shirt, arms, legs
	if team == 1 then
		shirt, arms, legs = RED, WHITE, WHITE
		if keeper then
			shirt, arms, legs = Color3.fromRGB(255, 200, 60), Color3.fromRGB(255, 200, 60), Color3.fromRGB(30, 30, 40)
		end
	else
		shirt, arms, legs = GREEN, GREEN, DARK_GREEN
		if keeper then
			skin = SKINS[1]
			d.HeadColor = skin
			shirt, arms, legs = RED, RED, RED
		end
	end
	d.TorsoColor = shirt
	d.LeftArmColor = arms
	d.RightArmColor = arms
	d.LeftLegColor = legs
	d.RightLegColor = legs
	-- small and round: they are kids' opponents
	d.HeightScale = 0.9
	d.WidthScale = 0.95
	d.DepthScale = 0.95
	d.HeadScale = 1.1
	return d
end

-- make one bot standing at `cf`; returns nil when the rig cannot be made
function Bots.spawn(parent: Instance, team: number, keeper: boolean, index: number, name: string, cf: CFrame): Body?
	local ok, model = pcall(function()
		return Players:CreateHumanoidModelFromDescription(describe(team, keeper, index), Enum.HumanoidRigType.R15)
	end)
	if not ok or not model then
		warn("Voetbal: could not make a bot:", model)
		return nil
	end
	local char = model :: Model
	local hum = char:FindFirstChildOfClass("Humanoid")
	local root = char:FindFirstChild("HumanoidRootPart")
	if not (hum and root and root:IsA("BasePart")) then
		char:Destroy()
		return nil
	end
	for _, d in char:GetDescendants() do
		if d:IsA("LuaSourceContainer") then
			d:Destroy()
		end
	end
	char.Name = name
	char.ModelStreamingMode = Enum.ModelStreamingMode.Atomic
	hum.DisplayName = name
	hum.NameDisplayDistance = 90
	hum.HealthDisplayType = Enum.HumanoidHealthDisplayType.AlwaysOff
	hum.BreakJointsOnDeath = false
	hum.RequiresNeck = false
	hum:SetStateEnabled(Enum.HumanoidStateType.Dead, false)
	hum:SetStateEnabled(Enum.HumanoidStateType.FallingDown, false)
	hum:SetStateEnabled(Enum.HumanoidStateType.Ragdoll, false)
	hum:SetStateEnabled(Enum.HumanoidStateType.Climbing, false)
	hum:SetStateEnabled(Enum.HumanoidStateType.Seated, false)
	if team == 2 then
		if keeper then
			hat(char, RED, WHITE)
			beard(char)
		else
			hat(char, RED, WHITE)
		end
	end
	char:PivotTo(cf)
	char.Parent = parent
	pcall(function()
		root:SetNetworkOwner(nil)
	end)
	local body: Body = { model = char, humanoid = hum, root = root, running = false }
	local animator = hum:FindFirstChildOfClass("Animator") or Instance.new("Animator")
	animator.Parent = hum
	pcall(function()
		local run = Instance.new("Animation")
		run.AnimationId = RUN_ANIM
		body.run = animator:LoadAnimation(run)
		local idle = Instance.new("Animation")
		idle.AnimationId = IDLE_ANIM
		body.idle = animator:LoadAnimation(idle)
		if body.idle then
			body.idle.Looped = true
			body.idle:Play()
		end
		if body.run then
			body.run.Looped = true
		end
	end)
	return body
end

-- walk in a flat world direction (zero vector = stand still) and keep the run / idle clips in step
function Bots.walk(b: Body, dir: Vector3, speed: number)
	local hum = b.humanoid
	hum.WalkSpeed = speed
	hum:Move(dir, false)
	local moving = dir.Magnitude > 0.05
	if moving ~= b.running then
		b.running = moving
		if moving then
			if b.idle then
				b.idle:Stop(0.2)
			end
			if b.run then
				b.run:Play(0.15)
			end
		else
			if b.run then
				b.run:Stop(0.2)
			end
			if b.idle then
				b.idle:Play(0.2)
			end
		end
	end
	if moving and b.run then
		b.run:AdjustSpeed(math.clamp(speed / 16, 0.6, 1.2))
	end
end

function Bots.cheer(b: Body)
	b.humanoid.Jump = true
end

return Bots
