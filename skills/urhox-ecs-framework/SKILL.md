---
name: urhox-ecs-framework
version: 1.5.0
updated: 2026-12-28
description: Build and optimize high-performance Entity Component System (ECS) architectures for the UrhoX engine (Lua 5.4) and TapTap Maker games. Use whenever the user builds games with many entities (bullet hell, survivors, RTS, roguelike, tower defense, physics swarms), optimizes UrhoX frame drops or Lua GC stutters, refactors OOP game loops into data-oriented ECS, or asks for UrhoX ECS architecture, SparseSet/SoA storage, spatial hashing, auto-targeting, zero-GC timers/events, cjson ECS snapshots, or UrhoX 2D/3D node pooling and StaticModelGroup instancing.
---
# UrhoX High-Performance ECS Framework

A data-oriented, zero-GC-hotspot Entity Component System (ECS) architecture and Lua 5.4 template library built specifically for the UrhoX engine and TapTap Maker.

## Scenario Decision Matrix

Choose the right rendering and architecture tier before writing code:

| Scenario / Entity Count | Recommended Architecture | Render Bridge / Engine Path |
| :--- | :--- | :--- |
| `< 50` static/UI entities (card games, narrative shops) | Plain decoupled Lua tables (skip ECS) | `urhox-libs/UI` or direct `Node` |
| `200 .. 5,000+` 2D bullets / enemies / orbs | `World` (SoA) + `SpatialHash` + `Timers` + `Events` | `Bridge2D` NanoVG batch (`drawNanoVGCircleBatch` / `RectBatch` / `HealthBars` + `viewBounds` + `nvgSetRenderOrder`) |
| `50 .. 500` 2D sprite characters | `World` (SoA + SparseSet) + `prev_pos` interpolation | `Bridge2D` (`static_sprite2d` `LOCAL` Node pool) or `urhox-libs/Sprite` |
| `50 .. 500` heterogeneous 3D units | `World` (SoA) + `SpatialHash` (XZ plane) | `Bridge3D` (`LOCAL` `StaticModel` Node pool + `SetDeepEnabled`) |
| `500 .. 3,000+` identical 3D swarm units | `World` (SoA) + `SpatialHash` (XZ plane) | `Bridge3D:registerInstancedGroup()` (`StaticModelGroup` GPU instancing) |
| Refactoring an already-lagging OOP project | Incremental 4-step migration | Read `references/refactoring-oop-to-ecs.md` first |

## Core Architecture Principles

1. **Packed Integer Entity IDs**: Encode `index` (low 24 bits) and `generation` (next 24 bits) into a single Lua 5.4 64-bit integer `(gen << 24) | idx`. Never allocate a table per entity.
2. **SoA for Hot Numeric Data, SparseSet for General Components**: Store high-frequency numeric fields (`x, y, vx, vy, hp, r`, 1..8 fields enforced) in parallel flat arrays (SoA) so hot loops iterate `1..n` with zero hash lookups. Use SparseSet (`dense` + `data` + `sparse`) with O(1) swap-and-pop for tags, AI tables, and configs. Drive multi-component loops from the sparsest store (`world:smallestStore(...)`).
3. **Zero-Allocation Hot Loops**: Never construct `{}`, closures, strings (`x .. "," .. y`), or tolua C++ userdata (`Quaternion(...)`, `Color(...)`, `VariantMap()`) inside `Update` or `FixedUpdate` loops. Reuse pre-allocated scratch buffers, cached colors, and `out` tables. (In UrhoX, `Vector2`/`Vector3` are Lua native value types with no C++ userdata GC, passed by value—never do `node.position.x = ...`; always write back via `node:SetPosition(...)`.)
4. **Strict Simulation/Render Separation**: Keep all gameplay math in pure Lua ECS systems. Sync transforms once per frame in `render_sync` (with optional `prev_pos` + `world:getAlpha()` interpolation for 90/120Hz screens).
5. **LOCAL Node Pooling & GPU Instancing in UrhoX**: Always create visual-only pooled nodes with `LOCAL` mode. Recycle prefabs with `node:SetDeepEnabled(false)` (NOT `SetEnabled(false)`) and restore with `node:ResetDeepEnabled()`. For 500+ identical 3D meshes, attach lightweight transform-only `LOCAL` nodes to a UrhoX `StaticModelGroup` via `Bridge3D:registerInstancedGroup()`.

## Bundled Assets and References

Copy or require the zero-dependency Lua 5.4 modules from `assets/ecs/` into the project (e.g. `scripts/ecs/`):

