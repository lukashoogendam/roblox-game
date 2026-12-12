--!strict
-- Race HUD (shown while the player attribute RaceKind is set): position "1e van 4", lap counter, race timer,
-- best lap, speedometer in km/h, nitro bar, a minimap drawn from the checkpoints with a dot per car, the
-- traffic-light countdown (3-2-1-GO) with a livery picker before it, wrong-way / missed-checkpoint / off-road
-- warnings, lap and finish banners, and the practice result card. SVC red / white / navy, rounded, tweened.

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local TweenService = game:GetService("TweenService")
local UserInputService = game:GetService("UserInputService")
local Workspace = game:GetService("Workspace")

local ModeShared = require(ReplicatedStorage.Shared.ModeShared)
local RaceConfig = require(ReplicatedStorage.Shared.RaceConfig)
local RaceDrive = require(script.Parent.RaceDrive)
local UiSound = require(script.Parent.UiSound)

local RaceHud = {}

local COL = ModeShared.COLORS
local ORANGE = Color3.fromRGB(255, 140, 0)
local player = Players.LocalPlayer

local gui: ScreenGui
local posLabel: TextLabel
local posSub: TextLabel
local lapLabel: TextLabel
local timeLabel: TextLabel
local bestLabel: TextLabel
local speedLabel: TextLabel
local nitroFill: Frame
local nitroLabel: TextLabel
local chip: TextLabel
local warnLabel: TextLabel
local deadlineLabel: TextLabel
local banner: Frame
local bannerTitle: TextLabel
local bannerSub: TextLabel
local lights: Frame
local lamps: { Frame } = {}
local lightsText: TextLabel
local picker: Frame
local pickerName: TextLabel
local mapFrame: Frame
local mapLines: Frame
local mapDots: { [Model]: Frame } = {}
local stopButton: TextButton
local hint: TextLabel
local resultCard: Frame
local resultText: TextLabel

local request: RemoteEvent? = nil
local mapKey = ""
local mapBounds = { minX = 0, minZ = 0, scale = 1, ox = 0, oz = 0 }
local lastCount = -1
local missedUntil = 0
local bannerToken = 0
local finishShown = false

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

local function corner(parent: Instance, r: number?)
	new("UICorner", { CornerRadius = if r then UDim.new(0, r) else UDim.new(0.25, 0) }, parent)
end

local function stroke(parent: Instance, color: Color3?, thickness: number?)
	new("UIStroke", {
		Color = color or COL.white,
		Thickness = thickness or 2,
		ApplyStrokeMode = Enum.ApplyStrokeMode.Border,
	}, parent)
end

local function label(parent: Instance, props: { [string]: any }): TextLabel
	local base: { [string]: any } = {
		BackgroundTransparency = 1,
		TextScaled = true,
		Font = Enum.Font.GothamBlack,
		TextColor3 = COL.white,
	}
	for k, v in props do
		base[k] = v
	end
	return new("TextLabel", base, parent)
end

local function attr(name: string): any
	return player:GetAttribute(name)
end

local function now(): number
	return Workspace:GetServerTimeNow()
end

-- ── building ───────────────────────────────────────────────────────────────

