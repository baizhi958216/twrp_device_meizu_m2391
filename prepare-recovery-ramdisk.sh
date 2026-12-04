#!/bin/bash
# SPDX-License-Identifier: Apache-2.0
set -euo pipefail
RAMDISK=${1:?Pass the OrangeFox recovery ramdisk directory}
INIT_BINARY=${2:?Pass the original recovery second-stage init executable}
# Preserve recovery files also supplied by the stock and community
# vendor_boot/init_boot ramdisks. Retain symlinks (including toybox applets).
saved="$RAMDISK/m2391-runtime"
mkdir -p "$saved/bin" "$saved/lib64"
for name in linker64 e2fsck defrag.f2fs dump.f2fs fsck.f2fs resize.f2fs \
            getevent getprop setprop start stop modprobe snapuserd; do
    file="$RAMDISK/system/bin/$name"
    if [[ -e "$file" || -L "$file" ]]; then cp -aP --remove-destination "$file" "$saved/bin/"; fi
done
for name in ld-android.so libc.so libdl.so libm.so libbase.so libc++.so liblog.so \
            libext2_blkid.so libext2_com_err.so libext2_e2p.so libext2_quota.so \
            libext2_uuid.so libext2fs.so libsparse.so libz.so; do
    file="$RAMDISK/system/lib64/$name"
    if [[ -e "$file" || -L "$file" ]]; then cp -aP --remove-destination "$file" "$saved/lib64/"; fi
done
# The slot's first-stage init invokes /system/bin/init after module loading.
# A static launcher can restore these files even if the linker was overwritten.
launcher="$RAMDISK/system/bin/m2391-restore-runtime"
cp -p "$INIT_BINARY" "$saved/init"
cp --remove-destination "$launcher" "$RAMDISK/system/bin/init"
