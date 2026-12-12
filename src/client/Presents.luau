--!strict
-- Cadeautjesjacht on the client: looks and sounds only, the server decides everything.
--   * presents spin and bob; ones inside your magnet radius lean towards you (visual magnet)
--   * "pop": sparkle burst + a ghost present flying into you, a chime per tier, a floating "+N"
--   * the Kerstzak pill under the coin counter (count / capacity, bar), and when it is full a golden guide
--     beam to the delivery ring under the tree
--   * banners for the rare SVC-kerstpakket, the delivery celebration and a new Kerstster

local CollectionService = game:GetService("CollectionService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local TweenService = game:GetService("TweenService")
local Workspace = game:GetService("Workspace")

local ModeShared = require(ReplicatedStorage.Shared.ModeShared)
local PresentShared = require(ReplicatedStorage.Shared.PresentShared)
local UiSound = require(script.Parent.UiSound)

local C = ModeShared.COLORS
local POP = "rbxasset://sounds/action_jump_land.mp3" -- ships with the client; pitched up it is a nice "pop"
local ANIM_RANGE = 220 -- studs from the camera within which presents spin

local Presents = {}

local player = Players.LocalPlayer
local gui: ScreenGui
local effects: Folder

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

local function rootPart(): BasePart?
	local char = player.Character
	local hrp = char and char:FindFirstChild("HumanoidRootPart")
	return if hrp and hrp:IsA("BasePart") then hrp else nil
end

local function tierColor(id: string): Color3
	local t = PresentShared.tier(id)
	return if t then t.color else C.red
end

-- ── spinning presents + visual magnet ─────────────────────────────────────

type Anim = { base: CFrame, phase: number, pull: number }
local anims: { [Model]: Anim } = {}

local function track(m: Instance)
	if m:IsA("Model") and not anims[m] then
		anims[m] = { base = m:GetPivot(), phase = math.random() * math.pi * 2, pull = 0 }
	end
end

local function animate(dt: number)
	local cam = Workspace.CurrentCamera
	if not cam then
		return
	end
	local camPos = cam.CFrame.Position
	local hrp = rootPart()
	local magnet = PresentShared.pickupRadius((player:GetAttribute("Upg_magneet") :: number?) or 0) + 5
	local t = os.clock()
	for m, a in anims do
		if not m.Parent then
			anims[m] = nil
			continue
		end
		local pos = a.base.Position
		if (pos - camPos).Magnitude > ANIM_RANGE then
			continue
		end
		local offset = Vector3.zero
		if hrp then
			local to = hrp.Position - pos
			local flat = Vector3.new(to.X, 0, to.Z)
			local near = flat.Magnitude < magnet and math.abs(to.Y) < 9
			a.pull = math.clamp(a.pull + (if near then dt * 3 else -dt * 3), 0, 1)
			if a.pull > 0 and flat.Magnitude > 0.1 then
				offset = flat.Unit * math.min(flat.Magnitude * 0.35, 2.5) * a.pull
			end
		end
		local bob = math.sin(t * 2.2 + a.phase) * 0.35 + 0.35
		local spin = t * (0.9 + a.pull * 4) + a.phase
		m:PivotTo(CFrame.new(pos + offset + Vector3.new(0, bob, 0)) * CFrame.Angles(0, spin, 0) * a.base.Rotation)
	end
end

-- ── pop effects ───────────────────────────────────────────────────────────

local function burst(pos: Vector3, color: Color3, amount: number, size: number)
	local p = new("Part", {
		Name = "PopBurst",
		Anchored = true,
		CanCollide = false,
		CanQuery = false,
		CanTouch = false,
		Transparency = 1,
		Size = Vector3.new(1, 1, 1),
		CFrame = CFrame.new(pos),
	}, effects)
	local e = new("ParticleEmitter", {
		Texture = "rbxasset://textures/particles/sparkles_main.dds",
		Rate = 0,
		Lifetime = NumberRange.new(0.5, 0.9),
		Speed = NumberRange.new(8, 16),
		SpreadAngle = Vector2.new(180, 180),
		Drag = 4,
		Acceleration = Vector3.new(0, -12, 0),
		Size = NumberSequence.new(size, 0),
		Color = ColorSequence.new(color, C.white),
		LightEmission = 1,
	}, p)
	e:Emit(amount)
	task.delay(1.2, function()
		p:Destroy()
	end)
end

local function floatingText(pos: Vector3, text: string, color: Color3)
	local p = new("Part", {
		Anchored = true,
		CanCollide = false,
		CanQuery = false,
		CanTouch = false,
		Transparency = 1,
		Size = Vector3.new(0.2, 0.2, 0.2),
		CFrame = CFrame.new(pos + Vector3.new(0, 2, 0)),
	}, effects)
	local bb = new("BillboardGui", {
		Size = UDim2.fromOffset(120, 44),
		AlwaysOnTop = true,
		LightInfluence = 0,
	}, p)
	local label = new("TextLabel", {
		Size = UDim2.fromScale(1, 1),
		BackgroundTransparency = 1,
		Text = text,
		TextScaled = true,
		Font = Enum.Font.GothamBlack,
		TextColor3 = color,
	}, bb)
	local stroke = new("UIStroke", { Color = C.navy, Thickness = 2.5 }, label)
	local info = TweenInfo.new(1.1, Enum.EasingStyle.Quad, Enum.EasingDirection.Out)
	TweenService:Create(p, info, { CFrame = CFrame.new(pos + Vector3.new(0, 7, 0)) }):Play()
	task.delay(0.5, function()
		local fade = TweenInfo.new(0.6)
		TweenService:Create(label, fade, { TextTransparency = 1 }):Play()
		TweenService:Create(stroke, fade, { Transparency = 1 }):Play()
	end)
	task.delay(1.2, function()
		p:Destroy()
	end)
end

-- a little box that flies from where the present was into you
local function ghost(from: Vector3, color: Color3, size: number, arc: number)
	local hrp = rootPart()
	if not hrp then
		return
	end
	local p = new("Part", {
		Anchored = true,
		CanCollide = false,
		CanQuery = false,
		CanTouch = false,
		CastShadow = false,
		Material = Enum.Material.Neon,
		Color = color,
		Size = Vector3.new(size, size, size),
		CFrame = CFrame.new(from),
	}, effects)
	local t0 = os.clock()
	local duration = 0.4
	local conn: RBXScriptConnection
	conn = RunService.RenderStepped:Connect(function()
		local k = math.min(1, (os.clock() - t0) / duration)
		local target = if hrp.Parent then hrp.Position else from
		local e = k * k
		local pos = from:Lerp(target, e) + Vector3.new(0, math.sin(k * math.pi) * arc, 0)
		p.CFrame = CFrame.new(pos) * CFrame.Angles(k * 6, k * 9, 0)
		local s = size * (1 - 0.8 * k)
		p.Size = Vector3.new(s, s, s)
		if k >= 1 then
			conn:Disconnect()
			p:Destroy()
		end
	end)
end

local function onPop(data: { [string]: any })
	local pos = data.pos
	if typeof(pos) ~= "Vector3" then
		return
	end
	local tier = tostring(data.tier)
	local color = tierColor(tier)
	local cam = Workspace.CurrentCamera
	if cam and (cam.CFrame.Position - pos).Magnitude > 300 then
		return
	end
	local big = tier == "pakket"
	burst(pos, color, if big then 70 elseif tier == "goud" then 40 else 22, if big then 1.4 else 0.8)
	if data.userId ~= player.UserId then
		return
	end
	local rudolf = data.via == "rendier"
	ghost(pos, color, if big then 2.4 else 1.2, if rudolf then 6 else 2)
	floatingText(pos, "+" .. tostring(data.value or ""), if tier == "klein" then C.white else C.gold)
	UiSound.play(POP, 2.4, 0.5)
	if big then
		for i, pitch in { 1.0, 1.26, 1.5, 2.0, 2.52 } do
			task.delay((i - 1) * 0.1, UiSound.chime, pitch, 0.55)
		end
	elseif tier == "goud" then
		for i, pitch in { 1.5, 1.89, 2.25 } do
			task.delay((i - 1) * 0.07, UiSound.chime, pitch, 0.45)
		end
	else
		UiSound.chime(if rudolf then 1.7 else 2.0, 0.3)
	end
end

-- ── banners ───────────────────────────────────────────────────────────────

local bannerToken = 0
local banner: Frame
local bannerText: TextLabel

local function showBanner(text: string, color: Color3, seconds: number)
	bannerToken += 1
	local token = bannerToken
	bannerText.Text = text
	banner.BackgroundColor3 = color
	banner.Visible = true
	banner.Position = UDim2.new(0.5, 0, 0, -90)
	TweenService:Create(
		banner,
		TweenInfo.new(0.45, Enum.EasingStyle.Back, Enum.EasingDirection.Out),
		{ Position = UDim2.fromScale(0.5, 0.2) }
	):Play()
	task.delay(seconds, function()
		if token == bannerToken then
			local tw = TweenService:Create(
				banner,
				TweenInfo.new(0.35, Enum.EasingStyle.Quad, Enum.EasingDirection.In),
				{ Position = UDim2.new(0.5, 0, 0, -90) }
			)
			tw:Play()
			tw.Completed:Once(function()
				if token == bannerToken then
					banner.Visible = false
				end
			end)
		end
	end)
end

local function confetti()
	for _ = 1, 40 do
		local piece = new("Frame", {
			Size = UDim2.fromOffset(math.random(8, 14), math.random(10, 18)),
			Position = UDim2.new(math.random(), 0, 0, -20),
			BackgroundColor3 = ({ C.red, C.white, C.gold, C.green })[math.random(1, 4)],
			Rotation = math.random(0, 360),
			BorderSizePixel = 0,
			ZIndex = 3,
		}, gui)
		local dur = 1.6 + math.random() * 1.2
		TweenService:Create(piece, TweenInfo.new(dur, Enum.EasingStyle.Quad, Enum.EasingDirection.In), {
			Position = UDim2.new(math.random(), 0, 1, 20),
			Rotation = piece.Rotation + math.random(-360, 360),
		}):Play()
		task.delay(dur, function()
			piece:Destroy()
		end)
	end
end

-- ── Kerstzak pill + guide beam ────────────────────────────────────────────

local function buildSackHud(): () -> ()
	local pill = new("Frame", {
		Name = "Kerstzak",
		Size = UDim2.fromOffset(170, 44),
		Position = UDim2.fromOffset(12, 68),
		BackgroundColor3 = C.navy,
		BackgroundTransparency = 0.08,
	}, gui)
	new("UICorner", { CornerRadius = UDim.new(1, 0) }, pill)
	local stroke = new("UIStroke", { Color = C.red, Thickness = 2 }, pill)
	local scale = new("UIScale", {}, pill)
	new("TextLabel", {
		Size = UDim2.fromOffset(34, 34),
		Position = UDim2.fromOffset(6, 5),
		BackgroundTransparency = 1,
		Text = "🎒",
		TextScaled = true,
	}, pill)
	local count = new("TextLabel", {
		Size = UDim2.new(1, -52, 0, 22),
		Position = UDim2.fromOffset(44, 3),
		BackgroundTransparency = 1,
		Text = "0 / 10",
		TextScaled = true,
		Font = Enum.Font.GothamBlack,
		TextColor3 = C.white,
		TextXAlignment = Enum.TextXAlignment.Left,
	}, pill)
	local barBack = new("Frame", {
		Size = UDim2.new(1, -56, 0, 10),
		Position = UDim2.fromOffset(44, 28),
		BackgroundColor3 = C.navyLight,
		BorderSizePixel = 0,
	}, pill)
	new("UICorner", { CornerRadius = UDim.new(1, 0) }, barBack)
	local bar = new("Frame", {
		Size = UDim2.fromScale(0, 1),
		BackgroundColor3 = C.green,
		BorderSizePixel = 0,
	}, barBack)
	new("UICorner", { CornerRadius = UDim.new(1, 0) }, bar)
	local hint = new("TextLabel", {
		Size = UDim2.fromOffset(260, 22),
		Position = UDim2.fromOffset(12, 116),
		BackgroundTransparency = 1,
		Text = "Vol! Breng je zak naar de kerstboom 🎄",
		TextScaled = true,
		Font = Enum.Font.GothamBlack,
		TextColor3 = C.white,
		TextXAlignment = Enum.TextXAlignment.Left,
		Visible = false,
	}, gui)
	new("UIStroke", { Color = C.redDark, Thickness = 2 }, hint)

	-- guide beam from you to the delivery ring, only while the sack is full
	local beam: Beam? = nil
	local target: Attachment? = nil
	local source: Attachment? = nil
	local function setGuide(on: boolean)
		local hrp = rootPart()
		if on and hrp then
			if target and not target:IsDescendantOf(Workspace) then
				-- the delivery zone streamed out: drop the old attachment and its beam, find it again
				target = nil
				if beam then
					beam:Destroy()
					beam = nil
				end
			end
			if not target then
				local map = Workspace:FindFirstChild("ClubMap")
				local spot = map and map:FindFirstChild(PresentShared.DELIVERY_NAME)
				local zone = spot and spot:FindFirstChild("Zone")
				if zone and zone:IsA("BasePart") then
					target = new("Attachment", { Name = "KerstzakDoel", Position = Vector3.new(3, 0, 0) }, zone)
				end
			end
			if source and source.Parent ~= hrp then
				source:Destroy()
				source = nil
			end
			if not source then
				source = new("Attachment", { Name = "KerstzakBron", Position = Vector3.new(0, -2, 0) }, hrp)
			end
			if target and source and not beam then
				beam = new("Beam", {
					Attachment0 = source,
					Attachment1 = target,
					Color = ColorSequence.new(C.gold),
					LightEmission = 1,
					FaceCamera = true,
					Width0 = 1.2,
					Width1 = 1.2,
					Segments = 20,
					CurveSize0 = 12,
					CurveSize1 = -12,
					Texture = "rbxasset://textures/particles/sparkles_main.dds",
					TextureMode = Enum.TextureMode.Static,
					TextureLength = 3,
					TextureSpeed = 2,
					Transparency = NumberSequence.new(0.25),
				}, effects)
			end
			if beam then
				beam.Attachment0 = source
			end
		elseif beam then
			beam:Destroy()
			beam = nil
		end
	end

	local wasFull = false
	local function refresh()
		local n = (player:GetAttribute("KerstzakAantal") :: number?) or 0
		local max = (player:GetAttribute("KerstzakMax") :: number?) or PresentShared.BASE_SACK
		count.Text = string.format("%d / %d", n, max)
		local frac = math.clamp(n / math.max(1, max), 0, 1)
		local full = n >= max
		TweenService:Create(bar, TweenInfo.new(0.25), {
			Size = UDim2.fromScale(frac, 1),
			BackgroundColor3 = if full then C.red elseif frac > 0.7 then C.gold else C.green,
		}):Play()
		stroke.Color = if full then C.gold else C.red
		hint.Visible = full
		if full ~= wasFull then
			wasFull = full
			setGuide(full)
		end
		scale.Scale = 1.12
		TweenService:Create(scale, TweenInfo.new(0.3, Enum.EasingStyle.Back), { Scale = 1 }):Play()
	end
	for _, name in { "KerstzakAantal", "KerstzakMax" } do
		player:GetAttributeChangedSignal(name):Connect(refresh)
	end
	player.CharacterAdded:Connect(function()
		task.wait(0.5)
		if wasFull then
			setGuide(true)
		end
	end)
	refresh()
	-- pulse while full
	task.spawn(function()
		while true do
			task.wait(0.6)
			if wasFull then
				TweenService:Create(scale, TweenInfo.new(0.3, Enum.EasingStyle.Sine), { Scale = 1.08 }):Play()
				task.wait(0.3)
				TweenService:Create(scale, TweenInfo.new(0.3, Enum.EasingStyle.Sine), { Scale = 1 }):Play()
			end
		end
	end)
	return refresh
end

-- ── start ─────────────────────────────────────────────────────────────────

function Presents.Start()
	effects = new("Folder", { Name = "CadeautjesEffecten" }, Workspace)
	gui = new("ScreenGui", {
		Name = "Cadeautjesjacht",
		ResetOnSpawn = false,
		DisplayOrder = 6,
		ZIndexBehavior = Enum.ZIndexBehavior.Sibling,
	}, player:WaitForChild("PlayerGui"))

	banner = new("Frame", {
		AnchorPoint = Vector2.new(0.5, 0),
		Size = UDim2.fromOffset(520, 64),
		Position = UDim2.new(0.5, 0, 0, -90),
		BackgroundColor3 = C.red,
		Visible = false,
		ZIndex = 4,
	}, gui)
	new("UICorner", { CornerRadius = UDim.new(0, 18) }, banner)
	new("UIStroke", { Color = C.gold, Thickness = 3 }, banner)
	new("UISizeConstraint", { MaxSize = Vector2.new(520, 64) }, banner)
	banner.Size = UDim2.new(0.9, 0, 0, 64)
	bannerText = new("TextLabel", {
		Size = UDim2.new(1, -24, 1, -12),
		Position = UDim2.fromOffset(12, 6),
		BackgroundTransparency = 1,
		TextScaled = true,
		TextWrapped = true,
		Font = Enum.Font.GothamBlack,
		TextColor3 = C.white,
		ZIndex = 5,
	}, banner)

	buildSackHud()

	for _, m in CollectionService:GetTagged(PresentShared.PRESENT_TAG) do
		track(m)
	end
	CollectionService:GetInstanceAddedSignal(PresentShared.PRESENT_TAG):Connect(track)
	CollectionService:GetInstanceRemovedSignal(PresentShared.PRESENT_TAG):Connect(function(m)
		if m:IsA("Model") then
			anims[m] = nil
		end
	end)
	RunService.RenderStepped:Connect(animate)

	task.spawn(function()
		local remotes = ReplicatedStorage:WaitForChild(ModeShared.REMOTES_FOLDER)
		local ev = remotes:WaitForChild(PresentShared.EVENT) :: RemoteEvent
		ev.OnClientEvent:Connect(function(kind: any, data: any)
			if type(data) ~= "table" then
				return
			end
			if kind == "pop" then
				onPop(data)
			elseif kind == "pakket" then
				UiSound.dingDong()
				showBanner("🎁 Er is een SVC-kerstpakket verschenen! Volg de gouden lichtstraal!", C.red, 6)
			elseif kind == "pakketFound" then
				local who = if data.userId == player.UserId then "Jij hebt" else tostring(data.name) .. " heeft"
				showBanner("🎉 " .. who .. " het SVC-kerstpakket gevonden!", C.green, 5)
			elseif kind == "delivered" then
				confetti()
				for i, pitch in { 1.0, 1.26, 1.5, 2.0 } do
					task.delay((i - 1) * 0.11, UiSound.chime, pitch, 0.55)
				end
				showBanner(
					string.format(
						"🎄 Kerstzak bezorgd! %d cadeautjes = %d bonusmunten!",
						tonumber(data.count) or 0,
						tonumber(data.bonus) or 0
					),
					C.green,
					3.5
				)
			elseif kind == "rebirth" then
				confetti()
				UiSound.dingDong()
				showBanner(
					string.format("🌟 Kerstster %d! Al je cadeautjes zijn nu meer waard!", tonumber(data.stars) or 1),
					C.navy,
					5
				)
			elseif kind == "bought" then
				for i, pitch in { 1.5, 2.0 } do
					task.delay((i - 1) * 0.09, UiSound.chime, pitch, 0.5)
				end
			elseif kind == "full" then
				UiSound.chime(0.8, 0.4)
			end
		end)
	end)
end

return Presents