local function build()
	gui = new("ScreenGui", {
		Name = "RaceHud",
		ResetOnSpawn = false,
		IgnoreGuiInset = false,
		DisplayOrder = 15,
		Enabled = false,
	}, player:WaitForChild("PlayerGui"))

	-- position / lap / time panel (top left)
	local panel = new("Frame", {
		Position = UDim2.fromOffset(16, 60),
		Size = UDim2.fromOffset(230, 160),
		BackgroundColor3 = COL.navy,
		BackgroundTransparency = 0.1,
	}, gui)
	corner(panel, 18)
	stroke(panel, COL.red, 3)
	posLabel = label(panel, { Position = UDim2.fromOffset(12, 6), Size = UDim2.fromOffset(110, 70), Text = "1e" })
	posSub = label(panel, {
		Position = UDim2.fromOffset(120, 22),
		Size = UDim2.fromOffset(100, 34),
		Text = "van 1",
		Font = Enum.Font.GothamBold,
		TextColor3 = COL.gold,
		TextXAlignment = Enum.TextXAlignment.Left,
	})
	lapLabel = label(panel, {
		Position = UDim2.fromOffset(14, 78),
		Size = UDim2.fromOffset(200, 28),
		Text = "Ronde 1/1",
		TextXAlignment = Enum.TextXAlignment.Left,
	})
	timeLabel = label(panel, {
		Position = UDim2.fromOffset(14, 106),
		Size = UDim2.fromOffset(200, 26),
		Text = "0:00.00",
		Font = Enum.Font.GothamBold,
		TextXAlignment = Enum.TextXAlignment.Left,
	})
	bestLabel = label(panel, {
		Position = UDim2.fromOffset(14, 132),
		Size = UDim2.fromOffset(200, 20),
		Text = "",
		Font = Enum.Font.GothamBold,
		TextColor3 = COL.gold,
		TextXAlignment = Enum.TextXAlignment.Left,
	})

	-- speedometer + nitro (bottom centre)
	local speedo = new("Frame", {
		AnchorPoint = Vector2.new(0.5, 1),
		Position = UDim2.new(0.5, 0, 1, -18),
		Size = UDim2.fromOffset(260, 96),
		BackgroundColor3 = COL.navy,
		BackgroundTransparency = 0.1,
	}, gui)
	corner(speedo, 20)
	stroke(speedo, COL.white, 2)
	speedLabel = label(speedo, { Position = UDim2.fromOffset(14, 4), Size = UDim2.fromOffset(150, 56), Text = "0" })
	label(speedo, {
		Position = UDim2.fromOffset(164, 22),
		Size = UDim2.fromOffset(80, 28),
		Text = "km/u",
		Font = Enum.Font.GothamBold,
		TextColor3 = COL.gold,
		TextXAlignment = Enum.TextXAlignment.Left,
	})
	local bar = new("Frame", {
		Position = UDim2.fromOffset(14, 64),
		Size = UDim2.new(1, -28, 0, 20),
		BackgroundColor3 = COL.navyLight,
	}, speedo)
	corner(bar, 10)
	nitroFill = new("Frame", { Size = UDim2.fromScale(0, 1), BackgroundColor3 = ORANGE }, bar)
	corner(nitroFill, 10)
	nitroLabel = label(bar, { Size = UDim2.fromScale(1, 1), Text = "NITRO", Font = Enum.Font.GothamBold })

	chip = label(gui, {
		AnchorPoint = Vector2.new(0.5, 1),
		Position = UDim2.new(0.5, 0, 1, -122),
		Size = UDim2.fromOffset(240, 32),
		BackgroundColor3 = ORANGE,
		BackgroundTransparency = 0,
		Text = "",
		Font = Enum.Font.GothamBold,
		Visible = false,
	})
	corner(chip, 16)

	-- warnings (wrong way / missed / off-road)
	warnLabel = label(gui, {
		AnchorPoint = Vector2.new(0.5, 0),
		Position = UDim2.new(0.5, 0, 0, 120),
		Size = UDim2.fromOffset(460, 56),
		BackgroundColor3 = COL.red,
		BackgroundTransparency = 0,
		Text = "",
		Visible = false,
	})
	corner(warnLabel, 16)
	stroke(warnLabel, COL.white, 3)
	new("UIPadding", { PaddingTop = UDim.new(0, 6), PaddingBottom = UDim.new(0, 6) }, warnLabel)

	deadlineLabel = label(gui, {
		AnchorPoint = Vector2.new(0.5, 0),
		Position = UDim2.new(0.5, 0, 0, 64),
		Size = UDim2.fromOffset(320, 40),
		BackgroundColor3 = COL.gold,
		BackgroundTransparency = 0,
		TextColor3 = COL.navy,
		Text = "",
		Visible = false,
	})
	corner(deadlineLabel, 14)

	-- big banner (laps, finish)
	banner = new("Frame", {
		AnchorPoint = Vector2.new(0.5, 0.5),
		Position = UDim2.fromScale(0.5, 0.34),
		Size = UDim2.fromOffset(520, 130),
		BackgroundColor3 = COL.red,
		Visible = false,
	}, gui)
	corner(banner, 24)
	stroke(banner, COL.white, 4)
	bannerTitle = label(banner, { Position = UDim2.fromOffset(16, 8), Size = UDim2.new(1, -32, 0, 72), Text = "" })
	bannerSub = label(banner, {
		Position = UDim2.fromOffset(16, 82),
		Size = UDim2.new(1, -32, 0, 36),
		Text = "",
		Font = Enum.Font.GothamBold,
	})

	-- traffic lights
	lights = new("Frame", {
		AnchorPoint = Vector2.new(0.5, 0.5),
		Position = UDim2.fromScale(0.5, 0.3),
		Size = UDim2.fromOffset(330, 170),
		BackgroundColor3 = Color3.fromRGB(15, 18, 30),
		Visible = false,
	}, gui)
	corner(lights, 26)
	stroke(lights, COL.white, 3)
	for i = 1, 3 do
		local lamp = new("Frame", {
			AnchorPoint = Vector2.new(0.5, 0),
			Position = UDim2.new(0.5, (i - 2) * 100, 0, 16),
			Size = UDim2.fromOffset(84, 84),
			BackgroundColor3 = Color3.fromRGB(60, 20, 24),
		}, lights)
		corner(lamp, 42)
		stroke(lamp, Color3.fromRGB(40, 40, 50), 3)
		table.insert(lamps, lamp)
	end
	lightsText = label(lights, { Position = UDim2.fromOffset(10, 108), Size = UDim2.new(1, -20, 0, 52), Text = "" })

	-- livery picker (before the lights)
	picker = new("Frame", {
		AnchorPoint = Vector2.new(0.5, 0),
		Position = UDim2.new(0.5, 0, 0.3, 100),
		Size = UDim2.fromOffset(330, 56),
		BackgroundColor3 = COL.navy,
		Visible = false,
	}, gui)
	corner(picker, 18)
	stroke(picker, COL.red, 3)
	pickerName = label(picker, {
		Position = UDim2.fromOffset(60, 8),
		Size = UDim2.new(1, -120, 1, -16),
		Text = "",
		Font = Enum.Font.GothamBold,
	})
	for _, side in { -1, 1 } do
		local b = new("TextButton", {
			Position = if side < 0 then UDim2.fromOffset(8, 8) else UDim2.new(1, -48, 0, 8),
			Size = UDim2.fromOffset(40, 40),
			BackgroundColor3 = COL.red,
			Text = if side < 0 then "◀" else "▶",
			TextColor3 = COL.white,
			TextScaled = true,
			Font = Enum.Font.GothamBlack,
		}, picker)
		corner(b, 20)
		b.Activated:Connect(function()
			local cur = attr("RaceLivery")
			local n = #RaceConfig.LIVERIES
			local idx = ((if type(cur) == "number" then cur else 1) - 1 + side) % n + 1
			if request then
				request:FireServer("livery", idx)
			end
			UiSound.chime(1.3, 0.3)
		end)
	end

	-- minimap (top right)
	mapFrame = new("Frame", {
		AnchorPoint = Vector2.new(1, 0),
		Position = UDim2.new(1, -16, 0, 60),
		Size = UDim2.fromOffset(210, 210),
		BackgroundColor3 = COL.navy,
		BackgroundTransparency = 0.15,
		ClipsDescendants = true,
	}, gui)
	corner(mapFrame, 20)
	stroke(mapFrame, COL.white, 2)
	mapLines = new("Frame", { Size = UDim2.fromScale(1, 1), BackgroundTransparency = 1 }, mapFrame)

	stopButton = new("TextButton", {
		Position = UDim2.fromOffset(16, 230),
		Size = UDim2.fromOffset(130, 40),
		BackgroundColor3 = COL.red,
		Text = "Stoppen",
		TextColor3 = COL.white,
		TextScaled = true,
		Font = Enum.Font.GothamBold,
		Visible = false,
	}, gui)
	corner(stopButton, 14)
	new("UIPadding", { PaddingTop = UDim.new(0, 6), PaddingBottom = UDim.new(0, 6) }, stopButton)
	stopButton.Activated:Connect(function()
		if request then
			request:FireServer("leave")
		end
	end)

	hint = label(gui, {
		AnchorPoint = Vector2.new(0.5, 1),
		Position = UDim2.new(0.5, 0, 1, -118),
		Size = UDim2.fromOffset(620, 22),
		Font = Enum.Font.GothamBold,
		TextStrokeTransparency = 0.4,
		Text = "",
	})

	resultCard = new("Frame", {
		AnchorPoint = Vector2.new(0.5, 0.5),
		Position = UDim2.fromScale(0.5, 0.45),
		Size = UDim2.fromOffset(420, 200),
		BackgroundColor3 = COL.navy,
		Visible = false,
	}, gui)
	corner(resultCard, 24)
	stroke(resultCard, COL.red, 4)
	label(resultCard, {
		Position = UDim2.fromOffset(16, 10),
		Size = UDim2.new(1, -32, 0, 50),
		Text = "🏁 Tijdrit klaar!",
	})
	resultText = label(resultCard, {
		Position = UDim2.fromOffset(16, 66),
		Size = UDim2.new(1, -32, 1, -80),
		Text = "",
		Font = Enum.Font.GothamBold,
		TextWrapped = true,
	})
