#!/bin/bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OUTPUT_DIR="$ROOT_DIR/output"
IMAGE_PATH="$OUTPUT_DIR/picokvm-sdcard.img"

mkdir -p "$OUTPUT_DIR"

BOOT_IMG="${1:-$OUTPUT_DIR/boot.img}"
MEDIUM="${2:-sd_card}"

if [ "$MEDIUM" != "sd_card" ]; then
    echo "Error: create-sd-image.sh only supports MEDIUM=sd_card (got '$MEDIUM')." >&2
    exit 1
fi

if [ -f "$OUTPUT_DIR/.medium" ]; then
    BUILT_MEDIUM="$(tr -d '[:space:]' < "$OUTPUT_DIR/.medium")"
    if [ -n "$BUILT_MEDIUM" ] && [ "$BUILT_MEDIUM" != "sd_card" ]; then
        echo "Error: Existing images in $OUTPUT_DIR were built for '$BUILT_MEDIUM', not 'sd_card'. Run 'make clean' or rebuild with TARGET_MEDIUM=sd_card." >&2
        exit 1
    fi
fi

# Locate or build bootloader components (env, idblock, uboot)
ENV_IMG="$OUTPUT_DIR/env.img"
IDBLOCK_IMG="$OUTPUT_DIR/idblock.img"
UBOOT_IMG="$OUTPUT_DIR/uboot.img"

if [ ! -f "$ENV_IMG" ] || [ ! -f "$IDBLOCK_IMG" ] || [ ! -f "$UBOOT_IMG" ]; then
    echo "  Building bootloader (idblock, uboot, env) for $MEDIUM..."
    "$ROOT_DIR/scripts/build-bootloader.sh" "$MEDIUM"
    ENV_IMG="$OUTPUT_DIR/env.img"
    IDBLOCK_IMG="$OUTPUT_DIR/idblock.img"
    UBOOT_IMG="$OUTPUT_DIR/uboot.img"
fi

if [ ! -f "$BOOT_IMG" ] && [ -f "$ROOT_DIR/sdk/output/image/boot.img" ]; then
    BOOT_IMG="$ROOT_DIR/sdk/output/image/boot.img"
fi
if [ ! -f "$BOOT_IMG" ]; then
    echo "  Building kernel for $MEDIUM..."
    "$ROOT_DIR/scripts/build-kernel.sh" "$MEDIUM"
    BOOT_IMG="$OUTPUT_DIR/boot.img"
fi

SYSTEM_IMG="$OUTPUT_DIR/system.img"
if [ ! -f "$SYSTEM_IMG" ] && [ -f "$ROOT_DIR/sdk/output/image/rootfs.img" ]; then
    SYSTEM_IMG="$ROOT_DIR/sdk/output/image/rootfs.img"
fi
if [ ! -f "$SYSTEM_IMG" ] && [ -f "$ROOT_DIR/kvm_system/split_and_check_md5.sh" ]; then
    echo "  Extracting reference system.img from kvm_system..."
    mapfile -t split_parts < <(printf '%s\n' "$ROOT_DIR/kvm_system"/update_system.tar.split.* | sort -V)
    cat "${split_parts[@]}" | tar -xC "$OUTPUT_DIR" system.img
    SYSTEM_IMG="$OUTPUT_DIR/system.img"
fi

# Verify required files
for img in "$ENV_IMG" "$IDBLOCK_IMG" "$UBOOT_IMG" "$BOOT_IMG" "$SYSTEM_IMG"; do
    if [ ! -f "$img" ]; then
        echo "Error: Required image not found: $img" >&2
        echo "Please run 'make bootloader kernel apps' before creating SD image." >&2
        exit 1
    fi
done

check_part_size() {
    local img="$1"
    local max_bytes="$2"
    local name="$3"
    local size
    size=$(stat -c%s "$img")
    if [ "$size" -gt "$max_bytes" ]; then
        echo "Error: $name ($img) is $size bytes, exceeding partition limit of $max_bytes bytes." >&2
        exit 1
    fi
}

