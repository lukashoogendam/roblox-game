--!strict
-- Names shared by the SVC Obby builder (ServerStorage.Build.Obby), the server (Server.Obby, Modes.ObbyRace) and
-- the client (Client.Obby). The course is built at edit time into Workspace.SVCObby (its own folder, outside
-- ClubMap, so the map's performance pass leaves its touch/query flags alone).
--
-- Workspace.SVCObby attributes: Stages (number of obstacle stages; the finish is checkpoint Stages + 1)
-- Checkpoint pads (tag CHECKPOINT): Index, Radius (studs), Title (the obstacle that starts here), Spawn (CFrame)
-- Player attributes (set by the server):
--   ObbyActive  boolean  on the course (free play or race)
--   ObbyStage   number   checkpoint you respawn at (1 .. Stages + 1)
--   ObbyBest    number   highest checkpoint ever reached in free play (saved)
--   ObbyTitle   string   name of the obstacle after your checkpoint
--   ObbyRace    boolean  racing in "SVC Obby Race"

local ObbyShared = {}

ObbyShared.FOLDER = "SVCObby"

-- CollectionService tags
ObbyShared.TAG_CHECKPOINT = "ObbyCheckpoint" -- the turf pad of a checkpoint
ObbyShared.TAG_FLAG = "ObbyFlag" -- "Stage N" flag cloth (attribute Index), turns green once reached
ObbyShared.TAG_KILL = "ObbyKill" -- red cards: touching one sends you back to your checkpoint
ObbyShared.TAG_SLIDER = "ObbySlider" -- slides sideways on every client: Base (CFrame), Amp, Period, Phase
ObbyShared.TAG_BLINK = "ObbyBlink" -- fades in and out on every client: Period, Phase, On (fraction visible)
ObbyShared.TAG_MOVER = "ObbyMover" -- PrismaticConstraint servo driven back and forth by the server: Travel, Dwell
ObbyShared.TAG_BALL_LANE = "ObbyBallLane" -- spawns rolling footballs: Interval, Speed, Diameter, Length, Spread
ObbyShared.TAG_PHYSICS = "ObbyPhysics" -- moving assemblies whose network owner the server keeps

-- remotes in ReplicatedStorage.ModeRemotes
ObbyShared.EVENT = "ObbyEvent" -- server -> client: ("checkpoint" | "finish" | "respawn" | "enter" | "leave", data)
ObbyShared.REQUEST = "ObbyRequest" -- client -> server: ("leave" | "restart" | "hit")

-- turf + club colours
ObbyShared.TURF = Color3.fromRGB(62, 140, 58)
ObbyShared.TURF_LIGHT = Color3.fromRGB(74, 154, 66)
ObbyShared.FLAG_TODO = Color3.fromRGB(200, 16, 46)
ObbyShared.FLAG_DONE = Color3.fromRGB(46, 160, 80)

-- how far below your checkpoint you may drop before the fall plane puts you back
ObbyShared.FALL_DEPTH = 35

return ObbyShared
