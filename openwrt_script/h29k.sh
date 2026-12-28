#!/usr/bin/env bash
# H29K / LEDE master. bash h29k.sh [--config-only]
# 用法：bash h29k.sh --config-only 只检查；bash h29k.sh 完整构建。
set -euo pipefail
ADD=(
    firewall4
    luci-app-openclash
    luci-app-qmodem
    luci-app-qmodem-sms
    luci-app-diskman
    luci-app-ttyd
    luci-theme-argon
    bash
    kmod-mt7601u
    kmod-mt7921u
    luci-proto-relay
    luci-proto-gre
    6in4
    xl2tpd
    ppp-mod-pppol2tp
    kmod-tcp-bbr
    openssh-sftp-server
    aria2
    rsync
    wget-ssl
    bind-dig
    vnstat2
    gdisk
    fdisk
    resize2fs
    tune2fs
    xz
    xz-utils
)
DROP=(
    luci-theme-design
    luci-app-design-config
    luci-app-ddns
    ddns-scripts_aliyun
    ddns-scripts_dnspod
    luci-app-nlbwmon
    luci-app-vlmcsd
    luci-app-vsftpd
    luci-app-ssr-plus
)
# 保留原镜像分区大小（MiB）。不设置 APK、OPKG 或 wpad。
KERNEL_MB=64
ROOT_MB=512
ROOT=$(cd -- "$(dirname -- "$0")" && pwd -P)
TREE="$ROOT/lede-h29k"
URL=https://github.com/coolsnowwolf/lede.git
DEVICE=CONFIG_TARGET_rockchip_armv8_DEVICE_hinlink_opc-h29k
fail(){ echo "错误 $*" >&2; exit 1; }
has(){ local x; for x in "${ADD[@]}"; do [[ $x != "$1" ]] || return 0; done; return 1; }
target(){
    printf '%s\n' CONFIG_TARGET_rockchip=y CONFIG_TARGET_rockchip_armv8=y "$DEVICE=y"
}
seed(){
    target
    printf '%s\n' "CONFIG_TARGET_KERNEL_PARTSIZE=$KERNEL_MB" "CONFIG_TARGET_ROOTFS_PARTSIZE=$ROOT_MB"
    local p
    for p in "${ADD[@]}"; do
        if [[ -n ${1:-} ]] && grep -Fxq "CONFIG_PACKAGE_$p=y" "$1"; then continue; fi
        echo "CONFIG_PACKAGE_$p=y"
    done
    for p in "${DROP[@]}"; do
        if [[ -n ${1:-} ]] && ! grep -Fxq -e "CONFIG_PACKAGE_$p=y" -e "CONFIG_PACKAGE_$p=m" "$1"; then continue; fi
        echo "# CONFIG_PACKAGE_$p is not set"
    done
}
check(){
    local p bad=0
    grep -Fxq "$DEVICE=y" .config || fail "H29K 目标未生效"
    for p in "${ADD[@]}"; do
        if ! grep -Fxq "CONFIG_PACKAGE_$p=y" .config; then
            echo "未能启用 $p，请检查包名、feeds 和依赖" >&2
            bad=1
        fi
    done
    for p in "${DROP[@]}"; do
        if grep -Fxq -e "CONFIG_PACKAGE_$p=y" -e "CONFIG_PACKAGE_$p=m" .config; then
            echo "无法取消 $p，可能被其他包强制依赖" >&2
            bad=1
        fi
    done
    ((bad == 0)) || fail "手选项未满足，停止编译"
    for p in luci-app-autoreboot luci-app-upnp luci-app-filetransfer; do
        if ! grep -Fxq "CONFIG_PACKAGE_$p=y" .config; then echo "注意：上游未默认启用 $p" >&2; fi
    done
    grep -E '^(CONFIG_USE_APK|CONFIG_PACKAGE_(apk[^=]*|opkg|wpad[^=]*|firewall4))=y$' .config || :
}
case ${1:-} in
    --print-seed) seed; exit ;;
    --config-only|'') ;;
    *) fail "用法 bash h29k.sh [--config-only | --print-seed]" ;;
