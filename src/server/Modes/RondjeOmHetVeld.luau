--!strict
-- Demo mode "Rondje om het veld": run one lap around the main pitch through four corner checkpoints and back
-- to the start at the halfway line. The fastest runners earn the most SVC-munten. Mainly here to prove the
-- mode pipeline (sign-up -> start -> awards -> results) end to end.

local Players = game:GetService("Players")

local REWARDS = { 50, 30, 20 } -- 1st, 2nd, 3rd; everyone else who finishes gets FINISH_REWARD
local FINISH_REWARD = 10
local RADIUS = 16 -- studs: how close you must pass a checkpoint
local INSET = 12 -- studs inside the touch/goal lines
local AFTER_FIRST = 60 -- seconds the others get once the winner is in
local MEDALS = { "🥇", "🥈", "🥉" }

type Runner = { player: Player, next: number, finishedAt: number? }

local function mainPitch(): BasePart?
	local map = workspace:FindFirstChild("ClubMap")
	local pitches = map and map:FindFirstChild("Pitches")
	if not pitches then
		return nil
	end
	for _, m in pitches:GetChildren() do
		if m:GetAttribute("Main") then
			local s = m:FindFirstChild("Surface")
			if s and s:IsA("BasePart") then
				return s
			end
		end
	end
	return nil
end

local function rootOf(p: Player): BasePart?
	local char = p.Character
	local hrp = char and char:FindFirstChild("HumanoidRootPart")
	return if hrp and hrp:IsA("BasePart") then hrp else nil
end

