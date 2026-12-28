# UrhoX High-Performance ECS Framework Skill (v1.5.0)

专为 **UrhoX 引擎（Lua 5.4）** 与 **TapTap 制造（TapTap Maker）** 打造的高性能 **ECS（Entity Component System）框架与 AI Agent Skill**。

它同时包含：
1. **标准 Agent Skill**（`skills/urhox-ecs-framework/SKILL.md` + 性能、架构、集成与 OOP→ECS 重构剧本）：让 AI 编程助手（Gemini / Codex / Claude Code / Antigravity / TapTap 制造 AI）稳定生成零 GC 卡顿、高帧率的 UrhoX Lua 5.4 游戏代码。
2. **零依赖 Lua 5.4 高性能 ECS 核心库**（`skills/urhox-ecs-framework/assets/ecs/`）：可直接复制到 UrhoX 项目中 `require` 使用，内置 64 位分代 Entity ID、SoA/SparseSet 双模式存储、跨格去重零 GC 空间哈希、定时器/事件缓冲、`cjson` 快照存档与 2D/3D（含 `StaticModelGroup` GPU 实例化）渲染桥接。

## 核心特性（v1.5.0）

- **64-bit 打包分代 Entity ID**：利用 Lua 5.4 原生位运算 `(gen << 24) | idx`，零 Table 分配，天然防止悬空引用（Stale Reference）。
- **SoA + SparseSet 双存储与小表驱动**：
  - 高频数值（`pos`、`vel`、`hp`、`col`，校验 1..8 字段且防保留字冲突）采用 **Structure-of-Arrays（SoA）** 紧凑数组，热循环无哈希查找。
  - 低频/复杂对象（AI 状态、标签、配置）采用 **SparseSet**，O(1) Swap-and-Pop 增删；`world:smallestStore()` 自动选取最稀疏集合驱动多组件遍历。
- **游戏实战调度与可观测性（v1.4 / v1.5 新增）**：
  - `World:setTimeScale()` / `setPaused()` / 可配 `maxDt`：原生支持暂停菜单（保留 `input` 与 `render_sync`）、命中顿帧（Hitstop）与 2x 加速。
  - `World:setPhaseObserver()` & `World:stats()`：一键无痛对接 UrhoX 自带的 `urhox-libs/Profiler` 与实时调试面板。
  - 双缓冲延迟销毁队列（Ping-Pong `destroyDeferred` + `World:step()` 自动 `flush`）。
- **零 GC 热点组件库**：
  - **`SpatialHash` 2D 空间哈希**：64-bit 位打包整数格键（±10 亿格零冲突）+ 复用桶数组 + **跨格大实体 `insertAABB()` / `insertCircle()`（零 GC Stamp 自动去重）** + `queryCircleExact()` / `queryNearest()`（支持 `excludeId` 排除自身）+ `shrink()` / `stats()`。
  - **`Timers` 零 GC 定时器 / 冷却 / DOT**：SoA 并行数组，绑定 `World` 自动清理死实体，支持 **`upsert()` 原地刷新 Buff/DOT**、**`getRemaining()` / `has()` 冷却查询**、`cancelByTag()`，到期事件直推 `ECS.Events`。
  - **`Events` 零 GC 帧内事件缓冲**：SoA 并行数组（`push` / `clear` / `reset`），适配 `urhox-libs/Audio/SoundPlayer` 限流播音与飘字/VFX。
  - **`Snapshot` 纯数据存档快照（v1.5 新增）**：专为 UrhoX 内置全局 `cjson`（RapidJSON）设计，1-based 紧凑数组避免 `%g` 键精度丢失，自动重映射 Entity ID，兼容跨版本 SoA 字段增删与重排。
  - **`Pool` 对象池**：支持 Table 与辅助对象零 GC 复用。
- **UrhoX 专属 2D / 3D 渲染桥接**：
  - **`Bridge2D`**：支持 **NanoVG 单路径合批**（`drawNanoVGCircleBatch`、`drawNanoVGRectBatch`、**2-Pass `drawNanoVGHealthBars` 全场血条合批**，全部支持 `viewBounds` 视口裁剪与 `prev_pos` 90/120Hz 插值，并明确与 `urhox-libs/UI` 通过 `nvgSetRenderOrder` 层级共存）与 **`StaticSprite2D` `LOCAL` 节点池**（支持插值同步、`SetDeepEnabled(false)` / `ResetDeepEnabled()`）。
  - **`Bridge3D`**：同时支持 **`LOCAL` `StaticModel` 节点池**与 **`StaticModelGroup` GPU 实例化模式（`registerInstancedGroup`，500~3,000+ 同模群集极低 DrawCall）**，内置模块级 `Quaternion` 复用（完整 3 轴 `pitch`/`yaw`/`roll` + `scale` + `prev_pos` 插值）。

## 目录结构

