---@meta

-- OpenXP 2.0 publishes a small integration API from its Core/API.lua. A companion reads the step its arrow leads to
-- and may keep OpenXP's own arrow down while it draws one; nothing else of OpenXP's tables is read or written.

---@class SPFOpenXPQuestGoal
---@field quest? integer
---@field action? "accept"|"turnin" nil for a goal that only keeps the quest's objectives live

---@class SPFOpenXPStep
---@field map integer the uiMapID of the step's target
---@field x number percent of that map
---@field y number percent of that map
---@field title string plain text, with the guide's colour tags removed
---@field quests? SPFOpenXPQuestGoal[]
---@field step? integer the step's position in the loaded guide
---@field guide? string the loaded guide's key

---@class SPFOpenXPAPI
---@field version integer
---@field GetStep fun(): SPFOpenXPStep?
---@field SetArrowHidden fun(hidden: boolean)

---@class SPFOpenXP
---@field API? SPFOpenXPAPI

---@type SPFOpenXP?
OpenXP = nil