local function fmt(t: number): string
	return string.format("%d:%04.1f", t // 60, t % 60)
end

local function marker(parent: Instance, cf: CFrame, label: string, color: Color3): Part
	local pad = Instance.new("Part")
	pad.Name = "Checkpoint"
	pad.Shape = Enum.PartType.Cylinder
	pad.Size = Vector3.new(0.4, RADIUS * 2, RADIUS * 2)
	pad.CFrame = CFrame.new(cf.Position) * CFrame.Angles(0, 0, math.rad(90))
	pad.Anchored = true
	pad.CanCollide = false
	pad.CanQuery = false
	pad.CanTouch = false
	pad.Material = Enum.Material.Neon
	pad.Color = color
	pad.Transparency = 0.55
	pad.Parent = parent
	local beam = Instance.new("Part")
	beam.Name = "Pillar"
	beam.Size = Vector3.new(1.2, 30, 1.2)
	beam.CFrame = CFrame.new(cf.Position + Vector3.new(0, 15, 0))
	beam.Anchored = true
	beam.CanCollide = false
	beam.CanQuery = false
	beam.CanTouch = false
	beam.Material = Enum.Material.Neon
	beam.Color = color
	beam.Transparency = 0.35
	beam.Parent = pad
	local bb = Instance.new("BillboardGui")
	bb.Size = UDim2.fromOffset(120, 120)
	bb.StudsOffsetWorldSpace = Vector3.new(0, 34, 0)
	bb.AlwaysOnTop = true
	bb.MaxDistance = 600
	bb.Parent = beam
	local t = Instance.new("TextLabel")
	t.Size = UDim2.fromScale(1, 1)
	t.BackgroundColor3 = Color3.fromRGB(20, 28, 56)
	t.TextColor3 = Color3.new(1, 1, 1)
	t.Font = Enum.Font.GothamBlack
	t.TextScaled = true
	t.Text = label
	t.Parent = bb
	local corner = Instance.new("UICorner")
	corner.CornerRadius = UDim.new(1, 0)
	corner.Parent = t
	local stroke = Instance.new("UIStroke")
	stroke.Thickness = 4
	stroke.Color = color
	stroke.Parent = t
	return pad
end

local Mode = {}
Mode.id = "rondje"
Mode.name = "Rondje om het veld"
Mode.description = "Ren zo snel je kan een rondje om veld 1!"
Mode.icon = "🏃"
Mode.minPlayers = 1
Mode.maxPlayers = 16
Mode.maxDuration = 240
Mode.order = 90

function Mode.start(ctx: any)
	local surface = mainPitch()
	if not surface then
		ctx.endMode("Veld 1 is niet gevonden, sorry!")
		return
	end
	local frame = surface.CFrame
	local hx = surface.Size.X / 2 - 6 - INSET -- the surface reaches 2 m (6 studs) past the lines
	local hz = surface.Size.Z / 2 - 6 - INSET
	local top = surface.Position.Y + surface.Size.Y / 2
	-- the start is on the clubhouse side of the halfway line
	local near = 1
	local club = workspace:FindFirstChild("ClubMap")
	local buildings = club and club:FindFirstChild("Buildings")
	local house = buildings and buildings:FindFirstChild("Clubhouse")
	if house and house:IsA("Model") then
		near = if frame:PointToObjectSpace(house:GetPivot().Position).Z < 0 then -1 else 1
	end
	local function spot(x: number, z: number): CFrame
		local p = frame * CFrame.new(x, 0, z)
		return CFrame.new(p.Position.X, top, p.Position.Z)
	end
	local nz, fz = near * hz, -near * hz
	local route = { spot(hx, nz), spot(hx, fz), spot(-hx, fz), spot(-hx, nz), spot(0, nz) }
	local folder = ctx.janitor:add(Instance.new("Folder"))
	folder.Name = "RondjeOmHetVeld"
	folder.Parent = workspace
	local colors = {
		Color3.fromRGB(255, 200, 60),
		Color3.fromRGB(255, 200, 60),
		Color3.fromRGB(255, 200, 60),
		Color3.fromRGB(255, 200, 60),
	}
	for i = 1, 4 do
		marker(folder, route[i], tostring(i), colors[i])
	end
	marker(folder, route[5], "🏁", Color3.fromRGB(200, 16, 46))

	-- line everyone up on the start, facing the first checkpoint, and hold them for the countdown
	local runners: { [Player]: Runner } = {}
	local startPos = route[5].Position
	local dir = (route[1].Position - startPos).Unit
	local side = -frame.ZVector * near -- from the start line towards the middle of the pitch
	for i, p in ctx.participants do
		runners[p] = { player = p, next = 1 }
		local hrp = rootOf(p)
		if hrp then
			local offset = side * (((i - 1) % 4) * 5) - dir * (((i - 1) // 4) * 5 + 8)
			local pos = startPos + offset + Vector3.new(0, 4, 0)
			p:RequestStreamAroundAsync(pos)
			hrp.Parent:PivotTo(CFrame.lookAt(pos, pos + dir))
			hrp.Anchored = true
		end
	end
	ctx.janitor:add(function()
		for _, p in Players:GetPlayers() do
			local hrp = rootOf(p)
			if hrp and runners[p] then
				hrp.Anchored = false
			end
		end
	end)
	ctx.announce("Op je plaatsen... klaar... (rennen bij het fluitsignaal!)")
	for n = 3, 1, -1 do
		for _, p in ctx.participants do
			ctx.tell(p, tostring(n) .. "...")
		end
		ctx.setStatus("Start over " .. n .. "...")
		task.wait(1)
		if not ctx.active() then
			return
		end
	end
	for _, p in ctx.participants do
		local hrp = rootOf(p)
		if hrp then
			hrp.Anchored = false
		end
		ctx.tell(p, "RENNEN! Volg de gele palen: 1, 2, 3, 4 en dan de finish!")
	end
	local t0 = os.clock()
	local finished: { Runner } = {}
	local firstAt: number? = nil

	local function results(): string
		local lines = {}
		for i, r in finished do
			local medal = MEDALS[i] or (tostring(i) .. ".")
			local coins = REWARDS[i] or FINISH_REWARD
			table.insert(
				lines,
				string.format(
					"%s %s  %s  (+%d)",
					medal,
					r.player.DisplayName,
					fmt((r.finishedAt :: number) - t0),
					coins
				)
			)
		end
		for _, p in ctx.participants do
			local r = runners[p]
			if r and not r.finishedAt then
				table.insert(lines, string.format("%s  niet gefinisht (checkpoint %d/4)", p.DisplayName, r.next - 1))
			end
		end
		if #lines == 0 then
			return "Niemand is gefinisht. Volgende keer beter!"
		end
		return table.concat(lines, "\n")
	end

	while ctx.active() do
		task.wait(0.1)
		local now = os.clock()
		local stillRunning = 0
		for _, p in ctx.participants do
			local r = runners[p]
			if not r or r.finishedAt then
				continue
			end
			stillRunning += 1
			local hrp = rootOf(p)
			if not hrp then
				continue
			end
			local target = route[r.next].Position
			local d = (hrp.Position - target) * Vector3.new(1, 0, 1)
			if d.Magnitude <= RADIUS then
				r.next += 1
				if r.next > #route then
					r.finishedAt = now
					table.insert(finished, r)
					local place = #finished
					ctx.award(p, REWARDS[place] or FINISH_REWARD)
					ctx.tell(p, string.format("FINISH! Plek %d in %s", place, fmt(now - t0)))
					if place == 1 then
						firstAt = now
						ctx.announce(p.DisplayName .. " wint het rondje om het veld in " .. fmt(now - t0) .. "!")
					end
					stillRunning -= 1
				elseif r.next == #route then
					ctx.tell(p, "Laatste stuk! Sprint naar de finish!")
				else
					ctx.tell(p, string.format("Checkpoint %d van 4!", r.next - 1))
				end
			end
		end
		local leader = finished[1]
		if leader then
			ctx.setStatus(
				string.format("Winnaar: %s  %s", leader.player.DisplayName, fmt((leader.finishedAt :: number) - t0))
			)
		else
			ctx.setStatus("Rennen maar! Tijd: " .. fmt(now - t0))
		end
		if stillRunning == 0 or (firstAt and now - firstAt > AFTER_FIRST) then
			ctx.endMode(results())
			return
		end
	end
end

function Mode.stop(_ctx: any)
	-- checkpoints and anchored runners are cleaned up by the janitor
end

function Mode.onPlayerLeft(_ctx: any, p: Player)
	-- the loop only looks at ctx.participants, but someone who opts out during the countdown is still held on
	-- the start line (the release only goes through ctx.participants)
	if p.Parent then
		local hrp = rootOf(p)
		if hrp then
			hrp.Anchored = false
		end
	end
end

return Mode
