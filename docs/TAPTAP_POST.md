# 【开源 Skill 分享】UrhoX (Lua 5.4) 高性能 ECS 框架 v1.1.0，解决割草/弹幕游戏掉帧与 GC 卡顿！

在用 **TapTap 制造（UrhoX 引擎 + Lua 5.4）** 做割草、弹幕、肉鸽或大群同屏玩法时，AI 默认生成的面向对象（OOP）写法经常会在实体超过几百个后出现明显掉帧：

- 每个实体一个嵌套 Table，热循环里反复做哈希查找
- 每帧创建临时表、`Vector3()`、字符串拼接 `x .. "," .. y`，引发 Lua GC 尖刺卡顿
- 子弹/敌人直接 `scene:CreateChild()`（且默认是 `REPLICATED` 模式），或循环里逐实体调用 `nvgBeginPath / nvgRGBA / nvgFill`，开销爆炸
- O(N^2) 两层循环做碰撞检测，同屏 500 个实体直接卡成 PPT

为了彻底解决这些问题，我整理并开源了一套 **UrhoX 高性能 ECS 框架 + AI Agent Skill（`urhox-ecs-framework` v1.1.0）**，既能让 AI 自动按数据导向（Data-Oriented）规范写代码，也内置了一套零依赖、可直接 `require` 的 Lua 5.4 ECS 运行时库与自动化自检套件。

## v1.1.0 核心亮点

1. **64 位整数分代 Entity ID + 全链路防悬空校验**：使用 Lua 5.4 原生位运算 `(gen << 24) | idx`，零 Table 分配；`has / getComponent / getSoAIndex / clearEntities / Bridge:release` 全链路校验分代，重开对局不串号。
2. **SoA + SparseSet 双存储**：高频数值（坐标/速度/血量，最多 8 字段）用紧凑数组（SoA）顺序遍历，低频状态用 SparseSet O(1) Swap-and-Pop。
3. **Ping-Pong 双缓冲延迟销毁**：`onDestroy` 钩子触发父子链式销毁也不漏删、不污染队列；支持 `removeSystem()` 与渲染插值 `getAlpha()`。
4. **64-bit 位打包零 GC 空间哈希（`SpatialHash`）**：覆盖 ±10 亿格零冲突、零字符串拼接，内置 `shrink()` 空桶回收与 `stats()` 占用诊断。
5. **全新零 GC 帧内事件缓冲（`events.lua`）**：SoA 并行数组承载命中、飘字、音效和特效事件，告别闭包广播 GC。
6. **UrhoX 专属 2D / 3D 渲染桥接**：
   - `Bridge2D` 新增 **NanoVG 单路径合批（`drawNanoVGCircleBatch`）**，500~5,000+ 实体零 Node 创建；
   - `Bridge2D / Bridge3D` 均内置 **`LOCAL` 模式节点池**、`bindWorld()` 自动回收、`releaseAll()` 一键清理与 `Vector3 / Quaternion` 复用（3D 支持位置、yaw、scale）。
7. **自带自动化自检与性能基准**：内置 `test_ecs.lua`（7 组核心断言）与 `benchmark.lua`（5,000 实体基准），并附带 2D 割草实机对比视频。

## 获取与使用方式

- **GitHub 仓库（含实机对比视频）**：`https://github.com/MsXiaoTian-Gamer/urhox-ecs-framework`
- **一键安装为 AI Skill**：
  ```bash
  npx skills add MsXiaoTian-Gamer/urhox-ecs-framework
  ```
- **TapTap 制造云端 Skill 导入提示**：在 TapTap 制造「文档 / Skill」中上传时，直接上传纯 `.md` / `.lua` 文件（单文件 ≤ 500 KB），忽略 `.sh` 脚本与嵌套 `.zip`；或把 `skills/urhox-ecs-framework/assets/ecs/` 复制到项目 `scripts/ecs/` 目录即可开箱使用。

欢迎大家在评论区反馈自己在 UrhoX 里遇到的性能瓶颈，或一起提 PR 完善 3D 物理与网络同步模块！
