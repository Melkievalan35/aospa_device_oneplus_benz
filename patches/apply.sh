#!/bin/bash
#
# Apply the changes benz needs outside its own trees. Run from anywhere after
# every `repo sync`; patches that are already applied are skipped.
#
set -e
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TOP="$(cd "$DIR/../../../.." && pwd)"

apply() {
    if git -C "$TOP/$1" apply -R --check "$DIR/$2" 2>/dev/null; then
        echo "already applied: $1"
    else
        git -C "$TOP/$1" apply "$DIR/$2"
        echo "applied: $1"
    fi
}

apply hardware/qcom/display hardware_qcom_display.patch
apply build/soong build_soong.patch
apply vendor/qcom/opensource/usb vendor_qcom_opensource_usb.patch

# Skip the old GPS blobs; benz ships its own.
touch "$TOP/vendor/qcom/common/vendor/gps-legacy/.find-ignore"

# Defaults the LineageOS audio HALs expect. Stored as .txt so Soong ignores it here.
mkdir -p "$TOP/vendor/qcom/opensource/benz-compat"
cp "$DIR/files/vendor/qcom/opensource/benz-compat/Android.bp.txt" \
    "$TOP/vendor/qcom/opensource/benz-compat/Android.bp"
echo "done"
