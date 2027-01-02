#!/bin/bash
# 构建产物自检：不依赖真机，直接把镜像拆开检查关键假设。
# 用途：上游改了 dts/分区/包名/默认配置时，在发布前失败，而不是发出去才发现。
#
# 用法: verify_image.sh <ext4-sysupgrade.img.gz>
# 环境变量（由工作流按 variant 传入）：
#   EXPECT_DHCP_START/EXPECT_DHCP_LIMIT/EXPECT_DHCP_LEASE  镜像里的 DHCP 池（默认版=体验版=官方 100/150/12h，体验版首次开机才被调优脚本改）
#   EXPECT_NETMODE=1       netmode 版/全功能版：角色切换必须内置；0=纯净版，必须没有
#   EXPECT_ROOTFS_MB=8192  rootfs 分区大小（允许 5% 误差）
#   EXPECT_EXTRAS=1        全功能版：检查 wgctl / 调优脚本 / WireGuard 都在镜像里
#   EXPECT_EXTRA="pkg ..." 额外包清单；EXPECT_ARGON / EXPECT_OPENCLASH 开关
set -euo pipefail

[ "$#" -eq 1 ] || { echo "用法: verify_image.sh <ext4-sysupgrade.img.gz>（多个镜像请逐个调用）" >&2; exit 2; }
IMG="$1"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

EXPECT_DHCP_START="${EXPECT_DHCP_START:-100}"
EXPECT_DHCP_LIMIT="${EXPECT_DHCP_LIMIT:-150}"
EXPECT_DHCP_LEASE="${EXPECT_DHCP_LEASE:-12h}"
EXPECT_NETMODE="${EXPECT_NETMODE:-0}"
EXPECT_ROOTFS_MB="${EXPECT_ROOTFS_MB:-8192}"

fail() { echo "[verify] FAIL: $*" >&2; exit 1; }
ok() { echo "[verify] OK: $*"; }

# debugfs 的 -R 即使找不到文件也返回 0，必须靠输出判断（"stat: File not found"）
have() {
	debugfs -R "stat $1" "$WORK/rootfs.ext4" 2>/dev/null | grep -q "^Inode:"
}

# 旁路由切换曾把 network.lan.ipaddr='x.x.x.x/24' 覆盖成不带掩码的纯 IP，
# 又没写 netmask，br-lan 变成 /32 且无路由、IPv4 全断。这里锁死修复必须进镜像。
netmode_fix_check() {
	grep -qF 'set_lan_ipv4()' "$WORK/netmode.txt" \
		|| fail "netmode：缺 set_lan_ipv4()（写 LAN IP 时可能丢失 netmask 变 /32）"
	grep -qF 'prefix_to_mask()' "$WORK/netmode.txt" \
		|| fail "netmode：缺 prefix_to_mask()（无法从 ipaddr 的 /prefix 解析掩码）"
	grep -qF 'uci -q set network.lan.netmask="$mask"' "$WORK/netmode.txt" \
		|| fail "netmode：set_lan_ipv4 没有同时写入 network.lan.netmask"
	local cnt
	cnt=$(grep -cF 'uci -q set network.lan.ipaddr=' "$WORK/netmode.txt" || true)
	[ "$cnt" = 1 ] \
		|| fail "netmode：有 $cnt 处直接写 network.lan.ipaddr，必须统一走 set_lan_ipv4（写死掩码）"
	grep -qF 'DEFAULT_BYPASS_DNS="223.5.5.5 223.6.6.6"' "$WORK/netmode.txt" \
		|| fail "netmode：旁路由默认 DNS 不是阿里 DNS（223.5.5.5 223.6.6.6）"
	grep -qF 'normalize_dns_list()' "$WORK/netmode.txt" \
		|| fail "netmode：缺旁路由 DNS 校验/归一化函数"
	grep -qF 'uci -q set network.lan.dns="$dns"' "$WORK/netmode.txt" \
		|| fail "netmode：旁路由没有写入用户配置的 DNS"
}

# 1. 解压（镜像尾部带 sysupgrade metadata，gzip 会报 trailing garbage，忽略即可）
gzip -dc "$IMG" > "$WORK/disk.img" 2>/dev/null || true
[ -s "$WORK/disk.img" ] || fail "解压后镜像为空"

