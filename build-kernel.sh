#!/usr/bin/env bash
#
# SPDX-FileCopyrightText: Paranoid Android
# SPDX-License-Identifier: Apache-2.0
#
# Builds kernel/oneplus/sm8550 for benz and lays it out as the AOSPA kernel
# prebuilt directory (device/oneplus/benz-kernel, see device/qcom/common/dlkm).
#
# Usage: build-kernel.sh [config|kernel|modules|dtbs|package|all]
#        JOBS=<n>  KBUILD_WORK=<dir>

set -euo pipefail

DEVICE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TOP="$(cd "$DEVICE_DIR/../../.." && pwd)"
WORK="${KBUILD_WORK:-$(dirname "$TOP")/benz-kernel-build}"
JOBS="${JOBS:-16}"
SRC="$TOP/kernel/oneplus/sm8550"
EXT="$TOP/kernel/oneplus/sm8550-modules"
OUT="$WORK/out"
STAGE="$WORK/stage"
HOSTBIN="$WORK/hostbin"
DEST="$TOP/device/oneplus/benz-kernel"
CLANG="$TOP/prebuilts/clang/host/linux-x86/${CLANG_VERSION:-clang-r584948}"

export PATH="$HOSTBIN:$CLANG/bin:$PATH"
export LD_LIBRARY_PATH="$CLANG/lib"
export KBUILD_BUILD_USER=nobody KBUILD_BUILD_HOST=android-build

FLAGS=(ARCH=arm64 LLVM=1 LLVM_IAS=1 CC=clang LD=ld.lld
    CROSS_COMPILE=aarch64-linux-gnu- CLANG_TRIPLE=aarch64-linux-gnu-
    HOSTCC=gcc HOSTCXX=g++ HOSTLD=ld
    CONFIG_OPLUS_DEVICE_DTBS=y CONFIG_BENZ_DTB=y
    TARGET_BOARD_PLATFORM=crow DTC_EXT="$HOSTBIN/dtc")

# Keep in sync with the order used by the upstream (Lineage) BoardConfig.
EXT_MODULES=(
    qcom/opensource/mmrm-driver
    qcom/opensource/mm-drivers/hw_fence
    qcom/opensource/mm-drivers/msm_ext_display
    qcom/opensource/mm-drivers/sync_fence
    qcom/opensource/audio-kernel
    qcom/opensource/camera-kernel
    qcom/opensource/dataipa/drivers/platform/msm
    qcom/opensource/datarmnet/core
    qcom/opensource/datarmnet-ext/aps
    qcom/opensource/datarmnet-ext/offload
    qcom/opensource/datarmnet-ext/shs
    qcom/opensource/datarmnet-ext/perf
    qcom/opensource/datarmnet-ext/perf_tether
    qcom/opensource/datarmnet-ext/sch
    qcom/opensource/datarmnet-ext/wlan
    qcom/opensource/securemsm-kernel
    qcom/opensource/display-drivers/msm
    qcom/opensource/eva-kernel
    qcom/opensource/video-driver
    qcom/opensource/graphics-kernel
    qcom/opensource/wlan/platform
    qcom/opensource/wlan/qcacld-3.0/.qca6750
    qcom/opensource/bt-kernel
    nxp/opensource/driver
)

kmake() { make -j"$JOBS" -C "$SRC" O="$OUT" "${FLAGS[@]}" "$@"; }

do_config() {
    mkdir -p "$OUT"
    local cfg="$SRC/arch/arm64/configs"
    cp "$cfg/gki_defconfig" "$OUT/.config"
    kmake olddefconfig
    for frag in vendor/kalama_GKI.config vendor/oplus/kalama_GKI.config vendor/debugfs.config; do
        (cd "$OUT" && "$SRC/scripts/kconfig/merge_config.sh" -m -O "$OUT" "$OUT/.config" "$cfg/$frag")
        kmake olddefconfig
    done
}

do_kernel() {
    kmake Image dtbs
    kmake modules
    rm -rf "$STAGE"
    kmake INSTALL_MOD_PATH="$STAGE" INSTALL_MOD_STRIP=1 modules_install
}

do_modules() {
    local rel m
    rel="$(realpath --relative-to="$SRC" "$EXT")"
    for m in "${EXT_MODULES[@]}"; do
        echo "=== EXT MODULE $m"
        local args=(-j"$JOBS" -C "$EXT/$m" M="$rel/$m" KERNEL_SRC="$SRC"
            OUT_DIR="$OUT" O="$OUT" "${FLAGS[@]}")
        make "${args[@]}"
        make "${args[@]}" INSTALL_MOD_PATH="$STAGE" INSTALL_MOD_STRIP=1 \
            KERNEL_UAPI_HEADERS_DIR="$OUT" modules_install
    done
}

do_dtbs() {
    local dts="$OUT/arch/arm64/boot/dts/vendor" d="$WORK/dtb"
    rm -rf "$d"; mkdir -p "$d/base" "$d/techpack" "$d/out"
    kmake dtbs
    (cd "$dts" && find . -name '*.dtb' -o -name '*.dtbo' | cpio -pdm --quiet "$d/techpack")
    find "$d/techpack" -mindepth 2 -maxdepth 2 \( -name '*.dtb' -o -name '*.dtbo' \) \
        -exec mv -t "$d/base" {} +
    python3 "$WORK/tools/dtbtool/merge_dtbs.py" --base "$d/base" --techpack "$d/techpack" --out "$d/out"
}

# list_modules <file...>: module file names, one per line
list_modules() { cat "$@" | tr -s ' \t' '\n' | sed '/^$/d' | awk '!s[$0]++'; }

