--- UrhoX 3D LOCAL Node Pool & StaticModelGroup GPU-Instancing Bridge
--- Pools LOCAL UrhoX 3D Nodes (individual StaticModel prefabs or StaticModelGroup GPU instances)
--- and syncs SoA transforms (with optional fixed-timestep interpolation & 3-axis Euler rotation)
--- while reusing Quaternion userdata.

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
    self.instancedGroups = {} -- prefabKey -> StaticModelGroup component (GPU instancing)
    self.pools = {}           -- prefabKey -> { n = count, [1..n] = node }
    self.boundNodes = {}      -- entityIndex -> node
    self.boundIds = {}        -- entityIndex -> packed entityId (stale-reference guard)
    self.boundKeys = {}       -- entityIndex -> prefabKey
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
    self.instancedGroups[prefabKey] = nil
    if not self.pools[prefabKey] then
        self.pools[prefabKey] = { n = 0 }
    end
end

--- Register a UrhoX `StaticModelGroup` for GPU-instanced 3D swarms (500..3,000+ identical meshes).
--- Each instance only allocates an empty transform-only `LOCAL` Node and attaches via `AddInstanceNode`.
--- Example:
---   local groupNode = scene:CreateChild("MinionGroup", LOCAL)
---   local group = groupNode:CreateComponent("StaticModelGroup", LOCAL)
---   group:SetModel(cache:GetResource("Model", "Models/Box.mdl"))
---   group:SetMaterial(cache:GetResource("Material", "Materials/Stone.xml"))
---   bridge3d:registerInstancedGroup("minion", group)
--- @param prefabKey string
--- @param staticModelGroup table UrhoX StaticModelGroup component (supports AddInstanceNode/RemoveInstanceNode)
--- @param nodeFactoryFn function|nil Optional factory(scene) -> empty LOCAL node (defaults to scene:CreateChild("", LOCAL))
function Bridge3D:registerInstancedGroup(prefabKey, staticModelGroup, nodeFactoryFn)
    if not staticModelGroup then
        error("Bridge3D:registerInstancedGroup requires a StaticModelGroup component")
    end
    self.instancedGroups[prefabKey] = staticModelGroup
    self.factories[prefabKey] = nodeFactoryFn or function(scene)
        return scene:CreateChild("", LOCAL)
    end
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
    local group = self.instancedGroups[prefabKey]
    if group and group.AddInstanceNode then
        group:AddInstanceNode(node)
    end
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

    local group = self.instancedGroups[key]
    if group and group.RemoveInstanceNode then
        group:RemoveInstanceNode(node)
    end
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
    local instancedGroups = self.instancedGroups
    local released = 0

    for idx, node in pairs(boundNodes) do
        local key = boundKeys[idx]
        boundNodes[idx] = nil
        boundIds[idx] = nil
        boundKeys[idx] = nil
        local group = instancedGroups[key]
        if group and group.RemoveInstanceNode then
            group:RemoveInstanceNode(node)
        end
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

--- Batch-sync SoA 3D transforms into UrhoX 3D Nodes (respects World's 8-field SoA limit).
--- Single-store layouts (<= 8 fields per SoA store), e.g.:
---   * `{ "x", "y", "z", "pitch", "yaw", "roll", "sx" }` (3-axis rotation + uniform scale, 7 fields)
---   * `{ "x", "y", "z", "yaw", "sx", "sy", "sz" }` (yaw + non-uniform 3-axis scale, 7 fields)
--- Full 9-component layout (3-axis rotation + non-uniform 3-axis scale): split across two SoA stores,
--- e.g. `pos = { "x", "y", "z", "pitch", "yaw", "roll" }` and `scale = { "sx", "sy", "sz" }`, and pass
--- `scaleStoreName = "scale"` as the 4th argument.
--- Reuses `scratchRot` Quaternion userdata to avoid per-entity C++ userdata GC.
--- Optional `prevPosStoreName` enables fixed-timestep interpolation via `world:getAlpha()`.
function Bridge3D:syncTransforms(world, posStoreName, prevPosStoreName, scaleStoreName)
    local pos = world:getSoA(posStoreName or "pos")
    if not pos then
        return
    end
    local ids = pos.dense
    local px, py, pz = pos.x, pos.y, pos.z
    local pitch, yaw, roll = pos.pitch, pos.yaw, pos.roll
    local hasRot = (pitch ~= nil) or (yaw ~= nil) or (roll ~= nil)
    local inlineSx, inlineSy, inlineSz = pos.sx, pos.sy, pos.sz
    local boundNodes = self.boundNodes
    local boundIds = self.boundIds
    local v = self.scratchPos
    local q = self.scratchRot
    local s = self.scratchScale

    local prev = prevPosStoreName and world:getSoA(prevPosStoreName) or nil
    local prevSparse = prev and prev.sparse or nil
    local prevDense = prev and prev.dense or nil
    local prevX = prev and prev.x or nil
    local prevY = prev and prev.y or nil
    local prevZ = prev and prev.z or nil
    local alpha = prev and world:getAlpha() or 1.0
    local invAlpha = 1.0 - alpha

    local scStore = scaleStoreName and world:getSoA(scaleStoreName) or nil
    local scSparse = scStore and scStore.sparse or nil
    local scDense = scStore and scStore.dense or nil
    local scX = scStore and scStore.sx or nil
    local scY = scStore and scStore.sy or nil
    local scZ = scStore and scStore.sz or nil

    for i = 1, pos.count do
        local id = ids[i]
        local slot = id & INDEX_MASK
        local node = boundNodes[slot]
        if node and boundIds[slot] == id then
            if v then
                local x = px[i] or 0.0
                local y = py[i] or 0.0
                local z = (pz and pz[i]) or 0.0
                if prev then
                    local ppi = prevSparse[slot]
                    if ppi and prevDense[ppi] == id then
                        x = (prevX[ppi] or x) * invAlpha + x * alpha
                        y = (prevY[ppi] or y) * invAlpha + y * alpha
                        if prevZ then
                            z = (prevZ[ppi] or z) * invAlpha + z * alpha
                        end
                    end
                end
                v.x = x
                v.y = y
                v.z = z
                node:SetPosition(v)
            end
            if hasRot and q and q.FromEulerAngles then
                q:FromEulerAngles(
                    (pitch and pitch[i]) or 0.0,
                    (yaw and yaw[i]) or 0.0,
                    (roll and roll[i]) or 0.0
                )
                node:SetRotation(q)
            end
            if s and node.SetScale then
                if scStore and scX then
                    local sci = scSparse[slot]
                    if sci and scDense[sci] == id then
                        local vx = scX[sci]
                        if vx ~= nil then
                            s.x = vx
                            s.y = (scY and scY[sci] ~= nil) and scY[sci] or vx
                            s.z = (scZ and scZ[sci] ~= nil) and scZ[sci] or vx
                            node:SetScale(s)
                        end
                    end
                elseif inlineSx then
                    local vx = inlineSx[i]
                    if vx ~= nil then
                        s.x = vx
                        s.y = (inlineSy and inlineSy[i] ~= nil) and inlineSy[i] or vx
                        s.z = (inlineSz and inlineSz[i] ~= nil) and inlineSz[i] or vx
                        node:SetScale(s)
                    end
                end
            end
        end
    end
end

return Bridge3D
