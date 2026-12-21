# R4 Async Upload & Zero-Sync-Stall Verification — Cycle 23

**Branch:** `feat/elim-sync-uploads-005`  
**Modified:** `port/sdk/d3d/metal_backend.mm`

## Fixes
1. **`op_buffer_upload`:** Allowed `first_upload || pending` uploads inside active render passes (`m->rendering != 0u`) to use `f.upload_cb` (`ensure_upload_blit`), and routed mid-frame updates between render passes (`m->recording != 0u && m->rendering == 0u`) through `ensure_blit_encoder` + the 16 MiB `staging_ring`.
2. **`op_image_upload`:** Routed mid-frame texture updates between render passes (`m->recording != 0u && m->rendering == 0u`) through `ensure_blit_encoder` + `staging_ring_alloc`.
3. **Pre-frame (`m->recording == 0u`) async commit:** Removed `[cb waitUntilCompleted]` when `m->recording == 0u` by retaining the staging buffer via `[cb addCompletedHandler:]` on Metal's FIFO `MTLCommandQueue`.

## Verified Result (`005_intro`, `HALO3_HEADLESS=0`, `HALO3_WINDOW=1`, `2304x1280`)
- `frames 361..540`: **`0` sync uploads (`0.0/frame`)**, **`25.4–26.3 FPS`** (`38.05–39.37 ms/frame`, `GPU 37.94–38.66 ms/frame`), `submit+GPU wait+present 0.03 ms/frame`.
- `tests/run_metal_backend_test.sh`: **PASS**.
