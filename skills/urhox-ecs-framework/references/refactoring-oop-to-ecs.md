# 旧项目 OOP → ECS 渐进式重构剧本

当一个已经可以玩的 TapTap 制造（UrhoX）项目出现「同屏实体一多就掉帧 / GC 卡顿 / 碰撞成 O(N²)」时，**不要推倒重写整个游戏**。严格按以下 4 步做渐进式迁移，每完成一步都可独立验证、随时回滚。

---

## 第 0 步：识别哪些模块「值得」迁入 ECS

先对现有对象分类，只迁高频热点实体，不动低频 UI 与剧情逻辑：

| 对象类型 | 是否迁入 ECS | 原因 |
| :--- | :--- | :--- |
| 子弹、敌人、经验球、掉落物、小兵、粒子（> 50 个） | **必须迁入** | 帧耗时与 GC 尖刺的绝对主因 |
| 主角、少量 Boss（1~5 个） | **可选（推荐纳入 `pos`/`hp` 以便统一碰撞）** | 复杂动画/状态机仍可保留独立 `Node` |
| UI 弹窗、商店、背包、剧情对话、全局关卡状态 | **不要迁入** | 低频逻辑强行 ECS 化只会徒增复杂度 |

---

## 第 1 步：引入 `World` 并抽离高频数值为 SoA（不改渲染）

先保持旧的渲染或节点不变，只把移动/血量/寿命的高频字段迁进 SoA：

1. 将 `assets/ecs/` 复制到 `scripts/ecs/`，在 `state.lua` 创建 `world` 并注册 `pos`、`vel`、`hp`、`life` 等 SoA 存储。
2. 改造 `spawnBullet` / `spawnEnemy`：由 `world:spawn()` 分配整数 ID，写入 SoA（如果旧代码还需要实体对象表，可暂时把旧表挂在 `world:registerStore("legacy_meta")` 里过渡）。
3. 把原来的 `for _, e in ipairs(enemies) do ... end` 移动循环改写为 `fixed_update` 系统遍历 SoA 紧凑数组，把直接 `table.remove(enemies, i)` 替换为 `world:destroyDeferred(id)`。

**本步验收**：玩法行为与重构前完全一致，删除实体不再出现跳帧漏更新。

---

## 第 2 步：用 `SpatialHash` + `Timers` 消除 O(N²) 与闭包 GC

1. 找到所有双层嵌套碰撞循环（如子弹 × 敌人、敌人 × 敌人推挤、塔防找最近目标）：
   - 在 `collision` 阶段开头调用 `grid:clear()` 并插入目标（普通单位用 `insert` 并记录最大点目标半径 `maxPointTargetR`，大 Boss 用 `grid:insertCircle`）。
   - 用 `grid:queryRadius(bx, by, bulletR + maxPointTargetR, hits, selfId)` + 窄相 `(bulletR + col.r[ci])^2` 替换圆-圆碰撞循环（仅当网格内**全部**目标均用 `insertCircle` 插入时，宽相才可只传 `bulletR`）；点中心 AOE/拾取用 `grid:queryCircleExact`；自动索敌用 `grid:queryNearest(..., selfId)`，复用模块级 `scratchHits = {}`。
2. 找到所有每帧/每次技能创建的倒计时表或匿名回调闭包（如灼烧 DOT、技能 CD、刷怪定时器）：
   - 迁移到 `ECS.Timers`（刷新类 Buff 用 `timers:upsert`），到期事件写入 `ECS.Events` 并在系统里集中消费。

**本步验收**：同屏 500 实体碰撞耗时从几十毫秒降至 `< 2 ms`，每帧 `collectgarbage("count")` 增量趋近于 0。

---

## 第 3 步：切断逻辑对 UrhoX `Node` 的直接读写，接入渲染桥

1. 清理逻辑层中所有 `node:GetPosition()` / `node:SetPosition()` / `scene:CreateChild()` / `node:Remove()` 调用。
2. 根据渲染形态二选一接入桥接：
   - **2D 高密度（子弹/敌人/经验球/血条）**：切到 `Bridge2D` NanoVG 批绘制（`drawNanoVGCircleBatch` / `drawNanoVGRectBatch` / `drawNanoVGHealthBars` + `viewBounds`），在 `Start()` 中 `nvgSetRenderOrder(vg, 0)` 保证在 `urhox-libs/UI` 下方绘制。
   - **2D `StaticSprite2D` 或 3D 模型**：切到 `Bridge2D` / `Bridge3D` `LOCAL` 节点池（同模 3D 群集用 `registerInstancedGroup` 接入 `StaticModelGroup`），调用 `bridge:bindWorld(world)` 并启动时 `prewarm(...)`。
3. 需要高刷屏平滑移动时，补上 `prev_pos` SoA 存储并在 `syncSprites` / `syncTransforms` / `drawNanoVG*Batch` 传入 `"prev_pos"`。

**本步验收**：消除生成/死亡时的节点创建卡顿，DrawCall 与 C++/Lua 跨边界调用大幅下降。

---

## 第 4 步：收口清理与回归防线

1. 删除过渡期残留的 `legacy_meta` 表与旧数组。
2. 挂载 `world:setPhaseObserver` 到 `urhox-libs/Profiler`，压测设计上限实体数，检查：
   - `world:stats(st)` 确认无实体泄露（重开对局 `clearEntities()` + `bridge:releaseAll()` 后归零）；
   - `local activeCells, cachedBuckets, maxBucket = grid:stats()` 确认最大单桶实体数 `maxBucket` 合理，波次切换调用 `grid:shrink()`；
   - 暂停弹窗/切后台调用 `world:setPaused(true)`，确认逻辑冻结且 UI 仍可交互；
   - 预览/调试日志面板 `0 errors`。
