--!strict
-- Small 2D UI sounds through the Audio API (AudioPlayer -> Wire -> AudioDeviceOutput), with a plain Sound as a
-- fallback. Uses the chime that ships with the Roblox client, so no uploaded asset is needed.

local SoundService = game:GetService("SoundService")

local UiSound = {}

local CHIME = "rbxasset://sounds/electronicpingshort.wav"

local output: Instance? = nil

local function getOutput(): Instance?
	if output then
		return output
	end
	local ok, res = pcall(function()
		local o = Instance.new("AudioDeviceOutput")
		o.Name = "UiSoundOutput"
		o.Parent = SoundService
		return o
	end)
	output = if ok then res else nil
	return output
end

-- play a client-shipped or uploaded sound once at a pitch (1 = normal) and volume
function UiSound.play(asset: string, pitch: number, volume: number?)
	local out = getOutput()
	local ok = out ~= nil
		and pcall(function()
			local player = Instance.new("AudioPlayer")
			player.Asset = asset
			player.PlaybackSpeed = pitch
			player.Volume = volume or 0.6
			player.Parent = SoundService
			local wire = Instance.new("Wire")
			wire.SourceInstance = player
			wire.TargetInstance = out
			wire.Parent = player
			player.Ended:Once(function()
				player:Destroy()
			end)
			player:Play()
			task.delay(4, function()
				if player.Parent then
					player:Destroy()
				end
			end)
		end)
	if not ok then
		local s = Instance.new("Sound")
		s.SoundId = asset
		s.PlaybackSpeed = pitch
		s.Volume = volume or 0.6
		s.Parent = SoundService
		s.Ended:Once(function()
			s:Destroy()
		end)
		s:Play()
	end
end

-- play the chime once at a pitch (1 = normal) and volume
function UiSound.chime(pitch: number, volume: number?)
	UiSound.play(CHIME, pitch, volume)
end

-- stadium "ding-dong" before a PA announcement
function UiSound.dingDong()
	UiSound.chime(1.0, 0.8)
	task.delay(0.45, UiSound.chime, 0.75, 0.8)
end

-- bright little "kling" for coins
function UiSound.coin()
	UiSound.chime(1.6, 0.45)
end

return UiSound
