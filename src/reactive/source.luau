local graph = require("./graph")
local types = require("./types")
local untrack = require("./untrack")

local push_dependency = graph.push_dependency
local update_node = graph.update_node

local isfrozen = table.isfrozen

local function source<T>(initial_value: T): types.Source<T>
	local node = graph.create_source_node(initial_value)

	-- varargs tell f() apart from f(nil)
	return function(...: any): T
		if select("#", ...) == 0 then
			push_dependency(node)
			return node.cached_value
		end

		local value: any = ...

		-- a function is an updater, called untracked with the current value;
		-- storing a function in a source means wrapping it: src(function() return fn end)
		if type(value) == "function" then
			local updater = value :: (T) -> T?
			local current: any = node.cached_value
			local result = untrack(function(): T?
				return updater(current)
			end)

			if result ~= nil then
				value = result
			elseif type(current) ~= "table" then
				error("source updater returned nil; return the new value, or set nil with src(nil)", 2)
			elseif isfrozen(current) then
				error("source updater cannot change a frozen table in place; return a new table", 2)
			else
				-- nothing returned: the table was changed in place, so set it again to notify
				value = current
			end
		end

		update_node(node, value)
		return value
	end :: any
end

return source :: <T>(value: T) -> types.Source<T>
