#!/usr/bin/env bash
# 由设备脚本加载，每次只构建当前设备。
ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
URL=https://github.com/coolsnowwolf/lede.git
LAN_IP=192.168.105.1
APP=feeds/luci/applications/luci-app-openclash

ADD=(
    firewall4 luci-app-openclash luci-app-diskman luci-app-ttyd luci-theme-argon
    bash dmesg luci-proto-relay luci-proto-gre 6in4 xl2tpd ppp-mod-pppol2tp
    kmod-tcp-bbr openssh-sftp-server aria2 rsync wget-ssl bind-dig vnstat2
    gdisk fdisk resize2fs tune2fs xz xz-utils
)
DROP=(
    luci-theme-design luci-app-design-config luci-app-ddns ddns-scripts_aliyun
    ddns-scripts_dnspod luci-app-nlbwmon luci-app-vlmcsd luci-app-vsftpd luci-app-ssr-plus
)
OPTIONS=(CONFIG_TARGET_KERNEL_PARTSIZE=64 CONFIG_BUSYBOX_CUSTOM=y '# CONFIG_BUSYBOX_CONFIG_DMESG is not set')
QMODEM=(qmodem luci-app-qmodem luci-app-qmodem-sms)
DISK_IMAGES=(CONFIG_TARGET_ROOTFS_EXT4FS=y CONFIG_TARGET_ROOTFS_SQUASHFS=y CONFIG_TARGET_IMAGES_GZIP=y)

disable_vendor_driver(){
  # APPLY:: disable vendor driver
  sed -i.bak -E 's/^(CONFIG_PACKAGE_(kmod-qmi_wwan_[qfs]|qmodem_INCLUDE_vendor-qmi-wwan))=[ym]$/# \1 is not set/;s/^# (CONFIG_PACKAGE_qmodem_INCLUDE_generic-qmi-wwan) is not set$/\1=y/' .config
  env FORCE_UNSAFE_CONFIGURE=1 make defconfig
  grep -E 'INCLUDE_.*qmi-wwan|kmod-qmi_wwan_|kmod-usb-net-(qmi-wwan|rndis)' .config
  # END::
}

fail(){ echo "错误 $*" >&2; exit 1; }
has(){ [[ " ${ADD[*]} " == *" $1 "* ]]; }

seed(){
    printf '%s\n' "CONFIG_TARGET_$BOARD=y" "CONFIG_TARGET_${BOARD}_$SUBTARGET=y" "$DEVICE=y" "${OPTIONS[@]}"
    printf 'CONFIG_PACKAGE_%s=y\n' "${ADD[@]}"
    printf '# CONFIG_PACKAGE_%s is not set\n' "${DROP[@]}"
}

check_config(){
    local option pkg
    for option in "$DEVICE=y" "CONFIG_ARCH=\"$ARCH\"" "${OPTIONS[@]}"; do
        grep -Fxq "$option" .config || fail "$MODEL 配置未生效 $option"
    done
    for pkg in "${ADD[@]}"; do
        grep -Fxq "CONFIG_PACKAGE_$pkg=y" .config || fail "未能启用 $pkg，请检查包名、feeds 和依赖"
    done
    for pkg in "${DROP[@]}"; do
        if grep -Fxq -e "CONFIG_PACKAGE_$pkg=y" -e "CONFIG_PACKAGE_$pkg=m" .config; then
            fail "无法取消 $pkg，可能被其他包强制依赖"
        fi
    done
    if ! has qmodem && grep -Eq '^CONFIG_(FEED_qmodem|PACKAGE_(luci-app-)?qmodem([-_][^=]*)?)=[ym]$' .config; then
        fail "$MODEL 意外启用了 QModem"
    fi
}

open_tree(){
    MODE=${1:-}
    DEVICE="CONFIG_TARGET_${BOARD}_${SUBTARGET}_DEVICE_${PROFILE}"
    (( $# <= 1 )) || fail "用法 bash ${0##*/} [--config-only|--print-seed]"
    case $MODE in
        --print-seed) seed; exit 0 ;;
        --config-only|'') ;;
        *) fail "用法 bash ${0##*/} [--config-only|--print-seed]" ;;
    esac

    export FORCE_UNSAFE_CONFIGURE=1
    TREE="$ROOT/lede-$MODEL"
    [[ $ROOT != *" "* ]] || fail "请使用不含空格的编译路径"
    exec 9>"$ROOT/.$MODEL.lock"
    flock -n 9 || fail "已有 $MODEL 编译任务"
    if [[ ! -e $TREE ]]; then
        git clone -b master --single-branch "$URL" "$TREE"
        touch "$TREE/.git/$MODEL-managed"
    fi
    cd "$TREE"
    [[ -f .git/$MODEL-managed && $(git remote get-url origin) == "$URL" && $(git branch --show-current) == master ]] || fail "请保留原目录，另选空目录运行"

    # 仅共享下载缓存，已有本地 dl 目录的工作树继续使用原缓存。
    if [[ ! -e dl && ! -L dl ]]; then
        mkdir -p "$ROOT/dl"
        ln -s ../dl dl
    fi
    local file
    for file in package/base-files/{files,luci}/bin/config_generate package/base-files/files/etc/passwd; do
        if git ls-files --error-unmatch "$file" >/dev/null 2>&1; then git restore -- "$file"; fi
    done
}

fetch(){ curl -fL --retry 3 --connect-timeout 20 "$1" -o "$2"; }

