#!/bin/bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

apply_patch() {
    local repo_dir="$1"
    local patch_file="$2"
    local label="$3"

    if [ ! -f "$patch_file" ]; then
        echo "  [ERR] Missing patch file: $patch_file" >&2
        return 1
    fi

    if git -C "$repo_dir" apply --check "$patch_file" 2>/dev/null; then
        git -C "$repo_dir" apply "$patch_file"
        echo "  [OK] $label applied."
    elif git -C "$repo_dir" apply --reverse --check "$patch_file" 2>/dev/null; then
        echo "  [SKIP] $label already applied."
    else
        echo "  [ERR] $label failed to apply cleanly (conflict or upstream drift)." >&2
        return 1
    fi
}

echo "==> Applying Kernel Patches..."
apply_patch "$ROOT_DIR/sdk" "$ROOT_DIR/patches/kernel/0001-cst816x-touch-release.patch" "CST816X touch driver patch"
apply_patch "$ROOT_DIR/sdk" "$ROOT_DIR/patches/kernel/0002-rv1106-dts-thermal-pinmux-defconfig.patch" "RV1106 DTS/defconfig patch"

echo "==> Applying kvm_display Patches..."
apply_patch "$ROOT_DIR/kvm_display" "$ROOT_DIR/patches/kvm_display/0001-display-adaptive-loop-and-touch-autodetect.patch" "kvm_display adaptive loop and touch auto-detect patch"

echo "==> Applying U-Boot Patches..."
apply_patch "$ROOT_DIR/sdk" "$ROOT_DIR/patches/uboot/0001-ab-root-devnum-and-uboot-defconfig.patch" "U-Boot android_ab root devnum and defconfig patch"

echo "==> Linking Board Configurations..."
cp -fv "$ROOT_DIR/configs/"BoardConfig-*.mk "$ROOT_DIR/sdk/project/cfg/BoardConfig_IPC/"
echo "==> All patches and configs verified."