# 2. 分区表：boot 分区 + rootfs 分区（用 partx，不依赖 sfdisk）
partx -l "$WORK/disk.img" > "$WORK/parts.txt" 2>/dev/null || fail "读不到分区表"
part_line() { sed -n "s/^# $1: *\([0-9]*\)- *\([0-9]*\).*/\1 \2/p" "$WORK/parts.txt"; }
read -r START1 END1 <<< "$(part_line 1)"
read -r START2 END2 <<< "$(part_line 2)"
[ -n "${START1:-}" ] && [ -n "${START2:-}" ] || fail "分区表不是两分区布局"
SIZE1=$((END1 - START1 + 1))
SIZE2=$((END2 - START2 + 1))

# 3. U-Boot：sector 64 必须有内容（整盘镜像靠它启动）
dd if="$WORK/disk.img" bs=512 skip=64 count=1 status=none | od -An -tx1 | tr -d ' \n' > "$WORK/ub.txt"
UB=$(cat "$WORK/ub.txt")
[ -n "$UB" ] && [ "$UB" != "00000000000000000000000000000000" ] \
	|| fail "sector 64 没有 U-Boot"
ok "U-Boot 在 sector 64"

# 4. 内核分区里必须是我们这台设备的 dtb
dd if="$WORK/disk.img" of="$WORK/kernel.bin" bs=512 skip="$START1" count="$SIZE1" status=none
strings "$WORK/kernel.bin" > "$WORK/kernel.txt"
grep -q "hinlink_h28k device tree blob" "$WORK/kernel.txt" || fail "kernel 里没有 hinlink_h28k dtb"
grep -q "HINLINK H28K" "$WORK/kernel.txt" || fail "dtb 模型不是 HINLINK H28K"
ok "kernel FIT 含 HINLINK H28K dtb"

# 5. rootfs 大小（默认 4GB 分区，允许 5% 误差上浮）
WANT_BYTES=$((EXPECT_ROOTFS_MB * 1024 * 1024))
MIN_BYTES=$((WANT_BYTES * 95 / 100))
[ "$((SIZE2 * 512))" -ge "$MIN_BYTES" ] \
	|| fail "rootfs 分区只有 $((SIZE2 / 2048))MB，不是 ${EXPECT_ROOTFS_MB}MB（检查 CONFIG_TARGET_ROOTFS_PARTSIZE）"
ok "rootfs 分区 $((SIZE2 / 2048))MB"

# 6. 拆 rootfs，查板级文件（只允许上游写法，不允许写死 LAN 地址）
dd if="$WORK/disk.img" of="$WORK/rootfs.ext4" bs=512 skip="$START2" count="$SIZE2" status=none
debugfs -R "cat /etc/board.d/02_network" "$WORK/rootfs.ext4" 2>/dev/null > "$WORK/net.txt" || true
grep -q "hinlink,h28k)" "$WORK/net.txt" || fail "board.d 里没有 hinlink,h28k 分支（WAN 口会消失）"
grep -q "ucidef_set_interfaces_lan_wan 'eth0' 'eth1'" "$WORK/net.txt" \
	|| fail "board.d 网口映射不是上游写法（lan eth0 / wan eth1）"
if grep -q 'ipaddr "192.168.1.1"' "$WORK/net.txt"; then
	fail "board.d 又写死了 LAN 地址，应交给官方默认 192.168.1.1"
fi
ok "board.d 网口映射为上游原文（LAN 用官方默认 192.168.1.1）"

# 7. DHCP 池：默认版必须是官方默认值，只有实装调优脚本时才允许不同
debugfs -R "cat /etc/config/dhcp" "$WORK/rootfs.ext4" 2>/dev/null > "$WORK/dhcp.txt" || true
dhcp_check() {
	local key=$1 want=$2
	grep -Eq "^[[:space:]]*option[[:space:]]+$key[[:space:]]+$want[[:space:]]*$" "$WORK/dhcp.txt" && return 0
	echo "[verify] /etc/config/dhcp 实际内容（节选）：" >&2
	grep -n "config dhcp lan" -A12 "$WORK/dhcp.txt" >&2 || true
	return 1
}
dhcp_check start "$EXPECT_DHCP_START" || fail "DHCP 池 start 不是 $EXPECT_DHCP_START"
dhcp_check limit "$EXPECT_DHCP_LIMIT" || fail "DHCP 池 limit 不是 $EXPECT_DHCP_LIMIT"
dhcp_check leasetime "$EXPECT_DHCP_LEASE" || fail "DHCP 池租期不是 $EXPECT_DHCP_LEASE"
ok "DHCP 池 = .$EXPECT_DHCP_START 起 $EXPECT_DHCP_LIMIT 个 / $EXPECT_DHCP_LEASE"

