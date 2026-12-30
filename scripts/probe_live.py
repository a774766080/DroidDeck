#!/usr/bin/env python3
"""Ephemeral reference client for the 0B emulator probe."""
from __future__ import annotations

import mmap
import time
import re
import xml.etree.ElementTree as ET
import pathlib
import subprocess
import sys

import grpc
import grpc_tools


proto, work, discovery, auth, pid, adb = sys.argv[1:]
work = pathlib.Path(work)
out = work / "generated"
out.mkdir()
inc = pathlib.Path(proto).parent
google = pathlib.Path(grpc_tools.__file__).parent / "_proto"
subprocess.run(
    [sys.executable, "-m", "grpc_tools.protoc", f"-I{inc}", f"-I{google}",
     f"--python_out={out}", f"--grpc_python_out={out}", proto],
    check=True,
)
sys.path.insert(0, str(out))
import emulator_controller_pb2 as pb  # noqa: E402
import emulator_controller_pb2_grpc as rpc  # noqa: E402
from google.protobuf.empty_pb2 import Empty  # noqa: E402


def require(ok, message):
    if not ok:
        raise SystemExit(message)


def wait_for(check, label, seconds=10):
    until = time.monotonic() + seconds
    while time.monotonic() < until:
        result = check()
        if result:
            return result
        time.sleep(0.35)
    raise SystemExit(f"Timeout waiting for {label}")


def read_info():
    return dict(line.split("=", 1) for line in pathlib.Path(discovery).read_text().splitlines() if "=" in line)


info = read_info()
port = info["grpc.port"]
target = f"127.0.0.1:{port}"
serial = "emulator-" + info["port.serial"]
metadata = ()
if auth == "token":
    require(info.get("grpc.token"), "Token missing")
    metadata = (("authorization", "Bearer " + info["grpc.token"]),)


def verify_listener():
    listeners = subprocess.check_output(
        ["/usr/sbin/lsof", "-nP", "-a", "-p", pid, "-iTCP:" + port, "-sTCP:LISTEN", "-Fn"],
        text=True, timeout=5,
    ).splitlines()
    names = {line[1:] for line in listeners if line.startswith("n")}
    require(target in names and names <= {target, f"[::1]:{port}"}, "Unexpected gRPC listener")
    require(read_info()["avd.dir"] == info["avd.dir"], "Probe instance changed")


def shell(*args, ready=True):
    result = subprocess.run(
        [adb, "-s", serial, "shell", *args], timeout=15, capture_output=True, text=True,
    )
    if ready:
        require(result.returncode == 0, f"Device command failed ({args[0]})")
    return result.stdout.strip()


def boot_id():
    identity = shell("cat", "/proc/sys/kernel/random/boot_id")
    require(re.fullmatch(r"[0-9a-f-]{36}", identity), "Invalid guest boot ID")
    return identity


def connect():
    verify_listener()
    return grpc.insecure_channel(target, options=(("grpc.enable_http_proxy", 0),))


def test_auth(stub):
    if auth == "token":
        for label, headers in [("missing", ()), ("wrong", (("authorization", "Bearer invalid"),))]:
            try:
                stub.getStatus(Empty(), timeout=5, metadata=headers)
            except grpc.RpcError as error:
                if error.code() != grpc.StatusCode.UNAUTHENTICATED:
                    raise
            else:
                raise SystemExit(f"Server accepted {label} token")
        print("Auth PASS missing/wrong credentials rejected")
    status = stub.getStatus(Empty(), timeout=5, metadata=metadata)
    print(f"getStatus PASS version={status.version!r}")


def screenshot(stub):
    fmt = pb.ImageFormat(format=pb.ImageFormat.RGBA8888)

    def capture():
        try:
            image = stub.getScreenshot(fmt, timeout=5, metadata=metadata)
        except grpc.RpcError as error:
            if error.code() == grpc.StatusCode.FAILED_PRECONDITION:
                return None
            raise
        size = image.format.width * image.format.height * 4
        if not size:
            return None
        require(size == len(image.image), "Invalid inline RGBA frame length")
        return image

    return wait_for(capture, "non-empty inline frame", 20)


