#!/bin/bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OUTPUT_DIR="$ROOT_DIR/output"
OTA_STAGING="$OUTPUT_DIR/ota_staging"
OTA_ZIP="$OUTPUT_DIR/picokvm-ota.zip"

for cmd in tar zip sha256sum; do
    if ! command -v "$cmd" >/dev/null 2>&1; then
        echo "Error: Required utility '$cmd' is not installed." >&2
        exit 1
    fi
done

trap 'rm -rf "$OTA_STAGING"' EXIT
mkdir -p "$OTA_STAGING" "$OUTPUT_DIR"

BOOT_IMG="${1:-$OUTPUT_DIR/boot.img}"
if [ ! -f "$BOOT_IMG" ]; then
    BOOT_IMG="$ROOT_DIR/sdk/output/image/boot.img"
fi

if [ ! -f "$BOOT_IMG" ]; then
    echo "Error: boot.img not found. Run 'make kernel' first." >&2
    exit 1
fi

echo "==> Packaging OTA update..."
cd "$OTA_STAGING"
rm -rf ./*
rm -f "$OTA_ZIP"
cp -fv "$BOOT_IMG" boot.img

# Include system.img and uboot.img when built in output/
if [ -f "$OUTPUT_DIR/system.img" ]; then
    cp -fv "$OUTPUT_DIR/system.img" system.img
else
    echo "  Warning: $OUTPUT_DIR/system.img not found; omitting system.img from OTA." >&2
fi

if [ -f "$OUTPUT_DIR/uboot.img" ]; then
    cp -fv "$OUTPUT_DIR/uboot.img" uboot.img
else
    echo "  Warning: $OUTPUT_DIR/uboot.img not found; omitting uboot.img from OTA." >&2
fi

tar -cf update_system.tar *.img
zip -q update_system.zip update_system.tar
sha256sum update_system.zip > update_system.zip.sha256

cat << 'VERSION_EOF' > version.txt
AppVersion: 0.1.6
SystemVersion: 0.1.10+custom
VERSION_EOF

ota_files=(version.txt update_system.zip update_system.zip.sha256)
if [ -f "$OUTPUT_DIR/bin/kvm_app" ]; then
    cp -fv "$OUTPUT_DIR/bin/kvm_app" kvm_app
    sha256sum kvm_app > kvm_app.sha256
    ota_files+=(kvm_app kvm_app.sha256)
fi

zip -q "$OTA_ZIP" "${ota_files[@]}"

echo "==> OTA package created successfully: $OTA_ZIP"
ls -lh "$OTA_ZIP"
