--!strict
-- Tiny cleanup helper: collect instances, connections, threads and functions, then clean them all at once.
--   local j = Janitor.new()
--   j:add(part)                         -- Destroy()
--   j:add(signal:Connect(fn))           -- Disconnect()
--   j:add(task.spawn(loop))             -- task.cancel()
--   j:add(function() ... end)           -- called
--   j:cleanup()                         -- in reverse order; safe to call more than once

local Janitor = {}
Janitor.__index = Janitor

export type Janitor = typeof(setmetatable({} :: { items: { any } }, Janitor))

function Janitor.new(): Janitor
	return setmetatable({ items = {} }, Janitor)
end

function Janitor.add<T>(self: Janitor, item: T): T
	table.insert(self.items, item)
	return item
end

local function clean(item: any)
	local kind = typeof(item)
	if kind == "Instance" then
		item:Destroy()
	elseif kind == "RBXScriptConnection" then
		item:Disconnect()
	elseif kind == "thread" then
		if item ~= coroutine.running() and coroutine.status(item) ~= "dead" then
			task.cancel(item)
		end
	elseif kind == "function" then
		item()
	elseif kind == "table" then
		if type(item.Destroy) == "function" then
			item:Destroy()
		elseif type(item.cleanup) == "function" then
			item:cleanup()
		end
	end
end

function Janitor.cleanup(self: Janitor)
	local items = self.items
	self.items = {}
	for i = #items, 1, -1 do
		local ok, err = pcall(clean, items[i])
		if not ok then
			warn("Janitor: cleanup failed:", err)
		end
	end
end

return Janitor
