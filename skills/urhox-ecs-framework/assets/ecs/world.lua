--- UrhoX High-Performance ECS Core World (Lua 5.4)
--- Features:
---   * 64-bit packed generational Entity IDs (24-bit index + 24-bit generation)
---   * Structure-of-Arrays (SoA) component stores for zero-hash-lookup numeric hot loops
---   * SparseSet component stores with O(1) add/remove/get/has
---   * Deferred destruction queue + flush() to prevent mid-iteration corruption
---   * Deterministic phased system scheduler + fixed timestep accumulator

local World = {}
World.__index = World

local INDEX_MASK = 0xFFFFFF
local GEN_MASK = 0xFFFFFF
local MAX_SOA_FIELDS = 8

local RESERVED_SOA_FIELDS = {
    name = true,
    fields = true,
    fieldCount = true,
    dense = true,
    sparse = true,
    count = true,
}

local table_sort = table.sort

local function compareSystemOrder(a, b)
    return a.order < b.order
end

local DEFAULT_PHASES = {
    "input",
    "fixed_update",
    "collision",
    "cleanup",
    "render_sync",
}

local function packId(index, gen)
    return (gen << 24) | index
end

local function unpackIndex(id)
    return id & INDEX_MASK
end

local function unpackGen(id)
    return (id >> 24) & GEN_MASK
end

--- Create a new ECS World.
--- @param opts table|nil { maxEntities?: number, fixedDt?: number, maxSubSteps?: number, maxDt?: number, timeScale?: number, paused?: boolean }
function World.new(opts)
    local self = setmetatable({}, World)
    self:_init(opts)
    return self
end

--- Initialize instance fields in a colon method so EmmyLua/LuaLS infers all fields cleanly.
function World:_init(opts)
    opts = opts or {}
    self.maxEntities = opts.maxEntities or 16384
    self.fixedDt = opts.fixedDt or (1.0 / 60.0)
    self.maxSubSteps = opts.maxSubSteps or 4
    self.maxDt = opts.maxDt or 0.1
    self.timeScale = opts.timeScale or 1.0
    self.paused = opts.paused == true
    self.accumulator = 0.0
    self.alpha = 0.0
    self.tickCount = 0

    self.nextIndex = 0
    self.aliveCount = 0
    self.generations = {}   -- index -> current generation (integer >= 1)
    self.aliveFlags = {}    -- index -> boolean
    self.freeList = {}      -- stack of recycled indices
    self.freeCount = 0

    self.soaStores = {}     -- name -> SoA store
    self.soaList = {}       -- flat array of all SoA stores for fast entity teardown
    self.soaCount = 0

    self.stores = {}        -- name -> SparseSet store
    self.storeList = {}     -- flat array of all SparseSet stores
    self.storeCount = 0

    -- Ping-pong buffers so destroyDeferred() called inside onDestroy hooks is never lost.
    self.pendingA = {}
    self.pendingB = {}
    self.pendingDestroy = self.pendingA
    self.pendingDestroySet = {}
    self.pendingDestroyCount = 0

    self.destroyHooks = {}
    self.destroyHookCount = 0

    self.phaseBeforeHook = nil
    self.phaseAfterHook = nil

    self.phases = {}        -- phaseName -> { { fn = fn, order = n }, ... }
    for i = 1, #DEFAULT_PHASES do
        self.phases[DEFAULT_PHASES[i]] = {}
    end
end

--- Expose ID & collision-layer helpers for advanced callers.
World.unpackIndex = unpackIndex
World.unpackGen = unpackGen

--- Symmetric bitwise collision layer/mask check (zero GC, Lua 5.4 bitwise ops).
function World.layerMatch(layerA, maskA, layerB, maskB)
    return ((layerA & maskB) ~= 0) and ((layerB & maskA) ~= 0)
end

