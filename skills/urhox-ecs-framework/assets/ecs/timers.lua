--- Zero-GC Entity Timers, Cooldowns & DOT Scheduler (SoA Layout, Lua 5.4)
--- Replaces per-entity closures and table timers with flat parallel arrays.
--- Fires expired timers into an ECS.Events buffer (zero allocation per tick).
---
--- Usage:
---   local timers = ECS.Timers.new({ maxTimers = 2048 })
---   timers:bindWorld(world)
---   timers:add(enemyId, TIMER_DOT, 0.5, 0.5, 3)   -- fires 3 times every 0.5s
---   timers:add(playerId, TIMER_DASH_CD, 1.2)      -- one-shot after 1.2s
---   timers:step(dt, events)                       -- pushes (tag, entityId, overshoot, 0)

local Timers = {}
Timers.__index = Timers

--- Create a new zero-GC timer scheduler.
--- @param opts table|nil { maxTimers?: number, world?: table }
function Timers.new(opts)
    local self = setmetatable({}, Timers)
    self:_init(opts)
    return self
end

--- Initialize instance fields in a colon method so EmmyLua/LuaLS infers all fields cleanly.
function Timers:_init(opts)
    opts = opts or {}
    self.maxTimers = opts.maxTimers or 4096
    self.world = opts.world or nil
    self.count = 0
    self.dropped = 0
    self.entityId = {}   -- denseIdx -> packed entityId (0 for global timers without entity)
    self.tag = {}        -- denseIdx -> integer/string event tag pushed into ECS.Events
    self.remaining = {}  -- denseIdx -> seconds until next trigger
    self.interval = {}   -- denseIdx -> repeat interval (> 0 for repeating timers)
    self.repeats = {}    -- denseIdx -> remaining triggers (1 = one-shot, 0 = infinite)
end

--- Bind a World so dead/stale entity timers are rejected on add() and auto-pruned on step().
function Timers:bindWorld(world)
    self.world = world
end

--- Schedule a timer (zero table allocation).
--- @param entityId number|nil Packed entity ID (or 0/nil for global timer).
--- @param tag any Event tag pushed into `outEvents` when fired.
--- @param delay number Seconds until first trigger (clamped >= 0).
--- @param interval number|nil Repeat interval in seconds (defaults to delay if repeats ~= 1).
--- @param repeats number|nil Trigger count: 1 = one-shot (default), N = N times, 0 = infinite.
function Timers:add(entityId, tag, delay, interval, repeats)
    local eid = entityId or 0
    local w = self.world
    if eid ~= 0 and w and not w:isAlive(eid) then
        return false
    end
    local count = self.count
    if count >= self.maxTimers then
        self.dropped = self.dropped + 1
        return false
    end

    local d = (delay and delay > 0.0) and delay or 0.0
    local r = (repeats ~= nil) and repeats or 1
    local iv = interval
    if iv == nil then
        iv = (r ~= 1) and d or 0.0
    end
    -- Guard against infinite zero-interval loop.
    if r ~= 1 and iv <= 0.0 then
        iv = d > 0.0 and d or 0.0166667
    end

    local idx = count + 1
    self.count = idx
    self.entityId[idx] = eid
    self.tag[idx] = tag
    self.remaining[idx] = d
    self.interval[idx] = iv
    self.repeats[idx] = r
    return true
end

--- Schedule or refresh a timer matching `(entityId, tag)` in place (zero table allocation).
--- Ideal for refreshing buffs, invulnerability frames, or DOT durations without stacking duplicates.
function Timers:upsert(entityId, tag, delay, interval, repeats)
    local eid = entityId or 0
    local w = self.world
    if eid ~= 0 and w and not w:isAlive(eid) then
        return false
    end

    local d = (delay and delay > 0.0) and delay or 0.0
    local r = (repeats ~= nil) and repeats or 1
    local iv = interval
    if iv == nil then
        iv = (r ~= 1) and d or 0.0
    end
    if r ~= 1 and iv <= 0.0 then
        iv = d > 0.0 and d or 0.0166667
    end

    local eids = self.entityId
    local tags = self.tag
    for i = 1, self.count do
        if eids[i] == eid and tags[i] == tag then
            self.remaining[i] = d
            self.interval[i] = iv
            self.repeats[i] = r
            return true
        end
    end

    return self:add(eid, tag, d, iv, r)
end

