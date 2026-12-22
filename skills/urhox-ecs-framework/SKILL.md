---
name: urhox-ecs-framework
version: 1.3.0
updated: 2026-12-22
description: Build and optimize high-performance Entity Component System (ECS) architectures for the UrhoX engine (Lua 5.4) and TapTap Maker games. Use whenever the user builds games with many entities (bullet hell, survivors, RTS, roguelike, physics swarms), optimizes UrhoX frame drops or Lua GC stutters, refactors OOP game loops into data-oriented ECS, or asks for UrhoX ECS architecture, SparseSet/SoA storage, spatial hashing, auto-targeting, zero-GC timers/events, or UrhoX 2D/3D node pooling.
---
# UrhoX High-Performance ECS Framework

A data-oriented, zero-GC-hotspot Entity Component System (ECS) architecture and Lua 5.4 template library built specifically for the UrhoX engine and TapTap Maker.

## When to Use

- Building UrhoX / TapTap Maker games with 200 to 10,000+ active entities (survivors, bullet hell, tower defense, roguelike, swarm simulations).
- Diagnosing or fixing frame-time spikes, Lua 5.4 GC pauses, or C++/Lua bridge bottlenecks in UrhoX.
- Refactoring coupled OOP entity tables or heavy `Scene:CreateChild()` loops into decoupled, cache-friendly ECS modules.
- Setting up reusable 2D (NanoVG / `LOCAL` Node + `StaticSprite2D`) or 3D (`LOCAL` Node + `StaticModel`) render bridges on top of pure Lua simulation state.

## Core Architecture Principles

1. **Packed Integer Entity IDs**: Encode `index` (low 24 bits) and `generation` (next 24 bits) into a single Lua 5.4 64-bit integer `(gen << 24) | idx`. Never allocate a table per entity.
2. **SoA for Hot Numeric Data, SparseSet for General Components**: Store high-frequency numeric fields (`x, y, vx, vy, hp, r`) in parallel flat arrays (Structure of Arrays) so update loops iterate `1..n` with zero hash lookups. Use SparseSet (`dense` + `data` + `sparse`) with O(1) swap-and-pop for general component tables.
3. **Zero-Allocation Hot Loops**: Never construct `{}`, closures, strings (`x .. "," .. y`), or tolua C++ userdata (`Quaternion(...)`, `Color(...)`, `VariantMap()`) inside `Update` or `FixedUpdate` loops. Reuse pre-allocated scratch buffers, cached colors, and `out` tables. (Note: in UrhoX, `Vector2`/`Vector3` are Lua native value types with no C++ userdata GC, but they pass by value—never do `node.position.x = ...`; always write back via `node:SetPosition(...)`.)
4. **Strict Simulation/Render Separation**: Keep all gameplay math in pure Lua ECS systems. Never read/write UrhoX `Node` transforms inside gameplay logic; sync transforms once per frame in a dedicated `render_sync` bridge system.
5. **LOCAL Node Pooling in UrhoX**: UrhoX `CreateChild()` defaults to `REPLICATED`. Always create visual-only pooled nodes with `LOCAL` mode. When recycling prefabs that may contain child rendering components, call `node:SetDeepEnabled(false)` (NOT `SetEnabled(false)`, which leaves child nodes visible!) and restore the subtree with `node:ResetDeepEnabled()` (or `SetDeepEnabled(true)` for single-node/uniformly-enabled trees) upon re-acquire.

## Bundled Assets and References

Copy or require the zero-dependency Lua 5.4 modules from `assets/ecs/` into the target project (for example under `scripts/ecs/`):

