"""go2x: one-shot Go -> X project translator.

Usage:
    python go2x.py translate <src-dir> <dst-dir> [--xroot PATH] [--module PATH]
    python go2x.py ast <file.go>
"""

from __future__ import annotations

import argparse
import json
import os
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent
if str(ROOT) not in sys.path:
    sys.path.insert(0, str(ROOT))

from go2x.project import translate_project
from go2x.packages import parse_go_file


def main(argv=None):
    parser = argparse.ArgumentParser(prog="go2x")
    sub = parser.add_subparsers(dest="cmd")
    pt = sub.add_parser("translate", help="translate a Go project directory to X")
    pt.add_argument("src")
    pt.add_argument("dst")
    pt.add_argument("--xroot", default=os.environ.get("XROOT"))
    pt.add_argument("--module", default=None,
                    help="override module path used for local imports")
    pt.add_argument("-v", "--verbose", action="store_true")
    pa = sub.add_parser("ast", help="dump JSON AST for a Go file")
    pa.add_argument("file")
    args = parser.parse_args(argv)
    if args.cmd == "translate":
        stats = translate_project(args.src, args.dst, xroot=args.xroot,
                                  module_path=args.module,
                                  verbose=args.verbose)
        print(f"translated: {stats['packages']} package(s), {stats['files']} file(s), "
              f"{stats['modules']} module(s)")
        return 0
    if args.cmd == "ast":
        print(json.dumps(parse_go_file(args.file)))
        return 0
    parser.print_help()
    return 2


if __name__ == "__main__":
    raise SystemExit(main())
