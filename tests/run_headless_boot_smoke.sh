#!/usr/bin/env bash
set -euo pipefail

BIN="${HALO3_BIN:-/Users/ibm/projects/halo3/halo-3-macos/build/halo3}"
DISC="${HALO3_DISC:-/Users/ibm/projects/halo3/halo-3-macos/local/disc}"
TIMEOUT_SEC="${HALO3_BOOT_TIMEOUT:-10}"

if [[ ! -x "$BIN" ]]; then
    echo "ERROR: halo3 binary not found or not executable: $BIN" >&2
    exit 2
fi
if [[ ! -d "$DISC" ]]; then
    echo "ERROR: disc directory not found: $DISC" >&2
    exit 2
fi

WORK_ROOT="$(mktemp -d)"
trap 'rm -rf "$WORK_ROOT"' EXIT

python3 - "$BIN" "$DISC" "$TIMEOUT_SEC" "$WORK_ROOT" << 'PY'
import os
import signal
import subprocess
import sys
import time

bin_path, disc_path, timeout_s, work_root = sys.argv[1], sys.argv[2], float(sys.argv[3]), sys.argv[4]

cases = [
    (
        "a",
        "HALO3_HEADLESS=1 HALO3_DISC=" + disc_path,
        {"HALO3_HEADLESS": "1", "HALO3_DISC": disc_path},
    ),
    (
        "b",
        "HALO3_HEADLESS=1 HALO3_RENDERER=metal HALO3_DISC=" + disc_path,
        {"HALO3_HEADLESS": "1", "HALO3_RENDERER": "metal", "HALO3_DISC": disc_path},
    ),
]

def decode_bytes(data):
    if not data:
        return ""
    if isinstance(data, str):
        return data
    return data.decode("utf-8", errors="replace")

for tag, label, extra_env in cases:
    cwd = os.path.join(work_root, f"case_{tag}")
    os.makedirs(cwd, exist_ok=True)
    env = os.environ.copy()
    env.pop("HALO3_RENDERER", None)
    env.pop("HALO3_SHADER_PACK_MSL", None)
    env.update(extra_env)

    print(f"=== Case {tag}: {label} ===")
    print(f"cwd: {cwd}")
    print(f"timeout: {timeout_s:g}s")

    t0 = time.monotonic()
    proc = subprocess.Popen(
        [bin_path],
        cwd=cwd,
        env=env,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        start_new_session=True,
    )
    timed_out = False
    try:
        out_b, err_b = proc.communicate(timeout=timeout_s)
    except subprocess.TimeoutExpired:
        timed_out = True
        try:
            os.killpg(proc.pid, signal.SIGKILL)
        except ProcessLookupError:
            pass
        out_b, err_b = proc.communicate()
    elapsed = time.monotonic() - t0

    stdout_text = decode_bytes(out_b)
    stderr_text = decode_bytes(err_b)

    if timed_out:
        print(f"status: timeout=alive (killed after {elapsed:.2f}s)")
    else:
        rc = proc.returncode
        if rc < 0:
            sig_num = -rc
            try:
                sig_name = signal.Signals(sig_num).name
            except ValueError:
                sig_name = f"SIG{sig_num}"
            print(f"status: terminated by signal {sig_num} ({sig_name}) after {elapsed:.2f}s")
        else:
            print(f"status: exited with code {rc} after {elapsed:.2f}s")

    print("--- stdout ---")
    print(stdout_text, end="" if stdout_text.endswith("\n") or stdout_text == "" else "\n")
    if stdout_text == "":
        print("(empty)")

    print("--- stderr ---")
    print(stderr_text, end="" if stderr_text.endswith("\n") or stderr_text == "" else "\n")
    if stderr_text == "":
        print("(empty)")

    written = []
    for root, dirs, files in os.walk(cwd):
        dirs.sort()
        for fn in sorted(files):
            fp = os.path.join(root, fn)
            rel = os.path.relpath(fp, cwd)
            size = os.path.getsize(fp)
            written.append((rel, size, fp))

    print("--- written files ---")
    if not written:
        print("(none)")
    else:
        for rel, size, fp in written:
            print(f"  {rel} ({size} bytes)")
        for rel, size, fp in written:
            if rel.endswith((".txt", ".log", ".ini")) and size > 0 and size <= 65536:
                print(f"--- file content: {rel} ---")
                with open(fp, "r", encoding="utf-8", errors="replace") as f:
                    txt = f.read()
                print(txt, end="" if txt.endswith("\n") or txt == "" else "\n")
    print()
PY
