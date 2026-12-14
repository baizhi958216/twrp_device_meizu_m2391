#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
"""Test a host build of slot_profile.cpp using local, unmodified AVB image pairs."""
import argparse
from pathlib import Path
import subprocess
import tempfile


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("binary", type=Path)
    parser.add_argument("flyme127", type=Path)
    parser.add_argument("coloros39", type=Path)
    parser.add_argument("--lineage-20261212", type=Path)
    parser.add_argument("--props", type=Path, help="R39 directory with system/ and vendor/ roots")
    args = parser.parse_args()
    stock = "16 2026-10-01 2023-10-01 meizu20Pro"
    port = "17 2026-12-01 2023-10-01 m2391"
    cases = [(args.flyme127, stock), (args.coloros39, port)]
    if args.lineage_20261212:
        cases.append((args.lineage_20261212, port))

    def check(root, system, expected=None, mounts=(), status=None):
        result = subprocess.run([args.binary.resolve(), root, system, *mounts],
                                capture_output=True, text=True, timeout=5)
        if status is None:
            status = 0 if expected else 1
        if result.returncode != status or result.stdout.strip() != (expected or ""):
            raise RuntimeError(f"{root}, {system}: expected {status} {expected!r}, got {result}")

    with tempfile.TemporaryDirectory() as tmp:
        tmp = Path(tmp)
        first, second = tmp / "root.img", tmp / "system.img"
        sys, ven = tmp / "system", tmp / "vendor"
        roots = (sys, ven)
        (sys / "system").mkdir(parents=True)
        ven.mkdir()
        s = sys / "system/build.prop"
        v = ven / "build.prop"
        s.write_text("ro.build.version.release=17\nro.build.version.security_patch=2026-12-01\n")
        v.write_text("ro.product.vendor.device=m2391\nro.vendor.build.security_patch=2023-10-01\n")
        for folder, expected in cases:
            root, system = folder / "vbmeta.img", folder / "vbmeta_system.img"
            if folder == args.coloros39:
                check(root, system, status=2)
                if args.props:
                    check(root, system, port, (args.props / "system", args.props / "vendor"))
            else:
                check(root, system, expected)
            check(root, system, expected, roots)
            first.write_bytes(root.read_bytes().ljust(65536, b"\0"))
            second.write_bytes(system.read_bytes().ljust(65536, b"\0"))
            check(first, second, expected, roots)
            damaged = bytearray(system.read_bytes())
            damaged[256] ^= 1
            second.write_bytes(damaged)
            check(first, second, mounts=roots)
            second.write_bytes(damaged[:128])
            check(first, second, mounts=roots)
            for other, _ in cases:
                if folder != other:
                    check(root, other / "vbmeta_system.img", mounts=roots)
            print(folder, "OK")

        root = args.coloros39 / "vbmeta.img"
        system = args.coloros39 / "vbmeta_system.img"
        # Same signed metadata, different patch levels. No release digest lookup.
        s.write_text("# test OTA\nro.build.version.security_patch = 2028-02-29\r\n")
        v.write_text("ro.vendor.build.security_patch=2027-10-05\n")
        updated = "17 2028-02-29 2027-10-05 m2391"
        check(root, system, updated, roots)
        for extra in ("ro.build.version.release=16", "ro.build.version.security_patch=2027-02-01"):
            original = s.read_text()
            s.write_text(original + extra + "\n")
            check(root, system, mounts=roots)
            s.write_text(original)
        for bad in ("", "2027-02-29", "2028-13-01", "2028-04-31", "2028-01-01 extra",
                    "2027-01-01\nro.product.vendor.device=m2392"):
            v.write_text("ro.vendor.build.security_patch=" + bad)
            check(root, system, mounts=roots)
        v.unlink()
        check(root, system, mounts=roots)
        outside = tmp / "outside"
        outside.write_text("ro.vendor.build.security_patch=2027-10-05\n")
        v.symlink_to(outside)
        check(root, system, mounts=roots)
        v.unlink()
        (ven / "etc").mkdir()
        outside.rename(ven / "etc/build.prop")
        s.rename(sys / "build.prop")
        (sys / "system").rmdir()
        check(root, system, updated, roots)
        print("OTA, conflicting/missing/invalid values, symlinks and alternate layouts OK")


if __name__ == "__main__":
    main()
