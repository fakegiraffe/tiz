#!/usr/bin/env bash

# Collect the unprivileged Linux interfaces Tiz could use for an integrated
# Intel Xe GPU. The report contains sensor values and DRM counters only; it
# does not collect environment variables, command lines, or user file contents.

set -u
set -o pipefail
shopt -s nullglob

output_path=$(mktemp /tmp/tiz-intel-gpu-diagnostics.XXXXXX.txt) || {
    printf 'Unable to create the diagnostic report in /tmp.\n' >&2
    exit 1
}

read_field() {
    local path=$1
    local value

    [[ -e $path ]] || return 0
    if [[ ! -r $path ]]; then
        printf '%s=<unreadable>\n' "$path"
        return 0
    fi
    if ! value=$(head -c 512 -- "$path" 2>/dev/null | tr '\n' ' '); then
        value='<read failed>'
    fi
    printf '%s=%s\n' "$path" "$value"
}

read_matching_fields() {
    local path

    for path in "$@"; do
        read_field "$path"
    done
}

collect_rapl_snapshot() {
    local label=$1
    local name_file
    local zone

    printf '== RAPL %s ==\n' "$label"
    printf 'timestamp_ns=%s\n' "$(date +%s%N 2>/dev/null || date +%s)"
    while IFS= read -r name_file; do
        zone=${name_file%/name}
        printf '\n-- %s --\n' "$zone"
        read_matching_fields \
            "$zone/name" \
            "$zone/energy_uj" \
            "$zone/max_energy_range_uj" \
            "$zone/power_uw"
    done < <(
        find /sys/devices/virtual/powercap -type f -name name -print 2>/dev/null | sort
    )
    printf '\n'
}

collect_hwmon() {
    local hwmon
    local device

    printf '== HWMON ==\n'
    for hwmon in /sys/class/hwmon/hwmon*; do
        [[ -d $hwmon ]] || continue
        device=$(readlink -f "$hwmon/device" 2>/dev/null || true)
        printf '\n-- %s device=%s --\n' "$hwmon" "${device:-unavailable}"
        read_matching_fields \
            "$hwmon/name" \
            "$hwmon"/temp*_label \
            "$hwmon"/temp*_input \
            "$hwmon"/temp*_crit \
            "$hwmon"/power*_label \
            "$hwmon"/power*_input \
            "$hwmon"/power*_average \
            "$hwmon"/energy*_label \
            "$hwmon"/energy*_input
    done
    printf '\n'
}

collect_thermal_zones() {
    local zone

    printf '== THERMAL ZONES ==\n'
    for zone in /sys/class/thermal/thermal_zone*; do
        [[ -d $zone ]] || continue
        read_matching_fields "$zone/type" "$zone/temp"
    done
    printf '\n'
}

collect_intel_cards() {
    local card
    local device_root
    local driver
    local uevent
    local vendor
    local path
    local found=0

    printf '== INTEL XE DRM CARDS ==\n'
    for card in /sys/class/drm/card[0-9]*; do
        [[ -r $card/device/vendor && -r $card/device/uevent ]] || continue
        vendor=$(tr -d '[:space:]' < "$card/device/vendor" 2>/dev/null)
        uevent=$card/device/uevent
        [[ ${vendor,,} == 0x8086 ]] || continue
        grep -qx 'DRIVER=xe' "$uevent" 2>/dev/null || continue

        found=1
        device_root=$(readlink -f "$card/device" 2>/dev/null || true)
        driver=$(readlink -f "$card/device/driver" 2>/dev/null || true)
        printf '\n-- %s --\n' "$card"
        printf 'device_root=%s\n' "${device_root:-unavailable}"
        printf 'driver=%s\n' "${driver:-unavailable}"
        read_matching_fields \
            "$card/device/vendor" \
            "$card/device/device" \
            "$card/device/subsystem_vendor" \
            "$card/device/subsystem_device"

        printf '\nInteresting readable device fields:\n'
        [[ -n ${device_root:-} ]] || continue
        while IFS= read -r path; do
            read_field "$path"
        done < <(
            find "$device_root" -maxdepth 7 -type f -readable \
                \( -name '*mem*' -o -name '*temp*' -o -name '*power*' \
                   -o -name '*energy*' -o -name '*freq*' \
                   -o -name '*residency*' \) -print 2>/dev/null | sort
        )
    done

    if (( found == 0 )); then
        printf 'No Intel DRM card bound to the xe driver was found.\n'
    fi
    printf '\n'
}

collect_drm_fdinfo() {
    local fdinfo
    local pid
    local fd
    local found=0

    printf '== ACCESSIBLE XE DRM FDINFO ==\n'
    for fdinfo in /proc/[0-9]*/fdinfo/[0-9]*; do
        [[ -r $fdinfo ]] || continue
        grep -qE '^drm-driver:[[:space:]]*xe[[:space:]]*$' "$fdinfo" 2>/dev/null || continue
        found=1
        pid=${fdinfo#/proc/}
        pid=${pid%%/*}
        fd=${fdinfo##*/}
        printf '\n-- pid=%s fd=%s --\n' "$pid" "$fd"
        grep -E \
            '^(drm-driver|drm-pdev|drm-client-id|drm-memory-|drm-engine-|drm-cycles-|drm-total-cycles-|drm-maxfreq-)' \
            "$fdinfo" 2>/dev/null || true
    done

    if (( found == 0 )); then
        printf 'No readable Xe DRM fdinfo counters were found.\n'
    fi
    printf '\n'
}

{
    printf 'Tiz Intel GPU diagnostic report\n'
    printf 'generated=%s\n' "$(date --iso-8601=seconds 2>/dev/null || date)"
    printf 'kernel=%s\n' "$(uname -srmo 2>/dev/null || uname -a)"
    printf 'tiz_binary=%s\n' "$(command -v tiz 2>/dev/null || printf 'not found')"
    printf '\n'

    if command -v lspci >/dev/null 2>&1; then
        printf '== PCI DISPLAY DEVICES ==\n'
        lspci -nnk 2>/dev/null | awk '
            /^[[:xdigit:]]+:[[:xdigit:]]+\.[[:xdigit:]].*(VGA|3D|Display)/ {
                show=1
                print
                next
            }
            show && /^\t/ {
                print
                next
            }
            { show=0 }
        '
        printf '\n'
    fi

    collect_intel_cards
    collect_hwmon
    collect_thermal_zones
    collect_rapl_snapshot 'SNAPSHOT 1'
    sleep 1
    collect_rapl_snapshot 'SNAPSHOT 2'
    collect_drm_fdinfo

    if command -v sensors >/dev/null 2>&1; then
        printf '== LM-SENSORS ==\n'
        sensors 2>&1 || true
        printf '\n'
    fi
} > "$output_path" 2>&1

printf 'Diagnostic report written to: %s\n' "$output_path"
printf 'Run this while a GPU-using application is open, then send that file.\n'
