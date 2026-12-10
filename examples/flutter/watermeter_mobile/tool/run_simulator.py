"""Run the integration fixture on an available iPhone simulator in the cloud."""
import argparse
import json
import os
from pathlib import Path
import plistlib
import re
import shutil
import signal
import subprocess
import time
import traceback
import uuid

from check import annotation


DIAGNOSTICS = None
PHASE = "Preparing simulator runner"


def sanitize(content):
    for name, value in os.environ.items():
        if re.search(r"TOKEN|SECRET|PASSWORD", name, re.I) and len(value) >= 8:
            content = content.replace(value, "[REDACTED]")
    return re.sub(r"((?:https?|wss?)://(?:127\.0\.0\.1|localhost):\d+/)[A-Za-z0-9_-]+=/?",
                  r"\1[VM_AUTH]/", content)


def phase(name):
    global PHASE
    PHASE = name
    annotation("notice", "Simulator phase", name)
    if DIAGNOSTICS is not None:
        (DIAGNOSTICS / "phase.json").write_text(json.dumps({"phase": name}), encoding="utf-8")


def command(arguments, *, timeout, cwd=None):
    """Keep each command's output even when boot/build never completes."""
    name = re.sub(r"[^a-z0-9]+", "-", PHASE.lower()).strip("-")
    path = DIAGNOSTICS / (name + ".log")
    started = time.monotonic()
    with path.open("w", encoding="utf-8") as output:
        process = subprocess.Popen(arguments, cwd=cwd, stdout=output,
                                   stderr=subprocess.STDOUT, start_new_session=True)
        try:
            code = process.wait(timeout=timeout)
        except subprocess.TimeoutExpired:
            # Kill the command's children as well (Flutter may leave Xcode alive).
            os.killpg(process.pid, signal.SIGTERM)
            try:
                process.wait(timeout=10)
            except subprocess.TimeoutExpired:
                os.killpg(process.pid, signal.SIGKILL)
                process.wait(timeout=10)
            (DIAGNOSTICS / (name + ".json")).write_text(json.dumps({
                "phase": PHASE, "seconds": time.monotonic() - started,
                "budget_seconds": timeout, "timed_out": True}), encoding="utf-8")
            raise RuntimeError(PHASE + " exceeded " + str(timeout) + " seconds; see " + path.name)
    seconds = time.monotonic() - started
    (DIAGNOSTICS / (name + ".json")).write_text(json.dumps({
        "phase": PHASE, "seconds": seconds, "budget_seconds": timeout,
        "exit_code": code, "timed_out": False}), encoding="utf-8")
    annotation("notice", "Simulator command timing", PHASE + ": " + format(seconds, ".1f") + " seconds")
    content = sanitize(path.read_text(encoding="utf-8", errors="replace"))
    print(content[-8000:], flush=True)
    if code:
        annotation("error", "Simulator command failed", PHASE + ": exit " + str(code))
        annotation("error", "Simulator command output", content[-4000:])
        raise subprocess.CalledProcessError(code, arguments)
    return content


