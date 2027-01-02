# 一条命令升级（设备上）

`scripts/fw-upgrade.sh` 在路由器上跑，从本仓库 Release 取某个版本的最新镜像，用发布出来的
`sha256sums.txt` 校验，再交给 `sysupgrade`。省掉「在电脑上下载 → 传上去 → LuCI 点上传」这套动作。

## 两种分区，脚本自己认

同一版 Release 里有两份镜像，只有 rootfs 分区大小不同，内核、包、配置完全一样（kmods 通用）：

| layout | 分区 | 适合 | overlay |
| --- | --- | --- | --- |
| `emmc` | 64MB + 4GB | 板载 eMMC（实际 7456MiB）或任意 SD 卡 | 约 3.9GB |
| `sd8g` | 64MB + 8GB | ≥8GB 的 SD 卡 | 约 7.9GB |

不指定时，脚本用 `export_bootdevice`（和 `sysupgrade` 同一套逻辑：按 `root=PARTUUID` 反查
MBR 磁盘签名）找到当前启动介质，容量 ≥8300MiB 就取 `sd8g`，否则 `emmc`。
输出里会带 `(auto, mmcblk1, 30528MiB)` 这样的来源；**探测不到时它会标明 `auto-detect failed`：
`--check` 照常跑，但真正刷写会拒绝并要求显式 `--layout emmc|sd8g`**，不会盲刷成 4GB 分区。

## 用法

```sh
fw-upgrade.sh                    # 升级当前固件对应的版本（读 /etc/h28k-variant，缺省 experience），layout 自动
fw-upgrade.sh netmode            # 角色切换版
fw-upgrade.sh pure               # 纯净版
fw-upgrade.sh --layout sd8g      # 强制用 8GB 那份
fw-upgrade.sh --check            # 只看远端有没有比本机新的构建，不下载镜像
fw-upgrade.sh --force            # 指纹相同也强制重刷
fw-upgrade.sh --no-keep          # 不保留 /etc/config（sysupgrade -n）
fw-upgrade.sh --mirror gh-proxy # 本次下载走 GitHub 加速前缀（off / 预设名 / https://…）
```

不想把脚本拷到设备上，也可以直接远程跑：

```sh
curl -fsSL https://raw.githubusercontent.com/JackCHENxx/h28k-immortalwrt/main/scripts/fw-upgrade.sh \
  | sh -s -- experience
```

脚本按顺序找 `curl` / `wget` / `uclient-fetch`，这三种在 ImmortalWrt 各版本里至少有一个。

## 它怎么判断「有没有新版本」

Release 里的 `build-info.txt` 带一行 `fingerprint: <64 位 sha>`（由仓库 commit、配置种子、
上游 tag、feeds 锁定 commit 一起算出来）。脚本把它记在 `/etc/h28k-upgrade.last`：

- 指纹相同 → 还是同一版，直接退出（`--force` 可绕过）
- 指纹变了 → 下载 + 校验 + 刷

所以定时构建（每周四三轮兜底）如果什么都没改，不会让你白刷一遍。

## 每日检查与页面提示（只提示，不自动刷）

镜像里自带 `/etc/h28k-variant`（本版 variant）与 `/etc/h28k-build`（构建指纹，没刷写记录时的对照基线），
`/etc/crontabs/root` 每天 04:15 跑一次 `fw-upgrade.sh --check`：

- 结论写进 `/etc/h28k-upgrade.status`（`checked / variant / layout / remote / built / last / state`）
- 发现新构建时记一条 syslog（`logread -e h28k-upgrade`）
- 带 `luci-app-netmode` 的两版（netmode / experience）在**一级菜单「网络向导」**页顶部出横幅，
  点「立即升级」才下载 + 校验 + `sysupgrade`；纯净版只有 syslog
- 首次开机由 `/etc/uci-defaults/99-h28k-upgrade-pref` 预设 `attendedsysupgrade.client.login_check_for_upgrades='1'`，
  三版都不会弹窗问是否检查更新（保持在线检查，只提示不自动刷）
- 没刷写记录时用 `/etc/h28k-build` 的指纹当基线，刷完把新指纹记在 `/etc/h28k-upgrade.last`

`--check` 永远不刷写。下载失败（没网 / 代理不通）只是当次没结论：保留上一次的状态文件，
只在 syslog 记一行，不会出假提示。

