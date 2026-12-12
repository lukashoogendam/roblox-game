--!strict
-- Pitch-side furniture: floodlight masts, advertising boards, dugouts and ball-stop nets.
-- All functions take a pitch frame (local X = long axis, local Z = across) and its size in metres.

local Geo = require(script.Parent.Geo)

local S = Geo.S
local C = Geo.COLORS
local part, folder = Geo.part, Geo.folder

local Props = {}

local function at(frame: CFrame, x: number, y: number, z: number): CFrame
	return frame * CFrame.new(x * S, y * S, z * S)
end

-- Eight masts per pitch (two pairs per long side), ~18 m high, lamp heads aimed at the pitch.
function Props.Floodlights(parent: Instance, frame: CFrame, L: number, W: number, margin: number)
	local f = folder(parent, "Floodlights")
	local height = 18
	for _, side in { -1, 1 } do
		for _, k in { -0.47, -0.28, 0.28, 0.47 } do
			local x, z = k * L, side * (W / 2 + margin + 1.2)
			local mast = part(
				f,
				"Mast",
				Vector3.new(0.45 * S, height * S, 0.45 * S),
				at(frame, x, height / 2, z),
				C.metal,
				Enum.Material.Metal
			)
			mast.Shape = Enum.PartType.Cylinder
			mast.CFrame = mast.CFrame * CFrame.Angles(0, 0, math.rad(90))
			mast.Size = Vector3.new(height * S, 0.45 * S, 0.45 * S)
			-- lamp frame facing the pitch centre line
			local head = at(frame, x, height + 0.4, z) * CFrame.Angles(0, if side > 0 then 0 else math.pi, 0)
			part(f, "LampFrame", Vector3.new(2.2 * S, 0.15 * S, 0.15 * S), head, C.metal, Enum.Material.Metal)
			for _, dx in { -0.75, -0.25, 0.25, 0.75 } do
				local lamp = part(
					f,
					"Lamp",
					Vector3.new(0.45 * S, 0.3 * S, 0.45 * S),
					head * CFrame.new(dx * S, -0.2 * S, -0.3 * S) * CFrame.Angles(math.rad(-35), 0, 0),
					Color3.fromRGB(235, 240, 255),
					Enum.Material.Neon
				)
				lamp.CanCollide = false
			end
		end
	end
end

-- Advertising boards along both long sides (at the railing), each panel 6 m long.
-- skipSide/skipHalf leave a gap (|x| < skipHalf) on that long side, e.g. for the stand passage.
function Props.Boards(
	parent: Instance,
	frame: CFrame,
	L: number,
	W: number,
	margin: number,
	texts: { string },
	skipSide: number?,
	skipHalf: number?
)
	local f = folder(parent, "Boards")
	local palette = {
		{ Color3.fromRGB(255, 255, 255), Color3.fromRGB(180, 30, 35) },
		{ Color3.fromRGB(20, 60, 140), Color3.fromRGB(255, 255, 255) },
		{ C.clubOrange, Color3.fromRGB(255, 255, 255) },
		{ Color3.fromRGB(30, 30, 30), Color3.fromRGB(255, 210, 60) },
		{ Color3.fromRGB(180, 30, 35), Color3.fromRGB(255, 255, 255) },
	}
	local panel = 6
	local count = math.floor((L + 2 * margin - 4) / panel)
	local start = -count * panel / 2
	local idx = 0
	for _, side in { -1, 1 } do
		for i = 0, count - 1 do
			local x = start + (i + 0.5) * panel
			if side == skipSide and skipHalf and math.abs(x) < skipHalf then
				continue
			end
			idx += 1
			local colors = palette[(idx - 1) % #palette + 1]
			local z = side * (W / 2 + margin - 0.4)
			local board = part(
				f,
				"Board",
				Vector3.new((panel - 0.2) * S, 0.9 * S, 0.15 * S),
				at(frame, x, 0.45 + 0.35, z),
				colors[1],
				Enum.Material.SmoothPlastic
			)
			-- the pitch-facing face: towards -side in local Z
			local face = if side > 0 then Enum.NormalId.Front else Enum.NormalId.Back
			Geo.label(board, face, texts[(idx - 1) % #texts + 1], colors[2], Enum.Font.GothamBlack, 20)
		end
	end
end

-- Modern dugouts: clear curved shell with red / orange / white seats (as in the club photo).
function Props.Dugouts(parent: Instance, frame: CFrame, W: number, side: number)
	local f = folder(parent, "Dugouts")
	local seatColors = { C.clubRed, C.clubOrange, Color3.fromRGB(245, 245, 245) }
	for _, cx in { -9, 9 } do
		local z = side * (W / 2 + 1.1)
		local base = at(frame, cx, 0, z) * (if side > 0 then CFrame.new() else CFrame.Angles(0, math.pi, 0))
		-- base = local frame where +Z points away from the pitch
		part(
			f,
			"Floor",
			Vector3.new(6 * S, 0.15 * S, 1.6 * S),
			base * CFrame.new(0, 0.07 * S, 0),
			C.concrete,
			Enum.Material.Concrete
		)
		local back = part(
			f,
			"Shell",
			Vector3.new(6 * S, 2.0 * S, 0.1 * S),
			base * CFrame.new(0, 1.0 * S, 0.75 * S),
			Color3.fromRGB(190, 200, 210),
			Enum.Material.Glass
		)
		back.Transparency = 0.45
		local roof = part(
			f,
			"ShellRoof",
			Vector3.new(6 * S, 0.1 * S, 1.7 * S),
			base * CFrame.new(0, 2.05 * S, 0.05 * S) * CFrame.Angles(math.rad(8), 0, 0),
			Color3.fromRGB(190, 200, 210),
			Enum.Material.Glass
		)
		roof.Transparency = 0.45
		for _, sx in { -3, 3 } do
			local sideP = part(
				f,
				"ShellSide",
				Vector3.new(0.1 * S, 2.0 * S, 1.6 * S),
				base * CFrame.new(sx * S, 1.0 * S, 0),
				Color3.fromRGB(190, 200, 210),
				Enum.Material.Glass
			)
			sideP.Transparency = 0.45
		end
		for i = 0, 7 do
			local seat = part(
				f,
				"Seat",
				Vector3.new(0.55 * S, 0.9 * S, 0.5 * S),
				base * CFrame.new((-2.45 + i * 0.7) * S, 0.6 * S, 0.4 * S),
				seatColors[i % #seatColors + 1],
				Enum.Material.Plastic
			)
			seat.CanCollide = true
		end
	end
end

-- Ball-stop nets behind both goals.
function Props.BallNets(parent: Instance, frame: CFrame, L: number, margin: number)
	local f = folder(parent, "BallNets")
	local h, w = 6, 24
	for _, side in { -1, 1 } do
		local x = side * (L / 2 + margin + 0.5)
		for _, z in { -w / 2, 0, w / 2 } do
			part(
				f,
				"NetPole",
				Vector3.new(0.2 * S, h * S, 0.2 * S),
				at(frame, x, h / 2, z),
				C.fence,
				Enum.Material.Metal
			)
		end
		local net = part(
			f,
			"Net",
			Vector3.new(0.1, h * S, w * S),
			at(frame, x, h / 2, 0),
			Color3.fromRGB(30, 50, 40),
			Enum.Material.Fabric
		)
		net.Transparency = 0.8
	end
end

return Props
