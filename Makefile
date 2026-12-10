# PicoKVM-OS: Unified Build System for Luckfox PicoKVM
# Target Hardware: Luckfox Pico (RV1106)

SHELL := /bin/bash
ROOT_DIR := $(shell pwd)
OUTPUT_DIR := $(ROOT_DIR)/output

# Target boot medium: sd_card (default) or emmc
TARGET_MEDIUM ?= sd_card

APP_VERSION ?= 0.1.6
BUILD_TS := $(shell date -u +%Y%m%d%H%M%S)
GO_LDFLAGS := -s -w -X kvm.builtAppVersion=$(APP_VERSION) -X kvm.builtTimestamp=$(BUILD_TS)
ifneq ($(OTA_PUBLIC_KEY),)
GO_LDFLAGS := $(GO_LDFLAGS) -X kvm.builtOtaPublicKey=$(OTA_PUBLIC_KEY)
endif

ifeq ($(TARGET_MEDIUM),sd_card)
ALL_IMAGE_TARGETS := sd-image
else
ALL_IMAGE_TARGETS :=
endif

.NOTPARALLEL:
.PHONY: all submodules patch bootloader kernel apps display video app vpn sd-image ota clean help test

all: submodules patch bootloader kernel apps ota $(ALL_IMAGE_TARGETS)
	@echo ""
	@echo "=========================================================="
	@echo "  PicoKVM Build Complete ($(TARGET_MEDIUM))!"
ifeq ($(TARGET_MEDIUM),sd_card)
	@echo "  Bootable SD Image : $(OUTPUT_DIR)/picokvm-sdcard.img"
endif
	@echo "  Web OTA Package   : $(OUTPUT_DIR)/picokvm-ota.zip"
	@echo "  Kernel FIT Image  : $(OUTPUT_DIR)/boot.img"
	@echo "  Application Binaries in: $(OUTPUT_DIR)/bin/"
	@echo "=========================================================="

submodules:
	@echo "==> Updating git submodules..."
	git submodule sync
	git submodule update --init

patch: submodules
	@echo "==> Applying hardware and driver patches..."
	@"$(ROOT_DIR)/scripts/apply-patches.sh"

bootloader: patch
	@echo "==> Building Bootloader for $(TARGET_MEDIUM)..."
	@"$(ROOT_DIR)/scripts/build-bootloader.sh" "$(TARGET_MEDIUM)"

kernel: patch
	@echo "==> Building Linux Kernel for $(TARGET_MEDIUM)..."
	@"$(ROOT_DIR)/scripts/build-kernel.sh" "$(TARGET_MEDIUM)"

apps: patch
	@echo "==> Building all PicoKVM applications..."
	@"$(ROOT_DIR)/scripts/build-apps.sh"

display: patch
	@echo "==> Building kvm_display..."
	@export LUCKFOX_SDK_PATH="$(ROOT_DIR)/sdk" && cd "$(ROOT_DIR)/kvm_display" && make -j$$(nproc)
	@mkdir -p "$(OUTPUT_DIR)/bin" && cp -fv "$(ROOT_DIR)/kvm_display/build/bin/kvm_display" "$(OUTPUT_DIR)/bin/"

video: patch
	@echo "==> Building kvm_video..."
	@export LUCKFOX_SDK_PATH="$(ROOT_DIR)/sdk" && cd "$(ROOT_DIR)/kvm_video" && \
		mkdir -p librga && \
		ln -sfn "$$LUCKFOX_SDK_PATH/media/out/include/rga" librga/include && \
		ln -sfn "$$LUCKFOX_SDK_PATH/media/out/rga_samples" librga/samples && \
		cmake -B build -S . -DCMAKE_BUILD_TYPE=Release && \
		cmake --build build -j$$(nproc)
	@mkdir -p "$(OUTPUT_DIR)/bin" && cp -fv "$(ROOT_DIR)/kvm_video/build/bin/kvm_video" "$(OUTPUT_DIR)/bin/"

