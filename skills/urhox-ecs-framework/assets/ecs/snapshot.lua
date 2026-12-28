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

local math_huge = math.huge
local math_floor = math.floor

local function isFiniteNumber(n)
    return type(n) == "number" and n == n and n ~= math_huge and n ~= -math_huge
end

local function isNonNegInt(n)
    return isFiniteNumber(n) and n >= 0 and n == math_floor(n)
end

local function isValidLogicalId(n, entityCount)
    return isFiniteNumber(n) and n >= 1 and n <= entityCount and n == math_floor(n)
end

local function isDenseArray(t)
    local n = #t
    local count = 0
    for k in pairs(t) do
        count = count + 1
        if type(k) ~= "number" or k < 1 or k > n or k ~= math_floor(k) then
            return false
        end
    end
    return count == n
end

--- Pre-flight validation of a decoded snapshot BEFORE mutating `world`.
--- Validates version, capacity, dense entity indices, and finite numeric values in every SoA column
--- (plus default values) so a corrupted snapshot never clears or partially mutates the active run.
--- Returns `true, nil` if valid, or `false, errMsg` if malformed.
function Snapshot.validate(world, snapshot, opts)
    opts = opts or {}
    if type(snapshot) ~= "table" or snapshot.version ~= Snapshot.FORMAT_VERSION then
        return false, "ECS Snapshot.import: unsupported or invalid snapshot version"
    end

    local defaultMissing = (opts.defaultMissingSoAValue ~= nil) and opts.defaultMissingSoAValue or 0.0
    if not isFiniteNumber(defaultMissing) then
        return false, "ECS Snapshot.import: opts.defaultMissingSoAValue must be a finite number"
    end
    local allDefaults = opts.soaDefaults
    if allDefaults ~= nil and type(allDefaults) ~= "table" then
        return false, "ECS Snapshot.import: opts.soaDefaults must be a table"
    end

    local entityCount = snapshot.entityCount
    if entityCount == nil then
        entityCount = 0
    end
    if not isNonNegInt(entityCount) then
        return false, "ECS Snapshot.import: invalid entityCount"
    end
    local neededSlots = opts.append and (world:getAliveCount() + entityCount) or entityCount
    if neededSlots > world.maxEntities then
        return false, "ECS Snapshot.import: entityCount exceeds world.maxEntities"
    end

    local soaEntries = snapshot.soa
    if soaEntries ~= nil then
        if type(soaEntries) ~= "table" or not isDenseArray(soaEntries) then
            return false, "ECS Snapshot.import: snapshot.soa must be a dense array"
        end
        for s = 1, #soaEntries do
            local entry = soaEntries[s]
            if type(entry) ~= "table" or type(entry.name) ~= "string" then
                return false, "ECS Snapshot.import: malformed SoA entry at index " .. tostring(s)
            end
            local store = world:getSoA(entry.name)
            if not store and opts.strict then
                return false, "ECS Snapshot.import: unregistered SoA store '" .. entry.name .. "'"
            end
            if type(entry.entities) ~= "table" or not isDenseArray(entry.entities) or type(entry.values) ~= "table" then
                return false, "ECS Snapshot.import: SoA entry '" .. entry.name .. "' missing valid entities/values tables"
            end
            local entities = entry.entities
            local rowCount = #entities
            for i = 1, rowCount do
                if not isValidLogicalId(entities[i], entityCount) then
                    return false, "ECS Snapshot.import: SoA entry '" .. entry.name .. "' has out-of-range logical entity index"
                end
            end

            local storeDefaults = allDefaults and allDefaults[entry.name] or nil
            if storeDefaults ~= nil and type(storeDefaults) ~= "table" then
                return false, "ECS Snapshot.import: opts.soaDefaults['" .. entry.name .. "'] must be a table"
            end
            if store and storeDefaults then
                for f = 1, store.fieldCount do
                    local dv = storeDefaults[store.fields[f]]
                    if dv ~= nil and not isFiniteNumber(dv) then
                        return false, "ECS Snapshot.import: non-numeric default for '" .. entry.name .. "." .. store.fields[f] .. "'"
                    end
                end
            end

            if entry.fields ~= nil then
                if type(entry.fields) ~= "table" or not isDenseArray(entry.fields) then
                    return false, "ECS Snapshot.import: SoA entry '" .. entry.name .. "' fields must be a dense array"
                end
                for f = 1, #entry.fields do
                    local fname = entry.fields[f]
                    if type(fname) ~= "string" then
                        return false, "ECS Snapshot.import: SoA entry '" .. entry.name .. "' has non-string field name"
                    end
                    local col = entry.values[f]
                    if type(col) ~= "table" then
                        return false, "ECS Snapshot.import: SoA entry '" .. entry.name .. "' column '" .. fname .. "' must be a table"
                    end
                    for i = 1, rowCount do
                        if not isFiniteNumber(col[i]) then
                            return false, "ECS Snapshot.import: SoA entry '" .. entry.name .. "." .. fname .. "' has non-numeric or missing value at row " .. tostring(i)
                        end
                    end
                end
            elseif store then
                for f = 1, store.fieldCount do
                    local col = entry.values[f]
                    if col ~= nil then
                        if type(col) ~= "table" then
                            return false, "ECS Snapshot.import: SoA entry '" .. entry.name .. "' column " .. tostring(f) .. " must be a table"
                        end
                        for i = 1, rowCount do
                            if not isFiniteNumber(col[i]) then
                                return false, "ECS Snapshot.import: SoA entry '" .. entry.name .. "' column " .. tostring(f) .. " has non-numeric or missing value at row " .. tostring(i)
                            end
                        end
                    end
                end
            end
        end
    end

    local storeEntries = snapshot.stores
    if storeEntries ~= nil then
        if type(storeEntries) ~= "table" or not isDenseArray(storeEntries) then
            return false, "ECS Snapshot.import: snapshot.stores must be a dense array"
        end
        for s = 1, #storeEntries do
            local entry = storeEntries[s]
            if type(entry) ~= "table" or type(entry.name) ~= "string" then
                return false, "ECS Snapshot.import: malformed store entry at index " .. tostring(s)
            end
            local store = world:getStore(entry.name)
            if not store and opts.strict then
                return false, "ECS Snapshot.import: unregistered SparseSet store '" .. entry.name .. "'"
            end
            if type(entry.entities) ~= "table" or not isDenseArray(entry.entities) or type(entry.data) ~= "table" then
                return false, "ECS Snapshot.import: store entry '" .. entry.name .. "' missing valid entities/data tables"
            end
            local entities = entry.entities
            local dataArr = entry.data
            for i = 1, #entities do
                if not isValidLogicalId(entities[i], entityCount) then
                    return false, "ECS Snapshot.import: store entry '" .. entry.name .. "' has out-of-range logical entity index"
                end
                if dataArr[i] == nil then
                    return false, "ECS Snapshot.import: store entry '" .. entry.name .. "' has nil data at row " .. tostring(i)
                end
            end
        end
    end

    return true, nil
