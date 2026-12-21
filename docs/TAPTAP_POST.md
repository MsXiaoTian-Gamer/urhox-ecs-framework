# 【开源 Skill 分享】UrhoX (Lua 5.4) 高性能 ECS 框架，解决割草/弹幕游戏掉帧与 GC 卡顿！

在用 **TapTap 制造（UrhoX 引擎 + Lua 5.4）** 做割草、弹幕、肉鸽或大群同屏玩法时，AI 默认生成的面向对象（OOP）写法经常会在实体超过几百个后出现明显掉帧：

- 每个实体一个嵌套 Table，热循环里反复做哈希查找
- 每帧创建临时表、`Vector3()`、字符串拼接 `x .. "," .. y`，引发 Lua GC 尖刺卡顿
- 子弹/敌人直接 `scene:CreateChild()`（且默认是 `REPLICATED` 模式）导致场景树和跨边界开销爆炸
- O(N^2) 两层循环做碰撞检测，同屏 500 个实体直接卡成 PPT

为了彻底解决这些问题，我整理并开源了一套 **UrhoX 高性能 ECS 框架 + AI Agent Skill（`urhox-ecs-framework`）**，既能让 AI 自动按数据导向（Data-Oriented）规范写代码，也内置了一套零依赖、可直接 `require` 的 Lua 5.4 ECS 运行时库。

## 核心亮点

1. **64 位整数分代 Entity ID**：使用 Lua 5.4 原生位运算 `(gen << 24) | idx`，零 Table 分配，天然防止悬空引用。
2. **SoA + SparseSet 双存储**：高频数值（坐标/速度/血量）用紧凑数组（SoA）顺序遍历，低频状态用 SparseSet O(1) Swap-and-Pop。
3. **零 GC 2D 空间哈希（SpatialHash）**：整数格键 + 复用桶数组，同屏数千实体碰撞查询接近 0 KB 帧内分配。
4. **UrhoX 专属 2D / 3D 渲染桥接**：
   - 2D 高密度同屏推荐 **NanoVG 批绘制模式**，不创建多余 Node；
   - 2D Sprite / 3D 模型内置 **`LOCAL` 模式节点池** + `Vector3` 复用，避免频繁 `CreateChild / Remove`。
5. **无缝融入 TapTap 制造 4 层架构**：清晰对接 `config.lua` -> `state.lua` -> `renderer.lua` -> `main.lua`。

## 获取与使用方式

- **GitHub 仓库**：`https://github.com/<your-github-username>/urhox-ecs-framework`
- **一键安装为 AI Skill**：
  ```bash
  npx skills add <your-github-username>/urhox-ecs-framework
  ```
- **TapTap 制造 / Skill 面板导入**：在仓库 Releases 下载 `urhox-ecs-framework.zip` 直接导入，或把 `skills/urhox-ecs-framework/assets/ecs/` 复制到项目的 `scripts/ecs/` 目录即可开箱使用。

欢迎大家在评论区反馈自己在 UrhoX 里遇到的性能瓶颈，或一起提 PR 完善 3D 物理与网络同步模块！
