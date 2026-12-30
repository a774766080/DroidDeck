"""Create a disposable, permission-free base APK and split for the ARM64 probes.

The SDK used for DroidDeck has no build-tools. Encode only the binary XML
chunks for <manifest package="..."><application android:hasCode="false"/>
and sign the ZIP using an ephemeral local JDK key. No guest code or resources.
"""
import pathlib
import struct
import subprocess
import sys
import zipfile

work = pathlib.Path(sys.argv[1])
apk = work / "probe.apk"
key = work / "probe.p12"


def words(*args):
    return struct.pack("<" + "I" * len(args), *args)


def chunk(kind, header, body):
    return struct.pack("<HHI", kind, len(header) + 8, len(header) + len(body) + 8) + header + body


def string_pool(strings):
    offsets = []
    data = bytearray()
    for text in strings:
        offsets.append(len(data))
        data += struct.pack("<H", len(text)) + text.encode("utf-16le") + b"\0\0"
    data += b"\0" * (-len(data) % 4)
    return chunk(1, words(len(strings), 0, 0, 28 + len(strings) * 4, 0), words(*offsets) + data)


none = 0xFFFFFFFF
strings = ["hasCode", "minSdkVersion", "targetSdkVersion", "android", "http://schemas.android.com/apk/res/android",
           "manifest", "package", "com.droiddeck.probe", "application", "split", "config.test", "uses-sdk"]


def node(kind, body):
    return chunk(kind, words(1, none), body)


def element(name, attributes, children=b""):
    extension = words(none, name) + struct.pack("<6H", 20, 20, len(attributes), 0, 0, 0)
    return node(0x102, extension + b"".join(attributes)) + children + node(0x103, words(none, name))


# Android 15 requires target SDK >= 24. Keep this resource-free fixture
# compatible with API 25 guests and JDK v1 signing.
sdk = element(11, [words(4, 1, none, 0x10000008, 24), words(4, 2, none, 0x10000008, 24)])
app = element(8, [words(4, 0, none, 0x12000008, 0)])  # hasCode = false
args = ["-keystore", str(key), "-storepass", "disposable"]
subprocess.run(["keytool", "-genkeypair", *args, "-alias", "probe", "-keyalg", "RSA",
                "-keysize", "2048", "-validity", "2", "-dname", "CN=DroidDeck Probe"], check=True)
for destination in (apk, work / "split.apk"):
    attrs = [words(none, 6, 7, 0x03000008, 7)]
    if destination != apk:
        attrs.append(words(none, 9, 10, 0x03000008, 10))  # split="config.test"
    manifest = element(5, attrs, sdk + app)
    xml = chunk(3, b"", string_pool(strings) + chunk(0x180, b"", words(0x0101000C, 0x0101020C, 0x01010270))
                + node(0x100, words(3, 4)) + manifest + node(0x101, words(3, 4)))
    with zipfile.ZipFile(destination, "x") as archive:
        archive.writestr("AndroidManifest.xml", xml)
    subprocess.run(["jarsigner", *args, str(destination), "probe"], check=True)
key.unlink()
