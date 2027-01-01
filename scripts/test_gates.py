"""Fail closed on an invalid SDK, archive, contract or verification report."""
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

from prepare_sdk import SDK_REVISION, check_checkout, check_version, sdk_contents
from verify_package import extract, validate_results


class GatesTest(unittest.TestCase):
    def test_checkout_plug_locks(self):
        from verify_package import ROOT, check_plug_locks

        app = ROOT / "examples/checkout"
        manifest = (app / "mix.exs").read_text()
        locks = {line: (app / f"mix-{line}.lock").read_text() for line in ("1.7", "1.8")}
        check_plug_locks(manifest, locks)
        for line in locks:
            with self.subTest(line=line), self.assertRaisesRegex(ValueError, "mix-" + line):
                stale = locks[line].replace(':plug, "', ':plug, "999.')
                check_plug_locks(manifest, {**locks, line: stale})

    def test_partial_or_skipped_suite(self):
        for report in ("", "Result: 1 passed", "79 tests, 0 failures, 1 skipped"):
            with self.assertRaises(ValueError):
                validate_results(report)

    def test_missing_contract(self):
        with self.assertRaises(ValueError):
            validate_results("Result: 79 passed")

    def test_named_behaviour(self):
        with self.assertRaisesRegex(ValueError, "mismatched identifiers and countries"):
            validate_results("Result: 87 passed")

    def test_tampered_package(self):
        with tempfile.TemporaryDirectory() as folder:
            artifact = Path(folder) / "broken.tar"
            artifact.write_bytes(bytes(10240))
            with self.assertRaises(ValueError):
                extract(artifact, Path(folder) / "consumer")

    def test_missing_or_unapproved_sdk(self):
        for candidate in (None, b"", bytes(10240)):
            with self.assertRaises(ValueError):
                sdk_contents(candidate)

    def test_no_prerelease_or_different_version(self):
        for version in (None, "", "0.1.0-dev", "0.1.0+build", "0.0.9", "0.1.1", "0.1.0\n"):
            with self.assertRaises(ValueError):
                check_version(version)

    def test_no_untrusted_or_unpinned_source(self):
        revision = SDK_REVISION
        official = "https://github.com/avatcado/avatcado-elixir.git"
        with patch("prepare_sdk.git", side_effect=[official, revision]):
            check_checkout(Path("sdk"), revision)
        for pin, remote, head in (
            ("", official, revision),
            ("main", official, revision),
            ("A" * 40, official, revision),
            (revision, official, "b" * 40),
            ("a" * 40, official, "a" * 40),
            (revision, "https://github.com/elsewhere/avatcado-elixir.git", revision),
            (revision, official + "/other", revision),
        ):
            with patch("prepare_sdk.git", side_effect=[remote, head]), self.assertRaises(ValueError):
                check_checkout(Path("sdk"), pin)


if __name__ == "__main__":
    unittest.main()
