# Third-party components in local builds

## DroidDeck application bundle

DroidDeck uses Apple frameworks including AppKit, CoreGraphics, CryptoKit,
Foundation, SwiftUI and Network. The repository excludes the Runtime binaries.

When a prepared Runtime is available, `scripts/build-app.sh` copies the trimmed
Google Android Emulator for arm64 (headless QEMU, helpers, libraries, resources
and notices) and ADB into `Contents/Resources/Runtime`. The build can also
prepare this Runtime from a locally installed SDK. Without those components,
the app uses an external Android SDK. The build does not include Android system
images or a custom ramdisk.

## Android SDK components

See the notices in the source SDK and the emulator's bundled `NOTICE.txt`.
System images are discovered locally or downloaded separately from Google's
repository. Review the applicable component terms before distributing a build.
The local audit checks packaging and signatures only.

## Release verification

Use `scripts/release-audit --app dist/DroidDeck.app` for a local package or
`make audit-app` for the installed app. The audit checks the bundle identity,
architecture, signature and file permissions. It flags common SDK directories
outside the expected layout and system images. When Runtime is present it also
checks required binaries, QEMU and ADB signatures and the hypervisor entitlement.
