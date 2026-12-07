---@class SPFVoyagerAPI
---@field GetAPIVersion fun(self: SPFVoyagerAPI): number
---@field GetNextArrival fun(self: SPFVoyagerAPI, service: string, side: string): number?, number?, boolean, number?, string?, number?

---@type SPFVoyagerAPI?
VoyagerForeverAPI = nil

---@class SPFNauticus
---@field rtts table<number, number>
---@field platforms table<number, table<number, {index: number?}>>
---@field GetLastSync fun(self: SPFNauticus, id: number): number?
---@field GetKnownCycle fun(self: SPFNauticus, id: number): number?
---@field GetCycleByIndex fun(self: SPFNauticus, id: number, index: number): number?

---@type SPFNauticus?
NauticusClassic = nil
