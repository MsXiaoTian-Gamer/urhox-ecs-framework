--- Pure-Data ECS World Snapshot Serializer (UrhoX cjson Compatible, Lua 5.4)
--- Exports selected SoA and SparseSet stores into dense 1-based arrays (zero sparse holes,
--- zero large numeric map keys that lose precision under RapidJSON %g formatting) and restores
--- entities with automatic ID remapping.
---
--- Usage:
---   local snap, idMap = ECS.Snapshot.export(world, { soa = { "pos", "hp" }, stores = { "tag_enemy" } })
---   snap.playerIdx = idMap[playerId]
---   local jsonStr = cjson.encode(snap)  -- UrhoX built-in global cjson
---
---   local okDecode, decoded = pcall(cjson.decode, jsonStr)
---   if okDecode and type(decoded) == "table" then
---       local okImport, logicalToId = pcall(ECS.Snapshot.import, world, decoded)
---       if okImport then
---           playerId = logicalToId[decoded.playerIdx]
---       end
---   end

local Snapshot = {}

Snapshot.FORMAT_VERSION = 1

local function resolveNames(list, fallbackList)
    if list then
        return list
    end
    local names = {}
    for i = 1, #fallbackList do
        names[i] = fallbackList[i].name
    end
    return names
end

--- Export pure gameplay data from `world` into a JSON-safe table.
--- Never include render handles or UrhoX userdata stores in `opts.stores`.
--- @param world table ECS.World instance
--- @param opts table|nil { soa?: string[], stores?: string[] }
--- @return table snapshotData, table idToLogical (packedEntityId -> 1..N logical index)
function Snapshot.export(world, opts)
    opts = opts or {}
    local soaNames = resolveNames(opts.soa, world.soaList)
    local storeNames = resolveNames(opts.stores, world.storeList)

    -- Collect all live entity IDs present in the exported stores (or all live entities if full export).
    local idToLogical = {}
    local logicalCount = 0

    local function intern(entityId)
        local lid = idToLogical[entityId]
        if not lid then
            logicalCount = logicalCount + 1
            lid = logicalCount
            idToLogical[entityId] = lid
        end
        return lid
    end

    local exportedSoA = {}
    for s = 1, #soaNames do
        local name = soaNames[s]
        local store = world:getSoA(name)
        if store and store.count > 0 then
            local count = store.count
            local fc = store.fieldCount
            local fieldsCopy = {}
            local values = {}
            for f = 1, fc do
                fieldsCopy[f] = store.fields[f]
                values[f] = {}
            end
            local entities = {}
            local dense = store.dense
            for i = 1, count do
                entities[i] = intern(dense[i])
                for f = 1, fc do
                    values[f][i] = store[fieldsCopy[f]][i]
                end
            end
            exportedSoA[#exportedSoA + 1] = {
                name = name,
                fields = fieldsCopy,
                entities = entities,
                values = values,
            }
        end
    end

    local exportedStores = {}
    for s = 1, #storeNames do
        local name = storeNames[s]
        local store = world:getStore(name)
        if store and store.count > 0 then
            local count = store.count
            local entities = {}
            local dataArr = {}
            local dense = store.dense
            local data = store.data
            for i = 1, count do
                entities[i] = intern(dense[i])
                dataArr[i] = data[i]
            end
            exportedStores[#exportedStores + 1] = {
                name = name,
                entities = entities,
                data = dataArr,
            }
        end
    end

    local snapshot = {
        version = Snapshot.FORMAT_VERSION,
        entityCount = logicalCount,
        soa = exportedSoA,
        stores = exportedStores,
    }
    return snapshot, idToLogical
end

