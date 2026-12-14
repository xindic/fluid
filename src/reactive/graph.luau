local exception = require("../utils/exception")
local flags = require("../flags")
local logging = require("../logging")
local scheduler = require("../scheduler")
local types = require("./types")

local running = coroutine.running
local status = coroutine.status
local find = table.find
local clear = table.clear
local isfrozen = table.isfrozen

local deferred_thread: thread? = nil
local batch_depth = 0
local flushing_eager = false
local pending_eval: { ReactiveNode<unknown> } = {}
local deferred_nodes: { ReactiveNode<unknown> } = {}
local version = 0

-- scopes are tracked per thread so async nodes keep tracking after they yield
local scopes: { [thread]: Node<any>? } = {}

export type SourceNode<T> = {
	last_evaluation: number,
	state: "clean",
	effect: false,

	cached_value: T,

	--- Other nodes that depend on the result of this node.
	dependents: { ReactiveNode<T> },
}

export type StableNode<T> = {
	last_evaluation: number,
	parent: Node<T> | false,
	-- index inside parent.children, lets destroy unlink in O(1)
	slot: number,
	children: { Node<T> } | false,

	--- Describes the effect to run to compute the result of this node.
	effect: false,

	state: "clean",
	cached_value: T,

	-- Cleanup functions run when the node dies
	cleanups: { () -> () } | false,

	-- only set on context provider nodes
	context: { [number]: unknown }?,
}

export type ReactiveNode<T> = {
	last_evaluation: number,
	parent: Node<T> | false,
	slot: number,
	children: { Node<T> } | false,

	--- Describes the effect to run to compute the result of this node.
	effect: types.Effect<T> | false,
	-- async is similar to eager, but unlike eager does not actually update the
	-- value. this is necessary to support a proper async reactive primitive
	evaluation: "eager" | "deferred" | "lazy" | "dead" | "async",

	-- clean: the cached_value result can be used immediately
	-- dirty: you need to recompute the node
	-- thread: the node is already being recomputed - throw an error!
	-- dead: the node is dead
	state: "clean" | "dirty" | thread | "dead",

	cached_value: T,

	cleanups: { () -> () } | false,
	context: { [number]: unknown }?,

	depending_on: { SourceNode<T> | ReactiveNode<T> },
	dependents: { ReactiveNode<T> },
	-- how many dependencies the current run has read so far
	cursor: number,

	queued: boolean?,
	rerun: boolean?,
}

export type Node<T> = ReactiveNode<T> | StableNode<T>

-- searches from the end: teardown is newest-first, so the node is usually last
local function find_and_swap_pop<T>(t: { T }, v: T)
	local n = #t

	for i = n, 1, -1 do
		if t[i] == v then
			t[i] = t[n]
			t[n] = nil
			return
		end
	end
end

local function report_cleanup_error(err: unknown): string
	return debug.traceback(tostring(err), 2)
end

-- newest first, like unwinding a stack: a cleanup can still use whatever was set up
-- before it. runs untracked so reads don't subscribe whichever scope is tearing down.
-- a throwing cleanup must not stop the rest from running, or connections leak
local function flush_cleanups<T>(node: Node<T>)
	local cleanups = node.cleanups
	if not cleanups or cleanups[1] == nil then
		return
	end

	local co = running()
	local previous = scopes[co]
	scopes[co] = nil

	for index = #cleanups, 1, -1 do
		local ok, err = xpcall(cleanups[index], report_cleanup_error)
		if not ok then
			logging.warn(`cleanup errored: {err}`)
		end
	end

	scopes[co] = previous
	clear(cleanups)
end

-- unlinks every dependency from index `from` onward
local function trim_dependencies<T>(node: ReactiveNode<T>, from: number)
	local depending_on = node.depending_on

	for index = #depending_on, from, -1 do
		find_and_swap_pop(depending_on[index].dependents, node)
		depending_on[index] = nil
	end
end

