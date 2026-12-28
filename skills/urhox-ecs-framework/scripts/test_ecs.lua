--- UrhoX ECS Framework Automated Self-Test (Lua 5.4)
--- Run with: lua5.4 skills/urhox-ecs-framework/scripts/test_ecs.lua

if package and type(package.path) == "string" then
    package.path = "./skills/urhox-ecs-framework/assets/?.lua;./assets/?.lua;./scripts/?.lua;" .. package.path
end

local ECS = require("ecs.init")

local passed = 0
local function check(cond, msg)
    if not cond then
        error("TEST FAILED: " .. msg, 2)
    end
    passed = passed + 1
end

-- 1. Generational stale-ID protection across destroy & reuse
do
    local w = ECS.World.new({ maxEntities = 64 })
    w:registerSoA("pos", { "x", "y" })
    w:registerStore("tag")
    w:registerStore("info")

    local e1 = w:spawn()
    w:setSoA("pos", e1, 10, 20)
    w:setComponent("tag", e1, true)
    w:setComponent("info", e1, { name = "old" })
    check(w:isAlive(e1), "e1 should be alive")
    check(w:has("pos", e1) and w:has("tag", e1), "e1 components present")

    w:destroy(e1)
    check(not w:isAlive(e1), "e1 should be dead after destroy")
    check(not w:has("tag", e1), "stale e1 has() must be false")

    local e2 = w:spawn()
    check(ECS.World.unpackIndex(e1) == ECS.World.unpackIndex(e2), "slot should be recycled")
    check(e1 ~= e2, "generation must differ")
    w:setSoA("pos", e2, 99, 88)
    w:setComponent("tag", e2, true)
    w:setComponent("info", e2, { name = "new" })

    check(not w:has("pos", e1), "stale e1 must not match e2 pos")
    check(not w:has("tag", e1), "stale e1 must not match e2 tag")
    check(w:getComponent("info", e1) == nil, "stale e1 getComponent must be nil")
    check(w:getSoAIndex("pos", e1) == nil, "stale e1 getSoAIndex must be nil")
    check(not w:removeComponent("tag", e1), "stale e1 removeComponent must fail")
    check(not w:removeSoA("pos", e1), "stale e1 removeSoA must fail")
    check(w:setSoA("pos", e1, -1, -2) == nil, "stale e1 setSoA must return nil")
    check(w:setComponent("info", e1, { name = "corrupted" }) == nil, "stale e1 setComponent must return nil")
    local posStore = w:getSoA("pos")
    local infoStore = w:getStore("info")
    local e2Pos = w:getSoAIndex("pos", e2)
    check(e2Pos ~= nil and posStore.dense[e2Pos] == e2, "e2 pos dense ID must remain intact")
    check(posStore.x[e2Pos] == 99 and posStore.y[e2Pos] == 88, "e2 pos values must remain intact")
    check(infoStore.dense[infoStore.sparse[e2 & 0xFFFFFF]] == e2, "e2 info dense ID must remain intact")
    check(w:getComponent("info", e2).name == "new", "e2 component must remain intact")
    w:destroy(e2)
    check(w:setSoA("pos", e2, 5, 6) == nil, "dead entity setSoA must return nil")
    check(w:setComponent("tag", e2, true) == nil, "dead entity setComponent must return nil")
end

-- 2. clearEntities() preserves generation counters
do
    local w = ECS.World.new({ maxEntities = 64 })
    w:registerSoA("pos", { "x", "y" })
    local before = w:spawn()
    w:setSoA("pos", before, 1, 2)
    w:clearEntities()
    check(not w:isAlive(before), "pre-clear id must be dead")
    local after = w:spawn()
    check(before ~= after, "clearEntities must advance generations")
    check(not w:isAlive(before), "pre-clear id must stay invalid after respawn")
    check(w:isAlive(after), "post-clear id must be alive")
end

-- 3. Ping-pong flush() drains chained destroyDeferred() from onDestroy hooks
do
    local w = ECS.World.new({ maxEntities = 64 })
    w:registerStore("child")
    local parent = w:spawn()
    local child = w:spawn()
    w:setComponent("child", parent, child)

    w:onDestroy(function(id, world)
        local c = world:getComponent("child", id)
        if c then
            world:destroyDeferred(c)
        end
    end)

    w:destroyDeferred(parent)
    local destroyed = w:flush()
    check(destroyed == 2, "flush must destroy both parent and chained child")
    check(not w:isAlive(parent) and not w:isAlive(child), "both entities must be dead")
    check(w.pendingDestroyCount == 0, "pendingDestroyCount must be 0 after flush")
end

-- 4. Fixed-timestep step() guards, alpha, and removeSystem()
do
    local w = ECS.World.new({ fixedDt = 1.0 / 60.0, maxSubSteps = 4 })
    local ticks = 0
    local function sys()
        ticks = ticks + 1
    end
    w:addSystem("fixed_update", sys, 10)
    w:step(-0.5)
    check(ticks == 0, "negative dt must be clamped to 0")
    w:step(1.0 / 120.0)
    check(ticks == 0 and w:getAlpha() > 0.49 and w:getAlpha() < 0.51, "alpha should be ~0.5")
    w:step(1.0 / 120.0)
    check(ticks == 1, "two half-steps should execute 1 fixed tick")
    check(w:removeSystem("fixed_update", sys), "removeSystem should return true")
    w:step(1.0 / 60.0)
    check(ticks == 1, "removed system must not run")
