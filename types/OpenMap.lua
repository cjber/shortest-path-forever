---@meta

-- OpenMap's public API for other addons (its API.lua: major 1, version 2, with the controller view's GetPadMap, Showing
-- and WorldFromMap from version 7). Read-only, and every call is safe before the map has opened. UI/OpenMap.lua reads
-- these only when the corresponding functions exist.
---@class OpenMapAPI
---@field major number
---@field version number
---@field IsStitched fun(): boolean
---@field CanvasFromWorldPos? fun(continent: number, x: number, y: number): number?, number?
---@field CursorPosition? fun(): number?, number?
---@field MapAt? fun(u: number, v: number): number?
---@field MapFromWorld? fun(uiMapID: number, u: number, v: number): number?, number?
---@field ArtTopLevel? fun(): number?
---@field Showing? fun(): string|false
---@field GetPadMap? fun(): Frame?, number?, number?, number?, number?
---@field WorldFromMap? fun(uiMapID: number, x: number, y: number): number?, number?

---@type OpenMapAPI?
OpenMapAPI = nil