end

-- ── banners ────────────────────────────────────────────────────────────────

local function showBanner(title: string, sub: string, color: Color3, seconds: number)
	bannerToken += 1
	local token = bannerToken
	banner.BackgroundColor3 = color
	bannerTitle.Text = title
	bannerSub.Text = sub
	banner.Visible = true
	banner.Size = UDim2.fromOffset(120, 40)
	TweenService:Create(
		banner,
		TweenInfo.new(0.35, Enum.EasingStyle.Back, Enum.EasingDirection.Out),
		{ Size = UDim2.fromOffset(520, 130) }
	):Play()
	task.delay(seconds, function()
		if token == bannerToken then
			local tw = TweenService:Create(banner, TweenInfo.new(0.25), { Size = UDim2.fromOffset(520, 0) })
			tw:Play()
			tw.Completed:Wait()
			if token == bannerToken then
				banner.Visible = false
			end
		end
	end)
end

-- ── minimap ────────────────────────────────────────────────────────────────

local function toMap(p: Vector3): Vector2
	local b = mapBounds
	return Vector2.new(b.ox + (p.X - b.minX) * b.scale, b.oz + (p.Z - b.minZ) * b.scale)
end

local function line(a: Vector2, b: Vector2, color: Color3, width: number)
	local d = b - a
	local f = new("Frame", {
		AnchorPoint = Vector2.new(0.5, 0.5),
		Position = UDim2.fromOffset((a.X + b.X) / 2, (a.Y + b.Y) / 2),
		Size = UDim2.fromOffset(d.Magnitude + width * 0.6, width),
		Rotation = math.deg(math.atan2(d.Y, d.X)),
		BackgroundColor3 = color,
		BorderSizePixel = 0,
	}, mapLines)
	corner(f, math.ceil(width / 2))
