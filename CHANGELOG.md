# Changelog

## Version 0.11.0
Released on December 9th, 2026

## New features
- Added support for `Duration` type in SurrealQL.
- Added duration configuration for `DefineAccess` nodes.

## Version 0.10.0
Released on December 5th, 2026

### New features
- Added support for `Contains`, `ContainsAll`, and `ContainsNone` operators in SurrealQL.
- Added parsing of casting expressions (`<type>value`).
- Added parsing of `true` and `false` literals.
- Parameters can be explicitly typed with a cast (e.g. `<int>$param`), overriding the inferred type.

### Improvements
- Added type inference for `Contains`, `ContainsAll`, and `ContainsNone` operators in SurrealQL.
- Added parameter type inference for deeply nested operations
- `$param != NONE` and parameters on the left of a comparison are now inferred
- Added parameter type inference for `array::len` and `array::intersect` (arguments of `array::intersect` share the type of the other arguments).
- Added parameter type inference inside nested `SELECT` queries (`WHERE` and `LIMIT`), resolved against the nested query's own table.
- Explicit casts of parameters now work inside function calls (e.g. `string::lowercase(<string>$query)`).
- Added parameter type inference for `string::lowercase` (its argument is a string, and so is its result).
- Added parameter type inference for `geo::distance` (arguments share the geometry type of the other arguments, defaulting to a point, and the result is a float).
- Added parameter type inference when comparing against raw values (e.g. `$free_only = false`, `$name = 'post'`, `$count > 5`). Whole numbers are inferred as integers.

## Version 0.9.2
Released on November 25th 2026

### Bug fixes
- Fixed issue with `parameter` when no parameters

## Version 0.9.1
Released on November 24th 2026

### Bug fixes
- Fixed issue with generated identifier from view table (`DEFINE ... AS ...`)

## Version 0.9.0
Released on November 23rd 2026

### Dependencies
- Upgraded `suweal` to v0.8.1

### New features
- Added support for indexes and view tables in migrations

## Version 0.8.0
Released on November 21st 2026

### Dependencies
- Upgraded `suweal` to v0.8.0

### Improvements
- Added support for passing `parameters` to the migration functions

## Previous Versions
Previous versions are not documented, please refer to the version control history for details.