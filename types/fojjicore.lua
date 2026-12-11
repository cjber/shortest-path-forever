---@meta

-- FojjiCore 4.1.4 (CurseForge project 899951) publishes its addon table as the global FojjiCoreNS. On WoW: Forever its
-- Dungeon Journal module (FojjiCoreNS.DJ) holds Way, the /way command unless TomTom owns it, and WP, the waypoint list
-- that command fills. Only these published fields are read, and only Way.Run is hooked.

---@class SPFFojjiCoreWaypoint
---@field m integer the uiMapID
---@field x number normalized 0-1 on that map
---@field y number normalized 0-1 on that map
---@field title? string the words after the coordinates

---@class SPFFojjiCoreWay
---@field Run? fun(message?: string, quiet?: boolean)
---@field Parse? fun(message?: string): "clear"|integer, number?, number?, string?

---@class SPFFojjiCoreWP
---@field FindAt? fun(map: integer, x: number, y: number): SPFFojjiCoreWaypoint?

---@class SPFFojjiCoreDJ
---@field Way? SPFFojjiCoreWay
---@field WP? SPFFojjiCoreWP

---@class SPFFojjiCore
---@field DJ? SPFFojjiCoreDJ

---@type SPFFojjiCore?
FojjiCoreNS = nil