--- Spawn a new entity and return its packed integer ID.
function World:spawn()
    local idx
    if self.freeCount > 0 then
        idx = self.freeList[self.freeCount]
        self.freeList[self.freeCount] = nil
        self.freeCount = self.freeCount - 1
    else
        idx = self.nextIndex + 1
        if idx > self.maxEntities then
            error("ECS World: maxEntities limit reached (" .. tostring(self.maxEntities) .. ")")
        end
        self.nextIndex = idx
        self.generations[idx] = 1
    end

    self.aliveFlags[idx] = true
    self.aliveCount = self.aliveCount + 1
    return packId(idx, self.generations[idx])
end

--- Check if a packed entity ID is currently alive and not stale.
function World:isAlive(entityId)
    if not entityId then
        return false
    end
    local idx = entityId & INDEX_MASK
    if not self.aliveFlags[idx] then
        return false
    end
    return ((entityId >> 24) & GEN_MASK) == self.generations[idx]
end

--- Return fixed-timestep interpolation alpha in [0, 1) for smooth rendering on high-Hz screens.
function World:getAlpha()
    return self.alpha
end

--- Return current live entity count.
function World:getAliveCount()
    return self.aliveCount
end

--- Set simulation time scale (clamped >= 0.0). Useful for hitstop, slow-motion, or fast-forward.
function World:setTimeScale(scale)
    if not scale or scale < 0.0 then
        self.timeScale = 0.0
    else
        self.timeScale = scale
    end
end

--- Return current simulation time scale.
function World:getTimeScale()
    return self.timeScale
end

--- Pause or resume fixed-timestep simulation phases (`input` and `render_sync` continue to run).
function World:setPaused(paused)
    self.paused = paused == true
end

--- Return whether fixed-timestep simulation is currently paused.
function World:isPaused()
    return self.paused
end

--- Register optional observer hooks called before/after each phase (e.g. urhox-libs/Profiler beginScope/endScope).
--- Pass `nil, nil` to disable with zero overhead.
function World:setPhaseObserver(beforeFn, afterFn)
    self.phaseBeforeHook = beforeFn
    self.phaseAfterHook = afterFn
end

--- Return diagnostic stats for HUD/profiling (pass a reusable `outStats` table for zero GC).
function World:stats(outStats)
    local out = outStats or {}
    out.alive = self.aliveCount
    out.peakSlots = self.nextIndex
    out.freeSlots = self.freeCount
    out.maxEntities = self.maxEntities
    out.pendingDestroy = self.pendingDestroyCount
    out.soaStores = self.soaCount
    out.sparseStores = self.storeCount
    out.ticks = self.tickCount
    out.paused = self.paused
    out.timeScale = self.timeScale
    out.alpha = self.alpha
    return out
end

--- Register a callback invoked right before an entity's components are removed.
--- Useful for returning UrhoX Node handles to Bridge2D/Bridge3D pools.
function World:onDestroy(fn)
    self.destroyHookCount = self.destroyHookCount + 1
    self.destroyHooks[self.destroyHookCount] = fn
end

--- Queue an entity for destruction at the next flush() (safe inside iteration loops).
function World:destroyDeferred(entityId)
    if not self:isAlive(entityId) then
        return
    end
    if self.pendingDestroySet[entityId] then
        return
    end
    self.pendingDestroySet[entityId] = true
    self.pendingDestroyCount = self.pendingDestroyCount + 1
    self.pendingDestroy[self.pendingDestroyCount] = entityId
end

--- Immediately destroy an entity and compact all stores containing it.
--- Avoid calling directly inside a store iteration loop; prefer destroyDeferred().
function World:destroy(entityId)
    if not self:isAlive(entityId) then
        return false
    end

    local hooks = self.destroyHooks
    for i = 1, self.destroyHookCount do
        hooks[i](entityId, self)
    end

    local idx = entityId & INDEX_MASK

    local soaList = self.soaList
    for i = 1, self.soaCount do
        local store = soaList[i]
        local pos = store.sparse[idx]
        if pos then
            self:_removeSoAAt(store, idx, pos)
        end
    end

    local storeList = self.storeList
    for i = 1, self.storeCount do
        local store = storeList[i]
        local pos = store.sparse[idx]
        if pos then
            self:_removeStoreAt(store, idx, pos)
        end
    end

    self.aliveFlags[idx] = false
    self.aliveCount = self.aliveCount - 1
    local nextGen = self.generations[idx] + 1
    if nextGen > GEN_MASK then
        nextGen = 1
    end
    self.generations[idx] = nextGen

    self.freeCount = self.freeCount + 1
    self.freeList[self.freeCount] = idx
    return true
