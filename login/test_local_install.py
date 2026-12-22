# SPDX-License-Identifier: GPL-2.0-or-later
import os
import subprocess
import tempfile
import unittest
from pathlib import Path

from local_install import (
    REPO_ROOT,
    base_published_version,
    build_rollback_specs,
    compare_versions,
    discover_local_debs,
    format_apt_path,
    parse_dpkg_query,
    select_local_debs,
)


def eval_suite(local_suffix: str | None = None) -> subprocess.CompletedProcess[str]:
    env = os.environ.copy()
    if local_suffix is None:
        env.pop("LUMEN_LOCAL_SUFFIX", None)
    else:
        env["LUMEN_LOCAL_SUFFIX"] = local_suffix
    return subprocess.run(
        ["bash", "-c", 'source login/suite && printf "%s\\n%s\\n" "$version" "$packages"'],
        cwd=REPO_ROOT,
        env=env,
        capture_output=True,
        text=True,
        check=False,
    )


class TestSuiteVersionSuffix(unittest.TestCase):
    def setUp(self) -> None:
        self.base = (REPO_ROOT / "login" / "version").read_text(encoding="utf-8").strip()

    def test_default_version_unchanged(self) -> None:
        proc = eval_suite()
        self.assertEqual(proc.returncode, 0, proc.stderr)
        version, packages = proc.stdout.splitlines()
        self.assertEqual(version, self.base)
        self.assertEqual(packages, str(REPO_ROOT / "build" / "packages"))

    def test_local_suffix_valid_and_leading_plus_normalized(self) -> None:
        for suffix in ("local.20261216.101500", "+local.20261216.101500"):
            proc = eval_suite(suffix)
            self.assertEqual(proc.returncode, 0, proc.stderr)
            self.assertEqual(proc.stdout.splitlines()[0], f"{self.base}+local.20261216.101500")

    def test_local_suffix_rejects_unsafe_characters(self) -> None:
        for bad in ("local-1", "local~1", "local_1", "local 1", ".local", "local:1", "local/1"):
            proc = eval_suite(bad)
            self.assertNotEqual(proc.returncode, 0, f"Expected {bad!r} to be rejected")

    def test_debian_version_ordering(self) -> None:
        local = eval_suite("local.20261216.101500").stdout.splitlines()[0]
        local_next = eval_suite("local.20261216.101600").stdout.splitlines()[0]
        self.assertTrue(compare_versions(self.base, "lt", local))
        self.assertTrue(compare_versions(local, "lt", local_next))

        # Must sort below the next Debian revision.
        upstream, rev = self.base.rsplit("-", 1)
        self.assertTrue(compare_versions(local_next, "lt", f"{upstream}-{int(rev) + 1}"))

    def test_sign_release_refuses_local_suffix(self) -> None:
        env = os.environ.copy()
        env["LUMEN_LOCAL_SUFFIX"] = "local.20261216.101500"
        proc = subprocess.run(
            ["bash", "login/sign-release"],
            cwd=REPO_ROOT,
            env=env,
            capture_output=True,
            text=True,
            check=False,
        )
        self.assertNotEqual(proc.returncode, 0)
        self.assertIn("LUMEN_LOCAL_SUFFIX", proc.stderr)


