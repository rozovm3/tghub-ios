#!/usr/bin/env python3
"""Turn bazel's unsigned device Telegram.ipa into an IPA AltStore can re-sign.

Telegram opens the App Group `group.<bundle id>` at launch and stops without it.
AltStore gives an app an App Group only when the group is declared in the signature
of the main executable, so the app is signed ad hoc here with exactly that entitlement
(and every nested framework or dylib ad hoc without entitlements). AltStore replaces
the ad-hoc signatures with the owner's free Personal Team signature on Windows and
rewrites `group.<bundle id>` to `group.<bundle id>.<team id>`.

Based on the reviewed Codex draft (scripts/s2-device-ipa on codex/s2-ios-validation).
`python3 ipa.py inspect <ipa> <bundle id>` checks an IPA without signing anything.
"""

import hashlib
import io
import json
import plistlib
import shutil
import stat
import struct
import subprocess
import sys
from pathlib import Path, PurePosixPath
from zipfile import ZIP_DEFLATED, ZIP_STORED, ZipFile

APP = "Payload/Telegram.app/"
APP_GROUP = "com.apple.security.application-groups"
SIZE_LIMIT = 6 * 1024**3
MACHO_MAGICS = {bytes.fromhex(x) for x in ("cffaedfe", "feedfacf", "cefaedfe", "feedface",
                                            "cafebabe", "bebafeca", "cafebabf", "bfbafeca")}


def require(condition, reason):
    if not condition:
        raise SystemExit(f"IPA check failed: {reason}")


def sha256(path):
    digest = hashlib.sha256()
    with Path(path).open("rb") as stream:
        for block in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(block)
    return digest.hexdigest()


def exact(stream, size):
    data = stream.read(size)
    require(len(data) == size, "unexpected end of file")
    return data


def signature_entitlements(stream, offset, size, file_size):
    """Entitlements from the XML slot of an ad-hoc signature, or None without a signature."""
    require(0 < offset <= file_size and 12 <= size <= min(8 * 1024**2, file_size - offset), "signature bounds")
    stream.seek(offset)
    blob = exact(stream, size)
    magic, length, count = struct.unpack_from(">3I", blob)
    require(magic == 0xFADE0CC0 and 0 < count <= 64 and length <= size, "signature superblob")
    claims = {}
    adhoc = False
    for index in range(count):
        slot, start = struct.unpack_from(">2I", blob, 12 + index * 8)
        kind, span = struct.unpack_from(">2I", blob, start)
        # codesign --sign - leaves an empty CMS wrapper (8 bytes, no certificate) in this slot;
        # anything longer would be a real signature.
        require(slot != 0x10000 or (kind == 0xFADE0B01 and span == 8), "CMS signature present: expected ad hoc only")
        if slot == 0:
            require(kind == 0xFADE0C02, "code directory")
            adhoc = bool(struct.unpack_from(">I", blob, start + 12)[0] & 2)
        elif slot == 5:
            require(kind == 0xFADE7171 and span <= 64 * 1024, "entitlements slot")
            claims = plistlib.loads(blob[start + 8:start + span])
    require(adhoc, "signature is not ad hoc")
    return claims


def inspect_macho(stream, size, main):
    magic = stream.read(4)
    require(magic == bytes.fromhex("cffaedfe"), "expected a thin arm64 Mach-O")
    cpu, subtype, kind, count, commands_size, _, _ = struct.unpack("<7I", exact(stream, 28))
    require(cpu == 0x0100000C, "expected arm64")
    require(kind == 2 if main else kind in (6, 8), "unexpected Mach-O file type")
    require(commands_size + 32 <= size, "load commands size")
    commands = exact(stream, commands_size)
    position = 0
    platforms = []
    signature = None
    for _ in range(count):
        command, span = struct.unpack_from("<2I", commands, position)
        require(8 <= span <= commands_size - position, "load command bounds")
        if command == 0x32:  # LC_BUILD_VERSION
            platforms.append(struct.unpack_from("<I", commands, position + 8)[0])
        elif command == 0x1D:  # LC_CODE_SIGNATURE
            signature = struct.unpack_from("<2I", commands, position + 8)
        elif command in (0x21, 0x2C):  # LC_ENCRYPTION_INFO(_64)
            require(struct.unpack_from("<I", commands, position + 16)[0] == 0, "encrypted Mach-O")
        position += span
    # platform 2 = iOS device (7 would be the simulator)
    require(platforms == [2], f"expected an iOS device binary, got platforms {platforms}")
    return None if signature is None else signature_entitlements(stream, *signature, size)


