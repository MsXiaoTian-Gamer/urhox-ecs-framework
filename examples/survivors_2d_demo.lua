--- UrhoX 2D Survivors / Bullet-Hell Complete ECS Example (v1.5.0)
--- Demonstrates:
---   * SoA stores (`prev_pos` + `pos` for 90/120Hz fixed-timestep interpolation)
---   * Zero-GC SpatialHash (`insert`, `queryRadius`, `queryNearest` auto-aim)
---   * Zero-GC Timers (auto-fire weapon cooldown & enemy poison DOT via `upsert`)
---   * Collision layers via `World.layerMatch`
---   * NanoVG single-path batching + 2-pass health bars + viewport culling + `nvgSetRenderOrder`

local ECS = require("ecs.init")

local M = {}

local world = ECS.World.new({ maxEntities = 4096, fixedDt = 1.0 / 60.0 })
local enemyGrid = ECS.SpatialHash.new(48.0)
local events = ECS.Events.new({ maxEvents = 1024 })
local timers = ECS.Timers.new({ maxTimers = 2048 })
local bridge = ECS.Bridge2D.new({ mode = "nanovg" })

timers:bindWorld(world)

local EVENT_HIT = 1
local EVENT_KILL = 2
local TIMER_AUTO_FIRE = 101
local TIMER_POISON_DOT = 102

local LAYER_PLAYER_BULLET = 1 << 0
local LAYER_ENEMY         = 1 << 1

local scratchHits = {}
local viewBounds = { minX = 0.0, minY = 0.0, maxX = 720.0, maxY = 1280.0 }
local hpBarOpts = {
    width = 24.0,
    height = 4.0,
    offsetY = -18.0,
    bgColor = nil,
    fillColor = nil,
    showFull = false,
}

local math_sqrt = math.sqrt
local math_cos = math.cos
local math_sin = math.sin

-- Cached NanoVG color objects (never allocate nvgRGBA inside per-entity draw loops)
local COLOR_BULLET = nil
local COLOR_ENEMY = nil
local COLOR_PLAYER = nil

-- Register hot SoA stores
world:registerSoA("prev_pos", { "x", "y" })
world:registerSoA("pos",      { "x", "y" })
world:registerSoA("vel",      { "vx", "vy" })
world:registerSoA("col",      { "r", "layer", "mask" })
world:registerSoA("hp",       { "cur", "max" })
world:registerSoA("life",     { "ttl" })

-- Register sparse tag stores
world:registerStore("tag_enemy")
world:registerStore("tag_bullet")

local playerId = nil

function M.init()
    world:clearEntities()
    enemyGrid:clear()
    enemyGrid:shrink()
    events:clear()
    timers:clear()

    playerId = world:spawn()
    world:setSoA("prev_pos", playerId, 360.0, 640.0)
    world:setSoA("pos",      playerId, 360.0, 640.0)
    world:setSoA("vel",      playerId, 0.0, 0.0)
    world:setSoA("hp",       playerId, 100, 100)

    -- Infinite repeating auto-fire weapon timer (every 0.18s)
    timers:add(playerId, TIMER_AUTO_FIRE, 0.18, 0.18, 0)

    -- Spawn 300 enemies around the player
    for i = 1, 300 do
        local e = world:spawn()
        local ang = (i / 300.0) * 6.2831853
        local dist = 220.0 + (i % 5) * 40.0
        local x = 360.0 + math_cos(ang) * dist
        local y = 640.0 + math_sin(ang) * dist
        world:setSoA("prev_pos", e, x, y)
        world:setSoA("pos",      e, x, y)
        world:setSoA("vel",      e, 0.0, 0.0)
        world:setSoA("col",      e, 12.0, LAYER_ENEMY, LAYER_PLAYER_BULLET)
        world:setSoA("hp",       e, 30, 30)
        world:setComponent("tag_enemy", e, true)
    end
end

function M.spawnBullet(x, y, vx, vy)
    local b = world:spawn()
    world:setSoA("prev_pos", b, x, y)
    world:setSoA("pos",      b, x, y)
    world:setSoA("vel",      b, vx, vy)
    world:setSoA("col",      b, 6.0, LAYER_PLAYER_BULLET, LAYER_ENEMY)
    world:setSoA("life",     b, 1.5)
    world:setComponent("tag_bullet", b, true)
    return b
end

