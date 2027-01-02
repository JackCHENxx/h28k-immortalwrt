# HINLINK H28K / ImmortalWrt 自动构建

给 **HINLINK H28K**（Seeed LinkStar-H28K，RK3528，2×千兆口，2GB LPDDR4X + 8GB eMMC）编译 ImmortalWrt，
跟随 ImmortalWrt **最新 stable release**（当前 `v25.12.3`）。ImmortalWrt 还没收录这块板子，
本仓库把 OpenWrt 主线的 H28K 支持原样回移到 release 分支上。

## 三个版本

| 版本 | 适用 | 内容 | Release | 配置 |
| --- | --- | --- | --- | --- |
| **纯净版** | 一直当旁路由 | 官方默认包集合 + 板级支持 + Argon 主题，零自研、零调优 | [`h28k-pure`](../../releases/tag/h28k-pure) | `config/h28k.config` |
| **纯净版 + 角色切换** | 偶尔顶上去当主路由 | 纯净版 + `luci-app-netmode`（切旁路由四处一条命令，带自检回滚） | [`h28k-netmode`](../../releases/tag/h28k-netmode) | 上面那份 + `config/h28k-netmode.extra` |
| **全功能版** | Docker / 代理 / tailnet | 再加 WireGuard、开机调优与插件生态 | [`h28k-experience`](../../releases/tag/h28k-experience) | `config/h28k-experience.config` |

三版都能当主路由：出厂即 LAN `192.168.1.1` + DHCP + masq + PPPoE 客户端。

角色切换版不是第三份 seed，而是「纯净版 seed + 一行叠加」，两份的官方包集合永远同步，只有
`CONFIG_PACKAGE_luci-app-netmode=y` 这一行不同。三版统一使用 **Argon 主题**（默认主题和登录页都是），
不再用官方 bootstrap。全功能版额外装：Samba、磁盘/文件管理、DLNA、UPnP、DDNS、WOL、SQM、mwan3、
流量统计、frp、Tailscale、Docker/Dockerman、OpenClash（OpenClash 默认 `enable=0`，不启用就不接管
nftables；PassWall/HomeProxy 与它互斥，不预装）。

## 产物

```
immortalwrt-rockchip-armv8-hinlink_h28k-emmc-squashfs-sysupgrade.img.gz   # 64MB + 4GB，写 eMMC 或任意 SD
immortalwrt-rockchip-armv8-hinlink_h28k-sd8g-squashfs-sysupgrade.img.gz   # 64MB + 8GB，写 ≥8GB SD
h28k-kmods-<vermagic>.tar.gz                                              # 本次构建编出的内核模块（含已内置模块）
kmods-index.txt  build-info.txt  sha256sums.txt
```

- 下载后先 `sha256sum -c sha256sums.txt`，再解压刷写。
- 只发 squashfs。编译也会生成 ext4 变体，但只给 CI 拆镜像自检用（`debugfs` 读不了 squashfs），不上传。
- 一轮编译同时出两种分区：`build.sh` 跑一次全量，再按 `LAYOUTS` 只重打包镜像（不重编包）。两份镜像的内核、包、配置完全一样，kmods 通用。
- `emmc`：64MB + 4GB，overlay 约 3.9GB，板载 eMMC（实际 7456MiB）装得下。
- `sd8g`：64MB + 8GB，overlay 约 7.9GB，装 docker 也够；8GB 分区表超出 eMMC 容量，只能写 ≥8GB 的 SD 卡。
- LAN 用 OpenWrt 官方默认 `192.168.1.1`，DHCP 池官方默认 `.100–.249 / 12h`（只有全功能版的调优脚本会改成 `.38–.243 / 24h`）。

