# TapTap 制造（UrhoX）4 层架构融合与工程指南（v1.5.0）

TapTap 制造项目推荐采用清晰的 4 层 Lua 5.4 解耦结构：`config.lua` -> `state.lua` -> `renderer.lua` -> `main.lua`。本指南说明如何将 UrhoX ECS 框架与引擎 UI、音频、存档、Profiler 及离线测试自然融合。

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
    │   ├── timers.lua
    │   ├── snapshot.lua
    │   ├── bridge_2d.lua
    │   └── bridge_3d.lua
    ├── config.lua            # 纯数值配置（敌人属性、波次、技能参数、池大小）
    ├── state.lua             # 持有 ECS World、SpatialHash、Timers、Events 与全部逻辑 Systems
    ├── renderer.lua          # 持有 Bridge2D / Bridge3D，只读 ECS 数据并绘制/同步
    └── main.lua              # UrhoX 入口：绑定生命周期事件、驱动 fixedStep 与渲染
```

## 各层职责边界

1. **`config.lua`**：不依赖任何引擎 API，只放静态平衡表（`ENEMY_ARCHETYPES`、`POOL_SIZES`、`FIXED_DT = 1 / 60`）。
2. **`state.lua`**：
   - 创建 `ECS.World.new({ maxEntities = config.MAX_ENTITIES })`、`SpatialHash`、`Timers`、`Events`。
   - 注册 SoA（含可选 `prev_pos`）与 SparseSet 组件。
   - 注册 `input`、`fixed_update`、`collision`、`cleanup` 系统。
   - 暴露 `state.init()`、`state.step(dt)`、`state.saveJSON()`、`state.loadJSON(str)`。
3. **`renderer.lua`**：
   - 初始化 `Bridge2D`（NanoVG / `StaticSprite2D` `LOCAL` 节点池）或 `Bridge3D`（`LOCAL` 节点池 / `StaticModelGroup` GPU 实例化）。
   - 注册 `bridge:bindWorld(world)`，确保实体销毁时自动归还节点（重置时调 `bridge:releaseAll()`）。
   - 提供 `renderer.sync(world)` 与 `renderer.drawNanoVG(vg, width, height)`，严禁在渲染层修改游戏血量/状态。
4. **`main.lua`**：
   - 在 `Start()` 中设置 `collectgarbage("generational", 20, 100)`，初始化 `state` 和 `renderer`。
   - **NanoVG 与 `urhox-libs/UI` 层级共存规范（关键！）**：
     UrhoX 中各 NanoVG 上下文按 render order 从小到大绘制：
     - 自己 `nvgCreate(1)` 的上下文默认 `-1`（在 UI 下方）；
     - `urhox-libs/UI`（HUD / Modal / Toast）固定在 **`999990`**；
     - `VirtualControls / GameHUD`（虚拟摇杆/按钮）固定在 **`999999`**。
     - 若游戏世界使用自定义 NanoVG 上下文（或拆分世界层 `0` + 飘字特效层 `100`），**必须在 `Start()`（或 `Update()`）中调用 `nvgSetRenderOrder(vg, 0)`，严禁在 `NanoVGRender` 回调内调用**（否则引擎报错 `Cannot modify render order during rendering callback` 并回退为 `-1`）：
     ```lua
     ---@type NVGContextWrapper|nil
     local vg = nil

     local function HandleNanoVGRender(eventType, eventData)
         if not vg then return end
         local graphics = GetGraphics()
         local dpr = graphics:GetDPR()
         local width = graphics:GetWidth() / dpr
         local height = graphics:GetHeight() / dpr

         nvgBeginFrame(vg, width, height, dpr)
         renderer.drawNanoVG(vg, width, height)
         nvgEndFrame(vg)
     end

     -- 在 Start() 中（先创建、设层级，再订阅；游戏 UI 交给 urhox-libs/UI）：
     vg = nvgCreate(1)
     if vg then
         nvgSetRenderOrder(vg, 0) -- 确保画在 urhox-libs/UI (999990) 下方
         SubscribeToEvent(vg, "NanoVGRender", HandleNanoVGRender)
     end
     ```
   - 在 `HandleUpdate(eventType, eventData)` 中通过 `local dt = eventData:GetFloat("TimeStep")` 读取帧间隔（切勿用 `eventData.TimeStep`），驱动 `state.step(dt)`。

## 基于 UrhoX 内置 `cjson` 的存档接入

UrhoX 已自动注册全局 `cjson`（无需 `require`）。结合 `ECS.Snapshot` 可轻松对接本地文件存档（`File`）或客户端云变量（`clientCloud`）：

```lua
-- 保存局中进度（仅存纯数据 Store，排除渲染句柄）
function state.saveRun()
    local snap, idMap = ECS.Snapshot.export(state.world, {
        soa = { "pos", "vel", "hp" },
        stores = { "tag_enemy", "tag_bullet" },
    })
    snap.playerIdx = idMap[state.playerId]
    snap.wave = state.wave
    return cjson.encode(snap)
