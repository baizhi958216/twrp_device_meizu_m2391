#!/system/bin/sh
# SPDX-License-Identifier: Apache-2.0
# On kalama 6.18 the charger is served by msm/adsp/charger_pd over GLINK.
set -eu
case "$(uname -r)" in 6.18.*) ;; *) exit 0 ;; esac
cat /sys/class/power_supply/battery/capacity >/dev/null 2>&1 && exit 0
exec > /tmp/m2391-battery.log 2>&1

slot=$(getprop ro.boot.slot_suffix)
case "$slot" in _a|_b) ;; *) echo 'Invalid boot slot'; exit 1 ;; esac
base=/tmp/m2391-battery
mkdir -p "$base/vendor" "$base/lib64"
umask 077

# Both the vendor mapper and the DSP firmware come from the running slot.
# Release the vendor mapping before servicing requests so sideload can remap it.
n=0
while [ ! -b "/dev/block/mapper/vendor$slot" ] || [ ! -r /firmware/image/adsp.mdt ]; do
    n=$((n + 1)); [ "$n" -le 60 ] || { echo 'Slot firmware or vendor unavailable'; exit 1; }
    sleep 1
done
mount -t erofs -o ro "/dev/block/mapper/vendor$slot" "$base/vendor"
trap 'umount "$base/vendor"' EXIT
cp "$base/vendor/bin/pd-mapper" "$base/pd-mapper"
chmod 0700 "$base/pd-mapper"
for lib in libjson libqmi_cci libqmi_common_so libqmi_encdec libqmi_csi; do
    cp "$base/vendor/lib64/$lib.so" "$base/lib64/"
done
umount "$base/vendor"
trap - EXIT

for dsp in /sys/class/remoteproc/remoteproc*; do
    [ "$(cat "$dsp/name")" = adsp ] || continue
    case "$(cat "$dsp/state")" in
        offline)
            mkdir -p /lib/firmware
            for f in /firmware/image/adsp.mdt /firmware/image/adsp.b[0-9][0-9] \
                     /firmware/image/adsp_dtb.mdt /firmware/image/adsp_dtb.b[0-9][0-9]; do
                dst="/lib/firmware/${f##*/}"
                cp "$f" "$dst.new"
                chcon u:object_r:m2391_adsp_firmware:s0 "$dst.new"
                mv -f "$dst.new" "$dst"
            done
            echo start > "$dsp/state"
            ;;
        running) ;;
        *) echo 'ADSP unavailable'; exit 1 ;;
    esac
    export LD_LIBRARY_PATH="/system/lib64/recovery-bionic:/vendor/lib64:/system/lib64:$base/lib64"
    exec "$base/pd-mapper"
done
echo 'ADSP remote processor missing'
exit 1