esac
export FORCE_UNSAFE_CONFIGURE=1
[[ $ROOT != *" "* ]] || fail "请使用不含空格的编译路径"
exec 9>"$ROOT/.h29k.lock"
flock -n 9 || fail "已有编译任务"
if [[ ! -e $TREE ]]; then
    git clone -b master --single-branch "$URL" "$TREE"
    touch "$TREE/.git/h29k-managed"
fi
cd "$TREE"
[[ -f .git/h29k-managed && $(git remote get-url origin) == "$URL" && $(git branch --show-current) == master ]] || fail "请保留原目录，另选空目录运行"
# 仅还原本脚本生成的跟踪文件。不触碰原来的 lede/。
for file in package/base-files/{files,luci}/bin/config_generate package/base-files/files/etc/passwd package/kernel/mac80211/files/lib/wifi/mac80211.sh; do
    if git ls-files --error-unmatch "$file" >/dev/null 2>&1; then git restore -- "$file"; fi
done
driver=package/kernel/aic8800
if [[ -f $driver/Makefile ]] && grep -Fxq '# H29K managed SDIO hook' "$driver/Makefile"; then
    git restore -- "$driver/Makefile"
fi
if [[ -e $driver/h29k-sdio.py ]]; then
    grep -Fxq '# H29K managed SDIO fix' "$driver/h29k-sdio.py" || fail "已有同名自定义文件，未覆盖"
    rm -f -- "$driver/h29k-sdio.py"
fi
git pull --ff-only origin master
git log -1 --format='LEDE %h %cs %s'
# 专用目录内重建 feeds，避免旧分支、插件和软链接残留，复用 dl、工具链和编译缓存。
./scripts/feeds clean
cp feeds.conf.default feeds.conf
if [[ " ${ADD[*]} " == *qmodem* ]]; then
    sed -i -E '/^[[:space:]]*src-[^[:space:]]+[[:space:]]+qmodem([[:space:]]|$)/d' feeds.conf
    printf '\nsrc-git qmodem https://github.com/FUjr/QModem\n' >> feeds.conf
fi
rm -f .config .config.old
target > .config
./scripts/feeds update -a
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
fetch(){ curl -fL --retry 3 --connect-timeout 20 "$1" -o "$2"; }
# 保留原脚本的 OpenClash 更新流程，放在安装 feeds 之前。
if has luci-app-openclash; then
    git clone -b master --depth 1 --single-branch --filter=blob:none \
        https://github.com/vernesong/OpenClash.git "$tmp/oc"
    app=feeds/luci/applications/luci-app-openclash
    [[ -d feeds/luci/applications ]] || fail "LuCI feed 未就绪"
    rm -rf -- "$app"
    cp -a "$tmp/oc/luci-app-openclash" "$app"
    ./scripts/feeds update -i luci
fi
./scripts/feeds install -a
# 只用设备三项生成基准。新包、语言和依赖都由当前 feeds 的 Kconfig 决定。
target > .config
env FORCE_UNSAFE_CONFIGURE=1 make defconfig
grep -Fxq "$DEVICE=y" .config || fail "找不到 H29K"
seed .config > .git/h29k-seed
cp .git/h29k-seed .config
env FORCE_UNSAFE_CONFIGURE=1 make defconfig
# 移除默认项后若连带失去手选包，再单独补回这些明确要求。
retry=0
for p in "${ADD[@]}"; do
    if ! grep -Fxq "CONFIG_PACKAGE_$p=y" .config && ! grep -Fxq "CONFIG_PACKAGE_$p=y" .git/h29k-seed; then
        echo "CONFIG_PACKAGE_$p=y" >> .git/h29k-seed
        retry=1
    fi
done
for p in "${DROP[@]}"; do
    if grep -Fxq -e "CONFIG_PACKAGE_$p=y" -e "CONFIG_PACKAGE_$p=m" .config && ! grep -Fxq "# CONFIG_PACKAGE_$p is not set" .git/h29k-seed; then
        echo "# CONFIG_PACKAGE_$p is not set" >> .git/h29k-seed
        retry=1
    fi
