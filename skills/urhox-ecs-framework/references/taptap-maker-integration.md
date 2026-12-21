# TapTap 制造（UrhoX）4 层架构融合指南

TapTap 制造项目推荐采用清晰的 4 层 Lua 5.4 解耦结构：`config.lua` -> `state.lua` -> `renderer.lua` -> `main.lua`。本指南说明如何将 UrhoX ECS 框架自然融入这 4 层，避免代码纠缠。

## 目录建议

```text
<your-taptap-maker-project>/
├── assets/                   # 美术与音效资源
└── scripts/
    ├── ecs/                  # 从本 Skill 的 assets/ecs/ 复制
    │   ├── init.lua
    │   ├── world.lua
    │   ├── pool.lua
    │   ├── spatial_hash.lua
    │   ├── events.lua
    │   ├── bridge_2d.lua
    │   └── bridge_3d.lua
    ├── config.lua            # 纯数值配置（敌人属性、波次、技能参数、池大小）
    ├── state.lua             # 持有 ECS World、SpatialHash 与全部逻辑 Systems
    ├── renderer.lua          # 持有 Bridge2D / Bridge3D，只读 ECS 数据并绘制/同步
    └── main.lua              # UrhoX 入口：绑定生命周期事件、驱动 fixedStep 与渲染
```

## 各层职责边界

1. **`config.lua`**：不依赖任何引擎 API，只放静态平衡表（如 `ENEMY_ARCHETYPES`、`POOL_SIZES`、`FIXED_DT = 1 / 60`）。
2. **`state.lua`**：
   - 创建 `ECS.World.new({ maxEntities = config.MAX_ENTITIES })`。
   - 注册 SoA 与 SparseSet 组件。
   - 注册 `input`、`fixed_update`、`collision`、`cleanup` 系统。
   - 提供 `state.init()`、`state.spawnEnemy(...)`、`state.step(dt)`。
3. **`renderer.lua`**：
   - 初始化 `Bridge2D`（NanoVG / `StaticSprite2D` `LOCAL` 节点池，注意 `Sprite2D` 是 Resource，需挂载 `StaticSprite2D` 组件并调用 `:SetSprite(...)`）或 `Bridge3D`（`LOCAL` 节点池）。
   - 注册 `bridge:bindWorld(world)`，确保实体销毁时自动且分代安全地归还视觉资源（场景重置时调用 `bridge:releaseAll()`）。
   - 提供 `renderer.sync(world)` 与 `renderer.drawNanoVG(vg, world)`，严禁在渲染层修改游戏血量/状态。
4. **`main.lua`**：
   - 在 `Start()` 中设置 `collectgarbage("generational", 20, 100)`，初始化 `state` 和 `renderer`。
   - 若使用 NanoVG 批绘制模式，必须在 `Start()` 中创建上下文，并**先定义处理函数再订阅** `NanoVGRender` 事件（字符串形式订阅只查全局函数且须先定义，直接传 `local` 函数引用更安全）：
     ```lua
     local vg = nil

     local function HandleNanoVGRender(eventType, eventData)
         local graphics = GetGraphics()
         local dpr = graphics:GetDPR()
         local width = graphics:GetWidth() / dpr
         local height = graphics:GetHeight() / dpr

         nvgBeginFrame(vg, width, height, dpr)
         renderer.drawNanoVG(vg, state.world)
         nvgEndFrame(vg)
     end

     -- 在 Start() 中：
     vg = nvgCreate(1)
     SubscribeToEvent(vg, "NanoVGRender", HandleNanoVGRender)
     ```
   - 在 `HandleUpdate(eventType, eventData)` 中通过 `local dt = eventData:GetFloat("TimeStep")` 读取帧间隔（切勿用 `eventData.TimeStep`），使用固定步长累加器驱动 `state.step(dt)`（仅同步 `StaticSprite2D` / 3D Node 变换；**不要**在此处直接调用 NanoVG 绘制）。

## TapTap 制造构建与验收检查

1. 使用当前环境已配置的 TapTap Maker MCP 构建工具（如 `maker_build_current_directory`）或已安装的本地 CLI 触发构建与预览。如需手动安装或首次联网拉取 CLI 包，**必须先征得用户明确同意**，再由用户执行（不要使用 `npx -y` 静默下载并执行 npm 包）。
2. 试玩后务必检查运行日志（云端环境查看 `/opt/log/dev/user_script.log`，联网项目服务端另查 `/opt/log/dev/server_user_script.log`；本地预览则查看本地运行时日志）：
   - 确认无 `nil value`、无组件越界、无 `CreateChild` 参数错误。
   - 确认同屏实体达到设计上限时无明显掉帧或 GC 卡顿。

## 上传到 TapTap 制造 SkillHub 注意事项

- SkillHub 发布页不直接导入 ZIP 或 GitHub 链接，而是读取云端工作区的 `/workspace/.agent/skills/<目录名>`。
- 在项目的「文档 / Skill → Skill」面板上传文件时：
  - 单个文件不超过 **500 KB**；
  - 不上传 `.sh` 脚本或嵌套 `.zip`，直接上传 `.md` 与 `.lua` 源文件并拖入对应子目录；
  - 发布前先点击「嗒啦啦帮填」验证云端目录确实包含 `SKILL.md` 与全部依赖文件。
