local graph = require("./graph")

local function untrack<T>(source: () -> T): T
	local scope = graph.get_scope()
	if not scope or not scope.effect then
		return source()
	end

	-- sources only track into scopes with an effect, so hide it while reading
	local effect = scope.effect
	scope.effect = false :: any

	local ok, value = pcall(source)

	scope.effect = effect

	if not ok then
		error(value, 0)
	end

	return value
end

return untrack