done
if ((retry)); then cp .git/h29k-seed .config; env FORCE_UNSAFE_CONFIGURE=1 make defconfig; fi
check
echo "本次覆盖项"
cat .git/h29k-seed
if [[ ${1:-} == --config-only ]]; then
    echo "配置检查完成 $TREE/.config"
    exit 0
fi
# 让 LEDE 先解包并应用自己的补丁，再检查实际参与编译的 SDIO 代码。
# 只在完整构建时注册钩子。USB 和 PCIe 版本不受影响。
if grep -Eq '^CONFIG_PACKAGE_kmod-aic8800-sdio=[ym]$' .config; then
    [[ -f $driver/Makefile ]] || fail "找不到 AIC8800 软件包"
    grep -Fq '$(Hooks/Prepare/Post)' include/package.mk || fail "LEDE 的 Prepare 钩子接口已改变"
    [[ ! -e $driver/h29k-sdio.py && ! -L $driver/h29k-sdio.py ]] || fail "上游存在同名文件"
    cat > "$driver/h29k-sdio.py" <<'AIC_PY'
# H29K managed SDIO fix
from pathlib import Path
import re, sys

def stop(reason):
    raise SystemExit("[H29K AIC8800] " + reason + "，请核对新版驱动，未强行套用补丁")

p = Path(sys.argv[1]) / "src/SDIO/driver_fw/driver/aic8800/aic8800_fdrv/rwnx_main.c"
if not p.is_file():
    stop("找不到 " + str(p))
src = p.read_bytes().decode("utf-8", "surrogateescape")
nl = "\r\n" if "\r\n" in src else "\n"
src = src.replace("\r\n", "\n")

# 只匹配目标函数内的实际代码，忽略注释、字符串和停用的 #if 0 块。
def code(s):
    s = re.sub(r'//[^\n]*|/\*.*?\*/|"(?:\\.|[^"\\])*"', ' ', s, flags=re.S)
    disabled, lines = 0, []
    for line in s.splitlines():
        if disabled:
            if re.match(r'^\s*#\s*if(?:n?def)?\b', line):
                disabled += 1
            elif re.match(r'^\s*#\s*endif\b', line):
                disabled -= 1
            elif disabled == 1 and re.match(r'^\s*#\s*(?:else|elif)\b', line):
                disabled = 0
        elif re.match(r'^\s*#\s*if\s+0\s*$', line):
            disabled = 1
        else:
            lines.append(line)
    return re.sub(r'\s+', '', ''.join(lines))

def region(pattern, label):
    found = list(re.finditer(pattern, src, re.M | re.S))
    if len(found) != 1:
        stop(label + " 结构已改变")
    return found[0]

fn = region(r'^static\s+int\s+rwnx_cfg80211_dump_station\s*\([^;{}]*\)\s*\{.*?^\}', 'dump_station')
ops = region(r'^static\s+(?:const\s+)?struct\s+cfg80211_ops\s+rwnx_cfg80211_ops\s*=\s*\{.*?^\};', 'cfg80211_ops')
body = code(fn.group().split('{', 1)[1])
table = code(ops.group())
new = src
changes = []
# 对完整 STA 分支不重复打补丁。无法识别的重构不按旧版处理。
fixed = ('NL80211_IFTYPE_STATION' in body and '->sta.ap' in body and
         'idx' in body and 'mac' in body and
         ('rwnx_fill_station_info(' in body or 'rwnx_cfg80211_get_station(' in body))
