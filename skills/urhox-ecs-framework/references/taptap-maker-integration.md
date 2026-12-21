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
   - 初始化 `Bridge2D`（NanoVG / Sprite2D）或 `Bridge3D`（`LOCAL` 节点池）。
   - 注册 `world:onDestroy(function(e) bridge:release(e) end)`，确保实体销毁时自动归还视觉资源。
   - 提供 `renderer.sync(world)` 与 `renderer.drawNanoVG(vg, world)`，严禁在渲染层修改游戏血量/状态。
4. **`main.lua`**：
   - 在 `Start()` 中设置 `collectgarbage("generational", 20, 100)`，初始化 `state` 和 `renderer`。
   - 在 `HandleUpdate(eventType, eventData)` 中使用固定步长累加器驱动 `state.step(dt)`，并调用 `renderer.sync(state.world)`。

## TapTap 制造构建与验收检查

1. 使用 TapTap Maker CLI 或 MCP 触发构建与本地预览：
   ```bash
   npx -y @taptap/maker build --target-dir <project_dir> --json
   ```
2. 试玩后务必检查 `.maker/logs/runtime/runtime.log`：
   - 确认无 `nil value`、无组件越界、无 `CreateChild` 参数错误。
   - 确认同屏实体达到设计上限时无明显掉帧或 GC 卡顿。