end

-- 5. SpatialHash large & negative coordinates, stats(), shrink()
do
    local grid = ECS.SpatialHash.new(32.0)
    grid:insert(101, -5000000, -5000000)
    grid:insert(102, 5000000, 5000000)
    local out = {}
    local n1 = grid:queryRadius(-5000000, -5000000, 16.0, out)
    check(n1 == 1 and out[1] == 101, "negative large coord query must not collide")
    local n2 = grid:queryRadius(5000000, 5000000, 16.0, out)
    check(n2 == 1 and out[1] == 102, "positive large coord query must not collide")
    local active, cached, maxB = grid:stats()
    check(active == 2 and cached == 2 and maxB == 1, "stats() counts mismatch")
    grid:clear()
    local removed = grid:shrink()
    check(removed == 2, "shrink() should reclaim empty buckets")
end

-- 6. Zero-GC Events buffer
do
    local ev = ECS.Events.new({ maxEvents = 2 })
    check(ev:push(1, 10, 20, 30, 40), "push 1 succeeds")
    check(ev:push(2, 50, 60, 70, 80), "push 2 succeeds")
    check(not ev:push(3, 0, 0, 0, 0), "push 3 rejected at capacity")
    check(ev.count == 2 and ev.dropped == 1, "event counts/dropped mismatch")
    ev:clear()
    check(ev.count == 0 and ev.dropped == 0, "clear resets count and dropped")
    ev:push(9, "obj", nil, nil, nil)
    ev:reset()
    check(ev.type[1] == nil and ev.a[1] == nil, "reset clears payload refs")
end

-- 7. Bridge2D / Bridge3D stale-ID release guard + bindWorld + releaseAll
do
    local function makeMockNode()
        return {
            deepEnabled = true,
            resetCalls = 0,
            setEnabledCalls = 0,
            x = 0, y = 0, z = 0,
            SetDeepEnabled = function(self, flag) self.deepEnabled = flag end,
            ResetDeepEnabled = function(self) self.deepEnabled = true; self.resetCalls = self.resetCalls + 1 end,
            SetEnabled = function(self, _flag) self.setEnabledCalls = self.setEnabledCalls + 1 end,
            SetPosition = function(self, v) self.x, self.y, self.z = v.x, v.y, v.z end,
            SetPosition2D = function(self, x, y) self.x, self.y = x, y end,
        }
    end

    local w = ECS.World.new({ maxEntities = 16 })
    w:registerSoA("pos", { "x", "y", "z" })
    local b2 = ECS.Bridge2D.new({ mode = "static_sprite2d" })
    b2:registerPrefab("unit", makeMockNode)
    b2:prewarm("unit", 2)
    b2:bindWorld(w)

    local a = w:spawn()
    local nodeA = b2:acquireNode(a, "unit")
    check(nodeA.deepEnabled == true and nodeA.resetCalls == 1, "acquired node must call ResetDeepEnabled")
    check(nodeA.setEnabledCalls == 0, "must prefer SetDeepEnabled/ResetDeepEnabled over SetEnabled")
    w:destroy(a)
    check(nodeA.deepEnabled == false, "bindWorld must auto-release with SetDeepEnabled(false)")
    check(b2:acquireNode(a, "unit") == nil, "dead entity acquireNode must return nil")

    local b = w:spawn()
    local nodeB = b2:acquireNode(b, "unit")
    check(b2:acquireNode(a, "unit") == nil, "stale ID acquireNode must NOT return new entity's node")
    b2:release(a) -- stale ID!
    check(nodeB.deepEnabled == true, "stale release must NOT disable new entity's node")
    local released = b2:releaseAll()
    check(released == 1 and nodeB.deepEnabled == false, "releaseAll must recycle active node with SetDeepEnabled(false)")

    local b3 = ECS.Bridge3D.new({})
    b3:registerPrefab("prop", makeMockNode)
    b3:prewarm("prop", 1)
    b3:bindWorld(w)
    local p = w:spawn()
    local nodeP = b3:acquireNode(p, "prop")
    check(nodeP.deepEnabled == true and nodeP.resetCalls == 1 and nodeP.setEnabledCalls == 0, "Bridge3D must use deep enable APIs")
    w:destroy(p)
    check(nodeP.deepEnabled == false and nodeP.setEnabledCalls == 0, "Bridge3D destroy must call SetDeepEnabled(false)")
    check(b3:acquireNode(p, "prop") == nil, "Bridge3D dead entity acquireNode must return nil")
    local p2 = w:spawn()
    local nodeP2 = b3:acquireNode(p2, "prop")
    check(b3:acquireNode(p, "prop") == nil, "Bridge3D stale ID acquireNode must NOT return new entity's node")
    check(nodeP2 ~= nil and nodeP2.deepEnabled == true, "Bridge3D live entity acquireNode succeeds")
    b3:release(p2)
    check(nodeP2.deepEnabled == false and nodeP2.setEnabledCalls == 0, "Bridge3D release must call SetDeepEnabled(false)")