**常用内核模块全部内置（`=y`）**：每个 kmod 都硬依赖 `kernel (= 6.12.x~<vermagic>-r1)`，vermagic 是内核
`.config` 里所有 `=y/=m` 行的 md5，自编译固件永远对不上官方 kmods 源。所以常用 kmod 一律直接编进镜像
（见 `config/h28k.config`），设备上 `apk add tailscale`（要 `kmod-tun`）、docker（要 `kmod-veth` /
`kmod-br-netfilter`）、OpenClash、USB 网卡/4G 网卡、蓝牙、USB 串口、打印机、NAS 文件系统、SQM
都能直接成功，不会再出现 `kmod-tun (no such package)`。清单：tun、veth、br-netfilter、macvlan、
nft-tproxy/socket、sched-core/cake、ifb、fs-vfat/exfat/ntfs3、fuse、usb2/ohci/hid/hid-generic、
usb-storage-uas、usb-serial(+ch341/ftdi/cp210x/option)、usb-acm、usb-net(+cdc-ether/rndis/cdc-ncm/
cdc-eem/cdc-mbim/qmi-wwan/ipheth/asix)、usb-printer、bluetooth/btusb。

Release 上的 `h28k-kmods-<vermagic>.tar.gz` 是同一次构建编出的 kmod apk 打包（内置模块也在里面，
离线重装用），日常不需要装；vermagic 必须与镜像一致，**刷哪版就用哪版的 tar**：

```sh
cd /tmp && tar -xzf h28k-kmods-<vermagic>.tar.gz
apk add --allow-untrusted /tmp/kmod-*.apk
```

## 构建

**GitHub Actions（推荐，40–70 分钟）**：Actions → `Build ImmortalWrt for HINLINK H28K` → 选 variant →
跑完自动发 Release。定时任务每周四 04:00 / 08:00 / 12:00（北京时间）各跑一次，三版独立比对指纹，没变化直接跳过。

**本机**（Linux x86_64，≥4 核 / ≥4GB 内存 / ≥30GB 磁盘）：

```bash
./build.sh                          # 纯净版，自动取最新 release
TAG=v25.12.3 ./build.sh             # 指定上游版本
JOBS=8 ./build.sh                   # 并行度
./build.sh --prepare-only           # 只准备源码+补丁+.config，不编译
SKIP_FEEDS=1 ./build.sh             # 复用已装好的 feeds

VARIANT=netmode CONFIG_SEED=config/h28k.config \
  SEED_EXTRA=config/h28k-netmode.extra ./build.sh
VARIANT=experience CONFIG_SEED=config/h28k-experience.config ./build.sh
```

想加包就直接改 seed（`CONFIG_PACKAGE_xxx=y`），或 `--prepare-only` 后 `make menuconfig` 手挑。
源码树在 `.build/immortalwrt`，产物在 `out/`。

## 刷机（H28K）

1. **SD 卡**：`gunzip` 出 `.img`，`dd if=xxx.img of=/dev/sdX bs=4M conv=fsync` 或 balenaEtcher 写入，插卡上电即从 TF 启动。卡 ≥8GB 用 `sd8g`，小卡用 `emmc`。
2. **写 eMMC**：只能用 `emmc` 那份（8GB 分区表超出 7456MiB）。从 SD 启动后 `dd if=/tmp/xxx.img of=/dev/mmcblk0 bs=4M conv=fsync`；或 Maskrom + RKDevTool（Loader 选 `H28K-Boot-Loader.bin`）。
3. 网线接 **eth0（LAN）**，等 1–2 分钟，浏览器开 `192.168.1.1`。串口 `1500000 8N1`。

要点：镜像自带 U-Boot（sector 64），**刷写中断电可能变砖**，用 DC 口供电别只靠 Type-C；
eMMC 原系统会被整盘覆盖，先备份；默认 root 空密码，刷完先设密码。

## 升级（设备上一条命令）

刷过一次之后就不必再拿卡去写了，直接在设备上：

```sh
curl -fsSL https://raw.githubusercontent.com/JackCHENxx/h28k-immortalwrt/main/scripts/fw-upgrade.sh \
  | sh -s -- experience
```

它按 Release 取最新镜像 → `sha256sums.txt` 校验 → `sysupgrade` 刷写（默认保留配置），
指纹没变就直接退出，不会白刷；`emmc` / `sd8g` 按当前启动介质容量自动挑。细节与边界见 `docs/upgrade.md`。

镜像自带**每日检查**（crontab 04:15 跑 `fw-upgrade.sh --check`）：有新构建只写 syslog + 在网络向导页顶部出横幅，
点「立即升级」才刷，不会自动刷。GitHub 直连不稳时可在网络向导页底部「固件更新设置」选 ghproxy 类加速前缀
（常用 `gh-proxy.com` / `ghproxy.net` / `gh-proxy.org` 或自定义 `https://…` 前缀），脚本对应 `--mirror` 与
`/etc/config/h28k-upgrade`；加速站不通自动回退直连 github.com。

