#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""Inspect and install locally built LumenStep Debian packages."""

from __future__ import annotations

import argparse
import os
import re
import shlex
import subprocess
import sys
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent
ARCHIVE_PACKAGE = "lumenstep-archive"
SESSION_PACKAGES = frozenset({
    "lumenstep-compositor",
    "lumenstep-greeter",
    "lumenstep-runtime",
    "lumenstep-session",
    "lumenstep-shell",
    "lumenstep-theme",
})
RISK_PACKAGES = frozenset({
    "lumenstep-compositor",
    "lumenstep-greeter",
})
PACKAGE_RENAMES = {
    "lumenstep-gorm": "lumenstep-interface-builder",
    "lumenstep-textedit": "lumenstep-editor",
}
RETIRED_PACKAGES = frozenset({
    "lumenstep-browser",
})
DEB_NAME_RE = re.compile(r"^(lumenstep-[a-z0-9-]+)_([^_]+)_([^_]+)\.deb$")
DEB_DEP_RE = re.compile(r"\b(lumenstep-[a-z0-9-]+)\b")


def read_deb_lumen_depends(deb_path: Path) -> list[str]:
    if not deb_path.is_file() or deb_path.stat().st_size == 0:
        return []
    proc = subprocess.run(
        ["dpkg-deb", "-f", str(deb_path), "Depends"],
        capture_output=True,
        text=True,
        check=False,
    )
    if proc.returncode != 0 or not proc.stdout:
        return []
    deps: list[str] = []
    for match in DEB_DEP_RE.finditer(proc.stdout):
        dep = match.group(1)
        if dep != ARCHIVE_PACKAGE and dep not in deps:
            deps.append(dep)
    return deps


def parse_dpkg_query(output: str) -> dict[str, str]:
    installed: dict[str, str] = {}
    for line in output.splitlines():
        if not line.strip():
            continue
        parts = line.split("\t")
        if len(parts) != 3:
            continue
        status, package, version = parts
        if status == "install ok installed" and package.startswith("lumenstep-"):
            installed[package] = version
    return dict(sorted(installed.items()))


def query_installed_packages() -> dict[str, str]:
    proc = subprocess.run(
        ["dpkg-query", "-W", "-f=${Status}\t${Package}\t${Version}\n", "lumenstep-*"],
        capture_output=True,
        text=True,
        check=False,
    )
    if proc.returncode not in (0, 1):
        raise RuntimeError(f"dpkg-query failed: {proc.stderr.strip()}")
    return parse_dpkg_query(proc.stdout)


def parse_os_release(text: str) -> dict[str, str]:
    values: dict[str, str] = {}
    for raw in text.splitlines():
        line = raw.strip()
        if not line or line.startswith("#") or "=" not in line:
            continue
        key, value = line.split("=", 1)
        values[key] = value.strip().strip('"').strip("'")
    return values


def detect_suite(
    installed: dict[str, str] | None = None,
    os_release_text: str | None = None,
) -> str:
    if installed is None:
        installed = query_installed_packages()
    if installed:
        if any("+sid" in version for version in installed.values()):
            return "sid"
        return "trixie"

    if os_release_text is None:
        os_release = Path("/etc/os-release")
        os_release_text = os_release.read_text(encoding="utf-8") if os_release.exists() else ""

    info = parse_os_release(os_release_text)
    codename = info.get("VERSION_CODENAME", "").lower()
    pretty = info.get("PRETTY_NAME", "").lower()
    if codename == "trixie":
        return "trixie"
    if codename in {"sid", "forky", "testing", "unstable"} or "/sid" in pretty:
        return "sid"
    return "trixie"


def compare_versions(left: str, op: str, right: str) -> bool:
    proc = subprocess.run(
        ["dpkg", "--compare-versions", left, op, right],
        check=False,
    )
    return proc.returncode == 0


def base_published_version(suite: str, version_file: Path | None = None) -> str:
    path = version_file or (REPO_ROOT / "login" / "version")
    version = path.read_text(encoding="utf-8").strip()
    if suite == "sid":
        return f"{version}+sid1"
    if suite == "trixie":
        return version
    raise ValueError(f"Unknown Debian suite: {suite}")