end

-- 8. SpatialHash queryCircleExact & queryNearest (auto-targeting, stale-ID safe)
do
    local w = ECS.World.new({ maxEntities = 32 })
    local pos = w:registerSoA("pos", { "x", "y" })
    w:registerStore("tag_enemy")

    local eNear = w:spawn()
    local eMid = w:spawn()
    local eCorner = w:spawn()
    local eDead = w:spawn()
    w:setSoA("pos", eNear, 10, 0)
    w:setSoA("pos", eMid, 20, 0)
    w:setSoA("pos", eCorner, 30, 30) -- inside AABB(0±35) but distance ~42.4 > 35!
    w:setSoA("pos", eDead, 2, 0)
    w:setComponent("tag_enemy", eNear, true)
    w:setComponent("tag_enemy", eMid, true)

    local grid = ECS.SpatialHash.new(32.0)
    grid:insert(eNear, 10, 0)
    grid:insert(eMid, 20, 0)
    grid:insert(eCorner, 30, 30)
    grid:insert(eDead, 2, 0)
    w:destroy(eDead) -- stale ID still sitting in grid!

    local out = {}
    local nExact = grid:queryCircleExact(0, 0, 35.0, pos, out)
    check(nExact == 2, "queryCircleExact must exclude corner and dead entity")

    local best, dSq = grid:queryNearest(0, 0, 35.0, pos)
    check(best == eNear and dSq == 100, "queryNearest must return closest live entity")

    local function onlyMid(id) return id == eMid end
    local bestFiltered, dSqF = grid:queryNearest(0, 0, 35.0, pos, onlyMid)
    check(bestFiltered == eMid and dSqF == 400, "queryNearest filterFn must skip rejected candidates")

    local bestNone = grid:queryNearest(500, 500, 10.0, pos)
    check(bestNone == nil, "queryNearest must return nil when nothing in range")
end

-- 9. Zero-GC Timers (one-shot, repeating, infinite, cancel, dead-entity auto-prune)
do
    local w = ECS.World.new({ maxEntities = 32 })
    local ev = ECS.Events.new({ maxEvents = 64 })
    local timers = ECS.Timers.new({ maxTimers = 16 })
    timers:bindWorld(w)

    local e1 = w:spawn()
    local e2 = w:spawn()
    check(timers:add(e1, 10, 1.0), "one-shot timer added")
    check(timers:add(e1, 20, 0.25, 0.25, 2), "repeating DOT timer added")
    check(timers:add(e2, 30, 0.1, 0.1, 0), "infinite timer added")
    check(timers:size() == 3, "3 active timers")

    timers:step(0.25, ev)
    local dotFired = 0
    local infFired = 0
    for i = 1, ev.count do
        if ev.type[i] == 20 then dotFired = dotFired + 1 end
        if ev.type[i] == 30 then infFired = infFired + 1 end
    end
    check(dotFired == 1 and infFired == 1, "expected DOT and infinite timer ticks")
    ev:clear()

    w:destroy(e2)
    check(not timers:add(e2, 99, 0.1), "dead entity timer add must be rejected")
    timers:step(0.25, ev)
    check(timers:size() == 1, "only one-shot timer on e1 should remain (e2 pruned, DOT finished)")
    check(timers:cancelTag(e1, 10) == 1 and timers:size() == 0, "cancelTag removes matching timer")
end

-- 10. World helpers: hasAll, getStoreCount, layerMatch, clearStore
do
    local w = ECS.World.new({ maxEntities = 16 })
    w:registerSoA("pos", { "x", "y" })
    w:registerSoA("hp", { "cur", "max" })
    w:registerStore("tag_bullet")

    local e = w:spawn()
    w:setSoA("pos", e, 1, 2)
    w:setSoA("hp", e, 50, 50)
    w:setComponent("tag_bullet", e, true)

    check(w:hasAll(e, "pos", "hp", "tag_bullet"), "hasAll should pass for all present components")
    check(not w:hasAll(e, "pos", "missing_store"), "hasAll should fail when any component missing")
    check(w:getStoreCount("tag_bullet") == 1, "getStoreCount should return 1")
    check(ECS.World.layerMatch(1, 2, 2, 1), "symmetric layerMatch should be true")
    check(not ECS.World.layerMatch(1, 4, 2, 4), "non-overlapping layerMatch should be false")
    check(w:clearStore("tag_bullet") == 1 and w:getStoreCount("tag_bullet") == 0, "clearStore empties store")
    check(w:isAlive(e) and w:has("pos", e), "clearStore must NOT destroy entity or other stores")
end