## 角色切换（手动）

角色切换版与全功能版带 `luci-app-netmode`：LuCI 一级菜单 **网络向导**（`/cgi-bin/luci/admin/netmode`），三张卡片 + 一个「自动检测并适配」按钮。旁路由参数页可以自填 DNS，默认是阿里 DNS（`223.5.5.5` / `223.6.6.6`，多个用空格或逗号分隔）。

| 卡片 | 做什么 | 命令 |
| --- | --- | --- |
| 宽带拨号连接 | WAN 走 PPPoE 拨号，本机做主路由（LAN `192.168.1.1` + DHCP + NAT） | `netmode setup pppoe <账号> <密码>` |
| 连接现有路由器 | WAN 自动获取上级地址，本机做主路由 | `netmode --yes router` |
| 配置为旁路由 | 探测上游网关 → 同网段挑空闲地址（优先 `.10`）→ 关 DHCP/RA、禁 WAN、LAN 侧 masq；DNS 默认阿里、可自定义 | `netmode --yes bypass [主路由IP] [本机IP] [DNS]` |

不确定选哪个时点「自动检测并适配」（`netmode --yes auto`）：看 WAN 有没有插线、LAN 口有没有别的主路由在发 DHCP，自己决定走主路由还是旁路由，判断不了就不改，改完自检不过自动回滚。

其他常用：`netmode status` / `netmode lanip <IP>` / `netmode restore`（回滚上次备份，存 `/etc/netmode-backup`，保留 5 份）。

**纯手动，纯本机**：不探测别的设备、不发 SSH、不自动切换。用法是先在这台机器上点「主路由」改好本机状态，
再自己换线/换机位。两个前提：

1. **PPPoE 会话互斥**：同一账号不能两台同时拨，切之前先让原主路由断开（`ppp`/`ppp-mod-pppoe`/`kmod-pppoe` 三版都内置）。
2. **WAN 侧要能看见光猫**：WAN 现在如果挂在主路由 LAN 口上，PPPoE 报文出不去三层，接管时要接到光猫或同二层交换机。

脚本改网络前默认要确认，非交互场景加 `NETMODE_YES=1`；`auto` 模式应用后 30 秒自检，不过就自动回滚。手动 `bypass/router/lanip` 不自动回滚：切换后旧地址必然断开，按新地址重新访问即可；若新地址不通，把电脑接回 LAN 口用旧地址或串口执行 `netmode restore` 恢复上次备份。

> 切换后如果 **IPv4 ping/TCP 全不通、但 IPv6 链路本地地址还能打开 LuCI**，先看 `ip -4 addr show br-lan` 是不是 `/32`：
> 本固件默认用 `network.lan.ipaddr='192.168.1.1/24'` 且不写 `netmask`，旧版 `luci-app-netmode`（1.0-r4 及以前）
> 覆盖 `ipaddr` 时会丢掉 `/24`，导致 `br-lan` 变 `/32`、路由表为空。1.0-r5 起写 LAN 地址统一走 `set_lan_ipv4`
> 并同时写入 `netmask`，`scripts/test_netmode.sh` 与 `scripts/verify_image.sh` 都会拦截回归。

**不刷整机固件也能用**：`luci-app-netmode` 能单独打成 apk，装进任何 OpenWrt 25.12+ / ImmortalWrt 25.12+ 系统。
`./scripts/pack-netmode-apk.sh` 产出 `dist/luci-app-netmode-<ver>.apk`，设备上 `apk add --allow-untrusted` 即可；
依赖、卸载、以及为什么必须用 `apk mkpkg`（tar 打的 v2 包会被 apk-tools 3.x 拒绝）见 [docs/netmode-apk.md](docs/netmode-apk.md)。

## 全功能版额外做了什么

- **调优（首次开机一次，只对 `hinlink,h28k` 生效）**：zram 按内存自适应（2GB→1536MB，4GB→3072MB）、`swappiness=80`、
  `packet_steering=1`、`flow_offloading=1`、DHCP 池改 `.38–.243 / 24h`。限速（SQM）前记得关掉 flow offloading。
