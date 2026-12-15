"""Project-level translation: tree copy, path renaming, module conversion."""

from __future__ import annotations

import os
import re
import shutil
import time
from pathlib import Path

from . import naming
from .emitter import Emitter
from .packages import (
    Environment, collect_package_models, rename_rel_path, rename_path_segment,
)


def sanitize_module_name(name: str) -> str:
    n = re.sub(r"[^0-9A-Za-z_]", "_", name)
    if not n or n[0].isdigit():
        n = "_" + n
    return n


def translate_go_mod(src: str, module_path: str | None) -> str:
    out_lines = []
    saw_module = False
    for line in src.splitlines():
        m = re.match(r"^\s*module\s+(\S+)\s*$", line)
        if m:
            saw_module = True
            out_lines.append("module " + m.group(1))
            continue
        m = re.match(r"^\s*go\s+([0-9][^\s]*)\s*$", line)
        if m:
            out_lines.append("")
            out_lines.append("x 0.0.2")
            continue
        m = re.match(r"^\s*toolchain\s+", line)
        if m:
            continue
        if re.match(r"^\s*go\s+", line):
            # e.g. go directive with toolchain suffix
            out_lines.append("x 0.0.2")
            continue
        out_lines.append(line.replace("go ", "x ") if False else line)
    while out_lines and out_lines[-1].strip() == "":
        out_lines.pop()
    if not saw_module:
        if out_lines:
            out_lines.insert(0, "")
        out_lines.insert(0, f"module {sanitize_module_name(module_path or 'main')}")
    # collapse repeated blank lines
    compact = []
    for ln in out_lines:
        if ln.strip() == "" and compact and compact[-1].strip() == "":
            continue
        compact.append(ln)
    text = "\n".join(compact)
    if not re.search(r"^\s*x\s+", text, re.M):
        text += "\n\nx 0.0.2"
    return text + "\n"


def translate_project(src_root: str | Path, dst_root: str | Path,
                      xroot: str | None = None,
                      module_path: str | None = None,
                      verbose: bool = False) -> dict:
    src_root = Path(src_root)
    dst_root = Path(dst_root)
    if not src_root.is_dir():
        raise SystemExit(f"source is not a directory: {src_root}")

    # Determine module path from go.mod at source root
    mod_go = src_root / "go.mod"
    detected_module = module_path
    if detected_module is None and mod_go.is_file():
        for line in mod_go.read_text(encoding="utf-8", errors="replace").splitlines():
            m = re.match(r"\s*module\s+(\S+)", line)
            if m:
                detected_module = m.group(1)
                break
    if detected_module is None:
        detected_module = sanitize_module_name(src_root.name)

    env = Environment(xroot=xroot, module_path=detected_module)
    models = collect_package_models(src_root, env)

    dst_root.mkdir(parents=True, exist_ok=True)
    stats = {"files": 0, "packages": 0, "modules": 0, "skipped": 0}

    # Emit x.mod from go.mod (or synthesize one)
    if mod_go.is_file():
        xmod_text = translate_go_mod(mod_go.read_text(encoding="utf-8", errors="replace"),
                                     detected_module)
        (dst_root / "x.mod").write_text(xmod_text, encoding="utf-8")
    else:
        (dst_root / "x.mod").write_text(
            f"module {sanitize_module_name(detected_module)}\n\nx 0.0.2\n",
            encoding="utf-8")
    stats["modules"] += 1

    # Translate all Go files belonging to parsed package models
    emitted_paths: set[str] = set()
    for pm in models.values():
        stats["packages"] += 1
        for fm in pm.files:
            new_rel = rename_rel_path(fm.rel_path)
            if new_rel in emitted_paths:
                # External test package in same dir with different package name
                # maps to same filename; append suffix to avoid overwrite.
                base, ext = os.path.splitext(new_rel)
                alt = base + "_" + pm.xname + ext
                new_rel = alt
            emitted_paths.add(new_rel)
            em = Emitter(env, pm, fm)
            text = em.emit_file()
            # Preserve relative directory rename from the original tree path;
            # fm.src_path may be absolute; compute relative to src_root.
            try:
                orig_rel = os.path.relpath(fm.src_path, src_root).replace("\\", "/")
            except ValueError:
                orig_rel = fm.rel_path
            new_rel = rename_rel_path(orig_rel)
            if new_rel in emitted_paths and new_rel != rename_rel_path(fm.rel_path):
                base, ext = os.path.splitext(new_rel)
                new_rel = base + "_" + pm.xname + ext
            emitted_paths.add(new_rel)
            out_path = dst_root / new_rel
            out_path.parent.mkdir(parents=True, exist_ok=True)
            out_path.write_text(text, encoding="utf-8")
            stats["files"] += 1
            if verbose:
                print(f"translated {orig_rel} -> {new_rel}")

    # Copy remaining non-Go files with path renaming
    for dirpath, dirnames, filenames in os.walk(src_root):
        rel_dir = os.path.relpath(dirpath, src_root).replace("\\", "/")
        parts = [] if rel_dir == "." else rel_dir.split("/")
        dirnames[:] = sorted(
            d for d in dirnames
            if d not in (".git", "node_modules", ".hg", ".svn")
            and not d.startswith(".")
        )
        for fn in sorted(filenames):
            rel = fn if not parts else "/".join(parts + [fn])
            if rel == "go.mod":
                continue
            if rel.startswith(".") or rel.endswith(".go"):
                continue
            if fn.startswith("."):
                continue
            if rel in ("go.sum",):
                new_rel = os.path.join(parts[0] if parts else "", "x.sum") if parts else "x.sum"
                new_rel = new_rel.replace("\\", "/")
                target = dst_root / new_rel
                target.parent.mkdir(parents=True, exist_ok=True)
                shutil.copy2(Path(dirpath) / fn, target)
                stats["files"] += 1
                continue
            new_rel = rename_rel_path(rel)
            target = dst_root / new_rel
            target.parent.mkdir(parents=True, exist_ok=True)
            try:
                shutil.copy2(Path(dirpath) / fn, target)
                stats["files"] += 1
            except OSError as e:
                print(f"warning: copy {rel}: {e}")
                stats["skipped"] += 1

    # The X tool's module index refuses to index directories whose source
    # files were modified within the last ~2 seconds (MOD_TIME_CUTOFF) and
    # its prebuilt toolchain has a fallback bug for freshly written .x files.
    # Backdate generated files slightly so an immediate `x test` / `x run`
    # sees the translated tree as stable.
    stamp = time.time() - 5.0
    for dirpath, _, filenames in os.walk(dst_root):
        for fn in filenames:
            try:
                os.utime(os.path.join(dirpath, fn), (stamp, stamp))
            except OSError:
                pass
    return stats
