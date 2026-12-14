--!strict
-- Client HUD of the Dribbelparcours (server: src/server/Dribbel): a live timer with your personal best, split
-- times per checkpoint, "+2 s" flashes for a missed cone or gate, the 3-2-1 start, "Bal kwijt" resets, the finish
-- (with "NIEUW RECORD!") and a Stop button for free practice. The ball controls are src/client/Ball.

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local TweenService = game:GetService("TweenService")

local Course = require(ReplicatedStorage.Shared.DribbelCourse)
local ModeShared = require(ReplicatedStorage.Shared.ModeShared)
local BallClient = require(script.Parent.Ball)
local UiSound = require(script.Parent.UiSound)

local C = ModeShared.COLORS

local Dribbel = {}

local player = Players.LocalPlayer
local request: RemoteEvent
local gui: ScreenGui
local panel: Frame
local timeLabel: TextLabel
local pbLabel: TextLabel
local penaltyLabel: TextLabel
local splitList: Frame
local stopButton: TextButton
local splash: TextLabel
local subSplash: TextLabel

local running = false
local t0: number? = nil
local penalty = 0
local finalTime: number? = nil
local pb: number? = nil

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

local function round(parent: Instance, px: number)
	new("UICorner", { CornerRadius = UDim.new(0, px) }, parent)
end

local function label(parent: Instance, props: { [string]: any }): TextLabel
	local base: { [string]: any } = {
		BackgroundTransparency = 1,
		TextScaled = true,
		Font = Enum.Font.GothamBlack,
		TextColor3 = C.white,
	}
	for k, v in props do
		base[k] = v
	end
	return new("TextLabel", base, parent)
end

local function pop(obj: GuiObject, from: number)
	local sc = obj:FindFirstChildOfClass("UIScale") or new("UIScale", {}, obj)
	sc.Scale = from
	TweenService:Create(sc, TweenInfo.new(0.35, Enum.EasingStyle.Back, Enum.EasingDirection.Out), { Scale = 1 }):Play()
end

local splashToken = 0
local function showSplash(text: string, sub: string?, color: Color3, seconds: number)
	splashToken += 1
	local token = splashToken
	splash.Text = text
	splash.TextTransparency = 0
	local stroke = splash:FindFirstChildOfClass("UIStroke")
	if stroke then
		stroke.Color = color
		stroke.Transparency = 0
	end
	subSplash.Text = sub or ""
	subSplash.TextTransparency = 0
	splash.Visible = true
	subSplash.Visible = sub ~= nil
	pop(splash, 0.3)
	task.delay(seconds, function()
		if token == splashToken then
			splash.Visible = false
			subSplash.Visible = false
		end
	end)
end

local function setPb(v: any)
	pb = if type(v) == "number" then v else nil
	pbLabel.Text = if pb then "Record: " .. Course.fmt(pb) else "Nog geen record"
end

local function clearSplits()
	for _, c in splitList:GetChildren() do
		if c:IsA("TextLabel") then
			c:Destroy()
		end
	end
end

local function addSplit(i: number, name: string, t: number)
	local l = label(splitList, {
		Size = UDim2.new(1, 0, 0, 22),
		LayoutOrder = i,
		Text = string.format("%s  %s", name, Course.fmt(t)),
		Font = Enum.Font.GothamBold,
		TextXAlignment = Enum.TextXAlignment.Right,
	})
	new("UIStroke", { Color = C.navy, Thickness = 2 }, l)
	pop(l, 1.4)
end

local function buildUi()
	gui = new("ScreenGui", {
		Name = "Dribbel",
		ResetOnSpawn = false,
		IgnoreGuiInset = true,
		DisplayOrder = 4,
		Enabled = false,
		ZIndexBehavior = Enum.ZIndexBehavior.Sibling,
	}, player:WaitForChild("PlayerGui"))
	panel = new("Frame", {
		Size = UDim2.fromOffset(300, 92),
		AnchorPoint = Vector2.new(0.5, 0),
		Position = UDim2.new(0.5, 0, 0, 132),
		BackgroundColor3 = C.navy,
		BackgroundTransparency = 0.08,
	}, gui)
	round(panel, 18)
	new("UIStroke", { Color = C.red, Thickness = 3 }, panel)
	timeLabel = label(panel, {
		Size = UDim2.new(1, -20, 0, 50),
		Position = UDim2.fromOffset(10, 4),
		Text = "0:00.00",
		TextColor3 = C.gold,
	})
	pbLabel = label(panel, {
		Size = UDim2.new(0.6, -10, 0, 26),
		Position = UDim2.new(0, 12, 1, -32),
		Text = "",
		Font = Enum.Font.GothamBold,
		TextXAlignment = Enum.TextXAlignment.Left,
	})
	penaltyLabel = label(panel, {
		Size = UDim2.new(0.4, -12, 0, 26),
		Position = UDim2.new(0.6, 0, 1, -32),
		Text = "",
		Font = Enum.Font.GothamBold,
		TextColor3 = Color3.fromRGB(255, 120, 120),
		TextXAlignment = Enum.TextXAlignment.Right,
	})
	stopButton = new("TextButton", {
		Size = UDim2.fromOffset(84, 30),
		AnchorPoint = Vector2.new(0, 0),
		Position = UDim2.new(1, 8, 0, 4),
		BackgroundColor3 = C.grey,
		Text = "Stop",
		TextScaled = true,
		Font = Enum.Font.GothamBlack,
		TextColor3 = C.white,
	}, panel)
	round(stopButton, 15)
	stopButton.Activated:Connect(function()
		request:FireServer("stop")
	end)
	splitList = new("Frame", {
		Size = UDim2.fromOffset(220, 160),
		AnchorPoint = Vector2.new(1, 0),
		Position = UDim2.new(1, -16, 0, 140),
		BackgroundTransparency = 1,
	}, gui)
	new("UIListLayout", { Padding = UDim.new(0, 2), SortOrder = Enum.SortOrder.LayoutOrder }, splitList)
	splash = label(gui, {
		Size = UDim2.fromScale(0.8, 0.16),
		AnchorPoint = Vector2.new(0.5, 0.5),
		Position = UDim2.fromScale(0.5, 0.4),
		Text = "",
		Visible = false,
		ZIndex = 5,
	})
	new("UISizeConstraint", { MaxSize = Vector2.new(800, 140) }, splash)
	new("UIStroke", { Color = C.red, Thickness = 5 }, splash)
	subSplash = label(gui, {
		Size = UDim2.fromScale(0.7, 0.06),
		AnchorPoint = Vector2.new(0.5, 0),
		Position = UDim2.fromScale(0.5, 0.49),
		Text = "",
		TextColor3 = C.gold,
		Font = Enum.Font.GothamBold,
		Visible = false,
		ZIndex = 5,
	})
	new("UISizeConstraint", { MaxSize = Vector2.new(700, 46) }, subSplash)
	new("UIStroke", { Color = C.navy, Thickness = 3 }, subSplash)
