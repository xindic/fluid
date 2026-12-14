export type Readable<T> = () -> T
export type Callable<T> = (value: T) -> ()

export type Effect<T> = (value: T) -> T

-- read with src(), set with src(value), update with src(function(current) ... end);
-- an updater returns the new value (return the same table after changing it in place)
-- variadic on purpose: an overloaded intersection is ambiguous for optional T
export type Source<T> = (...(T | (current: T) -> T)) -> T

export type UsedAs<T> = T | Readable<T>

export type Cleanup = () -> ()

return nil
