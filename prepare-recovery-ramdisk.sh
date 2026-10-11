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

# The AOSP hook runs after these manifests were generated. Include the copies.
if [ -f "$RAMDISK/ramdisk-files.txt" ]; then
    (
        cd "$RAMDISK"
        find . | sed 's#^\./##' | sed '/lib\/modules\//d' > ramdisk-files.txt
        find . -type f ! -path './lib/modules/*' ! -name ramdisk-files.sha256sum \
            ! -name prop.default -print0 | xargs -0 sha256sum > ramdisk-files.sha256sum
    )
fi
