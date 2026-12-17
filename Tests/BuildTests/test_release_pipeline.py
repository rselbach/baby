"""Test release.sh orchestration, single DMG notarization, and --run-tests."""

import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

REPO = Path(__file__).resolve().parents[2]


class ReleasePipelineTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory(prefix="baby-release-tests-")
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name)
        self.checkout = self.root / "checkout"
        self.checkout.mkdir()
        (self.checkout / "Resources/DMG").mkdir(parents=True)
        shutil.copy2(REPO / "release.sh", self.checkout / "release.sh")
        shutil.copy2(
            REPO / "Resources/DMG/settings.py",
            self.checkout / "Resources/DMG/settings.py",
        )
        (self.checkout / "Resources/DMG/background.png").write_bytes(b"png")

        self.bin = self.root / "bin"
        self.bin.mkdir()
        self.swift_bin = self.root / "swift-bin"
        self.swift_bin.mkdir()
        self.events = self.root / "events.log"
        self.dmgbuild = self.root / "dmgbuild"
        self.create_tool_in_build_sh = True

        self._install_stubs()

    def write_script(self, path, body):
        path.write_text("#!/bin/sh\n" + body)
        path.chmod(0o755)

    def _install_stubs(self):
        ev = self.events
        self.write_script(
            self.checkout / "build.sh",
            f'''set -eu
echo "build.sh" >>"{ev}"
mkdir -p "{self.checkout}/build/Baby.app/Contents/MacOS"
mkdir -p "{self.checkout}/build/Baby.app/Contents/Helpers"
printf 'app' >"{self.checkout}/build/Baby.app/Contents/MacOS/Baby"
printf 'cli' >"{self.checkout}/build/Baby.app/Contents/Helpers/baby"
if [ "${{CREATE_UPDATE_TOOL:-1}}" = "1" ]; then
  cat >"{self.checkout}/build/baby-update-tool" <<'TOOL'
#!/bin/sh
echo "baby-update-tool $*" >>"{ev}"
TOOL
  chmod +x "{self.checkout}/build/baby-update-tool"
fi
''',
        )

        self.write_script(
            self.dmgbuild,
            f'''set -eu
echo "dmgbuild $*" >>"{ev}"
out=""
for arg in "$@"; do out="$arg"; done
printf 'dmg' >"$out"
''',
        )

        self.write_script(
            self.bin / "sips",
            '''set -eu
out=""
while [ $# -gt 0 ]; do
  if [ "$1" = "--out" ]; then out="$2"; shift 2; continue; fi
  shift
done
printf 'png' >"$out"
''',
        )

        self.write_script(
            self.bin / "tiffutil",
            '''set -eu
out=""
while [ $# -gt 0 ]; do
  if [ "$1" = "-out" ]; then out="$2"; shift 2; continue; fi
  shift
done
printf 'tiff' >"$out"
''',
        )

        self.write_script(
            self.bin / "codesign",
            f'''set -eu
case "$*" in
  *"--display --verbose=2"*)
    printf 'Authority=Developer ID Application: Troy Barnes (LS8YD2TR79)\\n' >&2
    ;;
  *"--display --extract-certificates"*)
    printf 'cert' >codesign0
    ;;
  *)
    echo "codesign $*" >>"{ev}"
    ;;
esac
''',
        )

        self.write_script(
            self.bin / "xcrun",
            f'''set -eu
sub="$1"
shift
case "$sub" in
  notarytool)
    echo "notarytool $*" >>"{ev}"
    printf '{{"id":"sub-123","status":"%s"}}\\n' "${{NOTARY_STATUS:-Accepted}}"
    ;;
  stapler)
    echo "stapler $*" >>"{ev}"
    ;;
  *)
    echo "xcrun $sub $*" >>"{ev}"
    ;;
esac
''',
        )

        self.write_script(
            self.bin / "hdiutil",
            f'''set -eu
echo "hdiutil $*" >>"{ev}"
''',
        )

        self.write_script(
            self.bin / "ditto",
            f'''set -eu
if [ "$1" = "-c" ]; then
  src=""
  dst=""
  for arg in "$@"; do src="$dst"; dst="$arg"; done
  echo "ditto create $src $dst" >>"{ev}"
  printf 'zip' >"$dst"
elif [ "$1" = "-x" ]; then
  src=""
  dst=""
  for arg in "$@"; do src="$dst"; dst="$arg"; done
  echo "ditto extract $src $dst" >>"{ev}"
  mkdir -p "$dst/Baby.app/Contents/MacOS"
  printf 'app' >"$dst/Baby.app/Contents/MacOS/Baby"
fi
''',
        )

        self.write_script(
            self.bin / "spctl",
            f'''set -eu
echo "spctl $*" >>"{ev}"
''',
        )

        self.write_script(
            self.swift_bin / "baby-update-tool",
            f'''#!/bin/sh
echo "baby-update-tool $*" >>"{ev}"
''',
        )

        self.write_script(
            self.bin / "swift",
            f'''set -eu
if [ "$1" = "test" ]; then
  echo "swift $*" >>"{ev}"
  echo "Greendale Community College test run"
  exit "${{SWIFT_TEST_EXIT:-0}}"
fi
case "$*" in
  *"--show-bin-path"*)
    echo "{self.swift_bin}"
    ;;
  *)
    echo "swift $*" >>"{ev}"
    ;;
esac
''',
        )

    def run_release(self, *args, extra_env=None):
        env = {
            k: v
            for k, v in os.environ.items()
            if k not in ("APPLE_ID", "APPLE_TEAM_ID", "APPLE_APP_PASSWORD", "SWIFT_BUILD_SYSTEM")
        }
        env["PATH"] = f"{self.bin}:{os.environ['PATH']}"
        env["DMGBUILD"] = str(self.dmgbuild)
        env["VERSION"] = "1.2.3"
        env["BUILD"] = "42"
        env["CREATE_UPDATE_TOOL"] = "1" if self.create_tool_in_build_sh else "0"
        if extra_env:
            env.update(extra_env)
        return subprocess.run(
            ["/bin/bash", str(self.checkout / "release.sh"), *args],
            capture_output=True,
            text=True,
            env=env,
            timeout=30,
        )

    def read_events(self):
        return self.events.read_text().splitlines()

    def test_notarizes_dmg_once_staples_both_and_verifies_zip_after_staple(self):
        result = self.run_release()
        self.assertEqual(result.returncode, 0, result.stderr + result.stdout)
        events = self.read_events()

        notary_calls = [e for e in events if e.startswith("notarytool submit ")]
        self.assertEqual(len(notary_calls), 1, events)
        self.assertIn("Baby-1.2.3-macos-arm64.dmg", notary_calls[0])
        self.assertFalse(any("Baby-notarize.zip" in e for e in events), events)

        dmg_sign_idx = next(
            i for i, e in enumerate(events)
            if e.startswith("codesign --sign ") and "Baby-1.2.3-macos-arm64.dmg" in e
        )
        notary_idx = events.index(notary_calls[0])
        self.assertLess(dmg_sign_idx, notary_idx)

        dmg_staple_idx = events.index(
            f"stapler staple {self.checkout}/build/Baby-1.2.3-macos-arm64.dmg"
        )
        dmg_validate_idx = events.index(
            f"stapler validate {self.checkout}/build/Baby-1.2.3-macos-arm64.dmg"
        )
        app_staple_idx = events.index(f"stapler staple {self.checkout}/build/Baby.app")
        app_validate_idx = events.index(f"stapler validate {self.checkout}/build/Baby.app")
        self.assertGreater(dmg_staple_idx, notary_idx)
        self.assertGreater(app_staple_idx, notary_idx)
        self.assertLess(dmg_staple_idx, dmg_validate_idx)
        self.assertLess(app_staple_idx, app_validate_idx)

        zip_create_idx = next(
            i for i, e in enumerate(events)
            if e.startswith("ditto create ") and "Baby-1.2.3-macos-arm64.zip" in e
        )
        verify_app_idx = next(
            i for i, e in enumerate(events) if e.startswith("baby-update-tool verify-app ")
        )
        zip_staple_validate_idx = next(
            i for i, e in enumerate(events)
            if e.startswith("stapler validate ") and "/unpacked/Baby.app" in e
        )
        spctl_idx = next(i for i, e in enumerate(events) if e.startswith("spctl --assess "))
        hdiutil_idx = events.index(
            f"hdiutil verify {self.checkout}/build/Baby-1.2.3-macos-arm64.dmg"
        )

        self.assertGreater(zip_create_idx, app_validate_idx)
        self.assertGreater(verify_app_idx, zip_create_idx)
        self.assertGreater(zip_staple_validate_idx, verify_app_idx)
        self.assertGreater(spctl_idx, zip_staple_validate_idx)
        self.assertGreater(hdiutil_idx, dmg_validate_idx)
        self.assertFalse(any(e.startswith("swift build ") for e in events), events)

    def test_run_tests_runs_swift_test_and_fails_even_if_notarytool_succeeds(self):
        ok = self.run_release("--run-tests")
        self.assertEqual(ok.returncode, 0, ok.stderr + ok.stdout)
        self.assertIn("Greendale Community College test run", ok.stdout)
        events = self.read_events()
        self.assertEqual(len([e for e in events if e.startswith("notarytool submit ")]), 1)
        self.assertEqual(len([e for e in events if e.startswith("swift test ")]), 1)

        self.events.unlink()
        failed = self.run_release("--run-tests", extra_env={"SWIFT_TEST_EXIT": "7"})
        self.assertEqual(failed.returncode, 7, failed.stderr + failed.stdout)
        self.assertIn("Greendale Community College test run", failed.stdout)
        failed_events = self.read_events()
        self.assertEqual(
            len([e for e in failed_events if e.startswith("notarytool submit ")]), 1
        )
        self.assertEqual(len([e for e in failed_events if e.startswith("swift test ")]), 1)

        self.events.unlink()
        swiftbuild = self.run_release("--run-tests", extra_env={"SWIFT_BUILD_SYSTEM": "swiftbuild"})
        self.assertEqual(swiftbuild.returncode, 0, swiftbuild.stderr + swiftbuild.stdout)
        test_calls = [e for e in self.read_events() if e.startswith("swift test ")]
        self.assertEqual(len(test_calls), 1)
        self.assertIn("--build-system swiftbuild", test_calls[0])

        self.events.unlink()
        bad_bs = self.run_release("--run-tests", extra_env={"SWIFT_BUILD_SYSTEM": "bogus"})
        self.assertNotEqual(bad_bs.returncode, 0)
        self.assertIn("unsupported SWIFT_BUILD_SYSTEM", bad_bs.stderr)
        self.assertFalse(self.events.exists())

        notary_fail = self.run_release("--run-tests", extra_env={"NOTARY_STATUS": "Invalid"})
        self.assertNotEqual(notary_fail.returncode, 0)
        self.assertIn("notarization Invalid", notary_fail.stderr)

    def test_skip_notarize_preserves_adhoc_packaging_and_optional_tests(self):
        result = self.run_release("--skip-notarize")
        self.assertEqual(result.returncode, 0, result.stderr + result.stdout)
        events = self.read_events()
        self.assertFalse(any(e.startswith("notarytool ") for e in events), events)
        self.assertFalse(any(e.startswith("stapler ") for e in events), events)
        self.assertFalse(any(e.startswith("spctl ") for e in events), events)
        self.assertFalse(any(e.startswith("codesign --sign ") for e in events), events)
        self.assertTrue(any(e.startswith("dmgbuild ") for e in events), events)
        self.assertTrue(any(e.startswith("hdiutil verify ") for e in events), events)
        self.assertTrue(any(e.startswith("ditto create ") for e in events), events)
        verify_calls = [e for e in events if e.startswith("baby-update-tool verify-app ")]
        self.assertEqual(len(verify_calls), 1)
        self.assertIn("--ad-hoc", verify_calls[0])

        self.events.unlink()
        with_tests = self.run_release("--skip-notarize", "--run-tests")
        self.assertEqual(with_tests.returncode, 0, with_tests.stderr + with_tests.stdout)
        self.assertIn("Greendale Community College test run", with_tests.stdout)
        self.assertTrue(
            any(e.startswith("swift test ") for e in self.read_events()),
            self.read_events(),
        )

    def test_falls_back_to_swift_build_when_update_tool_not_built_by_build_sh(self):
        self.create_tool_in_build_sh = False
        result = self.run_release("--skip-notarize")
        self.assertEqual(result.returncode, 0, result.stderr + result.stdout)
        events = self.read_events()
        self.assertTrue(
            any(
                e.startswith("swift build -c release ") and "--product baby-update-tool" in e
                for e in events
            ),
            events,
        )
        self.assertTrue(
            any(e.startswith("baby-update-tool verify-app ") for e in events),
            events,
        )


if __name__ == "__main__":
    unittest.main()
