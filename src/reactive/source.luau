local graph = require("./graph")
local types = require("./types")
local untrack = require("./untrack")

local push_dependency = graph.push_dependency
local update_node = graph.update_node

local function source<T>(initial_value: T): types.Source<T>
	local node = graph.create_source_node(initial_value)

	-- varargs tell f() apart from f(nil)
	return function(...: any): T
		if select("#", ...) == 0 then
			push_dependency(node)
			return node.cached_value
		end

		local value: any = ...

		-- a function is an updater, called untracked with the current value; its return
		-- value is set (returning the same unfrozen table notifies, so in-place changes work).
		-- storing a function in a source means wrapping it: src(function() return fn end)
		if type(value) == "function" then
			local updater = value :: (T) -> T
			local current = node.cached_value
			value = untrack(function(): T
				return updater(current)
			end)
		end

		update_node(node, value)
		return value
	end :: any
end

return source :: <T>(value: T) -> types.Source<T>
