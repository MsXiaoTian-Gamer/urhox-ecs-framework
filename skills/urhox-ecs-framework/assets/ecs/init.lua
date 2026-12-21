--- UrhoX High-Performance ECS Framework (Lua 5.4)
--- Unified entry module.

local M = {}

M.VERSION = "1.1.1"
M.World = require("ecs.world")
M.Pool = require("ecs.pool")
M.SpatialHash = require("ecs.spatial_hash")
M.Events = require("ecs.events")
M.Bridge2D = require("ecs.bridge_2d")
M.Bridge3D = require("ecs.bridge_3d")

return M
