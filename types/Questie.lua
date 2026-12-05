---@meta

-- A Questie world map or minimap icon (Modules/FramePool/QuestieFramePool.lua and Modules/Map/QuestieMap.lua).
-- The QuestieFrame button holds the spawn it marks. Journey/JourneyInput.lua reads these fields.
---@class SPFQuestieIcon : Button
---@field data? table the icon's quest and spawn data, set while the icon is drawn
---@field x? number the spawn's place on its zone map, in percent
---@field y? number
---@field UiMapID? number the zone map x and y are on
---@field miniMapIcon? boolean false on the world map's icon, true on its minimap twin
