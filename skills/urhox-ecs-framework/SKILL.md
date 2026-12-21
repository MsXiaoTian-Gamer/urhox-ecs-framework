---
name: urhox-ecs-framework
description: Build and optimize high-performance Entity Component System (ECS) architectures for the UrhoX engine (Lua 5.4) and TapTap Maker games. Use whenever the user builds games with many entities (bullet hell, survivors, RTS, roguelike, physics swarms), optimizes UrhoX frame drops or Lua GC stutters, refactors OOP game loops into data-oriented ECS, or asks for UrhoX ECS architecture, SparseSet/SoA storage, spatial hashing, or UrhoX 2D/3D node pooling.
---
# UrhoX High-Performance ECS Framework

A data-oriented, zero-GC-hotspot Entity Component System (ECS) architecture and Lua 5.4 template library built specifically for the UrhoX engine and TapTap Maker.

## When to Use

- Building UrhoX / TapTap Maker games with 200 to 10,000+ active entities (survivors, bullet hell, tower defense, roguelike, swarm simulations).
- Diagnosing or fixing frame-time spikes, Lua 5.4 GC pauses, or C++/Lua bridge bottlenecks in UrhoX.
- Refactoring coupled OOP entity tables or heavy `Scene:CreateChild()` loops into decoupled, cache-friendly ECS modules.
- Setting up reusable 2D (NanoVG / Sprite2D) or 3D (`LOCAL` Node + `StaticModel`) render bridges on top of pure Lua simulation state.

## Core Architecture Principles

1. **Packed Integer Entity IDs**: Encode `index` (low 24 bits) and `generation` (next 24 bits) into a single Lua 5.4 64-bit integer `(gen << 24) | idx`. Never allocate a table per entity.
2. **SoA for Hot Numeric Data, SparseSet for General Components**: Store high-frequency numeric fields (`x, y, vx, vy, hp, r`) in parallel flat arrays (Structure of Arrays) so update loops iterate `1..n` with zero hash lookups. Use SparseSet (`denseEntities` + `denseData` + `sparse`) with O(1) swap-and-pop for general component tables.
3. **Zero-Allocation Hot Loops**: Never construct `{}`, closures, strings (`x .. "," .. y`), or UrhoX `Vector3()`/`Quaternion()` userdata inside `Update` or `FixedUpdate` loops. Reuse pre-allocated scratch buffers and `out` tables.
4. **Strict Simulation/Render Separation**: Keep all gameplay math in pure Lua ECS systems. Never read/write UrhoX `Node` transforms inside gameplay logic; sync transforms once per frame in a dedicated `render_sync` bridge system.
5. **LOCAL Node Pooling in UrhoX**: UrhoX `CreateChild()` defaults to `REPLICATED`. Always create visual-only pooled nodes with `LOCAL` mode and toggle `SetEnabled(false)` / off-screen parking instead of creating and destroying nodes mid-frame.

## Bundled Assets and References

Copy or require the zero-dependency Lua 5.4 modules from `assets/ecs/` into the target project (for example under `scripts/ecs/`):

- `assets/ecs/init.lua` - Unified module export (`World`, `Pool`, `SpatialHash`, `Bridge2D`, `Bridge3D`).
- `assets/ecs/world.lua` - Generational Entity IDs, SparseSet and SoA component stores, deferred destruction (`destroyDeferred` + `flush`), and phased system scheduling.
- `assets/ecs/pool.lua` - Zero-GC table/object pool with reset callbacks.
- `assets/ecs/spatial_hash.lua` - Zero-GC 2D uniform grid spatial hash with integer cell keys and reusable buckets.
- `assets/ecs/bridge_2d.lua` - UrhoX 2D render bridge supporting both NanoVG batch drawing (recommended for 500+ entities) and pooled `LOCAL` Sprite2D nodes.
- `assets/ecs/bridge_3d.lua` - UrhoX 3D `LOCAL` Node pool bridge with reusable `Vector3` scratch objects.

Read detailed references when needed:

- `references/urhox-lua54-perf-guide.md` - Lua 5.4 GC tuning, UrhoX C++ binding overhead rules, and profiling checklist.
- `references/architecture-and-patterns.md` - Choosing SoA vs SparseSet, system phase order, event ring buffers, and collision patterns.
- `references/taptap-maker-integration.md` - Integrating ECS cleanly into TapTap Maker's 4-layer project layout (`config.lua`, `state.lua`, `renderer.lua`, `main.lua`) and checking `runtime.log`.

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
4. `cleanup` - Call `world:flush()` once to compact SparseSets and recycle entity IDs.
5. `render_sync` - Push surviving positions to `Bridge2D` (NanoVG / Sprite2D) or `Bridge3D` (`LOCAL` Node pool).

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
3. Query neighbors with a reusable scratch table `local hits = {}; local n = grid:queryRadius(x, y, radius, hits)`.

### Step 4: Connect the UrhoX Render Bridge

- **2D high-density (500+ bullets/enemies)**: Use `Bridge2D` in NanoVG mode. Iterate the `pos` SoA arrays directly inside your NanoVG draw callback. Zero UrhoX `Node` objects are created for bullets or enemies.
- **2D sprite / 3D meshes**: Use `Bridge2D` Sprite2D mode or `Bridge3D`. Pre-warm node pools at scene startup (`bridge:prewarm(prefabKey, count)`). Sync only active entities each frame using reusable `Vector3` scratch userdata.

### Step 5: Verify Performance and Runtime Cleanliness

1. Run `scripts/benchmark.lua` (in Lua 5.4 or inside UrhoX startup hook) to verify entity spawn, movement, spatial-hash query, and teardown budgets stay under target frame time (16.6 ms for 60 FPS).
2. Check Lua memory delta over 600 frames (`collectgarbage("count")`). Steady-state frame allocation in hot loops should remain near 0 KB/frame.
3. In TapTap Maker, build and inspect `.maker/logs/runtime/runtime.log` to confirm zero runtime errors and stable frame pacing.

## Gotchas

- **Mutating stores during iteration**: Calling `world:destroy(e)` or `world:removeComponent(e, name)` directly inside a `1..count` loop swaps the last element into the current slot and can skip an entity. Always call `world:destroyDeferred(e)` inside systems and let `world:flush()` run in the `cleanup` phase.
- **UrhoX `REPLICATED` node default**: Calling `scene:CreateChild("Unit")` without specifying `LOCAL` creates replicated nodes and triggers unnecessary networking/scene overhead. Always pass `LOCAL` for visual pool nodes.
- **Per-frame `Vector3` allocation**: Calling `node:SetPosition(Vector3(x, y, z))` inside a 1,000-entity loop creates 1,000 C++ userdata objects per frame and triggers GC stutters. Reuse a single module-level `local scratchVec3 = Vector3(0, 0, 0)` and mutate `scratchVec3.x`, `scratchVec3.y`, `scratchVec3.z`.
- **String keys in Spatial Hash**: Never key spatial grid cells with `cx .. "," .. cy`. String interning in Lua 5.4 allocates memory and hashes strings every frame. Always pack `(cx + 32768) * 65536 + (cy + 32768)` into an integer key.
- **Over-engineering small games**: If a scene has fewer than 50 static objects (e.g. a card UI or narrative shop), plain decoupled tables are simpler. Use this ECS framework when entity counts, projectile density, or system combinations justify data-oriented storage.
