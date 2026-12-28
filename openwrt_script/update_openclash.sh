#!/usr/bin/env bash
set -euo pipefail
source "$(dirname -- "$0")/common.sh"

# 在已有 LEDE 源码目录中手动更新 OpenClash。
[[ -f .config ]] || fail "找不到 .config"
ARCH=$(sed -n 's/^CONFIG_ARCH="\([^"]*\)"/\1/p' .config)
[[ -n $ARCH ]] || fail "无法从 .config 获取 CONFIG_ARCH"
install_openclash
core=files/etc/openclash/core
if [[ ! -f $core/clash_meta ]]; then core=package/base-files/files/etc/openclash/core; fi
install_openclash_assets "$core"