end

local function drawMap(info: RaceConfig.TrackInfo)
	local key = info.name .. "#" .. #info.points .. "#" .. tostring(info.points[1].pos)
	if key == mapKey then
		return
	end
	mapKey = key
	mapLines:ClearAllChildren()
	local minX, minZ, maxX, maxZ = math.huge, math.huge, -math.huge, -math.huge
	for _, p in info.points do
		minX, maxX = math.min(minX, p.pos.X), math.max(maxX, p.pos.X)
		minZ, maxZ = math.min(minZ, p.pos.Z), math.max(maxZ, p.pos.Z)
	end
	local size = 210 - 30
	local span = math.max(maxX - minX, maxZ - minZ, 1)
	local scale = size / span
	mapBounds = {
		minX = minX,
		minZ = minZ,
		scale = scale,
		ox = 15 + (size - (maxX - minX) * scale) / 2,
		oz = 15 + (size - (maxZ - minZ) * scale) / 2,
	}
	local pts = info.points
	local n = #pts
	local last = if info.isLoop then n else n - 1
	for i = 1, last do
		local a = toMap(pts[i].pos)
		local b = toMap(pts[i % n + 1].pos)
		line(a, b, COL.white, 6)
	end
	-- start/finish markers
	local function marker(pos: Vector3, text: string)
		local m = toMap(pos)
		label(mapLines, {
			AnchorPoint = Vector2.new(0.5, 0.5),
			Position = UDim2.fromOffset(m.X, m.Y),
			Size = UDim2.fromOffset(20, 20),
			Text = text,
			ZIndex = 3,
		})
	end
	if info.isLoop then
		marker(pts[1].pos, "🏁")
	else
		marker(pts[1].pos, "🚦")
		marker(pts[n].pos, "🏁")
	end
end

