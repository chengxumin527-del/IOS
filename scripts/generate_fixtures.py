#!/usr/bin/env python3
"""Build tiny APK and IPA fixtures and raw DEFLATE vectors for the parser tests."""

import io
import plistlib
import os
import struct
import zipfile
import zlib
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
FIXTURES = ROOT / "Packages" / "APKParsing" / "Tests" / "APKParsingTests" / "Fixtures"
SAMPLES = ROOT / "Samples"


def u16(value):
    return struct.pack("<H", value & 0xFFFF)


def u32(value):
    return struct.pack("<I", value & 0xFFFFFFFF)


def encode_utf8_string(text):
    raw = text.encode("utf-8")
    utf16_len = len(text)

    def enc(length):
        if length > 0x7F:
            return bytes([(length >> 8) | 0x80, length & 0xFF])
        return bytes([length])

    return enc(utf16_len) + enc(len(raw)) + raw + b"\x00"


def string_pool(strings):
    encoded = [encode_utf8_string(item) for item in strings]
    offsets = []
    blob = b""
    for item in encoded:
        offsets.append(len(blob))
        blob += item
    header_size = 28
    offset_bytes = b"".join(u32(item) for item in offsets)
    strings_start = header_size + len(offset_bytes)
    body = (
        u32(len(strings))
        + u32(0)
        + u32(1 << 8)
        + u32(strings_start)
        + u32(0)
        + offset_bytes
        + blob
    )
    chunk = u16(0x0001) + u16(header_size) + u32(0) + body
    if len(chunk) % 4:
        chunk += b"\x00" * (4 - (len(chunk) % 4))
    return u16(0x0001) + u16(header_size) + u32(len(chunk)) + chunk[8:]


def xml_document(pool, nodes):
    inner = pool + b"".join(nodes)
    chunk = u16(0x0003) + u16(8) + u32(8 + len(inner)) + inner
    return chunk


def start_ns(prefix, uri):
    size = 24
    return u16(0x0100) + u16(16) + u32(size) + u32(1) + u32(0xFFFFFFFF) + u32(prefix) + u32(uri)


def end_ns(prefix, uri):
    size = 24
    return u16(0x0101) + u16(16) + u32(size) + u32(1) + u32(0xFFFFFFFF) + u32(prefix) + u32(uri)


def end_element(namespace, name):
    size = 24
    return u16(0x0103) + u16(16) + u32(size) + u32(1) + u32(0xFFFFFFFF) + u32(namespace) + u32(name)


def start_element(namespace, name, attributes):
    """attributes: (ns, name, raw, type, data)"""
    body = b""
    for attr_ns, attr_name, raw, value_type, data in attributes:
        packed = 8 | (value_type << 24)
        body += u32(attr_ns) + u32(attr_name) + u32(raw) + u32(packed) + u32(data)
    attribute_start = 36
    extension = (
        u32(namespace)
        + u32(name)
        + u16(attribute_start)
        + u16(20)
        + u16(len(attributes))
        + u16(0)
        + u16(0)
        + u16(0)
    )
    payload = extension + body
    size = 16 + len(payload)
    return u16(0x0102) + u16(16) + u32(size) + u32(1) + u32(0xFFFFFFFF) + payload


def string_attr(namespace, name, string_index):
    return (namespace, name, string_index, 0x03, string_index)


def int_attr(namespace, name, value):
    return (namespace, name, 0xFFFFFFFF, 0x10, value)


def bool_attr(namespace, name, value):
    return (namespace, name, 0xFFFFFFFF, 0x12, 0xFFFFFFFF if value else 0)


def ref_attr(namespace, name, resource_id):
    return (namespace, name, 0xFFFFFFFF, 0x01, resource_id)


class Pool:
    def __init__(self):
        self.strings = []
        self.index = {}

    def add(self, text):
        if text not in self.index:
            self.index[text] = len(self.strings)
            self.strings.append(text)
        return self.index[text]

    def build(self):
        return string_pool(self.strings)