end

--- Execute all queued deferred destructions safely.
--- Uses ping-pong buffers so destroyDeferred() calls triggered inside onDestroy hooks
--- are preserved and drained cleanly (capped at 8 passes to guard against cycles).
function World:flush()
    local totalDestroyed = 0
    local passes = 0
    local set = self.pendingDestroySet

    while self.pendingDestroyCount > 0 and passes < 8 do
        passes = passes + 1
        local count = self.pendingDestroyCount
        local active = self.pendingDestroy

        -- Swap to the idle buffer BEFORE invoking destroy hooks.
        self.pendingDestroy = (active == self.pendingA) and self.pendingB or self.pendingA
        self.pendingDestroyCount = 0

        for i = 1, count do
            local id = active[i]
            active[i] = nil
            set[id] = nil
            if self:destroy(id) then
                totalDestroyed = totalDestroyed + 1
            end
        end
    end

    return totalDestroyed
end

-- ============================================================================
-- Structure-of-Arrays (SoA) Component Stores (Hot Numeric Data)
-- ============================================================================

--- Register a Structure-of-Arrays store with 1..8 named numeric fields.
--- Example: world:registerSoA("pos", { "x", "y" })
function World:registerSoA(name, fields)
    if self.soaStores[name] then
        return self.soaStores[name]
    end
    local fieldCount = type(fields) == "table" and #fields or 0
    if fieldCount < 1 or fieldCount > MAX_SOA_FIELDS then
        error("ECS World:registerSoA('" .. tostring(name) .. "') requires 1.." .. tostring(MAX_SOA_FIELDS) .. " fields, got " .. tostring(fieldCount))
    end
    local fieldCopy = {}
    local store = {
        name = name,
        fields = fieldCopy,
        fieldCount = fieldCount,
        dense = {},     -- denseIdx -> packed entityId
        sparse = {},    -- entityIndex -> denseIdx
        count = 0,
    }
    for i = 1, fieldCount do
        local f = fields[i]
        if type(f) ~= "string" or RESERVED_SOA_FIELDS[f] then
            error("ECS World:registerSoA('" .. tostring(name) .. "') invalid or reserved field name: " .. tostring(f))
        end
        fieldCopy[i] = f
        store[f] = {}
    end

    self.soaStores[name] = store
    self.soaCount = self.soaCount + 1
    self.soaList[self.soaCount] = store
    return store
end

--- Retrieve a registered SoA store for direct tight-loop access.
function World:getSoA(name)
    return self.soaStores[name]
end

--- Add or overwrite an entity's SoA component values by positional args matching fields (up to 8 fields).
--- Generation-checked: rejects dead or stale entity IDs so recycled slots can never be corrupted.
--- Returns the dense index inside the SoA store, or nil if the entity is dead/stale or store is missing.
function World:setSoA(name, entityId, v1, v2, v3, v4, v5, v6, v7, v8)
    if not self:isAlive(entityId) then
        return nil
    end
    local store = self.soaStores[name]
    if not store then
        return nil
    end
    local idx = entityId & INDEX_MASK
    local pos = store.sparse[idx]
    if not pos then
        pos = store.count + 1
        store.count = pos
        store.dense[pos] = entityId
        store.sparse[idx] = pos
    end

    local fields = store.fields
    local fc = store.fieldCount
    if fc >= 1 then store[fields[1]][pos] = v1 end
    if fc >= 2 then store[fields[2]][pos] = v2 end
    if fc >= 3 then store[fields[3]][pos] = v3 end
    if fc >= 4 then store[fields[4]][pos] = v4 end
    if fc >= 5 then store[fields[5]][pos] = v5 end
    if fc >= 6 then store[fields[6]][pos] = v6 end
    if fc >= 7 then store[fields[7]][pos] = v7 end
    if fc >= 8 then store[fields[8]][pos] = v8 end
    return pos