end

-- 恢复局中进度（先全量校验存档结构与自定义字段，确认合法后再导入；失败时零破坏当前对局）
function state.loadRun(jsonStr, bridge)
    local okDecode, snap = pcall(cjson.decode, jsonStr)
    if not okDecode or type(snap) ~= "table" then
        return false
    end
    local valid = ECS.Snapshot.validate(state.world, snap)
    if not valid then
        return false
    end
    if snap.playerIdx ~= nil then
        local maxN = snap.entityCount or 0
        if type(snap.playerIdx) ~= "number"
            or snap.playerIdx ~= math.floor(snap.playerIdx)
            or snap.playerIdx < 1
            or snap.playerIdx > maxN then
            return false
        end
    end
    if snap.wave ~= nil then
        if type(snap.wave) ~= "number"
            or snap.wave ~= snap.wave
            or snap.wave == math.huge
            or snap.wave ~= math.floor(snap.wave)
            or snap.wave < 1 then
            return false
        end
    end
    -- Snapshot.import 内部也会在 clearEntities() 前执行全量预校验，避免损坏存档清空现局
    local okImport, logicalToId = pcall(ECS.Snapshot.import, state.world, snap)
    if not okImport or type(logicalToId) ~= "table" then
        return false
    end
    bridge:releaseAll()
    state.playerId = snap.playerIdx and logicalToId[snap.playerIdx] or nil
    state.wave = snap.wave or 1
    -- 遍历存活实体为需要 2D/3D Node 的实体重新 acquireNode(...)
    return true
end
```

## 接入 `urhox-libs/Profiler` 实时性能监控

开发阶段可将 `World:setPhaseObserver` 直接挂接到 UrhoX 自带的 `urhox-libs/Profiler`：

```lua
local ProfilerCore = require("urhox-libs.Profiler.Profiler")

if DEBUG_MODE then
    world:setPhaseObserver(
        function(phase) ProfilerCore:beginScope("ECS." .. phase) end,
        function(phase) ProfilerCore:endScope("ECS." .. phase) end
    )
end
```

发布版本传入 `world:setPhaseObserver(nil, nil)` 即恢复零开销。

## 离线测试与 TapTap 制造构建验收

1. **自动化自检**：
   - 本机有 Lua 5.4 时直接执行 `lua5.4 scripts/test_ecs.lua` 与 `lua5.4 scripts/benchmark.lua`。
   - 无本机 Lua 5.4 时，可将本 Skill 自带的 `scripts/test_ecs.lua`（或 `scripts/benchmark.lua`）复制到项目 `scripts/` 目录，在 UrhoX 离线脚本模式（`procedural-lua-headless`）的 `Start()` 中用 `pcall(require, "test_ecs")` 运行全部 18 组断言后调用 `engine:Exit()`（`test_ecs.lua` 已内置对 UrhoX 运行时的兼容保护）。
2. **构建与试玩检查**：
   - 使用当前环境已配置的 TapTap Maker MCP 构建工具（如 `maker_build_current_directory`）或已安装的本地 CLI 触发构建与预览。如需手动安装或首次联网拉取 CLI 包，**必须先征得用户明确同意**（不要使用 `npx -y` 静默下载并执行 npm 包）。
   - 试玩后务必通过 TapTap 制造的预览/调试日志面板检查运行时输出：确认无 `nil value`、无 `nvgSetRenderOrder` 报错、无组件越界、稳态无 GC 掉帧。

## 上传到 TapTap 制造 SkillHub 注意事项

- SkillHub 发布页读取云端工作区的 `/workspace/.agent/skills/<目录名>`。
- 在项目的「文档 / Skill → Skill」面板上传文件时，直接上传纯文本 `.md` 与 `.lua` 源文件并拖入对应子目录：
  - 不上传 `.sh` 脚本或嵌套 `.zip` 压缩包；
  - 单个文件不超过 **500 KB**；
  - 发布前确认云端目录包含 `SKILL.md` 与全部依赖文件，点击「嗒啦啦帮填」核对无误后再提交发布。
