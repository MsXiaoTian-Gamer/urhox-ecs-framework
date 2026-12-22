--- Zero-GC 2D Uniform Grid Spatial Hash (Lua 5.4)
--- Uses integer cell keys (zero string concatenation) and reusable bucket arrays.

local SpatialHash = {}
SpatialHash.__index = SpatialHash

local math_floor = math.floor

-- Pack signed 31-bit cell coordinates into a single Lua 5.4 64-bit integer.
-- Safe range per axis: [-1,073,741,824 .. +1,073,741,823] cells with zero collision.
local COORD_MASK = 0x7FFFFFFF

local function cellKey(cx, cy)
    return ((cx & COORD_MASK) << 31) | (cy & COORD_MASK)
end

--- Create a new 2D SpatialHash.
--- @param cellSize number Recommended: 2x to 4x average entity diameter.
function SpatialHash.new(cellSize)
    local self = setmetatable({}, SpatialHash)
    self:_init(cellSize)
    return self
end

function SpatialHash:_init(cellSize)
    local size = cellSize or 64.0
    self.cellSize = size
    self.invCellSize = 1.0 / size
    self.buckets = {}       -- cellKey -> { n = count, [1..n] = entityId }
    self.activeKeys = {}    -- flat list of cellKeys touched this frame
    self.activeCount = 0
end

--- Clear all buckets in O(activeCells) with zero table allocations.
function SpatialHash:clear()
    local buckets = self.buckets
    local activeKeys = self.activeKeys
    for i = 1, self.activeCount do
        local key = activeKeys[i]
        buckets[key].n = 0
        activeKeys[i] = nil
    end
    self.activeCount = 0
end

--- Insert a point entity into its grid cell.
function SpatialHash:insert(entityId, x, y)
    local inv = self.invCellSize
    local cx = math_floor(x * inv)
    local cy = math_floor(y * inv)
    local key = cellKey(cx, cy)

    local bucket = self.buckets[key]
    if not bucket then
        bucket = { n = 0 }
        self.buckets[key] = bucket
    end

    if bucket.n == 0 then
        self.activeCount = self.activeCount + 1
        self.activeKeys[self.activeCount] = key
    end

    local n = bucket.n + 1
    bucket.n = n
    bucket[n] = entityId
end

--- Drop empty cached bucket tables to reclaim memory between waves/stages.
function SpatialHash:shrink()
    local buckets = self.buckets
    local removed = 0
    for key, bucket in pairs(buckets) do
        if bucket.n == 0 then
            buckets[key] = nil
            removed = removed + 1
        end
    end
    return removed
end

--- Return diagnostic stats for tuning cellSize: activeCells, cachedBuckets, maxBucketSize.
function SpatialHash:stats()
    local buckets = self.buckets
    local cached = 0
    local active = self.activeCount
    local maxBucket = 0
    for _, bucket in pairs(buckets) do
        cached = cached + 1
        if bucket.n > maxBucket then
            maxBucket = bucket.n
        end
    end
    return active, cached, maxBucket
end
--- Query all candidate entity IDs within the AABB covering (x, y, radius).
--- Writes results into caller-provided `outIds` table starting at index 1 (zero GC).
--- Returns the number of candidate entity IDs written.
function SpatialHash:queryRadius(x, y, radius, outIds)
    local inv = self.invCellSize
    local minX = math_floor((x - radius) * inv)
    local maxX = math_floor((x + radius) * inv)
    local minY = math_floor((y - radius) * inv)
    local maxY = math_floor((y + radius) * inv)

    local buckets = self.buckets
    local outCount = 0

    for cx = minX, maxX do
        local rowBase = (cx & COORD_MASK) << 31
        for cy = minY, maxY do
            local bucket = buckets[rowBase | (cy & COORD_MASK)]
            if bucket and bucket.n > 0 then
                local bn = bucket.n
                for i = 1, bn do
                    outCount = outCount + 1
                    outIds[outCount] = bucket[i]
                end
            end
        end
    end

    return outCount
end

