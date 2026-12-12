--!strict
-- HUD coin counter ("SVC-munten") in the top-left corner, fed by leaderstats.Munten, with a "+N" popup and a
-- little bounce whenever the server awards coins (ModeRemotes.CoinPopup).

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local TweenService = game:GetService("TweenService")

local ModeShared = require(ReplicatedStorage.Shared.ModeShared)
local UiSound = require(script.Parent.UiSound)

local C = ModeShared.COLORS

local CoinHud = {}

local function new(className: string, props: { [string]: any }, parent: Instance?): any
	local inst = Instance.new(className)
	for k, v in props do
		(inst :: any)[k] = v
	end
	if parent then
		inst.Parent = parent
	end
	return inst
end

local function coinIcon(parent: Instance, size: number, pos: UDim2): Frame
	local coin = new("Frame", {
		Size = UDim2.fromOffset(size, size),
		Position = pos,
		BackgroundColor3 = C.gold,
	}, parent)
	new("UICorner", { CornerRadius = UDim.new(1, 0) }, coin)
	new("UIStroke", { Color = Color3.fromRGB(190, 130, 20), Thickness = 2 }, coin)
	new("UIGradient", {
		Color = ColorSequence.new(Color3.fromRGB(255, 236, 140), Color3.fromRGB(240, 170, 30)),
		Rotation = 45,
	}, coin)
	new("TextLabel", {
		Size = UDim2.fromScale(1, 1),
		BackgroundTransparency = 1,
		Text = "08",
		TextScaled = true,
		Font = Enum.Font.GothamBlack,
		TextColor3 = Color3.fromRGB(150, 90, 10),
	}, coin)
	return coin
end

function CoinHud.Start()
	local player = Players.LocalPlayer
	local gui = new("ScreenGui", {
		Name = "CoinHud",
		ResetOnSpawn = false,
		DisplayOrder = 5,
		ZIndexBehavior = Enum.ZIndexBehavior.Sibling,
	}, player:WaitForChild("PlayerGui"))

	local pill = new("Frame", {
		Name = "Coins",
		Size = UDim2.fromOffset(170, 50),
		Position = UDim2.fromOffset(12, 10),
		BackgroundColor3 = C.navy,
		BackgroundTransparency = 0.08,
	}, gui)
	new("UICorner", { CornerRadius = UDim.new(1, 0) }, pill)
	new("UIStroke", { Color = C.gold, Thickness = 2 }, pill)
	local scale = new("UIScale", {}, pill)
	coinIcon(pill, 38, UDim2.fromOffset(6, 6))
	local amount = new("TextLabel", {
		Size = UDim2.new(1, -56, 0, 30),
		Position = UDim2.fromOffset(50, 3),
		BackgroundTransparency = 1,
		Text = "0",
		TextScaled = true,
		Font = Enum.Font.GothamBlack,
		TextColor3 = C.white,
		TextXAlignment = Enum.TextXAlignment.Left,
	}, pill)
	new("TextLabel", {
		Size = UDim2.new(1, -56, 0, 14),
		Position = UDim2.fromOffset(50, 32),
		BackgroundTransparency = 1,
		Text = "SVC-munten",
		TextScaled = true,
		Font = Enum.Font.GothamBold,
		TextColor3 = C.gold,
		TextXAlignment = Enum.TextXAlignment.Left,
	}, pill)
	-- festive: a tiny Santa hat on the counter
	local hat = new("TextLabel", {
		Size = UDim2.fromOffset(26, 26),
		Position = UDim2.fromOffset(-6, -14),
		Rotation = -20,
		BackgroundTransparency = 1,
		Text = "🎅",
		TextScaled = true,
	}, pill)
	hat.ZIndex = 2

	-- shown value counts up smoothly to the real one
	local shown = Instance.new("NumberValue")
	shown.Changed:Connect(function(v: number)
		amount.Text = tostring(math.floor(v + 0.5))
	end)
	local function setTarget(v: number)
		TweenService:Create(shown, TweenInfo.new(0.6, Enum.EasingStyle.Quad), { Value = v }):Play()
	end

	task.spawn(function()
		local stats = player:WaitForChild("leaderstats", 60)
		local munten = stats and stats:WaitForChild("Munten", 60)
		if munten and munten:IsA("IntValue") then
			shown.Value = munten.Value
			munten.Changed:Connect(setTarget)
		end
	end)

	local function bounce()
		scale.Scale = 1.18
		TweenService:Create(scale, TweenInfo.new(0.45, Enum.EasingStyle.Back, Enum.EasingDirection.Out), { Scale = 1 })
			:Play()
	end

	local function popup(n: number, reason: string)
		UiSound.coin()
		bounce()
		local pop = new("TextLabel", {
			Size = UDim2.fromOffset(140, 40),
			Position = UDim2.fromOffset(60, 60),
			BackgroundTransparency = 1,
			Text = "+" .. n,
			TextScaled = true,
			Font = Enum.Font.GothamBlack,
			TextColor3 = C.gold,
			TextXAlignment = Enum.TextXAlignment.Left,
			ZIndex = 5,
		}, gui)
		new("UIStroke", { Color = Color3.fromRGB(120, 70, 0), Thickness = 2.5 }, pop)
		local sub = new("TextLabel", {
			Size = UDim2.fromScale(2, 0.45),
			Position = UDim2.fromScale(0, 0.95),
			BackgroundTransparency = 1,
			Text = reason,
			TextScaled = true,
			Font = Enum.Font.GothamBold,
			TextColor3 = C.white,
			TextXAlignment = Enum.TextXAlignment.Left,
		}, pop)
		new("UIStroke", { Color = C.navy, Thickness = 1.5 }, sub)
		local popScale = new("UIScale", { Scale = 0.3 }, pop)
		TweenService
			:Create(popScale, TweenInfo.new(0.35, Enum.EasingStyle.Back, Enum.EasingDirection.Out), { Scale = 1 })
			:Play()
		-- a few sparkle coins flying into the counter
		for i = 1, 5 do
			local spark = coinIcon(gui, 16, UDim2.fromOffset(90 + math.random(-30, 60), 110 + math.random(0, 40)))
			spark.ZIndex = 4
			TweenService:Create(
				spark,
				TweenInfo.new(0.5 + i * 0.07, Enum.EasingStyle.Quad, Enum.EasingDirection.In),
				{ Position = UDim2.fromOffset(25, 20), BackgroundTransparency = 0.6 }
			):Play()
			task.delay(0.5 + i * 0.07, function()
				spark:Destroy()
			end)
		end
		task.delay(0.9, function()
			local info = TweenInfo.new(1.0, Enum.EasingStyle.Quad, Enum.EasingDirection.In)
			TweenService:Create(pop, info, { Position = UDim2.fromOffset(60, 20), TextTransparency = 1 }):Play()
			TweenService:Create(sub, info, { TextTransparency = 1 }):Play()
			for _, stroke in { pop:FindFirstChildOfClass("UIStroke"), sub:FindFirstChildOfClass("UIStroke") } do
				TweenService:Create(stroke, info, { Transparency = 1 }):Play()
			end
			task.wait(1.0)
			pop:Destroy()
		end)
	end

	task.spawn(function()
		local remotes = ReplicatedStorage:WaitForChild(ModeShared.REMOTES_FOLDER)
		local ev = remotes:WaitForChild("CoinPopup") :: RemoteEvent
		ev.OnClientEvent:Connect(function(n: any, reason: any)
			if type(n) == "number" then
				popup(n, if type(reason) == "string" then reason else "")
			end
		end)
	end)
end

return CoinHud