debugfs -R "cat /lib/apk/db/installed" "$WORK/rootfs.ext4" 2>/dev/null > "$WORK/pkgs.txt" || true
for pkg in owut ucode-mod-uclient; do
	grep -q "^P:$pkg$" "$WORK/pkgs.txt" || fail "缺包 $pkg"
done

# 内置内核模块：镜像里必须是「已安装」状态，不能只编成包挂在 Release 上。
# 设备端 apk add tailscale 硬依赖 kmod-tun、docker 依赖 kmod-veth/kmod-br-netfilter 等，
# 缺了就直接 apk 解析失败（"kmod-tun (no such package)"），自编译固件又补不了官方 kmod 源。
EXPECT_KMODS="${EXPECT_KMODS:-kmod-tun kmod-veth kmod-br-netfilter kmod-macvlan kmod-nft-tproxy kmod-nft-socket kmod-sched-cake kmod-ifb kmod-fs-vfat kmod-fs-exfat kmod-fs-ntfs3 kmod-fuse kmod-usb-net kmod-usb-net-cdc-ether kmod-usb-net-rndis kmod-usb-net-cdc-ncm kmod-usb-net-qmi-wwan kmod-usb-net-cdc-mbim kmod-usb-serial-option kmod-bluetooth kmod-btusb kmod-usb-printer kmod-usb-storage-uas}"
missing=""
for pkg in $EXPECT_KMODS; do
	grep -q "^P:$pkg$" "$WORK/pkgs.txt" || missing="$missing $pkg"
done
[ -z "$missing" ] || fail "镜像缺内置内核模块:$missing（apk add 依赖它们的包会失败）"
ok "内置内核模块齐全（$(echo $EXPECT_KMODS | wc -w) 个）"

# apk 源健康：生效的源里不能出现发布端不存在的分类。
# video 是 feeds.conf.default 里列了、发布端却从未生成的分类，生效即一条永久 404。
debugfs -R "cat /etc/apk/repositories.d/distfeeds.list" "$WORK/rootfs.ext4" 2>/dev/null > "$WORK/distfeeds.txt" || true
grep -q "^https://" "$WORK/distfeeds.txt" || fail "distfeeds.list 缺失或没有任何生效的源"
if grep -qE "^https://[^#]*/video/packages.adb" "$WORK/distfeeds.txt"; then
	fail "distfeeds.list 里 video 源仍是生效状态（发布端不存在，apk update 会报 404）"
fi
ok "apk 源 $(grep -c '^https://' "$WORK/distfeeds.txt") 条生效，video 已注释"

# 角色切换（主路由/旁路由）：netmode 版与全功能版必须在，纯净版必须没有
if [ "$EXPECT_NETMODE" = 1 ]; then
	grep -q "^P:luci-app-netmode$" "$WORK/pkgs.txt" || fail "缺包 luci-app-netmode"
	have /usr/bin/netmode || fail "缺 /usr/bin/netmode"

