--- UrhoX ECS Framework Automated Self-Test (Lua 5.4)
--- Run with: lua5.4 skills/urhox-ecs-framework/scripts/test_ecs.lua

package.path = "./skills/urhox-ecs-framework/assets/?.lua;./assets/?.lua;./scripts/?.lua;" .. package.path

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
    check(timers:add(e1, 10, 0.5), "one-shot timer added")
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

print(string.format("All %d ECS checks passed!", passed))
