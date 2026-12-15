#!/usr/bin/env python3
"""Translate every fixture project and run its X test suite.

Usage:
    python tools/verify.py [--xroot PATH] [--fixture NAME] [--keep OUTDIR]
"""

from __future__ import annotations

import argparse
import os
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
if str(ROOT) not in sys.path:
    sys.path.insert(0, str(ROOT))

from go2x.project import translate_project  # noqa: E402


def default_xroot() -> str:
    for cand in (os.environ.get("XROOT"), "C:/Users/ixion/workspace/x-lang"):
        if cand and Path(cand).exists():
            return cand
    return "/c/Users/ixion/workspace/x-lang"


def x_binary(xroot: Path) -> str:
    win = xroot / "bin" / "x.exe"
    if win.exists():
        return str(win)
    nix = xroot / "bin" / "x"
    if nix.exists():
        return str(nix)
    return "x"


def run_x(xroot: str, args: list[str], cwd: Path, timeout: int = 180) -> tuple[int, str]:
    env = dict(os.environ)
    env["XROOT"] = xroot
    env["XTOOLCHAIN"] = "local"
    env["CGO_ENABLED"] = "0"
    for k in ("GOROOT", "GOCACHE", "GOTOOLCHAIN", "GOENV"):
        env.pop(k, None)
    proc = subprocess.run(
        [x_binary(Path(xroot))] + args,
        cwd=str(cwd), env=env, capture_output=True, text=True,
        encoding="utf-8", errors="replace", timeout=timeout,
    )
    return proc.returncode, (proc.stdout or "") + (proc.stderr or "")


def main(argv=None) -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--xroot", default=None)
    ap.add_argument("--fixture", default=None)
    ap.add_argument("--keep", default=None)
    ap.add_argument("--timeout", type=int, default=180)
    args = ap.parse_args(argv)
    xroot = args.xroot or default_xroot()
    fixtures_dir = ROOT / "fixtures"
    names = sorted(
        p.name for p in fixtures_dir.iterdir()
        if p.is_dir() and (p / "go.mod").is_file()
    )
    if args.fixture:
        names = [n for n in names if n == args.fixture]
    if not names:
        print("no fixtures found")
        return 1

    tmp_ctx = None
    if args.keep:
        out_base = Path(args.keep)
        if out_base.exists():
            shutil.rmtree(out_base)
        out_base.mkdir(parents=True)
    else:
        tmp_ctx = tempfile.TemporaryDirectory(prefix="go2x_verify_")
        out_base = Path(tmp_ctx.name)

    failures = []
    try:
        for name in names:
            src = fixtures_dir / name
            dst = out_base / name
            print(f"=== {name}: translate", flush=True)
            try:
                stats = translate_project(src, dst, xroot=xroot)
            except Exception as e:
                print(f"FAIL {name}: translation error: {e}")
                failures.append(name)
                continue
            print(f"    translated {stats['packages']} package(s), {stats['files']} file(s)", flush=True)
            if name == "tree":
                rc, out = run_x(xroot, ["test", "./...", "-count=1"], dst, args.timeout)
            else:
                rc, out = run_x(xroot, ["test", ".", "-count=1"], dst, args.timeout)
            if rc != 0:
                print(f"FAIL {name}: x test exited {rc}")
                print("\n".join(out.splitlines()[-40:]))
                failures.append(name)
                continue
            if name == "tree":
                rc2, out2 = run_x(xroot, ["run", "./app"], dst, args.timeout)
                if rc2 != 0 or out2.strip() != "HI 3 9":
                    print(f"FAIL {name}: x run ./app rc={rc2} out={out2.strip()!r}")
                    failures.append(name)
                    continue
            last = out.strip().splitlines()[-1] if out.strip() else "ok"
            print(f"PASS {name}: {last}", flush=True)
    finally:
        if tmp_ctx is not None:
            tmp_ctx.cleanup()
    if failures:
        print(f"\n{len(failures)} fixture(s) failed: {', '.join(failures)}")
        return 1
    print(f"\nAll {len(names)} fixture project(s) passed.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
