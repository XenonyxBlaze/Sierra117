# Cycle 24 — Foliage & Decorator Alpha-Discard Fix (`feat/foliage-alpha-discard`)

## Root Cause
- On AMD Radeon Pro 5300M (Metal 3.0), `decorator_default` / `decorator_no_wind` (4393-byte fragment MSL, slot 688 in `halo3_shaders.h3msl`) received valid `[[function_constant(0)]]` (`alpha_test_enable=1`), valid `XeSystem.alpha_test` (`func=6 GREATEREQUAL`, `ref=0.501961`), and valid BC3 texture alpha (`0.0` outside leaf cutouts), yet failed to execute `discard_fragment()` due to an AMD Metal compiler bug on the deeply nested `spirv-cross` expression:
  ```cpp
  if (!(((((<A> < <R>) && ((sys.alpha_test.x & 1u) != 0u)) || ((<A> == <R>) && ((sys.alpha_test.x & 2u) != 0u))) || ((<A> > <R>) && ((sys.alpha_test.x & 4u) != 0u))) || (sys.alpha_test.x == 7u)))
  ```

## Fix
- Added `rewrite_msl_alpha_test(std::string &src)` in `port/sdk/d3d/metal_backend.mm` (invoked from `compile_msl_shader`) to rewrite that nested `spirv-cross` alpha-test condition into an equivalent flat bitmask check while preserving `alpha_test_enable`, all `D3DCMP_*` compare modes, and NaN semantics:
  ```cpp
  uint _at_cmp = (<A> < <R>) ? 1u : ((<A> == <R>) ? 2u : ((<A> > <R>) ? 4u : 0u));
  if (<SYS>.alpha_test.x != 7u && (<SYS>.alpha_test.x & _at_cmp) == 0u)
  ```

## Verification
- Rebuilt `build/halo3` (`0` MSL compilation failures).
- Verified `005_intro` `frame_0450.png` and `frame_0600.png`: all `decorator_shaded`, `decorator_default`, `decorator_no_wind`, and `foliage_templates` fern/grass/canopy cutouts render cleanly with zero opaque quad borders.