-- 11. World registerSoA field count & reserved field validation
do
    local w = ECS.World.new({ maxEntities = 16 })
    local okZero = pcall(function() w:registerSoA("bad0", {}) end)
    local okNine = pcall(function() w:registerSoA("bad9", { "a", "b", "c", "d", "e", "f", "g", "h", "i" }) end)
    local okReserved = pcall(function() w:registerSoA("badRes", { "x", "dense" }) end)
    check(not okZero, "registerSoA must reject 0 fields")
    check(not okNine, "registerSoA must reject > 8 fields")
    check(not okReserved, "registerSoA must reject reserved field name 'dense'")
    local okEight = pcall(function() w:registerSoA("ok8", { "f1", "f2", "f3", "f4", "f5", "f6", "f7", "f8" }) end)
    check(okEight, "registerSoA must allow 8 valid fields")
end

-- 12. World timeScale, paused, maxDt, smallestStore, stats, and phaseObserver
do
    local w = ECS.World.new({ maxEntities = 32, fixedDt = 1.0 / 60.0, maxDt = 0.05 })
    w:registerSoA("pos", { "x", "y" })
    w:registerStore("boss")

    local inputRuns, fixedRuns, renderRuns = 0, 0, 0
    local observedBefore, observedAfter = 0, 0
    w:addSystem("input", function() inputRuns = inputRuns + 1 end, 1)
    w:addSystem("fixed_update", function() fixedRuns = fixedRuns + 1 end, 1)
    w:addSystem("render_sync", function() renderRuns = renderRuns + 1 end, 1)
    w:setPhaseObserver(
        function() observedBefore = observedBefore + 1 end,
        function() observedAfter = observedAfter + 1 end
    )

    -- Pause skips fixed_update while keeping input & render_sync alive
    w:setPaused(true)
    check(w:isPaused(), "world should be paused")
    local stepsPaused = w:step(1.0 / 30.0)
    check(stepsPaused == 0 and inputRuns == 1 and fixedRuns == 0 and renderRuns == 1, "paused step behavior")

    -- Resume with 2x timeScale + maxDt clamp (0.1 clamped to 0.05 -> 0.10 scaled -> 4 substeps cap)
    w:setPaused(false)
    w:setTimeScale(2.0)
    check(w:getTimeScale() == 2.0, "timeScale getter")
    local stepsFast = w:step(0.1)
    check(stepsFast == 4 and fixedRuns == 4, "2x timeScale with maxDt=0.05 should hit maxSubSteps=4")
    check(observedBefore == observedAfter and observedBefore > 0, "phaseObserver before/after balanced")

    -- smallestStore selects sparsest store
    local e1, e2 = w:spawn(), w:spawn()
    w:setSoA("pos", e1, 0, 0)
    w:setSoA("pos", e2, 1, 1)
    w:setComponent("boss", e1, true)
    local small = w:smallestStore("pos", "boss")
    check(small == w:getStore("boss"), "smallestStore must return boss store (count 1 < 2)")
    check(w:smallestStore("pos", "nonexistent") == nil, "smallestStore must return nil if any store missing")

    -- stats() zero-GC reuse
    local st = {}
    local res = w:stats(st)
    check(res == st and st.alive == 2 and st.ticks == 4 and st.maxEntities == 32, "world:stats() mismatch")
end

-- 13. SpatialHash insertAABB/insertCircle multi-cell deduplication & excludeId
do
    local w = ECS.World.new({ maxEntities = 32 })
    local pos = w:registerSoA("pos", { "x", "y" })
    local boss = w:spawn()
    local player = w:spawn()
    w:setSoA("pos", boss, 32, 32)
    w:setSoA("pos", player, 28, 32)

    local grid = ECS.SpatialHash.new(16.0)
    -- Boss spans 4x4 cells; player is a single point
    grid:insertCircle(boss, 32, 32, 24.0)
    grid:insert(player, 28, 32)

    local out = {}
    -- Query covering multiple cells must deduplicate boss to 1 occurrence
    local n = grid:queryRadius(32, 32, 20.0, out)
    check(n == 2, "multi-cell boss must be deduplicated in queryRadius (got " .. tostring(n) .. ")")

    -- excludeId skips player without closure
    local nExcl = grid:queryRadius(32, 32, 20.0, out, player)
    check(nExcl == 1 and out[1] == boss, "queryRadius excludeId must skip player")

    local nExact = grid:queryCircleExact(28, 32, 10.0, pos, out, player)
    check(nExact == 1 and out[1] == boss, "queryCircleExact must dedup and exclude self")

    local nearest, dSq = grid:queryNearest(28, 32, 20.0, pos, nil, player)
    check(nearest == boss and dSq == 16, "queryNearest must exclude self and return boss")
end

