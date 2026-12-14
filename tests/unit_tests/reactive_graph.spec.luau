local TEST, CASE, CHECK = require("@vendor/testkit").test()
local fluid = require("@src/")
local graph = require("../../src/reactive/graph")
local hooks = require("@tests/hooks")

local function tests()
	local WEAK_TABLE = { __mode = "kv" }

	local scheduler = fluid.__SCHEDULER_INTERFACE
	local step_scheduler = hooks.scheduler.step

	--[=[
	Sandboxes the reactive graph root so we don't need to worry about side effects with implicit dependencies
]=]
	local function wrap_root(fn: () -> ())
		return function()
			local destroy = fluid.root(function()
				fn()
			end)
			destroy()
		end
	end

	--[=[
	Run garbage collection. We need to do garbage collection tests with this because we're still using Luau GC
	
	Fusion does scopes to avoid using Luau GC because it's easy for memory leaks to happen.
	But that's horrific for DX
]=]
	-- local function run_garbage_collection(n: number?)
	-- for i = 1, n or 3 do
	-- (collectgarbage :: any)("collect")
	-- end
	-- end

	-- local function weak<T>(t: T & {}): T
	-- 	setmetatable(t :: {}, { __mode = "kv" })
	-- 	return t
	-- end

	TEST("root", function()
		local count = 0

		do
			CASE("cleanup functions execute on source deletion")

			fluid.root(function(destroy)
				fluid.cleanup(function()
					count += 1
				end)

				destroy()
			end)

			CHECK(count == 1)
		end
	end)

	TEST(
		"source",
		wrap_root(function()
			do
				CASE("create source")
				local src = fluid.source(1)
				CHECK(src() == 1)
			end

			do
				CASE("set and get source value")
				local src = fluid.source(1)
				src(2)
				CHECK(src() == 2)
			end

			do
				CASE("does not update if same value")
				local src = fluid.source(1)

				local count = 0
				fluid.effect(function()
					src()
					count += 1
				end)

				CHECK(count == 1)
				src(1)
				CHECK(count == 1)
				src(2)
				CHECK(count == 2)
			end

			do
				CASE("does update if same value is mutable table")
				local src = fluid.source({})

				local count = 0
				fluid.effect(function()
					src()
					count += 1
				end)

				CHECK(count == 1)
				src(src())
				CHECK(count == 2)
			end

			do
				CASE("does not update if same value is frozen table")
				local a = table.freeze({})
				local b = table.freeze({})

				local src = fluid.source(a)

				local count = 0
				fluid.effect(function()
					src()
					count += 1
				end)

				CHECK(count == 1)
				src(a)
				CHECK(count == 1)
				src(b)
				CHECK(count == 2)
				src(b)
				CHECK(count == 2)
			end

			do
				CASE("updater replaces with its return value")
				local src = fluid.source(1)

				local count = 0
				fluid.effect(function()
					src()
					count += 1
				end)

				CHECK(src(function(n: number)
					return n + 1
				end) == 2)
				CHECK(src() == 2)
				CHECK(count == 2)

				src(function(n: number)
					return n
				end)
				CHECK(count == 2)
			end

			do
				CASE("updater changing a table in place notifies")
				local t = {} :: { [string]: number }
				local src = fluid.source(t)

				local seen: number? = nil
				fluid.effect(function()
					seen = src().a
				end)

				CHECK(seen == nil)
				src(function(current)
					current.a = 1
					return current
				end)
				CHECK(src() == t)
				CHECK(seen == 1)
			end

			do
				CASE("updater runs untracked")
				local a = fluid.source(0)
				local b = fluid.source(0)

				local count = 0
				fluid.effect(function()
					count += 1
					a(function()
						return b() + 1
					end)
				end)

				CHECK(count == 1)
				b(5)
				CHECK(count == 1)
				CHECK(a() == 1)
			end

			do
				CASE("updater returning nil sets nil")
				local src = fluid.source(1 :: number?)

				local count = 0
				fluid.effect(function()
					src()
					count += 1
				end)

				src(function()
					return nil
				end)
				CHECK(src() == nil)
				CHECK(count == 2)
			end

			do
				CASE("updater returning the same frozen table does not notify")
				local t = table.freeze({})
				local src = fluid.source(t)

				local count = 0
				fluid.effect(function()
					src()
					count += 1
				end)

				src(function(current)
					return current
				end)
				CHECK(src() == t)
				CHECK(count == 1)
			end

			do
				CASE("setting nil directly still works")
				local src = fluid.source(1 :: number?)
				src(nil)
				CHECK(src() == nil)
			end
		end)
	)

	TEST(
		"derive",
		wrap_root(function()
			do
				CASE("derive new value on source change")
				local a = fluid.source(1)
				local b = fluid.source(2)

				local c = fluid.derive(function()
					return tostring(a() + b())
				end)

				CHECK(c() == "3")
				a(2)
				CHECK(c() == "4")
			end

			do
				CASE("derive wrapped source")
				local a = fluid.source(1)

				local b = function()
					return tostring(a())
				end

				local c = fluid.derive(function()
					return tonumber(b())
				end)

				CHECK(c() == 1)
				a(2)
				CHECK(c() == 2)
			end

			do
				CASE("does not update if same value")
				local num = fluid.source(0)

				local is_even = fluid.derive(function()
					return bit32.band(num(), 0b01) == 0
				end)

				local count = 0

				fluid.effect(function()
					is_even()
					count += 1
				end)

				num(1) -- odd
				CHECK(count == 2)
				num(2) -- even
				CHECK(count == 3)
				num(4) -- even
				CHECK(count == 3)
				num(5) -- odd
				CHECK(count == 4)
			end

			do
				CASE("conditional derive")
				local a = fluid.source(false)
				local b = fluid.source(false)

				local c = fluid.derive(function()
					return if a() then "a" elseif b() then "b" else "never"
				end)

				local count = 0

				fluid.effect(function()
					c()
					count += 1
				end)

				b(true)
				CHECK(c() == "b")
				CHECK(count == 2)
				a(true)
				CHECK(c() == "a")
				CHECK(count == 3)
				b(false)
				CHECK(count == 3)
				b(true)
				CHECK(count == 3)
				a(false)
				CHECK(c() == "b")
				CHECK(count == 4)
			end

			do
				CASE("owner not disconnected")
				local count = 0
				local a = fluid.source(0)
				local _b

				local destroy = fluid.root(function()
					_b = fluid.derive(function()
						fluid.cleanup(function()
							count += 1
						end)

						return a()
					end)
					_b()
				end)

				CHECK(count == 0)
				a(1) -- b clears parents (should not clear owner)
				local _ = (_b :: any)()
				CHECK(count == 1)
				destroy()
				CHECK(count == 2)
			end

			do
				CASE("behavior of effect within an effect")
				local num = fluid.source(1)

				local ran = table.create(100, 0)
				local cleaned = table.create(100, 0)

				local destroy = fluid.root(function()
					local owner = fluid.derive(function()
						local i = num()

						return fluid.untrack(function()
							return fluid.derive(function()
								ran[i] += 1

								fluid.cleanup(function()
									cleaned[i] += 1
								end)

								return i
							end)
						end)
					end)

					local child1 = owner()
					owner()()
					num(2)
					owner()()
					CHECK(cleaned[1] == 1)
					local child2 = owner()

					CHECK(child1() == 1)
					CHECK(child2() == 2)
				end)

				destroy()

				CHECK(ran[1] == 1)
				CHECK(ran[2] == 1)
				CHECK(cleaned[1] == 1)
				CHECK(cleaned[2] == 1)
			end

			-- do
			-- 	CASE("garbage collection")
			-- 	-- check that `b` does not allow gc of `a`
			-- 	local a = fluid.source(1)

			-- 	local _b = fluid.derive(function()
			-- 		return a()
			-- 	end)

			-- 	_b = nil

			-- 	local wref = setmetatable({ a }, WEAK_TABLE)

			-- 	run_garbage_collection()
			-- 	CHECK(wref[1])
			-- end
		end)
	)

	TEST(
		"effect",
		wrap_root(function()
			do
				CASE("rerun on source change")
				local a = fluid.source(1)
				local b = fluid.source(1)

				local count = 0
				fluid.effect(function()
					a()
					b()
					count += 1
				end)

				CHECK(count == 1)
				a(2)
				CHECK(count == 2)
				b(2)
				CHECK(count == 3)
			end

			do
				CASE("rerun on derived source change")
				local num = fluid.source(0)

				local text = fluid.derive(function()
					return tostring(num())
				end)

				local count = 0
				fluid.effect(function()
					text()
					count += 1
				end)

				num(1)

				CHECK(count == 2)
			end

			do
				CASE("cache")
				local num = fluid.source(0)

				local count: number

				fluid.effect(function(x: number)
					num()
					count = x + 1
					return x + 1
				end, 0)

				num(1)

				CHECK(count == 2)
			end
		end)
	)

	TEST(
		"batch",
		wrap_root(function()
			do
				CASE("eager updates remain immediate outside a batch")
				local value = fluid.source(0)
				local runs = 0

				fluid.effect(function()
					value()
					runs += 1
				end)

				CHECK(runs == 1)

				value(1)

				CHECK(runs == 2)
			end

			do
				CASE("coalesces repeated writes and exposes final values")
				local first = fluid.source(0)
				local second = fluid.source(0)

				local runs = 0
				local observed_first = 0
				local observed_second = 0

				fluid.effect(function()
					observed_first = first()
					observed_second = second()
					runs += 1
				end)

				CHECK(runs == 1)

				graph.batch(function()
					first(1)
					second(2)
					first(3)

					CHECK(runs == 1)
				end)

				CHECK(runs == 2)
				CHECK(observed_first == 3)
				CHECK(observed_second == 2)
			end

			do
				CASE("deduplicates an effect reached through multiple dependencies")
				local first = fluid.source(0)
				local second = fluid.source(0)
				local sum = fluid.derive(function()
					return first() + second()
				end)

				local runs = 0
				local observed = 0

				fluid.effect(function()
					observed = sum()
					runs += 1
				end)

				graph.batch(function()
					first(4)
					second(6)
				end)

				CHECK(runs == 2)
				CHECK(observed == 10)
			end

			do
				CASE("supports nested batches without flushing early")
				local first = fluid.source(0)
				local second = fluid.source(0)
				local runs = 0

				fluid.effect(function()
					first()
					second()
					runs += 1
				end)

				graph.batch(function()
					first(1)

					graph.batch(function()
						second(2)
					end)

					CHECK(runs == 1)

					first(3)
				end)

				CHECK(runs == 2)
				CHECK(first() == 3)
				CHECK(second() == 2)
			end

			do
				CASE("returns all callback values")
				local first, second, third = graph.batch(function()
					return 1, nil, "three"
				end)

				CHECK(first == 1)
				CHECK(second == nil)
				CHECK(third == "three")
			end

			do
				CASE("flushes queued updates and restores batching after callback errors")
				local value = fluid.source(0)
				local runs = 0

				fluid.effect(function()
					value()
					runs += 1
				end)

				local success, err = pcall(function()
					graph.batch(function()
						value(1)
						error("batch callback failure")
					end)
				end)

				CHECK(success == false)
				CHECK(string.find(tostring(err), "batch callback failure", 1, true) ~= nil)
				CHECK(runs == 2)
				CHECK(value() == 1)

				value(2)

				CHECK(runs == 3)
				CHECK(value() == 2)
			end

			do
				CASE("processes eager updates queued while flushing")
				local trigger = fluid.source(0)
				local result = fluid.source(0)

				local trigger_runs = 0
				local result_runs = 0

				fluid.effect(function()
					local value = trigger()
					trigger_runs += 1

					if value > 0 then
						result(value * 2)
					end
				end)

				fluid.effect(function()
					result()
					result_runs += 1
				end)

				graph.batch(function()
					trigger(5)
				end)

				CHECK(trigger_runs == 2)
				CHECK(result_runs == 2)
				CHECK(result() == 10)
			end
		end)
	)

	TEST(
		"async",
		wrap_root(function()
			do
				CASE("rerun on source change")
				local a = fluid.source(1)
				local b = fluid.source(1)

				local count = 0
				local value = fluid.async(function()
					a()
					b()
					count += 1
					return count
				end)

				value()
				CHECK(count == 1)
				a(2)
				value()
				CHECK(count == 2)
				b(2)
				value()
				CHECK(count == 3)
			end

			do
				CASE("rerun on derived source change")
				local num = fluid.source(0)

				local text = fluid.derive(function()
					return tostring(num())
				end)

				local count = 0
				local value = fluid.async(function()
					text()
					count += 1
					return count
				end)

				num(1)
				value()
				num(2)
				value()
				CHECK(count == 3)
			end

			do
				CASE("state should show actual state")

				local thread
				local _, state = fluid.async(function()
					thread = coroutine.running()
					coroutine.yield()
					return 0
				end)

				CHECK(state() == "busy")
				coroutine.resume(thread :: any)
				CHECK(state() == "ok")
			end

			do
				CASE("run cleanups if thread is invalidated while yielding")
				local num = fluid.source(0)

				local did_run = false

				local value = fluid.async(function()
					num()

					fluid.cleanup(function()
						did_run = true
					end)

					coroutine.yield()
					return 0
				end)

				value()
				CHECK(did_run == false)
				num(1)
				CHECK(did_run == true)
			end

			do
				CASE("dependencies only update if value is updated")
				local count = 0
				local thread = coroutine.running()

				local value = fluid.async(function(set)
					thread = coroutine.running()
					set(0)

					coroutine.yield()

					set(1)
					set(2)
					return 3
				end)

				fluid.effect(function()
					value()
					count += 1
				end)

				coroutine.resume(thread)

				CHECK(count == 4)
			end

			do
				CASE("yield bug #1")
				local text = fluid.source("h")

				local value = fluid.async(function(set)
					scheduler.wait(1)

					return #text()
				end)

				local size_value: number? = 0
				fluid.effect(function()
					size_value = value()
				end)

				text("hi")
				step_scheduler(0.5)
				CHECK(size_value == nil)
				step_scheduler(0.5)
				CHECK(size_value == 2)
				text("what")

				step_scheduler(0.5)
				CHECK(size_value == 2)
				step_scheduler(0.5)
				CHECK(size_value == 4)
			end
		end)
	)

	TEST(
		"for_keys()",
		wrap_root(function()
			local create = fluid.create
			local source = fluid.source
			local effect = fluid.effect
			local for_keys = fluid.for_keys
			local cleanup = fluid.cleanup
			local root = fluid.root

			do
				CASE("use source")
				local input = source({ 1, 2, 3 })

				local output = for_keys(input, function(v, k)
					return tostring(v())
				end)

				CHECK("" .. input()[1] == output()[1])
				CHECK("" .. input()[2] == output()[2])
				CHECK("" .. input()[3] == output()[3])
			end

			do
				CASE("cache result")
				local input = source({ 1, 2, 3 })

				local count = table.create(3, 0)
				local output
				local _ = fluid.root(function()
					output = for_keys(input, function(v, i)
						count[i] += 1
						return v
					end)
				end)

				input({ 1, 2, 4 })

				CHECK(output()[1]() == 1)
				CHECK(output()[2]() == 2)
				CHECK(output()[3]() == 4)

				CHECK(count[1] == 1)
				CHECK(count[2] == 1)
				CHECK(count[3] == 1)
			end

			do
				CASE("removal reflected")
				local input = source({ 1, 2, 3 })

				local destroyed = false

				local output = for_keys(input, function(v, i)
					local s = source()

					effect(function()
						s(tostring(v()))
					end)

					cleanup(function()
						destroyed = true
					end)

					return s
				end)

				output()

				input({ 1, 2 })

				local t = output()

				CHECK(t[1]() == "1")
				CHECK(t[2]() == "2")
				CHECK(t[3] == nil)
				CHECK(destroyed == true)
			end

			-- do
			-- 	CASE("garbage collection")
			-- 	do -- check that `output` does not allow gc of `input`
			-- 		local input = source({})

			-- 		local _derived = for_keys(input, function(v, i)
			-- 			return v
			-- 		end)

			-- 		local wref = weak({ input })

			-- 		input = NIL

			-- 		run_garbage_collection()
			-- 		CHECK(wref[1])
			-- 	end

			-- 	do -- check that `input` allows gc of `output`
			-- 		local input = source({})

			-- 		local output = for_keys(input, function(v, i)
			-- 			return v, i
			-- 		end)

			-- 		local wref = weak({ output })

			-- 		output = NIL

			-- 		run_garbage_collection()
			-- 		CHECK(not wref[1])
			-- 	end
			-- end

			do
				CASE("cleanup")
				local input = source({ 1, 2, 3 })

				local count = table.create(3, 0)

				local output = for_keys(input, function(v, i)
					cleanup(function()
						count[i] += 1
					end)

					return {}
				end)

				output()

				CHECK(count[1] == 0)
				CHECK(count[2] == 0)
				CHECK(count[3] == 0)
			end

			do
				CASE("reactive stack resets after error")
				local scope = graph.get_scope()

				local input = source({ 1 })
				-- local did_output_catch_me = false

				-- hooks.logging.on_warn(function(err)
				-- 	if string.find(err, "catch me") then
				-- 		did_output_catch_me = true
				-- 	end
				-- end)

				local ok = pcall(function()
					return for_keys(input, function()
						error("catch me")
						return nil
					end)()
				end)

				hooks.logging.on_warn(nil)

				-- CHECK(did_output_catch_me)
				CHECK(not ok)
				CHECK(scope == graph.get_scope())
			end

			-- practical example based on the graph - recursive update test
			do
				CASE("recursive update")
				local items = source({ 1 })

				local updated = table.create(100, 0)

				effect(for_keys(items, function(item)
					effect(function()
						item()
						updated[1] += 1
					end)

					effect(function()
						item()
						updated[2] += 1
					end)

					return {}
				end))

				effect(function()
					items()
					updated[3] += 1
				end)

				effect(function()
					items()
					updated[4] += 1
				end)

				items({ 2 })

				CHECK(updated[1] == 2)
				CHECK(updated[2] == 2)
				CHECK(updated[3] == 2)
				CHECK(updated[4] == 2)
			end

			do
				CASE("remove after delay")
				local items = source({ 1 })

				local data = for_keys(items, function(value)
					return value, 0
				end)

				CHECK(#data() == 1)
				items({})
				CHECK(#data() == 1)
				step_scheduler()
				CHECK(#data() == 0)
			end

			do
				CASE("re-activate inactive node")
				local items = source({ 1 })
				local updates = 0

				local data = for_keys(items, function(value)
					updates += 1
					return value, 0
				end)

				CHECK(#data() == 1)
				items({})
				CHECK(#data() == 1)
				CHECK(updates == 1)

				step_scheduler()
				items({ 1 }) -- should cancel thread
				-- we need to evaluate for_keys again so it can cancel the thread.
				-- otherwise it'll get rid of the node anyways. this shouldn't be too problematic though.

				CHECK(updates == 1)
				CHECK(#data() == 1)
				step_scheduler()
				CHECK(#data() == 1)
				CHECK(updates == 2)
			end
		end)
	)

	TEST(
		"for_values()",
		wrap_root(function()
			local create = fluid.create
			local source = fluid.source
			local for_values = fluid.for_values
			local cleanup = fluid.cleanup
			local effect = fluid.effect

			do
				CASE("use source")
				local input = source({ 1, 2, 3 })

				local output = for_values(input, function(v, k)
					CHECK(typeof(v) == "number")
					CHECK(typeof(k()) == "number")

					return tostring(v)
				end)

				CHECK("" .. input()[1] == output()[1])
				CHECK("" .. input()[2] == output()[2])
				CHECK("" .. input()[3] == output()[3])
			end

			do
				CASE("cache result")
				local input = source({ 1, 2, 3 })

				local count = table.create(3, 0)

				local output = for_values(input, function(v, i)
					CHECK(typeof(v) == "number")
					CHECK(typeof(i()) == "number")
					count[v] += 1
					return i
				end)

				input({ 1, 3, 2 })

				CHECK(output()[1]() == 1)
				CHECK(output()[2]() == 3)
				CHECK(output()[3]() == 2)

				CHECK(count[1] == 1)
				CHECK(count[2] == 1)
				CHECK(count[3] == 1)
			end

			do
				CASE("removal reflected")
				local input = source({ 1, 2, 3 })

				local destroyed = false

				local output = for_values(input, function(v, i)
					CHECK(typeof(v) == "number")
					CHECK(typeof(i()) == "number")
					local s = source(tostring(i()))
					effect(function()
						s(tostring(i()))
					end)

					cleanup(function()
						destroyed = true
					end)

					return s
				end)

				output()
				input({ 1, 2 })

				local t = output()

				CHECK(t[1]() == "1")
				CHECK(t[2]() == "2")
				CHECK(t[3] == nil)
				CHECK(destroyed == true)
			end

			do
				CASE("removal reflected 2")
				local input = source({ 1 })

				local output = for_values(input, function(v, i)
					return { v = v, i = i }
				end)

				input({ 2, 1 })
				input({ 1 })

				local t = output()

				CHECK(t[1].v == 1)
				CHECK(t[1].i() == 1)
				CHECK(t[2] == nil)
				CHECK(t[3] == nil)
			end

			do
				CASE("no unnecessary reavals")
				local input = source({ 1 })
				local evaluated = {}

				local output = for_values(input, function(v, i)
					CHECK(evaluated[v] == nil)
					evaluated[v] = true
					return true
				end)

				input({ 2, 1 })
				input({ 1 })

				local t = output()

				CHECK(t[2] == nil)
				CHECK(t[3] == nil)
			end

			do
				CASE("cleanup")
				local input = source({ 1, 2, 3 })

				local count = table.create(3, 0)

				local output = for_values(input, function(v, i)
					cleanup(function()
						count[i()] += 1
					end)

					return {}
				end)

				output()

				CHECK(count[1] == 0)
				CHECK(count[2] == 0)
				CHECK(count[3] == 0)
			end

			do
				CASE("reactive stack resets after error")
				local n0 = graph.get_scope()
				local input = source({ 1 })

				-- local did_output_catch_me = false

				-- hooks.logging.on_warn(function(err)
				-- 	if string.find(err, "catch me") then
				-- 		did_output_catch_me = true
				-- 	end
				-- end)

				local ok = pcall(function()
					for_values(input, function()
						error("catch me")
						return nil
					end)()
				end)

				CHECK(not ok)
				-- CHECK(did_output_catch_me == true)

				local n1 = graph.get_scope()

				CHECK(n0 == n1)
				hooks.logging.on_warn(nil)
			end

			do
				CASE("remove after delay")
				local items = source({ 1 })

				local data = for_values(items, function(value)
					return value, 0
				end)

				CHECK(#data() == 1)
				items({})
				CHECK(#data() == 1)
				step_scheduler()
				CHECK(#data() == 0)
			end

			do
				CASE("re-activate inactive node")
				local items = source({ 1 })
				local updates = 0

				local data = for_values(items, function(value)
					updates += 1
					return value, 0
				end)

				CHECK(#data() == 1)
				items({})
				CHECK(#data() == 1)
				CHECK(updates == 1)
				step_scheduler()
				items({ 1 }) -- should cancel thread
				-- we need to evaluate for_keys again so it can cancel the thread.
				-- otherwise it'll get rid of the node anyways. this shouldn't be too problematic though.
				CHECK(updates == 1)
				CHECK(#data() == 1)
				step_scheduler()
				CHECK(#data() == 1)
				CHECK(updates == 2)
			end
		end)
	)

	TEST(
		"show",
		wrap_root(function()
			CASE("works")
			do
				local condition_source = fluid.source(true)

				local node = fluid.show(function()
					return not condition_source()
				end, function()
					return "truthy condition"
				end, function()
					return "falsy condition"
				end)

				CHECK(node() == "falsy condition")

				condition_source(false)

				CHECK(node() == "truthy condition")
			end
		end)
	)

	TEST(
		"show delay",
		wrap_root(function()
			do
				CASE("works")
				local condition_source = fluid.source(true)

				local node = fluid.show_delay(function()
					return not condition_source()
				end, function()
					return "truthy condition"
				end, function()
					return "falsy condition"
				end)

				CHECK(node()[1] == "falsy condition")

				condition_source(false)

				CHECK(node()[1] == "truthy condition")
			end
			do
				CASE("delay")
				local condition_source = fluid.source(true)

				local node = fluid.show_delay(function()
					return not condition_source()
				end, function()
					return "truthy condition", 0
				end, function()
					return "falsy condition", 0
				end)

				CHECK(#node() == 1)
				condition_source(false)
				CHECK(#node() == 2)
				step_scheduler()
				CHECK(#node() == 1)
			end
			do
				CASE("re-activate destroyed nodes")
				local condition_source = fluid.source(true)
				local updates = 0

				local node = fluid.show_delay(function()
					return not condition_source()
				end, function()
					updates += 1
					return "truthy condition", 0
				end, function()
					return "falsy condition", 0
				end)

				CHECK(#node() == 1)
				condition_source(false)
				CHECK(#node() == 2)
				step_scheduler()
				condition_source(true)
				step_scheduler()
				CHECK(#node() == 2)
				CHECK(updates == 1)
			end
		end)
	)

	TEST(
		"switch",
		wrap_root(function()
			CASE("works")
			do
				local condition_source = fluid.source(1)

				local node = fluid.switch(condition_source)({
					[1] = function()
						return 1
					end,
					[2] = function()
						return 2
					end,
					[3] = function()
						return 3
					end,
				})

				CHECK(node() == 1)
				condition_source(2)
				CHECK(node() == 2)
				condition_source(3)
				CHECK(node() == 3)
				condition_source(4)
				CHECK(node() == nil)
				condition_source(1)
				CHECK(node() == 1)
			end
		end)
	)

	TEST(
		"switch delay",
		wrap_root(function()
			CASE("works")
			do
				local condition_source = fluid.source(1)

				local node = fluid.switch_delay(condition_source)({
					[1] = function()
						return 1, nil
					end,
					[2] = function()
						return 2, nil
					end,
					[3] = function()
						return 3, nil
					end,
				})

				CHECK(node()[1] == 1)
				condition_source(2)
				CHECK(node()[1] == 2)
				condition_source(3)
				CHECK(node()[1] == 3)
				condition_source(4)
				CHECK(node()[1] == nil)
				condition_source(1)
				CHECK(node()[1] == 1)
			end

			CASE("delay should destroy")
			do
				local condition_source = fluid.source(1)

				local node = fluid.switch_delay(condition_source)({
					[1] = function()
						return 1, 0
					end,
					[2] = function()
						return 2, 0
					end,
					[3] = function()
						return 3, 0
					end,
				})

				CHECK(node()[1] == 1)
				condition_source(2)
				CHECK(#node() == 2)
				condition_source(3)
				CHECK(#node() == 3)
				condition_source(4)
				CHECK(#node() == 3)
				step_scheduler()
				step_scheduler()
				CHECK(#node() == 0)
			end

			CASE("reactivate nodes")
			do
				local condition_source = fluid.source(1)
				local instantiations = 0

				local node = fluid.switch_delay(condition_source)({
					[1] = function()
						return 1, 0
					end,
					[2] = function()
						instantiations += 1
						return 2, 0
					end,
					[3] = function()
						return 3, 0
					end,
				})

				CHECK(node()[1] == 1)
				condition_source(2)
				CHECK(#node() == 2)
				CHECK(instantiations == 1)
				condition_source(3)
				CHECK(#node() == 3)
				condition_source(4)
				CHECK(#node() == 3)
				step_scheduler()
				condition_source(2)
				step_scheduler()
				CHECK(instantiations == 1)
				CHECK(#node() == 1)
			end
		end)
	)

	TEST(
		"no yield in reactive scopes",
		wrap_root(function()
			do
				CASE("works")

				local success, err: any = pcall(fluid.effect, function()
					coroutine.yield()
				end)

				CHECK(not success)
				CHECK(string.find(err, "yield") ~= nil)
			end

			do
				CASE("non-destructive erroring on yield")

				local src = fluid.source(1)
				local run_count = 0

				pcall(function()
					fluid.effect(function()
						run_count += 1
						if src() == 2 then
							coroutine.yield()
						end
					end)
				end)

				CHECK(src() == 1)

				pcall(function()
					src(2)
				end)

				CHECK(src() == 2)
				CHECK(run_count == 2)
			end
		end)
	)

	TEST(
		"dependency tracking",
		wrap_root(function()
			do
				CASE("clean derive keeps its dependents after a no-op rerun")

				local a = fluid.source(1)
				local b = fluid.source(0)
				local c = fluid.source(0)
				local abs = fluid.derive(function()
					return math.abs(a())
				end)
				local total = fluid.derive(function()
					return abs() * 10 + c()
				end)
				local seen = 0

				fluid.effect(function()
					b()
					seen = total()
				end)

				fluid.batch(function()
					a(-1)
					b(1)
				end)
				c(7)

				CHECK(seen == 17)
			end

			do
				CASE("dependencies follow the latest read order")

				local flag = fluid.source(true)
				local x = fluid.source(1)
				local y = fluid.source(2)
				local runs = 0

				fluid.effect(function()
					runs += 1
					if flag() then
						x()
					else
						y()
					end
				end)

				flag(false)
				local after_switch = runs

				x(10)
				CHECK(runs == after_switch)

				y(20)
				CHECK(runs == after_switch + 1)

				flag(true)
				y(30)
				CHECK(runs == after_switch + 2)

				x(11)
				CHECK(runs == after_switch + 3)
			end

			do
				CASE("a failing cleanup does not stop the others")

				local ran = 0
				local warnings = 0
				local logging = require("../../src/logging")
				local previous = logging.__warn_facade
				logging.__warn_facade = function()
					warnings += 1
				end

				local destroy = fluid.root(function()
					fluid.cleanup(function()
						ran += 1
					end)
					fluid.cleanup(function()
						error("boom")
					end)
					fluid.cleanup(function()
						ran += 1
					end)
				end)
				destroy()

				logging.__warn_facade = previous

				CHECK(ran == 2)
				CHECK(warnings == 1)
			end
		end)
	)

	TEST("cleanup order", function()
		do
			CASE("children unwind before their owner, newest first")

			local order = {}
			local function log(name: string)
				return function()
					table.insert(order, name)
				end
			end

			local destroy = fluid.root(function()
				fluid.cleanup(log("root first"))

				fluid.root(function()
					fluid.cleanup(log("child a"))
				end)

				fluid.root(function()
					fluid.cleanup(log("child b"))
				end)

				fluid.cleanup(log("root second"))
			end)
			destroy()

			CHECK(table.concat(order, ",") == "child b,child a,root second,root first")
		end

		do
			CASE("an effect rerun tears down its children before its own cleanups")

			local order = {}
			local src = fluid.source(0)

			local destroy = fluid.root(function()
				fluid.effect(function()
					src()
					fluid.cleanup(function()
						table.insert(order, "effect")
					end)

					fluid.root(function()
						fluid.cleanup(function()
							table.insert(order, "child")
						end)
					end)
				end)
			end)

			src(1)
			CHECK(table.concat(order, ",") == "child,effect")

			destroy()
		end

		do
			CASE("reads inside a cleanup don't subscribe the scope tearing down")

			local trigger = fluid.source(0)
			local unrelated = fluid.source(0)
			local runs = 0
			local destroy_branch: (() -> ())? = nil

			-- like show/switch: the effect destroys the previous branch while it runs
			local branch_root = fluid.root(function()
				destroy_branch = fluid.root(function()
					fluid.cleanup(function()
						unrelated()
					end)
				end)
			end)

			local destroy = fluid.root(function()
				fluid.effect(function()
					runs += 1
					if trigger() == 1 and destroy_branch then
						destroy_branch()
						destroy_branch = nil
					end
				end)
			end)

			trigger(1)
			local after_teardown = runs

			unrelated(1)
			CHECK(runs == after_teardown)

			destroy()
			branch_root()
		end
	end)

	TEST(
		"context",
		wrap_root(function()
			do
				CASE("falls back to the default outside a provider")

				local theme = fluid.context("light")
				CHECK(theme() == "light")
			end

			do
				CASE("nested providers shadow outer ones, including inside effects")

				local theme = fluid.context("light")
				local inner_seen, effect_seen, outer_seen

				theme("dark", function()
					theme("neon", function()
						inner_seen = theme()
					end)

					fluid.effect(function()
						effect_seen = theme()
					end)

					outer_seen = theme()
				end)

				CHECK(inner_seen == "neon")
				CHECK(effect_seen == "dark")
				CHECK(outer_seen == "dark")
			end

			do
				CASE("nil can be provided and errors without a default")

				local user = fluid.context()
				local seen = true :: unknown

				user(nil, function()
					seen = user()
				end)

				CHECK(seen == nil)
				CHECK(pcall(user) == false)
			end

			do
				CASE("returns the component's result")

				local size = fluid.context(1)
				CHECK(size(4, function()
					return size() * 2
				end) == 8)
			end
		end)
	)

	TEST("scope helpers", function()
		do
			CASE("in_scope reports whether a scope is active")

			CHECK(fluid.in_scope() == false)

			local inside = false
			local destroy = fluid.root(function()
				inside = fluid.in_scope()
			end)
			destroy()

			CHECK(inside)
		end

		do
			CASE("flush runs deferred nodes now")

			local src = fluid.source(1)
			local seen = 0

			local destroy = fluid.root(function()
				fluid.deferred(function()
					seen = src()
				end)
			end)

			fluid.flush()
			CHECK(seen == 1)

			src(5)
			fluid.flush()
			CHECK(seen == 5)

			destroy()
		end
	end)
end

return tests
