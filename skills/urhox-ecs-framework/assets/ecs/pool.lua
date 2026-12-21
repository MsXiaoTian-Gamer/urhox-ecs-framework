--- Zero-GC Object / Table Pool for UrhoX Lua 5.4
--- Reuses Lua tables or UrhoX helper objects to prevent per-frame GC spikes.

local Pool = {}
Pool.__index = Pool

--- Create a new pool.
--- @param createFn function Factory returning a new object when pool is empty.
--- @param resetFn function|nil Optional reset(obj) invoked on release.
--- @param initialSize number|nil Optional prewarm count.
function Pool.new(createFn, resetFn, initialSize)
    local self = setmetatable({}, Pool)
    self:_init(createFn, resetFn, initialSize)
    return self
end

function Pool:_init(createFn, resetFn, initialSize)
    self.createFn = createFn
    self.resetFn = resetFn
    self.items = {}
    self.count = 0
    self.created = 0

    if initialSize and initialSize > 0 then
        self:prewarm(initialSize)
    end
end

--- Pre-allocate objects into the pool during scene initialization.
function Pool:prewarm(n)
    local items = self.items
    local createFn = self.createFn
    local count = self.count
    for _ = 1, n do
        count = count + 1
        items[count] = createFn()
        self.created = self.created + 1
    end
    self.count = count
end

--- Acquire a pooled object (or create one if empty).
function Pool:acquire()
    local count = self.count
    if count > 0 then
        local obj = self.items[count]
        self.items[count] = nil
        self.count = count - 1
        return obj
    end
    self.created = self.created + 1
    return self.createFn()
end

--- Release an object back into the pool.
function Pool:release(obj)
    if obj == nil then
        return
    end
    if self.resetFn then
        self.resetFn(obj)
    end
    local count = self.count + 1
    self.items[count] = obj
    self.count = count
end

--- Return number of idle items currently available in the pool.
function Pool:available()
    return self.count
end

return Pool
