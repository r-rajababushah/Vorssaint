# Vorssaint Link (Android Companion)

Companion Android application (`com.maclink.android`) for **Android Link** and **USB Tethering** in Vorssaint.

## Capabilities

- **Android Link** (`MacLinkClient`, `MacLinkBackgroundService`, `MacLinkNotificationService`, `MacLinkAccessibilityService`, `ScreenShareService`, `QrScannerActivity`, `MacLinkTileService`):
  - Discovery (`_maclink._tcp`), QR pairing, and persistent encrypted/local network sync with your Mac.
  - Notification forwarding and inline replies.
  - Clipboard sync and share-sheet/direct file transfers.
  - Screen mirroring via `MediaProjection` (`ScreenShareService`) and remote input via Accessibility (`MacLinkAccessibilityService`).
  - Quick Settings tile (`Vorssaint Link`) and boot auto-start (`BootReceiver`).
- **USB Tethering Proxy** (`UsbTetherProxyService`):
  - Runs an in-app HTTP/SOCKS forwarder over ADB USB when carrier RNDIS tethering is restricted (`127.0.0.1:8767` on macOS).

## Requirements

- Android Studio (AGP `8.7.2`, Kotlin `2.0.21`) or Gradle + JDK 17
- Android SDK Platform `35` (`compileSdk = 35`, `targetSdk = 35`, `minSdk = 26`)

## Building

Do **not** commit `local.properties` or `.gradle/` (already ignored in the repository `.gitignore`).

1. Set your Android SDK location via environment variable or a local untracked `AndroidApp/local.properties`:

   ```properties
   sdk.dir=/path/to/Android/sdk
   ```

2. Open `AndroidApp/` in Android Studio or build an APK with Gradle:

   ```sh
   cd AndroidApp
   gradle assembleDebug
   ```

   Install onto a connected device with ADB:

   ```sh
   adb install -r app/build/outputs/apk/debug/app-debug.apk
   ```