# WireGuard 设置页入口必须按「有没有 wgctl」来门控。
# 之前 menu.d 写成 "depends": {"uci": ["wireguard"]}：LuCI 期望的是对象
# {"wireguard": true}，数组会被当字符串迭代判真，结果 netmode 没装 wireguard
# 也照样显示「WireGuard 设置」菜单，点进去是个空壳页。
if [ "$EXPECT_NETMODE" = 1 ]; then
	debugfs -R "cat /usr/share/luci/menu.d/luci-app-netmode.json" "$WORK/rootfs.ext4" 2>/dev/null > "$WORK/menu.json" || true
	grep -q '"/usr/bin/wgctl": *"executable"' "$WORK/menu.json" \
		|| fail "luci-app-netmode 菜单没有用 /usr/bin/wgctl 门控 WireGuard 页面（没装 wireguard 也会显示入口）"
	if grep -q '"uci"' "$WORK/menu.json"; then
		fail "luci-app-netmode 菜单还依赖错误的 uci wireguard 判断"
	fi
	grep -q '"admin/netmode"' "$WORK/menu.json" \
		|| fail "网络向导不在 LuCI 一级菜单（应为 admin/netmode）"
	if grep -q '"admin/network/netmode"' "$WORK/menu.json"; then
		fail "网络向导菜单仍挂在 Network 二级菜单下"
	fi
	debugfs -R "cat /www/luci-static/resources/view/netmode/guide.js" "$WORK/rootfs.ext4" 2>/dev/null > "$WORK/guide.txt" || true
	grep -q "DEFAULT_BYPASS_DNS = '223.5.5.5 223.6.6.6'" "$WORK/guide.txt" \
		|| fail "网络向导页没有默认阿里 DNS 或缺少 DNS 输入框"
	grep -q "DNS 服务器" "$WORK/guide.txt" \
		|| fail "网络向导页没有旁路由 DNS 配置项"
	grep -qF "args[3] !== '-'" "$WORK/guide.txt" \
		|| fail "网络向导页会把留空占位符 '-' 当成最终 IP"
fi
	debugfs -R "cat /usr/bin/netmode" "$WORK/rootfs.ext4" 2>/dev/null > "$WORK/netmode.txt" || true
	grep -q "DEFAULT_LAN_ROUTER=192.168.1.1" "$WORK/netmode.txt" \
		|| fail "netmode：主路由默认地址不是 OpenWrt 官方 192.168.1.1"
	if grep -q "DEFAULT_LAN_BYPASS=\|DEFAULT_UPSTREAM=" "$WORK/netmode.txt"; then
		fail "netmode：镜像里还有写死的旁路由/上游默认地址"
	fi
	grep -q "pick_free_lan" "$WORK/netmode.txt" || fail "netmode：没有按上游网段挑空闲地址的逻辑"
	netmode_fix_check
	ok "角色切换已内置（luci-app-netmode + /usr/bin/netmode）"
else
	# 纯净版：包里和文件系统里都不该出现自研件
	if grep -q "^P:luci-app-netmode$" "$WORK/pkgs.txt"; then
		fail "纯净版不应包含 luci-app-netmode"
	fi
	if have /usr/bin/netmode; then
		fail "纯净版不应包含 /usr/bin/netmode"
	fi
	ok "纯净版无自研组件"
fi

