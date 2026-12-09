-- GetLibQuestieDB as QuestieDB publishes it: `Contract(lib)` answers the contract this addon asks for with `lib`, and
-- fails the spec when it is asked for another one or under another name.
---@param lib table? nil is no QuestieDB installed: there is no GetLibQuestieDB at all
---@return (fun(contract: integer, addonName: string): table?)?
return function(lib)
	if lib == nil then
		return nil
	end
	return function(contract, addonName)
		assert(contract == 6, "the addon asks QuestieDB for contract 6, not " .. tostring(contract))
		assert(addonName == "ShortestPathForever", "the addon names itself, not " .. tostring(addonName))
		return lib
	end
end
