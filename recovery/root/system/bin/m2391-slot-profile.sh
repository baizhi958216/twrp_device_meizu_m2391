#!/system/bin/sh
# SPDX-License-Identifier: Apache-2.0
set -eu
slot=$(getprop ro.boot.slot_suffix)
case "$slot" in _a|_b) ;; *) echo "Invalid boot slot" >&2; exit 1 ;; esac
profile=$(m2391-slot-profile "/dev/block/by-name/vbmeta$slot" "/dev/block/by-name/vbmeta_system$slot")
set -- $profile
[ "$#" -eq 4 ]

apply_prop() {
    resetprop -n "$1" "$2"
    [ "$(getprop "$1")" = "$2" ]
}
apply_prop ro.build.version.release "$1"
apply_prop ro.build.version.release_or_codename "$1"
apply_prop ro.build.version.security_patch "$2"
apply_prop ro.vendor.build.security_patch "$3"
apply_prop ro.product.device "$4"
echo "m2391: slot=$slot Android=$1 system_patch=$2 vendor_patch=$3 device=$4" > /dev/kmsg
setprop twrp.m2391.profile_ready 1