- **WireGuard 服务端**：`wg0` `10.0.0.1/24`、UDP 51820、MTU 1420，首次开机生成密钥，**没有任何 peer**，
  所以默认谁连不进来。LuCI「网络 → WireGuard 设置」或 `wgctl status|apply|peer-add|client-conf`。
  旁路由模式下 WAN 是禁用的，外网连不进来（预期）；RK3528 实测 200–400Mbps。
- **netmode 每次开机重刷 LuCI 的一键按钮**（`netmode-luci-cmds`），升级保留配置也不会“点了没反应”。

## 对上游的改动（6 处，全部纯插入）

| # | 位置 | 内容 |
| --- | --- | --- |
| 1 | `files/rk3528-hinlink-h28k.dts` | 板级 dts，与上游 Linux 只差 7 行 LED 别名，由 image 系统编译 |
| 2 | `image/armv8.mk` | `Device/hinlink_h28k` 设备定义 |
| 3 | `board.d/02_network` | LAN/WAN（`eth0`/`eth1`）声明 |
| 4 | `board.d/02_network` | MAC 从 eMMC CID 派生（wan 用原值，lan +1） |
| 5 | `board.d/01_leds`、`hotplug.d/net/40-net-smp-affinity` | WAN/LAN LED、eth0/eth1 绑核 |
| 6 | `package/boot/uboot-rockchip` | U-Boot 目标 + 板级补丁（与 OpenWrt 主线逐字节一致） |

三版还会统一投放 `/etc/uci-defaults/99-h28k-upgrade-pref`：首次开机把
`attendedsysupgrade.client.login_check_for_upgrades` 预设为 `1`，打开状态页不再弹窗询问是否检查更新（保持在线检查）。

`adapt.py` 按结构定位（不靠相邻字符串），幂等，重复执行只跳过；上游哪天自己收录了 H28K，脚本会
**停下要求人工合并**，确认沿用本套件才加 `--force`。

## 维护

- **构建前指纹门禁**：上游 tag、5 个 feed 锁定 commit、本仓库 commit、seed（含 `SEED_EXTRA`）的哈希，
  与 Release 里 `build-info.txt` 一致就跳过编译。强制重编：手动触发勾 `force`。
- **发布前镜像自检**（`scripts/verify_image.sh`，对两个 layout 各跑一遍）：U-Boot 在 sector 64、dtb 是 `hinlink_h28k`、
  rootfs 分区大小（`emmc` 4096MB / `sd8g` 8192MB）、`/usr/bin/netmode` 在三版里的有无、写 LAN 地址必须统一走
  `set_lan_ipv4` 并落 `netmask`、旁路由 DNS 默认阿里可自定义、网络向导在一级菜单 `admin/netmode`、
  首次开机更新检查预设、默认 DHCP 池、apk 源里 `video` 已注释、必要包齐全。任何一项不符，Release 不发。
  工作流 preflight 还会先跑 `scripts/test_netmode.sh`（离线 mock `uci` 的掩码回归测试）。
- **盯上游收编进度**：`./scripts/check-upstream-device.py`（退出码 0=未支持 / 10=已支持 / 12=疑似改名 / 3=取不到数据），
  `watch-upstream.yml` 每天跑一次，命中就开 issue。仓库 60 天无提交时 GitHub 会暂停定时任务，手动跑一次即恢复。
- **设备侧脚本** `scripts/device/tailnet-dns.sh`：让 LAN 客户端解析 tailnet 名字（`--check` 比对基线、`--rebuild` 重建）。

## 已知边界

- 旁路由不接管 IPv6：主路由直接发 IPv6 的流量会绕过本机。
- 旁路由默认在 LAN 侧 SNAT；想让上游看到真实客户端 IP 就关掉 lan zone 的 masq，代价是回程不再经过本机。
- 切模式只 reload 服务，已建立的连接可能短暂中断。
- 分区表随镜像走：从一种 layout 刷到另一种会整盘重写（`/etc/config` 仍保留），手工 `parted` 扩出来的余量会消失。
- `sd8g`（64MB+8GB）写不进板载 eMMC（7456MiB），eMMC 场景只能用 `emmc`。
- 两种 layout 分两次 `make`：第一轮全量，之后只重打包镜像；上游若改了 image 依赖，第二轮可能变长。