end

--- Safe generation-checked lookup of an entity's dense index inside a SoA store (or nil if absent/stale).
function World:getSoAIndex(name, entityId)
    local store = self.soaStores[name]
    if not store or not entityId then
        return nil
    end
    local pos = store.sparse[entityId & INDEX_MASK]
    if pos and store.dense[pos] == entityId then
        return pos
    end
    return nil
end

--- Remove an entity from a SoA store using O(1) swap-and-pop (generation-checked).
function World:removeSoA(name, entityId)
    local store = self.soaStores[name]
    if not store or not entityId then
        return false
    end
    local idx = entityId & INDEX_MASK
    local pos = store.sparse[idx]
    if not pos or store.dense[pos] ~= entityId then
        return false
    end
    self:_removeSoAAt(store, idx, pos)
    return true
end

function World:_removeSoAAt(store, idx, pos)
    local last = store.count
    local fields = store.fields
    local fc = store.fieldCount

    if pos ~= last then
        local lastId = store.dense[last]
        store.dense[pos] = lastId
        store.sparse[lastId & INDEX_MASK] = pos
        for i = 1, fc do
            local arr = store[fields[i]]
            arr[pos] = arr[last]
            arr[last] = nil
        end
    else
        for i = 1, fc do
            store[fields[i]][last] = nil
        end
    end

    store.dense[last] = nil
    store.sparse[idx] = nil
    store.count = last - 1
end

-- ============================================================================
-- General SparseSet Component Stores (Tables / Tags / Cold Data)
-- ============================================================================

--- Register a general SparseSet component store.
function World:registerStore(name)
    if self.stores[name] then
        return self.stores[name]
    end
    local store = {
        name = name,
        dense = {},     -- denseIdx -> packed entityId
        data = {},      -- denseIdx -> component value (table, number, boolean)
        sparse = {},    -- entityIndex -> denseIdx
        count = 0,
    }
    self.stores[name] = store
    self.storeCount = self.storeCount + 1
    self.storeList[self.storeCount] = store
    return store
end

--- Retrieve a registered SparseSet store.
function World:getStore(name)
    return self.stores[name]
end

--- Attach or overwrite a component in a SparseSet store.
--- For tag components, pass `true` (or omit value, defaults to `true`).
--- Generation-checked: rejects dead or stale entity IDs so recycled slots can never be corrupted.
--- Returns the dense index inside the SparseSet store, or nil if the entity is dead/stale or store is missing.
function World:setComponent(name, entityId, value)
    if not self:isAlive(entityId) then
        return nil
    end
    local store = self.stores[name]
    if not store then
        return nil
    end
    if value == nil then
        value = true
    end
    local idx = entityId & INDEX_MASK
    local pos = store.sparse[idx]
    if not pos then
        pos = store.count + 1
        store.count = pos
        store.dense[pos] = entityId
        store.sparse[idx] = pos
    end
    store.data[pos] = value
    return pos
end

--- Get a component value from a SparseSet store (generation-checked; nil if absent/stale).
function World:getComponent(name, entityId)
    local store = self.stores[name]
    if not store or not entityId then
        return nil
    end
    local pos = store.sparse[entityId & INDEX_MASK]
    if pos and store.dense[pos] == entityId then
        return store.data[pos]
    end
    return nil
end

--- Fast existence check for either a SparseSet store or a SoA store (generation-checked).
function World:has(name, entityId)
    local store = self.soaStores[name] or self.stores[name]
    if not store or not entityId then
        return false
    end
    local pos = store.sparse[entityId & INDEX_MASK]
    return pos ~= nil and store.dense[pos] == entityId
end

--- Zero-allocation multi-component existence check for up to 4 stores (generation-checked).
function World:hasAll(entityId, s1, s2, s3, s4)
    if not entityId then
        return false
    end
    if s1 and not self:has(s1, entityId) then return false end
    if s2 and not self:has(s2, entityId) then return false end
    if s3 and not self:has(s3, entityId) then return false end
    if s4 and not self:has(s4, entityId) then return false end
    return true
