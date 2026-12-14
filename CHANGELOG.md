# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## 0.7.19

### Changed

- `source` updaters always return the value to set: returning nil sets nil (no longer an error), and changing a table in place now ends with `return t` (returning the same unfrozen table notifies; the same frozen table does not)
- `Source<T>` is now `(...(T | (current: T) -> T)) -> T`, so updater return values are type-checked

## 0.7.18

### Added

- `source` updater: `src(function(current) ... end)` runs untracked and sets the returned value; returning nothing after changing a table in place notifies dependents (no clone needed). Errors when an updater returns nil for a non-table or for a frozen table; set nil with `src(nil)`

### Changed

- `Source<T>` is now `(...(T | (current: T) -> any)) -> T`. A function passed to a source is treated as an updater, so to store a function, wrap it: `src(function() return fn end)`

## 0.7.17

### Added

- `fluid.context(default?)`: values passed down through scopes, provided with `ctx(value, component)` and read with `ctx()`
- `fluid.flush()` runs pending deferred nodes immediately
- `fluid.in_scope()` reports whether a fluid scope is active
- `fluid.strict` flag (same shape as `vide.strict`): yield checks, on in Studio and off in live games by default
- InputActionLabel, Path3D and ViewportCamera instances (upstream)

### Changed

- `Source<T>` is now `(...T) -> T` (upstream), fixing false errors with optional sources
- `PropertiesFor` reactive children may return nil and arrays of Instance subtypes, so `show`/`for_values`/`for_keys` results and `() -> { Frame }` type-check without casts; non-child returns like `() -> number` are still rejected
- Reactive graph rewrite: dependency edges are reused between runs, children unlink in O(1), and child/cleanup lists are allocated lazily (2–4x faster updates and creation)
- `bind` pools its scratch buffers and caches member lookups per class (static `create` ~30% faster)
- A cleanup that errors is warned about and the remaining cleanups still run
- Teardown unwinds like a stack: children are destroyed before their owner's cleanups, and cleanups and siblings run newest-first (was owner-first, oldest-first)
- One failing deferred node no longer stops the rest of the flush
- `untrack` restores the scope even when its callback errors

### Fixed

- Effects could keep a stale value when a derive re-ran without changing, because the dependency edge was dropped
- Exceptions print their trace through `tostring`
- Cleanups run untracked, so a source read during teardown inside an effect (e.g. `show` switching branches) no longer subscribes that effect

## 0.7.0

### Changed

- Removed dev groups

## 0.6.5

### Changed

- Add PyramidHandleAdornment, StyleQuery, Path2D, UIShadow, VideoDisplay
- fluid.read now works with intersections
- Improve PropertiesFor

### Fixes

- Fix no_yield causing a C call stack overflow hopefully
- Replace `class` tag with `extern` internally for PropertiesFor

## 0.6.4

### Fixes

- Fix a memory leak with `destroy_owned`

## 0.6.3

- Fix spring pack_type

## 0.6.2

### Fixes

- Clamp colors for lerp by @ffrostfall
- Clamp colors for spring by @alicesaidhi
- Use CastIntoValue\<T\> for types by @alicesaidhi

## 0.6.1

### Fixes

- Fix switch_delay no longer working after case evaluates to nil by @alicesaidhi in #43
- Fix new child binding logic not properly deleting instances when nil is received by @Stenimated in #42
- Fix CI styling

## 0.6.0

### Added

- Add no_yield check in developer mode to `interval` and reactive scopes besides `async` by @stenimated in #29
- Internally group nodes in developer mode for better inspection by @alicesaidhi in #32
- Add `fluid.changed` for detecting changes by @alicesaidhi in #33
- Add `fluid.show_delay` and `fluid.switch_delay` by @alicesaidhi in #27.
- Add support for delaying destruction for `fluid.for_values` and `fluid.for_keys` on a per value level by @alicesaidhi in #27.
- Add delta time to `interval` callback @stenimated in #24
- Make reactive children effects recursive

### Changed

- Use oklab color blending for `lerp` by @alicesaidhi in #34
- Remove `interval` default `60` hz paramater @stenimated in #24

### Fixes

- Fix deferred nodes, now deferring using `task.defer`
- Fix spring sleeping and spring types by @stenimated in #24
- Fix `interval` cleanup by @stenimated in #25

### Removed

- Remove last remaining code handling delayed nodes

## 0.5.0

### Added

- Add number springs by @alicesaidhi in #14
- Add switch by @alicesaidhi in #17
- Add controls for spring by @alicesaidhi in #19
- Allow `cleanup` to disconnect connections, instances and objects with a destroy function by @alicesaidhi in #18
- Implement rbxm build workflow by @alicesaidhi in #21

### Changed

- Add spring sleeping by @alicesaidhi in #22

### Fixes

- Fix source type by @alicesaidhi in #15
- Fix for_values by @dipsplitter in #16
- Adjust type for show and allow static values for show by @alicesaidhi in #20

## 0.4.0

### Added

- Add `fluid.bind` by @alicesaidhi in #12
- Add `deferred` by @alicesaidhi in #13

## 0.3.2

### Changed

- Exported `GetProperties` type

## 0.3.1

### Fixes

- Exported `Action` type

## 0.3.0

### Added

- Added `fluid.show` utility

### Fixes

- Fixed resource leak where singular reactive children were not destroyed
- Exported `fluid.read`

## 0.2.0

### Added

- Added `fluid.tags` utility which applies tags based off reactive values (#7)
- Added `fluid.lerp` (#9)
- Added `fluid.spring`
- Added `fluid.for_keys` (#3)
- Added `fluid.provide_scheduler`
- Added a delayed destruction parameter to `for_keys` and `for_values`

### Changed

- Improved the type signature of `fluid.create` (#10, #4)
- `fluid.for_values` now caches values (#3)
- Improved `fluid.read` type

## 0.1.0

### Added

- Initial release

## 0.0.0-D

### Fixed

- Authenticating releases

## 0.0.0-C

### Fixed

- Authenticating Wally

## 0.0.0-B

### Fixed

- Fixed release deployments?

## 0.0.0-A

### Added

- Initial commit.
