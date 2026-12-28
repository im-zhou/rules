#!/usr/bin/env bash
set -euo pipefail
source "$(dirname -- "$0")/common.sh"

MODEL=x86
BOARD=x86 SUBTARGET=64 PROFILE=generic
ARCH=x86_64 NAME=LEDE
OPTIONS+=(CONFIG_TARGET_ROOTFS_PARTSIZE=448 CONFIG_GRUB_EFI_IMAGES=y
          '# CONFIG_GRUB_IMAGES is not set' 'CONFIG_GRUB_TIMEOUT="0"' "${DISK_IMAGES[@]}")
ADD+=(luci-app-ksmbd)

open_tree "$@"
configure
compile