end

local function onEvent(kind: string, data: any)
	if kind == "start" then
		running = true
		t0 = nil
		penalty = 0
		finalTime = nil
		gui.Enabled = true
		clearSplits()
		setPb(data.pb)
		penaltyLabel.Text = ""
		timeLabel.Text = "0:00.00"
		stopButton.Visible = data.race ~= true
		showSplash(
			"Baan " .. tostring(data.lane),
			"Slalom, poortjes, zigzag, plank, horden... en scoren!",
			C.red,
			if data.race then 3 else 2.5
		)
	elseif kind == "count" then
		showSplash(tostring(data.n), nil, C.red, 0.85)
		UiSound.chime(1.2, 0.5)
	elseif kind == "go" then
		t0 = tonumber(data.t0)
		showSplash("GO!", nil, C.green, 1)
		UiSound.chime(2, 0.6)
	elseif kind == "split" then
		addSplit(tonumber(data.i) or 0, tostring(data.name), tonumber(data.t) or 0)
		UiSound.chime(1.5, 0.4)
	elseif kind == "miss" then
		penalty = tonumber(data.penalty) or penalty
		if data.nag then
			showSplash(tostring(data.text), nil, C.navyLight, 2)
		else
			penaltyLabel.Text = string.format("+%d s straf", penalty)
			pop(penaltyLabel, 1.8)
			showSplash(tostring(data.text), "+" .. Course.PENALTY .. " seconden", C.red, 1.2)
			UiSound.chime(0.6, 0.5)
		end
	elseif kind == "reset" then
		-- penalties for the section you redo are forgiven
		local np = tonumber(data.penalty)
		if np then
			penalty = np
			penaltyLabel.Text = if penalty > 0 then string.format("+%d s straf", penalty) else ""
		end
		showSplash(tostring(data.text), "Terug naar: " .. tostring(data.checkpoint), C.navyLight, 1.6)
		UiSound.chime(0.7, 0.5)
	elseif kind == "finish" then
		finalTime = tonumber(data.time)
		timeLabel.Text = Course.fmt(finalTime or 0)
		pop(timeLabel, 1.6)
		setPb(data.pb)
		local sub = if (tonumber(data.penalty) or 0) > 0 then string.format("(met %d s straf)", data.penalty) else nil
		if data.newPb then
			showSplash("NIEUW RECORD! " .. Course.fmt(finalTime or 0), sub or "Super gedaan!", C.gold, 3.5)
			BallClient.shake(0.8, 0.6)
			for i, pitch in { 1.0, 1.26, 1.5, 2.0 } do
				task.delay((i - 1) * 0.11, UiSound.chime, pitch, 0.55)
			end
		else
			showSplash("FINISH! " .. Course.fmt(finalTime or 0), sub, C.green, 3)
			UiSound.chime(1.6, 0.6)
		end
		running = false
		task.delay(4, function()
			if not running then
				gui.Enabled = false
			end
		end)
	elseif kind == "stop" then
		running = false
		if type(data.text) == "string" and data.text ~= "" then
			showSplash(data.text, nil, C.navyLight, 2)
			task.delay(2.2, function()
				if not running then
					gui.Enabled = false
				end
			end)
		else
			gui.Enabled = false
		end
	end
end

function Dribbel.Start()
	local remotes = ReplicatedStorage:WaitForChild(ModeShared.REMOTES_FOLDER)
	request = remotes:WaitForChild("DribbelRequest") :: RemoteEvent
	local event = remotes:WaitForChild("DribbelEvent") :: RemoteEvent
	buildUi()
	event.OnClientEvent:Connect(function(kind: string, data: any)
		if type(data) ~= "table" then
			return
		end
		local ok, err = pcall(onEvent, kind, data)
		if not ok then
			warn("Dribbel: event " .. tostring(kind) .. " failed:", err)
		end
	end)
	RunService.Heartbeat:Connect(function()
		if running and t0 and not finalTime then
			timeLabel.Text = Course.fmt(workspace:GetServerTimeNow() - t0 + penalty)
		end
	end)
	player:GetAttributeChangedSignal("DribbelPB"):Connect(function()
		if gui.Enabled then
			setPb(player:GetAttribute("DribbelPB"))
		end
	end)
end

return Dribbel
