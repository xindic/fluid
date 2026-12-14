export type Readable<T> = () -> T
export type Callable<T> = (value: T) -> ()

export type Effect<T> = (value: T) -> T

-- read with src(), set with src(value), update with src(function(current) ... end);
-- an updater returns the new value, or nothing after changing a table in place
-- variadic on purpose: an overloaded intersection is ambiguous for optional T;
-- the updater returns any because T? there breaks literal widening (source(false))
export type Source<T> = (...(T | (current: T) -> any)) -> T

export type UsedAs<T> = T | Readable<T>

export type Cleanup = () -> ()

return nil
