# 【开源 Skill 分享】UrhoX (Lua 5.4) 高性能 ECS 框架 v1.5.0：全场景零 GC、GPU 实例化与存档快照！

在用 **TapTap 制造（UrhoX 引擎 + Lua 5.4）** 做割草、弹幕、肉鸽、塔防或 3D 群集玩法时，AI 默认生成的面向对象（OOP）写法经常会在同屏实体超过几百个后出现明显掉帧：

- 每个实体一个嵌套 Table，热循环里反复做哈希查找
- 每帧创建临时表、闭包、`Quaternion()` / `Color()` / `nvgRGBA()` 或字符串拼接 `x .. "," .. y`，引发 Lua GC 尖刺卡顿
- 子弹/敌人直接 `scene:CreateChild()`（且默认是 `REPLICATED` 模式），或循环里逐实体调用 `nvgBeginPath / nvgRGBA / nvgFill`，开销爆炸
- O(N²) 两层循环做碰撞检测，同屏 500 个实体直接卡成 PPT

为此我持续迭代并开源了 **UrhoX 高性能 ECS 框架 + AI Agent Skill（`urhox-ecs-framework` v1.5.0）**，既能让 AI 按数据导向（Data-Oriented）规范稳定写代码，也内置了一套零依赖、可直接 `require` 的 Lua 5.4 ECS 运行时库与 18 组自动化自检套件。

## v1.5.0 核心升级亮点（覆盖 v1.3 → v1.5 全量增强）

1. **64 位整数分代 Entity ID + SoA/SparseSet 双存储**：
   - `(gen << 24) | idx` 零表分配，全链路防悬空引用；
   - 新增 **`World:setTimeScale()` / `setPaused()`**（暂停菜单、肉鸽三选一弹窗、命中顿帧与 2x 加速开箱即用）、**`smallestStore()`**（自动按最稀疏集合驱动多组件遍历）、**`setPhaseObserver()` / `stats()`**（一键对接 `urhox-libs/Profiler`）以及 **`World.layerMatch()`** 位运算碰撞层。
2. **零 GC 2D 空间哈希（`SpatialHash`）全面进化**：
   - 64-bit 位打包整数格键（±10 亿格零冲突、零字符串拼接）；
   - 新增 **跨格大实体 `insertAABB()` / `insertCircle()`**（解决大 Boss/障碍物漏检，自动启用零 GC Stamp 去重）；
   - 新增 **`queryCircleExact()` / `queryNearest()`** 自动索敌，并支持 `excludeId` 零闭包排除自身。
3. **零 GC 定时器 & 帧事件缓冲（`Timers` + `Events`）**：
   - `ECS.Timers` 用 SoA 并行数组管理技能冷却、Buff、DOT 与刷怪波次，支持 **`upsert()` 原地刷新不叠加**、**`getRemaining()` 读条查询**、`cancelByTag()`，绑定 `World` 自动剔除死实体；
   - 到期事件直推 `ECS.Events`，配合 `urhox-libs/Audio/SoundPlayer` 轻松解决同屏爆音。
4. **2D / 3D 渲染桥接全面升级（高刷屏插值 + GPU 实例化）**：
   - **`Bridge2D`**：支持 NanoVG 单路径合批（`drawNanoVGCircleBatch`、`drawNanoVGRectBatch`、**2-Pass 全场血条合批 `drawNanoVGHealthBars`**），内置 **`viewBounds` 视口裁剪**与 `prev_pos` 90/120Hz 插值；明确与 `urhox-libs/UI` 通过 `nvgSetRenderOrder` 层级共存；
   - **`Bridge3D`**：除 `LOCAL` 节点池外，新增 **`registerInstancedGroup()`（UrhoX `StaticModelGroup` GPU 实例化）**，500~3,000+ 同模 3D 群集大幅压低 DrawCall，并支持完整 3 轴欧拉角（`pitch`/`yaw`/`roll`）与插值同步。
5. **全新纯数据存档快照模块（`ECS.Snapshot`）**：
   - 专为 UrhoX 内置全局 `cjson`（RapidJSON）设计，1-based 紧凑数组避免大数字键 `%g` 精度丢失，自动重映射 Entity ID，且支持跨版本 SoA 字段增删/重排。
6. **AI Skill 工程化升级**：
   - `SKILL.md` 新增**场景决策矩阵**（防止小游戏过度设计）与 **`references/refactoring-oop-to-ecs.md` 旧项目渐进式重构剧本**；
   - 配套 **18 组自动化断言（`test_ecs.lua`）**、5,000 实体基准脚本，以及 `package_skill.sh --hub` 一键导出纯净 SkillHub 上传目录。

## 获取与使用方式

- **TapTap 制造 SkillHub 一键安装**：https://maker.taptap.cn/skills/@msxiaotian/urhox-ecs-framework
- **GitHub 仓库（含实机对比视频）**：https://github.com/MsXiaoTian-Gamer/urhox-ecs-framework
- **通用 Agent 一键安装**：
  ```bash
  npx skills add MsXiaoTian-Gamer/urhox-ecs-framework
  ```
- **直接引入 ECS 运行时**：把 `skills/urhox-ecs-framework/assets/ecs/` 复制到项目 `scripts/ecs/` 目录即可 `require("ecs.init")` 开箱使用。

欢迎大家在评论区反馈自己在 UrhoX 里遇到的性能瓶颈或新场景需求！