-- 14. Timers upsert, getRemaining, has, cancelByTag
do
    local w = ECS.World.new({ maxEntities = 16 })
    local ev = ECS.Events.new({ maxEvents = 32 })
    local timers = ECS.Timers.new({ maxTimers = 16 })
    timers:bindWorld(w)

    local e1 = w:spawn()
    local e2 = w:spawn()
    check(timers:upsert(e1, "burn", 1.0, 0.5, 3), "upsert creates new timer")
    check(timers:has(e1, "burn"), "has() returns true")
    timers:step(0.4, ev)
    local rem1 = timers:getRemaining(e1, "burn")
    check(rem1 > 0.59 and rem1 < 0.61, "getRemaining tracks countdown")

    -- Refresh in place instead of stacking a duplicate
    check(timers:upsert(e1, "burn", 2.0, 0.5, 3), "upsert refreshes existing timer")
    check(timers:size() == 1, "upsert must not duplicate timer")
    local rem2 = timers:getRemaining(e1, "burn")
    check(rem2 > 1.99 and rem2 < 2.01, "upsert updated remaining time")

    timers:add(e2, "burn", 1.0)
    timers:add(0, "wave", 5.0)
    check(timers:cancelByTag("burn") == 2 and timers:size() == 1, "cancelByTag removes all matching tags")
    check(timers:has(0, "wave"), "global timer preserved")

    w:destroy(e1)
    check(timers:getRemaining(e1, "burn") == nil, "dead entity getRemaining returns nil")
end

-- 15. Bridge2D interpolation, NanoVG Rect/Circle/HealthBar batching & viewBounds culling
do
    local w = ECS.World.new({ maxEntities = 16, fixedDt = 1.0 / 60.0 })
    w:registerSoA("prev_pos", { "x", "y" })
    w:registerSoA("pos", { "x", "y" })
    w:registerSoA("hp", { "cur", "max" })
    w:registerStore("tag_enemy")

    -- Set alpha = 0.5 via half-step
    w:step(1.0 / 120.0)

    local eIn = w:spawn()
    local eOut = w:spawn()
    w:setSoA("prev_pos", eIn, 0, 0)
    w:setSoA("pos", eIn, 100, 200)
    w:setSoA("hp", eIn, 50, 100)
    w:setComponent("tag_enemy", eIn, true)

    w:setSoA("prev_pos", eOut, 900, 900)
    w:setSoA("pos", eOut, 1000, 1000)
    w:setSoA("hp", eOut, 100, 100) -- full HP & outside viewBounds
    w:setComponent("tag_enemy", eOut, true)

    -- Test sprite interpolation
    local lastPos = { x = 0, y = 0 }
    local b2 = ECS.Bridge2D.new({ mode = "static_sprite2d" })
    b2:registerPrefab("u", function()
        return {
            SetDeepEnabled = function() end,
            ResetDeepEnabled = function() end,
            SetPosition = function(_, v) lastPos.x, lastPos.y = v.x, v.y end,
            SetPosition2D = function(_, x, y) lastPos.x, lastPos.y = x, y end,
        }
    end)
    b2:bindWorld(w)
    b2:acquireNode(eIn, "u")
    b2:syncSprites(w, "pos", 0, "prev_pos")
    check(lastPos.x > 49.9 and lastPos.x < 50.1 and lastPos.y > 99.9 and lastPos.y < 100.1, "Bridge2D syncSprites interpolation")

    -- Mock NanoVG globals to verify batching & culling
    local circleCalls, rectCalls, fillCalls = 0, 0, 0
    local lastCircleX, lastCircleY = 0, 0
    local origBegin, origCircle, origRect, origFillColor, origFill = nvgBeginPath, nvgCircle, nvgRect, nvgFillColor, nvgFill
    nvgBeginPath = function() end
    nvgCircle = function(_, x, y) circleCalls = circleCalls + 1; lastCircleX, lastCircleY = x, y end
    nvgRect = function() rectCalls = rectCalls + 1 end
    nvgFillColor = function() end
    nvgFill = function() fillCalls = fillCalls + 1 end

    local viewBounds = { minX = 0, minY = 0, maxX = 400, maxY = 400 }
    local drawnCircles = b2:drawNanoVGCircleBatch("vg", w, "tag_enemy", "pos", 8.0, "col", viewBounds, "prev_pos")
    check(drawnCircles == 1 and circleCalls == 1 and fillCalls == 1, "drawNanoVGCircleBatch culling & single fill")
    check(lastCircleX > 49.9 and lastCircleX < 50.1 and lastCircleY > 99.9 and lastCircleY < 100.1, "drawNanoVGCircleBatch interpolation")

    local drawnRects = b2:drawNanoVGRectBatch("vg", w, "tag_enemy", "pos", 5.0, 5.0, "col", viewBounds)
    check(drawnRects == 1 and rectCalls == 1 and fillCalls == 2, "drawNanoVGRectBatch culling & single fill")

    local drawnBars = b2:drawNanoVGHealthBars("vg", w, "tag_enemy", "pos", "hp", {
        width = 24, height = 4, offsetY = -12, bgColor = "bg", fillColor = "fg",
    }, viewBounds, "prev_pos")
    check(drawnBars == 1 and rectCalls == 3 and fillCalls == 4, "drawNanoVGHealthBars 2-pass batching")

    nvgBeginPath, nvgCircle, nvgRect, nvgFillColor, nvgFill = origBegin, origCircle, origRect, origFillColor, origFill
end