def discover_local_debs(packages_dir: Path) -> dict[str, tuple[str, Path]]:
    if not packages_dir.is_dir():
        raise RuntimeError(
            f"Local package directory does not exist: {packages_dir}\n"
            "Build local packages first with: ./lumen local-packages"
        )
    found: dict[str, tuple[str, Path]] = {}
    for entry in sorted(packages_dir.iterdir()):
        if not entry.is_file():
            continue
        match = DEB_NAME_RE.match(entry.name)
        if not match:
            continue
        package, version, _arch = match.groups()
        if package in found:
            raise RuntimeError(
                f"Multiple .deb files found for {package} in {packages_dir}. "
                "Rebuild cleanly with ./lumen local-packages."
            )
        found[package] = (version, entry)
    if not found:
        raise RuntimeError(
            f"No lumenstep-*.deb files found in {packages_dir}\n"
            "Build local packages first with: ./lumen local-packages"
        )
    return found


def normalize_package_name(name: str) -> str:
    pkg = name if name.startswith("lumenstep-") else f"lumenstep-{name}"
    return PACKAGE_RENAMES.get(pkg, pkg)


def format_apt_path(path: Path, cwd: Path | None = None) -> str:
    base = cwd or Path.cwd()
    try:
        rel = path.resolve().relative_to(base.resolve())
        return f"./{rel.as_posix()}"
    except ValueError:
        return str(path.resolve())


def select_local_debs(
    installed: dict[str, str],
    available: dict[str, tuple[str, Path]],
    extra: list[str] | None = None,
) -> tuple[str, list[Path], list[str]]:
    targets = []
    for pkg in installed:
        if pkg == ARCHIVE_PACKAGE or (pkg in RETIRED_PACKAGES and pkg not in available):
            continue
        mapped = PACKAGE_RENAMES.get(pkg, pkg) if pkg not in available else pkg
        if mapped not in targets:
            targets.append(mapped)
    for raw in extra or []:
        pkg = normalize_package_name(raw)
        if pkg == ARCHIVE_PACKAGE:
            raise RuntimeError(f"{ARCHIVE_PACKAGE} is managed by the signed archive, not local builds.")
        if pkg in RETIRED_PACKAGES and pkg not in available:
            raise RuntimeError(f"{pkg} has been retired; use a standard Debian or upstream browser instead.")
        if pkg not in targets:
            targets.append(pkg)
    if not targets:
        raise RuntimeError(
            "No installed lumenstep-* packages found on this machine.\n"
            "Use login/README.md for an initial install, or pass --extra <pkg>."
        )

    queue = list(targets)
    while queue:
        pkg = queue.pop(0)
        entry = available.get(pkg)
        if entry is None:
            continue
        for dep in read_deb_lumen_depends(entry[1]):
            if dep in available and dep not in targets:
                targets.append(dep)
                queue.append(dep)
    targets.sort()

    missing = [pkg for pkg in targets if pkg not in available]
    if missing:
        raise RuntimeError(
            "Missing local .deb files for: " + ", ".join(missing)
        )

    versions = {available[pkg][0] for pkg in targets}
    if len(versions) != 1:
        raise RuntimeError(
            "Local package directory mixes multiple versions: " + ", ".join(sorted(versions))
        )

    local_version = next(iter(versions))
    debs = [available[pkg][1] for pkg in targets]
    skipped_available = sorted(pkg for pkg in available if pkg not in targets)
    return local_version, debs, skipped_available


def build_rollback_specs(
    installed: dict[str, str],
    target_version: str,
) -> list[str]:
    # Skip retired local-only packages that have no archive counterpart.
    targets = sorted(pkg for pkg in installed if pkg not in (ARCHIVE_PACKAGE, *RETIRED_PACKAGES))
    if not targets:
        raise RuntimeError("No installed lumenstep-* packages found to roll back.")
    return [f"{pkg}={target_version}" for pkg in targets]


