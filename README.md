# UrhoX High-Performance ECS Framework Skill

专为 **UrhoX 引擎（Lua 5.4）** 与 **TapTap 制造（TapTap Maker）** 打造的高性能 **ECS（Entity Component System）框架与 AI Agent Skill**。

它同时包含：
1. **标准 Agent Skill**（`skills/urhox-ecs-framework/SKILL.md` + 深度性能与架构参考文档）：让 AI 编程助手（Gemini / Codex / Claude Code / Antigravity / TapTap 制造 AI）稳定生成零 GC 卡顿、高帧率的 UrhoX Lua 5.4 游戏代码。
2. **零依赖 Lua 5.4 高性能 ECS 核心库**（`skills/urhox-ecs-framework/assets/ecs/`）：可直接复制到 UrhoX 项目中 `require` 使用，内置 64 位分代 Entity ID、SoA/SparseSet 双模式存储、零 GC 空间哈希碰撞与 2D/3D 渲染桥接。

## 核心特性

- **64-bit 打包分代 Entity ID**：利用 Lua 5.4 原生位运算 `(gen << 24) | idx`，零 Table 分配，天然防止悬空引用（Stale Reference）。
- **SoA + SparseSet 双存储模式**：
  - 高频数值（`pos`、`vel`、`hp`、`col`）采用 **Structure-of-Arrays（SoA）** 紧凑数组，热循环无哈希查找。
  - 低频/复杂对象（AI 状态、标签、配置）采用 **SparseSet**，O(1) Swap-and-Pop 增删。
- **零 GC 热点设计**：
  - **SpatialHash 2D 空间哈希**：64-bit 位打包整数格键（±10 亿格零冲突、零字符串拼接）+ 复用桶数组 + `queryCircleExact()` / `queryNearest()` 自动索敌 + `shrink()` / `stats()` 诊断回收。
  - **Object Pool**：支持 Table 与辅助对象复用。
  - **Events 零 GC 帧内事件缓冲**：SoA 布局并行数组（`push` / `clear` / `reset`），替代闭包广播。
  - **Timers 零 GC 定时器 / 冷却 / DOT 调度（v1.3.0）**：SoA 并行数组，绑定 `World` 自动清理死实体，到期事件直推 `ECS.Events`。
  - **双缓冲延迟销毁队列（Ping-Pong `destroyDeferred` + `flush`）**：杜绝遍历中途删除与 `onDestroy` 链式销毁丢帧/泄露。
  - **防悬空引用与便捷工具**：`setSoA()` / `setComponent()` / `has()` / `hasAll()` / `getComponent()` / `getSoAIndex()` / `removeComponent()` / `removeSoA()` / `clearEntities()` / `Bridge:acquireNode()` / `Bridge:release()` 全链路分代校验，并提供 `World.layerMatch()` / `getStoreCount()` / `clearStore()`。
- **UrhoX 专属渲染桥接**：
  - `Bridge2D`：支持 **NanoVG 单路径批绘制模式**（`drawNanoVGCircleBatch`，在 `NanoVGRender` 事件中以 `nvgBeginFrame` / `nvgEndFrame` 包围调用，500~5,000+ 实体零 Node 创建）与 **`StaticSprite2D` `LOCAL` 节点池模式**（挂载 `StaticSprite2D` 组件并设置 `Sprite2D` 资源，`SetDeepEnabled(false)` / `ResetDeepEnabled()`、`bindWorld` / `releaseAll`）。
  - `Bridge3D`：支持 `LOCAL` 3D 节点池（`SetDeepEnabled(false)` / `ResetDeepEnabled()`）与模块级 `Quaternion` userdata 复用（位置、yaw、可选 scale），消除 Lua/C++ 跨边界 GC。

## 目录结构

```text
.
├── skills/
│   └── urhox-ecs-framework/
│       ├── SKILL.md                             # Agent Skill 核心指令
│       ├── references/
│       │   ├── urhox-lua54-perf-guide.md        # Lua 5.4 GC 与 UrhoX 性能调优手册
│       │   ├── architecture-and-patterns.md     # SoA / SparseSet / 阶段调度 / 事件缓冲模式
│       │   └── taptap-maker-integration.md      # TapTap 制造 4 层架构集成与验收指南
│       ├── assets/
│       │   └── ecs/                             # 零依赖 Lua 5.4 ECS 运行时库
│       │       ├── init.lua
│       │       ├── world.lua
│       │       ├── pool.lua
│       │       ├── spatial_hash.lua
│       │       ├── events.lua
│       │       ├── timers.lua
│       │       ├── bridge_2d.lua
│       │       └── bridge_3d.lua
│       └── scripts/
│           ├── test_ecs.lua                     # 自动化核心逻辑自检脚本
│           ├── benchmark.lua                    # 5,000 实体 + 增删换手基准测试脚本
│           └── package_skill.sh                 # 一键打包 TapTap / Skill 上传用 ZIP
├── examples/
│   └── survivors_2d_demo.lua                    # 2D 割草/弹幕 ECS 完整示例
├── docs/
│   ├── TAPTAP_POST.md                           # TapTap 制造社区发布贴模板
│   ├── urhox_ecs_v110_full_demo.mp4             # v1.1.0 完整综合演示视频（32s）
│   ├── urhox_ecs_game_demo_compare.mp4          # 割草/弹幕游戏性能对比演示视频
│   └── urhox_ecs_perf_demo.mp4                  # ECS 框架性能测试演示视频
├── LICENSE
└── README.md
```

## 演示视频

### 1. v1.1.0 完整综合演示

https://github.com/user-attachments/assets/c8cf0fca-9293-44c3-8c8e-47f7400dc921

（高清原片：[`docs/urhox_ecs_v110_full_demo.mp4`](docs/urhox_ecs_v110_full_demo.mp4)）

### 2. 游戏实战性能对比演示

https://github.com/user-attachments/assets/5ba2b958-eaff-45f6-9d69-007049095097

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

如需本地打包标准 Skill ZIP 备份，可执行：

```bash
bash skills/urhox-ecs-framework/scripts/package_skill.sh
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

完整 2D 割草/弹幕示例见 [`examples/survivors_2d_demo.lua`](examples/survivors_2d_demo.lua)。

## 运行自检与性能基准测试

```bash
lua5.4 skills/urhox-ecs-framework/scripts/test_ecs.lua
lua5.4 skills/urhox-ecs-framework/scripts/benchmark.lua
```

## License

MIT License
