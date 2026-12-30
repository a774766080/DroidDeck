"""Create a disposable, permission-free base APK and split for the API 25 probe.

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
strings = ["hasCode", "android", "http://schemas.android.com/apk/res/android",
           "manifest", "package", "com.droiddeck.probe", "application", "split", "config.test"]


def node(kind, body):
    return chunk(kind, words(1, none), body)


def element(name, attributes, children=b""):
    extension = words(none, name) + struct.pack("<6H", 20, 20, len(attributes), 0, 0, 0)
    return node(0x102, extension + b"".join(attributes)) + children + node(0x103, words(none, name))


app = element(6, [words(2, 0, none, 0x12000008, 0)])  # hasCode = false
args = ["-keystore", str(key), "-storepass", "disposable"]
subprocess.run(["keytool", "-genkeypair", *args, "-alias", "probe", "-keyalg", "RSA",
                "-keysize", "2048", "-validity", "2", "-dname", "CN=DroidDeck Probe"], check=True)
for destination in (apk, work / "split.apk"):
    attrs = [words(none, 4, 5, 0x03000008, 5)]
    if destination != apk:
        attrs.append(words(none, 7, 8, 0x03000008, 8))  # split="config.test"
    manifest = element(3, attrs, app)
    xml = chunk(3, b"", string_pool(strings) + chunk(0x180, b"", words(0x0101000C))
                + node(0x100, words(1, 2)) + manifest + node(0x101, words(1, 2)))
    with zipfile.ZipFile(destination, "x") as archive:
        archive.writestr("AndroidManifest.xml", xml)
    subprocess.run(["jarsigner", *args, str(destination), "probe"], check=True)
key.unlink()
