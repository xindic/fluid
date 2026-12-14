local action = require("./action")
local graph = require("../reactive/graph")
local properties = require("./properties")
local types = require("../reactive/types")

type Result = Instance | { Result } | () -> Result

type ChildBinding = Instance | (() -> Result)

-- values are stored raw; functions bind reactively, anything else is set once
type PendingBindings = {
	properties: { [string]: any },
	children: { ChildBinding },

	event_names: { string },
	event_callbacks: { any },
	actions: { action.Identity },

	parent: any,
	has_parent: boolean,
}

local pending_pool: { PendingBindings } = {}

-- per class, true when the member is a signal; lets repeat binds skip the pcall'd lookup
local member_is_event: { [string]: { [string]: boolean } } = {}

local function get_property(inst: Instance, property: string): any
	return (inst :: any)[property]
end

local function bind_property<T>(inst: Instance, property: string, value: types.Readable<T>)
	local property_node = graph.create_reactive_node(graph.assert_stable_parent(), function()
		inst[property] = value()
		return nil
	end, "eager", nil)

	graph.evaluate_node(property_node)
end

local function bind_event(inst: Instance, event_name: string, func: <T...>(T...) -> ())
	local event = (inst :: any)[event_name] :: RBXScriptSignal
	local connection = event:Connect(func)

	graph.push_cleanup(graph.assert_scope(), function()
		connection:Disconnect()
	end)
end

local function reactive_child_effect(
	inst: Instance,
	func: () -> Result,
	sets: {
		new: { [Instance]: true },
		current: { [Instance]: true },
	}
)
	local new_child_set = sets.new
	local current_child_set = sets.current
	local source_result = func()

	if not source_result then
		for old_inst in current_child_set do
			old_inst.Parent = nil
		end

		table.clear(current_child_set)
		table.clear(new_child_set)

		return sets
	end

	local function process_child(child: Result)
		if typeof(child) == "Instance" then
			new_child_set[child] = true

			if current_child_set[child] then
				current_child_set[child] = nil
				return
			end

			child.Parent = inst
			return
		end

		if typeof(child) == "function" then
			local children: { new: { [Instance]: true }, current: { [Instance]: true } } = { new = {}, current = {} }

			graph.create_reactive_node(graph.get_scope(), function(value)
				return reactive_child_effect(inst, child, value)
			end, "deferred", children)

			graph.push_cleanup(graph.get_scope(), function()
				for child in children.current do
					child.Parent = nil
				end
			end)

			return
		end

		for _, child in child do
			process_child(child)
		end

		return
	end

	process_child(source_result)

	for child in current_child_set do
		child.Parent = nil
	end

	table.clear(current_child_set)
	sets.current, sets.new = new_child_set, current_child_set

	return sets
end

local function bind_reactive_child(inst: Instance, func: () -> Result)
	local stable_node = graph.get_scope() :: graph.StableNode<unknown>

	local children: { new: { [Instance]: true }, current: { [Instance]: true } } = { new = {}, current = {} }

	local property_node = graph.create_reactive_node(stable_node :: any, function(value)
		return reactive_child_effect(inst, func, value)
	end, "deferred", children)

	graph.evaluate_node(property_node)
end

local function is_event(inst: Instance, class_members: { [string]: boolean }, name: string): boolean
	local cached = class_members[name]
	if cached ~= nil then
		return cached
	end

	local success, member = pcall(get_property, inst, name)
	if not success then
		error(`Property or event {name} does not exist on {inst.ClassName}`, 4)
	end

	local event = typeof(member) == "RBXScriptSignal"
	class_members[name] = event

	return event
end

local function process_props(
	inst: Instance,
	class_members: { [string]: boolean },
	props: { [any]: any },
	pending: PendingBindings
)
	local nested_props: { { [any]: any } }? = nil

	for key, value in props do
		local key_type = type(key)

		if key_type == "string" then
			local name = key

			if name == "Parent" then
				pending.parent = value
				pending.has_parent = true
				continue
			end

			if is_event(inst, class_members, name) then
				assert(type(value) == "function", `Event {name} on {inst.ClassName} requires a callback`)

				local events = pending.event_names
				events[#events + 1] = name
				pending.event_callbacks[#events] = value
			else
				pending.properties[name] = value
			end

			continue
		end

		if key_type == "number" then
			if action.is_action(value) then
				table.insert(pending.actions, value)
			elseif type(value) == "table" then
				if nested_props then
					table.insert(nested_props, value)
				else
					nested_props = { value }
				end
			elseif type(value) == "function" or typeof(value) == "Instance" then
				table.insert(pending.children, value)
			end

			continue
		end

		if typeof(value) == "Instance" then
			table.insert(pending.children, value)
		end
	end

	if nested_props then
		for index = 1, #nested_props do
			process_props(inst, class_members, nested_props[index], pending)
		end
	end
end

local function take_pending(): PendingBindings
	local pending = table.remove(pending_pool)
	if pending then
		return pending
	end

	return {
		properties = {},
		children = {},

		event_names = {},
		event_callbacks = {},
		actions = {},

		parent = nil,
		has_parent = false,
	}
end

local function release_pending(pending: PendingBindings)
	table.clear(pending.properties)
	table.clear(pending.children)
	table.clear(pending.event_names)
	table.clear(pending.event_callbacks)
	table.clear(pending.actions)
	pending.parent = nil
	pending.has_parent = false

	table.insert(pending_pool, pending)
end

local function apply_pending(inst: Instance, pending: PendingBindings)
	for name, value in pending.properties do
		if type(value) == "function" then
			bind_property(inst, name, value)
		else
			(inst :: any)[name] = value
		end
	end

	local children = pending.children
	for index = 1, #children do
		local child = children[index]

		if typeof(child) == "Instance" then
			child.Parent = inst
		else
			bind_reactive_child(inst, child :: () -> Result)
		end
	end

	if pending.has_parent then
		local parent = pending.parent

		if type(parent) == "function" then
			bind_property(inst, "Parent", parent)
		else
			inst.Parent = parent
		end
	end

	local event_names = pending.event_names
	local event_callbacks = pending.event_callbacks
	for index = 1, #event_names do
		bind_event(inst, event_names[index], event_callbacks[index])
	end

	local actions = pending.actions
	for index = 1, #actions do
		actions[index].callback(inst)
	end
end

local function bind<T>(inst: Instance & T, props: properties.PropertiesFor<T>)
	-- mock tables in tests have no ClassName, so they skip the cache
	local class_name: string? = (inst :: any).ClassName
	local class_members = if class_name then member_is_event[class_name] else {}
	if not class_members then
		class_members = {}
		member_is_event[class_name :: string] = class_members
	end

	-- a prop error drops this buffer instead of returning it, so the pool never sees a half-filled one
	local pending = take_pending()
	process_props(inst, class_members, props :: any, pending)
	apply_pending(inst, pending)
	release_pending(pending)

	return inst
end

return bind