def run(project):
    global DIAGNOSTICS
    DIAGNOSTICS = Path(os.environ.get("WM_DIAGNOSTIC_DIR", project / "build/simulator-diagnostics"))
    DIAGNOSTICS.mkdir(parents=True, exist_ok=True)
    phase("Recording Xcode version")
    version = command(["xcodebuild", "-version"], timeout=30)
    annotation("notice", "Xcode version", version.strip())
    phase("Initializing CoreSimulator service and runtime caches")
    # runner-images maintainers recommend a first list call to initialize
    # CoreSimulator's runtime registry before accessing individual devices:
    # https://github.com/actions/runner-images/issues/12862
    # Our first device-list call exceeded 60 seconds on a fresh hosted Mac.
    command(["xcrun", "simctl", "list"], timeout=300)
    phase("Listing available iPhones")
    devices = json.loads(command(["xcrun", "simctl", "list", "devices", "available", "-j"], timeout=60))
    candidates = [dict(device, runtime=runtime) for runtime, group in devices["devices"].items() if "iOS" in runtime
                  for device in group if device.get("isAvailable") and "iPhone" in device["name"]]
    if not candidates:
        raise SystemExit("No iPhone simulator available; do not mark the native run as tested")
    # The hosted macOS 26 image stalled in CoreLocation data migration before
    # launching our app. Prefer the installed iOS 18 runtime on macOS 15.
    stable = [device for device in candidates if "iOS-18-" in device["runtime"]]
    candidates = sorted(stable or candidates, key=lambda item: tuple(
        int(part) for part in re.findall(r"\d+", item["runtime"])), reverse=True)
    device = next((device for device in candidates if device["state"] == "Booted"), candidates[0])
    print("Simulator: " + device["name"] + " / " + device["runtime"], flush=True)
    (DIAGNOSTICS / "selected-device.json").write_text(json.dumps(device), encoding="utf-8")
    # Keep the hosted Mac's simulator and compiler from competing for memory.
    # The integration rebuild exceeded its 10-minute budget with the simulator
    # already booted, even after the normal app had compiled successfully.
    if device["state"] == "Booted":
        phase("Stopping selected iPhone before compilation")
        command(["xcrun", "simctl", "shutdown", device["udid"]], timeout=60)
    # Execute the same integration_test assertions inside the installed app.
    # Collect its completed test results without Flutter's stalled VM-port log
    # discovery. A missing, failing, or incomplete receipt fails the CI job.
    phase("Building integration fixture")
    run_id = uuid.uuid4().hex
    command(["flutter", "build", "ios", "--simulator", "--debug", "--no-pub",
                    "--target", "integration_test/app_test.dart",
                    "--dart-define=INTEGRATION_TEST_SHOULD_REPORT_RESULTS_TO_NATIVE=false",
                    "--dart-define=WATERMETER_FIXTURE_RUN=" + run_id],
                   cwd=project, timeout=900)
    phase("Booting selected iPhone")
    command(["xcrun", "simctl", "boot", device["udid"]], timeout=60)
    phase("Waiting for iPhone system migration and startup")
    # Earlier cold starts needed up to four minutes of system migration. Give
    # startup its own bounded budget, independent from app compilation.
    command(["xcrun", "simctl", "bootstatus", device["udid"], "-b"], timeout=600)
    phase("Reading compiled application identity")
    app = project / "build/ios/iphonesimulator/Runner.app"
    with (project / "build/ios/iphonesimulator/Runner.app/Info.plist").open("rb") as handle:
        identifier = plistlib.load(handle)["CFBundleIdentifier"]
    phase("Installing test application")
    # A hosted Intel Mac reached a completed boot but its first app install
    # exceeded 120 seconds. Keep installation bounded without repeating it.
    command(["xcrun", "simctl", "install", device["udid"], str(app)], timeout=300)
    print("Test application installed", flush=True)
    # Launch immediately. On a cold simulator, a separate get_app_container
    # request can stall before the test has had a chance to start.
    data_path = Path(device.get("dataPath") or
                     Path.home() / "Library/Developer/CoreSimulator/Devices" / device["udid"] / "data")
    containers = data_path / "Containers/Data/Application"
    report_directory = None
    phase("Launching installed fixture and waiting for its reports directory")
    log_path = DIAGNOSTICS / "simulator-fixture-console.txt"
    receipt = None
    with log_path.open("w", encoding="utf-8") as console:
        process = subprocess.Popen(["xcrun", "simctl", "launch", "--console-pty", device["udid"], identifier],
                                   stdout=console, stderr=subprocess.STDOUT, start_new_session=True)
        try:
            deadline = time.monotonic() + 300
            while time.monotonic() < deadline:
                if report_directory is None:
                    matches = list(containers.glob("*/Documents/watermeter-native-" + run_id))
                    if len(matches) > 1:
                        raise RuntimeError("Multiple report directories for this fixture run")
                    if matches:
                        report_directory = matches[0]
                        phase("Waiting for native assertions in the running fixture")
                        deadline = time.monotonic() + 180
                if report_directory is not None:
                    receipt_path = report_directory / "watermeter-native-check.json"
                    if receipt_path.is_file():
                        # The fixture atomically renames its completed receipt.
                        receipt = json.loads(receipt_path.read_text(encoding="utf-8"))
                        shutil.copy2(receipt_path, DIAGNOSTICS / receipt_path.name)
                        break
                if process.poll() is not None:
                    break
                time.sleep(2)
        finally:
            # Preserve the actual assertion/startup diagnostics even if the
            # hosted simulator's cleanup command becomes unresponsive.
            print(sanitize(log_path.read_text(errors="replace"))[-10000:], flush=True)
            try:
                subprocess.run(["xcrun", "simctl", "terminate", device["udid"], identifier],
                               stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=15)
            except subprocess.TimeoutExpired:
                print("Simulator cleanup timed out; assertion receipt remains authoritative", flush=True)
            try:
                process.wait(timeout=10)
            except subprocess.TimeoutExpired:
                os.killpg(process.pid, signal.SIGTERM)
                try:
                    process.wait(timeout=10)
                except subprocess.TimeoutExpired:
                    os.killpg(process.pid, signal.SIGKILL)
                    process.wait(timeout=10)
    if report_directory is None:
        annotation("error", "Fixture launch output", sanitize(log_path.read_text(errors="replace"))[-3000:])
        raise SystemExit("Installed fixture did not open its reports directory for this run")
    if (not isinstance(receipt, dict) or receipt.get("run_id") != run_id
            or receipt.get("passed") is not True or receipt.get("failures") != []
            or not isinstance(receipt.get("tests"), list) or len(receipt["tests"]) != 1):
        annotation("error", "Native fixture output", sanitize(log_path.read_text(errors="replace"))[-3000:])
        if receipt is not None:
            annotation("error", "Native assertion receipt", sanitize(json.dumps(receipt))[-4000:])
        raise SystemExit("Native integration assertions did not pass; no mobile release")
    screenshots = Path(os.environ["WM_SCREENSHOT_DIR"])
    screenshots.mkdir(parents=True, exist_ok=True)
    for name in ["demo-en", "demo-zh"]:
        image = report_directory / ("watermeter-" + name + ".png")
        if not image.is_file():
            raise SystemExit("Expected one rendered simulator screenshot: " + name)
        shutil.copy2(image, screenshots / (name + ".png"))
    print("::notice title=iPhone simulator assertions::" + json.dumps(receipt), flush=True)
    phase("Native assertions and both screenshots passed")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--project", required=True, type=Path)
    project = parser.parse_args().project.resolve()
    try:
        run(project)
    except (Exception, SystemExit) as error:
        detail = PHASE + ": " + type(error).__name__ + ": " + str(error)
        annotation("error", "iPhone simulator failed", detail)
        if DIAGNOSTICS is not None:
            (DIAGNOSTICS / "failure.txt").write_text(traceback.format_exc(), encoding="utf-8")
        raise SystemExit(1)
    finally:
        # Also stop the selected simulator when boot, install, or receipt fails.
        if DIAGNOSTICS is not None and (DIAGNOSTICS / "selected-device.json").exists():
            device = json.loads((DIAGNOSTICS / "selected-device.json").read_text())
            try:
                subprocess.run(["xcrun", "simctl", "shutdown", device["udid"]],
                               stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=60)
            except (OSError, subprocess.TimeoutExpired):
                annotation("warning", "Simulator cleanup", "Shutdown did not complete within its budget")
        if DIAGNOSTICS is not None:
            for path in DIAGNOSTICS.iterdir():
                if path.suffix in {".log", ".txt", ".json"}:
                    content = path.read_text(encoding="utf-8", errors="replace")
                    path.write_text(sanitize(content), encoding="utf-8")


if __name__ == "__main__":
    main()