if [ "${EXPECT_EXTRAS:-0}" = 1 ]; then
	# 体验版：自研脚本与 WireGuard 必须在镜像里
	for pkg in kmod-wireguard wireguard-tools luci-proto-wireguard; do
		grep -q "^P:$pkg$" "$WORK/pkgs.txt" || fail "缺包 $pkg"
	done
	have /etc/uci-defaults/98-wireguard || fail "缺 98-wireguard 首次开机脚本"
	# 地址池是首次开机由调优脚本改的，镜像里仍是官方默认，必须确认脚本带上了目标值
	debugfs -R "cat /etc/uci-defaults/99-h28k-tuning" "$WORK/rootfs.ext4" 2>/dev/null > "$WORK/tuning.txt" || true
	for kv in "dhcp.lan.start='38'" "dhcp.lan.limit='206'" "dhcp.lan.leasetime='24h'"; do
		grep -q "$kv" "$WORK/tuning.txt" || fail "99-h28k-tuning 没有设 $kv"
	done
	have /usr/bin/netmode || fail "缺 /usr/bin/netmode"
	have /usr/bin/wgctl || fail "缺 /usr/bin/wgctl"
	have /etc/init.d/netmode-luci-cmds || fail "缺 netmode-luci-cmds 开机脚本（一键按钮不会随升级刷新）"
	debugfs -R "cat /usr/bin/netmode" "$WORK/rootfs.ext4" 2>/dev/null > "$WORK/netmode.txt" || true
	grep -q "DEFAULT_LAN_ROUTER=192.168.1.1" "$WORK/netmode.txt" \
		|| fail "netmode：主路由默认地址不是 OpenWrt 官方 192.168.1.1"
	# 旁路由地址/上游必须是探测来的，镜像里不该再残留写死常量
	if grep -q "DEFAULT_LAN_BYPASS=\|DEFAULT_UPSTREAM=" "$WORK/netmode.txt"; then
		fail "netmode：镜像里还有写死的旁路由/上游默认地址"
	fi
	grep -q "pick_free_lan" "$WORK/netmode.txt" || fail "netmode：没有按上游网段挑空闲地址的逻辑"
	netmode_fix_check
	grep -q "非交互环境请在命令前加 NETMODE_YES=1" "$WORK/netmode.txt" \
		|| fail "netmode：非交互确认保护没有进镜像"
	# 自动适配：探测钩子必须在，且不能变成会改接口的脚本
	have /usr/lib/netmode/dhcp-probe.sh || fail "缺 /usr/lib/netmode/dhcp-probe.sh（netmode auto 无法探测 LAN 侧 DHCP）"
	debugfs -R "cat /usr/lib/netmode/dhcp-probe.sh" "$WORK/rootfs.ext4" 2>/dev/null > "$WORK/probe.txt" || true
	grep -q "serverid" "$WORK/probe.txt" || fail "dhcp-probe.sh 没有记录 serverid"
	# 注意：本脚本是 set -e，写成 "grep ... && fail" 时 grep 不匹配就会直接终止脚本（假失败）
	if grep -q "ip addr" "$WORK/probe.txt"; then
		fail "dhcp-probe.sh 会改接口地址，探测必须只读"
	fi
	grep -q "cmd_auto" "$WORK/netmode.txt" || fail "netmode：auto 子命令没进镜像"
	debugfs -R "cat /etc/init.d/netmode-auto" "$WORK/rootfs.ext4" 2>/dev/null > "$WORK/auto.txt" || true
	[ -s "$WORK/auto.txt" ] || fail "缺 /etc/init.d/netmode-auto"
	# 镜像构建时 overlay 里的 init 脚本会被统一 enable（S99 符号链接必然存在），
	# 所以"默认关闭"不能靠符号链接判断，只能靠脚本自己读 auto 开关提前 return。
	grep -q 'netmode.@mode\[0\].auto' "$WORK/auto.txt" \
		|| fail "netmode-auto 没有检查 netmode.@mode[0].auto 开关（会自动改网络）"
	grep -q '|| return 0' "$WORK/auto.txt" \
		|| fail "netmode-auto 的 auto 开关没有提前 return 0（默认会被执行）"
	debugfs -R "cat /usr/bin/wgctl" "$WORK/rootfs.ext4" 2>/dev/null > "$WORK/wgctl.txt" || true
	grep -q "DEFAULT_ADDR=10.0.0.1/24" "$WORK/wgctl.txt" \
		|| fail "WireGuard 默认地址不是 10.0.0.1/24"
	grep -q "firewall.wg_wan" "$WORK/wgctl.txt" \
		|| fail "WireGuard 缺 wg→wan 转发，客户端无法上网"
	grep -q "private_key" "$WORK/wgctl.txt" && grep -q "public_key" "$WORK/wgctl.txt" \
		|| fail "WireGuard 后端使用了错误的 UCI 键名"
	have /www/luci-static/resources/view/netmode/wireguard.js || fail "缺 WireGuard 设置页面"
	ok "体验版附加件（netmode / wgctl / 调优）均在镜像内"
else
	# 默认版：最小化 —— 镜像里不允许出现任何自研脚本
	for f in /usr/bin/wgctl /etc/uci-defaults/99-h28k-tuning \
		/etc/uci-defaults/98-wireguard /etc/init.d/netmode-auto; do
		if have "$f"; then
			fail "默认版镜像里出现自研文件 $f"
		fi
	done
	if grep -Eq "^P:(wireguard-tools|kmod-wireguard)$" "$WORK/pkgs.txt"; then
		fail "默认版镜像里出现自研/WireGuard 包"
	fi
	ok "默认版为纯上游 + 板级支持（无自研脚本）"
fi

# 设备端升级：脚本、variant/指纹标记、每日检查 cron —— 三版都要有
# （--check 只回报不刷：有新版写 syslog + LuCI 横幅，刷写仍由人触发）
have /usr/bin/fw-upgrade.sh || fail "缺 /usr/bin/fw-upgrade.sh（设备端升级脚本）"
if [ "${EXPECT_EXTRAS:-0}" = 1 ]; then WANT_VARIANT=experience
elif [ "$EXPECT_NETMODE" = 1 ]; then WANT_VARIANT=netmode
else WANT_VARIANT=pure; fi
debugfs -R "cat /etc/h28k-variant" "$WORK/rootfs.ext4" 2>/dev/null > "$WORK/variant.txt" || true
[ "$(tr -d ' \r\n' < "$WORK/variant.txt")" = "$WANT_VARIANT" ] \
	|| fail "/etc/h28k-variant 不是 ${WANT_VARIANT}（fw-upgrade.sh 会去刷错 Release）"
