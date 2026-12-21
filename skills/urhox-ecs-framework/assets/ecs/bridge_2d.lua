--- UrhoX 2D Render Bridge (NanoVG Batch Mode + Pooled LOCAL Sprite2D Mode)
--- Keeps gameplay ECS completely decoupled from UrhoX rendering APIs.

local Bridge2D = {}
Bridge2D.__index = Bridge2D

local INDEX_MASK = 0xFFFFFF

--- Create a 2D Bridge.
--- Mode A (NanoVG): pass `{ mode = "nanovg" }` (no UrhoX Node per entity; ideal for 500+ bullets/enemies).
--- Mode B (Sprite2D Node Pool): pass `{ mode = "sprite2d", scene = scene, factories = { [key] = fn(scene) -> node } }`.
function Bridge2D.new(opts)
    opts = opts or {}
    local scratchVec3 = nil
    if Vector3 then
        scratchVec3 = Vector3(0, 0, 0)
    end

    return setmetatable({
        mode = opts.mode or "nanovg",
        scene = opts.scene,
        factories = opts.factories or {},
        pools = {},         -- prefabKey -> { n = count, [1..n] = node }
        boundNodes = {},    -- entityIndex -> node
        boundKeys = {},     -- entityIndex -> prefabKey
        scratchVec3 = scratchVec3,
    }, Bridge2D)
end

--- Register a UrhoX Sprite2D node factory for `sprite2d` mode.
--- IMPORTANT: Always create visual pool nodes with `LOCAL` mode in UrhoX.
function Bridge2D:registerPrefab(prefabKey, factoryFn)
    self.factories[prefabKey] = factoryFn
    if not self.pools[prefabKey] then
        self.pools[prefabKey] = { n = 0 }
    end
end

--- Pre-allocate pooled UrhoX nodes at scene startup.
function Bridge2D:prewarm(prefabKey, count)
    local factory = self.factories[prefabKey]
    if not factory then
        error("Bridge2D: unregistered prefabKey " .. tostring(prefabKey))
    end
    local pool = self.pools[prefabKey]
    if not pool then
        pool = { n = 0 }
        self.pools[prefabKey] = pool
    end
    for _ = 1, count do
        local node = factory(self.scene)
        if node and node.SetEnabled then
            node:SetEnabled(false)
        end
        pool.n = pool.n + 1
        pool[pool.n] = node
    end
end

--- Bind a pooled Sprite2D UrhoX node to an entity.
function Bridge2D:acquireNode(entityId, prefabKey)
    local idx = entityId & INDEX_MASK
    local existing = self.boundNodes[idx]
    if existing then
        return existing
    end

    local pool = self.pools[prefabKey]
    local node
    if pool and pool.n > 0 then
        node = pool[pool.n]
        pool[pool.n] = nil
        pool.n = pool.n - 1
    else
        local factory = self.factories[prefabKey]
        if not factory then
            error("Bridge2D: unregistered prefabKey " .. tostring(prefabKey))
        end
        node = factory(self.scene)
    end

    if node and node.SetEnabled then
        node:SetEnabled(true)
    end
    self.boundNodes[idx] = node
    self.boundKeys[idx] = prefabKey
    return node
end

--- Release an entity's bound node back to its pool (wire to world:onDestroy).
function Bridge2D:release(entityId)
    local idx = entityId & INDEX_MASK
    local node = self.boundNodes[idx]
    if not node then
        return
    end
    local key = self.boundKeys[idx]
    self.boundNodes[idx] = nil
    self.boundKeys[idx] = nil

    if node.SetEnabled then
        node:SetEnabled(false)
    end
    local pool = self.pools[key]
    if not pool then
        pool = { n = 0 }
        self.pools[key] = pool
    end
    pool.n = pool.n + 1
    pool[pool.n] = node
end

--- Sync SoA `pos` (`x`, `y`) into bound UrhoX 2D Nodes with zero per-frame Vector3 allocations.
function Bridge2D:syncSprites(world, posStoreName, zLayer)
    local pos = world:getSoA(posStoreName or "pos")
    if not pos then
        return
    end
    local ids = pos.dense
    local px, py = pos.x, pos.y
    local boundNodes = self.boundNodes
    local v = self.scratchVec3
    local z = zLayer or 0.0

    for i = 1, pos.count do
        local node = boundNodes[ids[i] & INDEX_MASK]
        if node then
            if v then
                v.x = px[i]
                v.y = py[i]
                v.z = z
                node:SetPosition(v)
            elseif node.SetPosition2D then
                node:SetPosition2D(px[i], py[i])
            end
        end
    end
end

--- NanoVG batch draw helper: iterates a SoA `pos` store and invokes `drawItemFn(vg, entityId, x, y, denseIdx)`.
--- Avoid creating closures when calling: pass a module-level function as `drawItemFn`.
function Bridge2D:drawNanoVGBatch(vg, world, posStoreName, drawItemFn)
    local pos = world:getSoA(posStoreName or "pos")
    if not pos then
        return
    end
    local ids = pos.dense
    local px, py = pos.x, pos.y
    for i = 1, pos.count do
        drawItemFn(vg, ids[i], px[i], py[i], i)
    end
end

return Bridge2D
