--- UrhoX ECS Performance Benchmark (Lua 5.4)
--- Run with: lua5.4 skills/urhox-ecs-framework/scripts/benchmark.lua
--- Or copy into your project scripts folder and call require("benchmark") in an UrhoX startup hook (dofile() is unavailable in UrhoX).

if package and type(package.path) == "string" then
    package.path = "./skills/urhox-ecs-framework/assets/?.lua;./assets/?.lua;./scripts/?.lua;" .. package.path
end

local ECS = require("ecs.init")

local ENTITY_COUNT = 5000
local FRAMES = 120
local CHURN_PER_FRAME = 100
local DT = 1.0 / 60.0

local math_floor = math.floor
local math_cos = math.cos
local math_sin = math.sin
local math_max = math.max

local function runBenchmark()
    collectgarbage("collect")
    if collectgarbage("generational") then
        collectgarbage("generational", 20, 100)
    end

    local world = ECS.World.new({ maxEntities = ENTITY_COUNT + 512 })
    world:registerSoA("pos", { "x", "y" })
    world:registerSoA("vel", { "vx", "vy" })
    world:registerSoA("col", { "r" })

    local grid = ECS.SpatialHash.new(48.0)
    local scratchHits = {}

    -- 1. Spawn benchmark
    local t0 = os.clock()
    for i = 1, ENTITY_COUNT do
        local e = world:spawn()
        local angle = (i * 0.6180339) * 6.2831853
        world:setSoA("pos", e, (i % 100) * 12.0, math_floor(i / 100) * 12.0)
        world:setSoA("vel", e, math_cos(angle) * 120.0, math_sin(angle) * 120.0)
        world:setSoA("col", e, 10.0)
    end
    local spawnMs = (os.clock() - t0) * 1000.0

    -- 2. Register movement + spatial hash collision systems
    world:addSystem("fixed_update", function(w, dt)
        local pos = w:getSoA("pos")
        local vel = w:getSoA("vel")
        local ids = vel.dense
        local px, py = pos.x, pos.y
        local vx, vy = vel.vx, vel.vy
        local pSparse = pos.sparse
        for i = 1, vel.count do
            local pi = pSparse[ids[i] & 0xFFFFFF]
            if pi then
                local nx = px[pi] + vx[i] * dt
                local ny = py[pi] + vy[i] * dt
                if nx < 0 or nx > 1200 then vx[i] = -vx[i] end
                if ny < 0 or ny > 1200 then vy[i] = -vy[i] end
                px[pi] = nx
                py[pi] = ny
            end
        end
    end, 10)

    local totalNeighbors = 0
    world:addSystem("collision", function(w)
        grid:clear()
        local pos = w:getSoA("pos")
        local ids = pos.dense
        local px, py = pos.x, pos.y
        local n = pos.count
        for i = 1, n do
            grid:insert(ids[i], px[i], py[i])
        end
        -- Sample 200 queries per frame (e.g. player bullets checking enemy hits)
        local sampleCount = n < 200 and n or 200
        for i = 1, sampleCount do
            local found = grid:queryRadius(px[i], py[i], 24.0, scratchHits)
            totalNeighbors = totalNeighbors + found
        end
    end, 20)

    -- Warmup 10 frames so hash buckets stabilize
    for _ = 1, 10 do
        world:step(DT)
    end

    collectgarbage("collect")
    local memBefore = collectgarbage("count")
    local t1 = os.clock()
    for _ = 1, FRAMES do
        world:step(DT)
    end
    local elapsedMs = (os.clock() - t1) * 1000.0
    local memAfter = collectgarbage("count")

    local avgFrameMs = elapsedMs / FRAMES
    local kbPerFrame = (memAfter - memBefore) / FRAMES
    local activeCells, cachedBuckets, maxBucket = grid:stats()

    -- 3. Spawn + destroyDeferred + flush churn benchmark (simulates bullet/enemy turnover)
    collectgarbage("collect")
    local churnMemBefore = collectgarbage("count")
    local t2 = os.clock()
    for f = 1, FRAMES do
        local pos = world:getSoA("pos")
        local ids = pos.dense
        for k = 1, CHURN_PER_FRAME do
            world:destroyDeferred(ids[k])
        end
        world:flush()
        for k = 1, CHURN_PER_FRAME do
            local e = world:spawn()
            local angle = ((f * 13 + k) * 0.6180339) * 6.2831853
            world:setSoA("pos", e, (k % 10) * 100.0, (f % 10) * 100.0)
            world:setSoA("vel", e, math_cos(angle) * 120.0, math_sin(angle) * 120.0)
            world:setSoA("col", e, 10.0)
        end
    end
    local churnElapsedMs = (os.clock() - t2) * 1000.0
    local churnMemAfter = collectgarbage("count")

    -- 4. Timers (1,000 repeating/one-shot) + Auto-aim queryNearest + multi-cell insertCircle benchmark
    local timers = ECS.Timers.new({ maxTimers = 2048 })
    local events = ECS.Events.new({ maxEvents = 4096 })
    timers:bindWorld(world)
    do
        local pos = world:getSoA("pos")
        local ids = pos.dense
        local timerCount = pos.count < 1000 and pos.count or 1000
        for i = 1, timerCount do
            timers:add(ids[i], 1, 0.05 + (i % 10) * 0.01, 0.25, 0)
        end
    end
    collectgarbage("collect")
    local auxMemBefore = collectgarbage("count")
    local t3 = os.clock()
    local timerFiredTotal = 0
    local nearestFound = 0
    for _ = 1, FRAMES do
        timerFiredTotal = timerFiredTotal + timers:step(DT, events)
        events:clear()
        local pos = world:getSoA("pos")
        local px, py = pos.x, pos.y
        local ids = pos.dense
        local sampleCount = pos.count < 200 and pos.count or 200
        for i = 1, sampleCount do
            local best = grid:queryNearest(px[i], py[i], 96.0, pos, nil, ids[i])
            if best then
                nearestFound = nearestFound + 1
            end
        end
    end
    local auxElapsedMs = (os.clock() - t3) * 1000.0
    local auxMemAfter = collectgarbage("count")

    print("=== UrhoX ECS Benchmark (v" .. tostring(ECS.VERSION) .. ") ===")
    print(string.format("Entities:        %d", ENTITY_COUNT))
    print(string.format("Spawn time:      %.2f ms", spawnMs))
    print(string.format("Avg frame time:  %.3f ms (%.1f FPS budget)", avgFrameMs, 1000.0 / math_max(avgFrameMs, 0.001)))
    print(string.format("Steady GC delta: %.3f KB/frame", kbPerFrame))
    print(string.format("Churn (%d/f):   %.3f ms/frame | GC delta %.3f KB/frame", CHURN_PER_FRAME, churnElapsedMs / FRAMES, (churnMemAfter - churnMemBefore) / FRAMES))
    print(string.format("Timers+Aim/f:    %.3f ms/frame | GC delta %.3f KB/frame (fired=%d, aimed=%d)", auxElapsedMs / FRAMES, (auxMemAfter - auxMemBefore) / FRAMES, timerFiredTotal, nearestFound))
    print(string.format("Grid stats:      active=%d cached=%d maxBucket=%d", activeCells, cachedBuckets, maxBucket))
    print(string.format("Neighbor hits:   %d", totalNeighbors))
end

runBenchmark()
