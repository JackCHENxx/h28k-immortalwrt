# HINLINK H28K / ImmortalWrt 自动构建

给 **HINLINK H28K**（Seeed LinkStar-H28K，RK3528，2×千兆口，2GB LPDDR4X + 8GB eMMC）编译 ImmortalWrt，
跟随 ImmortalWrt **最新 stable release**（当前 `v25.12.2`）。ImmortalWrt 还没收录这块板子，
本仓库把 OpenWrt 主线的 H28K 支持原样回移到 release 分支上。

## 三个版本

| 版本 | 内容 | Release | 配置 |
| --- | --- | --- | --- |
| **纯净版** | 官方默认包集合 + 板级支持，零自研脚本、零调优 | [`h28k-pure`](../../releases/tag/h28k-pure) | `config/h28k.config` |
| **纯净版 + 角色切换** | 纯净版 + `luci-app-netmode`（一条命令改完主/旁那几项，换线仍手动），其余不动 | [`h28k-netmode`](../../releases/tag/h28k-netmode) | 上面那份 + `config/h28k-netmode.extra` |
| **全功能版** | 再加 WireGuard、开机调优与插件生态 | [`h28k-experience`](../../releases/tag/h28k-experience) | `config/h28k-experience.config` |

**选哪个**：一直是旁路由、不折腾 → 纯净版；会来回换主/旁角色 → 角色切换版（区别只在切换成本，见下）；要 Docker / 代理 / tailnet → 全功能版。

**三版都能当主路由**，而且纯净版**出厂就是主路由形态**：LAN `192.168.1.1`、DHCP 开着、wan zone masq 开着，
PPPoE 客户端（`ppp` / `ppp-mod-pppoe` / `kmod-pppoe` / `luci-proto-ppp`）三版都内置，WAN 协议选 PPPoE 填账号就能拨号。
`netmode` 省的是**来回切**：切旁路由要手改四处（LAN IP、关 DHCP、关 RA、禁 WAN），切回来再改一遍；它把两套参数收成两条命令，带 30 秒自检和备份回滚。

角色切换版不是第三份 seed，而是「纯净版 seed + 一行叠加」，两份的官方包集合永远同步，只有
`CONFIG_PACKAGE_luci-app-netmode=y` 这一行不同。全功能版额外装：Argon 主题、Samba、磁盘/文件管理、
DLNA、UPnP、DDNS、WOL、SQM、mwan3、流量统计、frp、Tailscale、Docker/Dockerman、OpenClash
（OpenClash 默认 `enable=0`，不启用就不接管 nftables；PassWall/HomeProxy 与它互斥，不预装）。

## 产物

```
immortalwrt-rockchip-armv8-hinlink_h28k-squashfs-sysupgrade.img.gz   # 整盘镜像，约 17MB
h28k-kmods-<vermagic>.tar.gz                                        # 本次构建的内核模块
kmods-index.txt  build-info.txt  sha256sums.txt
```

- 下载后先 `sha256sum -c sha256sums.txt`，再解压刷写。
- 只发 squashfs。编译也会生成 ext4 变体，但只给 CI 拆镜像自检用（`debugfs` 读不了 squashfs），不上传。
- 分区 kernel 64MB / rootfs **4GB**，8GB eMMC 留约 3.2GiB 未分配；LuCI 没有“扩 overlay”按钮，再扩要手工 `parted` + `resize2fs`。
- LAN 用 OpenWrt 官方默认 `192.168.1.1`，DHCP 池官方默认 `.100–.249 / 12h`（只有全功能版的调优脚本会改成 `.38–.243 / 24h`）。

**kmods 为什么要自己发**：每个 kmod 都硬依赖 `kernel (= 6.12.x~<vermagic>-r1)`，vermagic 是内核
`.config` 里所有 `=y/=m` 行的 md5。只要多选一个 kmod 哈希就变，官方那份 kmods 直接 `breaks`。
所以每次构建都把自己编出来的 kmod 打成一包同批发，**刷哪版就用哪版的 tar**：

```sh
cd /tmp && tar -xzf h28k-kmods-<vermagic>.tar.gz
apk add --allow-untrusted /tmp/kmod-*.apk
```

tar 里有蓝牙（`kmod-btusb`/`kmod-bluetooth`）、USB 串口（ch341/ftdi/cp210x/acm）、USB 网卡
（cdc-ether/rndis）、UAS、HID 以及镜像内建的全部 kmod，共 88 个。这些在 seed 里是 `=m`：
编成包但不进 rootfs，所以纯净版镜像内容不受影响。

## 构建