local function updateDots()
	local folder = Workspace:FindFirstChild(RaceConfig.CARS)
	local seen: { [Model]: boolean } = {}
	if folder then
		for _, car in folder:GetChildren() do
			if not car:IsA("Model") or not car.PrimaryPart then
				continue
			end
			seen[car] = true
			local dot = mapDots[car]
			local mine = car:GetAttribute("OwnerId") == player.UserId
			if not dot then
				local size = if mine then 16 else 12
				local d = new("Frame", {
					AnchorPoint = Vector2.new(0.5, 0.5),
					Size = UDim2.fromOffset(size, size),
					ZIndex = if mine then 5 else 4,
				}, mapFrame)
				corner(d, size)
				stroke(d, if mine then COL.white else COL.navy, if mine then 3 else 2)
				mapDots[car] = d
				dot = d
			end
			assert(dot, "minimap dot")
			local c = car:GetAttribute("Color")
			dot.BackgroundColor3 = if typeof(c) == "Color3" then c else COL.red
			local p = toMap(car.PrimaryPart.Position)
			dot.Position = UDim2.fromOffset(p.X, p.Y)
		end
	end
	for car, dot in mapDots do
		if not seen[car] then
			dot:Destroy()
			mapDots[car] = nil
		end
	end
end

-- ── per frame ─────────────────────────────────────────────────────────────

local function setLamps(n: number, green: boolean)
	for i, lamp in lamps do
		if green then
			lamp.BackgroundColor3 = COL.green
		elseif i <= n then
			lamp.BackgroundColor3 = Color3.fromRGB(235, 30, 40)
		else
			lamp.BackgroundColor3 = Color3.fromRGB(60, 20, 24)
		end
	end
end

local function updateHint()
	local pref = UserInputService.PreferredInput
	if pref == Enum.PreferredInput.Gamepad then
		hint.Text = "R2 gas • L2 rem • stick sturen • X drift • A nitro • Y terug op de weg"
	elseif pref == Enum.PreferredInput.Touch then
		hint.Text = ""
	else
		hint.Text = "W/S gas & rem • A/D sturen • Spatie drift • Shift nitro • R terug op de weg"
	end
end

local function step()
	local kind = attr("RaceKind")
	if kind == nil then
		if gui.Enabled then
			gui.Enabled = false
			lastCount = -1
			finishShown = false
			mapKey = ""
		end
		return
	end
	gui.Enabled = true
	local S = RaceDrive.state
	local t = now()
	local goAt = attr("RaceGoAt")
	local finish = attr("RaceFinish") or 0
	local laps = attr("RaceLaps") or 1
	local lap = math.min(attr("RaceLap") or 1, laps)

	posLabel.Text = RaceConfig.place(attr("RacePos") or 1)
	local count = attr("RaceCount") or 1
	posSub.Text = if count <= 1 then "tijdrit" else ("van " .. count)
	lapLabel.Text = string.format("Ronde %d/%d", lap, laps)
	local raceTime = if type(goAt) == "number" then math.max(0, t - goAt) else 0
	if finish > 0 then
		raceTime = finish
	end
	timeLabel.Text = "⏱️ " .. RaceConfig.time(raceTime)
	local best = attr("RaceBestLap") or 0
	bestLabel.Text = if best > 0 then ("Beste ronde " .. RaceConfig.time(best)) else ""
	stopButton.Visible = kind == "practice"

	speedLabel.Text = tostring(RaceConfig.kmh(S.speed))
	nitroFill.Size = UDim2.fromScale(math.clamp(S.nitro, 0, 1), 1)
	nitroLabel.Text = if S.boosting then "🔥 BOOST!" elseif S.nitro >= 0.99 then "NITRO VOL! (Shift)" else "NITRO"

	-- chip: slipstream / drift
	if S.slipstream then
		chip.Text = "💨 Slipstream! Nitro laadt op"
		chip.Visible = true
	elseif S.drifting then
		chip.Text = "🌀 Drift! Nitro laadt op"
		chip.Visible = true
	else
		chip.Visible = false
	end

	-- warnings
	local warnText = ""
	if S.wrongWay then
		warnText = "⚠️ Verkeerde kant op! Keer om!"
	elseif t < missedUntil then
		warnText = "🚩 Checkpoint gemist! Rij terug."
	elseif S.offroad and math.abs(S.speed) > 10 and finish == 0 then
		warnText = "🌲 Van de weg af! Terug naar het asfalt."
	end
	warnLabel.Visible = warnText ~= ""
	warnLabel.Text = warnText

	local deadline = attr("RaceDeadline") or 0
	if deadline > 0 and finish == 0 then
		deadlineLabel.Visible = true
		deadlineLabel.Text = string.format("Nog %d s om te finishen!", math.max(0, math.ceil(deadline - t)))
	else
		deadlineLabel.Visible = false
	end

	-- countdown
	if type(goAt) ~= "number" then
		lights.Visible = true
		picker.Visible = true
		setLamps(0, false)
		lightsText.Text = "Klaar maken..."
	else
		local left = goAt - t
		if left > 3 then
			lights.Visible = true
			picker.Visible = true
			setLamps(0, false)
			lightsText.Text = "Kies je auto!"
		elseif left > 0 then
			picker.Visible = false
			lights.Visible = true
			local n = 3 - math.floor(left) -- 1, 2, 3 lamps
			setLamps(n, false)
			lightsText.Text = tostring(math.ceil(left))
			if n ~= lastCount then
				lastCount = n
				UiSound.chime(0.9, 0.6)
			end
		elseif left > -1.2 then
			picker.Visible = false
			lights.Visible = true
			setLamps(3, true)
			lightsText.Text = "GO! 🏎️"
			if lastCount ~= 4 then
				lastCount = 4
				UiSound.chime(1.6, 0.8)
			end
		else
			lights.Visible = false
			picker.Visible = false
		end
	end
	local livery = RaceConfig.LIVERIES[attr("RaceLivery") or 1]
	pickerName.Text = if livery then livery.name else ""

	if finish > 0 and not finishShown then
		finishShown = true
		local place = attr("RacePlace") or 1
		local title = if count <= 1
			then "🏁 FINISH!"
			else string.format(
				"🏁 FINISH! %s plaats%s",
				RaceConfig.place(place),
				if place == 1 then " 🏆" else ""
			)
		showBanner(title, "Tijd: " .. RaceConfig.time(finish), if place == 1 then COL.gold else COL.red, 4)
		if place == 1 then
			bannerTitle.TextColor3 = COL.navy
			bannerSub.TextColor3 = COL.navy
		end
		UiSound.chime(1.2, 0.8)
		task.delay(0.2, UiSound.chime, 1.5, 0.8)
		task.delay(0.4, UiSound.chime, 1.9, 0.8)
	end
	if finish == 0 then
		bannerTitle.TextColor3 = COL.white
		bannerSub.TextColor3 = COL.white
	end

	local info = RaceConfig.readInfo(ReplicatedStorage:FindFirstChild(RaceConfig.INFO))
	mapFrame.Visible = info ~= nil and #info.points > 1
	if info and #info.points > 1 then
		drawMap(info)
		updateDots()
	end
