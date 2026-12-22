# ECS 架构设计与核心模式

## 1. Entity ID 编码方案（Lua 5.4 64-bit Integer）

每个 Entity 只是一个普通整数，不占用任何 Table 内存：

- **低 24 位（`0xFFFFFF`）**：`index`（槽位索引，范围 `1 .. 16,777,215`）。
- **中间 24 位（`>> 24`）**：`generation`（版本号，每次槽位回收自增 1）。

```lua
local INDEX_MASK = 0xFFFFFF
local function packId(index, gen)
    return (gen << 24) | index
end
local function unpackIndex(id)
    return id & INDEX_MASK
end
local function unpackGen(id)
    return (id >> 24) & INDEX_MASK
end
```

**优势**：
- 防止「悬空引用（Stale Reference）」：子弹记录了目标敌人 `targetId`，如果该敌人死亡并被新敌人复用了同一个 `index`，由于 `generation` 不同，`world:isAlive(targetId)` 会立刻返回 `false`。
- 可直接作为数组/哈希表键使用，无对象创建成本。

## 2. SoA vs SparseSet 选型策略

| 维度 | SoA Store (`registerSoA`) | SparseSet Store (`registerStore`) |
| :--- | :--- | :--- |
| 适用数据 | 位置、速度、血量、半径、倒计时等高频数值 | AI 状态机、装备配置、渲染句柄、标签等低频/复杂对象 |
| 内存布局 | 每个字段独立一条紧凑数组（`x[]`, `y[]`） | `dense[]` + `data[]`（存表或布尔值） |
| 遍历速度 | 极快（顺序访问纯数值数组） | 快（紧凑遍历，无空洞） |
| 增删复杂度 | O(1) Swap-and-Pop | O(1) Swap-and-Pop |
| 典型用法 | 移动、积分、边界裁剪、空间哈希写入 | 状态切换、掉落配置、Boss 阶段逻辑 |

## 3. 确定性系统阶段（System Phases）

为避免系统间相互踩踏数据或遍历中途修改数组，推荐严格按 5 个阶段注册系统：

1. **`input`**：读取摇杆、键盘或触控输入，写入玩家实体组件。
2. **`fixed_update`**：以固定步长（`1/60s`）运行移动、AI、技能冷却、弹道更新。
3. **`collision`**：清空并重建 `SpatialHash`，执行宽相/窄相检测；命中后只修改数值或调用 `world:destroyDeferred(e)`，不立即删除。
4. **`cleanup`**：执行帧末清理逻辑（如状态重置、消费瞬时事件等）。使用 `World:step()` 驱动循环时，框架会在 `cleanup` 阶段结束后**自动调用一次 `world:flush()`** 完成延迟销毁、组件 Swap-and-Pop 压缩与 ID 回收并触发 `onDestroy` 钩子，**切勿在 `cleanup` 系统内重复调用 `world:flush()`**（仅在手动逐阶段调用 `world:runPhase()` 时自行调用一次 `world:flush()`）。
5. **`render_sync`**：仅以显示帧率将最终变换同步给 `StaticSprite2D` / 3D Node 池。NanoVG 绘制必须单独放在 `SubscribeToEvent(vg, "NanoVGRender", ...)` 回调中并以 `nvgBeginFrame` / `nvgEndFrame` 包围（不得在 `render_sync` 中直接调用）。

## 4. 延迟销毁与事件队列

### 为什么必须延迟销毁？
SparseSet 删除第 `i` 个元素时，会把末尾第 `count` 个元素搬到第 `i` 位。如果在 `for i = 1, store.count do` 中直接删除，搬过来的末尾元素会在本帧被跳过，甚至导致数组越界。

正确做法：
- 在 `fixed_update` / `collision` 中调用 `world:destroyDeferred(e)`。
- 使用 `World:step()` 时，`cleanup` 阶段结束后会自动调用 `world:flush()`（不要在 `cleanup` 系统内重复调用）；若自行按阶段调用 `runPhase()`，则在 `cleanup` 后统一调用一次 `world:flush()`。

### 零 GC 帧内事件缓冲（`ECS.Events`）
伤害数字、音效触发、爆炸粒子等瞬时事件，不要用发布-订阅闭包广播，直接使用内置的 `ECS.Events`：

```lua
local events = ECS.Events.new({ maxEvents = 1024 })
local EVENT_HIT = 1

-- 写入事件（零 Table 分配）
events:push(EVENT_HIT, hitX, hitY, dmg, targetId)

-- 消费事件
for i = 1, events.count do
    local t, x, y, dmg = events.type[i], events.a[i], events.b[i], events.c[i]
    -- ...
end

-- 消费完毕后 O(1) 清空，零 GC
events:clear()
```

## 5. 零 GC 定时器与自动索敌（v1.3.0）

- **定时器 / 冷却 / DOT**：使用 `ECS.Timers`（SoA 并行数组：`entityId` / `tag` / `remaining` / `interval` / `repeats`），绑定 `timers:bindWorld(world)` 后自动拒绝/剔除已销毁实体，触发事件直接写入 `ECS.Events`（零闭包分配）。
- **精确圆查询 & 自动索敌**：`SpatialHash:queryCircleExact(x, y, r, posStore, outIds)` 内置 `dx*dx + dy*dy <= r*r` 与分代校验；`SpatialHash:queryNearest(x, y, maxR, posStore, filterFn)` 可直接用于割草自动索敌、塔防选目标与 RTS 仇恨搜索。
- **层级与商店工具**：`World.layerMatch(layerA, maskA, layerB, maskB)` 位运算过滤碰撞层；`World:hasAll(e, s1, s2, s3, s4)` 多组件校验；`World:getStoreCount(name)` O(1) 计数；`World:clearStore(name)` 原地清空单个组件存储而不销毁实体。

## 6. 2D 与 3D 桥接策略

- **2D 高密度（割草 / 弹幕 / 肉鸽）**：`Bridge2D` 采用 NanoVG 模式，ECS 直接驱动绘制，无需 UrhoX Node 池；仅对少量复杂骨骼动画角色（如主角、Boss）绑定独立 Node。
- **3D 动作 / 塔防 / 群集**：`Bridge3D` 维护 `prefabKey -> freeNodes[]` 对象池，绑定 `world:onDestroy` 自动归还节点到池中，并在 `render_sync` 中批量更新位置与朝向。