def entries(archive):
    result = {}
    total = 0
    for entry in archive.infolist():
        name = entry.filename
        path = PurePosixPath(name)
        require(not path.is_absolute() and ".." not in path.parts and "\\" not in name, f"unsafe path {name}")
        flat = name.rstrip("/")
        require(flat in ("Payload", APP.rstrip("/")) or name.startswith(APP), f"unexpected path {name}")
        require(not any(part in ("PlugIns", "Watch", "SC_Info") or part.endswith((".appex", ".mobileprovision"))
                        for part in path.parts), f"extension, watch app or profile in IPA: {name}")
        require(stat.S_IFMT(entry.external_attr >> 16) in (0, stat.S_IFDIR, stat.S_IFREG), f"link in IPA: {name}")
        require(entry.compress_type in (ZIP_STORED, ZIP_DEFLATED) and not entry.flag_bits & 1, "zip method")
        total += entry.file_size
        require(total <= SIZE_LIMIT, "unpacked size limit")
        result[flat] = entry
    return result, total


def inspect(path, bundle_id, signed):
    with ZipFile(path) as archive:
        listing, unpacked = entries(archive)
        info = plistlib.loads(archive.read(listing[APP + "Info.plist"]))
        require(info.get("CFBundleIdentifier") == bundle_id, f"bundle id {info.get('CFBundleIdentifier')}")
        require(info.get("CFBundleExecutable") == "Telegram", "executable name")
        require(info.get("CFBundleShortVersionString") == "13.5", "version")
        require(info.get("CFBundleSupportedPlatforms", ["iPhoneOS"]) == ["iPhoneOS"], "platform")
        main = APP + "Telegram"
        machos = []
        for name, entry in listing.items():
            if entry.is_dir():
                continue
            with archive.open(entry) as stream:
                magic = stream.read(4)
            if name != main and magic not in MACHO_MAGICS:
                continue
            require(((entry.external_attr >> 16) & 0o111) != 0, f"Mach-O without execute bit: {name}")
            with archive.open(entry) as stream:
                data = stream.read()
            claims = inspect_macho(io.BytesIO(data), len(data), name == main)
            if signed:
                expected = {APP_GROUP: [f"group.{bundle_id}"]} if name == main else {}
                require(claims == expected, f"entitlements of {name}: {claims}")
            machos.append(name)
        require(main in machos, "main executable missing")
        require(archive.testzip() is None, "zip CRC")
    return {"bytes": path.stat().st_size, "sha256": sha256(path), "bundle_id": bundle_id,
            "build": str(info.get("CFBundleVersion")), "minimum_os": info.get("MinimumOSVersion"),
            "unpacked_bytes": unpacked, "machos": len(machos),
            "app_group": f"group.{bundle_id}" if signed else None}


def codesign(*args):
    subprocess.run(["/usr/bin/codesign", *[str(a) for a in args]], check=True)


def package(unsigned, output, staging, bundle_id):
    raw = inspect(unsigned, bundle_id, signed=False)
    if staging.exists():
        shutil.rmtree(staging)
    staging.mkdir(parents=True)
    with ZipFile(unsigned) as archive:
        listing, _ = entries(archive)
        for name, entry in listing.items():
            target = staging / name
            if entry.is_dir():
                target.mkdir(parents=True, exist_ok=True)
                continue
            target.parent.mkdir(parents=True, exist_ok=True)
            with archive.open(entry) as source, target.open("xb") as destination:
                shutil.copyfileobj(source, destination, length=1024**2)
            target.chmod(((entry.external_attr >> 16) & 0o111) | 0o644)
    app = staging / APP.rstrip("/")
    nested = set()
    for path in app.rglob("*"):
        if path.is_file() and path != app / "Telegram":
            with path.open("rb") as stream:
                if stream.read(4) in MACHO_MAGICS:
                    framework = next((p for p in path.parents if p.suffix == ".framework"), None)
                    nested.add(framework if framework is not None and framework.stem == path.name else path)
    # Innermost first, the app last.
    for item in sorted(nested, key=lambda p: (-len(p.parts), str(p))):
        codesign("--force", "--sign", "-", "--timestamp=none", item)
    entitlements = staging.parent / "tghub-entitlements.plist"
    entitlements.write_bytes(plistlib.dumps({APP_GROUP: [f"group.{bundle_id}"]}))
    codesign("--force", "--sign", "-", "--timestamp=none", "--generate-entitlement-der",
             "--entitlements", entitlements, app)
    codesign("--verify", "--strict", "--deep", app)
    if output.exists():
        output.unlink()
    with ZipFile(output, "x", compression=ZIP_DEFLATED, compresslevel=6) as archive:
        for path in sorted(staging.rglob("*")):
            require(not path.is_symlink(), f"symlink in bundle: {path}")
            if path.is_file():
                archive.write(path, path.relative_to(staging).as_posix())
    shutil.rmtree(staging)
    result = inspect(output, bundle_id, signed=True)
    require(result["machos"] == raw["machos"], "packaging changed the set of binaries")
    result["unsigned_sha256"] = raw["sha256"]
    return result


if __name__ == "__main__":
    require(len(sys.argv) == 4 and sys.argv[1] == "inspect", "usage: ipa.py inspect <ipa> <bundle id>")
    print(json.dumps(inspect(Path(sys.argv[2]), sys.argv[3], signed=True), indent=2))
