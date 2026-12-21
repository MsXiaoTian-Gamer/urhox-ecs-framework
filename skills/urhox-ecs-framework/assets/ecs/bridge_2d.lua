--- UrhoX 2D Render Bridge (NanoVG Batch Mode + Pooled LOCAL StaticSprite2D Mode)
--- Keeps gameplay ECS completely decoupled from UrhoX rendering APIs.
--- NOTE: In UrhoX, `Sprite2D` is a Resource (loaded via `cache:GetResource("Sprite2D", path)`),
--- NOT a scene component. Pooled 2D scene nodes must attach a `StaticSprite2D` component and
--- assign the `Sprite2D` resource via `staticSprite:SetSprite(sprite2dRes)`.

local Bridge2D = {}
Bridge2D.__index = Bridge2D

local INDEX_MASK = 0xFFFFFF

--- Toggle a node and its entire descendant subtree cleanly in UrhoX.
--- SetEnabled(false) alone does NOT hide child rendering components.
--- Uses SetDeepEnabled(false) on recycle, and ResetDeepEnabled() (or SetDeepEnabled(true)) on acquire
--- so prefabs with intentionally-disabled children preserve their original subtree state.
local function setNodeTreeEnabled(node, enabled)
    if not node then
        return
    end
    if enabled then
        if node.ResetDeepEnabled then
            node:ResetDeepEnabled()
        elseif node.SetDeepEnabled then
            node:SetDeepEnabled(true)
        elseif node.SetEnabled then
            node:SetEnabled(true)
        end
    else
        if node.SetDeepEnabled then
            node:SetDeepEnabled(false)
        elseif node.SetEnabled then
            node:SetEnabled(false)
        end
    end
end

--- Create a 2D Bridge.
--- Mode A (NanoVG): pass `{ mode = "nanovg" }` (no UrhoX Node per entity; ideal for 500+ bullets/enemies).
--- Mode B (StaticSprite2D Node Pool): pass `{ mode = "static_sprite2d", scene = scene, factories = { [key] = fn(scene) -> node } }`.
function Bridge2D.new(opts)
    local self = setmetatable({}, Bridge2D)
    self:_init(opts)
    return self
end

function Bridge2D:_init(opts)
    opts = opts or {}
    self.mode = opts.mode or "nanovg"
    self.scene = opts.scene
    self.world = opts.world or nil
    self.factories = opts.factories or {}
    self.pools = {}         -- prefabKey -> { n = count, [1..n] = node }
    self.boundNodes = {}    -- entityIndex -> node
    self.boundIds = {}      -- entityIndex -> packed entityId (stale-reference guard)
    self.boundKeys = {}     -- entityIndex -> prefabKey
    -- Vector3 is a Lua native value type in UrhoX (no C++ userdata GC).
    self.scratchVec3 = Vector3 and Vector3(0, 0, 0) or nil
end

--- Convenience helper: bind a World so acquireNode() verifies entity liveness and
--- destroyed entities automatically release their bound nodes back to the pool.
function Bridge2D:bindWorld(world)
    self.world = world
    local bridge = self
    world:onDestroy(function(entityId)
        bridge:release(entityId)
    end)
end

--- Register a UrhoX `StaticSprite2D` node factory for `static_sprite2d` mode.
--- IMPORTANT: Always create visual pool nodes with `LOCAL` mode in UrhoX.
--- `Sprite2D` is a Resource, NOT a component — create a `StaticSprite2D` component and call `:SetSprite(...)`.
--- Example factory:
---   function(scene)
---       local node = scene:CreateChild("", LOCAL)
---       local comp = node:CreateComponent("StaticSprite2D", LOCAL)
---       comp:SetSprite(cache:GetResource("Sprite2D", "Urho2D/Unit.png"))
---       return node
---   end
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
        setNodeTreeEnabled(node, false)
        pool.n = pool.n + 1
        pool[pool.n] = node
    end
end

--- Bind a pooled `StaticSprite2D` UrhoX node to a live entity (generation-checked).
--- Pass `world` optionally (or call `bindWorld(world)` once) so dead/stale entity IDs return nil.
function Bridge2D:acquireNode(entityId, prefabKey, world)
    if not entityId then
        return nil
    end
    local w = world or self.world
    if w and not w:isAlive(entityId) then
        return nil
    end

    local idx = entityId & INDEX_MASK
    local existing = self.boundNodes[idx]
    if existing then
        if self.boundIds[idx] == entityId then
            return existing
        end
        -- Slot is occupied by a different generation:
        -- if `w` confirmed `entityId` is alive, the previous holder is stale and can be recycled;
        -- otherwise reject to prevent stale-ID hijacking of an active entity's node.
        if w then
            self:release(self.boundIds[idx])
        else
            return nil
        end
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

    setNodeTreeEnabled(node, true)
    self.boundNodes[idx] = node
    self.boundIds[idx] = entityId
    self.boundKeys[idx] = prefabKey
    return node