--- Query all candidate entity IDs inside an explicit AABB.
function SpatialHash:queryAABB(minWorldX, minWorldY, maxWorldX, maxWorldY, outIds)
    local inv = self.invCellSize
    local minX = math_floor(minWorldX * inv)
    local maxX = math_floor(maxWorldX * inv)
    local minY = math_floor(minWorldY * inv)
    local maxY = math_floor(maxWorldY * inv)

    local buckets = self.buckets
    local outCount = 0

    for cx = minX, maxX do
        local rowBase = (cx & COORD_MASK) << 31
        for cy = minY, maxY do
            local bucket = buckets[rowBase | (cy & COORD_MASK)]
            if bucket and bucket.n > 0 then
                local bn = bucket.n
                for i = 1, bn do
                    outCount = outCount + 1
                    outIds[outCount] = bucket[i]
                end
            end
        end
    end

    return outCount
end

--- Exact circle query with broad-phase grid lookup + squared-distance narrow-phase filter.
--- Generation-checked against `posStore` (`posStore.dense[pi] == id`).
--- Writes matching live entity IDs into caller-provided `outIds` starting at index 1 (zero GC).
function SpatialHash:queryCircleExact(x, y, radius, posStore, outIds)
    local inv = self.invCellSize
    local minX = math_floor((x - radius) * inv)
    local maxX = math_floor((x + radius) * inv)
    local minY = math_floor((y - radius) * inv)
    local maxY = math_floor((y + radius) * inv)
    local radSq = radius * radius

    local buckets = self.buckets
    local pSparse = posStore.sparse
    local pDense = posStore.dense
    local px, py = posStore.x, posStore.y
    local outCount = 0

    for cx = minX, maxX do
        local rowBase = (cx & COORD_MASK) << 31
        for cy = minY, maxY do
            local bucket = buckets[rowBase | (cy & COORD_MASK)]
            if bucket and bucket.n > 0 then
                local bn = bucket.n
                for i = 1, bn do
                    local id = bucket[i]
                    local pi = pSparse[id & 0xFFFFFF]
                    if pi and pDense[pi] == id then
                        local dx = px[pi] - x
                        local dy = py[pi] - y
                        if (dx * dx + dy * dy) <= radSq then
                            outCount = outCount + 1
                            outIds[outCount] = id
                        end
                    end
                end
            end
        end
    end

    return outCount
end

--- Find the nearest live entity within `maxRadius` (ideal for auto-aim, towers, RTS aggro).
--- Optional `filterFn(entityId)` returns true/truthy to accept a candidate (pass a module-level function to avoid GC).
--- Returns `bestEntityId, bestDistSq` (or `nil, nil` if none found).
function SpatialHash:queryNearest(x, y, maxRadius, posStore, filterFn)
    local inv = self.invCellSize
    local minX = math_floor((x - maxRadius) * inv)
    local maxX = math_floor((x + maxRadius) * inv)
    local minY = math_floor((y - maxRadius) * inv)
    local maxY = math_floor((y + maxRadius) * inv)
    local bestDistSq = maxRadius * maxRadius
    local bestId = nil

    local buckets = self.buckets
    local pSparse = posStore.sparse
    local pDense = posStore.dense
    local px, py = posStore.x, posStore.y

    for cx = minX, maxX do
        local rowBase = (cx & COORD_MASK) << 31
        for cy = minY, maxY do
            local bucket = buckets[rowBase | (cy & COORD_MASK)]
            if bucket and bucket.n > 0 then
                local bn = bucket.n
                for i = 1, bn do
                    local id = bucket[i]
                    local pi = pSparse[id & 0xFFFFFF]
                    if pi and pDense[pi] == id then
                        local dx = px[pi] - x
                        local dy = py[pi] - y
                        local dSq = dx * dx + dy * dy
                        if dSq <= bestDistSq and (not filterFn or filterFn(id)) then
                            bestDistSq = dSq
                            bestId = id
                        end
                    end
                end
            end
        end
    end

    if bestId then
        return bestId, bestDistSq
    end
    return nil, nil
end

return SpatialHash
