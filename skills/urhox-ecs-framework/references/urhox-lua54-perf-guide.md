# UrhoX + Lua 5.4 深度性能优化指南

UrhoX（TapTap 制造底层引擎）使用 **Lua 5.4** 驱动游戏逻辑，底层渲染、场景图与物理由 C++ 实现。性能瓶颈通常出现在三个地方：**Lua GC 停顿**、**Lua/C++ 跨边界调用开销**、以及 **不连续内存导致的哈希表查表开销**。

## 1. Lua 5.4 内存与 GC 调优

### 启用分代 GC（Generational Mode）
Lua 5.4 原生支持分代 GC，对游戏每帧产生的少量短命对象友好得多：

```lua
-- 在 main.lua 启动阶段调用一次
collectgarbage("generational", 20, 100)
```

如果实现了严格的零分配热循环，甚至可以在战斗高潮期采用受控步进 GC，避免自动触发 Full GC 卡顿：

```lua
-- 战斗阶段每帧手动推进微量 GC，而非让引擎随机触发大停顿
collectgarbage("step", 2)
```

### 热循环「五不准」原则
在 `Update` / `FixedUpdate` 遍历数百上千个实体时，严格遵守以下规则：

1. **不创建临时表 `{}`**：用模块级预分配的 `scratch` 表或 `Pool` 复用。
2. **不创建匿名闭包 `function() ... end`**：把回调函数提取到模块级 `local` 函数。
3. **不拼接字符串 `..`**：空间哈希坐标、日志 Key、状态组合全部用整数位运算编码。
4. **不在循环内 `new` tolua C++ 绑定对象**：避免每帧为每个实体创建 `Quaternion(...)`、`Color(r, g, b, a)`、`VariantMap()` 或 `nvgRGBA(...)`；改为模块级缓存或复用 `scratchRot:FromEulerAngles(...)`。（注：UrhoX 中 `Vector2` / `Vector3` 是 Lua 原生值类型而非 tolua userdata，无 C++ userdata GC，但赋值与传参均为值拷贝，切勿写 `node.position.x = 10`，须通过 `node:SetPosition(...)` 整体写回。）
5. **不频繁查全局表 `_G`**：在模块顶部缓存 `local math_sqrt = math.sqrt`、`local math_floor = math.floor`、`local table_remove = table.remove`。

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
-- 快：全是紧凑数组（Array Part），通过 sparse 按实体 ID 对齐两个独立 SoA 存储的下标
-- 注意：pos 与 vel 是两个独立存储，增删组件（Swap-and-Pop）后顺序可能不同，不可共用同一个 i
local ids = vel.dense
local vx, vy = vel.vx, vel.vy
local px, py = pos.x, pos.y
local pSparse = pos.sparse
local pDense = pos.dense
for i = 1, vel.count do
    local id = ids[i]
    local pi = pSparse[id & 0xFFFFFF]
    if pi and pDense[pi] == id then
        px[pi] = px[pi] + vx[i] * dt
        py[pi] = py[pi] + vy[i] * dt
    end
end
```

在 Lua 5.4 中，紧凑整数索引表会完全落在内部 `array` 段中，访问只需一次数组下标偏移；而字符串键会走哈希表探测。

## 3. UrhoX C++/Lua 跨边界优化

每次在 Lua 中调用 `node:GetPosition()` 或 `node:SetPosition(...)` 都会跨越 Lua/C++ 绑定层。

- **不要把 UrhoX Node 当作状态存储**：不要每帧 `local p = node:GetPosition(); p.x = p.x + dx; node:SetPosition(p)`。正确做法是在 Lua SoA 里完成全部物理与逻辑计算，最后只在 `render_sync` 阶段向 UrhoX Node 写入一次结果。
- **2D 大量同屏优先 NanoVG 单路径批绘制**：
  - **生命周期铁律**：NanoVG 绘制**必须在 `SubscribeToEvent(vg, "NanoVGRender", ...)` 回调内执行**，并以 `nvgBeginFrame(vg, width, height, dpr)` 与 `nvgEndFrame(vg)` 包围；严禁放在 `Update` 或 `render_sync` 阶段，否则画面不会显示。
  - 1,000 颗子弹不要用 1,000 个 UrhoX `Node`，也不要对每颗子弹单独 `nvgBeginPath() + nvgFill()` 或调用 `nvgRGBA(...)`。
  - 正确做法是**缓存颜色对象 + 同类同色实体合并为单次 `nvgBeginPath() / nvgFill()`**（可直接使用 `Bridge2D:drawNanoVGCircleBatch`），绘制开销可再降 5x-15x：
    ```lua
    local COLOR_BULLET = nvgRGBA(255, 220, 90, 255) -- 初始化时缓存一次
    nvgBeginPath(vg)
    for i = 1, bullets.count do
        local pi = pSparse[bIds[i] & 0xFFFFFF]
        if pi then
            nvgCircle(vg, px[pi], py[pi], 4.0)
        end
    end
    nvgFillColor(vg, COLOR_BULLET)
    nvgFill(vg)
    ```
- **高刷屏定步长渲染插值（90 / 120 Hz 手机）**：
  - 物理与逻辑固定 `1/60s` 运行，在 `render_sync` 阶段利用 `local alpha = world:getAlpha()` 对 `prevX/prevY` 与 `x/y` 做线性插值，消除 120Hz 屏幕上的微抖动。
- **3D 节点必须用 `LOCAL` 模式池化**：
  - `scene:CreateChild("Enemy", LOCAL)` 避免默认的 `REPLICATED` 模式开销。
  - 回收节点时调用 `node:SetDeepEnabled(false)`（**不要**只用 `SetEnabled(false)`，否则子节点上的渲染组件仍可能继续显示），重新取出时用 `node:ResetDeepEnabled()` 恢复子树原状态，不要 `node:Remove()` 后再 `CreateChild()`。

## 4. 性能诊断清单

| 指标 | 目标值（60 FPS） | 排查手段 |
| :--- | :--- | :--- |
| 单帧总耗时 | `< 16.6 ms` | 统计 `os.clock()` 或引擎帧时间 |
| ECS 逻辑 + 碰撞耗时 | `< 4.0 ms` | 对 `fixed_update` 与 `collision` 阶段分别计时 |
| 稳态每帧 GC 增量 | `< 2 KB/frame` | 连续 300 帧记录 `collectgarbage("count")` 差值 |
| 同屏 1,000 实体碰撞查询 | `< 1.5 ms` | 确认 `SpatialHash` 的 `cellSize` 为实体直径的 2-4 倍 |
| 运行时日志报错 | `0 errors` | 检查云端运行日志 `/opt/log/dev/user_script.log`（联网服务端另查 `/opt/log/dev/server_user_script.log`）或本地预览日志 |