**GitHub Actions（推荐，40–70 分钟）**：Actions → `Build ImmortalWrt for HINLINK H28K` → 选 variant →
跑完自动发 Release。定时任务每周四 04:00 / 08:00 / 12:00（北京时间）各跑一次，三版独立比对指纹，没变化直接跳过。

**本机**（Linux x86_64，≥4 核 / ≥4GB 内存 / ≥30GB 磁盘）：

```bash
./build.sh                          # 纯净版，自动取最新 release
TAG=v25.12.2 ./build.sh             # 指定上游版本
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

1. **SD 卡**：`gunzip` 出 `.img`，`dd if=xxx.img of=/dev/sdX bs=4M conv=fsync` 或 balenaEtcher 写入，插卡上电即从 TF 启动。
2. **写 eMMC**：从 SD 启动后 `dd if=/tmp/xxx.img of=/dev/mmcblk0 bs=4M conv=fsync`；或 Maskrom + RKDevTool（Loader 选 `H28K-Boot-Loader.bin`）。
3. 网线接 **eth0（LAN）**，等 1–2 分钟，浏览器开 `192.168.1.1`。串口 `1500000 8N1`。

要点：镜像自带 U-Boot（sector 64），**刷写中断电可能变砖**，用 DC 口供电别只靠 Type-C；
eMMC 原系统会被整盘覆盖，先备份；默认 root 空密码，刷完先设密码。

## 角色切换（手动）

角色切换版与全功能版带 `luci-app-netmode`：LuCI → 网络 → **网络向导**，两张卡片。

| 卡片 | 做什么 | 命令 |
| --- | --- | --- |
| 旁路由 | 探测上游网关 → 同网段挑空闲地址（优先 `.10`）→ 关 DHCP/RA、禁 WAN、LAN 侧 masq | `netmode --yes bypass [主路由IP] [本机IP]` |
| 主路由 | LAN 回 `192.168.1.1`、开 DHCP、WAN 走 PPPoE 或 DHCP | `netmode --yes router` / `netmode setup pppoe <账号> <密码>` |

其他常用：`netmode status` / `netmode lanip <IP>` / `netmode restore`（回滚上次备份，存 `/etc/netmode-backup`，保留 5 份）。

**纯手动，纯本机**：不探测别的设备、不发 SSH、不自动切换。用法是先在这台机器上点「主路由」改好本机状态，
再自己换线/换机位。两个前提：

1. **PPPoE 会话互斥**：同一账号不能两台同时拨，切之前先让原主路由断开（`ppp`/`ppp-mod-pppoe`/`kmod-pppoe` 三版都内置）。
2. **WAN 侧要能看见光猫**：WAN 现在如果挂在主路由 LAN 口上，PPPoE 报文出不去三层，接管时要接到光猫或同二层交换机。

脚本改网络前默认要确认，非交互场景加 `NETMODE_YES=1`；应用后 30 秒自检，不过就自动回滚。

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

`adapt.py` 按结构定位（不靠相邻字符串），幂等，重复执行只跳过；上游哪天自己收录了 H28K，脚本会
**停下要求人工合并**，确认沿用本套件才加 `--force`。

## 维护

- **构建前指纹门禁**：上游 tag、5 个 feed 锁定 commit、本仓库 commit、seed（含 `SEED_EXTRA`）的哈希，
  与 Release 里 `build-info.txt` 一致就跳过编译。强制重编：手动触发勾 `force`。
- **发布前镜像自检**（`scripts/verify_image.sh`）：U-Boot 在 sector 64、dtb 是 `hinlink_h28k`、rootfs 4096MB、
  `/usr/bin/netmode` 在三版里的有无、默认 DHCP 池、必要包齐全。任何一项不符，Release 不发。
- **盯上游收编进度**：`./scripts/check-upstream-device.py`（退出码 0=未支持 / 10=已支持 / 12=疑似改名 / 3=取不到数据），
  `watch-upstream.yml` 每天跑一次，命中就开 issue。仓库 60 天无提交时 GitHub 会暂停定时任务，手动跑一次即恢复。
- **设备侧脚本** `scripts/device/tailnet-dns.sh`：让 LAN 客户端解析 tailnet 名字（`--check` 比对基线、`--rebuild` 重建）。

## 已知边界

- 旁路由不接管 IPv6：主路由直接发 IPv6 的流量会绕过本机。
- 旁路由默认在 LAN 侧 SNAT；想让上游看到真实客户端 IP 就关掉 lan zone 的 masq，代价是回程不再经过本机。
- 切模式只 reload 服务，已建立的连接可能短暂中断。
- 从 2GB 分区的旧固件 sysupgrade 上来，overlay 不会自动长到 4GB，要重刷整盘镜像。
