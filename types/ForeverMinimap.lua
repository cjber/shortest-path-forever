---@meta

-- The optional ForeverMinimap addon's public table, only the field UI/MinimapView.lua reads.
---@class SPFForeverMinimap
---@field routeView? fun(): number?, number? yards round the player its far-zoom map shows and the facing (0, north up); nil at the game's own zoom

---@type SPFForeverMinimap?
ForeverMinimap = nil