def manifest_xml():
    pool = Pool()
    android = pool.add("android")
    uri = pool.add("http://schemas.android.com/apk/res/android")
    manifest = pool.add("manifest")
    package = pool.add("package")
    package_name = pool.add("com.example.sample")
    version_code = pool.add("versionCode")
    version_name = pool.add("versionName")
    version_text = pool.add("1.2.3")
    uses_sdk = pool.add("uses-sdk")
    min_sdk = pool.add("minSdkVersion")
    target_sdk = pool.add("targetSdkVersion")
    uses_permission = pool.add("uses-permission")
    name = pool.add("name")
    internet = pool.add("android.permission.INTERNET")
    camera = pool.add("android.permission.CAMERA")
    application = pool.add("application")
    label = pool.add("label")
    icon = pool.add("icon")
    activity = pool.add("activity")
    main_activity = pool.add(".MainActivity")
    exported = pool.add("exported")
    intent_filter = pool.add("intent-filter")
    action = pool.add("action")
    main_action = pool.add("android.intent.action.MAIN")
    category = pool.add("category")
    launcher = pool.add("android.intent.category.LAUNCHER")
    service = pool.add("service")
    sync = pool.add(".SyncService")
    receiver = pool.add("receiver")
    boot = pool.add(".BootReceiver")
    provider = pool.add("provider")
    demo_provider = pool.add(".DemoProvider")
    authorities = pool.add("authorities")
    authority = pool.add("com.example.sample.provider")
    none = 0xFFFFFFFF
    nodes = [
        start_ns(android, uri),
        start_element(none, manifest, [
            string_attr(none, package, package_name),
            int_attr(uri, version_code, 4),
            string_attr(uri, version_name, version_text),
        ]),
        start_element(none, uses_sdk, [
            int_attr(uri, min_sdk, 24),
            int_attr(uri, target_sdk, 34),
        ]),
        end_element(none, uses_sdk),
        start_element(none, uses_permission, [string_attr(uri, name, internet)]),
        end_element(none, uses_permission),
        start_element(none, uses_permission, [string_attr(uri, name, camera)]),
        end_element(none, uses_permission),
        start_element(none, application, [
            ref_attr(uri, label, 0x7F010000),
            ref_attr(uri, icon, 0x7F020000),
        ]),
        start_element(none, activity, [
            string_attr(uri, name, main_activity),
            bool_attr(uri, exported, True),
        ]),
        start_element(none, intent_filter, []),
        start_element(none, action, [string_attr(uri, name, main_action)]),
        end_element(none, action),
        start_element(none, category, [string_attr(uri, name, launcher)]),
        end_element(none, category),
        end_element(none, intent_filter),
        end_element(none, activity),
        start_element(none, service, [string_attr(uri, name, sync)]),
        end_element(none, service),
        start_element(none, receiver, [string_attr(uri, name, boot)]),
        end_element(none, receiver),
        start_element(none, provider, [
            string_attr(uri, name, demo_provider),
            string_attr(uri, authorities, authority),
        ]),
        end_element(none, provider),
        end_element(none, application),
        end_element(none, manifest),
        end_ns(android, uri),
    ]
    return xml_document(pool.build(), nodes)


def layout_xml():
    pool = Pool()
    android = pool.add("android")
    uri = pool.add("http://schemas.android.com/apk/res/android")
    linear = pool.add("LinearLayout")
    orientation = pool.add("orientation")
    layout_width = pool.add("layout_width")
    layout_height = pool.add("layout_height")
    text_view = pool.add("TextView")
    text = pool.add("text")
    button = pool.add("Button")
    go = pool.add("Go")
    none = 0xFFFFFFFF
    nodes = [
        start_ns(android, uri),
        start_element(none, linear, [
            int_attr(uri, orientation, 1),
            int_attr(uri, layout_width, 0xFFFFFFFF),
            int_attr(uri, layout_height, 0xFFFFFFFF),
        ]),
        start_element(none, text_view, [
            ref_attr(uri, text, 0x7F010001),
            int_attr(uri, layout_width, 0xFFFFFFFE),
            int_attr(uri, layout_height, 0xFFFFFFFE),
        ]),
        end_element(none, text_view),
        start_element(none, button, [
            string_attr(uri, text, go),
            int_attr(uri, layout_width, 0xFFFFFFFE),
            int_attr(uri, layout_height, 0xFFFFFFFE),
        ]),
        end_element(none, button),
        end_element(none, linear),
        end_ns(android, uri),
    ]
    return xml_document(pool.build(), nodes)


def simple_entry(key_index, data_type, data):
    return u16(8) + u16(0) + u32(key_index) + u16(8) + bytes([0, data_type]) + u32(data)


def config_default():
    size = 36
    return u32(size) + b"\x00" * (size - 4)


