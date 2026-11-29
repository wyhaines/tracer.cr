# Changelog

## 1.0.0 (unreleased)

### Breaking
- Requires Crystal 1.19.0 or later.
- `Tracer::METHOD_COUNTER` is now an `Atomic(UInt64)` instead of an `Array(UInt128)`. Hooks still see `__trace_method_call_counter__` as a `UInt128`.
- Removed the unused `csuuid` dependency.

### Fixed
- The call counter no longer loses increments under parallel callers. It's generated only for wrappers that read it, so other wrappers no longer touch shared state.
- Wrappers keep the full method signature: positional and keyword splats, `forall` free variables, defaults, external names, return types and visibility.
- Blocks reach the original method, both yielding blocks (keeping `break` and `return` semantics) and captured blocks.
- Class-side targets resolve absolute (`::Foo.bar`) and enclosing receiver names, including a shadowed name.
- Detecting a manual `previous_def` no longer rewrites string literals, symbols, regexes or receiver-qualified calls, and keeps the named arguments of an explicit `previous_def(...)` call.
- The after hook runs from `ensure` when the original method raises.

### Changed
- The README documents the callback order, the injected locals, hook phases and the counter.
- CI runs specs, the format check and ameba on Crystal 1.19.0 and 1.22.3. Docs deploy only from `main`.
- Spec support files moved to `spec/support/`.