-- 16. Bridge3D StaticModelGroup instancing, 3-axis Euler rotation, separate scale store & interpolation
do
    local w = ECS.World.new({ maxEntities = 16, fixedDt = 1.0 / 60.0 })
    w:registerSoA("prev_pos", { "x", "y", "z" })
    w:registerSoA("pos", { "x", "y", "z", "pitch", "yaw", "roll" }) -- 6 fields (<= 8 SoA limit)
    w:registerSoA("scale", { "sx", "sy", "sz" })                    -- 3 fields (separate store for non-uniform scale)
    w:step(1.0 / 120.0) -- alpha = 0.5

    local added, removed = 0, 0
    local mockGroup = {
        AddInstanceNode = function() added = added + 1 end,
        RemoveInstanceNode = function() removed = removed + 1 end,
    }
    local b3 = ECS.Bridge3D.new({})
    -- Inject scratch objects since tests may run outside UrhoX C++ runtime
    b3.scratchPos = { x = 0, y = 0, z = 0 }
    b3.scratchScale = { x = 1, y = 1, z = 1 }
    b3.scratchRot = {
        p = 0, y = 0, r = 0,
        FromEulerAngles = function(self, p, y, r) self.p, self.y, self.r = p, y, r end,
    }
    b3:registerInstancedGroup("minion", mockGroup, function()
        return {
            x = 0, y = 0, z = 0, p = 0, yaw = 0, r = 0, sx = 1, sy = 1, sz = 1,
            SetDeepEnabled = function() end,
            ResetDeepEnabled = function() end,
            SetPosition = function(self, v) self.x, self.y, self.z = v.x, v.y, v.z end,
            SetRotation = function(self, q) self.p, self.yaw, self.r = q.p, q.y, q.r end,
            SetScale = function(self, s) self.sx, self.sy, self.sz = s.x, s.y, s.z end,
        }
    end)
    b3:bindWorld(w)

    local m = w:spawn()
    w:setSoA("prev_pos", m, 0, 10, 20)
    w:setSoA("pos", m, 10, 20, 30, 15, 45, 5)
    w:setSoA("scale", m, 2, 3, 4)
    local node = b3:acquireNode(m, "minion")
    check(added == 1 and node ~= nil, "registerInstancedGroup must call AddInstanceNode on acquire")

    b3:syncTransforms(w, "pos", "prev_pos", "scale")
    check(node.x > 4.9 and node.x < 5.1 and node.y > 14.9 and node.y < 15.1 and node.z > 24.9 and node.z < 25.1, "Bridge3D interpolation")
    check(node.p == 15 and node.yaw == 45 and node.r == 5, "Bridge3D 3-axis Euler rotation")
    check(node.sx == 2 and node.sy == 3 and node.sz == 4, "Bridge3D separate scaleStoreName non-uniform scale")

    w:destroy(m)
    check(removed == 1, "Bridge3D instanced release must call RemoveInstanceNode")
end

