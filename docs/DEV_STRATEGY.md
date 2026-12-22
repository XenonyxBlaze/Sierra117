# Development Strategy & Simulated Team Workflow

`halo-3-macos` uses an optimized **Tech Lead + Low-Context Feature Worker** workflow built on **git worktrees** and **granular commits**, allowing parallel execution across independent subsystems without context bloat or merge collisions.

---

## 1. Team Topology & Isolation

| Role | Branch / Worktree | Scope & Ownership |
| --- | --- | --- |
| **Tech Lead / Integrator** | `main` (`/Users/ibm/projects/halo3/halo-3-macos`) | Architecture, cross-team integration, `--no-ff` merges, cycle reports, next-cycle planning |
| **ISO & Asset Engineer** | `feat/iso-extractor` (`/Users/ibm/projects/halo3/worktrees/iso-extractor`) | Pure-Python XISO/XGD2/XGD3 extractor, retail disc verification, cleanroom asset staging |
| **Toolchain & ABI Engineer** | `feat/macho-toolchain` (`/Users/ibm/projects/halo3/worktrees/macho-toolchain`) | Darwin CMake toolchain, LLP64 MS-ABI IR → Mach-O compiler wrapper, `tu/` compile matrix |
| **Darwin Runtime Engineer** | `feat/darwin-runtime-core` (`/Users/ibm/projects/halo3/worktrees/darwin-runtime-core`) | `port/sdk/*_darwin.c` (time, fibers, config, crash, GPU host, Vulkan loader, locale) + unit tests |
| **Metal 3 Graphics Engineer** | `feat/metal-backend-scaffold` (`/Users/ibm/projects/halo3/worktrees/metal-backend-scaffold`) | `port/sdk/d3d/metal_backend.{h,mm}` over `gpu_backend.h` + Metal 3 smoke tests |

### Low-Context Worker Rules
1. **Strict Worktree Isolation:** Each worker edits **only** inside its assigned worktree (`/Users/ibm/projects/halo3/worktrees/<feature>`).
2. **Targeted Context:** Each worker receives only the exact reference file paths and interface contracts needed for its feature — never broad multi-repo dumps.
3. **Fast Worker Model:** Feature workers run on a fast, lightweight model (`flash`) while the Tech Lead / Integrator coordinates, reviews diffs, and performs `--no-ff` merges on `main`.
4. **Optional Native Commands for User:** For future multi-hour runs or manual team coordination, the user can also invoke `/teamwork` or `/goal`.

---

## 2. Granular Commit & Branch Convention

- **Conventional prefixes:** `feat(<scope>):`, `build(<scope>):`, `test(<scope>):`, `docs(<scope>):`, `fix(<scope>):`.
- **Small, verifiable commits:** Each logical sub-task (implementation → verification test → report/docs) gets its own commit after passing its local check.
- **Integration on `main`:** Feature branches merge cleanly with `git merge --no-ff feat/<name>` once all local tests pass.
- **Persistent worktrees:** Feature worktrees remain checked out under `/Users/ibm/projects/halo3/worktrees/` between cycles so subsequent cycles can fast-forward or branch smoothly.

---

## 3. Cleanroom & Read-Only Upstream Boundaries

- **Upstream repos are strictly read-only:** Never modify `/Users/ibm/projects/halo3/halo-3-recomp` or `/Users/ibm/projects/halo3/halo-3-reloaded`.
- **Retail data stays local:** Extracted disc files (`.xex`, `.map`, `.bik`, `.pack`) live exclusively under `/Users/ibm/projects/halo3/halo-3-macos/local/disc/` (git-ignored) and must never appear inside any worktree or git commit.

---

## 4. Usage-Limit & Bounded-Cycle Discipline

> **Transparency note:** There is no live billing or remaining-quota API exposed to the agent runtime.

To prevent half-finished work if a usage or rate limit approaches:
1. **Bounded Cycles:** Each development cycle targets **4 parallel feature workers** + 1 integration pass on `main`.
2. **Immediate Pause on Limit Signal:** If any worker or coordinator command encounters a quota, capacity, or rate-limit error, **stop launching new tasks immediately**, preserve and merge all already-verified commits, and pivot directly to writing `docs/CYCLE_<N>_REPORT.md` and `docs/NEXT_CYCLE.md`.
3. **Cycle Handoff Artifacts:** Every cycle ends by committing `docs/CYCLE_<N>_REPORT.md` (verified results, commit graph, test evidence) and `docs/NEXT_CYCLE.md` (exact prerequisites, next feature worktrees, and commands to resume).