if not fixed:
    old = ('structrwnx_vif*rwnx_vif=netdev_priv(dev);'
           'structrwnx_sta*sta_iter,*sta=NULL;inti=0;'
           'list_for_each_entry(sta_iter,&rwnx_vif->ap.sta_list,list){')
    if not body.startswith(old) or '->sta.ap' in body or 'NL80211_IFTYPE_STATION' in body:
        stop("无法识别 STA 查询逻辑")
    if 'rwnx_fill_station_info(sta,rwnx_vif,sinfo)' not in body:
        stop("统计接口已改变")
    anchor = re.search(r'^\s*int\s+i\s*=\s*0;[ \t]*$', fn.group(), re.M)
    if not anchor:
        stop("找不到安全的补丁位置")
    pos = fn.start() + anchor.end()
    # 原 080-sdio-sta-dump.patch，按函数定位，避免依赖固定行号。
    sta = """
	/* A managed interface has one peer, stored separately from AP clients. */
	if (RWNX_VIF_TYPE(rwnx_vif) == NL80211_IFTYPE_STATION) {
		if (idx != 0)
			return -ENOENT;

		sta = READ_ONCE(rwnx_vif->sta.ap);
		if (!sta)
			return -ENOENT;

		ether_addr_copy(mac, sta->mac_addr);
		return rwnx_fill_station_info(sta, rwnx_vif, sinfo);
	}
"""
    new = new[:pos] + sta + new[pos:]
    changes.append('STA 站点枚举')

# 原版仅在 Mesh 启用时注册回调。未启用时，仅让 STA 进入上面的查询。
registered = re.search(r'\.dump_station=(\w+),', table)
if registered:
    if registered[1] not in ('rwnx_cfg80211_dump_station', 'h29k_sta_only_dump'):
        stop("上游改用了其他 dump_station 回调")
else:
    mesh = region(r'^static\s+void\s+rwnx_enable_mesh\s*\([^;{}]*\)\s*\{.*?^\}', 'Mesh 注册')
    m = code(mesh.group())
    reg = 'rwnx_cfg80211_ops.dump_station=rwnx_cfg80211_dump_station;'
    gate = 'if(!rwnx_mod_params.mesh)return;'
    if m.count(reg) != 1 or code(src).count(reg) != 1:
        stop("无法确定 dump_station 注册路径")
    if gate in m and m.index(reg) > m.index(gate):
        wrapper = """static int h29k_sta_only_dump(struct wiphy *wiphy, struct net_device *dev,
			       int idx, u8 *mac, struct station_info *sinfo)
{
	struct rwnx_vif *vif = netdev_priv(dev);

	if (RWNX_VIF_TYPE(vif) != NL80211_IFTYPE_STATION)
		return -ENOENT;
	return rwnx_cfg80211_dump_station(wiphy, dev, idx, mac, sinfo);
}

"""
        t, count = re.subn(r'(?m)^([ \t]*\.get_station\s*=\s*rwnx_cfg80211_get_station,)[ \t]*$',
                           r'\1\n\t.dump_station = h29k_sta_only_dump,', ops.group())
        if count != 1 or 'h29k_sta_only_dump' in src or fn.end() >= ops.start():
            stop("无法安全添加 STA 回调")
        new = new.replace(ops.group(), wrapper + t, 1)
        changes.append('非 Mesh 下的 STA 回调')
    elif 'if(' in m.split(reg)[0]:
        stop("无法确认新回调是否无条件注册")

if changes:
    p.write_bytes(new.replace('\n', nl).encode('utf-8', 'surrogateescape'))
    print("[H29K AIC8800] 已补齐 " + '、'.join(changes))
else:
    print("[H29K AIC8800] 已有 STA 枚举和回调注册，跳过补丁")
AIC_PY
    python3 - "$driver/Makefile" <<'MAKE_HOOK'
from pathlib import Path
import re, sys
p = Path(sys.argv[1])
s = p.read_text()
hook = """# H29K managed SDIO hook
define H29K/CheckSDIO
	python3 "$(CURDIR)/h29k-sdio.py" "$(PKG_BUILD_DIR)"
endef
Hooks/Prepare/Post += H29K/CheckSDIO

"""
if hook not in s:
    pos = re.search(r'(?m)^\$\(eval\s+\$\(call\s+(?:BuildPackage|KernelPackage),', s)
    if not pos or 'H29K/CheckSDIO' in s:
        raise SystemExit('AIC8800 Makefile 结构已改变，无法注册检查钩子')
    p.write_text(s[:pos.start()] + hook + s[pos.start():])
