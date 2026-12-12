--!strict
-- Kerstwinkel shop window: opened from the ProximityPrompt on the market stall by the Christmas tree.
-- Shows each upgrade with its level, what the next level gives and the price; the buy buttons only send a
-- request, the server checks the coins and the distance (Server.Upgrades). The Kerstster (rebirth) card asks
-- for a second click before it resets your upgrades. Closes with X or when you walk away.

local GuiService = game:GetService("GuiService")
local Players = game:GetService("Players")
local ProximityPromptService = game:GetService("ProximityPromptService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local TweenService = game:GetService("TweenService")
local UserInputService = game:GetService("UserInputService")
local Workspace = game:GetService("Workspace")

local ModeShared = require(ReplicatedStorage.Shared.ModeShared)
local PresentShared = require(ReplicatedStorage.Shared.PresentShared)
local UiSound = require(script.Parent.UiSound)

local C = ModeShared.COLORS

local Kerstwinkel = {}

local player = Players.LocalPlayer
local request: RemoteEvent? = nil
local window: Frame
local scaler: UIScale
local coinsLabel: TextLabel
local refreshers: { () -> () } = {}
local isOpen = false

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

local function label(parent: Instance, props: { [string]: any }): TextLabel
	local base: { [string]: any } = {
		BackgroundTransparency = 1,
		TextScaled = true,
		TextWrapped = true,
		Font = Enum.Font.GothamBold,
		TextColor3 = C.white,
		TextXAlignment = Enum.TextXAlignment.Left,
	}
	for k, v in props do
		base[k] = v
	end
	return new("TextLabel", base, parent)
end

local function button(parent: Instance, props: { [string]: any }): TextButton
	local base: { [string]: any } = {
		BackgroundColor3 = C.green,
		TextScaled = true,
		Font = Enum.Font.GothamBlack,
		TextColor3 = C.white,
		AutoButtonColor = true,
		Selectable = true,
	}
	for k, v in props do
		base[k] = v
	end
	local b = new("TextButton", base, parent)
	new("UICorner", { CornerRadius = UDim.new(0, 12) }, b)
	new("UIPadding", {
		PaddingTop = UDim.new(0.2, 0),
		PaddingBottom = UDim.new(0.2, 0),
		PaddingLeft = UDim.new(0, 8),
		PaddingRight = UDim.new(0, 8),
	}, b)
	local sc = new("UIScale", {}, b)
	b.MouseButton1Down:Connect(function()
		TweenService:Create(sc, TweenInfo.new(0.08), { Scale = 0.93 }):Play()
	end)
	b.MouseButton1Up:Connect(function()
		TweenService:Create(sc, TweenInfo.new(0.15, Enum.EasingStyle.Back), { Scale = 1 }):Play()
	end)
	b.MouseLeave:Connect(function()
		sc.Scale = 1
	end)
	return b
end

local function coins(): number
	local stats = player:FindFirstChild("leaderstats")
	local m = stats and stats:FindFirstChild("Munten")
	return if m and m:IsA("IntValue") then m.Value else 0
end

local function send(action: string, arg: string?)
	if request then
		request:FireServer(action, arg)
	end
end

local function refreshAll()
	coinsLabel.Text = "💰 " .. coins()
	for _, f in refreshers do
		f()
	end
end

-- ── cards ─────────────────────────────────────────────────────────────────

local function card(list: Frame, order: number, color: Color3): Frame
	local f = new("Frame", {
		Size = UDim2.new(1, 0, 0, 92),
		BackgroundColor3 = color,
		LayoutOrder = order,
	}, list)
	new("UICorner", { CornerRadius = UDim.new(0, 14) }, f)
	return f
end

local function upgradeCard(list: Frame, order: number, u: PresentShared.Upgrade)
	local f = card(list, order, C.navyLight)
	label(f, {
		Size = UDim2.fromOffset(56, 56),
		Position = UDim2.fromOffset(10, 18),
		Text = u.icon,
		TextXAlignment = Enum.TextXAlignment.Center,
	})
	local title = label(f, {
		Size = UDim2.new(1, -220, 0, 24),
		Position = UDim2.fromOffset(74, 8),
		Font = Enum.Font.GothamBlack,
	})
	label(f, {
		Size = UDim2.new(1, -220, 0, 18),
		Position = UDim2.fromOffset(74, 34),
		Text = u.description,
		TextColor3 = Color3.fromRGB(200, 205, 225),
	})
	local effect = label(f, {
		Size = UDim2.new(1, -220, 0, 20),
		Position = UDim2.fromOffset(74, 60),
		TextColor3 = C.gold,
	})
	local buy = button(f, {
		Size = UDim2.fromOffset(130, 52),
		Position = UDim2.new(1, -142, 0.5, -26),
	})
	buy.Activated:Connect(function()
		send("buy", u.id)
	end)
	table.insert(refreshers, function()
		local level = (player:GetAttribute("Upg_" .. u.id) :: number?) or 0
		title.Text = string.format("%s  (niveau %d/%d)", u.name, level, u.max)
		local price = PresentShared.price(u, level)
		if price then
			effect.Text = string.format("%s  ➜  %s", u.effect(level), u.effect(level + 1))
			buy.Text = "💰 " .. price
			buy.BackgroundColor3 = if coins() >= price then C.green else C.grey
		else
			effect.Text = u.effect(level) .. "  (MAX)"
			buy.Text = "MAX ⭐"
			buy.BackgroundColor3 = C.gold
		end
	end)
end

local function rebirthCard(list: Frame, order: number)
	local f = card(list, order, Color3.fromRGB(70, 52, 10))
	new("UIStroke", { Color = C.gold, Thickness = 2 }, f)
	label(f, {
		Size = UDim2.fromOffset(56, 56),
		Position = UDim2.fromOffset(10, 18),
		Text = "🌟",
		TextXAlignment = Enum.TextXAlignment.Center,
	})
	local title = label(f, {
		Size = UDim2.new(1, -220, 0, 24),
		Position = UDim2.fromOffset(74, 8),
		Font = Enum.Font.GothamBlack,
		TextColor3 = C.gold,
	})
	label(f, {
		Size = UDim2.new(1, -220, 0, 40),
		Position = UDim2.fromOffset(74, 36),
		Text = "Je upgrades beginnen opnieuw, maar elk cadeautje is voor altijd 50% meer waard!",
		TextColor3 = Color3.fromRGB(240, 230, 200),
	})
	local buy = button(f, {
		Size = UDim2.fromOffset(130, 52),
		Position = UDim2.new(1, -142, 0.5, -26),
	})
	local armedUntil = 0
	local function render()
		local stars = (player:GetAttribute("Kerststerren") :: number?) or 0
		title.Text = string.format("Kerstster  (je hebt er %d)", stars)
		local price = PresentShared.rebirthPrice(stars)
		if not price then
			buy.Text = "MAX ⭐"
			buy.BackgroundColor3 = C.gold
		elseif os.clock() < armedUntil then
			buy.Text = "Zeker? Klik!"
			buy.BackgroundColor3 = C.red
		else
			buy.Text = "💰 " .. price
			buy.BackgroundColor3 = if coins() >= price then C.green else C.grey
		end
	end
	buy.Activated:Connect(function()
		local stars = (player:GetAttribute("Kerststerren") :: number?) or 0
		local price = PresentShared.rebirthPrice(stars)
		if not price then
			return
		end
		if os.clock() < armedUntil then
			armedUntil = 0
			send("rebirth")
		elseif coins() >= price then
			armedUntil = os.clock() + 3
			UiSound.chime(1.2, 0.4)
			task.delay(3.05, render)
		else
			send("rebirth") -- the server explains how many coins are missing
		end
		render()
	end)
	table.insert(refreshers, render)
end

-- ── open / close ──────────────────────────────────────────────────────────

local function close()
	if not isOpen then
		return
	end
	isOpen = false
	local tw = TweenService:Create(scaler, TweenInfo.new(0.15, Enum.EasingStyle.Quad, Enum.EasingDirection.In), {
		Scale = 0.01,
	})
	tw:Play()
	tw.Completed:Once(function()
		if not isOpen then
			window.Visible = false
		end
	end)
	if GuiService.SelectedObject and GuiService.SelectedObject:IsDescendantOf(window) then
		GuiService.SelectedObject = nil
	end
end

local function shopPoint(): BasePart?
	local map = Workspace:FindFirstChild("ClubMap")
	local shop = map and map:FindFirstChild(PresentShared.SHOP_NAME)
	local point = shop and shop:FindFirstChild(PresentShared.PROMPT_POINT)
	return if point and point:IsA("BasePart") then point else nil
end

local function open()
	refreshAll()
	if isOpen then
		return
	end
	isOpen = true
	UiSound.chime(1.3, 0.45)
	local cam = Workspace.CurrentCamera
	local vp = if cam then cam.ViewportSize else Vector2.new(1280, 720)
	local fit = math.min(1, (vp.Y - 40) / 620, (vp.X - 20) / 560)
	window.Visible = true
	scaler.Scale = 0.01
	TweenService:Create(scaler, TweenInfo.new(0.3, Enum.EasingStyle.Back, Enum.EasingDirection.Out), {
		Scale = math.max(0.5, fit),
	}):Play()
	local ok, gamepad = pcall(function()
		return UserInputService.PreferredInput == Enum.PreferredInput.Gamepad
	end)
	if ok and gamepad then
		local first = window:FindFirstChildWhichIsA("TextButton", true)
		if first then
			GuiService.SelectedObject = first
		end
	end
	-- close when walking away
	task.spawn(function()
		while isOpen do
			task.wait(0.5)
			local point = shopPoint()
			local char = player.Character
			local hrp = char and char:FindFirstChild("HumanoidRootPart")
			if
				not point
				or not (hrp and hrp:IsA("BasePart"))
				or (hrp.Position - point.Position).Magnitude > PresentShared.SHOP_RANGE
			then
				close()
			end
		end
	end)
end

function Kerstwinkel.Start()
	local gui = new("ScreenGui", {
		Name = "Kerstwinkel",
		ResetOnSpawn = false,
		IgnoreGuiInset = true,
		DisplayOrder = 12,
		ZIndexBehavior = Enum.ZIndexBehavior.Sibling,
	}, player:WaitForChild("PlayerGui"))

	window = new("Frame", {
		Name = "Window",
		AnchorPoint = Vector2.new(0.5, 0.5),
		Position = UDim2.fromScale(0.5, 0.5),
		Size = UDim2.fromOffset(540, 600),
		BackgroundColor3 = C.navy,
		Visible = false,
		Active = true,
	}, gui)
	new("UICorner", { CornerRadius = UDim.new(0, 22) }, window)
	new("UIStroke", { Color = C.white, Thickness = 3, Transparency = 0.2 }, window)
	scaler = new("UIScale", {}, window)

	local header = new("Frame", {
		Size = UDim2.new(1, 0, 0, 78),
		BackgroundColor3 = C.red,
	}, window)
	new("UICorner", { CornerRadius = UDim.new(0, 22) }, header)
	new("Frame", { -- square off the header's bottom corners
		Size = UDim2.new(1, 0, 0, 22),
		Position = UDim2.new(0, 0, 1, -22),
		BackgroundColor3 = C.red,
		BorderSizePixel = 0,
	}, header)
	label(header, {
		Size = UDim2.new(1, -200, 0, 40),
		Position = UDim2.fromOffset(20, 8),
		Text = "🎄 Kerstwinkel",
		Font = Enum.Font.GothamBlack,
	})
	label(header, {
		Size = UDim2.new(1, -200, 0, 20),
		Position = UDim2.fromOffset(22, 50),
		Text = "Koop upgrades met je SVC-munten!",
		TextColor3 = Color3.fromRGB(255, 225, 225),
	})
	coinsLabel = label(header, {
		Size = UDim2.fromOffset(120, 30),
		Position = UDim2.new(1, -180, 0, 24),
		Text = "💰 0",
		Font = Enum.Font.GothamBlack,
		TextColor3 = C.gold,
		TextXAlignment = Enum.TextXAlignment.Right,
	})
	local x = button(header, {
		Size = UDim2.fromOffset(44, 44),
		Position = UDim2.new(1, -54, 0, 17),
		Text = "✕",
		BackgroundColor3 = C.redDark,
	})
	x.Activated:Connect(close)

	local list = new("Frame", {
		Size = UDim2.new(1, -28, 1, -96),
		Position = UDim2.fromOffset(14, 88),
		BackgroundTransparency = 1,
	}, window)
	new("UIListLayout", {
		Padding = UDim.new(0, 8),
		SortOrder = Enum.SortOrder.LayoutOrder,
	}, list)
	for i, u in PresentShared.UPGRADES do
		upgradeCard(list, i, u)
	end
	rebirthCard(list, 100)

	local watched = {}
	for _, u in PresentShared.UPGRADES do
		table.insert(watched, "Upg_" .. u.id)
	end
	table.insert(watched, "Kerststerren")
	for _, name in watched do
		player:GetAttributeChangedSignal(name):Connect(function()
			if isOpen then
				refreshAll()
			end
		end)
	end
	task.spawn(function()
		local stats = player:WaitForChild("leaderstats", 60)
		local m = stats and stats:WaitForChild("Munten", 60)
		if m and m:IsA("IntValue") then
			m.Changed:Connect(function()
				if isOpen then
					refreshAll()
				end
			end)
		end
	end)

	ProximityPromptService.PromptTriggered:Connect(function(prompt: ProximityPrompt, who: Player)
		if who == player and prompt.Name == "KerstwinkelPrompt" then
			open()
		end
	end)

	task.spawn(function()
		local remotes = ReplicatedStorage:WaitForChild(ModeShared.REMOTES_FOLDER)
		request = remotes:WaitForChild(PresentShared.REQUEST, 60) :: RemoteEvent?
	end)
end

return Kerstwinkel