def type_chunk(type_id, entries):
    config = config_default()
    prefix = 20 + len(config)
    offsets = []
    data = b""
    for entry in entries:
        if entry is None:
            offsets.append(0xFFFFFFFF)
        else:
            offsets.append(len(data))
            data += entry
    offset_bytes = b"".join(u32(item) for item in offsets)
    entries_start = prefix + len(offset_bytes)
    body = bytes([type_id, 0]) + u16(0) + u32(len(entries)) + u32(entries_start) + config + offset_bytes + data
    size = 8 + len(body)
    return u16(0x0201) + u16(prefix) + u32(size) + body


def type_spec(type_id, count):
    flags = b"".join(u32(0) for _ in range(count))
    body = bytes([type_id, 0]) + u16(0) + u32(count) + flags
    header_size = 16
    size = header_size + len(flags)
    return u16(0x0202) + u16(header_size) + u32(size) + body


def package_chunk(package_id, name, type_pool, key_pool, rest):
    header_size = 288
    name_utf16 = name.encode("utf-16le")[:256]
    name_fixed = name_utf16 + b"\x00" * (256 - len(name_utf16))
    type_off = header_size
    key_off = header_size + len(type_pool)
    inner = type_pool + key_pool + rest
    size = header_size + len(inner)
    head = u16(0x0200) + u16(header_size) + u32(size)
    head += u32(package_id)
    head += name_fixed
    head += u32(type_off)
    head += u32(3)
    head += u32(key_off)
    head += u32(4)
    head += u32(0)
    assert len(head) == 288, len(head)
    return head + inner


def resource_table():
    global_pool = string_pool([
        "res/layout/activity_main.xml",
        "res/mipmap-hdpi/ic_launcher.png",
        "Sample",
        "Hello APK",
    ])
    type_pool = string_pool(["string", "mipmap", "layout"])
    key_pool = string_pool(["app_name", "hello", "ic_launcher", "activity_main"])
    rest = b"".join([
        type_spec(1, 2),
        type_chunk(1, [simple_entry(0, 3, 2), simple_entry(1, 3, 3)]),
        type_spec(2, 1),
        type_chunk(2, [simple_entry(2, 3, 1)]),
        type_spec(3, 1),
        type_chunk(3, [simple_entry(3, 3, 0)]),
    ])
    package = package_chunk(0x7F, "com.example.sample", type_pool, key_pool, rest)
    inner = global_pool + package
    return u16(0x0002) + u16(12) + u32(12 + len(inner)) + u32(1) + inner


def tiny_png():
    # 8x8 opaque green square.
    raw = b""
    for _ in range(8):
        raw += b"\x00" + (b"\x22\xc5\x5e\xff" * 8)

    def chunk(tag, data):
        return struct.pack(">I", len(data)) + tag + data + struct.pack(">I", zlib.crc32(tag + data) & 0xFFFFFFFF)

    ihdr = struct.pack(">IIBBBBB", 8, 8, 8, 6, 0, 0, 0)
    return b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", ihdr) + chunk(b"IDAT", zlib.compress(raw)) + chunk(b"IEND", b"")


def elf_aarch64():
    return b"\x7fELF" + bytes([2, 1, 1, 0]) + b"\x00" * 8 + struct.pack("<HHI", 3, 183, 1) + b"\x00" * 32


def dex_stub():
    return b"dex\n035\x00" + b"\x00" * 32


def write_apk(path):
    path.parent.mkdir(parents=True, exist_ok=True)
    buffer = io.BytesIO()
    with zipfile.ZipFile(buffer, "w") as archive:
        def add(name, data, compress):
            info = zipfile.ZipInfo(name)
            info.date_time = (2026, 1, 1, 0, 0, 0)
            info.compress_type = compress
            info.external_attr = 0
            archive.writestr(info, data)

        add("AndroidManifest.xml", manifest_xml(), zipfile.ZIP_DEFLATED)
        add("resources.arsc", resource_table(), zipfile.ZIP_STORED)
        add("res/layout/activity_main.xml", layout_xml(), zipfile.ZIP_DEFLATED)
        add("res/mipmap-hdpi/ic_launcher.png", tiny_png(), zipfile.ZIP_STORED)
        add("lib/arm64-v8a/libdemo.so", elf_aarch64(), zipfile.ZIP_DEFLATED)
        add("classes.dex", dex_stub(), zipfile.ZIP_DEFLATED)
        add("assets/readme.txt", b"hello from assets", zipfile.ZIP_DEFLATED)
        add("assets/stored.txt", b"stored-entry", zipfile.ZIP_STORED)
    path.write_bytes(buffer.getvalue())


