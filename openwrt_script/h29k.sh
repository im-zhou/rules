#!/usr/bin/env bash
set -euo pipefail
source "$(dirname -- "$0")/common.sh"

MODEL=h29k
BOARD=rockchip SUBTARGET=armv8 PROFILE=hinlink_opc-h29k
ARCH=aarch64 NAME=H29K
OPTIONS+=(CONFIG_TARGET_ROOTFS_PARTSIZE=512)
ADD+=(kmod-mt7601u kmod-mt7921u "${QMODEM[@]}")

apply_h29k_sdio(){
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
}

open_tree "$@"

# 在更新源码前还原上一次构建修改的无线模板和 SDIO 驱动。
git restore -- package/kernel/mac80211/files/lib/wifi/mac80211.sh
driver=package/kernel/aic8800
if [[ -f $driver/Makefile ]] && grep -Fxq '# H29K managed SDIO hook' "$driver/Makefile"; then
    git restore -- "$driver/Makefile"
fi
if [[ -e $driver/h29k-sdio.py ]]; then
    grep -Fxq '# H29K managed SDIO fix' "$driver/h29k-sdio.py" || fail "已有同名自定义文件，未覆盖"
    rm -f -- "$driver/h29k-sdio.py"
fi

configure
apply_h29k_sdio
python3 - <<'PY'
from pathlib import Path
p=Path('package/kernel/mac80211/files/lib/wifi/mac80211.sh')
s=p.read_text()
for a,b in [('ssid="LEDE"','ssid="H29K"'),('[ -n "$encryption" ] || encryption="none"','[ -n "$encryption" ] || { encryption="psk2"; key="12345678"; }')]:
    if s.count(a)!=1: raise SystemExit(f'无线模板已改变，请检查 {p}')
    s=s.replace(a,b)
if "set wireless.${iface}.key=" not in s: raise SystemExit('无线密钥模板已改变')
p.write_text(s)
PY
disable_vendor_driver
compile