- `assets/ecs/init.lua` - Unified module export (`World`, `Pool`, `SpatialHash`, `Events`, `Timers`, `Bridge2D`, `Bridge3D`).
- `assets/ecs/world.lua` - Generational Entity IDs, SparseSet and SoA stores (up to 8 fields), generation-checked read/write/remove APIs (`setSoA`, `setComponent`, `has`, `hasAll`, `getComponent`, `getSoAIndex`, `removeSoA`, `removeComponent`), `getStoreCount()`, `clearStore()`, `World.layerMatch()`, ping-pong deferred destruction (`destroyDeferred` + auto `flush()` after `cleanup` in `World:step()`), generation-preserving `clearEntities()`, phased system scheduler (`addSystem` / `removeSystem`), and fixed-timestep interpolation `getAlpha()`.
- `assets/ecs/pool.lua` - Zero-GC table/object pool with reset callbacks.
- `assets/ecs/spatial_hash.lua` - Zero-GC 2D uniform grid spatial hash with 64-bit packed integer cell keys (±1B cells), reusable buckets, `queryRadius()`, `queryAABB()`, generation-checked `queryCircleExact()`, auto-targeting `queryNearest()`, `shrink()`, and `stats()`.
- `assets/ecs/events.lua` - Zero-GC SoA frame event buffer (`push`, `clear`, `reset`) for hits, damage popups, SFX, and VFX triggers.
- `assets/ecs/timers.lua` - Zero-GC SoA entity timer/cooldown/DOT scheduler (`bindWorld`, `add`, `cancelEntity`, `cancelTag`, `step` into `ECS.Events`, `clear`, `size`).
- `assets/ecs/bridge_2d.lua` - UrhoX 2D render bridge supporting NanoVG single-path batch drawing (`drawNanoVGCircleBatch`, recommended for 500+ entities) and pooled `LOCAL` `StaticSprite2D` nodes (binding `Sprite2D` resources via `SetSprite`) with `bindWorld()` / `releaseAll()`.
- `assets/ecs/bridge_3d.lua` - UrhoX 3D `LOCAL` Node pool bridge with reusable `Quaternion` userdata scratch objects (position, yaw, optional scale) and `bindWorld()` / `releaseAll()`.

Read detailed references when needed:

- `references/urhox-lua54-perf-guide.md` - Lua 5.4 GC tuning, UrhoX C++ binding overhead rules, and profiling checklist.
- `references/architecture-and-patterns.md` - Choosing SoA vs SparseSet, system phase order, event ring buffers, and collision patterns.
- `references/taptap-maker-integration.md` - Integrating ECS cleanly into TapTap Maker's 4-layer project layout (`config.lua`, `state.lua`, `renderer.lua`, `main.lua`) and checking runtime logs.

## Implementation Workflow

### Step 1: Copy and Wire the ECS Core

1. Copy `assets/ecs/` into the project's script folder (e.g. `scripts/ecs/`).
2. Create a single `world` instance inside `state.lua` (or your game bootstrap module).
3. Register hot numeric components with `world:registerSoA(name, fields)` and general components with `world:registerStore(name)`.

```lua
local ECS = require("ecs.init")
local world = ECS.World.new({ maxEntities = 4096 })

-- Hot numeric data in flat Structure-of-Arrays (zero hash lookup in loops)
world:registerSoA("pos", { "x", "y" })
world:registerSoA("vel", { "vx", "vy" })
world:registerSoA("col", { "r", "layer", "mask" })
world:registerSoA("hp",  { "cur", "max" })

-- Cold or sparse gameplay data in SparseSet
world:registerStore("ai")
world:registerStore("tag_bullet")
world:registerStore("tag_enemy")
```

### Step 2: Register Phased Systems

Order systems into deterministic phases so structural mutations never corrupt active iteration:

1. `input` - Sample player input and write target velocity or intent.
2. `fixed_update` - Run movement, AI steering, timers, and physics at a fixed `dt` (e.g. `1 / 60`).
3. `collision` - Rebuild `SpatialHash` and resolve broad-phase + narrow-phase hits; queue dead entities via `world:destroyDeferred(e)`.
4. `cleanup` - Run end-of-tick cleanup systems (e.g. resetting per-tick flags or consuming deferred events). **Do NOT call `world:flush()` inside a `cleanup` system when using `World:step()`** — `World:step()` automatically invokes `world:flush()` right after the `cleanup` phase to compact SparseSets and recycle entity IDs (only call `world:flush()` manually if you drive `world:runPhase()` yourself without `World:step()`).
5. `render_sync` - Sync surviving entity transforms to pooled `Bridge2D` (`StaticSprite2D` nodes) or `Bridge3D` (`LOCAL` `StaticModel` Node pool) scene nodes. **Do NOT issue NanoVG draw calls here** — NanoVG rendering must run inside the `NanoVGRender` event handler wrapped in `nvgBeginFrame` / `nvgEndFrame` (see Step 4).

```lua
world:addSystem("fixed_update", function(w, dt)
    local pos = w:getSoA("pos")
    local vel = w:getSoA("vel")
    local ids = vel.dense
    local vx, vy = vel.vx, vel.vy
    local px, py = pos.x, pos.y
    local pSparse = pos.sparse

    for i = 1, vel.count do
        local pi = pSparse[ids[i] & 0xFFFFFF]
        if pi then
            px[pi] = px[pi] + vx[i] * dt
            py[pi] = py[pi] + vy[i] * dt
        end
    end
end, 10)
```

