# ECS 架构设计与核心模式（v1.5.0）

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
- 防止「悬空引用（Stale Reference）」：子弹记录了目标敌人 `targetId`，若该敌人死亡并被新敌人复用了同一个 `index`，由于 `generation` 不同，`world:isAlive(targetId)` 与 `pDense[pi] == id` 会立刻拦截。
- 可直接作为数组/哈希表键使用，无对象创建成本。

## 2. SoA vs SparseSet 选型策略与小表驱动

| 维度 | SoA Store (`registerSoA`) | SparseSet Store (`registerStore`) |
| :--- | :--- | :--- |
| 适用数据 | 位置、速度、血量、半径、倒计时等高频数值（1..8 字段） | AI 状态机、装备配置、标签等低频/复杂对象 |
| 内存布局 | 每个字段独立一条紧凑数组（`x[]`, `y[]`） | `dense[]` + `data[]`（存表或布尔值） |
| 遍历速度 | 极快（顺序访问纯数值数组） | 快（紧凑遍历，无空洞） |
| 增删复杂度 | O(1) Swap-and-Pop | O(1) Swap-and-Pop |
| 约束 | 强制 1..8 字段，禁止保留字段名（`dense/sparse/count/name/fields/fieldCount`） | 无字段限制 |

### 小表驱动多组件遍历（`world:smallestStore`）
当一个系统需要同时读取多个组件（例如 `pos` 有 5,000 个、`hp` 有 3,000 个、`tag_boss` 只有 3 个）时，应始终用实体数最少的 Store 作为外层循环：

```lua
local driver = world:smallestStore("pos", "hp", "tag_boss")
if not driver or driver.count == 0 then return end
local ids = driver.dense
for i = 1, driver.count do
    local id = ids[i]
    local pi = world:getSoAIndex("pos", id)
    local hi = world:getSoAIndex("hp", id)
    if pi and hi then
        -- 仅遍历 3 次而非 5,000 次
    end
end
```

## 3. 确定性系统阶段、暂停与时间缩放

推荐严格按 5 个阶段注册系统：

1. **`input`**：读取摇杆、键盘或触控输入（即使 `world:setPaused(true)` 也会继续运行，保证暂停菜单/视角控制正常响应）。
2. **`fixed_update`**：以固定步长（`1/60s`）运行 `prev_pos` 快照、移动、AI、技能冷却、弹道更新。
   - **暂停**：调用 `world:setPaused(true)`（肉鸽三选一升级弹窗、打开背包），跳过模拟但保留 `alpha` 不跳变。
   - **顿帧 / 子弹时间 / 2x 加速**：调用 `world:setTimeScale(0.15)` 或 `world:setTimeScale(2.0)`。
3. **`collision`**：清空并重建 `SpatialHash`，执行宽相/窄相检测；命中后只修改数值或调用 `world:destroyDeferred(e)`，不立即删除。
4. **`cleanup`**：执行帧末清理逻辑。使用 `World:step()` 驱动循环时，框架会在 `cleanup` 阶段结束后**自动调用一次 `world:flush()`**（切勿在 `cleanup` 系统内重复调用）。
5. **`render_sync`**：同步变换给 `StaticSprite2D` / 3D Node / `StaticModelGroup`，并消费 `ECS.Events` 触发音频/特效。NanoVG 绘制必须放在 `NanoVGRender` 事件回调中（不得在 `render_sync` 中调用）。

## 4. 空间哈希：点实体、跨格大实体（Boss/障碍物）与查询选型

- **普通小实体（直径 ≤ `cellSize`）**：用 `grid:insert(e, x, y)` 按中心点写入单格，记录该类点插入目标的最大碰撞半径 `maxPointTargetR`。
- **大实体（Boss、爆炸圈、大型建筑，半径 > `cellSize/2`）**：用 `grid:insertCircle(e, x, y, targetR)` 或 `grid:insertAABB(e, minX, minY, maxX, maxY)` 写入其半径覆盖的全部格子；查询时 `SpatialHash` 会自动启用基于递增整型 `queryStamp` 的零 GC 去重（同一实体不会在同一查询中重复返回），纯点插入帧则完全不走去重分支。
- **按碰撞语义选择正确的宽相查询半径（关键几何不变量，均支持可选 `excludeId` 零闭包排除自身）**：
  - **点插入目标（`insert`）或「点插入小怪 + `insertCircle` 大 Boss」混合网格**：宽相查询半径**必须**为 **`bulletR + maxPointTargetR`**，即调用 **`grid:queryRadius(bx, by, bulletR + maxPointTargetR, hits, selfId)`**。原因：点插入目标只存在于中心点所在单格，若不加 `maxPointTargetR`，当目标中心在相邻网格但碰撞圆已与子弹相交时会漏检；而 `insertCircle` 大 Boss 已覆盖自身半径所在格子，也会自动进入候选集并去重。
  - **全部目标均用 `insertCircle(e, x, y, targetR)` 插入的网格**：所有目标都已覆盖自身半径所跨格子，宽相查询只需传 `grid:queryRadius(bx, by, bulletR, hits, selfId)` 即可保证相交必共享至少一个格子。
  - **窄相精确判定**：以上两种情形取出候选后，统一用 `(dx*dx + dy*dy) <= (bulletR + col.r[ci])^2` 判定圆-圆相交。**切勿**直接用 `queryCircleExact(bx, by, bulletR, ...)` 测变半径目标——该函数只判断实体中心点距离，不计目标自身半径，会漏检边缘命中！
  - **中心点精确圆查询（AOE 技能 / 经验球吸铁石 / 光环）**：用 **`grid:queryCircleExact(x, y, r, pos, hits, selfId)`** 过滤「实体中心点到 `(x, y)` 距离 ≤ `r`」的活实体（若目标有不可忽略的自身半径，可先扩大宽相半径为 `r + maxPointTargetR` 再按 `col.r` 二次过滤）。
  - **自动索敌 / 塔防最近目标**：用 **`grid:queryNearest(x, y, maxR, pos, filterFn, selfId)`**。

