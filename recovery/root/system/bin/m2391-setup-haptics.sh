#!/system/bin/sh
# SPDX-License-Identifier: Apache-2.0
# Read the running slot's module; never install a module from another firmware.
exec > /tmp/m2391-haptics.log 2>&1
set -eu
base=/tmp/m2391-haptics
mkdir -p "$base/vendor" "$base/vendor_dlkm"
cleanup() {
    umount "$base/vendor" 2>/dev/null || true
    umount "$base/vendor_dlkm" 2>/dev/null || true
}
trap cleanup EXIT
setprop m2391.haptics.status starting
fail() { echo "$*"; setprop m2391.haptics.status unavailable; exit 1; }
wait_for_motor() {
    n=0
    while [ ! -w /sys/class/meizu/motor/set_mback ] ||
          ! grep -q 'ram_num = 20' /sys/class/meizu/motor/ram_num 2>/dev/null; do
        n=$((n + 1))
        [ "$n" -le 20 ] || fail "AW8697 probe/waveform initialization timed out"
        sleep 1
    done
    touch /tmp/m2391-haptics-ready
    setprop m2391.haptics.status ready
}
if [ -d /sys/module/haptic_hv ] && grep -q 'ram_num = 20' /sys/class/meizu/motor/ram_num 2>/dev/null; then
    wait_for_motor
    exit 0
fi
slot=$(getprop ro.boot.slot_suffix)
case "$slot" in _a|_b) ;; *) fail "Invalid slot suffix" ;; esac
n=0
while [ ! -b "/dev/block/mapper/vendor_dlkm$slot" ] || [ ! -b "/dev/block/mapper/vendor$slot" ]; do
    n=$((n + 1))
    [ "$n" -le 60 ] || fail "Logical partitions unavailable"
    sleep 1
done
mount -t erofs -o ro "/dev/block/mapper/vendor$slot" "$base/vendor" || fail "vendor mount failed"
# Stage and label only Awinic waveforms before the driver's first request.
mkdir -p /lib/firmware
[ -f "$base/vendor/firmware/aw_170hz.bin" ] || fail "Missing Awinic waveform"
for src in "$base/vendor"/firmware/aw_*.bin; do
    dst="/lib/firmware/${src##*/}"
    cp "$src" "$dst" || fail "Cannot stage ${src##*/}"
    chcon u:object_r:m2391_haptics_firmware:s0 "$dst" || fail "Cannot label ${src##*/}"
done
if [ -d /sys/module/haptic_hv ]; then
    if [ -w /sys/class/meizu/motor/ram_update ]; then
        echo 1 > /sys/class/meizu/motor/ram_update || fail "Cannot request waveform reload"
    fi
    wait_for_motor
    exit 0
fi
mount -t erofs -o ro "/dev/block/mapper/vendor_dlkm$slot" "$base/vendor_dlkm" || fail "vendor_dlkm mount failed"
src="$base/vendor_dlkm/lib/modules/haptic_hv.ko"
hash=$(sha256sum "$src"); hash=${hash%% *}
expected=
case "$hash" in
    39c255a1f5198216f1a8a3b9a0be1033ecbc98994abcce5b1a03b93f2debdee5)
        offset=102272
        expected=45538e54fa9be05e8e4a31a5820514e1e74d8ecb96fa6094d9990f5340459fbe
        ;;
    # Flyme 12.6 update.zip: disassembly verified; hardware test still pending.
    460973591880841f57038e457a81c9a42970890846b78a46c0115374f5e2ac5c)
        offset=102256
        expected=563b7469b854b19a7b179173a3ab1b664a3c4588751b626a3bb6296cb55a4123
        ;;
    *) # Community kernels provide a native module for the current slot.
        [ "$(getprop ro.product.device)" = m2391 ] || fail "Unreviewed Flyme module: $hash"
        ;;
esac
echo "Current-slot module SHA-256: $hash"
cp "$src" "$base/haptic_hv.ko"
# .init.text + 0x1c: b.eq skip_init -> b normal_init (+0x38).
# Both complete input and output hashes are required; no generic byte scanning.
if [ -n "$expected" ]; then
    printf '\016\000\000\024' | dd of="$base/haptic_hv.ko" bs=1 seek="$offset" conv=notrunc 2>/dev/null
    actual=$(sha256sum "$base/haptic_hv.ko"); actual=${actual%% *}
    [ "$actual" = "$expected" ] || fail "Patched module hash mismatch"
fi
cleanup
insmod "$base/haptic_hv.ko" || fail "Module load failed (kernel ABI checks retained)"
wait_for_motor
