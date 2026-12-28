# LEDE 固件构建

在已安装 LEDE 编译依赖的 Linux 环境中进入 `openwrt_script`，按设备选择一条命令。每个入口只依赖同目录的 `common.sh`。

三种固件的默认 LAN 地址均为 **`192.168.105.1`**，由 `common.sh` 中的 `LAN_IP` 统一设置。

| 设备 | 编译命令 | QModem 和短信 | 镜像目录 |
| --- | --- | --- | --- |
| H29K | `bash h29k.sh` | 启用 | `lede-h29k/bin/targets/rockchip/armv8/` |
| 树莓派 4 | `bash rpi4.sh` | 启用 | `lede-rpi4/bin/targets/bcm27xx/bcm2711/` |
| x86-64 | `bash x86op.sh` | 关闭 | `lede-x86/bin/targets/x86/64/` |

三个脚本支持相同的选项。以树莓派 4 为例，默认使用全部可用的 CPU 线程编译。

```bash
bash rpi4.sh --print-seed    # 离线查看配置
bash rpi4.sh --config-only   # 联网更新源码和 feeds，生成并检查 .config
JOBS=8 bash rpi4.sh          # 用 8 个并行任务编译
```

各设备独立保存源码、配置、工具链和编译结果。新建工作目录通过软链接共用 `openwrt_script/dl/` 下载缓存，已有的本地 `dl/` 保持原样。

脚本根据设备和软件包选项生成 `.config`。公共软件包在 `common.sh` 的 `ADD` 和 `DROP` 中维护。设备专属配置写在对应的入口脚本里，H29K 的无线设置和 AIC8800 SDIO 补丁只在 `h29k.sh` 中处理。

三种固件都启用独立的 `dmesg` 并关闭 BusyBox 同名命令。刷机后运行 `dmesg --version` 应看到 `util-linux`。

## 保留配置升级固件

升级前先将重要配置备份到电脑，确认当前系统有 `/rom` 目录，再将与设备匹配的升级镜像上传到路由器。以 `/tmp/firmware.img.gz` 为例，在路由器上执行以下命令，镜像检查通过后才会开始升级。

```sh
sysupgrade -T /tmp/firmware.img.gz && sysupgrade -u -k /tmp/firmware.img.gz
```

保留配置升级时请同时使用 **`-u -k`**，不要加 `-n`。

- `-u` 跳过与当前 `/rom` 中同路径文件内容相同的备份项。已修改的配置仍会按备份规则保留。没有 `/rom` 的系统无法使用此参数。
- `-k` 将已安装软件包清单保存到备份中的 `/etc/backup/installed_packages.txt`，不会自动重装这些软件包。

如保留了原有网络配置，升级后请继续使用原 LAN 地址访问设备。

## H29K 首次写入 eMMC

确认目标设备为 `/dev/mmcblk0` 并备份数据后再写入。此操作会覆盖该设备上的数据。

```bash
dd if=openwrt-rockchip-armv8-hinlink_opc-h29k-squashfs-sysupgrade.img of=/dev/mmcblk0 bs=4M conv=fsync
sync
```
