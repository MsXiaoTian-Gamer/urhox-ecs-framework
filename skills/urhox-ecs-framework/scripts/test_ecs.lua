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
    check(w:getComponent("info", e2).name == "new", "e2 component must remain intact")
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
            enabled = true,
            x = 0, y = 0, z = 0,
            SetEnabled = function(self, flag) self.enabled = flag end,
            SetPosition = function(self, v) self.x, self.y, self.z = v.x, v.y, v.z end,
            SetPosition2D = function(self, x, y) self.x, self.y = x, y end,
        }
    end

    local w = ECS.World.new({ maxEntities = 16 })
    w:registerSoA("pos", { "x", "y", "z" })
    local b2 = ECS.Bridge2D.new({ mode = "sprite2d" })
    b2:registerPrefab("unit", makeMockNode)
    b2:prewarm("unit", 2)
    b2:bindWorld(w)

    local a = w:spawn()
    local nodeA = b2:acquireNode(a, "unit")
    check(nodeA.enabled == true, "acquired node must be enabled")
    w:destroy(a)
    check(nodeA.enabled == false, "bindWorld must auto-release on destroy")

    local b = w:spawn()
    local nodeB = b2:acquireNode(b, "unit")
    b2:release(a) -- stale ID!
    check(nodeB.enabled == true, "stale release must NOT disable new entity's node")
    local released = b2:releaseAll()
    check(released == 1 and nodeB.enabled == false, "releaseAll must recycle active node")
end

print(string.format("All %d ECS checks passed!", passed))