app: patch
	@echo "==> Building kvm_app..."
	@mkdir -p "$(OUTPUT_DIR)/bin"
	@cd "$(ROOT_DIR)/kvm" && GOOS=linux GOARCH=arm GOARM=7 go build -trimpath -tags netgo -ldflags="$(GO_LDFLAGS)" -o "$(OUTPUT_DIR)/bin/kvm_app" cmd/main.go

vpn:
	@echo "==> Building kvm_vpn..."
	@mkdir -p "$(OUTPUT_DIR)/bin"
	@cd "$(ROOT_DIR)/kvm_vpn" && GOOS=linux GOARCH=arm GOARM=7 go build -trimpath -ldflags="-s -w" -o "$(OUTPUT_DIR)/bin/kvm_vpn" main.go

sd-image: bootloader kernel apps
	@echo "==> Assembling full bootable SD card image for $(TARGET_MEDIUM)..."
	@"$(ROOT_DIR)/scripts/create-sd-image.sh" "$(OUTPUT_DIR)/boot.img" "$(TARGET_MEDIUM)"

ota: bootloader kernel apps
	@echo "==> Packaging web-flashable OTA update..."
	@"$(ROOT_DIR)/scripts/package-ota.sh" "$(OUTPUT_DIR)/boot.img"

clean:
	@echo "==> Cleaning build artifacts..."
	rm -rf "$(OUTPUT_DIR)"
	@cd "$(ROOT_DIR)/kvm_display" && make clean 2>/dev/null || true
	@rm -rf "$(ROOT_DIR)/kvm_video/build" 2>/dev/null || true
	@cd "$(ROOT_DIR)/kvm" && rm -rf bin/ 2>/dev/null || true

test:
	@echo "==> Running PicoKVM Go test suite and ARM go vet..."
	@cd "$(ROOT_DIR)/kvm" && go test -v -race ./... && GOOS=linux GOARCH=arm GOARM=7 go vet ./...
	@echo "==> Verifying frontend TypeScript and linting..."
	@cd "$(ROOT_DIR)/kvm/ui" && npx tsc --noEmit && npm run lint
	@echo "==> Running kvm_vpn unit tests and ARM go vet..."
	@cd "$(ROOT_DIR)/kvm_vpn" && go test -v -race ./... && GOOS=linux GOARCH=arm GOARM=7 go vet ./...
	@echo "==> Validating shell scripts syntax..."
	@bash -n "$(ROOT_DIR)"/scripts/*.sh
	@echo "==> All PicoKVM tests and safety restrictions passed successfully!"

help:
	@echo "PicoKVM-OS Build System Targets:"
	@echo "  make all         - Complete build (bootloader, kernel, apps, ota, and sd-image for sd_card)"
	@echo "                     Options: TARGET_MEDIUM=sd_card (default, Lite) or emmc"
	@echo "  make test        - Run automated tests, ARM go vet, regression invariants, and linting"
	@echo "  make submodules  - Initialize and update all git submodules"
	@echo "  make patch       - Apply kernel, u-boot, and display patches"
	@echo "  make bootloader  - Build U-Boot, IDBlock, and Env (TARGET_MEDIUM=sd_card|emmc)"
	@echo "  make kernel      - Build patched Linux kernel (boot.img)"
	@echo "                     Options: TARGET_MEDIUM=sd_card (default, Lite) or emmc"
	@echo "  make apps        - Build all userland applications (display, video, app)"
	@echo "  make display     - Build kvm_display (touchscreen LVGL UI)"
	@echo "  make video       - Build kvm_video (hardware H.264/H.265 encoder)"
	@echo "  make app         - Build kvm_app (Go backend & web server)"
	@echo "  make vpn         - Build kvm_vpn (VPN daemon)"
	@echo "  make sd-image    - Generate bootable raw SD card image for dd/Etcher (sd_card only)"
	@echo "  make ota         - Package OTA update zip for Web UI flashing"
	@echo "  make clean       - Remove compiled artifacts"

