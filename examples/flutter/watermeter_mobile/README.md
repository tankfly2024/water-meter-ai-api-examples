# WaterMeter Mobile — Android and iOS preview

[简体中文](README.zh-CN.md) · [Website](https://watermeterai.com/) · [Free API key](https://watermeterai.com/en/api-keys) · [API documentation](https://watermeterai.com/en/api-docs)

Take or choose a water meter photo, call the public WaterMeter AI API, compare the result with the original, and save a separate user-confirmed reading. One Flutter codebase targets Android and iOS. Current service capabilities include pointer and mechanical digit meters; LED recognition is not promised.

**Start on [watermeterai.com](https://watermeterai.com/). [Register for free](https://watermeterai.com/en/login?flow=register), sign in, and create an API key for free.** Ordinary free accounts receive **20 recognitions per day**, shared with the website and every API client. Unused calls do not roll over; paid, custom, and cooperation policies follow your account's actual quota. This app does not grant extra allowance.

This is a **testing preview**. Cloud compilation, mock transport tests, widget tests, and an iPhone simulator workflow are the build gates. Physical camera behavior, real-account production recognition, device permissions, HEIC handling, and compatibility with real phones require separate testing. Simulator/demo results are not recognition accuracy measurements. No phone SDK or simulator needs to be installed on the repository owner's PC to run the GitHub workflow.

## Downloads and use

Open [GitHub Releases](https://github.com/tankfly2024/water-meter-ai-api-examples/releases) and choose the newest **WaterMeter Mobile** prerelease:

- `watermeter-mobile-android-debug.apk`: Android testing APK with a debug signature, not a store release. Android may require permission to install from your chosen download source.
- `watermeter-mobile-ios-simulator.zip`: unsigned iPhone simulator `.app`, for a Mac with Xcode. **Not an IPA; it cannot be installed directly on an iPhone.** TestFlight/App Store and physical-device distribution require their own signing and account setup.
- `watermeter-mobile-source.zip`: complete generated native projects plus Dart source and dependency lockfiles, ready for a developer with the required build tools.
- `demo-en.png` and `demo-zh.png`: actual simulator screenshots of the clearly marked offline illustration and preset value, not live recognition.
- `SHA256SUMS-mobile.txt`: published file integrity checksums.

The default app language is English, with a Chinese toggle. Android and iOS both prefill the public demo key `wm_demo111111111` and connect to check its quota without uploading a photo. The key is shown as plain text and remains editable while a task is being checked. To use your own key, edit the field and press **Connect** after checking has stopped; connection does not clear the field. Choose a camera or gallery photo, inspect the preview, then press **Recognize water meter** to upload. The offline illustration demo uses a preset value and never calls the recognition API.

## Reading results in 0.3.0

Both mobile platforms read the V3.8 task result and the earlier API response used by existing servers. A complete reading preserves its leading zeros and decimal places. A partial reading such as `00123.4?` marks the seventh digit for review. If the service supplies a full candidate such as `00123.45`, the app labels it as an unconfirmed guess. Compare the photo before entering your own reading.

The result and your confirmation stay separate in saved readings. A barcode can still be available when the meter reading is unreadable. A service error has its own status. API availability depends on the server version.

## Quota, persistence, and privacy

The bundled demo account shares 200 recognitions per day across all users, with up to 2 submissions per minute and one active task. Its cloud records are shared, so use public sample photos. Personal keys are entered in plain text and stay in process memory while the app runs. Session files, source and logs exclude personal keys. Restarting restores the public demo default. Selected photos stay in the app’s private directory for history and restart recovery. Protect the device and its backups. Older records can display original photos only if those photos were saved.

Task IDs, image digests, AI results, manual readings, quality reasons, and completed history are stored in the application support directory without personal keys. The previous single-record format is migrated. The file is flushed before upload and replaced atomically; incomplete/corrupt records block new uploads until reviewed. Backups can include photos and records; this is not an encrypted secret store.

A saved task can be resumed with GET requests after the two-minute checking window or restart. Offline-service hints and the latest server-response time explain waiting; stopping local checks does not cancel the cloud task. An uncertain POST is never automatically repeated. Check website task history before explicitly clearing an uncertain local submission. Identical image bytes reuse the previous result. Quota refresh follows completed recognition. The server may return a historical cache result while inference is offline, and resource waiting may still be reported as `running`; a returned value is not proof of new inference.

Supported uploads are JPEG, PNG, and WEBP, up to 20 MB. The picker requests a resized, quality-adjusted image. HEIC/HEIF is converted locally to JPEG using the system decoder; unsupported systems show a specific message to retake or choose JPEG. No unit conversion is inferred. Failed/quality-rejected AI values remain empty; manual confirmation is stored separately.

## Build locally or in the cloud

This repository contains the reviewed app source and a native-project generation recipe. The [mobile GitHub workflow](../../../.github/workflows/mobile-preview.yml) installs a pinned Flutter revision **only on hosted runners**, generates Android/iOS shells, checks the Dart code, runs tests, builds Android, and runs the mocked workflow on an iPhone simulator. A `[mobile-preview]` marker in the authorized commit message enables a prerelease after both jobs pass. It does not call production recognition or require a service API key.

With Flutter already installed, generate a **new directory outside this source recipe**:

```bash
python3 tool/bootstrap.py --target /your/new/mobile-build
cd /your/new/mobile-build
flutter analyze
flutter test
flutter build apk --debug
# On a Mac with Xcode:
flutter build ios --simulator --debug
```

The downloadable full source ZIP already contains `android/` and `ios/`; extract it, run `flutter pub get`, then the same analyze/test/build commands. The compiler, Android SDK, or Xcode must exist somewhere; the cloud workflow keeps these large tools off the user's PC. No model is bundled.

## Version 0.2 behavior

- Manual input is tied to each photo. History keeps completed records, photos, AI/manual values and task IDs. This preview focuses on API entry, camera/gallery input and reading display.
- A conclusively finished task with failure or no accepted reading can be retried manually, possibly consuming another recognition. Unknown submissions remain blocked from automatic repeat upload; saved tasks resume with GET only. Quality reasons and capture guidance are retained.
- Queries continue while the app process is running and resume on foreground return. Completion notifications require permission requested by the user. Operating-system suspension or process termination can stop execution; reopen to recover saved tasks. Notification failures do not invalidate readings.
- Android startup retrieves camera results lost during activity destruction without uploading them. iOS has a Swift channel for local JPEG conversion and optional completion notifications. The cloud iPhone simulator smoke test exercises conversion with a PNG; this does not validate real-device HEIC decoding or camera permissions.
- Both platforms have the same public demo default. Optional `WATERMETER_DEMO_API_KEY` and `WATERMETER_DEMO_LABEL` build settings can override it, for example `flutter build ios --simulator --debug --dart-define-from-file=/private/mobile-demo.defines.json`. Never bundle a personal or administrator key. Automated tests disable automatic demo connection or use mock transport and do not contact the production API.
- Android debug packages use a `.preview` suffix and install beside the original app without deleting or reading its sandbox. Migration covers upgrades of the same package. Previously published 0.1 packages do not automatically include these source changes.

### Task waiting feedback (0.2.2)

The app shows confirmed queue, resource-wait, service-preparation and processing states. After 60 seconds it explains the wait without uploading again. Task age survives reopening; stale status becomes unknown. The two-minute query budget only stops checking, and the server keeps the task. Public messages do not include internal diagnostics.
