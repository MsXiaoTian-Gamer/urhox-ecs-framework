--- UrhoX 2D Survivors / Bullet-Hell Minimal ECS Example
--- Demonstrates: SoA stores + Zero-GC SpatialHash + Deferred Destroy + NanoVG Batch Bridge

local ECS = require("ecs.init")

local M = {}

local world = ECS.World.new({ maxEntities = 4096, fixedDt = 1.0 / 60.0 })
local enemyGrid = ECS.SpatialHash.new(48.0)
local bridge = ECS.Bridge2D.new({ mode = "nanovg" })

local scratchHits = {}
local math_sqrt = math.sqrt

-- Register hot SoA stores
world:registerSoA("pos",  { "x", "y" })
world:registerSoA("vel",  { "vx", "vy" })
world:registerSoA("hp",   { "cur", "max" })
world:registerSoA("life", { "ttl" })

-- Register sparse tag stores
world:registerStore("tag_enemy")
world:registerStore("tag_bullet")

local playerId = nil

function M.init()
    world:clearEntities()

    playerId = world:spawn()
    world:setSoA("pos", playerId, 360.0, 640.0)
    world:setSoA("vel", playerId, 0.0, 0.0)
    world:setSoA("hp",  playerId, 100, 100)

    -- Spawn 300 enemies around the player
    for i = 1, 300 do
        local e = world:spawn()
        local ang = (i / 300.0) * 6.2831853
        local dist = 220.0 + (i % 5) * 40.0
        world:setSoA("pos", e, 360.0 + math.cos(ang) * dist, 640.0 + math.sin(ang) * dist)
        world:setSoA("vel", e, 0.0, 0.0)
        world:setSoA("hp",  e, 30, 30)
        world:setComponent("tag_enemy", e, true)
    end
end

function M.spawnBullet(x, y, vx, vy)
    local b = world:spawn()
    world:setSoA("pos",  b, x, y)
    world:setSoA("vel",  b, vx, vy)
    world:setSoA("life", b, 1.5)
    world:setComponent("tag_bullet", b, true)
    return b
end

-- System 1: Enemy steering toward player
world:addSystem("fixed_update", function(w, _dt)
    if not w:isAlive(playerId) then
        return
    end
    local pos = w:getSoA("pos")
    local vel = w:getSoA("vel")
    local enemies = w:getStore("tag_enemy")

    local pIdx = pos.sparse[playerId & 0xFFFFFF]
    local targetX, targetY = pos.x[pIdx], pos.y[pIdx]

    local eIds = enemies.dense
    local pSparse = pos.sparse
    local vSparse = vel.sparse
    local px, py = pos.x, pos.y
    local vx, vy = vel.vx, vel.vy

    for i = 1, enemies.count do
        local slot = eIds[i] & 0xFFFFFF
        local pi = pSparse[slot]
        local vi = vSparse[slot]
        if pi and vi then
            local dx = targetX - px[pi]
            local dy = targetY - py[pi]
            local lenSq = dx * dx + dy * dy
            if lenSq > 1.0 then
                local invLen = 65.0 / math_sqrt(lenSq)
                vx[vi] = dx * invLen
                vy[vi] = dy * invLen
            end
        end
    end
end, 10)

-- System 2: Integrate velocity & tick bullet lifetimes
world:addSystem("fixed_update", function(w, dt)
    local pos = w:getSoA("pos")
    local vel = w:getSoA("vel")
    local ids = vel.dense
    local pSparse = pos.sparse
    local px, py = pos.x, pos.y
    local vx, vy = vel.vx, vel.vy

    for i = 1, vel.count do
        local pi = pSparse[ids[i] & 0xFFFFFF]
        if pi then
            px[pi] = px[pi] + vx[i] * dt
            py[pi] = py[pi] + vy[i] * dt
        end
    end

    local life = w:getSoA("life")
    local lIds = life.dense
    local ttl = life.ttl
    for i = 1, life.count do
        local nextTtl = ttl[i] - dt
        ttl[i] = nextTtl
        if nextTtl <= 0.0 then
            w:destroyDeferred(lIds[i])
        end
    end
end, 20)

-- System 3: SpatialHash bullet-vs-enemy collision (O(N), zero GC)
world:addSystem("collision", function(w)
    enemyGrid:clear()
    local pos = w:getSoA("pos")
    local hp = w:getSoA("hp")
    local enemies = w:getStore("tag_enemy")
    local bullets = w:getStore("tag_bullet")

    local pSparse = pos.sparse
    local hSparse = hp.sparse
    local px, py = pos.x, pos.y
    local curHp = hp.cur

    local eIds = enemies.dense
    for i = 1, enemies.count do
        local e = eIds[i]
        local pi = pSparse[e & 0xFFFFFF]
        if pi then
            enemyGrid:insert(e, px[pi], py[pi])
        end
    end

    local bIds = bullets.dense
    local hitRadSq = 18.0 * 18.0
    for i = 1, bullets.count do
        local b = bIds[i]
        local bpi = pSparse[b & 0xFFFFFF]
        if bpi then
            local bx, by = px[bpi], py[bpi]
            local count = enemyGrid:queryRadius(bx, by, 20.0, scratchHits)
            for k = 1, count do
                local enemy = scratchHits[k]
                local epi = pSparse[enemy & 0xFFFFFF]
                if epi then
                    local dx = bx - px[epi]
                    local dy = by - py[epi]
                    if (dx * dx + dy * dy) <= hitRadSq then
                        w:destroyDeferred(b)
                        local hi = hSparse[enemy & 0xFFFFFF]
                        if hi then
                            curHp[hi] = curHp[hi] - 15
                            if curHp[hi] <= 0 then
                                w:destroyDeferred(enemy)
                            end
                        end
                        break
                    end
                end
            end
        end
    end
end, 30)

function M.step(dt)
    return world:step(dt)
end

-- Module-level draw callback (zero closure allocation)
local function drawEntityNanoVG(vg, entityId, x, y)
    if world:has("tag_bullet", entityId) then
        nvgBeginPath(vg)
        nvgCircle(vg, x, y, 4.0)
        nvgFillColor(vg, nvgRGBA(255, 220, 90, 255))
        nvgFill(vg)
    elseif world:has("tag_enemy", entityId) then
        nvgBeginPath(vg)
        nvgCircle(vg, x, y, 12.0)
        nvgFillColor(vg, nvgRGBA(230, 80, 90, 255))
        nvgFill(vg)
    end
end

function M.drawNanoVG(vg)
    bridge:drawNanoVGBatch(vg, world, "pos", drawEntityNanoVG)
end

M.world = world
return M