- `assets/ecs/init.lua` - Unified module export (`VERSION = "1.5.0"`, `World`, `Pool`, `SpatialHash`, `Events`, `Timers`, `Snapshot`, `Bridge2D`, `Bridge3D`).
- `assets/ecs/world.lua` - Generational Entity IDs, validated SoA (1..8 fields) & SparseSet stores, generation-checked read/write/remove APIs, `hasAll()`, `smallestStore()`, `getStoreCount()`, `clearStore()`, `World.layerMatch()`, ping-pong `destroyDeferred()` + auto `flush()` after `cleanup` in `World:step()`, `setTimeScale()` / `setPaused()` / `maxDt`, `setPhaseObserver()` (for `urhox-libs/Profiler`), `stats()`, and fixed-timestep `getAlpha()`.
- `assets/ecs/pool.lua` - Zero-GC table/object pool with reset callbacks.
- `assets/ecs/spatial_hash.lua` - Zero-GC 2D uniform grid spatial hash with 64-bit packed integer keys (±1B cells), point `insert()` and multi-cell `insertAABB()` / `insertCircle()` with automatic zero-GC stamp deduplication, `queryRadius()` / `queryAABB()` / `queryCircleExact()` / `queryNearest()` with optional `excludeId`, `shrink()`, and `stats()`.
- `assets/ecs/events.lua` - Zero-GC SoA frame event buffer (`push`, `clear`, `reset`) for hits, damage popups, `SoundPlayer` SFX, and VFX triggers.
- `assets/ecs/timers.lua` - Zero-GC SoA entity timer/cooldown/DOT scheduler (`bindWorld`, `add`, `upsert`, `getRemaining`, `has`, `cancelEntity`, `cancelTag`, `cancelByTag`, `step` into `ECS.Events`, `clear`, `size`).
- `assets/ecs/snapshot.lua` - Pure-data ECS save/load serializer (`export`, `validate`, `import`, `encodeJSON`, `decodeJSON`) built for UrhoX's global `cjson` (dense 1-based arrays avoiding RapidJSON `%g` numeric key precision loss, atomic pre-validation before `clearEntities()`, automatic ID remapping, resilient to SoA column additions/reordering with automatic numeric default fill via `opts.soaDefaults` / `0.0`).
- `assets/ecs/bridge_2d.lua` - UrhoX 2D render bridge: NanoVG single-path batching (`drawNanoVGCircleBatch`, `drawNanoVGRectBatch`, 2-pass `drawNanoVGHealthBars`, all with optional `viewBounds` culling and `prev_pos` interpolation) and pooled `LOCAL` `StaticSprite2D` nodes (`syncSprites` with optional `prev_pos` interpolation, `bindWorld`, `releaseAll`).
- `assets/ecs/bridge_3d.lua` - UrhoX 3D render bridge supporting both `LOCAL` `StaticModel` Node pools (`registerPrefab`) and `StaticModelGroup` GPU instancing (`registerInstancedGroup`), with reusable `Quaternion` userdata (`pitch`/`yaw`/`roll` 3-axis Euler, inline uniform scale or separate `scaleStoreName` for non-uniform 3-axis scale within the 8-field SoA limit), `prev_pos` interpolation, `bindWorld()`, and `releaseAll()`.

Read detailed references when needed:

- `references/urhox-lua54-perf-guide.md` - Lua 5.4 GC tuning, UrhoX C++ binding overhead rules, `urhox-libs/Profiler` wiring, and profiling checklist.
- `references/architecture-and-patterns.md` - SoA vs SparseSet, system phases, `Timers`/`Events`/`SoundPlayer` patterns, multi-cell `SpatialHash`, `StaticModelGroup`, and `Snapshot` persistence.
- `references/taptap-maker-integration.md` - TapTap Maker 4-layer layout, NanoVG + `urhox-libs/UI` `nvgSetRenderOrder` coexistence, `cjson` cloud/file saves, headless Lua tests, and SkillHub publishing rules.
- `references/refactoring-oop-to-ecs.md` - Safe 4-step playbook for migrating an existing slow OOP TapTap Maker game into ECS without breaking gameplay.

## Implementation Workflow

### Step 1: Copy and Wire the ECS Core

1. Copy `assets/ecs/` into the project's script folder (e.g. `scripts/ecs/`).
2. Create a single `world` instance inside `state.lua` (or your game bootstrap module).
3. Register hot numeric components with `world:registerSoA(name, fields)` (1..8 fields) and general/tag components with `world:registerStore(name)`.