local function remove_dependencies<T>(node: ReactiveNode<T>)
	if node.depending_on[1] ~= nil then
		trim_dependencies(node, 1)
	end

	node.cursor = 0
end

local function attach_child<T>(parent: Node<T>, child: Node<T>)
	local children = parent.children
	if not children then
		children = {}
		parent.children = children
	end

	local slot = #children + 1
	children[slot] = child
	child.slot = slot
end

local function detach_from_parent<T>(node: Node<T>)
	local parent = node.parent
	if not parent then
		return
	end

	node.parent = false

	local children = parent.children :: { Node<T> }
	local slot = node.slot

	-- the slot can be stale if the parent cleared its list, so verify it
	if children[slot] ~= node then
		local found = find(children, node)
		if found == nil then
			return
		end
		slot = found
	end

	local last_slot = #children
	local last = children[last_slot]
	children[slot] = last
	last.slot = slot
	children[last_slot] = nil
end

local node_destroy: <T>(node: Node<T>) -> ()

local function node_destroy_owned<T>(node: Node<T>)
	local children = node.children
	if not children then
		return
	end

	-- newest child first. re-read the length each time since a cleanup can destroy a sibling
	while true do
		local last_slot = #children
		local child = children[last_slot]
		if child == nil then
			return
		end

		children[last_slot] = nil
		child.parent = false
		node_destroy(child)
	end
end

function node_destroy<T>(node: Node<T>)
	local reactive = node :: ReactiveNode<T>
	local is_reactive = reactive.evaluation ~= nil

	if is_reactive then
		reactive.state = "dead"
		reactive.evaluation = "dead"
		reactive.queued = false
		reactive.rerun = false
	end

	-- children were created after the node's own setup, so they unwind first
	detach_from_parent(node)
	node_destroy_owned(node)
	flush_cleanups(node)

	if is_reactive then
		remove_dependencies(reactive)
	end
end

local function get_scope(): Node<any>?
	return scopes[running()]
end

local function set_scope(node: Node<any>?)
	scopes[running()] = node
end

local function run_as_unsafe<T..., U...>(node: Node<any>?, fn: (U...) -> T..., ...: U...): T...
	local co = running()
	local old = scopes[co]
	scopes[co] = node

	local a, b = fn(...)

	scopes[co] = old
	return a, b
end

