#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""Content-addressed Podman image build helper and CI cache-key generator.

Parses Containerfile FROM and COPY/ADD instructions (including multi-stage
references, line continuations, globs, and .containerignore exclusions) to
compute a deterministic input SHA-256 stored in the image's `lumen.hash` label.
When all inputs and referenced parent image IDs match, `ensure` skips invoking
`podman build` completely — preserving cache hits both locally and after
`podman load` in GitHub Actions.
"""

from __future__ import annotations

import argparse
import fnmatch
import glob
import hashlib
import os
from pathlib import Path
import shlex
import stat
import subprocess
import sys


CI_RECIPES: tuple[tuple[str, str, str, str | None], ...] = (
    ("localhost/lumen-dev", "Containerfile", ".", None),
    ("localhost/lumen-wayland", "wayland/Containerfile", ".", None),
    ("localhost/lumen-gorm-build", "gorm/Containerfile", "gorm", None),
    ("localhost/lumen-gorm-stage", "gorm/Containerfile.desktop", ".", None),
    ("localhost/lumen-projectcenter-build", "projectcenter/Containerfile.build", "projectcenter", None),
    ("localhost/lumen-projectcenter-stage", "projectcenter/Containerfile.desktop", ".", None),
    ("localhost/lumen-labwc-toolchain", "desktop/Containerfile.base", ".", "labwc-toolchain"),
    ("localhost/lumen-labwc", "desktop/Containerfile.labwc", ".", None),
    ("localhost/lumen-desktop-base", "desktop/Containerfile.base", ".", None),
    ("localhost/lumen-goa-debs", "google/Containerfile.debs", ".", None),
)


def parse_logical_lines(text: str) -> list[str]:
    """Join backslash-continued lines while stripping comment lines."""
    logical: list[str] = []
    buf: list[str] = []
    for raw in text.splitlines():
        stripped = raw.strip()
        if not stripped or stripped.startswith("#"):
            continue
        if stripped.endswith("\\"):
            buf.append(stripped[:-1].rstrip())
        else:
            buf.append(stripped)
            logical.append(" ".join(buf))
            buf = []
    if buf:
        logical.append(" ".join(buf))
    return logical


def load_ignore_patterns(context_dir: Path) -> list[str]:
    ignore_file = context_dir / ".containerignore"
    if not ignore_file.is_file():
        return []
    patterns: list[str] = []
    for raw in ignore_file.read_text(encoding="utf-8").splitlines():
        line = raw.strip()
        if line and not line.startswith("#"):
            patterns.append(line.rstrip("/"))
    return patterns


def is_ignored(rel_posix: str, patterns: list[str]) -> bool:
    parts = rel_posix.split("/")
    name = parts[-1]
    for pat in patterns:
        if pat.startswith("**/"):
            sub = pat[3:]
            if fnmatch.fnmatchcase(name, sub) or fnmatch.fnmatchcase(rel_posix, sub):
                return True
        elif "/" in pat:
            if fnmatch.fnmatchcase(rel_posix, pat) or rel_posix.startswith(pat + "/"):
                return True
        else:
            if parts[0] == pat or fnmatch.fnmatchcase(parts[0], pat):
                return True
    return False


def hash_path_entry(digest: hashlib._Hash, context_dir: Path, entry: Path, patterns: list[str]) -> None:
    rel = entry.relative_to(context_dir).as_posix()
    if is_ignored(rel, patterns):
        return
    st = os.lstat(entry)
    mode = st.st_mode
    if stat.S_ISLNK(mode):
        target = os.readlink(entry)
        digest.update(f"L:{rel}->{target}\0".encode("utf-8"))
    elif stat.S_ISREG(mode):
        exec_bit = 1 if (mode & stat.S_IXUSR) else 0
        file_hash = hashlib.sha256(entry.read_bytes()).hexdigest()
        digest.update(f"F:{rel}:{exec_bit}:{file_hash}\0".encode("utf-8"))
    elif stat.S_ISDIR(mode):
        digest.update(f"D:{rel}\0".encode("utf-8"))
        children = sorted(entry.iterdir(), key=lambda p: p.name)
        for child in children:
            hash_path_entry(digest, context_dir, child, patterns)


def inspect_image_id(image: str) -> str:
    proc = subprocess.run(
        ["podman", "image", "inspect", "--format", "{{.Id}}", image],
        capture_output=True,
        text=True,
        check=False,
    )
    if proc.returncode != 0 or not proc.stdout.strip():
        raise RuntimeError(f"Required parent image {image!r} does not exist yet")
    return proc.stdout.strip()


def inspect_image_label(image: str, label: str = "lumen.hash") -> str | None:
    proc = subprocess.run(
        ["podman", "image", "inspect", "--format", f'{{{{index .Config.Labels "{label}"}}}}', image],
        capture_output=True,
        text=True,
        check=False,
    )
    if proc.returncode != 0:
        return None
    val = proc.stdout.strip()
    return val if val and val != "<no value>" else None


def trim_lines_to_target(containerfile: Path, lines: list[str], target: str | None) -> list[str]:
    if target is None:
        return lines
    trimmed: list[str] = []
    seen_target = False
    for line in lines:
        tokens = shlex.split(line)
        if tokens and tokens[0].upper() == "FROM":
            if seen_target:
                break
            args = [t for t in tokens[1:] if not t.startswith("--")]
            if len(args) >= 3 and args[1].upper() == "AS" and args[2] == target:
                seen_target = True
        trimmed.append(line)
    if not seen_target:
        raise ValueError(f"Target stage {target!r} not found in {containerfile}")
    return trimmed


def compute_containerfile_hash(
    containerfile: Path,
    context_dir: Path,
    target: str | None = None,
    offline_recipe: bool = False,
) -> str:
    raw_text = containerfile.read_text(encoding="utf-8")
    lines = trim_lines_to_target(containerfile, parse_logical_lines(raw_text), target)
    patterns = load_ignore_patterns(context_dir)

    digest = hashlib.sha256()
    digest.update(b"lumen-image-cache-v1\0")
    digest.update(f"target:{target or ''}\0".encode("utf-8"))

    internal_stages: set[str] = set()
    stage_index = 0

    for line in lines:
        tokens = shlex.split(line)
        if not tokens:
            continue
        instr = tokens[0].upper()
        digest.update((line + "\n").encode("utf-8"))

        if instr == "FROM":
            args = [t for t in tokens[1:] if not t.startswith("--")]
            if not args:
                raise ValueError(f"Malformed FROM in {containerfile}: {line}")
            base_ref = args[0]
            alias = args[2] if len(args) >= 3 and args[1].upper() == "AS" else None

            if base_ref not in internal_stages and not base_ref.isdigit():
                ref_id = base_ref if offline_recipe else inspect_image_id(base_ref)
                digest.update(f"FROM_ID:{base_ref}={ref_id}\0".encode("utf-8"))

            internal_stages.add(str(stage_index))
            stage_index += 1
            if alias:
                internal_stages.add(alias)
        elif instr in ("COPY", "ADD"):
            from_ref: str | None = None
            srcs: list[str] = []
            for tok in tokens[1:]:
                if tok.startswith("--from="):
                    from_ref = tok.split("=", 1)[1]
                elif not tok.startswith("--"):
                    srcs.append(tok)

            if len(srcs) < 2:
                raise ValueError(f"Malformed {instr} in {containerfile}: {line}")
            source_specs = srcs[:-1]

            if from_ref is not None:
                if from_ref not in internal_stages:
                    ref_id = from_ref if offline_recipe else inspect_image_id(from_ref)
                    digest.update(f"COPY_FROM_ID:{from_ref}={ref_id}\0".encode("utf-8"))
            else:
                for spec in source_specs:
                    if spec.startswith(("http://", "https://")):
                        digest.update(f"URL:{spec}\0".encode("utf-8"))
                        continue
                    rel_spec = spec.lstrip("/")
                    pattern_path = str(context_dir / rel_spec)
                    if any(ch in rel_spec for ch in "*?["):
                        matches = sorted(Path(p) for p in glob.glob(pattern_path))
                    else:
                        candidate = context_dir / rel_spec
                        matches = [candidate] if os.path.lexists(candidate) else []
                    if not matches:
                        raise FileNotFoundError(
                            f"{containerfile}: {instr} source {spec!r} matched no files in {context_dir}"
                        )
                    for match in matches:
                        hash_path_entry(digest, context_dir, match, patterns)

    return digest.hexdigest()


def ensure_image(
    tag: str,
    containerfile: Path,
    context_dir: Path,
    target: str | None = None,
    quiet: bool = True,
) -> bool:
    """Ensure `tag` exists and matches its current input hash. Returns True if rebuilt."""
    expected = compute_containerfile_hash(containerfile, context_dir, target=target, offline_recipe=False)
    current = inspect_image_label(tag, "lumen.hash")
    if current == expected:
        return False

    cmd = ["podman", "build"]
    if quiet:
        cmd.append("-q")
    cmd.extend(["--label", f"lumen.hash={expected}"])
    if target:
        cmd.extend(["--target", target])
    cmd.extend(["-t", tag, "-f", str(containerfile), str(context_dir)])
    subprocess.run(cmd, check=True, stdout=subprocess.DEVNULL if quiet else None)
    return True


def compute_ci_key(repo_root: Path) -> str:
    combined = hashlib.sha256()
    combined.update(b"lumen-ci-podman-v1\0")
    for tag, cfile, ctx, target in CI_RECIPES:
        h = compute_containerfile_hash(
            repo_root / cfile,
            repo_root / ctx,
            target=target,
            offline_recipe=True,
        )
        combined.update(f"{tag}:{h}\n".encode("utf-8"))
    return combined.hexdigest()


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Content-addressed Podman image cache helper")
    sub = parser.add_subparsers(dest="cmd", required=True)

    p_ensure = sub.add_parser("ensure", help="Build image only if input hash changed")
    p_ensure.add_argument("tag")
    p_ensure.add_argument("containerfile")
    p_ensure.add_argument("context")
    p_ensure.add_argument("--target", default=None)
    p_ensure.add_argument("--verbose", action="store_true")

    p_hash = sub.add_parser("hash", help="Print computed input hash for a Containerfile")
    p_hash.add_argument("containerfile")
    p_hash.add_argument("context")
    p_hash.add_argument("--target", default=None)
    p_hash.add_argument("--offline-recipe", action="store_true")

    p_ci = sub.add_parser("ci-key", help="Print combined CI cache key hash for base images")
    p_ci.add_argument("--root", default=".")

    sub.add_parser("ci-images", help="Print space-separated list of CI cached image tags")

    args = parser.parse_args(argv)
    if args.cmd == "ensure":
        ensure_image(
            args.tag,
            Path(args.containerfile),
            Path(args.context),
            target=args.target,
            quiet=not args.verbose,
        )
        return 0
    if args.cmd == "hash":
        print(
            compute_containerfile_hash(
                Path(args.containerfile),
                Path(args.context),
                target=args.target,
                offline_recipe=args.offline_recipe,
            )
        )
        return 0
    if args.cmd == "ci-key":
        print(compute_ci_key(Path(args.root).resolve()))
        return 0
    if args.cmd == "ci-images":
        tags = ["docker.io/library/debian:trixie-slim"] + [r[0] + ":latest" for r in CI_RECIPES]
        print(" ".join(tags))
        return 0
    return 2


if __name__ == "__main__":
    sys.exit(main())