end

--- Import a previously exported snapshot table into `world` atomically.
--- Runs full structural pre-validation (`Snapshot.validate`) BEFORE clearing existing entities,
--- so a corrupted snapshot never wipes the current live game.
--- Clears existing entities by default (`opts.append = true` keeps existing entities).
--- Newly added SoA fields missing from an older snapshot are filled with `opts.soaDefaults[storeName][fieldName]`
--- or `opts.defaultMissingSoAValue` (defaults to `0.0`) so numeric SoA arrays never contain `nil` holes.
--- @param world table ECS.World instance
--- @param snapshot table Decoded snapshot table
--- @param opts table|nil { append?: boolean, strict?: boolean, soaDefaults?: table, defaultMissingSoAValue?: any }
--- @return table logicalToId (1..N logical index -> new packedEntityId)
function Snapshot.import(world, snapshot, opts)
    opts = opts or {}
    local valid, errMsg = Snapshot.validate(world, snapshot, opts)
    if not valid then
        error(errMsg)
    end

    if not opts.append then
        world:clearEntities()
    end

    local entityCount = snapshot.entityCount or 0
    local logicalToId = {}
    for i = 1, entityCount do
        logicalToId[i] = world:spawn()
    end

    local defaultMissing = (opts.defaultMissingSoAValue ~= nil) and opts.defaultMissingSoAValue or 0.0
    local allDefaults = opts.soaDefaults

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

                -- Precompute per-column defaults for newly added SoA fields missing from old snapshots.
                local storeDefaults = allDefaults and allDefaults[entry.name] or nil
                local defByIndex = {}
                for f = 1, fc do
                    local fname = store.fields[f]
                    if storeDefaults and storeDefaults[fname] ~= nil then
                        defByIndex[f] = storeDefaults[fname]
                    else
                        defByIndex[f] = defaultMissing
                    end
                end

                local v1, d1 = colByIndex[1], defByIndex[1]
                local v2, d2 = colByIndex[2], defByIndex[2]
                local v3, d3 = colByIndex[3], defByIndex[3]
                local v4, d4 = colByIndex[4], defByIndex[4]
                local v5, d5 = colByIndex[5], defByIndex[5]
                local v6, d6 = colByIndex[6], defByIndex[6]
                local v7, d7 = colByIndex[7], defByIndex[7]
                local v8, d8 = colByIndex[8], defByIndex[8]
                for i = 1, #entities do
                    local eid = logicalToId[entities[i]]
                    if eid then
                        local a1 = v1 and v1[i]; if a1 == nil then a1 = d1 end
                        local a2 = v2 and v2[i]; if a2 == nil then a2 = d2 end
                        local a3 = v3 and v3[i]; if a3 == nil then a3 = d3 end
                        local a4 = v4 and v4[i]; if a4 == nil then a4 = d4 end
                        local a5 = v5 and v5[i]; if a5 == nil then a5 = d5 end
                        local a6 = v6 and v6[i]; if a6 == nil then a6 = d6 end
                        local a7 = v7 and v7[i]; if a7 == nil then a7 = d7 end
                        local a8 = v8 and v8[i]; if a8 == nil then a8 = d8 end
                        world:setSoA(entry.name, eid, a1, a2, a3, a4, a5, a6, a7, a8)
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