end

local function onEvent(kind: string, data: any)
	if type(data) ~= "table" then
		return
	end
	if kind == "lap" then
		local isLast = data.lap == data.laps
		local title = if isLast then "🏁 Laatste ronde!" else string.format("Ronde %d/%d", data.lap, data.laps)
		local sub = "Vorige ronde " .. RaceConfig.time(data.time or 0) .. (if data.best then "  ⭐ snelste!" else "")
		showBanner(title, sub, if isLast then COL.navy else COL.red, 2.5)
		UiSound.chime(1.4, 0.6)
	elseif kind == "missed" then
		missedUntil = now() + 3
		UiSound.chime(0.6, 0.6)
	elseif kind == "results" then
		local lines = { "Jouw tijd: " .. RaceConfig.time(data.time or 0) }
		if data.best then
			table.insert(lines, "Snelste ronde: " .. RaceConfig.time(data.best))
		end
		if data.record then
			table.insert(lines, "🏆 Nieuw persoonlijk record!")
		elseif data.previous then
			table.insert(lines, "Je record: " .. RaceConfig.time(data.previous))
		end
		resultText.Text = table.concat(lines, "\n")
		resultCard.Visible = true
		resultCard.Size = UDim2.fromOffset(100, 50)
		TweenService:Create(
			resultCard,
			TweenInfo.new(0.35, Enum.EasingStyle.Back, Enum.EasingDirection.Out),
			{ Size = UDim2.fromOffset(420, 200) }
		):Play()
		task.delay(5, function()
			resultCard.Visible = false
		end)
	end
end

function RaceHud.Start()
	build()
	updateHint()
	UserInputService:GetPropertyChangedSignal("PreferredInput"):Connect(updateHint)
	task.spawn(function()
		local remotes = ReplicatedStorage:WaitForChild("ModeRemotes")
		request = remotes:WaitForChild(RaceConfig.REQUEST, 60) :: RemoteEvent?
		local ev = remotes:WaitForChild(RaceConfig.EVENT, 60)
		if ev and ev:IsA("RemoteEvent") then
			ev.OnClientEvent:Connect(onEvent)
		end
	end)
	RunService.RenderStepped:Connect(function()
		local ok, err = pcall(step)
		if not ok then
			warn("RaceHud:", err)
		end
	end)
end

return RaceHud