def format_command(args: list[str]) -> str:
    return " ".join(shlex.quote(arg) for arg in args)


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        description="Print or run the APT upgrade command for locally built LumenStep packages."
    )
    parser.add_argument(
        "--suite",
        choices=("trixie", "sid"),
        help="Debian suite (default: auto-detected from installed packages or /etc/os-release).",
    )
    parser.add_argument(
        "--detect-suite",
        action="store_true",
        help="Print the detected Debian suite (trixie or sid) and exit.",
    )
    parser.add_argument(
        "--packages-dir",
        type=Path,
        help="Override the directory containing locally built .deb files.",
    )
    parser.add_argument(
        "--extra",
        action="append",
        default=[],
        metavar="PKG",
        help="Include an additional locally built package (e.g. developer or lumenstep-xwayland).",
    )
    parser.add_argument(
        "--rollback",
        action="store_true",
        help="Generate (or with --apply, run) an APT downgrade back to the published archive version.",
    )
    parser.add_argument(
        "--version",
        help="Target version for --rollback (default: login/version for the selected suite).",
    )
    parser.add_argument(
        "--apply",
        action="store_true",
        help="Run sudo apt install instead of only printing the command.",
    )
    args = parser.parse_args(argv)

    installed = query_installed_packages()
    suite = args.suite or detect_suite(installed)

    if args.detect_suite:
        print(suite)
        return 0

    if args.rollback:
        target_version = args.version or base_published_version(suite)
        specs = build_rollback_specs(installed, target_version)
        cmd = ["sudo", "apt", "install", "--allow-downgrades", *specs]
        print(f"Suite: {suite}")
        print(f"Rolling back {len(specs)} installed LumenStep package(s) to {target_version}:")
        print()
        print(format_command(cmd))
        if args.apply:
            print()
            return subprocess.call(cmd)
        print()
        print("Re-run with --apply (after sudo apt update) to execute this rollback.")
        return 0

    default_dir = REPO_ROOT / "build" / ("packages-sid" if suite == "sid" else "packages")
    packages_dir = args.packages_dir or default_dir
    available = discover_local_debs(packages_dir)
    local_version, debs, skipped_available = select_local_debs(installed, available, args.extra)

    retired_installed = sorted(
        pkg for pkg in installed if pkg in RETIRED_PACKAGES and pkg not in available
    )
    installed_non_archive = {
        k: v for k, v in installed.items() if k not in (ARCHIVE_PACKAGE, *retired_installed)
    }
    installed_versions = sorted(set(installed_non_archive.values()))
    apt_paths = [format_apt_path(path) for path in debs]

    any_downgrade = any(
        compare_versions(local_version, "lt", ver) for ver in installed_versions
    )
    all_same = bool(installed_versions) and all(
        compare_versions(local_version, "eq", ver) for ver in installed_versions
    )

    cmd = ["sudo", "apt", "install"]
    if any_downgrade:
        cmd.append("--allow-downgrades")
    cmd.extend(apt_paths)
    cmd.extend(f"{pkg}-" for pkg in retired_installed)

    print(f"Suite: {suite}")
    print(f"Packages directory: {packages_dir}")
    print(f"Installed version(s): {', '.join(installed_versions) if installed_versions else 'none'}")
    print(f"Local build version:  {local_version}")
    print(f"Selected packages:    {len(debs)} installed matching package(s)")
    if retired_installed:
        print(f"Removing retired:     {', '.join(retired_installed)}")
    if ARCHIVE_PACKAGE in installed:
        print(f"Left untouched:       {ARCHIVE_PACKAGE} (managed by signed archive)")
    if skipped_available:
        print(f"Skipped uninstalled:  {', '.join(skipped_available)}")

    if all_same:
        print()
        print(
            "Warning: local build has the same version as installed packages. "
            "If this version is already in lumenstep-archive, APT may prefer the archive copy. "
            "Build with ./lumen local-packages (or set LUMEN_LOCAL_SUFFIX) for a clean local upgrade.",
            file=sys.stderr,
        )
    elif any_downgrade:
        print()
        print(
            "Note: local build version is older than the currently installed version; "
            "--allow-downgrades has been included.",
            file=sys.stderr,
        )

    selected_names = {DEB_NAME_RE.match(p.name).group(1) for p in debs}  # type: ignore[union-attr]
    if selected_names & SESSION_PACKAGES:
        print()
        print("Reminder: log out and sign back in for shell, theme, runtime or compositor changes to take effect.")
    if selected_names & RISK_PACKAGES:
        print("Caution: compositor/greeter packages are included—keep a TTY (Ctrl+Alt+F3) available if testing WIP login changes.")

    print()
    print(format_command(cmd))
    if args.apply:
        print()
        return subprocess.call(cmd)
    print()
    print("Run the command above, or re-run with: ./lumen local-install --apply")
    return 0


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except RuntimeError as exc:
        print(f"Error: {exc}", file=sys.stderr)
        raise SystemExit(1)