end

--- Return the live entity count stored in a SoA or SparseSet store in O(1).
function World:getStoreCount(name)
    local store = self.soaStores[name] or self.stores[name]
    return store and store.count or 0
end

--- Return the smallest registered store (SoA or SparseSet) among up to 4 names (zero GC).
--- Use the returned store to drive multi-component hot loops over the sparsest set.
--- Returns nil if any provided non-nil store name is not registered.
function World:smallestStore(n1, n2, n3, n4)
    local best = nil
    local bestCount = nil
    if n1 then
        local s = self.soaStores[n1] or self.stores[n1]
        if not s then return nil end
        best = s
        bestCount = s.count
    end
    if n2 then
        local s = self.soaStores[n2] or self.stores[n2]
        if not s then return nil end
        if not best or s.count < bestCount then
            best = s
            bestCount = s.count
        end
    end
    if n3 then
        local s = self.soaStores[n3] or self.stores[n3]
        if not s then return nil end
        if not best or s.count < bestCount then
            best = s
            bestCount = s.count
        end
    end
    if n4 then
        local s = self.soaStores[n4] or self.stores[n4]
        if not s then return nil end
        if not best or s.count < bestCount then
            best = s
        end
    end
    return best
end

--- Clear a single SoA or SparseSet store in place without destroying the entities themselves.
--- Useful for resetting temporary tags or buffs between phases/waves.
function World:clearStore(name)
    local soa = self.soaStores[name]
    if soa then
        local dense, sparse, count = soa.dense, soa.sparse, soa.count
        for k = 1, count do
            sparse[dense[k] & INDEX_MASK] = nil
            dense[k] = nil
        end
        for f = 1, soa.fieldCount do
            local arr = soa[soa.fields[f]]
            for k = 1, count do
                arr[k] = nil
            end
        end
        soa.count = 0
        return count
    end
    local store = self.stores[name]
    if store then
        local dense, data, sparse, count = store.dense, store.data, store.sparse, store.count
        for k = 1, count do
            sparse[dense[k] & INDEX_MASK] = nil
            dense[k] = nil
            data[k] = nil
        end
        store.count = 0
        return count
    end
    return 0
end

--- Remove a component from a SparseSet store using O(1) swap-and-pop (generation-checked).
function World:removeComponent(name, entityId)
    local store = self.stores[name]
    if not store or not entityId then
        return false
    end
    local idx = entityId & INDEX_MASK
    local pos = store.sparse[idx]
    if not pos or store.dense[pos] ~= entityId then
        return false
    end
    self:_removeStoreAt(store, idx, pos)
    return true
end

function World:_removeStoreAt(store, idx, pos)
    local last = store.count
    if pos ~= last then
        local lastId = store.dense[last]
        store.dense[pos] = lastId
        store.data[pos] = store.data[last]
        store.sparse[lastId & INDEX_MASK] = pos
    end
    store.dense[last] = nil
    store.data[last] = nil
    store.sparse[idx] = nil
    store.count = last - 1
end

-- ============================================================================
-- Phased System Scheduler & Fixed Timestep Loop
-- ============================================================================

