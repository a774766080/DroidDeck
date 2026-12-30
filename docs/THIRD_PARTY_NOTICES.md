# Third-party and redistribution notice

## DroidDeck application bundle

The application bundle built by `scripts/build-app.sh` contains the DroidDeck
executable and its generated icon. It does not bundle an Android SDK, Android
Emulator binary, ADB, system image, or Root Ramdisk.

The executable uses Apple system frameworks supplied by macOS, including
AppKit, CoreGraphics, Foundation, SwiftUI, and Network.

## Android SDK components

The Android SDK, emulator, platform-tools, and system images are discovered
from the user's local SDK installation. They remain subject to the Android SDK
license terms and are not redistributed by this project. The installed SDK
path and component versions are recorded by the compatibility probe when a
release is validated.

## Release verification

Run `make audit-app` after building. The audit rejects an app bundle that
contains SDK directories or world-writable payload files and verifies the
bundle identifier, executable architecture, and code signature.