## 5. 零 GC 定时器、帧事件与 `SoundPlayer` 音频联动

### `ECS.Timers`（冷却、Buff、DOT、刷怪波次）
- `timers:add(e, tag, delay, interval, repeats)`：常规调度（`repeats = 1` 单次，`N` 有限次，`0` 无限循环）。
- `timers:upsert(e, tag, delay, interval, repeats)`：原地刷新同 `(e, tag)` 定时器，避免灼烧/中毒/无敌帧重复叠加。
- `timers:getRemaining(e, tag)` / `timers:has(e, tag)`：直接读取剩余冷却秒数驱动 HUD 技能冷却遮罩。
- `timers:cancelByTag(tag)`：波次结束一键清除某类全局定时器。

### 帧事件驱动 `urhox-libs/Audio/SoundPlayer`（防止同屏爆音）
不要在 `collision` 循环里直接调 `SoundSource:Play()`（同帧击杀 40 个敌人会瞬间爆音并卡顿），而是先写入 `ECS.Events`，在 `render_sync` 中消费并交给 UrhoX 自带的 `urhox-libs/Audio/SoundPlayer`（自带同名并发上限、语音池抢占与音高抖动）：

```lua
local SoundPlayer = require("urhox-libs.Audio.SoundPlayer")
-- 初始化阶段一次性配置语音池并注册音效（预设来自 SoundSynth 或项目音频资源）:
-- SoundPlayer.Init({ scene = scene, voices = { World = 16, Near = 8, Dry = 4 } })
-- SoundPlayer.Register("explosion", { bus = "Near", max = 5, priority = 7 })

-- collision 阶段：零分配入队
events:push(EVENT_KILL, x, y, enemyKind, enemyId)

-- render_sync 阶段：消费并限流播音
local killSfxBudget = 3
for i = 1, events.count do
    if events.type[i] == EVENT_KILL and killSfxBudget > 0 then
        killSfxBudget = killSfxBudget - 1
        SoundPlayer.Play("explosion") -- 由 SoundPlayer 进一步做语音池抢占与变体/音高微调
    end
end
events:clear()
```

## 6. 2D 与 3D 桥接策略（含高刷屏插值与 GPU 实例化）

- **90/120Hz 高刷屏定步长插值**：注册 `prev_pos` SoA 存储，在 `fixed_update` 最早系统（`order = 5`）拷贝上一帧 `pos -> prev_pos`，渲染时将 `"prev_pos"` 传给 `Bridge2D:syncSprites` / `drawNanoVG*Batch` 或 `Bridge3D:syncTransforms`，桥接层自动按 `world:getAlpha()` 线性插值。
- **2D 高密度（NanoVG）**：
  - `drawNanoVGCircleBatch`（圆弹幕/经验球/敌人）
  - `drawNanoVGRectBatch`（方块弹幕/地块/粒子）
  - `drawNanoVGHealthBars`（2 次绘制完成全场掉血单位血条）
  - 全部支持传入复用的命名字段表 `viewBounds = { minX = 0, minY = 0, maxX = width, maxY = height }` 做视口裁剪，跳过屏幕外实体。
- **3D 异构单位（50~500 个）**：`Bridge3D:registerPrefab()` 维护 `LOCAL` 节点池，自动复用 `Quaternion` 支持 3 轴欧拉角（`pitch`, `yaw`, `roll`）与缩放。
- **3D 同模群集（500~3,000+ 个）**：`Bridge3D:registerInstancedGroup(key, staticModelGroup)`，利用 UrhoX 的 `StaticModelGroup` 硬件实例化，每个实体只需一个空变换 `LOCAL` 节点，DrawCall 骤降至个位数。

## 7. 纯数据存档快照（`ECS.Snapshot`）

肉鸽局中续玩、塔防波次存档、模拟经营存档使用 `ECS.Snapshot`：
- **原则**：只导出纯数值/纯表 Store（如 `pos`、`hp`、`tag_enemy`），**绝不导出** `Node` 句柄、空间哈希或临时池。
- **UrhoX `cjson` 兼容**：所有实体自动重排为连续逻辑下标 `1..N`，输出全为 1-based 紧凑 JSON 数组，彻底规避 RapidJSON 大数字键 `%g` 精度丢失与空洞对象化问题。
- **版本字段容错**：导入时按 `fields` 字段名映射列；旧存档缺少的新增 SoA 字段会自动填充 `opts.soaDefaults[storeName][fieldName]`（未指定时默认 `0.0`），确保数值数组不出现 `nil` 空洞，不会在渲染同步（如 `SetRotation2D` / `SetScale`）时传入 `nil`。
- **读档重建视觉**：调用 `Snapshot.decodeJSON` 得到 `logicalToId` 恢复 `playerId` 等特殊引用后，遍历存活实体重新调用 `bridge:acquireNode(...)` 绑定渲染节点即可。
