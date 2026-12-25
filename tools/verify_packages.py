"""Check the signed device executables in the actual IPA and DEB before upload."""
from launch_images import LAUNCH, PHONE, PAD
import plistlib
import struct
import subprocess
import sys
import tempfile
import zipfile
from pathlib import Path

ARMV7 = 12
ARM64 = 0x0100000C
IDENTIFIER = "com.minhtridotnet.tubie"
ORIGINAL = "com.samcejko.tubie"


def slices(binary):
    if binary[:4] != bytes.fromhex("cafebabe"):
        yield binary
        return
    count, = struct.unpack_from(">I", binary, 4)
    assert count in (1, 2)
    for i in range(count):
        cpu, subtype, offset, length, alignment = struct.unpack_from(">5I", binary, 8 + 20 * i)
        assert offset + length <= len(binary)
        thin = binary[offset:offset + length]
        assert struct.unpack_from("<I", thin, 4)[0] == cpu
        yield thin


def inspect(binary, modern, ipa, ldid, temp):
    expected = {ARM64: 14 << 16} if modern else {ARMV7: 5 << 16, ARM64: 7 << 16}
    for thin in slices(binary):
        magic, cpu, subtype, filetype, count, length = struct.unpack_from("<6I", thin)
        assert filetype == 2 and magic == (0xFEEDFACF if cpu == ARM64 else 0xFEEDFACE)
        if cpu == ARMV7:
            assert subtype & 0xFFFFFF == 9
        offset = 32 if cpu == ARM64 else 28
        end = offset + length
        version = None
        signed = False
        for _ in range(count):
            cmd, size = struct.unpack_from("<II", thin, offset)
            assert size >= 8 and offset + size <= end
            if cmd == 0x25:
                version, = struct.unpack_from("<I", thin, offset + 8)
            elif cmd == 0x32:
                platform, version = struct.unpack_from("<II", thin, offset + 8)
                assert platform == 2
            elif cmd == 0x1D:
                start, length = struct.unpack_from("<II", thin, offset + 8)
                signed = length > 0 and start + length <= len(thin)
            elif cmd in (0xC, 0x80000018, 0x8000001F, 0x80000023):
                name_offset, = struct.unpack_from("<I", thin, offset + 8)
                name = thin[offset + name_offset:offset + size].split(b"\0", 1)[0]
                assert name.startswith((b"/System/Library/", b"/usr/lib/")), name
                if cpu == ARMV7:
                    assert b"CFNetwork.framework" not in name
            offset += size
        assert offset == end and signed
        assert version == expected.pop(cpu), (cpu, version)
        path = temp / "slice"
        path.write_bytes(thin)
        entitlements = plistlib.loads(subprocess.check_output([ldid, "-e", str(path)]))
        assert entitlements["application-identifier"] == IDENTIFIER
        assert IDENTIFIER in entitlements["keychain-access-groups"]
        if modern:
            assert entitlements["com.apple.private.security.container-required"] == IDENTIFIER
            if ipa:
                assert not entitlements.get("get-task-allow")
    assert not expected, expected


def verify(ipa, deb, modern, ldid):
    with tempfile.TemporaryDirectory() as work:
        temp = Path(work)
        subprocess.run(["dpkg-deb", "-x", str(deb), work], check=True)
        app = temp / ("var/jb/Applications/Tubie.app" if modern else "Applications/Tubie.app")
        with zipfile.ZipFile(ipa) as archive:
            assert archive.testzip() is None
            prefix = "Payload/Tubie.app/"
            info = plistlib.loads(archive.read(prefix + "Info.plist"))
            assert info == plistlib.loads((app / "Info.plist").read_bytes())
            assert info["CFBundleIdentifier"] == IDENTIFIER and info["CFBundleExecutable"] == "Tubie"
            assert info["MinimumOSVersion"] == ("14.0" if modern else "5.0")
            assert info["UIRequiredDeviceCapabilities"] == (["arm64"] if modern else ["armv7"])
            if modern:
                assert "UILaunchScreen" in info and not any(n.startswith(prefix + "Default") for n in archive.namelist())
            else:
                assert info["UILaunchImages~iphone"] == PHONE and info["UILaunchImages~ipad"] == PAD
                for name, size in LAUNCH.items():
                    png = archive.read(prefix + name)
                    assert png[:8] == b"\x89PNG\r\n\x1a\n" and struct.unpack(">II", png[16:24]) == size
                    assert png == (app / name).read_bytes()
            inspect(archive.read(prefix + "Tubie"), modern, True, ldid, temp)
        inspect((app / "Tubie").read_bytes(), modern, False, ldid, temp)
        def field(name):
            return subprocess.check_output(["dpkg-deb", "-f", str(deb), name], text=True).strip()
        assert field("Architecture") == ("iphoneos-arm64" if modern else "iphoneos-arm")
        assert field("Depends") == ("firmware (>= 15.0)" if modern else "firmware (>= 5.0), firmware (<< 15.0)")
        assert field("Version") == info["CFBundleVersion"] == info["CFBundleShortVersionString"]
        assert field("Package") == IDENTIFIER
        for name in ("Conflicts", "Replaces", "Provides"):
            assert ORIGINAL in field(name)
        print("Verified", ipa.name, deb.name)


if __name__ == "__main__":
    directory = Path("packages")
    ipa, = directory.glob("*.ipa")
    deb, = directory.glob("*.deb")
    verify(ipa, deb, sys.argv[1] == "rootless", sys.argv[2])
