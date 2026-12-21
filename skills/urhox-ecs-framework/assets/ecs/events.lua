--- Zero-GC Frame Event Buffer (SoA Layout, Lua 5.4)
--- Replaces closure/table pub-sub broadcasts for high-frequency gameplay events
--- (hits, damage popups, SFX triggers, explosions, XP pickups).
---
--- Usage:
---   local events = ECS.Events.new({ maxEvents = 1024 })
---   events:push(EVENT_HIT, x, y, damage, targetId)
---   for i = 1, events.count do
---       local t, x, y, dmg = events.type[i], events.a[i], events.b[i], events.c[i]
---       ...
---   end
---   events:clear()

local Events = {}
Events.__index = Events

--- Create a new reusable SoA frame event buffer.
--- @param opts table|nil { maxEvents?: number }
function Events.new(opts)
    local self = setmetatable({}, Events)
    self:_init(opts)
    return self
end

function Events:_init(opts)
    opts = opts or {}
    self.maxEvents = opts.maxEvents or 2048
    self.count = 0
    self.dropped = 0
    self.type = {}
    self.a = {}
    self.b = {}
    self.c = {}
    self.d = {}
end

--- Append an event with up to 4 scalar payload fields (zero table allocation).
--- Returns true if stored, or false if the buffer is full for this frame.
function Events:push(eventType, a, b, c, d)
    local count = self.count
    if count >= self.maxEvents then
        self.dropped = self.dropped + 1
        return false
    end
    local idx = count + 1
    self.count = idx
    self.type[idx] = eventType
    self.a[idx] = a
    self.b[idx] = b
    self.c[idx] = c
    self.d[idx] = d
    return true
end

--- Reset the buffer in O(1) with zero GC.
--- Call once at the end of the consumer phase (e.g. render_sync or cleanup).
function Events:clear()
    self.count = 0
    self.dropped = 0
end

--- Clear references stored in payload slots (call on scene teardown if payloads ever held objects).
function Events:reset()
    local count = self.count
    local t, a, b, c, d = self.type, self.a, self.b, self.c, self.d
    for i = 1, #t do
        t[i] = nil
        a[i] = nil
        b[i] = nil
        c[i] = nil
        d[i] = nil
    end
    if count > 0 then
        self.count = 0
    end
    self.dropped = 0
end

--- Return number of buffered events currently waiting for consumption.
function Events:size()
    return self.count
end

return Events
