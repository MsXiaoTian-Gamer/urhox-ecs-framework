--- UrhoX 3D LOCAL Node Pool Bridge
--- Pools LOCAL UrhoX 3D Nodes + StaticModels and syncs SoA transforms while reusing Quaternion userdata.

local Bridge3D = {}
Bridge3D.__index = Bridge3D

local INDEX_MASK = 0xFFFFFF

--- Toggle a node and its entire descendant subtree cleanly in UrhoX.
--- SetEnabled(false) alone does NOT hide child rendering components (e.g. weapons, armor, FX meshes).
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

--- Create a 3D Node Pool Bridge.
--- @param opts table { scene = urhoxScene, factories = { [key] = fn(scene) -> node } }
function Bridge3D.new(opts)
    local self = setmetatable({}, Bridge3D)
    self:_init(opts)
    return self
end

function Bridge3D:_init(opts)
    opts = opts or {}
    self.scene = opts.scene
    self.world = opts.world or nil
    self.factories = opts.factories or {}
    self.pools = {}         -- prefabKey -> { n = count, [1..n] = node }
    self.boundNodes = {}    -- entityIndex -> node
    self.boundIds = {}      -- entityIndex -> packed entityId (stale-reference guard)
    self.boundKeys = {}     -- entityIndex -> prefabKey
    -- Vector3 is a Lua native value type in UrhoX; Quaternion is tolua userdata and MUST be reused.
    self.scratchPos = Vector3 and Vector3(0, 0, 0) or nil
    self.scratchRot = Quaternion and Quaternion(0, 0, 0) or nil
    self.scratchScale = Vector3 and Vector3(1, 1, 1) or nil
end

--- Convenience helper: bind a World so acquireNode() verifies entity liveness and
--- destroyed entities automatically release their bound 3D nodes back to the pool.
function Bridge3D:bindWorld(world)
    self.world = world
    local bridge = self
    world:onDestroy(function(entityId)
        bridge:release(entityId)
    end)
end

--- Register a 3D prefab factory.
--- Example factory:
---   function(scene)
---       local node = scene:CreateChild("", LOCAL)
---       local model = node:CreateComponent("StaticModel", LOCAL)
---       model:SetModel(cache:GetResource("Model", "Models/Box.mdl"))
---       return node
---   end
function Bridge3D:registerPrefab(prefabKey, factoryFn)
    self.factories[prefabKey] = factoryFn
    if not self.pools[prefabKey] then
        self.pools[prefabKey] = { n = 0 }
    end
end

--- Pre-allocate pooled 3D nodes during scene startup.
function Bridge3D:prewarm(prefabKey, count)
    local factory = self.factories[prefabKey]
    if not factory then
        error("Bridge3D: unregistered prefabKey " .. tostring(prefabKey))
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

--- Bind a pooled 3D node to a live ECS entity (generation-checked).
--- Pass `world` optionally (or call `bindWorld(world)` once) so dead/stale entity IDs return nil.
function Bridge3D:acquireNode(entityId, prefabKey, world)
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
            error("Bridge3D: unregistered prefabKey " .. tostring(prefabKey))
        end
        node = factory(self.scene)
    end

    setNodeTreeEnabled(node, true)
    self.boundNodes[idx] = node
    self.boundIds[idx] = entityId
    self.boundKeys[idx] = prefabKey
    return node
end

--- Return an entity's 3D node back to the pool (generation-checked; wire via bindWorld/onDestroy).
function Bridge3D:release(entityId)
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

--- Return all currently bound 3D nodes back to their pools (useful on scene reset).
function Bridge3D:releaseAll()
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

--- Batch-sync SoA 3D transforms (`x`, `y`, `z`, optional `yaw`, optional `sx`/`sy`/`sz`) into UrhoX 3D Nodes.
--- Reuses `scratchRot` Quaternion userdata to avoid per-entity C++ userdata GC.
function Bridge3D:syncTransforms(world, posStoreName)
    local pos = world:getSoA(posStoreName or "pos")
    if not pos then
        return
    end
    local ids = pos.dense
    local px, py, pz = pos.x, pos.y, pos.z
    local yaw = pos.yaw
    local sx, sy, sz = pos.sx, pos.sy, pos.sz
    local boundNodes = self.boundNodes
    local boundIds = self.boundIds
    local v = self.scratchPos
    local q = self.scratchRot
    local s = self.scratchScale

    for i = 1, pos.count do
        local id = ids[i]
        local slot = id & INDEX_MASK
        local node = boundNodes[slot]
        if node and boundIds[slot] == id then
            if v then
                v.x = px[i]
                v.y = py[i]
                v.z = pz and pz[i] or 0.0
                node:SetPosition(v)
            end
            if yaw and q and q.FromEulerAngles then
                q:FromEulerAngles(0.0, yaw[i], 0.0)
                node:SetRotation(q)
            end
            if sx and s and node.SetScale then
                local vx = sx[i]
                s.x = vx
                s.y = sy and sy[i] or vx
                s.z = sz and sz[i] or vx
                node:SetScale(s)
            end
        end
    end
end

return Bridge3D
