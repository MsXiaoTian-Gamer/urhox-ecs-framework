--- UrhoX 3D LOCAL Node Pool Bridge
--- Pools LOCAL UrhoX 3D Nodes + StaticModels and syncs SoA transforms with zero Vector3 GC.

local Bridge3D = {}
Bridge3D.__index = Bridge3D

local INDEX_MASK = 0xFFFFFF

--- Create a 3D Node Pool Bridge.
--- @param opts table { scene = urhoxScene, factories = { [key] = fn(scene) -> node } }
function Bridge3D.new(opts)
    opts = opts or {}
    local scratchPos = nil
    local scratchRot = nil
    if Vector3 then
        scratchPos = Vector3(0, 0, 0)
    end
    if Quaternion then
        scratchRot = Quaternion(0, 0, 0)
    end

    return setmetatable({
        scene = opts.scene,
        factories = opts.factories or {},
        pools = {},         -- prefabKey -> { n = count, [1..n] = node }
        boundNodes = {},    -- entityIndex -> node
        boundKeys = {},     -- entityIndex -> prefabKey
        scratchPos = scratchPos,
        scratchRot = scratchRot,
    }, Bridge3D)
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
        if node and node.SetEnabled then
            node:SetEnabled(false)
        end
        pool.n = pool.n + 1
        pool[pool.n] = node
    end
end

--- Bind a pooled 3D node to an ECS entity.
function Bridge3D:acquireNode(entityId, prefabKey)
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
            error("Bridge3D: unregistered prefabKey " .. tostring(prefabKey))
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

--- Return an entity's 3D node back to the pool (wire to world:onDestroy).
function Bridge3D:release(entityId)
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

--- Batch-sync SoA 3D transforms (`x`, `y`, `z`, optional `yaw`) into UrhoX 3D Nodes.
--- Reuses module-level `scratchPos` / `scratchRot` to avoid C++ userdata allocation per entity.
function Bridge3D:syncTransforms(world, posStoreName)
    local pos = world:getSoA(posStoreName or "pos")
    if not pos then
        return
    end
    local ids = pos.dense
    local px, py, pz = pos.x, pos.y, pos.z
    local yaw = pos.yaw
    local boundNodes = self.boundNodes
    local v = self.scratchPos
    local q = self.scratchRot

    for i = 1, pos.count do
        local node = boundNodes[ids[i] & INDEX_MASK]
        if node then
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
        end
    end
end

return Bridge3D