MAKE_HOOK
    echo "[H29K AIC8800] 已注册源码检查，驱动重新解包时执行"
fi

# 自定义文件独立存放，不改上游默认软件包。
core=files/etc/openclash/core
rm -f "$core/clash_meta"
if has luci-app-openclash; then
    grep -Fxq 'CONFIG_ARCH="aarch64"' .config || fail "设备架构异常"
    fetch https://github.com/Zephyruso/zashboard/releases/latest/download/dist.zip "$tmp/ui.zip"
    unzip -oq "$tmp/ui.zip" -d "$tmp/ui"
    test -f "$tmp/ui/dist/index.html" || fail "Zashboard 压缩包结构已改变"
    ui="$app/root/usr/share/openclash/ui/zashboard"
    rm -rf -- "$ui"
    mkdir -p "$ui"
    cp -a "$tmp/ui/dist/." "$ui/"
    fetch https://raw.githubusercontent.com/vernesong/OpenClash/core/master/meta/clash-linux-arm64.tar.gz "$tmp/core.tgz"
    tar -xzf "$tmp/core.tgz" -C "$tmp"
    install -Dm755 "$tmp/clash" "$core/clash_meta"
fi
if has bash; then
    sed -i 's|^root:\(.*\):/bin/ash$|root:\1:/bin/bash|' package/base-files/files/etc/passwd
    grep -q '^root:.*:/bin/bash$' package/base-files/files/etc/passwd || fail "root 登录 shell 未更新"
fi
mkdir -p files/etc/sysctl.d
printf '%s\n' net.core.rmem_max=524288 net.netfilter.nf_conntrack_max=65535 > files/etc/sysctl.d/99-h29k.conf
python3 - <<'PY'
from pathlib import Path
import re
for f in ['files','luci']:
    p=Path('package/base-files')/f/'bin/config_generate'
    if f=="luci" and not p.exists(): continue
    s=p.read_text()
    for a,b in [("hostname='LEDE'","hostname='H29K'"),('192.168.1.1','192.168.105.1')]:
        if a not in s: raise SystemExit(f'{p} 缺少匹配项 {a}')
        s=s.replace(a,b)
    s=re.sub(r"(?m)^[ \t]*set system\.@system\[-1\]\.zonename='[^']*'\s*$",'',s)
    s,n=re.subn(r"timezone='[^']*'", "timezone='CST-8'\n\t\tset system.@system[-1].zonename='Asia/Shanghai'",s)
    ntp=iter(['ntp.tencent.com','ntp1.aliyun.com','ntp.ntsc.ac.cn','cn.ntp.org.cn'])
    s,m=re.subn(r"add_list system\.ntp\.server='[^']*'",lambda _: "add_list system.ntp.server='%s'"%next(ntp),s)
    if n!=1 or m!=4: raise SystemExit(f'{p} 时区或 NTP 模板已改变')
    p.write_text(s)
p=Path('package/kernel/mac80211/files/lib/wifi/mac80211.sh')
s=p.read_text()
for a,b in [('ssid="LEDE"','ssid="H29K"'),('[ -n "$encryption" ] || encryption="none"','[ -n "$encryption" ] || { encryption="psk2"; key="12345678"; }')]:
    if s.count(a)!=1: raise SystemExit(f'无线模板已改变，请检查 {p}')
    s=s.replace(a,b)
if "set wireless.${iface}.key=" not in s: raise SystemExit('无线密钥模板已改变')
p.write_text(s)

PY
env FORCE_UNSAFE_CONFIGURE=1 make download -j"${JOBS:-8}"
env FORCE_UNSAFE_CONFIGURE=1 make -j"${JOBS:-$(nproc)}"
check
echo "构建完成 $TREE/bin/targets/rockchip/armv8/"
