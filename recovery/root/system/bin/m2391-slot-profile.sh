#!/system/bin/sh
# SPDX-License-Identifier: Apache-2.0
set -efu
slot=$(getprop ro.boot.slot_suffix)
case "$slot" in _a|_b) ;; *) echo "Invalid boot slot" >&2; exit 1 ;; esac
root=/dev/block/by-name/vbmeta$slot
system=/dev/block/by-name/vbmeta_system$slot

# TWRP creates logical mappings in Process_Fstab, after init's post-fs.
# Only mount those existing boot-slot mappings, never create or unmap one.
mount_readonly() {
    block=/dev/block/mapper/$1$slot
    tries=0
    while [ ! -b "$block" ]; do
        tries=$((tries + 1))
        [ "$tries" -le 5 ] || { echo "Missing $block" >&2; return 1; }
        sleep 1
    done
    opts=ro,nodev,nosuid,noexec
    mount -t erofs -o "$opts" "$block" "$2" 2>/dev/null ||
        mount -t ext4 -o "$opts,noload" "$block" "$2"
}

cleanup() {
    if [ "$ven_mounted" = 1 ] && umount "$base/vendor"; then ven_mounted=0; fi
    if [ "$sys_mounted" = 1 ] && umount "$base/system"; then sys_mounted=0; fi
    [ "$ven_mounted$sys_mounted" = 00 ] || return 1
    rmdir "$base/vendor" "$base/system" "$base"
}

if profile=$(m2391-slot-profile "$root" "$system"); then
    source=avb
else
    # Only missing fields in an otherwise verified profile permit fallback.
    [ "$?" -eq 2 ] || exit 1
    if [ "${1:-}" != --mapped ]; then
        echo "m2391: waiting for boot-slot mappings to read build.prop" > /dev/kmsg
        exit 0
    fi
    source=build.prop
    base=/tmp/m2391-profile.$$
    mkdir -m 700 "$base"
    sys_mounted=0
    ven_mounted=0
    trap cleanup EXIT
    mkdir "$base/system" "$base/vendor"
    mount_readonly system "$base/system"
    sys_mounted=1
    mount_readonly vendor "$base/vendor"
    ven_mounted=1
    profile=$(m2391-slot-profile "$root" "$system" "$base/system" "$base/vendor")
    cleanup
    trap - EXIT
fi
set -- $profile
[ "$#" -eq 4 ]
case "$4" in meizu20Pro|m2391) ;; *) echo "Unsupported slot device" >&2; exit 1 ;; esac

apply_prop() {
    resetprop -n "$1" "$2"
    [ "$(getprop "$1")" = "$2" ]
}
apply_prop ro.build.version.release "$1"
apply_prop ro.build.version.release_or_codename "$1"
apply_prop ro.build.version.security_patch "$2"
apply_prop ro.vendor.build.security_patch "$3"
# Keep fastbootd, legacy recovery assertions and the vendor identity in sync.
apply_prop ro.product.device "$4"
apply_prop ro.build.product "$4"
apply_prop ro.product.vendor.device "$4"
echo "m2391: slot=$slot source=$source Android=$1 system_patch=$2 vendor_patch=$3 device=$4" > /dev/kmsg
setprop twrp.m2391.profile_ready 1