end

--- Release an entity's bound node back to its pool (generation-checked; wire via bindWorld/onDestroy).
function Bridge2D:release(entityId)
    if not entityId then
        return
    end
    local idx = entityId & INDEX_MASK
    local node = self.boundNodes[idx]
    if not node or self.boundIds[idx] ~= entityId then
        return
    end
    local key = self.boundKeys[idx]
    self.boundNodes[idx] = nil
    self.boundIds[idx] = nil
    self.boundKeys[idx] = nil

    setNodeTreeEnabled(node, false)
    local pool = self.pools[key]
    if not pool then
        pool = { n = 0 }
        self.pools[key] = pool
    end
    pool.n = pool.n + 1
    pool[pool.n] = node
end

--- Return all currently bound nodes back to their pools (useful on scene reset).
function Bridge2D:releaseAll()
    local boundNodes = self.boundNodes
    local boundIds = self.boundIds
    local boundKeys = self.boundKeys
    local released = 0

    for idx, node in pairs(boundNodes) do
        local key = boundKeys[idx]
        boundNodes[idx] = nil
        boundIds[idx] = nil
        boundKeys[idx] = nil
        setNodeTreeEnabled(node, false)
        local pool = self.pools[key]
        if not pool then
            pool = { n = 0 }
            self.pools[key] = pool
        end
        pool.n = pool.n + 1
        pool[pool.n] = node
        released = released + 1
    end
    return released
end

--- Sync SoA `pos` (`x`, `y`, optional `rot`) into bound UrhoX 2D Nodes.
function Bridge2D:syncSprites(world, posStoreName, zLayer)
    local pos = world:getSoA(posStoreName or "pos")
    if not pos then
        return
    end
    local ids = pos.dense
    local px, py = pos.x, pos.y
    local rot = pos.rot
    local boundNodes = self.boundNodes
    local boundIds = self.boundIds
    local v = self.scratchVec3
    local z = zLayer or 0.0

    for i = 1, pos.count do
        local id = ids[i]
        local slot = id & INDEX_MASK
        local node = boundNodes[slot]
        if node and boundIds[slot] == id then
            if v then
                v.x = px[i]
                v.y = py[i]
                v.z = z
                node:SetPosition(v)
            elseif node.SetPosition2D then
                node:SetPosition2D(px[i], py[i])
            end
            if rot and node.SetRotation2D then
                node:SetRotation2D(rot[i])
            end
        end
    end
end

--- NanoVG batch draw helper: iterates a SoA `pos` store and invokes `drawItemFn(vg, entityId, x, y, denseIdx)`.
--- IMPORTANT: Must be called inside UrhoX's `SubscribeToEvent(vg, "NanoVGRender", ...)` handler,
--- wrapped between `nvgBeginFrame(vg, width, height, dpr)` and `nvgEndFrame(vg)`.
--- Do NOT call from `Update` or `world`'s `render_sync` phase.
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

--- NanoVG single-path batch circle helper for high-density uniform entities (bullets, XP orbs, enemies).
--- Issues ONE nvgBeginPath / nvgFill call for the entire tag store instead of N draw calls (5x-15x faster).
--- IMPORTANT: Must be called inside UrhoX's `SubscribeToEvent(vg, "NanoVGRender", ...)` handler,
--- wrapped between `nvgBeginFrame(vg, width, height, dpr)` and `nvgEndFrame(vg)`.
function Bridge2D:drawNanoVGCircleBatch(vg, world, tagStoreName, posStoreName, radius, cachedColor)
    local tags = world:getStore(tagStoreName)
    local pos = world:getSoA(posStoreName or "pos")
    if not tags or not pos or tags.count == 0 then
        return
    end
    local ids = tags.dense
    local pSparse = pos.sparse
    local px, py = pos.x, pos.y

    nvgBeginPath(vg)
    for i = 1, tags.count do
        local pi = pSparse[ids[i] & INDEX_MASK]
        if pi then
            nvgCircle(vg, px[pi], py[pi], radius)
        end
    end
    nvgFillColor(vg, cachedColor)
    nvgFill(vg)
end

return Bridge2D
