--!strict
-- Race car controls through the Input Action System: one InputContext (high priority, sinks its keys so the
-- character and camera ignore them) that is only enabled while you sit in a race car.
--   keyboard: W/S or arrows (gas/brake, reverse), A/D or arrows (steer), Space (handbrake/drift),
--             Shift (nitro), R (reset)
--   gamepad:  R2 gas, L2 brake, left stick steer, X drift, A nitro, Y reset
--   touch:    big on-screen buttons (steer left/right, gas, brake, drift, nitro, reset)
-- If the Input Action System is not available, keys are polled with UserInputService instead.
-- Keys and touch buttons are digital (-1/0/1); RaceDrive turns the wheel towards them at a limited rate
-- (RaceConfig.Car.steerIn/steerOut), so they never snap to full lock.

local Players = game:GetService("Players")
local UserInputService = game:GetService("UserInputService")

local ModeShared = require(game:GetService("ReplicatedStorage").Shared.ModeShared)
local RaceConfig = require(game:GetService("ReplicatedStorage").Shared.RaceConfig)

local RaceInput = {}

export type State = { throttle: number, brake: number, steer: number, handbrake: boolean, nitro: boolean }

local COL = ModeShared.COLORS
local C = RaceConfig.Car
local player = Players.LocalPlayer

local context: InputContext? = nil
local actions: { [string]: InputAction } = {}
local touchGui: ScreenGui? = nil
local enabled = false
local resetCallbacks: { () -> () } = {}
local fallback = false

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

local function touchButton(name: string, text: string, pos: UDim2, size: UDim2, color: Color3): TextButton
	local b = new("TextButton", {
		Name = name,
		Position = pos,
		Size = size,
		AnchorPoint = Vector2.new(0.5, 0.5),
		BackgroundColor3 = color,
		BackgroundTransparency = 0.15,
		Text = text,
		TextColor3 = COL.white,
		TextScaled = true,
		Font = Enum.Font.GothamBlack,
		AutoButtonColor = true,
	}, touchGui)
	new("UICorner", { CornerRadius = UDim.new(0.3, 0) }, b)
	new("UIStroke", { Color = COL.white, Thickness = 2, ApplyStrokeMode = Enum.ApplyStrokeMode.Border }, b)
	new("UIPadding", { PaddingTop = UDim.new(0.15, 0), PaddingBottom = UDim.new(0.15, 0) }, b)
	return b
end

local function buildTouch()
	local gui = new("ScreenGui", {
		Name = "RaceTouch",
		ResetOnSpawn = false,
		IgnoreGuiInset = true,
		DisplayOrder = 20,
		Enabled = false,
	}, player:WaitForChild("PlayerGui"))
	touchGui = gui
	local big = UDim2.fromOffset(110, 110)
	local mid = UDim2.fromOffset(84, 84)
	touchButton("Left", "◀", UDim2.new(0, 80, 1, -95), big, COL.navy)
	touchButton("Right", "▶", UDim2.new(0, 205, 1, -95), big, COL.navy)
	touchButton("Gas", "GAS", UDim2.new(1, -80, 1, -110), UDim2.fromOffset(110, 140), COL.green)
	touchButton("Brake", "REM", UDim2.new(1, -205, 1, -85), big, COL.red)
	touchButton("Drift", "DRIFT", UDim2.new(1, -205, 1, -205), mid, COL.navyLight)
	touchButton("Nitro", "🔥", UDim2.new(1, -80, 1, -250), mid, Color3.fromRGB(255, 140, 0))
	touchButton("Reset", "↺", UDim2.new(0, 60, 0.42, 0), UDim2.fromOffset(64, 64), COL.grey)
end

-- one action with bindings; each binding is a table of properties
local function action(name: string, kind: Enum.InputActionType, bindings: { { [string]: any } })
	local a = new("InputAction", { Name = name, Type = kind }, context)
	for i, props in bindings do
		local b = new("InputBinding", { Name = name .. "Binding" .. i }, nil)
		for k, v in props do
			(b :: any)[k] = v
		end
		b.Parent = a
	end
	actions[name] = a
end