class TestLocalInstallHelper(unittest.TestCase):
    def test_parse_dpkg_query_filters_installed_only(self) -> None:
        sample = "\n".join([
            "install ok installed\tlumenstep-shell\t0.6.5-2",
            "install ok installed\tlumenstep-archive\t0.6.5-2",
            "unknown ok not-installed\tlumenstep-textedit\t",
            "deinstall ok config-files\tlumenstep-xwayland\t0.6.5-1",
        ])
        parsed = parse_dpkg_query(sample)
        self.assertEqual(
            parsed,
            {
                "lumenstep-archive": "0.6.5-2",
                "lumenstep-shell": "0.6.5-2",
            },
        )

    def test_select_local_debs_skips_archive_and_uninstalled_extras(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            pkg_dir = Path(tmp)
            ver = "0.6.5-2+local.20261216.101500"
            for name, arch in [
                ("lumenstep-shell", "amd64"),
                ("lumenstep-session", "all"),
                ("lumenstep-greeter", "amd64"),
                ("lumenstep-xwayland", "amd64"),
                ("lumenstep-developer", "all"),
            ]:
                (pkg_dir / f"{name}_{ver}_{arch}.deb").write_bytes(b"")

            available = discover_local_debs(pkg_dir)
            installed = {
                "lumenstep-archive": "0.6.5-2",
                "lumenstep-greeter": "0.6.5-2",
                "lumenstep-session": "0.6.5-2",
                "lumenstep-shell": "0.6.5-2",
            }
            local_ver, debs, skipped = select_local_debs(installed, available)
            self.assertEqual(local_ver, ver)
            self.assertEqual(
                [p.name for p in debs],
                [
                    f"lumenstep-greeter_{ver}_amd64.deb",
                    f"lumenstep-session_{ver}_all.deb",
                    f"lumenstep-shell_{ver}_amd64.deb",
                ],
            )
            self.assertEqual(skipped, ["lumenstep-developer", "lumenstep-xwayland"])

            # Optional --extra includes an uninstalled local package.
            _, debs_extra, skipped_extra = select_local_debs(installed, available, extra=["developer"])
            self.assertIn(f"lumenstep-developer_{ver}_all.deb", [p.name for p in debs_extra])
            self.assertEqual(skipped_extra, ["lumenstep-xwayland"])

    def test_select_local_debs_maps_renamed_gorm_package(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            pkg_dir = Path(tmp)
            ver = "0.7.1-1+local.20261220.030000"
            (pkg_dir / f"lumenstep-interface-builder_{ver}_amd64.deb").write_bytes(b"")
            available = discover_local_debs(pkg_dir)
            local_ver, debs, skipped = select_local_debs({"lumenstep-gorm": "0.7.1-1"}, available)
            self.assertEqual(local_ver, ver)
            self.assertEqual([p.name for p in debs], [f"lumenstep-interface-builder_{ver}_amd64.deb"])
            self.assertEqual(skipped, [])

    def test_select_local_debs_includes_new_metapackage_dependencies(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            pkg_dir = root / "pkgs"
            pkg_dir.mkdir()
            ver = "0.7.2-1+local.20261220.040000"
            for name, arch, depends in [
                ("lumenstep-desktop", "all", f"lumenstep-shell (= {ver}), lumenstep-tv (= {ver})"),
                ("lumenstep-shell", "amd64", ""),
                ("lumenstep-tv", "amd64", ""),
                ("lumenstep-developer", "all", ""),
            ]:
                stage = root / f"stage-{name}"
                (stage / "DEBIAN").mkdir(parents=True)
                stage.chmod(0o755)
                (stage / "DEBIAN").chmod(0o755)
                control = [
                    f"Package: {name}",
                    f"Version: {ver}",
                    f"Architecture: {arch}",
                    "Maintainer: Test <test@example.invalid>",
                    "Description: test fixture",
                ]
                if depends:
                    control.append(f"Depends: {depends}")
                (stage / "DEBIAN" / "control").write_text("\n".join(control) + "\n", encoding="utf-8")
                deb_out = pkg_dir / f"{name}_{ver}_{arch}.deb"
                subprocess.run(["dpkg-deb", "--root-owner-group", "-b", str(stage), str(deb_out)],
                               check=True, stdout=subprocess.DEVNULL)

            available = discover_local_debs(pkg_dir)
            installed = {
                "lumenstep-desktop": "0.7.1-1+local.1",
                "lumenstep-shell": "0.7.1-1+local.1",
            }
            local_ver, debs, skipped = select_local_debs(installed, available)
            self.assertEqual(local_ver, ver)
            self.assertEqual(
                [p.name for p in debs],
                [
                    f"lumenstep-desktop_{ver}_all.deb",
                    f"lumenstep-shell_{ver}_amd64.deb",
                    f"lumenstep-tv_{ver}_amd64.deb",
                ],
            )
            self.assertEqual(skipped, ["lumenstep-developer"])

    def test_select_local_debs_errors_on_missing_or_duplicates(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            pkg_dir = Path(tmp)
            (pkg_dir / "lumenstep-shell_0.6.5-2+local.1_amd64.deb").write_bytes(b"")
            (pkg_dir / "lumenstep-shell_0.6.5-2+local.2_amd64.deb").write_bytes(b"")
            with self.assertRaises(RuntimeError):
                discover_local_debs(pkg_dir)

        with tempfile.TemporaryDirectory() as tmp:
            pkg_dir = Path(tmp)
            (pkg_dir / "lumenstep-shell_0.6.5-2+local.1_amd64.deb").write_bytes(b"")
            available = discover_local_debs(pkg_dir)
            with self.assertRaises(RuntimeError):
                select_local_debs(
                    {"lumenstep-shell": "0.6.5-2", "lumenstep-files": "0.6.5-2"},
                    available,
                )
            ver, debs, skipped = select_local_debs(
                {"lumenstep-shell": "0.6.5-2", "lumenstep-browser": "0.7.3-1+local.1"},
                available,
            )
            self.assertEqual(ver, "0.6.5-2+local.1")
            self.assertEqual([p.name for p in debs], ["lumenstep-shell_0.6.5-2+local.1_amd64.deb"])
            self.assertEqual(skipped, [])
            with self.assertRaises(RuntimeError):
                select_local_debs({"lumenstep-shell": "0.6.5-2"}, available, extra=["browser"])

    def test_rollback_specs_and_base_version(self) -> None:
        installed = {
            "lumenstep-browser": "1+local.1",
            "lumenstep-archive": "0.6.5-2",
            "lumenstep-shell": "0.6.5-2+local.20261216.101500",
            "lumenstep-files": "0.6.5-2+local.20261216.101500",
        }
        base = base_published_version()
        specs = build_rollback_specs(installed, base)
        self.assertEqual(
            specs,
            [
                f"lumenstep-files={base}",
                f"lumenstep-shell={base}",
            ],
        )

    def test_format_apt_path(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            deb = root / "build" / "packages" / "lumenstep-shell_1_amd64.deb"
            deb.parent.mkdir(parents=True)
            deb.write_bytes(b"")
            self.assertEqual(
                format_apt_path(deb, cwd=root),
                "./build/packages/lumenstep-shell_1_amd64.deb",
            )


if __name__ == "__main__":
    unittest.main()