-- 17. Snapshot export/import, ID remapping, non-nil defaults on added SoA columns & Bridge2D safety
do
    local w1 = ECS.World.new({ maxEntities = 32 })
    w1:registerSoA("pos", { "x", "y" })
    w1:registerSoA("hp", { "cur", "max" })
    w1:registerStore("tag_player")
    w1:registerStore("transient_handle")

    local player = w1:spawn()
    local enemy = w1:spawn()
    w1:setSoA("pos", player, 10, 20)
    w1:setSoA("hp", player, 80, 100)
    w1:setComponent("tag_player", player, true)
    w1:setComponent("transient_handle", player, "DO_NOT_SAVE")
    w1:setSoA("pos", enemy, 50, 60)
    w1:setSoA("hp", enemy, 30, 30)

    local snap, idMap = ECS.Snapshot.export(w1, { soa = { "pos", "hp" }, stores = { "tag_player" } })
    local savedPlayerIdx = idMap[player]
    check(snap.entityCount == 2 and savedPlayerIdx ~= nil, "snapshot export entityCount & idMap")
    check(#snap.stores == 1 and snap.stores[1].name == "tag_player", "snapshot store filtering excludes transient stores")

    -- Import into a new world where `pos` has an extra `rot` field & reordered columns
    local w2 = ECS.World.new({ maxEntities = 32 })
    w2:registerSoA("pos", { "y", "x", "rot" })
    w2:registerSoA("hp", { "cur", "max" })
    w2:registerStore("tag_player")

    local logicalToId = ECS.Snapshot.import(w2, snap)
    local restoredPlayer = logicalToId[savedPlayerIdx]
    check(w2:getAliveCount() == 2, "restored entity count")
    check(w2:has("tag_player", restoredPlayer), "restored player tag")
    local pi = w2:getSoAIndex("pos", restoredPlayer)
    local pos2 = w2:getSoA("pos")
    check(pos2.x[pi] == 10 and pos2.y[pi] == 20 and pos2.rot[pi] == 0.0, "snapshot column reorder & default 0.0 fill for added rot field")

    -- Verify Bridge2D:syncSprites receives numeric rotation (never nil) after old-save migration
    local receivedRot = nil
    local b2 = ECS.Bridge2D.new({ mode = "static_sprite2d" })
    b2:registerPrefab("p", function()
        return {
            SetDeepEnabled = function() end,
            ResetDeepEnabled = function() end,
            SetPosition = function() end,
            SetPosition2D = function() end,
            SetRotation2D = function(_, r)
                assert(type(r) == "number", "SetRotation2D must receive number, not nil")
                receivedRot = r
            end,
        }
    end)
    b2:bindWorld(w2)
    b2:acquireNode(restoredPlayer, "p")
    b2:syncSprites(w2, "pos", 0)
    check(receivedRot == 0.0, "Bridge2D syncSprites passed numeric default rotation")

    -- Verify explicit opts.soaDefaults override
    local logicalToIdDef = ECS.Snapshot.import(w2, snap, { soaDefaults = { pos = { rot = 1.5 } } })
    local rpDef = logicalToIdDef[savedPlayerIdx]
    local piDef = w2:getSoAIndex("pos", rpDef)
    check(w2:getSoA("pos").rot[piDef] == 1.5, "snapshot opts.soaDefaults applies custom default")

    -- Verify atomic pre-validation: corrupted version=1 snapshot must NOT clear existing live world
    local preCount = w2:getAliveCount()
    local prePlayerId = rpDef
    local corruptedSnap = {
        version = ECS.Snapshot.FORMAT_VERSION,
        entityCount = 1,
        soa = {
            { name = "pos", fields = { "x", "y" }, entities = { 99 }, values = { { 1 }, { 2 } } }, -- out-of-range index 99!
        },
        stores = {},
    }
    local okCorrupt = pcall(ECS.Snapshot.import, w2, corruptedSnap)
    check(not okCorrupt, "corrupted snapshot with valid version must fail")
    check(w2:getAliveCount() == preCount and w2:isAlive(prePlayerId), "failed import must NOT clear or mutate live world")
    check(w2:getSoA("pos").rot[w2:getSoAIndex("pos", prePlayerId)] == 1.5, "live component values must remain intact after failed import")

    -- Verify strict mode rejects unregistered store BEFORE clearing live world
    local strictSnap = {
        version = ECS.Snapshot.FORMAT_VERSION,
        entityCount = 1,
        soa = {
            { name = "nonexistent_soa", fields = { "a" }, entities = { 1 }, values = { { 1 } } },
        },
        stores = {},
    }
    local okStrict = pcall(ECS.Snapshot.import, w2, strictSnap, { strict = true })
    check(not okStrict and w2:getAliveCount() == preCount and w2:isAlive(prePlayerId), "strict mode failure must NOT clear live world")

    -- Verify non-numeric SoA values (string, NaN, inf, nil hole) are rejected BEFORE clearing live world
    local stringPosSnap = {
        version = ECS.Snapshot.FORMAT_VERSION,
        entityCount = 1,
        soa = {
            { name = "pos", fields = { "x", "y" }, entities = { 1 }, values = { { "corrupt_x" }, { 20 } } },
        },
        stores = {},
    }
    local okStrPos = pcall(ECS.Snapshot.import, w2, stringPosSnap)
    check(not okStrPos and w2:getAliveCount() == preCount and w2:isAlive(prePlayerId), "string SoA value must fail BEFORE clearing live world")

    local nanPosSnap = {
        version = ECS.Snapshot.FORMAT_VERSION,
        entityCount = 1,
        soa = {
            { name = "pos", fields = { "x", "y" }, entities = { 1 }, values = { { 0.0 / 0.0 }, { 20 } } },
        },
        stores = {},
    }
    local okNanPos = pcall(ECS.Snapshot.import, w2, nanPosSnap)
    check(not okNanPos and w2:getAliveCount() == preCount and w2:isAlive(prePlayerId), "NaN SoA value must fail BEFORE clearing live world")

    local holePosSnap = {
        version = ECS.Snapshot.FORMAT_VERSION,
        entityCount = 2,
        soa = {
            { name = "pos", fields = { "x", "y" }, entities = { 1, 2 }, values = { { 10 }, { 20, 30 } } },
        },
        stores = {},
    }
    local okHolePos = pcall(ECS.Snapshot.import, w2, holePosSnap)
    check(not okHolePos and w2:getAliveCount() == preCount and w2:isAlive(prePlayerId), "missing SoA cell must fail BEFORE clearing live world")

    local okBadDef = pcall(ECS.Snapshot.import, w2, snap, { defaultMissingSoAValue = "bad" })
    check(not okBadDef and w2:getAliveCount() == preCount and w2:isAlive(prePlayerId), "non-numeric defaultMissingSoAValue must fail BEFORE clearing live world")

    -- Real JSON string round-trip test:
    -- Inside UrhoX runtime, uses the real global `cjson` directly;
    -- in standalone Lua 5.4 CLI without cjson, falls back to a real JSON string encoder/parser.
    local jsonLib = _G.cjson
    if not jsonLib then
        local function encodeVal(v)
            local tv = type(v)
            if tv == "number" then
                return tostring(v)
            elseif tv == "boolean" then
                return v and "true" or "false"
            elseif tv == "string" then
                return string.format("%q", v)
            elseif tv == "table" then
                local n = #v
                local isArr = true
                local count = 0
                for k in pairs(v) do
                    count = count + 1
                    if type(k) ~= "number" or k < 1 or k > n or k ~= math.floor(k) then
                        isArr = false
                        break
                    end
                end
                if isArr and count > 0 then
                    local parts = {}
                    for i = 1, n do parts[i] = encodeVal(v[i]) end
                    return "[" .. table.concat(parts, ",") .. "]"
                else
                    local parts = {}
                    for k, val in pairs(v) do
                        parts[#parts + 1] = string.format("%q:%s", tostring(k), encodeVal(val))
                    end
                    return "{" .. table.concat(parts, ",") .. "}"
                end
            end
            return "null"
        end
        local function decodeStr(s)
            if type(s) ~= "string" then error("expected JSON string") end
            local pos, len = 1, #s
            local function skipWs()
                while pos <= len do
                    local c = string.byte(s, pos)
                    if c == 32 or c == 9 or c == 10 or c == 13 then pos = pos + 1 else break end
                end
            end
            local parseVal
            local function parseStr()
                pos = pos + 1
                local out = {}
                while pos <= len do
                    local c = string.sub(s, pos, pos)
                    if c == '"' then pos = pos + 1; return table.concat(out) end
                    if c == '\\' then
                        pos = pos + 1
                        local esc = string.sub(s, pos, pos)
                        out[#out + 1] = (esc == "n" and "\n") or (esc == "t" and "\t") or esc
                    else
                        out[#out + 1] = c
                    end
                    pos = pos + 1
                end
                error("unterminated JSON string")
            end
            parseVal = function()
                skipWs()
                local c = string.sub(s, pos, pos)
                if c == '"' then
                    return parseStr()
                elseif c == "{" then
                    pos = pos + 1
                    local obj = {}
                    skipWs()
                    if string.sub(s, pos, pos) == "}" then pos = pos + 1; return obj end
                    while true do
                        skipWs()
                        if string.sub(s, pos, pos) ~= '"' then error("expected object key") end
                        local k = parseStr()
                        skipWs()
                        if string.sub(s, pos, pos) ~= ":" then error("expected :") end
                        pos = pos + 1
                        obj[k] = parseVal()
                        skipWs()
                        local sep = string.sub(s, pos, pos)
                        if sep == "}" then pos = pos + 1; return obj end
                        if sep ~= "," then error("expected , or }") end
                        pos = pos + 1
                    end
                elseif c == "[" then
                    pos = pos + 1
                    local arr = {}
                    skipWs()
                    if string.sub(s, pos, pos) == "]" then pos = pos + 1; return arr end
                    while true do
                        arr[#arr + 1] = parseVal()
                        skipWs()
                        local sep = string.sub(s, pos, pos)
                        if sep == "]" then pos = pos + 1; return arr end
                        if sep ~= "," then error("expected , or ]") end
                        pos = pos + 1
                    end
                elseif string.sub(s, pos, pos + 3) == "true" then
                    pos = pos + 4; return true
                elseif string.sub(s, pos, pos + 4) == "false" then
                    pos = pos + 5; return false
                elseif string.sub(s, pos, pos + 3) == "null" then
                    pos = pos + 4; return nil
                else
                    local numStr = string.match(s, "^-?%d+%.?%d*[eE]?[+-]?%d*", pos)
                    if not numStr or #numStr == 0 then error("invalid JSON token at " .. tostring(pos)) end
                    pos = pos + #numStr
                    return tonumber(numStr)
                end
            end
            local res = parseVal()
            skipWs()
            if pos <= len then error("trailing JSON characters") end
            return res
        end
        jsonLib = { encode = encodeVal, decode = decodeStr }
    end

    local encoded, idMapJson = ECS.Snapshot.encodeJSON(w1, { soa = { "pos", "hp" }, stores = { "tag_player" } }, jsonLib)
    check(type(encoded) == "string" and #encoded > 20 and string.sub(encoded, 1, 1) == "{", "encodeJSON must emit a valid JSON string")
    local map3, err3 = ECS.Snapshot.decodeJSON(w2, encoded, nil, jsonLib)
    check(err3 == nil and map3 ~= nil and w2:getAliveCount() == 2, "decodeJSON string roundtrip succeeds")
    local rp3 = map3[idMapJson[player]]
    local pi3 = w2:getSoAIndex("pos", rp3)
    check(w2:has("tag_player", rp3) and w2:getSoA("pos").x[pi3] == 10 and w2:getSoA("pos").y[pi3] == 20 and w2:getSoA("pos").rot[pi3] == 0.0, "decodeJSON preserved data and filled added rot default")

    -- Verify malformed JSON string fails safely without clearing live world
    local mapBad, errBad = ECS.Snapshot.decodeJSON(w2, "{bad json", nil, jsonLib)
    check(mapBad == nil and errBad ~= nil and w2:getAliveCount() == 2 and w2:isAlive(rp3), "malformed JSON must fail cleanly without wiping live world")
end

-- 18. Version & unified export check
do
    check(ECS.VERSION == "1.5.0", "ECS.VERSION must be 1.5.0")
    check(ECS.World and ECS.Pool and ECS.SpatialHash and ECS.Events and ECS.Timers and ECS.Snapshot and ECS.Bridge2D and ECS.Bridge3D, "all modules exported")
end

print(string.format("All %d ECS checks passed!", passed))