local function push_dependency_to_active_scope<T>(node: SourceNode<T> | ReactiveNode<T>)
	local scope = scopes[running()]
	if scope == nil or not scope.effect then
		return
	end

	local reactive_scope = scope :: ReactiveNode<any>
	local depending_on = reactive_scope.depending_on
	local cursor = reactive_scope.cursor

	-- the same source read twice in a row only needs one edge
	if cursor > 0 and depending_on[cursor] == node then
		return
	end

	cursor += 1
	reactive_scope.cursor = cursor

	-- a rerun usually reads the same sources in the same order, so the edge
	-- from last time can be kept without touching the source's dependents
	local existing = depending_on[cursor]
	if existing == node then
		return
	end

	if reactive_scope == node then
		error("node tried to add itself as dependency", 2)
	end

	if existing ~= nil then
		trim_dependencies(reactive_scope, cursor)
	end

	depending_on[cursor] = node
	local dependents = node.dependents
	dependents[#dependents + 1] = reactive_scope
end

local function effect_yield(thread: thread): exception.Identity
	return exception.new({
		kind = "yielded",
		trace = debug.traceback(thread, logging.errors.graph_effect_yielded()),
	})
end

-- errors leave fluid as plain strings, so remember the last one to avoid
-- wrapping it again when it passes through an outer effect
local last_raised: exception.Identity? = nil

local function raise(err: exception.Identity): never
	last_raised = err
	error(err.trace, 0)
end

local function effect_err(err: unknown): exception.Identity
	if last_raised and err == last_raised.trace then
		return last_raised
	elseif exception.is(err) then
		local new_err: exception.Identity = err :: any
		return new_err
	elseif type(err) == "string" then
		return exception.new({
			kind = "invoked",
			trace = debug.traceback(logging.errors.graph_effect_errored(err), 2),
			err = err,
		})
	else
		return exception.new({
			kind = "uncaught",
			trace = debug.traceback(logging.errors.unknown(tostring(err)), 2),
			err = tostring(err),
		})
	end
end

local graph = {}

local function guard_body(node: Node<any>?, fn: (...any) -> ...any, ...: any): (boolean, any, any)
	scopes[running()] = node
	return xpcall(fn, effect_err, ...)
end

-- strict mode: user code runs in its own coroutine so a yield fails only that
-- scope instead of suspending whatever triggered the update
local function run_guarded(node: Node<any>?, fn: (...any) -> ...any, ...: any): (boolean, any, any)
	local co = coroutine.create(guard_body)
	local resumed, ok, a, b = coroutine.resume(co, node, fn, ...)

	if status(co) == "suspended" then
		local err = effect_yield(co)
		scopes[co] = nil
		scheduler.cancel(co)
		return false, err, nil
	end

	scopes[co] = nil

	if not resumed then
		return false, effect_err(ok), nil
	end

	return ok, a, b
end

-- internal loops that only evaluate nodes; each node guards its own user code
local function run_unguarded(fn: (...any) -> ...any, ...: any): (boolean, any, any)
	local co = running()
	local previous = scopes[co]
	scopes[co] = nil

	local ok, a, b = xpcall(fn, effect_err, ...)

	scopes[co] = previous
	return ok, a, b
end

local function graph_run_as<T..., U...>(node: Node<any>?, fn: (U...) -> T..., ...: U...): (boolean, T...)
	if flags.strict and not (node and (node :: ReactiveNode<any>).evaluation == "async") then
		-- no cast on the call itself, that would truncate it to one value
		local guarded: (Node<any>?, (U...) -> T..., U...) -> (boolean, T...) = run_guarded :: any
		return guarded(node, fn, ...)
	end

	local co = running()
	local previous = scopes[co]
	scopes[co] = node

	local ok, a, b = xpcall(fn, effect_err, ...)

	scopes[co] = previous
	return ok, a, b
end

local function graph_defer_node<T>(node: ReactiveNode<T>)
	if node.state == "dirty" then
		return
	end

	node.state = "dirty"
	deferred_nodes[#deferred_nodes + 1] = node :: ReactiveNode<any>

	if deferred_thread == nil then
		deferred_thread = scheduler.defer(function()
			deferred_thread = nil
			graph.flush_deferred_nodes()
		end)
	end
end

local flush_eager: () -> ()
local function enqueue_eager(node: ReactiveNode<unknown>)
	if node.queued then
		return
	end

	node.queued = true
	pending_eval[#pending_eval + 1] = node
end

local function is_similar(a: unknown, b: unknown): boolean
	-- mutable tables always count as changed so in-place edits still propagate
	return a == b and (type(a) ~= "table" or isfrozen(a :: any))
end

local refresh_node: <T>(node: ReactiveNode<T>) -> ()

-- true when a dependency committed a value after this node last ran
local function needs_rerun<T>(node: ReactiveNode<T>): boolean
	local depending_on = node.depending_on
	if depending_on[1] == nil then
		return true
	end

	local last_evaluation = node.last_evaluation

	for _, dependency in depending_on do
		if dependency.last_evaluation > last_evaluation then
			return true
		end

		local state = dependency.state
		if state == "clean" or state == "dead" then
			continue
		end

		if state == "dirty" then
			refresh_node(dependency :: ReactiveNode<any>)

			if dependency.last_evaluation > last_evaluation then
				return true
			end
		elseif state == running() then
			raise(exception.new({
				kind = "fluid",
				trace = debug.traceback(logging.errors.graph_recursive_dependency_depeqco()),
			}))
		end
	end

	return false
end

local function recompute_node<T>(node: ReactiveNode<T>)
	node_destroy_owned(node)
	flush_cleanups(node)

	node.cursor = 0
	node.state = running()

	local previous_result = node.cached_value
	local success, result = graph_run_as(node, node.effect :: types.Effect<T>, previous_result)

	if node.state == "dead" then
		return
	end

	-- drop edges to whatever this run stopped reading
	local depending_on = node.depending_on
	if depending_on[node.cursor + 1] ~= nil then
		trim_dependencies(node, node.cursor + 1)
	end

	local rerun = node.rerun
	node.rerun = false
	node.state = "clean"

	if not success then
		raise(result)
	end

	local evaluation = node.evaluation
	local should_commit = evaluation ~= "async" and (evaluation == "eager" or not is_similar(previous_result, result))

	if should_commit then
		version += 1
		node.last_evaluation = version
		node.cached_value = result
	end

	if not rerun then
		return
	end

	if evaluation == "eager" or evaluation == "async" then
		node.state = "dirty"
		enqueue_eager(node :: ReactiveNode<any>)
		flush_eager()
	elseif evaluation == "deferred" then
		graph_defer_node(node)
	elseif evaluation == "lazy" then
		node.state = "dirty"
	end
end

-- brings a dirty node up to date without tracking it as a dependency
function refresh_node<T>(node: ReactiveNode<T>)
	if needs_rerun(node) then
		recompute_node(node)
	else
		node.state = "clean"
	end
end

local function graph_evaluate_node<T>(node: SourceNode<T> | ReactiveNode<T>): T
	local state = node.state

	if state == "clean" or node.effect == false then
		push_dependency_to_active_scope(node)
		return node.cached_value
	elseif state == "dirty" then
		refresh_node(node :: ReactiveNode<T>)
		push_dependency_to_active_scope(node)
		return node.cached_value
	elseif state == "dead" then
		return node.cached_value
	elseif state == running() then
		raise(exception.new({
			kind = "fluid",
			trace = debug.traceback(logging.errors.graph_recursive_dependency_coeqnost()),
		}))
	elseif status(state :: thread) == "dead" then
		-- its evaluation was aborted (yield in strict mode), so recompute
		(node :: ReactiveNode<T>).state = "dirty"
		return graph_evaluate_node(node)
	end

	return node.cached_value
end

local function graph_invalidate_loop<T>(node: SourceNode<T> | ReactiveNode<T>)
	if node.state == "dirty" or node.state == "dead" then
		return
	end

	for _, dependent in node.dependents do
		local state = dependent.state
		if state == "dirty" or state == "dead" then
			continue
		end

		graph_invalidate_loop(dependent)

		if state ~= "clean" then
			-- The remaining possible state is a running thread
			dependent.rerun = true
		elseif dependent.evaluation == "eager" or dependent.evaluation == "async" then
			dependent.state = "dirty"
			enqueue_eager(dependent :: ReactiveNode<any>)
		elseif dependent.evaluation == "deferred" then
			graph_defer_node(dependent)
		elseif dependent.evaluation == "lazy" then
			dependent.state = "dirty"
		end
	end
end

local function run_pending()
	local index = 1

	while true do
		local node = pending_eval[index]
		if node == nil then
			return
		end

		node.queued = false

		-- nothing tracks inside the flush, so skip evaluate's dependency push
		if node.state == "dirty" then
			refresh_node(node)
		elseif node.state ~= "dead" and node.state ~= "clean" then
			graph_evaluate_node(node)
		end

		index += 1
	end
end

flush_eager = function()
	if flushing_eager or batch_depth > 0 or pending_eval[1] == nil then
		return
	end

	flushing_eager = true

	local ok, err = run_unguarded(run_pending)

	if not ok then
		for _, node in pending_eval do
			node.queued = false
		end
	end

	clear(pending_eval)
	flushing_eager = false

	if not ok then
		raise(err)
	end
end

local function invalidate<T>(node: ReactiveNode<T> | SourceNode<T>)
	graph_invalidate_loop(node)
	flush_eager()
end

-- runs every deferred node; one failing node is reported and never stalls the rest
function graph.flush_deferred_nodes()
	if deferred_nodes[1] == nil then
		return
	end

	local index = 1

	while true do
		local node = deferred_nodes[index]
		if node == nil then
			break
		end

		if node.state == "dirty" then
			local ok, err = run_unguarded(graph_evaluate_node, node)

			if not ok then
				logging.warn(err.trace)
			end
		end

		index += 1
	end

	clear(deferred_nodes)
end

function graph.create_reactive_node<T>(
	parent: Node<T> | false,
	effect: types.Effect<T> | false,
	evaluation: "eager" | "deferred" | "lazy" | "async",
	cached_value: T
): ReactiveNode<T>
	version += 1

	local node: ReactiveNode<T> = {
		parent = parent,
		slot = 0,
		last_evaluation = version,

		effect = effect,
		evaluation = evaluation,
		state = "dirty",
		cached_value = cached_value,
		depending_on = {},
		dependents = {},
		cursor = 0,

		children = false,
		cleanups = false,
	}

	if parent then
		attach_child(parent, node)
	end

	if evaluation == "deferred" then
		deferred_nodes[#deferred_nodes + 1] = node :: ReactiveNode<any>
	end

	return node
end

function graph.create_stable_node<T>(parent: Node<T> | false)
	version += 1

	local node: StableNode<T> = {
		parent = parent,
		slot = 0,

		effect = false,
		state = "clean",
		last_evaluation = version,

		cached_value = nil :: any,

		children = false,
		cleanups = false,
	}

	if parent then
		attach_child(parent, node)
	end

	return node
end

function graph.create_source_node<T>(value: T): SourceNode<T>
	version += 1

	local node: SourceNode<T> = {
		last_evaluation = version,
		effect = false,
		cached_value = value,
		state = "clean",
		dependents = {},
	}

	return node
end

function graph.update_node<T>(node: ReactiveNode<T> | SourceNode<T>, value: T)
	local previous = node.cached_value
	if previous == value and (type(previous) ~= "table" or isfrozen(previous :: any)) then
		return
	end

	version += 1
	node.last_evaluation = version
	node.cached_value = value

	if node.dependents[1] ~= nil then
		graph_invalidate_loop(node)
		flush_eager()
	end
end

function graph.batch<T...>(callback: () -> T...): T...
	batch_depth += 1
	local results = table.pack(pcall(callback))
	batch_depth -= 1

	if batch_depth == 0 then
		flush_eager()
	end

	if not results[1] then
		error(results[2], 0)
	end

	return table.unpack(results, 2, results.n)
end

function graph.push_cleanup<T>(scope: Node<T>, cleanup: () -> ())
	local cleanups = scope.cleanups
	if cleanups then
		cleanups[#cleanups + 1] = cleanup
	else
		scope.cleanups = { cleanup }
	end
end

function graph.assert_scope<T>(): ReactiveNode<T> | StableNode<T>
	local scope = scopes[running()]

	if not scope then
		error(`cannot call {debug.info(2, "n")} outside of a fluid scope`, 2)
	end

	return scope
end

function graph.assert_stable_parent<T>(): StableNode<T>
	local scope = scopes[running()]

	if not scope then
		error(`cannot call {debug.info(2, "n")} without a parent scope`, 2)
	elseif scope.effect ~= false then
		error(
			`cannot call {debug.info(2, "n")} while the parent scope is reactive - this might be a component. consider using untrack() while creating the components.`,
			2
		)
	end

	return scope :: StableNode<T>
end

graph.get_scope = get_scope
graph.set_scope = set_scope
graph.flush_cleanups = flush_cleanups
graph.destroy_owned = node_destroy_owned
graph.defer_node = graph_defer_node
graph.invalidate = invalidate
graph.destroy = node_destroy
graph.run_as_unsafe = run_as_unsafe
graph.push_dependency = push_dependency_to_active_scope
graph.evaluate_node = graph_evaluate_node
graph.run_as = graph_run_as

return graph