```lua
local ECS = require("ecs.init")
local world = ECS.World.new({ maxEntities = 4096, fixedDt = 1 / 60 })

world:registerSoA("prev_pos", { "x", "y" }) -- optional: enables 90/120Hz render interpolation
world:registerSoA("pos",      { "x", "y" })
world:registerSoA("vel",      { "vx", "vy" })
world:registerSoA("col",      { "r", "layer", "mask" })
world:registerSoA("hp",       { "cur", "max" })

world:registerStore("ai")
world:registerStore("tag_bullet")
world:registerStore("tag_enemy")
```

### Step 2: Register Phased Systems

Order systems into deterministic phases so structural mutations never corrupt active iteration:

1. `input` - Sample player input (always runs even when `world:setPaused(true)`).
2. `fixed_update` - Snapshot `prev_pos` (order 5), run movement/AI/lifetimes/timers at fixed `dt`. Pause menus or upgrade popups simply call `world:setPaused(true)`; hitstop/slow-mo uses `world:setTimeScale(0.2)`.
3. `collision` - Rebuild `SpatialHash` and resolve broad-phase + narrow-phase hits; queue dead entities via `world:destroyDeferred(e)`.
4. `cleanup` - Reset per-tick flags or consume deferred state. **Do NOT call `world:flush()` inside a `cleanup` system when using `World:step()`** — `World:step()` invokes `world:flush()` automatically right after `cleanup`.
5. `render_sync` - Sync surviving entity transforms to pooled `Bridge2D` (`StaticSprite2D`) or `Bridge3D` (`StaticModel` / `StaticModelGroup`) scene nodes, and consume `events` for `urhox-libs/Audio/SoundPlayer` SFX / VFX. **Do NOT issue NanoVG draw calls here** — NanoVG rendering must run inside `NanoVGRender` (Step 4).

```lua
world:addSystem("fixed_update", function(w, dt)
    local pos = w:getSoA("pos")
    local vel = w:getSoA("vel")
    local ids = vel.dense
    local vx, vy = vel.vx, vel.vy
    local px, py = pos.x, pos.y
    local pSparse, pDense = pos.sparse, pos.dense

    for i = 1, vel.count do
        local id = ids[i]
        local pi = pSparse[id & 0xFFFFFF]
        if pi and pDense[pi] == id then
            px[pi] = px[pi] + vx[i] * dt
            py[pi] = py[pi] + vy[i] * dt
        end
    end
end, 10)
```

### Step 3: Spatial Hash, Timers & Collision Layers

1. Use `ECS.SpatialHash.new(cellSize)` (`cellSize` ≈ `2x..4x` average entity diameter). Call `grid:clear()` once per collision tick.
2. Insert targets: use `grid:insert(e, x, y)` for point-inserted units (keep track of their max collision radius `maxPointTargetR`), and `grid:insertCircle(e, x, y, targetR)` / `grid:insertAABB(...)` for large bosses or obstacles larger than `cellSize` (zero-GC stamp deduplication activates automatically).
3. Query with reusable scratch tables and optional self-exclusion:
   - Broad-phase circle-vs-circle hits: when targets use point `insert()` (or in a mixed grid of point units + `insertCircle` bosses), query with **`bulletR + maxPointTargetR`**: `grid:queryRadius(bx, by, bulletR + maxPointTargetR, hits, selfId)`, then narrow-phase check `(dx*dx + dy*dy) <= (bulletR + col.r[ci])^2`. (Passing only `bulletR` is valid ONLY when every target in the grid was inserted via `insertCircle(e, x, y, targetR)`.)
   - Exact center-point circle filter (AOE/pickups checking entity center `<= radius`, without adding target radius): `grid:queryCircleExact(x, y, radius, pos, hits, selfId)`
   - Auto-aim / tower targeting: `grid:queryNearest(x, y, maxRadius, pos, filterFn, selfId)`
   - Bitwise layers: `ECS.World.layerMatch(layerA, maskA, layerB, maskB)`
4. Use `ECS.Timers.new({ maxTimers = 2048 })` with `timers:bindWorld(world)` for weapon cooldowns, DOTs, and wave spawns:
   - Refresh buffs/DOTs without stacking via `timers:upsert(e, tag, delay, interval, repeats)`.
   - Read remaining HUD cooldown via `timers:getRemaining(e, tag)`.
   - Advance via `timers:step(dt, events)` so triggers flow into `ECS.Events` with zero closures.

### Step 4: Connect UrhoX Render Bridges & Persistence