### Step 3: Add Spatial Hash for O(N) Collision

For bullet hell, survivors, or crowd separation, never write nested O(N^2) loops. Use `ECS.SpatialHash.new(cellSize)` where `cellSize` is roughly `2x` to `4x` the average entity diameter:

1. Call `grid:clear()` at the start of the collision phase (resets bucket counts to `0` without reallocating tables).
2. Insert active colliders via `grid:insert(entityId, x, y)`.
3. Query neighbors with a reusable scratch table:
   - Broad-phase AABB candidates: `local n = grid:queryRadius(x, y, radius, hits)`
   - Exact circle filter (generation-checked against `pos`): `local n = grid:queryCircleExact(x, y, radius, pos, hits)`
   - Auto-aim / tower targeting: `local targetId, distSq = grid:queryNearest(x, y, maxRadius, pos, filterFn)`
   - Bitwise collision filtering: `World.layerMatch(layerA, maskA, layerB, maskB)`
4. For entity cooldowns, DOT ticks, or wave spawns without closure GC, use `ECS.Timers.new({ maxTimers = 2048 })`, call `timers:bindWorld(world)`, schedule with `timers:add(entityId, tag, delay, interval, repeats)`, and tick with `timers:step(dt, events)`.

### Step 4: Connect the UrhoX Render Bridge

