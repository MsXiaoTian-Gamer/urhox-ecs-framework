# UrhoX + Lua 5.4 深度性能优化指南（v1.5.0）

UrhoX（TapTap 制造底层引擎）使用 **Lua 5.4** 驱动游戏逻辑，底层渲染、场景图与物理由 C++ 实现。性能瓶颈通常出现在四个地方：**Lua GC 停顿**、**Lua/C++ 跨边界调用开销**、**不连续内存导致的哈希查表开销**、以及 **3D/2D 逐实体 DrawCall 爆炸**。

## 1. Lua 5.4 内存与 GC 调优

### 启用分代 GC（Generational Mode）
Lua 5.4 原生支持分代 GC，对游戏每帧产生的少量短命对象友好得多：

```lua
-- 在 main.lua Start() 阶段调用一次
collectgarbage("generational", 20, 100)
```

如果实现了严格的零分配热循环，甚至可以在战斗高潮期采用受控步进 GC，避免自动触发 Full GC 卡顿：

```lua
-- 战斗阶段每帧手动推进微量 GC，而非让引擎随机触发大停顿
collectgarbage("step", 2)
```

### 热循环「五不准」原则
在 `Update` / `FixedUpdate` 遍历数百上千个实体时，严格遵守以下规则：

1. **不创建临时表 `{}`**：用模块级预分配的 `scratch` 表（如 `scratchHits`、`viewBounds`、`worldStats`）或 `Pool` 复用。
2. **不创建匿名闭包 `function() ... end`**：把回调函数提取到模块级 `local` 函数；排查自身碰撞直接用 `SpatialHash` 的 `excludeId` 参数。
3. **不拼接字符串 `..`**：空间哈希坐标、日志 Key、状态组合全部用整数位运算编码。
4. **不在循环内 `new` tolua C++ 绑定对象**：避免每帧为每个实体创建 `Quaternion(...)`、`Color(r, g, b, a)`、`VariantMap()` 或 `nvgRGBA(...)`；改为模块级缓存或复用 `scratchRot:FromEulerAngles(...)`。（注：UrhoX 中 `Vector2` / `Vector3` 是 Lua 原生值类型而非 tolua userdata，无 C++ userdata GC，但赋值与传参均为值拷贝，切勿写 `node.position.x = 10`，须通过 `node:SetPosition(...)` 整体写回。）
5. **不频繁查全局表 `_G`**：在模块顶部缓存 `local math_sqrt = math.sqrt`、`local math_floor = math.floor`。

## 2. 为什么 SoA 比传统对象表快 3x-8x

传统 OOP 写法：
```lua
-- 慢：每个实体一个独立 Hash Table，缓存不友好，且嵌套查找多次哈希
for i = 1, #entities do
    local e = entities[i]
    e.pos.x = e.pos.x + e.vel.vx * dt
    e.pos.y = e.pos.y + e.vel.vy * dt
end
```

Data-Oriented SoA 写法：
```lua
-- 快：全是紧凑数组（Array Part），通过 sparse + dense 分代校验对齐两个独立 SoA 存储的下标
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
```

在 Lua 5.4 中，紧凑整数索引表会完全落在内部 `array` 段中，访问只需一次数组下标偏移；而字符串键会走哈希表探测。配合 `world:smallestStore(a, b, c)` 按最稀疏集合驱动外层循环，可再跳过 90%+ 无关实体。

## 3. UrhoX 渲染与跨边界优化

- **不要把 UrhoX Node 当作状态存储**：在 Lua SoA 里完成全部计算，仅在 `render_sync` 阶段单向写回 UrhoX Node 一次。
- **2D 高密度优先 NanoVG 单路径合批 + 视口裁剪**：
  - 必须在 `NanoVGRender` 回调内以 `nvgBeginFrame`/`nvgEndFrame` 包围调用；并在 `Start()` 中用 `nvgSetRenderOrder(vg, 0)` 固定在 `urhox-libs/UI` (`999990`) 下方。
  - 缓存 `nvgRGBA` 颜色对象，使用 `Bridge2D:drawNanoVGCircleBatch`、`drawNanoVGRectBatch`、`drawNanoVGHealthBars`（全场血条仅 2 次 Fill），并传入复用的 `viewBounds` 跳过屏幕外实体。
- **高刷屏定步长渲染插值（90 / 120 Hz 手机）**：
  - 物理与逻辑固定 `1/60s` 运行，维护 `prev_pos` SoA 存储，并将 `"prev_pos"` 直接传给 `Bridge2D:syncSprites` / `drawNanoVG*Batch` 或 `Bridge3D:syncTransforms`，框架自动按 `world:getAlpha()` 线性插值，消除高刷屏微抖动。
- **3D 节点池与 `StaticModelGroup` GPU 实例化**：
  - 异构单位（50~500 个）：用 `scene:CreateChild("", LOCAL)` 池化，回收时用 `node:SetDeepEnabled(false)`，取出时用 `node:ResetDeepEnabled()`。
  - 同模群集（500~3,000+ 个）：通过 `Bridge3D:registerInstancedGroup(key, staticModelGroup)` 挂载到 `StaticModelGroup`，只创建空变换 `LOCAL` 节点，将数千个 DrawCall 压成极少数实例化批次。

## 4. 使用 `urhox-libs/Profiler` 与 `world:stats()` 定位瓶颈

```lua
local ProfilerCore = require("urhox-libs.Profiler.Profiler")
local ecsStats = {}

-- 启动时挂载阶段观测（仅开发期启用）
world:setPhaseObserver(
    function(phase) ProfilerCore:beginScope("ECS." .. phase) end,
    function(phase) ProfilerCore:endScope("ECS." .. phase) end
)

-- 调试 HUD 零 GC 读取统计
world:stats(ecsStats)
local activeCells, cachedBuckets, maxBucket = grid:stats()
```

## 5. 性能诊断清单

| 指标 | 目标值（60 FPS） | 排查手段 |
| :--- | :--- | :--- |
| 单帧总耗时 | `< 16.6 ms` | `urhox-libs/Profiler` P95/P99 帧时间 |
| ECS 逻辑 + 碰撞耗时 | `< 4.0 ms` | 通过 `world:setPhaseObserver` 分别统计 `fixed_update` / `collision` |
| 稳态每帧 GC 增量 | `< 0.5 KB/frame` | 连续 300 帧记录 `collectgarbage("count")` 差值或运行 `benchmark.lua` |
| 同屏 1,000 实体碰撞查询 | `< 1.5 ms` | 通过 `local _, _, maxBucket = grid:stats()` 检查第 3 个返回值 `maxBucket`，调优 `cellSize` 为平均直径 2-4 倍 |
| 运行时日志报错 | `0 errors` | 检查 TapTap 制造预览/调试日志面板，确认无 `nvgSetRenderOrder` 或 `nil` 报错 |