--- Return the shortest remaining time (seconds) for an active `(entityId, tag)` timer, or nil if absent/dead.
--- Useful for driving HUD skill cooldown overlays and buff progress bars.
function Timers:getRemaining(entityId, tag)
    local eid = entityId or 0
    local w = self.world
    if eid ~= 0 and w and not w:isAlive(eid) then
        return nil
    end
    local eids = self.entityId
    local tags = self.tag
    local rems = self.remaining
    local best = nil
    for i = 1, self.count do
        if eids[i] == eid and tags[i] == tag then
            local rem = rems[i]
            if best == nil or rem < best then
                best = rem
            end
        end
    end
    return best
end

--- Return true if an active `(entityId, tag)` timer exists (generation-checked when bound to World).
function Timers:has(entityId, tag)
    return self:getRemaining(entityId, tag) ~= nil
end

--- Cancel all timers matching `tag` across all entities (including global timers).
--- Returns the number of timers removed.
function Timers:cancelByTag(tag)
    local removed = 0
    local tags = self.tag
    local i = self.count
    while i >= 1 do
        if tags[i] == tag then
            self:_removeAt(i)
            removed = removed + 1
        end
        i = i - 1
    end
    return removed
end

function Timers:_removeAt(idx)
    local last = self.count
    if idx ~= last then
        self.entityId[idx] = self.entityId[last]
        self.tag[idx] = self.tag[last]
        self.remaining[idx] = self.remaining[last]
        self.interval[idx] = self.interval[last]
        self.repeats[idx] = self.repeats[last]
    end
    self.entityId[last] = nil
    self.tag[last] = nil
    self.remaining[last] = nil
    self.interval[last] = nil
    self.repeats[last] = nil
    self.count = last - 1
end

--- Cancel all timers belonging to an exact packed entity ID (generation-safe).
--- Returns the number of timers removed.
function Timers:cancelEntity(entityId)
    if not entityId then
        return 0
    end
    local removed = 0
    local eids = self.entityId
    local i = self.count
    while i >= 1 do
        if eids[i] == entityId then
            self:_removeAt(i)
            removed = removed + 1
        end
        i = i - 1
    end
    return removed
end

--- Cancel all timers matching both exact entity ID and tag.
--- Returns the number of timers removed.
function Timers:cancelTag(entityId, tag)
    if not entityId then
        return 0
    end
    local removed = 0
    local eids = self.entityId
    local tags = self.tag
    local i = self.count
    while i >= 1 do
        if eids[i] == entityId and tags[i] == tag then
            self:_removeAt(i)
            removed = removed + 1
        end
        i = i - 1
    end
    return removed
end

--- Advance all active timers by `dt` seconds.
--- Fired timers push `(tag, entityId, overshoot, remainingRepeats)` into `outEvents` (optional ECS.Events).
--- Dead/stale entity timers are automatically removed when a World is bound.
--- Returns the number of timer triggers fired this step.
function Timers:step(dt, outEvents, world)
    if dt <= 0.0 then
        return 0
    end
    local w = world or self.world
    local eids = self.entityId
    local tags = self.tag
    local rems = self.remaining
    local ivs = self.interval
    local reps = self.repeats

    local fired = 0
    local i = self.count
    while i >= 1 do
        local eid = eids[i]
        if eid ~= 0 and w and not w:isAlive(eid) then
            self:_removeAt(i)
        else
            local nextRem = rems[i] - dt
            if nextRem <= 0.0 then
                local r = reps[i]
                local overshoot = -nextRem
                if r == 1 then
                    local t = tags[i]
                    self:_removeAt(i)
                    if outEvents then
                        outEvents:push(t, eid, overshoot, 0)
                    end
                    fired = fired + 1
                else
                    local iv = ivs[i]
                    rems[i] = nextRem + iv
                    if rems[i] < 0.0 then
                        rems[i] = iv
                    end
                    local nextRep = r
                    if r > 1 then
                        nextRep = r - 1
                        reps[i] = nextRep
                    end
                    if outEvents then
                        outEvents:push(tags[i], eid, overshoot, nextRep)
                    end
                    fired = fired + 1
                end
            else
                rems[i] = nextRem
            end
        end
        i = i - 1
    end

    return fired
end

--- Remove all timers in place without reallocating parallel arrays.
function Timers:clear()
    local eids, tags, rems, ivs, reps = self.entityId, self.tag, self.remaining, self.interval, self.repeats
    for i = 1, self.count do
        eids[i] = nil
        tags[i] = nil
        rems[i] = nil
        ivs[i] = nil
        reps[i] = nil
    end
    self.count = 0
    self.dropped = 0
end

--- Return current active timer count.
function Timers:size()
    return self.count
end

return Timers
