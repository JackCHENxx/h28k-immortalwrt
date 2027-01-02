#!/bin/sh
# netmode LAN 掩码回归测试（不需要真机，不碰系统网络）
#
# 背景：OpenWrt 出厂配置是 network.lan.ipaddr='192.168.1.1/24' 且没有 netmask。
# 旧版 netmode 把它覆盖成纯 IP 后 br-lan 变成 /32、路由表为空，IPv4 全断。
# 这里 mock uci，直接加载 netmode 的函数段验证：
#   - 没有 netmask 时能从 ipaddr 的 /prefix 解析；
#   - 写 LAN 地址时一定同时落 netmask；
#   - 显式 netmask 优先，非法前缀回退 /24。
set -eu

KIT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
SRC="$KIT/package/luci-app-netmode/root/usr/bin/netmode"
[ -f "$SRC" ] || { echo "找不到 $SRC" >&2; exit 1; }

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

cat > "$TMP/uci" <<'UCI_EOF'
#!/bin/sh
# 极简 uci mock：只支持本测试用到的 get/set/commit/delete
DB="${UCI_DB:?}"
[ "${1:-}" = "-q" ] && shift
case "${1:-}" in
	get)
		key="$2"
		grep "^${key}=" "$DB" 2>/dev/null | tail -n1 | cut -d= -f2-
		;;
	set)
		kv="$2"
		key="${kv%%=*}"
		val="${kv#*=}"
		grep -v "^${key}=" "$DB" 2>/dev/null > "$DB.tmp" || true
		printf '%s=%s\n' "$key" "$val" >> "$DB.tmp"
		mv "$DB.tmp" "$DB"
		;;
	commit) : ;;
	delete)
		key="$2"
		grep -v "^${key}=" "$DB" 2>/dev/null > "$DB.tmp" || true
		mv "$DB.tmp" "$DB"
		;;
	*)
		echo "mock uci: unsupported: $*" >&2
		exit 1
		;;
esac
UCI_EOF
chmod +x "$TMP/uci"

# 去掉入口 dispatch，只保留变量与函数定义
sed '/^# 入口/,$d' "$SRC" > "$TMP/netmode.lib"
PATH="$TMP:$PATH"
UCI_DB="$TMP/uci.db"
export PATH UCI_DB
. "$TMP/netmode.lib"

fail() { echo "FAIL: $*" >&2; exit 1; }
eq() { [ "$2" = "$3" ] || fail "$1: 期望 '$3'，实际 '$2'"; }

reset_db() {
	: > "$UCI_DB"
	for kv in "$@"; do printf '%s\n' "$kv" >> "$UCI_DB"; done
}

# 1. 出厂配置：ipaddr 带 /24、无 netmask
reset_db "network.lan.ipaddr=192.168.1.1/24"
eq "lan_ip 去 CIDR" "$(lan_ip)" "192.168.1.1"
eq "lan_mask 从 /24 解析" "$(lan_mask)" "255.255.255.0"
set_lan_ipv4 "192.168.2.10"
eq "set_lan_ipv4 写 ipaddr" "$(uci -q get network.lan.ipaddr)" "192.168.2.10"
eq "set_lan_ipv4 写 netmask" "$(uci -q get network.lan.netmask)" "255.255.255.0"

# 2. 非 /24 前缀
reset_db "network.lan.ipaddr=10.20.30.40/16"
eq "lan_mask /16" "$(lan_mask)" "255.255.0.0"
set_lan_ipv4 "10.20.1.5/16"
eq "set_lan_ipv4 去 CIDR 写 ipaddr" "$(uci -q get network.lan.ipaddr)" "10.20.1.5"
eq "set_lan_ipv4 /16 netmask" "$(uci -q get network.lan.netmask)" "255.255.0.0"

# 3. 显式 netmask 优先于 ipaddr 前缀
reset_db "network.lan.ipaddr=192.168.1.1/24" "network.lan.netmask=255.255.255.128"
eq "显式 netmask 优先" "$(lan_mask)" "255.255.255.128"
set_lan_ipv4 "192.168.1.5"
eq "显式 netmask 保留" "$(uci -q get network.lan.netmask)" "255.255.255.128"

# 4. 旧 bug 留下的裸 IP + 无 netmask：回退 /24，再次写入会补上 netmask
reset_db "network.lan.ipaddr=192.168.2.10"
eq "裸 IP 默认 /24" "$(lan_mask)" "255.255.255.0"
set_lan_ipv4 "192.168.2.11"
eq "裸 IP 配置补齐 netmask" "$(uci -q get network.lan.netmask)" "255.255.255.0"

# 5. 非法前缀回退 /24
reset_db "network.lan.ipaddr=192.168.1.1/33"
eq "非法前缀回退 /24" "$(lan_mask)" "255.255.255.0"

# 6. 前缀换算边界值
eq "prefix 0" "$(prefix_to_mask 0)" "0.0.0.0"
eq "prefix 1" "$(prefix_to_mask 1)" "128.0.0.0"
eq "prefix 8" "$(prefix_to_mask 8)" "255.0.0.0"
eq "prefix 25" "$(prefix_to_mask 25)" "255.255.255.128"
eq "prefix 32" "$(prefix_to_mask 32)" "255.255.255.255"

# 7. 全脚本除 set_lan_ipv4 内部外，不允许再直接写 network.lan.ipaddr
cnt=$(grep -cF 'uci -q set network.lan.ipaddr=' "$SRC" || true)
[ "$cnt" = 1 ] || fail "脚本里有 $cnt 处直接写 network.lan.ipaddr，必须走 set_lan_ipv4"

echo "OK: netmode LAN 掩码回归测试通过"
