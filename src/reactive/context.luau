local graph = require("./graph")

export type Context<T> = (() -> T) & (<U>(value: T, component: () -> U) -> U)

local nil_value = newproxy()
local count = 0

local function read_context(id: number, has_default: boolean, default: unknown): unknown
	local scope = graph.get_scope()

	while scope do
		local values = scope.context
		local value = if values then values[id] else nil

		if value ~= nil then
			return if value == nil_value then nil else value
		end

		scope = scope.parent or nil
	end

	if not has_default then
		error("context was read outside of a provider and has no default", 3)
	end

	return default
end

local function provide_context<U>(id: number, value: unknown, component: () -> U): U
	local parent = graph.get_scope()
	if not parent then
		error("cannot provide a context outside of a fluid scope", 3)
	end

	local node = graph.create_stable_node(parent)
	node.context = { [id] = if value == nil then nil_value else value }

	local result: U
	local ok, err = graph.run_as(node, function()
		result = component()
		return nil
	end)

	if not ok then
		graph.destroy(node)
		error(err.trace, 0)
	end

	return result
end

local function context<T>(...: T): Context<T>
	count += 1
	local id = count
	local has_default = select("#", ...) > 0
	local default = ...

	return function(...: any): any
		if select("#", ...) == 0 then
			return read_context(id, has_default, default)
		end

		local value, component = ...
		return provide_context(id, value, component)
	end :: any
end

return context