def key(stub, name):
    event = pb.KeyboardEvent(key=name, eventType=pb.KeyboardEvent.keypress)
    stub.sendKey(event, timeout=5, metadata=metadata)


def touch(stub, x, y, end_y=None):
    def send(pressure):
        event = pb.TouchEvent(touches=[pb.Touch(x=x, y=y, identifier=0, pressure=pressure)])
        stub.sendTouch(event, timeout=5, metadata=metadata)

    try:
        send(512)
        time.sleep(0.06)
        if end_y is not None:
            start = y
            for i in range(1, 17):
                y = start + (end_y - start) * i // 16
                send(512)
                time.sleep(0.02)
    finally:
        send(0)


def ui():
    shell("uiautomator", "dump", "/data/local/tmp/dd.xml")
    return ET.fromstring(shell("cat", "/data/local/tmp/dd.xml"))


def activity():
    line = next((x for x in shell("dumpsys", "activity", "activities").splitlines()
                 if "mResumedActivity:" in x), "")
    return line


def check_frames(stub, image):
    width, height = image.format.width, image.format.height
    size = width * height * 4
    print(f"inline PASS {width}x{height}, {size} bytes")
    path = work / "frame.rgba"
    path.write_bytes(bytes(size))
    fmt = pb.ImageFormat(format=pb.ImageFormat.RGBA8888, transport=pb.ImageTransport(
        channel=pb.ImageTransport.MMAP, handle=path.as_uri()))
    with path.open("r+b") as frame, mmap.mmap(frame.fileno(), 0, access=mmap.ACCESS_READ) as mapped:
        stream = stub.streamScreenshot(fmt, timeout=25, metadata=metadata)
        try:
            def pixels():
                for response in stream:
                    if not response.format.width or not response.format.height:
                        continue
                    require(not response.image and response.format.width * response.format.height * 4 == size,
                            "Invalid MMAP transport or size")
                    data = mapped[:]
                    if data != bytes(size):
                        return data
                raise SystemExit("MMAP stream ended without pixels")

            before = pixels()
            key(stub, "GoHome")
            wait_for(lambda: "launcher" in activity().lower(), "launcher after GoHome")
            for _ in range(100):
                current = pixels()
                if current != before:
                    break
            require(current != before, "MMAP pixels did not change")
        finally:
            stream.cancel()
    print("MMAP PASS non-empty pixels, page change, cancel; GoHome PASS")


def settings():
    shell("am", "start", "-W", "-a", "android.settings.SETTINGS")
    wait_for(lambda: "com.android.settings/" in activity(), "Settings")