def write_encrypted(path):
    buffer = io.BytesIO()
    with zipfile.ZipFile(buffer, "w", compression=zipfile.ZIP_STORED) as archive:
        archive.writestr("secret.txt", b"TOP-SECRET-PLAINTEXT")
    data = bytearray(buffer.getvalue())

    def set_flag(signature, flag_offset):
        start = 0
        while True:
            found = data.find(signature, start)
            if found < 0:
                break
            flags = int.from_bytes(data[found + flag_offset:found + flag_offset + 2], "little")
            flags |= 1
            data[found + flag_offset:found + flag_offset + 2] = flags.to_bytes(2, "little")
            start = found + 4

    set_flag(b"PK\x03\x04", 6)
    set_flag(b"PK\x01\x02", 8)
    path.write_bytes(data)


def write_deflate_vectors(directory):
    directory.mkdir(parents=True, exist_ok=True)
    cases = {
        "empty": b"",
        "hello": b"hello",
        "repeat": b"apk-analyzer " * 4000,
        "binary": bytes(range(256)) * 20,
        "zeros": b"\x00" * 10000,
    }
    for name, raw in cases.items():
        compressor = zlib.compressobj(level=9, wbits=-15)
        compressed = compressor.compress(raw) + compressor.flush()
        (directory / f"{name}.bin").write_bytes(raw)
        (directory / f"{name}.deflate").write_bytes(compressed)


DEMO_INFO_PLIST = {
    "CFBundleDisplayName": "演示 Demo",
    "CFBundleName": "Demo",
    "CFBundleIdentifier": "com.example.demo",
    "CFBundleShortVersionString": "2.3.4",
    "CFBundleVersion": "42",
    "CFBundleExecutable": "Demo",
    "MinimumOSVersion": "15.0",
    "UIDeviceFamily": [1, 2],
    "NSCameraUsageDescription": "用于拍照 <测试> & 说明",
    "NSMicrophoneUsageDescription": "用于录音",
    "NSLocationWhenInUseUsageDescription": "用于定位",
    "CFBundleURLTypes": [
        {"CFBundleURLName": "com.example.demo", "CFBundleURLSchemes": ["demo", "demo-share"]},
        {"CFBundleURLSchemes": ["demo"]},
    ],
}


def write_ipa(path, fmt):
    """Minimal IPA: Payload/Demo.app/Info.plist plus one framework and one app extension."""
    path.parent.mkdir(parents=True, exist_ok=True)
    extension_plist = {
        "CFBundleIdentifier": "com.example.demo.widget",
        "CFBundleShortVersionString": "2.3.4",
    }
    buffer = io.BytesIO()
    with zipfile.ZipFile(buffer, "w") as archive:
        def add(name, data, compress=zipfile.ZIP_DEFLATED):
            info = zipfile.ZipInfo(name)
            info.date_time = (2026, 1, 1, 0, 0, 0)
            info.compress_type = compress
            archive.writestr(info, data)

        add("Payload/", b"")
        add("Payload/Demo.app/", b"")
        add("Payload/Demo.app/Info.plist", plistlib.dumps(DEMO_INFO_PLIST, fmt=fmt))
        add("Payload/Demo.app/Demo", b"\xcf\xfa\xed\xfe" + b"\x00" * 16, zipfile.ZIP_STORED)
        add("Payload/Demo.app/Frameworks/DemoKit.framework/DemoKit", b"framework")
        add("Payload/Demo.app/PlugIns/DemoWidget.appex/Info.plist", plistlib.dumps(extension_plist, fmt=fmt))
        add("Payload/Demo.app/PlugIns/DemoWidget.appex/DemoWidget", b"appex")
    path.write_bytes(buffer.getvalue())


def main():
    FIXTURES.mkdir(parents=True, exist_ok=True)
    write_deflate_vectors(FIXTURES / "deflate")
    write_apk(FIXTURES / "sample.apk")
    write_apk(SAMPLES / "sample.apk")
    write_encrypted(FIXTURES / "encrypted.zip")
    write_ipa(FIXTURES / "demo-xml.ipa", plistlib.FMT_XML)
    write_ipa(FIXTURES / "demo-binary.ipa", plistlib.FMT_BINARY)
    print("fixtures ready", FIXTURES)


if __name__ == "__main__":
    main()
