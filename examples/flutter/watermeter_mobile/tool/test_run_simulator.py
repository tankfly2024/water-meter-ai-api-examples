"""Exercise failure evidence without Xcode, a simulator, or network access."""
from contextlib import redirect_stdout
import io
import json
import os
from pathlib import Path
import plistlib
import subprocess
import tempfile
import unittest
from unittest.mock import Mock, patch

import run_simulator as runner


class SimulatorRunnerTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        runner.DIAGNOSTICS = self.root / "diagnostics"
        runner.DIAGNOSTICS.mkdir()
        runner.PHASE = "Installing test application"
        self.run_id = "a1" * 16
        nonce = patch.object(runner.uuid, "uuid4", return_value=runner.uuid.UUID(hex=self.run_id))
        nonce.start()
        self.addCleanup(nonce.stop)

    def test_failed_command_keeps_output_and_names_failed_stage(self):
        def process(*args, **kwargs):
            kwargs["stdout"].write("simctl rejected installation: invalid bundle")
            return Mock(wait=Mock(return_value=7))
        output = io.StringIO()
        with patch.object(runner.subprocess, "Popen", side_effect=process), redirect_stdout(output):
            with self.assertRaises(subprocess.CalledProcessError):
                runner.command(["xcrun", "simctl", "install"], timeout=120)
        self.assertIn("Installing test application: exit 7", output.getvalue())
        self.assertIn("invalid bundle", next(runner.DIAGNOSTICS.glob("*.log")).read_text())

    def test_timeout_stops_child_process_group_and_preserves_log(self):
        process = Mock(pid=123, wait=Mock(side_effect=[subprocess.TimeoutExpired("simctl", 600), 0]))
        with patch.object(runner.subprocess, "Popen", return_value=process), \
                patch.object(runner.os, "killpg", create=True) as kill:
            with self.assertRaisesRegex(RuntimeError, "exceeded 600 seconds"):
                runner.command(["xcrun", "simctl", "bootstatus"], timeout=600)
        kill.assert_called_once_with(123, runner.signal.SIGTERM)
        self.assertEqual(len(list(runner.DIAGNOSTICS.glob("*.log"))), 1)

    def test_top_level_error_survives_and_logs_are_redacted(self):
        def fail(project):
            (runner.DIAGNOSTICS / "selected-device.json").write_text(json.dumps({"udid": "test-device"}))
            (runner.DIAGNOSTICS / "boot.log").write_text("fake-private-value http://127.0.0.1:1234/auth-token=/")
            runner.phase("Waiting for iPhone system migration and startup")
            raise RuntimeError("startup exceeded 600 seconds")
        output = io.StringIO()
        with patch.object(runner, "run", side_effect=fail), \
                patch.object(runner.subprocess, "run") as cleanup, \
                patch.dict(os.environ, {"TEST_SECRET": "fake-private-value"}), \
                patch("sys.argv", ["runner", "--project", str(self.root)]), redirect_stdout(output):
            with self.assertRaises(SystemExit) as error:
                runner.main()
        self.assertEqual(error.exception.code, 1)
        self.assertIn("startup exceeded 600 seconds", output.getvalue())
        self.assertIn("RuntimeError", (runner.DIAGNOSTICS / "failure.txt").read_text())
        self.assertEqual((runner.DIAGNOSTICS / "boot.log").read_text(), "[REDACTED] http://127.0.0.1:1234/[VM_AUTH]/")
        self.assertIn("shutdown", cleanup.call_args.args[0])

    def fixture(self, passed=True, screenshots=True, directory_id=None, receipt_id=None):
        project = self.root / "project"
        app = project / "build/ios/iphonesimulator/Runner.app"
        app.mkdir(parents=True)
        with (app / "Info.plist").open("wb") as handle:
            plistlib.dump({"CFBundleIdentifier": "example.fixture"}, handle)
        data_path = self.root / "device-data"
        documents = data_path / "Containers/Data/Application/example/Documents"
        report_directory = documents / ("watermeter-native-" + (directory_id or self.run_id))
        report_directory.mkdir(parents=True)
        (report_directory / "watermeter-native-check.json").write_text(json.dumps({
            "run_id": receipt_id or self.run_id, "passed": passed, "tests": ["fixture"],
            "failures": [] if passed else ["fixture failed"]}))
        if screenshots:
            for name in ["en", "zh"]:
                (report_directory / ("watermeter-demo-" + name + ".png")).write_bytes(b"mock-image-not-native-evidence")
        commands = []

        def command(arguments, **kwargs):
            commands.append(arguments)
            if arguments[1:3] == ["simctl", "list"]:
                return json.dumps({"devices": {"iOS-18-5": [{
                    "name": "iPhone", "udid": "test-device", "dataPath": str(data_path),
                    "isAvailable": True, "state": "Shutdown"}]}})
            return ""
        return project, commands, command

    def test_success_requires_receipt_and_both_screenshots(self):
        project, commands, command = self.fixture()
        with patch.dict(os.environ, {"WM_DIAGNOSTIC_DIR": str(runner.DIAGNOSTICS), "WM_SCREENSHOT_DIR": str(self.root / "screenshots")}), \
                patch.object(runner, "command", side_effect=command), \
                patch.object(runner.subprocess, "Popen", return_value=Mock(wait=Mock(return_value=0))), \
                patch.object(runner.subprocess, "run"), redirect_stdout(io.StringIO()):
            runner.run(project)
        self.assertEqual(len(list((self.root / "screenshots").glob("*.png"))), 2)
        self.assertTrue((runner.DIAGNOSTICS / "watermeter-native-check.json").exists())
        build = next(c for c in commands if c[0] == "flutter")
        self.assertIn("--dart-define=WATERMETER_FIXTURE_RUN=" + self.run_id, build)
        self.assertFalse(any("get_app_container" in c for c in commands))
        self.assertLess(next(i for i, c in enumerate(commands) if c[0] == "flutter"),
                        next(i for i, c in enumerate(commands) if "boot" in c))

    def test_unready_simulator_service_prevents_build_and_launch(self):
        commands = []

        def command(arguments, **kwargs):
            commands.append(arguments)
            if arguments == ["xcrun", "simctl", "list"]:
                self.assertEqual(kwargs["timeout"], 300)
                raise RuntimeError("CoreSimulator did not become ready")
            return "Xcode fixture"
        with patch.dict(os.environ, {"WM_DIAGNOSTIC_DIR": str(runner.DIAGNOSTICS)}), \
                patch.object(runner, "command", side_effect=command), redirect_stdout(io.StringIO()):
            with self.assertRaisesRegex(RuntimeError, "did not become ready"):
                runner.run(self.root)
        self.assertFalse(any(c[0] == "flutter" or "launch" in c for c in commands))

    def test_failed_native_receipt_still_fails(self):
        project, _, command = self.fixture(passed=False)
        with patch.dict(os.environ, {"WM_DIAGNOSTIC_DIR": str(runner.DIAGNOSTICS)}), \
                patch.object(runner, "command", side_effect=command), \
                patch.object(runner.subprocess, "Popen", return_value=Mock(wait=Mock(return_value=0))), \
                patch.object(runner.subprocess, "run"), redirect_stdout(io.StringIO()):
            with self.assertRaisesRegex(SystemExit, "Native integration assertions did not pass"):
                runner.run(project)
        self.assertFalse(json.loads((runner.DIAGNOSTICS / "watermeter-native-check.json").read_text())["passed"])

    def test_stale_run_directory_and_mismatched_receipt_cannot_pass(self):
        base = self.root
        for directory_id, receipt_id, error in [
                ("old-run", "old-run", "did not open its reports directory"),
                (self.run_id, "old-run", "Native integration assertions did not pass")]:
            with self.subTest(directory_id=directory_id):
                self.root = base / directory_id
                project, _, command = self.fixture(directory_id=directory_id, receipt_id=receipt_id)
                with patch.dict(os.environ, {"WM_DIAGNOSTIC_DIR": str(runner.DIAGNOSTICS)}), \
                        patch.object(runner, "command", side_effect=command), \
                        patch.object(runner.subprocess, "Popen", return_value=Mock(poll=Mock(return_value=0))), \
                        patch.object(runner.subprocess, "run"), redirect_stdout(io.StringIO()):
                    with self.assertRaisesRegex(SystemExit, error):
                        runner.run(project)

    def test_fixture_can_create_its_report_directory_after_launch(self):
        project, _, command = self.fixture()
        documents = self.root / "device-data/Containers/Data/Application/example/Documents"
        fresh = documents / ("watermeter-native-" + self.run_id)
        pending = fresh.rename(documents / "pending")
        process = Mock(poll=Mock(return_value=None), wait=Mock(return_value=0))
        with patch.dict(os.environ, {"WM_DIAGNOSTIC_DIR": str(runner.DIAGNOSTICS), "WM_SCREENSHOT_DIR": str(self.root / "screenshots")}), \
                patch.object(runner, "command", side_effect=command), \
                patch.object(runner.subprocess, "Popen", return_value=process) as launch, \
                patch.object(runner.subprocess, "run"), \
                patch.object(runner.time, "sleep", side_effect=lambda _: pending.rename(fresh)) as wait, \
                redirect_stdout(io.StringIO()):
            runner.run(project)
        self.assertIn("launch", launch.call_args.args[0])
        wait.assert_called_once()
        self.assertEqual(json.loads((runner.DIAGNOSTICS / "watermeter-native-check.json").read_text())["run_id"], self.run_id)

    def test_missing_screenshots_still_fails_after_passing_receipt(self):
        project, _, command = self.fixture(screenshots=False)
        stale = self.root / "device-data/Containers/Data/Application/other/Documents/watermeter-native-old"
        stale.mkdir(parents=True)
        for name in ["en", "zh"]:
            (stale / ("watermeter-demo-" + name + ".png")).write_bytes(b"stale-mock")
        with patch.dict(os.environ, {"WM_DIAGNOSTIC_DIR": str(runner.DIAGNOSTICS), "WM_SCREENSHOT_DIR": str(self.root / "screenshots")}), \
                patch.object(runner, "command", side_effect=command), \
                patch.object(runner.subprocess, "Popen", return_value=Mock(wait=Mock(return_value=0))), \
                patch.object(runner.subprocess, "run"), redirect_stdout(io.StringIO()):
            with self.assertRaisesRegex(SystemExit, "Expected one rendered simulator screenshot"):
                runner.run(project)


if __name__ == "__main__":
    unittest.main()
