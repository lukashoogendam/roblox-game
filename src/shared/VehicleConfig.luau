--!strict
-- Tuning for the drivable cars and bicycles, shared by the server (Vehicles) and the driver's client (Driving).
-- Speeds in studs/s, accelerations in studs/s², turn rates in rad/s.

export type Tuning = {
	tag: string,
	seat: string,
	prompt: string,
	object: string,
	promptDistance: number,
	maxSpeed: number,
	reverseSpeed: number,
	accel: number,
	coast: number,
	brake: number,
	turnRate: number,
	turnFullSpeed: number,
	lean: number,
}

local VehicleConfig = {}

VehicleConfig.Car = {
	tag = "DrivableCar",
	seat = "DriverSeat",
	prompt = "Rijden",
	object = "Auto",
	promptDistance = 9,
	maxSpeed = 50,
	reverseSpeed = 16,
	accel = 22,
	coast = 14,
	brake = 60,
	turnRate = 1.7,
	turnFullSpeed = 12,
	lean = 0,
} :: Tuning

VehicleConfig.Bicycle = {
	tag = "Bicycle",
	seat = "Saddle",
	prompt = "Fietsen",
	object = "Fiets",
	promptDistance = 7,
	maxSpeed = 30,
	reverseSpeed = 8,
	accel = 20,
	coast = 12,
	brake = 45,
	turnRate = 2.3,
	turnFullSpeed = 6,
	lean = math.rad(14),
} :: Tuning

VehicleConfig.Kinds = { VehicleConfig.Car, VehicleConfig.Bicycle }

-- names of the constraint instances the server adds to each vehicle's PrimaryPart
VehicleConfig.ATTACHMENT = "DriveAttachment"
VehicleConfig.VELOCITY = "DriveVelocity"
VehicleConfig.ALIGN = "DriveAlign"

-- abandoned vehicles go back to their spot after this many seconds
VehicleConfig.RESET_AFTER = 60

function VehicleConfig.ForModel(model: Instance): Tuning?
	for _, k in VehicleConfig.Kinds do
		if model:HasTag(k.tag) then
			return k
		end
	end
	return nil
end

return VehicleConfig