run_debugfs() {
    local img="$1"
    local cmd="$2"
    local allow_missing="${3:-0}"
    local out
    if ! out=$(debugfs -w -R "$cmd" "$img" 2>&1); then
        echo "Error: debugfs failed ($cmd): $out" >&2
        return 1
    fi
    if [ "$allow_missing" != "1" ] && echo "$out" | grep -qiE "file not found|ext2fs_|error|failed|cannot|permission denied|no space"; then
        echo "Error: debugfs reported error ($cmd): $out" >&2
        return 1
    fi
}

check_part_size "$ENV_IMG" 32768 "env.img"
check_part_size "$IDBLOCK_IMG" 524288 "idblock.img"
check_part_size "$UBOOT_IMG" 524288 "uboot.img"
check_part_size "$BOOT_IMG" 33554432 "boot.img"
check_part_size "$SYSTEM_IMG" 536870912 "system.img"

# Check required host utilities
for cmd in dd python3 mke2fs debugfs stat; do
    if ! command -v "$cmd" >/dev/null 2>&1; then
        echo "Error: Required utility '$cmd' is not installed." >&2
        exit 1
    fi
done

# Sync fresh application binaries into system.img if compiled
if [ -d "$ROOT_DIR/output/bin" ]; then
    echo "  Syncing compiled application binaries into system.img..."
    for bin in "$ROOT_DIR/output/bin"/kvm_*; do
        [ -f "$bin" ] || continue
        bname=$(basename "$bin")
        run_debugfs "$SYSTEM_IMG" "rm /usr/bin/$bname" 1
        run_debugfs "$SYSTEM_IMG" "write $bin /usr/bin/$bname"
    done
    run_debugfs "$SYSTEM_IMG" "rm /usr/bin/zerotier-cli" 1
    run_debugfs "$SYSTEM_IMG" "symlink /usr/bin/zerotier-cli zerotier-one"
fi

echo "==> Creating Rockchip RV1106 Dual-Slot A/B bootable SD image: $IMAGE_PATH"

# Create 2200MB sparse disk image (fits comfortably on 4GB+ MicroSD cards)
rm -f "$IMAGE_PATH"
dd if=/dev/zero of="$IMAGE_PATH" bs=1M count=0 seek=2200 status=none

# 1. Write env.img @ sector 0 (Rockchip Fast ENV with partition layout)
echo "  Writing env.img @ sector 0..."
dd if="$ENV_IMG" of="$IMAGE_PATH" seek=0 bs=512 conv=notrunc status=none

# 2. Write idblock @ sector 64 (Rockchip RV1106 BootROM entry point)
echo "  Writing idblock.img @ sector 64..."
dd if="$IDBLOCK_IMG" of="$IMAGE_PATH" seek=64 bs=512 conv=notrunc status=none

# 3. Write uboot_a & uboot_b
echo "  Writing uboot.img to uboot_a (sector 1088) & uboot_b (sector 2112)..."
dd if="$UBOOT_IMG" of="$IMAGE_PATH" seek=1088 bs=512 conv=notrunc status=none
dd if="$UBOOT_IMG" of="$IMAGE_PATH" seek=2112 bs=512 conv=notrunc status=none

# 4. Initialize misc partition with AVB A/B boot metadata (Slot A active, Slot B bootable)
echo "  Initializing misc partition with AVB A/B boot metadata @ sector 3136..."
python3 - "$IMAGE_PATH" <<'PY'
import struct, sys, zlib

image_path = sys.argv[1]
magic = b'\x00AB0'
version_major = 1
version_minor = 0
reserved1 = b'\x00\x00'

# Slot A: priority 15, tries 7, successful 1
slot_a = struct.pack('BBBB', 15, 7, 1, 0)
# Slot B: priority 14, tries 7, successful 1
slot_b = struct.pack('BBBB', 14, 7, 1, 0)

last_boot = 0
reserved2 = b'\x00' * 11

