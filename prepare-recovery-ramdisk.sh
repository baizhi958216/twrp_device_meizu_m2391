#!/bin/bash
# SPDX-License-Identifier: Apache-2.0
set -euo pipefail
RAMDISK=${1:?Pass the TWRP recovery ramdisk directory}
DEST="$RAMDISK/system/lib64/recovery-bionic"
mkdir -p "$DEST"
for library in libc.so libdl.so libm.so ld-android.so; do
    test -s "$RAMDISK/system/lib64/$library"
    cp -p "$RAMDISK/system/lib64/$library" "$DEST/$library"
done
echo 'Preserved the TWRP bionic runtime against init_boot overlays.'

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
if ! cmp -s "$launcher" "$RAMDISK/system/bin/init"; then
    cp -p "$RAMDISK/system/bin/init" "$saved/init"
    cp --remove-destination "$launcher" "$RAMDISK/system/bin/init"
fi
test -s "$saved/init"

# The AOSP hook runs after these manifests were generated. Include the copies.
if [ -f "$RAMDISK/ramdisk-files.txt" ]; then
    (
        cd "$RAMDISK"
        find . | sed 's#^\./##' | sed '/lib\/modules\//d' > ramdisk-files.txt
        find . -type f ! -path './lib/modules/*' ! -name ramdisk-files.sha256sum \
            ! -name prop.default -print0 | xargs -0 sha256sum > ramdisk-files.sha256sum
    )
fi
