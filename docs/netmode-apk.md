# luci-app-netmode 独立安装包

一个包装进任何 OpenWrt 25.12+ / ImmortalWrt 25.12+ 系统，就能得到「主路由 / 旁路由」手动一键切换，不必再用本仓库的三版整机固件。

## 包里有什么

| 文件 | 作用 |
| --- | --- |
| `/usr/bin/netmode` | 切换与参数配置主脚本（`status` / 各类 apply） |
| `/usr/bin/h28k-mode` | 兼容入口，等同 `netmode` |
| `/usr/lib/netmode/dhcp-probe.sh` | 判断上游是否在发 DHCP、网段是多少 |
| `/usr/share/luci/menu.d/luci-app-netmode.json` | 菜单：一级菜单 **网络向导**（`admin/netmode`）；WireGuard 设置（仅当系统里有 `/usr/bin/wgctl` 才显示） |
| `/usr/share/rpcd/acl.d/luci-app-netmode.json` | LuCI 调用权限 |
| `/www/luci-static/resources/view/netmode/guide.js` | 向导页（模式选择 + 参数表单 + 固件更新横幅/设置） |
| `/www/luci-static/resources/view/netmode/wireguard.js` | WireGuard 设置页 |
| `/etc/config/h28k-upgrade` | 固件更新设置默认值（`mirror 'off'`，conffile） |

依赖只有 `luci-base`。脚本对防火墙只走 `uci` + fw4 reload，不直接调 `iptables`/`nft`，所以在 fw4 和旧版 fw3 的设备上都能跑。外部命令只用 `uci`、`ip`（busybox 自带）。

## 安装

```sh
# 1. 传包
scp luci-app-netmode-1.0-r6.apk root@192.168.1.1:/tmp/

# 2. 装（包未签名，必须带 --allow-untrusted）
apk add --allow-untrusted --force-reinstall /tmp/luci-app-netmode-1.0-r6.apk

# 3. 清 LuCI 缓存并重启 rpcd，让新菜单和 ACL 生效
rm -rf /tmp/luci-indexcache* /tmp/luci-modulecache
/etc/init.d/rpcd restart
```

然后刷新浏览器（静态资源带 `?v=` 参数，`Cmd/Ctrl+Shift+R` 常常不够，要清一次浏览器缓存），菜单出现在左侧一级菜单 **网络向导**（路径 `/cgi-bin/luci/admin/netmode`；系统装了 `wireguard-tools` 时在 **网络 → WireGuard 设置** 另有入口）。

## 卸载

```sh
apk del luci-app-netmode
rm -rf /tmp/luci-indexcache* /tmp/luci-modulecache
/etc/init.d/rpcd restart
```

## 固件更新设置（只对 H28K 固件有意义）

向导页底部的「固件更新设置」（GitHub 加速前缀）和顶部「有新固件」横幅依赖 `/usr/bin/fw-upgrade.sh`：
装在本仓库三版固件上就有；装到别的设备上时这块自动隐藏，不会报错。
加速可选常用（gh-proxy.com / ghproxy.net / gh-proxy.org）或自定义 `https://…` 前缀，保存在 `/etc/config/h28k-upgrade`。

## 使用边界

- 切成旁路由会把本机 LAN 地址换成上游网段里的空闲地址（优先 `10`），并关闭本机 DHCP；旁路由参数页可自填 DNS（空格/逗号分隔多个 IPv4），默认阿里 DNS `223.5.5.5,223.6.6.6`（`netmode setup bypass <主路由IP> [本机IP] [DNS]`）。切回主路由回到 `192.168.1.1` 并开 DHCP。切换后当前连接的地址会变，需要按新地址重新进 LuCI。
- 1.0-r5 起写 LAN IPv4 会同时写入 `netmask`（并可从 `ipaddr` 的 `/prefix` 解析）；旧版 r4 及以前会丢掉 `/24`，导致旁路由后 `br-lan` 变 `/32`、IPv4 ping/TCP 全断（IPv6 链路本地仍能开 LuCI），已在 r5 修复。
- 1.0-r6：网络向导移到 LuCI 一级菜单；旁路由参数页增加 DNS 输入框，默认阿里 DNS `223.5.5.5,223.6.6.6`，可自定义多个（界面用逗号分隔，写入 UCI 时为空格分隔）。
- 覆盖安装同版本或旧版本请带 `--force-reinstall`：`apk add --allow-untrusted --force-reinstall /tmp/luci-app-netmode-1.0-r6.apk`。
- 「宽带拨号」模式要求设备上有 `ppp` + `ppp-mod-pppoe`（官方镜像默认没装，需要时 `apk add ppp ppp-mod-pppoe`）。
- WireGuard 页按 `/usr/bin/wgctl` 是否存在门控（`menu.d` 里 `depends.fs` 检查可执行文件）—— 没有 `wireguard-tools` 时不显示入口，也不报错。
- 全部动作手动触发，不做自动探测、不发跨设备 SSH。

## 自己构建

```sh
./scripts/pack-netmode-apk.sh          # 产出 dist/luci-app-netmode-<version>-r<release>.apk
```

脚本从 `package/luci-app-netmode/Makefile` 读版本号，按与 Makefile 相同的文件清单铺目录，再用 `apk mkpkg` 生成包。

需要 Linux 主机（或容器）：`apk.static` 是 ELF 二进制，macOS 上跑不了。脚本在没有 apk 的机器上会自动从 Alpine 取 `apk-tools-static` 到 `.cache/apk-tools`。

### 为什么必须用 apk mkpkg

apk-tools 3.x 不认 v2 包（tar.gz 里放 `.PKGINFO`），装上会直接报：

```
ERROR: /tmp/luci-app-netmode-1.0-r6.apk: v2 package format error
```

v3 的容器以 `ADBd` 开头（ADB 格式），普通 `tar` 造不出来，只能用 `apk mkpkg` 生成。脚本最后会校验前 4 字节是不是 `ADBd`，防止悄悄产出一个装不上的包。

## 已验证的环境

ImmortalWrt 25.12.3 / apk-tools 3.0.5 / aarch64（HINLINK H28K），1.0-r5 实测：

- `apk add --allow-untrusted --force-reinstall` 覆盖安装成功（`Upgrading luci-app-netmode (1.0-r4 -> 1.0-r5)`）
- `apk info -L` 列出全部文件
- `netmode status` 正常输出当前模式，旁路由 LAN 掩码为 `/24`、IPv4 路由与 DNS 正常
- 网络 → 网络向导菜单出现（r5 及以前）；WireGuard 设置只在有 `/usr/bin/wgctl` 的机器上出现（1.0-r4 起按可执行文件门控）
- 未登录访问 `/cgi-bin/luci/admin/network/netmode` 返回 403（路由存在，被 LuCI 鉴权拦住）

1.0-r6（一级菜单 `admin/netmode`、旁路由 DNS 自定义、默认阿里 DNS）已完成离线回归测试与静态审计，尚未重新打包上机实测。