```text
.
├── skills/
│   └── urhox-ecs-framework/
│       ├── SKILL.md                             # Agent Skill 核心指令（含场景决策矩阵）
│       ├── references/
│       │   ├── urhox-lua54-perf-guide.md        # Lua 5.4 GC 与 UrhoX 性能调优手册
│       │   ├── architecture-and-patterns.md     # SoA / SparseSet / 空间哈希 / GPU 实例化 / 快照模式
│       │   ├── taptap-maker-integration.md      # TapTap 制造 4 层架构、UI 共存、cjson 存档与 Profiler 集成
│       │   └── refactoring-oop-to-ecs.md        # 旧项目 OOP -> ECS 渐进式重构剧本
│       ├── assets/
│       │   └── ecs/                             # 零依赖 Lua 5.4 ECS 运行时库
│       │       ├── init.lua
│       │       ├── world.lua
│       │       ├── pool.lua
│       │       ├── spatial_hash.lua
│       │       ├── events.lua
│       │       ├── timers.lua
│       │       ├── snapshot.lua
│       │       ├── bridge_2d.lua
│       │       └── bridge_3d.lua
│       └── scripts/
│           ├── test_ecs.lua                     # 自动化核心逻辑自检脚本（18 组断言）
│           ├── benchmark.lua                    # 5,000 实体 + 换手 + 定时器/索敌基准脚本
│           └── package_skill.sh                 # 支持 ZIP 与 --hub 纯净 SkillHub 目录导出
├── examples/
│   └── survivors_2d_demo.lua                    # 2D 割草/弹幕完整示例（插值/自动索敌/DOT/血条合批/视口裁剪）
├── docs/
│   ├── TAPTAP_POST.md                           # TapTap 制造社区发布贴模板
│   ├── urhox_ecs_v110_full_demo.mp4             # 完整综合演示视频（32s）
│   ├── urhox_ecs_game_demo_compare.mp4          # 割草/弹幕游戏性能对比演示视频
│   └── urhox_ecs_perf_demo.mp4                  # ECS 框架性能测试演示视频
├── LICENSE
└── README.md
```

## 演示视频

### 1. 完整综合演示

https://github.com/user-attachments/assets/c8cf0fca-9293-44c3-8c8e-47f7400dc921

（高清原片：[`docs/urhox_ecs_v110_full_demo.mp4`](docs/urhox_ecs_v110_full_demo.mp4)）

### 2. 游戏实战性能对比演示

https://github.com/user-attachments/assets/5ba2b958-eaff-45f6-9d69-47f7400dc921

（本地文件：[`docs/urhox_ecs_game_demo_compare.mp4`](docs/urhox_ecs_game_demo_compare.mp4)）

### 3. ECS 性能基准演示

https://github.com/user-attachments/assets/2afcf934-4dba-445a-b077-d64e3a16c81f

（本地文件：[`docs/urhox_ecs_perf_demo.mp4`](docs/urhox_ecs_perf_demo.mp4)）

## 安装与使用

### 1. 通过 GitHub 安装为 Agent Skill（Codex / Claude / Antigravity / 通用 Agent）

```bash
npx skills add MsXiaoTian-Gamer/urhox-ecs-framework
```

### 2. 在 TapTap 制造 SkillHub 一键安装（推荐）

- **TapTap 制造 SkillHub 主页**：https://maker.taptap.cn/skills/@msxiaotian/urhox-ecs-framework

如需导出可直接上传 TapTap SkillHub 的纯净目录（自动排除 `.sh`/`.zip` 并校验单文件 ≤ 500 KB）或打包本地 ZIP：

```bash
bash skills/urhox-ecs-framework/scripts/package_skill.sh --hub   # 导出纯净上传目录
bash skills/urhox-ecs-framework/scripts/package_skill.sh --all   # 同时导出纯净目录与 ZIP
```

### 3. 直接在 UrhoX 项目中引入 ECS 库

将 `skills/urhox-ecs-framework/assets/ecs/` 复制到你的 UrhoX 项目 `scripts/ecs/` 目录：

```lua
local ECS = require("ecs.init")

local world = ECS.World.new({ maxEntities = 4096, fixedDt = 1 / 60 })
world:registerSoA("pos", { "x", "y" })
world:registerSoA("vel", { "vx", "vy" })

local e = world:spawn()
world:setSoA("pos", e, 360, 640)
world:setSoA("vel", e, 120, 0)

world:addSystem("fixed_update", function(w, dt)
    local pos = w:getSoA("pos")
    local vel = w:getSoA("vel")
    local ids = vel.dense
    local px, py = pos.x, pos.y
    local vx, vy = vel.vx, vel.vy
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

完整 2D 割草/弹幕示例见 [`examples/survivors_2d_demo.lua`](examples/survivors_2d_demo.lua)。

## 运行自检与性能基准测试

```bash
lua5.4 skills/urhox-ecs-framework/scripts/test_ecs.lua
lua5.4 skills/urhox-ecs-framework/scripts/benchmark.lua
```

## License

MIT License