debugfs -R "cat /etc/h28k-build" "$WORK/rootfs.ext4" 2>/dev/null > "$WORK/build.txt" || true
grep -Eq '^[0-9a-f]{64}$' "$WORK/build.txt" \
	|| fail "/etc/h28k-build 不是 64 位构建指纹（--check 会把当前版本当成可升级）"
debugfs -R "cat /etc/crontabs/root" "$WORK/rootfs.ext4" 2>/dev/null > "$WORK/cron.txt" || true
grep -q '^15 4 \* \* \* /usr/bin/fw-upgrade\.sh --check' "$WORK/cron.txt" \
	|| fail "crontab 里没有每日检查（/usr/bin/fw-upgrade.sh --check）"
if [ "$WANT_VARIANT" != pure ]; then
	debugfs -R "cat /etc/config/h28k-upgrade" "$WORK/rootfs.ext4" 2>/dev/null > "$WORK/upgcfg.txt" || true
	grep -q "option mirror 'off'" "$WORK/upgcfg.txt" \
		|| fail "缺 /etc/config/h28k-upgrade 默认配置（更新设置页的加速前缀开关）"
fi
ok "设备端升级：fw-upgrade.sh + 每日检查（variant=${WANT_VARIANT}）"

# 首次开机不要弹窗问是否检查更新：预设 attendedsysupgrade 检查更新=开（三版都要）
have /etc/uci-defaults/99-h28k-upgrade-pref || fail "缺 /etc/uci-defaults/99-h28k-upgrade-pref（首次开机仍会弹窗问是否检查更新）"
debugfs -R "cat /etc/uci-defaults/99-h28k-upgrade-pref" "$WORK/rootfs.ext4" 2>/dev/null > "$WORK/upgpref.txt" || true
grep -q "login_check_for_upgrades='1'" "$WORK/upgpref.txt" \
	|| fail "首次开机更新检查预设没有设为默认开启（login_check_for_upgrades=1）"
ok "首次开机默认开启更新检查（无弹窗）"

# 体验版额外校验：确认 Argon 主题和关键插件不是“只写进 config、没进镜像”
if [ -n "${EXPECT_EXTRA:-}" ]; then
	for pkg in $EXPECT_EXTRA; do
		grep -q "^P:$pkg$" "$WORK/pkgs.txt" || fail "缺体验版插件 $pkg"
	done
fi
# 三版统一 Argon 默认主题（EXPECT_ARGON 默认 1）；主题包和首次开机设默认主题的脚本都必须在
if [ "${EXPECT_ARGON:-1}" = 1 ]; then
	grep -q "^P:luci-theme-argon$" "$WORK/pkgs.txt" || fail "缺 luci-theme-argon 主题包"
	have /etc/uci-defaults/30_luci-theme-argon || fail "缺 Argon 默认主题脚本（登录页仍是 bootstrap）"
	have /www/luci-static/argon || fail "缺 Argon 主题静态资源目录（主题包没进镜像）"
	ok "Argon 默认主题已内置"
fi
if [ "${EXPECT_OPENCLASH:-0}" = 1 ]; then
	debugfs -R "cat /etc/config/openclash" "$WORK/rootfs.ext4" 2>/dev/null > "$WORK/openclash.txt" || true
	grep -Eq "^[[:space:]]*option[[:space:]]+enable[[:space:]]+'0'" "$WORK/openclash.txt" \
		|| fail "OpenClash 默认不是关闭状态（开机会改防火墙）"
	have /etc/uci-defaults/99-openclash-firewall-guard || fail "缺 OpenClash 防火墙 include 清理脚本"
	have /etc/init.d/openclash-firewall-guard || fail "缺 OpenClash 每次开机的防火墙 guard"
	have /etc/rc.d/S18openclash-firewall-guard || fail "OpenClash 防火墙 guard 没有开机启用"
fi

echo "[verify] 全部通过: $IMG"