- **2D high-density (500+ bullets/enemies)**: Use `Bridge2D` in NanoVG mode with **single-path batching** (`bridge:drawNanoVGCircleBatch(vg, world, "tag_bullet", "pos", 4.0, cachedColor)`). Always cache `nvgRGBA(...)` colors at module/init level and issue one `nvgBeginPath` / `nvgFill` per entity type instead of per entity. **Crucial UrhoX lifecycle**: subscribe with `SubscribeToEvent(vg, "NanoVGRender", "HandleNanoVGRender")` and wrap all NanoVG draw calls inside `nvgBeginFrame(vg, width, height, dpr)` and `nvgEndFrame(vg)` (never call NanoVG drawing from `Update` or `world:step()`'s `render_sync` phase, or nothing renders):

```lua
local vg = nvgCreate(1)

local function HandleNanoVGRender(eventType, eventData)
    local graphics = GetGraphics()
    local dpr = graphics:GetDPR()
    local width = graphics:GetWidth() / dpr
    local height = graphics:GetHeight() / dpr

    nvgBeginFrame(vg, width, height, dpr)
    renderer.drawNanoVG(vg, state.world)
    nvgEndFrame(vg)
end

-- Declare the handler BEFORE subscribing (or use a global function defined above Start())
SubscribeToEvent(vg, "NanoVGRender", HandleNanoVGRender)
```

- **2D `StaticSprite2D` / 3D `StaticModel` node pools**: Use `Bridge2D` (`mode = "static_sprite2d"`) or `Bridge3D`. In UrhoX, **`Sprite2D` is a `Resource`**, NOT a scene component — your 2D factory must attach a **`StaticSprite2D`** component (`node:CreateComponent("StaticSprite2D", LOCAL)`) and bind a `Sprite2D` resource (`comp:SetSprite(cache:GetResource("Sprite2D", path))`). Call `bridge:bindWorld(world)` once to wire automatic generation-safe node recycling on entity destroy (`SetDeepEnabled(false)` on recycle, `ResetDeepEnabled()` on acquire), pre-warm pools at startup (`bridge:prewarm(prefabKey, count)`), and call `bridge:releaseAll()` on scene reset.
- **Frame events (hits/damage/SFX)**: Use `ECS.Events.new({ maxEvents = 1024 })` to push scalar event payloads in collision/update systems, consume in VFX/UI/SFX systems, and call `events:clear()` once per frame (zero GC).

### Step 5: Verify Performance and Runtime Cleanliness

1. Run `scripts/test_ecs.lua` and `scripts/benchmark.lua` (in Lua 5.4 or inside UrhoX startup hook) to verify stale-ID safety, chained `flush()`, spatial-hash accuracy, spawn/death churn, and frame-time budgets (16.6 ms for 60 FPS).
2. Check `grid:stats()` (`activeCells`, `cachedBuckets`, `maxBucketSize`) and adjust `cellSize` so average bucket occupancy stays small; call `grid:shrink()` between waves if entities travel across large open maps.
3. Check Lua memory delta over 600 frames (`collectgarbage("count")`). Steady-state frame allocation in hot loops should remain near 0 KB/frame.
4. In TapTap Maker, build, run a preview playtest, and inspect the runtime output in the platform's preview/debug log panel (without accessing files outside the project workspace) to confirm zero runtime errors and stable frame pacing.

## Gotchas

- **Mutating stores during iteration**: Calling `world:destroy(e)` or `world:removeComponent(name, e)` directly inside a `1..count` loop swaps the last element into the current slot and can skip an entity. Always call `world:destroyDeferred(e)` inside systems and let `World:step()` invoke `world:flush()` automatically after the `cleanup` phase (or call `world:flush()` once yourself if driving `runPhase()` manually).
- **UrhoX `REPLICATED` node default**: Calling `scene:CreateChild("Unit")` without specifying `LOCAL` creates replicated nodes and triggers unnecessary networking/scene overhead. Always pass `LOCAL` for visual pool nodes.
- **Per-frame `Quaternion` / `Color` userdata allocation & `Vector3` value semantics**: In UrhoX, `Vector2`/`Vector3` are Lua native value types (no C++ userdata GC, pass-by-value—so `node.position.x = 10` loses the write; always call `node:SetPosition(...)`), whereas `Quaternion(...)`, `Color(...)`, and `nvgRGBA(...)` allocate objects if called per entity per frame. Reuse a single scratch `Quaternion` via `q:FromEulerAngles(...)` and cache `Color` / `nvgRGBA` objects.
- **Calling NanoVG outside `NanoVGRender` or omitting `nvgBeginFrame`/`nvgEndFrame`**: Drawing inside `Update` / `render_sync` will NOT display anything on screen in UrhoX. Always subscribe via `SubscribeToEvent(vg, "NanoVGRender", ...)` and surround draw calls with `nvgBeginFrame(vg, width, height, dpr)` and `nvgEndFrame(vg)`.
- **Confusing `Sprite2D` (Resource) with `StaticSprite2D` (Component)**: Calling `node:CreateComponent("Sprite2D", LOCAL)` fails because `Sprite2D` is a `Resource` loaded via `cache:GetResource("Sprite2D", path)`. Always create a `StaticSprite2D` component on the `LOCAL` node and call `staticSprite:SetSprite(sprite2dRes)`.
- **Using `SetEnabled(false)` on multi-node prefabs**: `node:SetEnabled(false)` does NOT disable child nodes' rendering components. Always recycle pooled prefabs with `node:SetDeepEnabled(false)` and restore them with `node:ResetDeepEnabled()` (built into `Bridge2D` and `Bridge3D`).
- **Writing components with stale entity IDs**: `World:setSoA` and `World:setComponent` validate `isAlive(entityId)` (including generation) and return `nil` on dead/stale IDs so recycled slots are never corrupted. Always check return values or avoid retaining raw IDs without validity checks.
- **Per-entity NanoVG draw calls & color allocation**: Calling `nvgBeginPath()` + `nvgFillColor(nvgRGBA(...))` + `nvgFill()` inside a 1,000-entity loop wastes 5x-15x draw overhead and allocates colors every frame. Cache `nvgRGBA` colors and batch same-color shapes into a single `nvgBeginPath()` / `nvgFill()` (or use `Bridge2D:drawNanoVGCircleBatch`).
- **String keys in Spatial Hash**: Never key spatial grid cells with `cx .. "," .. cy`. String interning in Lua 5.4 allocates memory and hashes strings every frame. Always pack 64-bit integer keys `((cx & 0x7FFFFFFF) << 31) | (cy & 0x7FFFFFFF)`.
- **Resetting `generations` on restart**: Never wipe generation counters inside `clearEntities()`; doing so lets pre-restart cached IDs falsely pass `isAlive()`. `World:clearEntities()` preserves and increments generations automatically.
- **TapTap Maker cloud Skill upload constraints**: When uploading to TapTap Maker `文档 / Skill -> Skill`, omit shell scripts (`.sh`) and nested `.zip` archives; upload plain `.md`/`.lua` files directly (each file ≤ 500 KB).
- **Over-engineering small games**: If a scene has fewer than 50 static objects (e.g. a card UI or narrative shop), plain decoupled tables are simpler. Use this ECS framework when entity counts, projectile density, or system combinations justify data-oriented storage.