-- System 0: Snapshot previous positions for smooth 90/120Hz interpolation
world:addSystem("fixed_update", function(w)
    local pos = w:getSoA("pos")
    local prev = w:getSoA("prev_pos")
    local ids = pos.dense
    local px, py = pos.x, pos.y
    local pSparse, pDense = prev.sparse, prev.dense
    local prevX, prevY = prev.x, prev.y

    for i = 1, pos.count do
        local id = ids[i]
        local ppi = pSparse[id & 0xFFFFFF]
        if ppi and pDense[ppi] == id then
            prevX[ppi] = px[i]
            prevY[ppi] = py[i]
        end
    end
end, 5)

-- System 1: Enemy steering toward player
world:addSystem("fixed_update", function(w, _dt)
    local pIdx = w:getSoAIndex("pos", playerId)
    if not pIdx then
        return
    end
    local pos = w:getSoA("pos")
    local vel = w:getSoA("vel")
    local enemies = w:getStore("tag_enemy")

    local targetX, targetY = pos.x[pIdx], pos.y[pIdx]
    local eIds = enemies.dense
    local pSparse, pDense = pos.sparse, pos.dense
    local vSparse, vDense = vel.sparse, vel.dense
    local px, py = pos.x, pos.y
    local vx, vy = vel.vx, vel.vy

    for i = 1, enemies.count do
        local id = eIds[i]
        local slot = id & 0xFFFFFF
        local pi = pSparse[slot]
        local vi = vSparse[slot]
        if pi and vi and pDense[pi] == id and vDense[vi] == id then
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

-- System 2: Integrate velocity, tick bullet lifetimes & advance zero-GC Timers
world:addSystem("fixed_update", function(w, dt)
    local pos = w:getSoA("pos")
    local vel = w:getSoA("vel")
    local ids = vel.dense
    local pSparse, pDense = pos.sparse, pos.dense
    local px, py = pos.x, pos.y
    local vx, vy = vel.vx, vel.vy

    for i = 1, vel.count do
        local id = ids[i]
        local pi = pSparse[id & 0xFFFFFF]
        if pi and pDense[pi] == id then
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

    timers:step(dt, events)
end, 20)

-- System 3: SpatialHash rebuild, auto-aim weapon fire, poison DOT & bullet-vs-enemy collision (O(N), zero GC)
world:addSystem("collision", function(w)
    enemyGrid:clear()
    local pos = w:getSoA("pos")
    local col = w:getSoA("col")
    local hp = w:getSoA("hp")
    local enemies = w:getStore("tag_enemy")
    local bullets = w:getStore("tag_bullet")

    local pSparse, pDense = pos.sparse, pos.dense
    local cSparse, cDense = col.sparse, col.dense
    local hSparse, hDense = hp.sparse, hp.dense
    local px, py = pos.x, pos.y
    local colR, colLayer, colMask = col.r, col.layer, col.mask
    local curHp = hp.cur

    local eIds = enemies.dense
    for i = 1, enemies.count do
        local e = eIds[i]
        local pi = pSparse[e & 0xFFFFFF]
        if pi and pDense[pi] == e then
            enemyGrid:insert(e, px[pi], py[pi])
        end
    end

    -- Handle timer events emitted in fixed_update (auto-fire + poison DOT)
    for i = 1, events.count do
        local evType = events.type[i]
        if evType == TIMER_AUTO_FIRE then
            local pIdx = w:getSoAIndex("pos", playerId)
            if pIdx then
                local ox, oy = px[pIdx], py[pIdx]
                local targetId = enemyGrid:queryNearest(ox, oy, 420.0, pos, nil, playerId)
                if targetId then
                    local ti = w:getSoAIndex("pos", targetId)
                    if ti then
                        local dx = px[ti] - ox
                        local dy = py[ti] - oy
                        local dist = math_sqrt(dx * dx + dy * dy)
                        if dist > 0.001 then
                            M.spawnBullet(ox, oy, (dx / dist) * 420.0, (dy / dist) * 420.0)
                        end
                    end
                end
            end
        elseif evType == TIMER_POISON_DOT then
            local targetId = events.a[i]
            local hi = w:getSoAIndex("hp", targetId)
            if hi then
                local nextHp = curHp[hi] - 5
                curHp[hi] = nextHp
                if nextHp <= 0 then
                    w:destroyDeferred(targetId)
                end
            end
        end
    end

    -- Bullet vs enemy collision using SpatialHash + World.layerMatch
    local bIds = bullets.dense
    for i = 1, bullets.count do
        local b = bIds[i]
        local bSlot = b & 0xFFFFFF
        local bpi = pSparse[bSlot]
        local bci = cSparse[bSlot]
        if bpi and bci and pDense[bpi] == b and cDense[bci] == b then
            local bx, by = px[bpi], py[bpi]
            local br, bLayer, bMask = colR[bci], colLayer[bci], colMask[bci]
            local count = enemyGrid:queryRadius(bx, by, br + 16.0, scratchHits, b)
            for k = 1, count do
                local enemy = scratchHits[k]
                local eSlot = enemy & 0xFFFFFF
                local epi = pSparse[eSlot]
                local eci = cSparse[eSlot]
                if epi and eci and pDense[epi] == enemy and cDense[eci] == enemy then
                    if ECS.World.layerMatch(bLayer, bMask, colLayer[eci], colMask[eci]) then
                        local sumR = br + colR[eci]
                        local dx = bx - px[epi]
                        local dy = by - py[epi]
                        if (dx * dx + dy * dy) <= (sumR * sumR) then
                            w:destroyDeferred(b)
                            local hi = hSparse[eSlot]
                            if hi and hDense[hi] == enemy then
                                local nextHp = curHp[hi] - 12
                                curHp[hi] = nextHp
                                events:push(EVENT_HIT, px[epi], py[epi], 12, enemy)
                                if nextHp <= 0 then
                                    events:push(EVENT_KILL, px[epi], py[epi], 0, enemy)
                                    w:destroyDeferred(enemy)
                                else
                                    -- Refresh poison DOT on hit without stacking duplicates
                                    timers:upsert(enemy, TIMER_POISON_DOT, 0.5, 0.5, 3)
                                end
                            end
                            break
                        end
                    end
                end
            end
        end
    end
end, 30)

function M.step(dt)
    local steps = world:step(dt)
    -- Consume EVENT_HIT / EVENT_KILL in your VFX/SoundPlayer system here, then clear in O(1):
    events:clear()
    return steps
end

--- High-performance NanoVG single-path batch rendering with viewport culling & interpolation.
--- IMPORTANT:
---   1. In Start(), create your context and set render order BEFORE NanoVGRender:
---        vg = nvgCreate(1)
---        nvgSetRenderOrder(vg, 0) -- stays below urhox-libs/UI (999990) & GameHUD (999999)
---        SubscribeToEvent(vg, "NanoVGRender", HandleNanoVGRender)
---   2. Call M.drawNanoVG(vg, width, height) ONLY inside `NanoVGRender` wrapped in nvgBeginFrame/nvgEndFrame.
function M.drawNanoVG(vg, width, height)
    if not COLOR_BULLET then
        COLOR_BULLET = nvgRGBA(255, 220, 90, 255)
        COLOR_ENEMY  = nvgRGBA(230, 80, 90, 255)
        COLOR_PLAYER = nvgRGBA(80, 210, 255, 255)
        hpBarOpts.bgColor   = nvgRGBA(20, 20, 28, 200)
        hpBarOpts.fillColor = nvgRGBA(240, 75, 85, 255)
    end

    if width and height then
        viewBounds.minX = 0.0
        viewBounds.minY = 0.0
        viewBounds.maxX = width
        viewBounds.maxY = height
    end

    bridge:drawNanoVGCircleBatch(vg, world, "tag_enemy", "pos", 12.0, COLOR_ENEMY, viewBounds, "prev_pos")
    bridge:drawNanoVGHealthBars(vg, world, "tag_enemy", "pos", "hp", hpBarOpts, viewBounds, "prev_pos")
    bridge:drawNanoVGCircleBatch(vg, world, "tag_bullet", "pos", 4.0, COLOR_BULLET, viewBounds, "prev_pos")

    local pIdx = world:getSoAIndex("pos", playerId)
    if pIdx then
        local pos = world:getSoA("pos")
        nvgBeginPath(vg)
        nvgCircle(vg, pos.x[pIdx], pos.y[pIdx], 16.0)
        nvgFillColor(vg, COLOR_PLAYER)
        nvgFill(vg)
    end
end

M.world = world
M.events = events
M.timers = timers
return M