def input_test(stub, width, height):
    settings()
    first = ui()
    def titles(tree):
        return [n.get("text") for n in tree.iter("node") if n.get("text")]

    touch(stub, width // 2, height * 3 // 4, height // 4)
    second = ui()
    require(titles(second) and titles(first) != titles(second), "Settings did not scroll")
    print("Swipe PASS Settings rows changed")
    search = next((n for n in second.iter("node") if "search" in n.get("resource-id", "")
                   and n.get("clickable") == "true"), None)
    if search is None:
        print("Search unavailable", [n.get("resource-id") for n in second.iter("node") if n.get("clickable") == "true"][:5])
        raise SystemExit("Missing search button")
    x1, y1, x2, y2 = map(int, re.findall(r"\d+", search.get("bounds")))
    touch(stub, (x1+x2)//2, (y1+y2)//2)

    def text_field():
        return next((n.get("text") for n in ui().iter("node") if n.get("class") == "android.widget.EditText"), None)

    require(text_field() is not None, "Search did not open")
    stub.sendKey(pb.KeyboardEvent(text="Aa"), timeout=5, metadata=metadata)
    require(text_field() == "Aa", "Unexpected ASCII input")
    print("Tap and ASCII PASS")
    sample = " 你好🙂"
    stub.setClipboard(pb.ClipData(text=sample), timeout=5, metadata=metadata)
    time.sleep(0.5)
    matches = stub.getClipboard(Empty(), timeout=5, metadata=metadata).text == sample
    shell("input", "keyevent", "279")
    pasted = text_field() == "Aa" + sample
    print(f"Clipboard roundtrip={matches} guest paste={pasted}")
    require(matches and pasted, "Clipboard or guest paste mismatch")
    return text_field


def display_test(stub):
    # Only use the unary API for an intentionally undersized region. The
    # streaming API does not promise a defined failure code for this case.
    path = work / "small.rgba"
    path.write_bytes(bytes(4096))
    fmt = pb.ImageFormat(format=pb.ImageFormat.RGBA8888, transport=pb.ImageTransport(
        channel=pb.ImageTransport.MMAP, handle=path.as_uri()))
    try:
        tiny = stub.getScreenshot(fmt, timeout=5, metadata=metadata)
    except grpc.RpcError as error:
        if error.code() != grpc.StatusCode.FAILED_PRECONDITION:
            raise
        print("Small MMAP rejected with FAILED_PRECONDITION")
    else:
        print(f"Small MMAP returned {tiny.format.width}x{tiny.format.height}, file={path.stat().st_size}, inline={len(tiny.image)}")

    shell("settings", "put", "system", "accelerometer_rotation", "1")
    for angle in [90, 0]:
        model = pb.PhysicalModelValue(target=pb.PhysicalModelValue.ROTATION,
            value=pb.ParameterValue(data=[0.0, 0.0, angle]), interpolation=pb.PhysicalModelValue.STEP)
        stub.setPhysicalModel(model, timeout=5, metadata=metadata)
        time.sleep(1.5)
        result = screenshot(stub).format
        require(result.rotation.rotation == angle // 90 and (result.width > result.height) == bool(angle), "Unexpected rotation")
        print(f"rotation request={angle}, returned={result.rotation.rotation}, size={result.width}x{result.height}")

    for state in ["OFF", "ON"]:
        key(stub, "Power")
        wait_for(lambda: f"Display Power: state={state}" in shell("dumpsys", "power"), state)
        if state == "OFF":
            time.sleep(0.4)
            try:
                result = stub.getScreenshot(pb.ImageFormat(format=pb.ImageFormat.RGBA8888),
                                            timeout=5, metadata=metadata).format
                print(f"Screen off returned {result.width}x{result.height}")
            except grpc.RpcError as error:
                if error.code() != grpc.StatusCode.FAILED_PRECONDITION:
                    raise
                print("Screen off returned FAILED_PRECONDITION")
    screenshot(stub)
    print("Sleep/wake PASS")


def run():
    with connect() as channel:
        stub = rpc.EmulatorControllerStub(channel)
        test_auth(stub)
        wait_for(lambda: shell("getprop", "sys.boot_completed", ready=False) == "1", "Android boot", 120)
        require(shell("getprop", "ro.kernel.qemu.avd_name") == info["avd.id"], "Unexpected ADB target")
        original = boot_id()
        print("Android boot PASS")
        shell("input", "keyevent", "82")
        settings()
        image = screenshot(stub)
        check_frames(stub, image)
        field = input_test(stub, image.format.width, image.format.height)
        expected = field()
    with connect() as channel:
        stub = rpc.EmulatorControllerStub(channel)
        stub.getStatus(Empty(), timeout=5, metadata=metadata)
        require(original == boot_id() and expected and field() == expected, "State lost on reconnect")
        screenshot(stub)
        print("Reconnect PASS same process, guest boot ID and search text")
        display_test(stub)


try:
    run()
except grpc.RpcError as error:
    # grpc-message may echo the complete bearer credential.
    raise SystemExit("RPC failed: " + error.code().name) from None
