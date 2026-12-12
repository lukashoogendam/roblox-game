--!strict
-- Client side of the gift safe under the Christmas tree. Its prompt opens a big keypad (mouse, touch, gamepad
-- and number keys); the guess goes to the server (ReplicatedStorage.GiftSafeRemote), which alone knows the codes.
-- On success the door swings open (locally), confetti bursts out and a 3D gift card rises and spins out of the
-- safe, made here so only this player sees it, with a 2D panel whose code can be selected and copied.

local GuiService = game:GetService("GuiService")
local Players = game:GetService("Players")
local ProximityPromptService = game:GetService("ProximityPromptService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local TweenService = game:GetService("TweenService")
local UserInputService = game:GetService("UserInputService")

local GiftSafe = {}

local RED = Color3.fromRGB(200, 16, 46)
local RED_DARK = Color3.fromRGB(140, 8, 30)
local WHITE = Color3.fromRGB(255, 255, 255)
local GOLD = Color3.fromRGB(255, 205, 70)
local STEEL = Color3.fromRGB(46, 50, 58)
local DISPLAY = Color3.fromRGB(24, 60, 34)
local DISPLAY_TEXT = Color3.fromRGB(150, 255, 160)
local MAX_DIGITS = 10
local DOOR_ANGLE = 105 -- degrees

local DIGIT_KEYS: { [Enum.KeyCode]: string } = {}
for i, name in { "Zero", "One", "Two", "Three", "Four", "Five", "Six", "Seven", "Eight", "Nine" } do
	DIGIT_KEYS[(Enum.KeyCode :: any)[name]] = tostring(i - 1)
	DIGIT_KEYS[(Enum.KeyCode :: any)["Keypad" .. name]] = tostring(i - 1)
end

local function corner(parent: Instance, radius: number)
	local c = Instance.new("UICorner")
	c.CornerRadius = UDim.new(radius, 0)
	c.Parent = parent
end

local function stroke(parent: Instance, color: Color3, thickness: number)
	local s = Instance.new("UIStroke")
	s.Color = color
	s.Thickness = thickness
	s.ApplyStrokeMode = Enum.ApplyStrokeMode.Border
	s.Parent = parent
end

local function label(parent: Instance, text: string, pos: UDim2, size: UDim2, color: Color3, font: Enum.Font): TextLabel
	local t = Instance.new("TextLabel")
	t.BackgroundTransparency = 1
	t.Position = pos
	t.Size = size
	t.Text = text
	t.TextScaled = true
	t.Font = font
	t.TextColor3 = color
	t.Parent = parent
	return t
end

local function button(parent: Instance, name: string, text: string, color: Color3, textColor: Color3): TextButton
	local b = Instance.new("TextButton")
	b.Name = name
	b.Text = text
	b.TextScaled = true
	b.Font = Enum.Font.GothamBlack
	b.TextColor3 = textColor
	b.BackgroundColor3 = color
	b.AutoButtonColor = true
	b.Parent = parent
	corner(b, 0.2)
	local pad = Instance.new("UIPadding")
	pad.PaddingTop = UDim.new(0.18, 0)
	pad.PaddingBottom = UDim.new(0.18, 0)
	pad.Parent = b
	return b
end

-- the festive card face (also used on the back of the 3D card)
local function cardFace(part: BasePart, face: Enum.NormalId, title: string, code: string)
	local gui = Instance.new("SurfaceGui")
	gui.Face = face
	gui.SizingMode = Enum.SurfaceGuiSizingMode.FixedSize
	gui.CanvasSize = Vector2.new(680, 430)
	gui.LightInfluence = 0
	gui.Brightness = 1.2
	gui.Parent = part
	local bg = Instance.new("Frame")
	bg.Size = UDim2.fromScale(1, 1)
	bg.BackgroundColor3 = RED
	bg.BorderSizePixel = 0
	bg.Parent = gui
	local grad = Instance.new("UIGradient")
	grad.Color = ColorSequence.new(RED, RED_DARK)
	grad.Rotation = 35
	grad.Parent = bg
	-- white diagonal stripe, like the club shirt sash
	local sash = Instance.new("Frame")
	sash.AnchorPoint = Vector2.new(0.5, 0.5)
	sash.Position = UDim2.fromScale(0.82, 0.3)
	sash.Size = UDim2.fromScale(0.16, 1.6)
	sash.Rotation = 30
	sash.BackgroundColor3 = WHITE
	sash.BorderSizePixel = 0
	sash.Parent = bg
	bg.ClipsDescendants = true
	label(bg, title, UDim2.fromScale(0.06, 0.06), UDim2.fromScale(0.6, 0.18), WHITE, Enum.Font.GothamBlack).TextXAlignment =
		Enum.TextXAlignment.Left
	label(
		bg,
		"SVC '08  *  Vrolijk Kerstfeest!",
		UDim2.fromScale(0.06, 0.25),
		UDim2.fromScale(0.6, 0.09),
		GOLD,
		Enum.Font.GothamBold
	).TextXAlignment =
		Enum.TextXAlignment.Left
	local box = Instance.new("Frame")
	box.Position = UDim2.fromScale(0.05, 0.44)
	box.Size = UDim2.fromScale(0.9, 0.3)
	box.BackgroundColor3 = WHITE
	box.Parent = bg
	corner(box, 0.15)
	stroke(box, GOLD, 4)
	local codeText = label(
		box,
		code,
		UDim2.fromScale(0.04, 0.12),
		UDim2.fromScale(0.92, 0.76),
		Color3.fromRGB(20, 20, 24),
		Enum.Font.RobotoMono
	)
	codeText.TextScaled = true
	label(bg, "* * *", UDim2.fromScale(0.06, 0.8), UDim2.fromScale(0.3, 0.12), WHITE, Enum.Font.GothamBlack).TextXAlignment =
		Enum.TextXAlignment.Left
	label(bg, "KAMPIOEN", UDim2.fromScale(0.5, 0.8), UDim2.fromScale(0.44, 0.12), WHITE, Enum.Font.GothamBlack).TextXAlignment =
		Enum.TextXAlignment.Right
end

function GiftSafe.Start()
	task.spawn(function()
		local player = Players.LocalPlayer
		local remote = ReplicatedStorage:WaitForChild("GiftSafeRemote") :: RemoteFunction
		local safe = workspace:WaitForChild("ClubMap"):WaitForChild("GiftSafe") :: Model
		local door = safe:WaitForChild("Door") :: Model
		local body = safe:WaitForChild("Body") :: BasePart
		local cardStart = body:WaitForChild("CardStart") :: Attachment
		local closedPivot = door:GetPivot()

		-- ── GUI ──
		local gui = Instance.new("ScreenGui")
		gui.Name = "GiftSafeGui"
		gui.ResetOnSpawn = false
		gui.IgnoreGuiInset = true
		gui.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
		gui.Parent = player:WaitForChild("PlayerGui")

		local toast =
			label(gui, "", UDim2.fromScale(0.5, 0.12), UDim2.fromScale(0.8, 0.07), WHITE, Enum.Font.GothamBlack)
		toast.AnchorPoint = Vector2.new(0.5, 0)
		toast.BackgroundTransparency = 0.15
		toast.BackgroundColor3 = RED
		toast.Visible = false
		corner(toast, 0.3)
		local toastId = 0
		local function showToast(text: string)
			toastId += 1
			local id = toastId
			toast.Text = text
			toast.Visible = true
			task.delay(3.5, function()
				if toastId == id then
					toast.Visible = false
				end
			end)
		end

		-- keypad
		local pad = Instance.new("Frame")
		pad.Name = "Keypad"
		pad.AnchorPoint = Vector2.new(0.5, 0.5)
		pad.Position = UDim2.fromScale(0.5, 0.5)
		pad.Size = UDim2.fromScale(0.9, 0.9)
		pad.BackgroundColor3 = STEEL
		pad.Visible = false
		pad.Parent = gui
		corner(pad, 0.06)
		stroke(pad, GOLD, 4)
		local aspect = Instance.new("UIAspectRatioConstraint")
		aspect.AspectRatio = 0.7
		aspect.Parent = pad
		local limit = Instance.new("UISizeConstraint")
		limit.MaxSize = Vector2.new(420, 600)
		limit.Parent = pad
		local padCentre = pad.Position
		label(pad, "Kerstkluis", UDim2.fromScale(0.05, 0.025), UDim2.fromScale(0.7, 0.08), GOLD, Enum.Font.GothamBlack)
		local close = button(pad, "Close", "X", RED, WHITE)
		close.Position = UDim2.fromScale(0.83, 0.02)
		close.Size = UDim2.fromScale(0.13, 0.09)
		local display = Instance.new("TextLabel")
		display.Position = UDim2.fromScale(0.06, 0.13)
		display.Size = UDim2.fromScale(0.88, 0.13)
		display.BackgroundColor3 = DISPLAY
		display.Font = Enum.Font.RobotoMono
		display.TextScaled = true
		display.TextColor3 = DISPLAY_TEXT
		display.Parent = pad
		corner(display, 0.15)
		local message =
			label(pad, "", UDim2.fromScale(0.06, 0.27), UDim2.fromScale(0.88, 0.05), WHITE, Enum.Font.GothamBold)
		local grid = Instance.new("Frame")
		grid.BackgroundTransparency = 1
		grid.Position = UDim2.fromScale(0.06, 0.34)
		grid.Size = UDim2.fromScale(0.88, 0.63)
		grid.Parent = pad
		local layout = Instance.new("UIGridLayout")
		layout.CellSize = UDim2.fromScale(0.31, 0.22)
		layout.CellPadding = UDim2.fromScale(0.035, 0.04)
		layout.SortOrder = Enum.SortOrder.LayoutOrder
		layout.Parent = grid

		local entered = ""
		local function refresh()
			display.Text = if entered == "" then "_ _ _ _" else entered
		end
		refresh()

		local busy = false -- a request or animation is running
		local keys: { TextButton } = {}
		local okButton: TextButton
		for i, k in { "1", "2", "3", "4", "5", "6", "7", "8", "9", "Wis", "0", "OK" } do
			local b = if k == "Wis"
				then button(grid, "Clear", k, Color3.fromRGB(230, 160, 40), WHITE)
				elseif k == "OK" then button(grid, "OK", k, Color3.fromRGB(40, 160, 70), WHITE)
				else button(grid, "Key" .. k, k, Color3.fromRGB(235, 236, 240), Color3.fromRGB(30, 30, 36))
			b.LayoutOrder = i
			table.insert(keys, b)
			if k == "OK" then
				okButton = b
			end
		end

		-- card panel (2D copy of the code)
		local panel = Instance.new("Frame")
		panel.Name = "CardPanel"
		panel.AnchorPoint = Vector2.new(0.5, 1)
		panel.Position = UDim2.new(0.5, 0, 1, -20)
		panel.Size = UDim2.fromScale(0.92, 0.34)
		panel.BackgroundColor3 = RED
		panel.Visible = false
		panel.Parent = gui
		corner(panel, 0.08)
		stroke(panel, WHITE, 4)
		local panelLimit = Instance.new("UISizeConstraint")
		panelLimit.MaxSize = Vector2.new(560, 240)
		panelLimit.Parent = panel
		local panelTitle =
			label(panel, "", UDim2.fromScale(0.05, 0.05), UDim2.fromScale(0.9, 0.2), WHITE, Enum.Font.GothamBlack)
		local codeBox = Instance.new("TextBox")
		codeBox.Name = "Code"
		codeBox.Position = UDim2.fromScale(0.05, 0.3)
		codeBox.Size = UDim2.fromScale(0.9, 0.3)
		codeBox.BackgroundColor3 = WHITE
		codeBox.TextColor3 = Color3.fromRGB(20, 20, 24)
		codeBox.Font = Enum.Font.RobotoMono
		codeBox.TextScaled = true
		codeBox.TextEditable = false
		codeBox.ClearTextOnFocus = false
		codeBox.Parent = panel
		corner(codeBox, 0.15)
		local codePad = Instance.new("UIPadding")
		codePad.PaddingLeft = UDim.new(0.04, 0)
		codePad.PaddingRight = UDim.new(0.04, 0)
		codePad.PaddingTop = UDim.new(0.1, 0)
		codePad.PaddingBottom = UDim.new(0.1, 0)
		codePad.Parent = codeBox
		label(
			panel,
			"Klik op de code, selecteer alles en kopieer (Ctrl+C)",
			UDim2.fromScale(0.05, 0.63),
			UDim2.fromScale(0.9, 0.1),
			WHITE,
			Enum.Font.GothamBold
		)
		local closePanel = button(panel, "Close", "Sluiten", WHITE, RED)
		closePanel.Position = UDim2.fromScale(0.3, 0.76)
		closePanel.Size = UDim2.fromScale(0.4, 0.2)

		-- ── door, effects, card ──
		local doorTween: Tween?
		local angle = Instance.new("NumberValue")
		angle.Changed:Connect(function(v: number)
			door:PivotTo(closedPivot * CFrame.Angles(0, -math.rad(v), 0))
		end)
		local light: PointLight?
		local function swingDoor(open: boolean)
			if doorTween then
				doorTween:Cancel()
			end
			local info = if open
				then TweenInfo.new(1.2, Enum.EasingStyle.Back, Enum.EasingDirection.Out)
				else TweenInfo.new(0.8, Enum.EasingStyle.Quad, Enum.EasingDirection.In)
			local tween = TweenService:Create(angle, info, { Value = if open then DOOR_ANGLE else 0 })
			doorTween = tween
			tween:Play()
			if open and not light then
				local l = Instance.new("PointLight")
				l.Color = GOLD
				l.Range = 10
				l.Brightness = 3
				l.Parent = cardStart
				light = l
			elseif not open and light then
				light:Destroy()
				light = nil
			end
		end

		local function burst()
			local at = Instance.new("Attachment")
			at.Parent = body
			at.WorldCFrame = cardStart.WorldCFrame
			local confetti = Instance.new("ParticleEmitter")
			confetti.Texture = "rbxasset://textures/particles/sparkles_main.dds"
			confetti.Color = ColorSequence.new({
				ColorSequenceKeypoint.new(0, RED),
				ColorSequenceKeypoint.new(0.33, WHITE),
				ColorSequenceKeypoint.new(0.66, GOLD),
				ColorSequenceKeypoint.new(1, Color3.fromRGB(60, 200, 90)),
			})
			confetti.Size = NumberSequence.new(0.5, 0.2)
			confetti.Lifetime = NumberRange.new(1.2, 2.2)
			confetti.Speed = NumberRange.new(14, 24)
			confetti.SpreadAngle = Vector2.new(35, 35)
			confetti.EmissionDirection = Enum.NormalId.Top
			confetti.Acceleration = Vector3.new(0, -25, 0)
			confetti.Drag = 1.5
			confetti.Rotation = NumberRange.new(0, 360)
			confetti.RotSpeed = NumberRange.new(-300, 300)
			confetti.LightEmission = 0.6
			confetti.Enabled = false
			confetti.Parent = at
			confetti:Emit(120)
			task.delay(3, function()
				at:Destroy()
			end)
		end

		local card: BasePart?
		local cardConn: RBXScriptConnection?
		local function removeCard()
			if cardConn then
				cardConn:Disconnect()
				cardConn = nil
			end
			if card then
				card:Destroy()
				card = nil
			end
		end

		local function spawnCard(title: string, code: string)
			removeCard()
			local full = Vector3.new(3.4, 2.15, 0.06)
			local p = Instance.new("Part")
			p.Name = "GiftCard"
			p.Anchored = true
			p.CanCollide = false
			p.CanQuery = false
			p.CanTouch = false
			p.CastShadow = false
			p.Material = Enum.Material.SmoothPlastic
			p.Color = RED
			p.Size = full * 0.3
			p.CFrame = cardStart.WorldCFrame
			cardFace(p, Enum.NormalId.Front, title, code)
			cardFace(p, Enum.NormalId.Back, title, code)
			local sparkle = Instance.new("ParticleEmitter")
			sparkle.Texture = "rbxasset://textures/particles/sparkles_main.dds"
			sparkle.Color = ColorSequence.new(GOLD)
			sparkle.LightEmission = 1
			sparkle.Size = NumberSequence.new({
				NumberSequenceKeypoint.new(0, 0),
				NumberSequenceKeypoint.new(0.5, 0.3),
				NumberSequenceKeypoint.new(1, 0),
			})
			sparkle.Lifetime = NumberRange.new(0.8, 1.4)
			sparkle.Rate = 12
			sparkle.Speed = NumberRange.new(0.5, 1.5)
			sparkle.SpreadAngle = Vector2.new(180, 180)
			sparkle.Parent = p
			p.Parent = workspace
			card = p
			local start = cardStart.WorldCFrame
			local rot = start.Rotation
			local from = start.Position
			local to = from + Vector3.new(0, 4.6, 0) + start.LookVector * 2.2
			local t0 = os.clock()
			cardConn = RunService.RenderStepped:Connect(function()
				local t = os.clock() - t0
				local rise = math.clamp(t / 1.8, 0, 1)
				local e = 1 - (1 - rise) ^ 3
				local yaw = if rise < 1 then e * math.pi * 4 else math.sin((t - 1.8) * 1.3) * 0.3
				local bob = if rise < 1 then 0 else math.sin((t - 1.8) * 2) * 0.15
				p.Size = full * (0.3 + 0.7 * e)
				p.CFrame = CFrame.new(from:Lerp(to, e) + Vector3.new(0, bob, 0)) * rot * CFrame.Angles(0, yaw, 0)
			end)
		end

		local prompt: ProximityPrompt? = nil
		local function setPrompt(on: boolean)
			if prompt then
				prompt.Enabled = on
			end
		end

		local function showPrize(result: { [string]: any }, celebrate: boolean)
			local title = if type(result.title) == "string" then result.title else "Cadeaukaart"
			local code = if type(result.code) == "string" then result.code else "?"
			swingDoor(true)
			if celebrate then
				task.delay(0.4, burst)
			end
			task.delay(0.5, spawnCard, title, code)
			panelTitle.Text = "Gefeliciteerd! Jouw " .. string.lower(title) .. ":"
			codeBox.Text = code
			task.delay(2, function()
				panel.Visible = true
				GuiService.SelectedObject = closePanel
			end)
		end

		local function closeKeypad()
			pad.Visible = false
			GuiService.SelectedObject = nil
			if not panel.Visible then
				busy = false
				setPrompt(true)
			end
		end

		local function openKeypad()
			entered = ""
			message.Text = "Typ de geheime code"
			refresh()
			pad.Position = padCentre
			pad.Visible = true
			GuiService.SelectedObject = keys[1]
		end

		local function shake()
			display.BackgroundColor3 = Color3.fromRGB(200, 30, 30)
			TweenService:Create(display, TweenInfo.new(0.6), { BackgroundColor3 = DISPLAY }):Play()
			for i = 1, 8 do
				pad.Position = padCentre + UDim2.fromOffset(if i % 2 == 0 then 14 else -14, 0)
				task.wait(0.04)
			end
			pad.Position = padCentre
		end

		local submitting = false
		local function submit()
			if submitting or entered == "" then
				return
			end
			submitting = true
			local ok, result = pcall(remote.InvokeServer, remote, "guess", entered)
			submitting = false
			if not ok or type(result) ~= "table" then
				message.Text = "Oeps, probeer het nog eens."
				return
			end
			if result.ok then
				pad.Visible = false
				GuiService.SelectedObject = nil
				showPrize(result, true)
			else
				entered = ""
				refresh()
				message.Text = if type(result.message) == "string" then result.message else "Fout!"
				task.spawn(shake)
			end
		end

		local function press(k: string)
			if not pad.Visible then
				return
			end
			if k == "Wis" then
				entered = ""
			elseif k == "OK" then
				submit()
				return
			elseif #entered < MAX_DIGITS then
				entered ..= k
			end
			refresh()
		end

		for _, b in keys do
			b.Activated:Connect(function()
				press(if b == okButton then "OK" elseif b.Name == "Clear" then "Wis" else b.Text)
			end)
		end
		close.Activated:Connect(closeKeypad)
		closePanel.Activated:Connect(function()
			panel.Visible = false
			GuiService.SelectedObject = nil
			removeCard()
			swingDoor(false)
			busy = false
			setPrompt(true)
		end)

		UserInputService.InputBegan:Connect(function(input: InputObject)
			if not pad.Visible or UserInputService:GetFocusedTextBox() then
				return
			end
			local digit = DIGIT_KEYS[input.KeyCode]
			if digit then
				press(digit)
			elseif input.KeyCode == Enum.KeyCode.Backspace then
				entered = string.sub(entered, 1, -2)
				refresh()
			elseif input.KeyCode == Enum.KeyCode.Return or input.KeyCode == Enum.KeyCode.KeypadEnter then
				submit()
			elseif input.KeyCode == Enum.KeyCode.ButtonB then
				closeKeypad()
			end
		end)

		ProximityPromptService.PromptTriggered:Connect(function(p: ProximityPrompt)
			if busy or not p:IsDescendantOf(safe) then
				return
			end
			prompt = p
			busy = true
			setPrompt(false)
			local ok, result = pcall(remote.InvokeServer, remote, "status")
			if not ok or type(result) ~= "table" then
				busy = false
				setPrompt(true)
				return
			end
			if not result.allowed then
				showToast(if type(result.message) == "string" then result.message else "Deze kluis is op slot.")
				task.delay(2, function()
					busy = false
					setPrompt(true)
				end)
			elseif result.opened then
				showPrize(result, false)
			else
				openKeypad()
			end
		end)
	end)
end

return GiftSafe