- **2D high-density (NanoVG + `urhox-libs/UI` coexistence)**:
  - Subscribe with `SubscribeToEvent(vg, "NanoVGRender", HandleNanoVGRender)` and wrap draws in `nvgBeginFrame` / `nvgEndFrame`.
  - Call `nvgSetRenderOrder(vg, 0)` inside `Start()` (NEVER inside `NanoVGRender`!) so gameplay renders cleanly **below** `urhox-libs/UI` (`999990`) and `VirtualControls/GameHUD` (`999999`).
  - Use `Bridge2D:drawNanoVGCircleBatch`, `drawNanoVGRectBatch`, and 2-pass `drawNanoVGHealthBars` with a reusable `viewBounds` table (viewport culling) and optional `"prev_pos"` interpolation.
- **2D `StaticSprite2D` / 3D `StaticModel` & `StaticModelGroup`**:
  - In UrhoX, `Sprite2D` is a `Resource`, NOT a component — attach `StaticSprite2D` (`LOCAL`) and call `comp:SetSprite(cache:GetResource("Sprite2D", path))`.
  - For 500..3,000+ identical 3D units, register a UrhoX `StaticModelGroup` with `bridge3d:registerInstancedGroup("minion", group)` instead of creating individual `StaticModel` components.
  - Always call `bridge:bindWorld(world)`, pre-warm pools at startup, pass `"prev_pos"` to `syncSprites`/`syncTransforms` for 90/120Hz smoothness, and call `bridge:releaseAll()` on scene reset.
- **Save / Load Snapshots (`ECS.Snapshot` + UrhoX `cjson`)**:
  - Export only pure-data stores (`ECS.Snapshot.encodeJSON(world, { soa = {...}, stores = {...} })`), never render handles or UrhoX userdata. On load (`decodeJSON`), use the returned `logicalToId` table to remap saved references like `playerId`, then re-acquire pooled render nodes.

### Step 5: Verify Performance, Profiling & Cleanliness

1. Run `scripts/test_ecs.lua` (18 assertion groups) and `scripts/benchmark.lua` (via Lua 5.4 or UrhoX headless script) to confirm stale-ID safety, multi-cell dedup, snapshot round-trips, and steady-state GC `< 0.5 KB/frame`.
2. In TapTap Maker dev builds, attach `urhox-libs/Profiler` to `world:setPhaseObserver(beforeFn, afterFn)` and inspect `world:stats(scratchStats)` + `grid:stats()`.
3. Inspect TapTap Maker's preview/debug log panel to confirm zero runtime errors, zero `nvgSetRenderOrder` warnings, and stable frame pacing.

## Gotchas

- **Mutating stores during iteration**: Always call `world:destroyDeferred(e)` inside systems; let `World:step()` invoke `world:flush()` automatically after `cleanup`.
- **SoA 8-field limit & reserved names**: `registerSoA` enforces `1..8` fields and forbids internal keys (`dense`, `sparse`, `count`, `name`, `fields`, `fieldCount`). Split wider components across two SoA stores (e.g. `pos` + `combat`).
- **Calling `nvgSetRenderOrder` inside `NanoVGRender`**: UrhoX rejects render-order changes during render callbacks (`Cannot modify render order during rendering callback`). Always call `nvgSetRenderOrder(vg, order)` once in `Start()` or `Update()`.
- **Calling NanoVG outside `NanoVGRender` or omitting `nvgBeginFrame`/`nvgEndFrame`**: Drawing inside `Update` / `render_sync` displays nothing on screen.
- **Confusing `Sprite2D` (Resource) with `StaticSprite2D` (Component)**: Create `StaticSprite2D` (`LOCAL`) and assign the `Sprite2D` resource via `:SetSprite(...)`.
- **UrhoX `REPLICATED` node default & `SetEnabled(false)`**: Always pass `LOCAL` when creating visual pool nodes, and recycle with `SetDeepEnabled(false)` / `ResetDeepEnabled()` (built into `Bridge2D`/`Bridge3D`).
- **Per-frame `Quaternion` / `Color` / `nvgRGBA` allocation & `Vector3` value semantics**: Reuse scratch `Quaternion` via `FromEulerAngles(...)` and cache `nvgRGBA` / `Color`. Never mutate `node.position.x = ...` directly; always call `node:SetPosition(...)`.
- **String keys in SpatialHash or RapidJSON numeric map keys**: Never use `cx .. "," .. cy` in spatial hashing, and never serialize sparse numeric-keyed tables with UrhoX `cjson` (keys > 6 digits lose precision via `%g`); use `ECS.Snapshot` dense arrays.
- **TapTap Maker cloud SkillHub constraints**: Upload only plain `.md` and `.lua` files directly into your cloud Skill folder (omit `.sh` scripts and nested `.zip` archives; keep every file ≤ 500 KB).
