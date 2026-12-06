-- LibDataBroker-1.1, when a display bar embeds the library. The launcher only registers when LibStub finds it.
---@class SPFDataBrokerObject
---@field type string
---@field label string
---@field icon string
---@field OnClick fun(frame: Frame, button: string)
---@field OnTooltipShow fun(tooltip: GameTooltip)

---@class SPFDataBroker
---@field NewDataObject fun(self: SPFDataBroker, name: string, object: SPFDataBrokerObject): SPFDataBrokerObject

-- LibStub is a callable table; the second argument asks for nil instead of an error when the library is absent.
---@type fun(name: string, silent?: boolean): any
LibStub = nil