## GitHub 下载加速（ghproxy 类前缀）

GitHub 直连不稳时，`fw-upgrade.sh` 的下载（`--check` 和刷写都算）可以走 ghproxy 这类加速前缀：
把原始 GitHub 地址拼在前缀后面——

```
https://gh-proxy.com/https://github.com/JackCHENxx/h28k-immortalwrt/releases/download/h28k-experience/build-info.txt
```

优先级：`--mirror` > 环境变量 `H28K_MIRROR` > `/etc/config/h28k-upgrade`，都没配就是 `off`（直连 github.com）。

`/etc/config/h28k-upgrade`（netmode / experience 由 `luci-app-netmode` 带默认值，pure 没这个文件）：

```
config h28k-upgrade 'main'
	option mirror 'off'              # off | gh-proxy | ghproxy-net | gh-proxy-org | custom
	option mirror_url ''             # mirror=custom 时用的前缀
```

| 取值 | 前缀 |
| --- | --- |
| `off`（默认） | 不走加速，直连 github.com |
| `gh-proxy` | `https://gh-proxy.com` |
| `ghproxy-net` | `https://ghproxy.net` |
| `gh-proxy-org` | `https://gh-proxy.org` |
| `custom` | 用 `mirror_url`；`--mirror` 也可直接给 `https://你的前缀` |
| `<url>` | 任何 `http(s)://` 前缀（`--mirror` / `H28K_MIRROR`） |

LuCI：一级菜单「网络向导」页底部「固件更新设置」——下拉选常用加速站（或自定义前缀），「保存」写 uci，
「立即检查」手动跑一次 `--check` 并刷新顶部横幅。

- 加速站下载失败会自动回退直连 github.com 再试一次，输出里有一行 `mirror download failed …, retrying direct`
- 前缀末尾的 `/` 会自动去掉，拼接时补一个 `/`
- 三个预设 2027-01-01 实测可用（`build-info.txt` 与镜像分片都能取到）；公共加速站会时好时坏，失效就换一个或填自定义
- 加速只作用于本脚本的 GitHub 下载，不改路由/系统其他流量；也不依赖 OpenClash 之类的代理端口

## 刷写会做什么

| 事项 | 说明 |
| --- | --- |
| 写入范围 | 分区表来自镜像，整盘重写；手工 `parted` 扩出来的余量会回到 layout 自带的大小 |
| 配置 | 默认保留 `/etc/config`：先打包塞进 p1，首次启动恢复；`--no-keep` 则全新开局 |
| eMMC 安全 | 若当前从 SD 卡启动，`sysupgrade` 只写 SD 卡（目标盘由 `root=` 决定），eMMC 不受影响 |

## 内核模块已内置，升级后不用手工补

自编译固件的 vermagic 与官方 kmod 源对不上，所以常用 kmod（tun、veth、bridge、nft-tproxy、
sched-cake、vfat/exfat/ntfs3、USB 存储/串口/网卡/4G 网卡/蓝牙/打印机…）全部 `=y` 编进镜像，
`apk add tailscale` 等依赖 kmod 的包在设备上可直接装。每次升级带着同一批内核模块走，
**不需要再手工装 `h28k-kmods-*.tar.gz`**；那份 tar 只是同一次构建编出的 kmod apk 打包（含已内置模块，
用于离线重装），vermagic 必须与当前固件完全一致：

```sh
cd /tmp && tar -xzf h28k-kmods-<vermagic>.tar.gz
apk add --allow-untrusted /tmp/kmod-*.apk
```

## 验证到什么程度

- 已在 Linux 上用假 `sysupgrade` 桩跑通全流程：探测 → 下载 → sha256 校验 → 调用顺序 → 指纹落盘
- 三个 Release（`h28k-pure` / `h28k-netmode` / `h28k-experience`）的 `build-info.txt` 与
  `sha256sums.txt` 都能正确解析
- 真机（netmode / sd8g，2027-01-02）跑过 `--check`：正确识别启动卡并输出 `up to date`；
  `auto-detect failed` 时拒绝盲刷、要求显式 `--layout` 的逻辑已用假环境复现
- **真机整轮 `fw-upgrade.sh` 刷写尚未完整跑过**：第一次建议先 `--check` 看输出，再 `--force` 守着串口跑一次