# install_modules <dest> <include list> : copy modules, fail on any missing one
install_modules() {
    local dest="$1" list="$2" missing=0 m p
    mkdir -p "$dest"
    while read -r m; do
        p="$(find "$STAGE/lib/modules" -type f -name "$m" | head -1)"
        if [ -z "$p" ]; then echo "MISSING MODULE: $m" >&2; missing=1; continue; fi
        cp "$p" "$dest/"
    done < "$list"
    return $missing
}

do_package() {
    local new="$WORK/package" t="$WORK/lists"
    rm -rf "$new" "$t"; mkdir -p "$new/dtbs" "$t"

    cp "$OUT/arch/arm64/boot/Image" "$OUT/System.map" "$OUT/Module.symvers" "$new/"
    find "$WORK/dtb/out" -name '*.dtb' -exec cp -t "$new/dtbs" {} +
    python3 "$TOP/system/libufdt/utils/src/mkdtboimg.py" create "$new/dtbs/dtbo.img" \
        --page_size=4096 $(find "$WORK/dtb/out" -name '*.dtbo' | sort)

    # system_dlkm
    list_modules "$DEVICE_DIR/modules.include.system_dlkm" > "$t/system"
    install_modules "$new/system_dlkm" "$t/system"
    list_modules "$DEVICE_DIR/modules.load.system_dlkm" > "$new/system_dlkm/modules.load"

    # AOSPA copies system_dlkm as is, so it needs its own depmod output.
    local rel dm="$WORK/depmod"
    rel="$(cat "$OUT/include/config/kernel.release")"
    rm -rf "$dm"; mkdir -p "$dm/lib/modules/$rel"
    cp "$new/system_dlkm/"*.ko "$dm/lib/modules/$rel/"
    depmod -b "$dm" "$rel"
    cp "$dm/lib/modules/$rel/"modules.{dep,alias,softdep} "$new/system_dlkm/"

    # vendor_ramdisk
    list_modules "$DEVICE_DIR/modules.include.vendor_ramdisk" "$DEVICE_DIR/modules.load.first_stage" \
        "$DEVICE_DIR/modules.load.recovery" > "$t/ramdisk"
    install_modules "$new/vendor_ramdisk" "$t/ramdisk"
    list_modules "$DEVICE_DIR/modules.load.first_stage" > "$new/vendor_ramdisk/modules.load"
    list_modules "$DEVICE_DIR/modules.load.first_stage" "$DEVICE_DIR/modules.load.recovery" \
        > "$new/vendor_ramdisk/modules.load.recovery"

    # vendor_dlkm: everything that is not in system_dlkm
    find "$STAGE/lib/modules" -type f -name '*.ko' -printf '%f\n' | sort -u \
        | grep -vxFf "$t/system" > "$t/vendor"
    install_modules "$new/vendor_dlkm" "$t/vendor"
    list_modules "$DEVICE_DIR/modules.load" > "$new/vendor_dlkm/modules.load"
    comm -23 <(sort -u "$new/vendor_dlkm/modules.load") "$t/vendor" > "$t/missing"
    if [ -s "$t/missing" ]; then echo "modules.load entries missing:"; cat "$t/missing"; exit 1; fi
    cp "$SRC/modules.vendor_blocklist.msm.kalama" "$new/vendor_dlkm/modules.blocklist"
    cp "$SRC/modules.systemdlkm_blocklist.msm.kalama" "$new/vendor_dlkm/system_dlkm.modules.blocklist"

    # Sanitised UAPI headers
    kmake INSTALL_HDR_PATH="$WORK/uapi" headers_install
    mkdir -p "$new/kernel-headers"
    cp -a "$WORK/uapi/include/." "$new/kernel-headers/"
    # Drop the structs bionic defines itself (sigaction, epoll_event).
    (cd "$TOP" && ANDROID_BUILD_TOP="$TOP" bionic/libc/kernel/tools/clean_header.py -u \
        "$new/kernel-headers/asm/signal.h" \
        "$new/kernel-headers/asm-generic/signal.h" \
        "$new/kernel-headers/linux/eventpoll.h")

    # Techpack UAPI headers (display/, camera/, vidc/, ...), sanitised the same way.
    # The audio ones are also used without their audio/ prefix.
    local root h
    while read -r root; do
        while read -r h; do
            mkdir -p "$new/kernel-headers/$(dirname "$h")"
            (cd "$OUT" && sh "$SRC/scripts/headers_install.sh" "$root/$h" "$new/kernel-headers/$h")
        done < <(cd "$root" && find . -name '*.h')
    done < <(find "$EXT/qcom" "$EXT/nxp" -type d -path '*/include/uapi')
    cp -a "$new/kernel-headers/audio/." "$new/kernel-headers/"

    # Header module names the CLO/Lineage HALs use, as in AOSPA's kernel prebuilts.
    local n
    for n in qti_kernel_headers qti_display_kernel_headers qti_ipa_kernel_headers \
        audio_kernel_headers qti_audio_kernel_uapi generated_kernel_headers; do
        printf 'kernel_headers {\n    name: "%s",\n    vendor_available: true,\n    recovery_available: true,\n}\n\n' "$n"
    done > "$new/Android.bp"

    mkdir -p "$DEST"
    rsync -a --delete --exclude=.git "$new/" "$DEST/"
    echo "Kernel prebuilts installed to $DEST ($(cat "$OUT/include/config/kernel.release"))"
}

for step in "${@:-all}"; do
    case "$step" in
        all) do_config; do_kernel; do_modules; do_dtbs; do_package ;;
        config|kernel|modules|dtbs|package) "do_$step" ;;
        *) echo "unknown step: $step" >&2; exit 1 ;;
    esac
done
