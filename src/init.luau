local action = require("@self/instances/action")
local anim_values = require("@self/anim/values")
local async = require("@self/reactive/async")
local bind = require("@self/instances/bind")
local changed = require("@self/instances/changed")
local cleanup = require("@self/reactive/cleanup")
local context = require("@self/reactive/context")
local create = require("@self/instances/create")
local deferred = require("@self/reactive/deferred")
local derive = require("@self/reactive/derive")
local effect = require("@self/reactive/effect")
local flags = require("@self/flags")
local for_keys = require("@self/instances/for_keys")
local for_values = require("@self/instances/for_values")
local graph = require("@self/reactive/graph")
local interval = require("@self/utils/interval")
local lerp = require("@self/anim/lerp")
local mount = require("@self/instances/mount")
local read = require("@self/utils/read")
local root = require("@self/reactive/root")
local scheduler = require("@self/scheduler")
local show = require("@self/utils/show")
local show_delay = require("@self/utils/show_delay")
local source = require("@self/reactive/source")
local spring = require("@self/anim/spring")
local switch = require("@self/utils/switch")
local switch_delay = require("@self/utils/switch_delay")
local tags = require("@self/utils/tags")
local types = require("@self/reactive/types")
local untrack = require("@self/reactive/untrack")
local tween: typeof(require("@self/anim/tween"))

export type UsedAs<T> = types.UsedAs<T>
export type Source<T> = types.Source<T>
export type Action = action.Identity
export type PropertiesFor<T> = create.PropertiesFor<T>
export type Animatable = anim_values.Animatable
export type Context<T> = context.Context<T>

local scheduler_thread: thread? = nil

local function step(delta_time: number)
	scheduler.step(delta_time)

	graph.flush_deferred_nodes()
	graph.batch(function()
		lerp.step(delta_time)
		spring.step(delta_time)

		if tween ~= nil then
			tween.step(delta_time)
		end
	end)
end

if game then
	local RunService = game:GetService("RunService")
	tween = require("@self/anim/tween")

	scheduler_thread = task.spawn(function()
		while true do
			local delta_time = RunService.PreRender:Wait()

			step(delta_time)
		end
	end)
end

local fluid = {}

fluid.create = create
fluid.mount = mount
fluid.tags = tags
fluid.bind = bind
fluid.changed = changed

-- actions
fluid.action = action.create
fluid.is_action = action.is_action

-- Reactive graph
fluid.cleanup = cleanup
fluid.derive = derive
fluid.effect = effect
fluid.deferred = deferred
fluid.graph = graph
fluid.root = root
fluid.source = source
fluid.untrack = untrack
fluid.interval = interval
fluid.for_keys = for_keys
fluid.async = async
fluid.for_values = for_values
fluid.read = read
fluid.show = show
fluid.switch = switch
fluid.show_delay = show_delay
fluid.switch_delay = switch_delay
fluid.batch = graph.batch
fluid.context = context

-- runs pending deferred nodes now instead of waiting for the next frame
fluid.flush = function()
	graph.flush_deferred_nodes()
end

fluid.in_scope = function(): boolean
	return graph.get_scope() ~= nil
end

-- Animation
fluid.lerp = lerp.create
fluid.spring = spring.create
fluid.tween = if tween
	then tween.create
	else function()
		error("tween is unsupported")
	end :: never

-- Scheduling
fluid.provide_scheduler = function(): (delta_time: number) -> ()
	if scheduler_thread then
		task.cancel(scheduler_thread)
		scheduler_thread = nil
	end

	return step
end

fluid.__SCHEDULER_INTERFACE = scheduler

-- yield checks; defaults on in studio and off in live games. `fluid.strict = false` to turn off
fluid.strict = (nil :: any) :: boolean

setmetatable(fluid :: any, {
	__index = function(_, key: unknown): any
		if key == "strict" then
			return flags.strict
		end

		error(`{tostring(key)} is not a valid member of fluid`, 2)
	end,

	__newindex = function(_, key: unknown, value: unknown)
		if key ~= "strict" then
			error(`{tostring(key)} is not a valid member of fluid`, 2)
		end

		assert(type(value) == "boolean", "fluid.strict must be a boolean")
		flags.strict = value
	end,
})

return fluid