local function buildActions()
	local ctx = new("InputContext", { Name = "RaceContext", Priority = 2000, Sink = true, Enabled = false }, nil)
	context = ctx
	local K = Enum.KeyCode
	local T = Enum.InputActionType
	local g = touchGui :: ScreenGui
	action("Throttle", T.Direction1D, { { KeyCode = K.W }, { KeyCode = K.Up }, { KeyCode = K.ButtonR2 } })
	action("Brake", T.Direction1D, { { KeyCode = K.S }, { KeyCode = K.Down }, { KeyCode = K.ButtonL2 } })
	action("Steer", T.Direction1D, { { Up = K.D, Down = K.A }, { Up = K.Right, Down = K.Left } })
	action("SteerStick", T.Direction2D, { { KeyCode = K.Thumbstick1 } })
	action(
		"Handbrake",
		T.Bool,
		{ { KeyCode = K.Space }, { KeyCode = K.ButtonX }, { UIButton = g:FindFirstChild("Drift") } }
	)
	action("Nitro", T.Bool, {
		{ KeyCode = K.LeftShift },
		{ KeyCode = K.RightShift },
		{ KeyCode = K.ButtonA },
		{ UIButton = g:FindFirstChild("Nitro") },
	})
	action("Reset", T.Bool, { { KeyCode = K.R }, { KeyCode = K.ButtonY }, { UIButton = g:FindFirstChild("Reset") } })
	action("TouchGas", T.Bool, { { UIButton = g:FindFirstChild("Gas") } })
	action("TouchBrake", T.Bool, { { UIButton = g:FindFirstChild("Brake") } })
	action("TouchLeft", T.Bool, { { UIButton = g:FindFirstChild("Left") } })
	action("TouchRight", T.Bool, { { UIButton = g:FindFirstChild("Right") } })
	actions.Reset.Pressed:Connect(function()
		if enabled then
			for _, cb in resetCallbacks do
				task.spawn(cb)
			end
		end
	end)
	ctx.Parent = player:WaitForChild("PlayerScripts")
end

local function get(name: string): any
	local a = actions[name]
	if not a then
		return nil
	end
	return a:GetState()
end

local function num(v: any): number
	if type(v) == "number" then
		return v
	elseif type(v) == "boolean" then
		return if v then 1 else 0
	end
	return 0
end

local function bool(v: any): boolean
	return v == true or (type(v) == "number" and v > 0.5)
end

function RaceInput.read(): State
	if fallback then
		local down = function(k: Enum.KeyCode): number
			return if UserInputService:IsKeyDown(k) then 1 else 0
		end
		local K = Enum.KeyCode
		return {
			throttle = math.max(down(K.W), down(K.Up)),
			brake = math.max(down(K.S), down(K.Down)),
			steer = math.clamp(down(K.D) + down(K.Right) - down(K.A) - down(K.Left), -1, 1),
			handbrake = down(K.Space) > 0,
			nitro = down(K.LeftShift) + down(K.RightShift) > 0,
		}
	end
	-- gamepad stick: deadzone, then a gentle curve (half stick = about a third of the wheel) for fine corrections
	local stick = get("SteerStick")
	local stickX = if typeof(stick) == "Vector2" then stick.X else 0
	local dz = C.stickDeadzone
	local mag = math.clamp((math.abs(stickX) - dz) / (1 - dz), 0, 1)
	stickX = math.sign(stickX) * mag ^ C.stickCurve
	local steer = num(get("Steer")) + stickX + num(get("TouchRight")) - num(get("TouchLeft"))
	return {
		throttle = math.clamp(math.max(math.abs(num(get("Throttle"))), num(get("TouchGas"))), 0, 1),
		brake = math.clamp(math.max(math.abs(num(get("Brake"))), num(get("TouchBrake"))), 0, 1),
		steer = math.clamp(steer, -1, 1),
		handbrake = bool(get("Handbrake")),
		nitro = bool(get("Nitro")),
	}
end

local function updateTouch()
	if touchGui then
		touchGui.Enabled = enabled and UserInputService.PreferredInput == Enum.PreferredInput.Touch
	end
end

function RaceInput.setEnabled(on: boolean)
	if enabled == on then
		return
	end
	enabled = on
	if context then
		context.Enabled = on
	end
	updateTouch()
end

function RaceInput.onReset(cb: () -> ())
	table.insert(resetCallbacks, cb)
end

function RaceInput.Start()
	buildTouch()
	local ok, err = pcall(buildActions)
	if not ok then
		warn("RaceInput: Input Action System unavailable, using key polling (" .. tostring(err) .. ")")
		fallback = true
		UserInputService.InputBegan:Connect(function(input, processed)
			if enabled and not processed and input.KeyCode == Enum.KeyCode.R then
				for _, cb in resetCallbacks do
					task.spawn(cb)
				end
			end
		end)
	end
	UserInputService:GetPropertyChangedSignal("PreferredInput"):Connect(updateTouch)
end

return RaceInput
