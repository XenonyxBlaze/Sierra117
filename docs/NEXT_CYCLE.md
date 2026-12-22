# Next Cycle Plan — Cycle 26 (Phase 4C: 60 FPS Minimum & Heavy-Combat Stress Optimization)

## Focus
Pause Multiplayer/Phase 5 and focus exclusively on graphical performance optimizations and rendering parity to reach a **>= 60 FPS minimum** even in heavy-combat Campaign scenes:
1. **Reproduce & root-cause the `"Phantom inbound"` FPS drop** in `010_jungle` (*Sierra 117*) after gameplay starts (check PSO compiles, sync uploads, memory allocations, `memexport` particles, dynamic lights/shadows, and CPU/GPU spikes).
2. **Create a heavy-combat stress test** (`tests/run_heavy_combat_stress_c26.sh`) that exercises dense AI + particles + shadows (`010_jungle` cliff firefight, `040_voi` Scarab/AA battle, `050_floodvoi` Flood swarm) and enforces a **60 FPS** target.
3. **Deep GPU optimization (`metal_backend.mm` + shader/ring/VRAM pipeline)** to break past the `~41 FPS` (`22 ms` GPU at `1x`) / `~20-30 FPS` (`2x`) wall on the Radeon Pro 5300M and eliminate remaining cutscene micro-stutters.