--- Import a previously exported snapshot table into `world`.
--- Clears existing entities by default (`opts.append = true` keeps existing entities).
--- @param world table ECS.World instance
--- @param snapshot table Decoded snapshot table
--- @param opts table|nil { append?: boolean, strict?: boolean }
--- @return table logicalToId (1..N logical index -> new packedEntityId)
function Snapshot.import(world, snapshot, opts)
    opts = opts or {}
    if type(snapshot) ~= "table" or snapshot.version ~= Snapshot.FORMAT_VERSION then
        error("ECS Snapshot.import: unsupported or invalid snapshot version")
    end

    if not opts.append then
        world:clearEntities()
    end

    local entityCount = snapshot.entityCount or 0
    local logicalToId = {}
    for i = 1, entityCount do
        logicalToId[i] = world:spawn()
    end

    local soaEntries = snapshot.soa
    if type(soaEntries) == "table" then
        for s = 1, #soaEntries do
            local entry = soaEntries[s]
            local store = world:getSoA(entry.name)
            if not store then
                if opts.strict then
                    error("ECS Snapshot.import: unregistered SoA store '" .. tostring(entry.name) .. "'")
                end
            else
                local entities = entry.entities
                local values = entry.values
                local entryFields = entry.fields
                local fc = store.fieldCount

                -- Map by field name when entry.fields is present so schema additions/reordering stay safe.
                local colByIndex = {}
                if type(entryFields) == "table" then
                    local byName = {}
                    for k = 1, #entryFields do
                        byName[entryFields[k]] = values[k]
                    end
                    for f = 1, fc do
                        colByIndex[f] = byName[store.fields[f]]
                    end
                else
                    for f = 1, fc do
                        colByIndex[f] = values[f]
                    end
                end

                local v1 = colByIndex[1]
                local v2 = colByIndex[2]
                local v3 = colByIndex[3]
                local v4 = colByIndex[4]
                local v5 = colByIndex[5]
                local v6 = colByIndex[6]
                local v7 = colByIndex[7]
                local v8 = colByIndex[8]
                for i = 1, #entities do
                    local eid = logicalToId[entities[i]]
                    if eid then
                        world:setSoA(
                            entry.name,
                            eid,
                            v1 and v1[i] or nil,
                            v2 and v2[i] or nil,
                            v3 and v3[i] or nil,
                            v4 and v4[i] or nil,
                            v5 and v5[i] or nil,
                            v6 and v6[i] or nil,
                            v7 and v7[i] or nil,
                            v8 and v8[i] or nil
                        )
                    end
                end
            end
        end
    end

    local storeEntries = snapshot.stores
    if type(storeEntries) == "table" then
        for s = 1, #storeEntries do
            local entry = storeEntries[s]
            local store = world:getStore(entry.name)
            if not store then
                if opts.strict then
                    error("ECS Snapshot.import: unregistered SparseSet store '" .. tostring(entry.name) .. "'")
                end
            else
                local entities = entry.entities
                local dataArr = entry.data
                for i = 1, #entities do
                    local eid = logicalToId[entities[i]]
                    if eid then
                        world:setComponent(entry.name, eid, dataArr[i])
                    end
                end
            end
        end
    end

    return logicalToId
end

--- Encode a world snapshot directly to a JSON string using UrhoX's built-in global `cjson` (or custom `jsonLib`).
function Snapshot.encodeJSON(world, opts, jsonLib)
    local lib = jsonLib or _G.cjson
    if not lib or not lib.encode then
        error("ECS Snapshot.encodeJSON: cjson global not available (pass a custom jsonLib)")
    end
    local snap, idMap = Snapshot.export(world, opts)
    return lib.encode(snap), idMap
end

--- Safely decode a JSON snapshot string and import it into `world`.
--- Returns `logicalToId, nil` on success or `nil, errMsg` on failure.
function Snapshot.decodeJSON(world, jsonStr, opts, jsonLib)
    local lib = jsonLib or _G.cjson
    if not lib or not lib.decode then
        return nil, "cjson global not available"
    end
    local ok, decoded = pcall(lib.decode, jsonStr)
    if not ok then
        return nil, tostring(decoded)
    end
    local okImport, result = pcall(Snapshot.import, world, decoded, opts)
    if not okImport then
        return nil, tostring(result)
    end
    return result, nil
end

return Snapshot