payload = magic + struct.pack('BB', version_major, version_minor) + reserved1 + slot_a + slot_b + struct.pack('B', last_boot) + reserved2
crc = zlib.crc32(payload) & 0xffffffff
ab_data = payload + struct.pack('>I', crc)

# Write to misc partition at offset 2048 (sector 3136 + 4 sectors)
with open(image_path, 'r+b') as f:
    f.seek((3136 * 512) + 2048)
    f.write(ab_data)
PY

# 5. Write boot_a & boot_b (Dual-slot kernel 5.10 with CST816X fix)
echo "  Writing boot.img to boot_a (sector 4096) & boot_b (sector 69632)..."
dd if="$BOOT_IMG" of="$IMAGE_PATH" seek=4096 bs=512 conv=notrunc status=none
dd if="$BOOT_IMG" of="$IMAGE_PATH" seek=69632 bs=512 conv=notrunc status=none

# 6. Write system_a & system_b (Dual-slot rootfs with compiled kvm binaries)
echo "  Writing system.img to system_a (sector 135168) & system_b (sector 1183744)..."
dd if="$SYSTEM_IMG" of="$IMAGE_PATH" seek=135168 bs=512 conv=notrunc status=none
dd if="$SYSTEM_IMG" of="$IMAGE_PATH" seek=1183744 bs=512 conv=notrunc status=none

# 7. Initialize userdata partition with ext4 filesystem
echo "  Formatting initial ext4 filesystem on userdata (sector 2232320)..."
TMP_USERDATA="$(mktemp /tmp/picokvm_userdata_XXXXXX.img)"
trap 'rm -f "$TMP_USERDATA"' EXIT
if ! mke2fs -t ext4 -O ^orphan_file,^metadata_csum_seed -L userdata -F "$TMP_USERDATA" 64M >/dev/null 2>&1; then
    mke2fs -t ext4 -O ^metadata_csum_seed -L userdata -F "$TMP_USERDATA" 64M >/dev/null
fi
if [ -d "$ROOT_DIR/output/bin" ]; then
    echo "  Populating /userdata/picokvm/bin with compiled applications..."
    run_debugfs "$TMP_USERDATA" "mkdir /picokvm" 1
    run_debugfs "$TMP_USERDATA" "mkdir /picokvm/bin" 1
    for bin in "$ROOT_DIR/output/bin"/kvm_*; do
        [ -f "$bin" ] || continue
        bname=$(basename "$bin")
        run_debugfs "$TMP_USERDATA" "write $bin /picokvm/bin/$bname"
    done
fi
dd if="$TMP_USERDATA" of="$IMAGE_PATH" seek=2232320 bs=512 conv=notrunc status=none

echo "==> Bootable SD image created successfully:"
ls -lh "$IMAGE_PATH"
echo ""
echo "Partition Layout (Rockchip raw blkdevparts layout):"
echo "  Sector 0 (0B)          : env.img (32KB)"
echo "  Sector 64 (32KB)       : idblock.img (BootROM SPL, 512KB)"
echo "  Sector 1088 (544KB)    : uboot_a (512KB)"
echo "  Sector 2112 (1056KB)   : uboot_b (512KB)"
echo "  Sector 3136 (1568KB)   : misc (AVB Slot metadata, 256KB)"
echo "  Sector 3648 (1824KB)   : security (224KB)"
echo "  Sector 4096 (2MB)      : boot_a (Kernel FIT, 32MB)"
echo "  Sector 69632 (34MB)    : boot_b (Kernel FIT, 32MB)"
echo "  Sector 135168 (66MB)   : system_a (Rootfs, 512MB)"
echo "  Sector 1183744 (578MB) : system_b (Rootfs, 512MB)"
echo "  Sector 2232320 (1090MB): userdata (ext4)"
echo ""
echo "Flashing instructions:"
echo "  sudo dd if=$IMAGE_PATH of=/dev/sdX bs=4M status=progress conv=fsync"