install_openclash(){
    [[ -d feeds/luci/applications ]] || fail "LuCI feed 未就绪"
    case $ARCH in
        aarch64) CORE_ARCH=arm64 ;;
        x86_64) CORE_ARCH=amd64 ;;
        arm) CORE_ARCH=arm ;;
        i386|i486|i586|i686) CORE_ARCH=386 ;;
        *) fail "不支持的 OpenClash 架构 $ARCH" ;;
    esac
    tmp=$(mktemp -d)
    trap 'rm -rf -- "$tmp"' EXIT
    git clone -b master --depth 1 --single-branch --filter=blob:none \
        https://github.com/vernesong/OpenClash.git "$tmp/oc"
    if [[ -d .git ]]; then touch .git/openclash-overlay; fi
    rm -rf -- "$APP"
    cp -a "$tmp/oc/luci-app-openclash" "$APP"
    ./scripts/feeds update -i luci
}

install_openclash_assets(){
    local ui="$APP/root/usr/share/openclash/ui/zashboard"
    fetch https://github.com/Zephyruso/zashboard/releases/latest/download/dist.zip "$tmp/ui.zip"
    unzip -oq "$tmp/ui.zip" -d "$tmp/ui"
    [[ -f $tmp/ui/dist/index.html ]] || fail "Zashboard 压缩包结构已改变"
    rm -rf -- "$ui"
    mkdir -p "$ui"
    cp -a "$tmp/ui/dist/." "$ui/"
    fetch "https://raw.githubusercontent.com/vernesong/OpenClash/core/master/meta/clash-linux-$CORE_ARCH.tar.gz" "$tmp/core.tgz"
    tar -xzf "$tmp/core.tgz" -C "$tmp"
    install -Dm755 "$tmp/clash" "$1/clash_meta"
}

configure(){
    git pull --ff-only origin master
    git log -1 --format='LEDE %h %cs %s'
    # 在扫描包依赖前执行设备脚本传入的准备函数。
    if (( $# )); then "$@"; fi
    rm -f .config .config.old
    # 只清除已安装的链接，保留各 feed 的 Git 仓库供增量更新。
    ./scripts/feeds uninstall -a
    sed -E '/^[[:space:]]*src-[^[:space:]]+[[:space:]]+qmodem([[:space:]]|$)/d' feeds.conf.default > feeds.conf
    if has qmodem; then
        printf '\nsrc-git qmodem https://github.com/FUjr/QModem\n' >> feeds.conf
    fi
    # 上次替换的插件不能阻塞 LuCI 仓库更新。
    if [[ -f .git/openclash-overlay && -d feeds/luci/.git ]]; then
        rm -rf -- "$APP"
        if git -C feeds/luci ls-files --error-unmatch applications/luci-app-openclash >/dev/null 2>&1; then
            git -C feeds/luci restore -- applications/luci-app-openclash
        fi
        rm -f .git/openclash-overlay
    fi
    ./scripts/feeds update -a
    if has luci-app-openclash; then install_openclash; fi
    ./scripts/feeds install -a

    seed > .config
    make defconfig
    check_config
    if [[ $MODE == --config-only ]]; then
        echo "配置检查完成 $TREE/.config"
        exit 0
    fi
}

# 校验通过后才覆盖原文件，并保留其执行权限。
edit_template() (
    local file=$1 out
    shift
    out=$(mktemp)
    trap 'rm -f -- "$out"' EXIT
    LC_ALL=C awk "$@" "$file" > "$out" || fail "模板已变化，请检查 $file"
    cat "$out" > "$file"
)

customize_files(){
    if has bash; then
        sed -i 's|^root:\(.*\):/bin/ash$|root:\1:/bin/bash|' package/base-files/files/etc/passwd
        grep -q '^root:.*:/bin/bash$' package/base-files/files/etc/passwd || fail "root 登录 shell 未更新"
    fi
    mkdir -p files/etc/sysctl.d
    printf '%s\n' net.core.rmem_max=524288 net.netfilter.nf_conntrack_max=65535 > "files/etc/sysctl.d/99-$MODEL.conf"
    local file
    for file in package/base-files/{files,luci}/bin/config_generate; do
        if [[ $file == */luci/* && ! -f $file ]]; then continue; fi
        edit_template "$file" -v name="$NAME" -v ip="$LAN_IP" '
            BEGIN { split("ntp.tencent.com ntp1.aliyun.com ntp.ntsc.ac.cn cn.ntp.org.cn", ntp, " ") }
            /^[ \t]*set system\.@system\[-1\]\.zonename=/ { next }
            {
                hosts += sub(/hostname=\047LEDE\047/, "hostname=\047" name "\047")
                lans += sub(/"192\.168\.1\.1"/, "\"" ip "\"")
                zones += sub(/timezone=\047[^\047]*\047/, "timezone=\047CST-8\047\n\t\tset system.@system[-1].zonename=\047Asia/Shanghai\047")
                if (/add_list system\.ntp\.server=\047[^\047]*\047/) {
                    sub(/add_list system\.ntp\.server=\047[^\047]*\047/, "add_list system.ntp.server=\047" ntp[++n] "\047")
                }
                print
            }
            END { if (hosts != 1 || lans != 1 || zones != 1 || n != 4) exit 1 }
        '
    done
}

compile(){
    local core=files/etc/openclash/core
    if has luci-app-openclash; then
        install_openclash_assets "$core"
    else
        rm -f "$core/clash_meta"
    fi
    customize_files
    make download -j"${JOBS:-8}"
    make -j"${JOBS:-$(nproc)}"
    check_config
    echo "构建完成 $TREE/bin/targets/$BOARD/$SUBTARGET/，耗时 $SECONDS 秒"
}
