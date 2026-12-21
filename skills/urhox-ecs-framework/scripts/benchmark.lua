--- UrhoX ECS Performance Benchmark (Lua 5.4)
--- Run with: lua5.4 skills/urhox-ecs-framework/scripts/benchmark.lua
--- Or require/dofile inside an UrhoX startup hook.

package.path = "./skills/urhox-ecs-framework/assets/?.lua;./assets/?.lua;./scripts/?.lua;" .. package.path

local ECS = require("ecs.init")

local ENTITY_COUNT = 5000
local FRAMES = 120
local DT = 1.0 / 60.0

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
        world:setSoA("pos", e, (i % 100) * 12.0, math.floor(i / 100) * 12.0)
        world:setSoA("vel", e, math.cos(angle) * 120.0, math.sin(angle) * 120.0)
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

    print("=== UrhoX ECS Benchmark ===")
    print(string.format("Entities:        %d", ENTITY_COUNT))
    print(string.format("Spawn time:      %.2f ms", spawnMs))
    print(string.format("Avg frame time:  %.3f ms (%.1f FPS budget)", avgFrameMs, 1000.0 / math.max(avgFrameMs, 0.001)))
    print(string.format("Steady GC delta: %.3f KB/frame", kbPerFrame))
    print(string.format("Neighbor hits:   %d", totalNeighbors))
end

runBenchmark()