--- Register a system function into a phase with ascending execution order.
function World:addSystem(phase, fn, order)
    local list = self.phases[phase]
    if not list then
        list = {}
        self.phases[phase] = list
    end
    list[#list + 1] = { fn = fn, order = order or 100 }
    table_sort(list, compareSystemOrder)
end

--- Remove a previously registered system function from a phase.
function World:removeSystem(phase, fn)
    local list = self.phases[phase]
    if not list then
        return false
    end
    for i = #list, 1, -1 do
        if list[i].fn == fn then
            table.remove(list, i)
            return true
        end
    end
    return false
end

--- Execute all systems in a single phase.
function World:runPhase(phase, dt)
    local list = self.phases[phase]
    if not list then
        return
    end
    local beforeHook = self.phaseBeforeHook
    local afterHook = self.phaseAfterHook
    if beforeHook then
        beforeHook(phase, dt)
    end
    for i = 1, #list do
        list[i].fn(self, dt)
    end
    if afterHook then
        afterHook(phase, dt)
    end
end

--- Advance the world by frame delta time using fixed-timestep accumulation.
--- Runs: input -> [fixed_update -> collision -> cleanup -> flush] (0..maxSubSteps) -> render_sync
--- When paused or timeScale == 0, runs only `input` and `render_sync` while preserving interpolation alpha.
function World:step(dt)
    local maxDt = self.maxDt
    if dt < 0.0 then
        dt = 0.0
    elseif dt > maxDt then
        dt = maxDt
    end

    self:runPhase("input", dt)

    if self.paused or self.timeScale <= 0.0 then
        self:runPhase("render_sync", dt)
        return 0
    end

    local fixedDt = self.fixedDt
    local acc = self.accumulator + dt * self.timeScale
    local steps = 0
    local maxSteps = self.maxSubSteps

    while acc >= fixedDt and steps < maxSteps do
        self:runPhase("fixed_update", fixedDt)
        self:runPhase("collision", fixedDt)
        self:runPhase("cleanup", fixedDt)
        self:flush()
        self.tickCount = self.tickCount + 1
        acc = acc - fixedDt
        steps = steps + 1
    end

    -- Prevent unbounded spiral-of-death accumulation after long hitches.
    if steps == maxSteps and acc > fixedDt then
        acc = acc % fixedDt
    end

    self.accumulator = acc
    self.alpha = acc / fixedDt
    self:runPhase("render_sync", dt)
    return steps
end

--- Reset all entities and component stores while keeping registered stores, systems,
--- AND generation counters (so stale entity IDs from before restart stay invalid).
function World:clearEntities()
    local hooks = self.destroyHooks
    if self.destroyHookCount > 0 then
        for idx = 1, self.nextIndex do
            if self.aliveFlags[idx] then
                local id = packId(idx, self.generations[idx])
                for h = 1, self.destroyHookCount do
                    hooks[h](id, self)
                end
            end
        end
    end

    -- Clear SoA stores in place to avoid churning large array tables on restart.
    for i = 1, self.soaCount do
        local store = self.soaList[i]
        local dense = store.dense
        local sparse = store.sparse
        local count = store.count
        for k = 1, count do
            local eid = dense[k]
            dense[k] = nil
            sparse[eid & INDEX_MASK] = nil
        end
        for f = 1, store.fieldCount do
            local arr = store[store.fields[f]]
            for k = 1, count do
                arr[k] = nil
            end
        end
        store.count = 0
    end

    -- Clear SparseSet stores in place.
    for i = 1, self.storeCount do
        local store = self.storeList[i]
        local dense = store.dense
        local data = store.data
        local sparse = store.sparse
        local count = store.count
        for k = 1, count do
            local eid = dense[k]
            dense[k] = nil
            data[k] = nil
            sparse[eid & INDEX_MASK] = nil
        end
        store.count = 0
    end

    -- Advance generations for every previously live slot and rebuild freeList.
    -- Preserving generations guarantees stale IDs held by UI/timers return isAlive() == false.
    local freeList = self.freeList
    local oldFree = self.freeCount
    for i = 1, oldFree do
        freeList[i] = nil
    end
    local newFree = 0
    for idx = self.nextIndex, 1, -1 do
        local nextGen = self.generations[idx] + 1
        if nextGen > GEN_MASK then
            nextGen = 1
        end
        self.generations[idx] = nextGen
        self.aliveFlags[idx] = false
        newFree = newFree + 1
        freeList[newFree] = idx
    end
    self.freeCount = newFree
    self.aliveCount = 0

    -- Clear both ping-pong pending queues and set.
    local pA, pB = self.pendingA, self.pendingB
    for i = 1, #pA do pA[i] = nil end
    for i = 1, #pB do pB[i] = nil end
    local set = self.pendingDestroySet
    for k in pairs(set) do set[k] = nil end
    self.pendingDestroy = pA
    self.pendingDestroyCount = 0

    self.accumulator = 0.0
    self.alpha = 0.0
    self.tickCount = 0
end

return World
