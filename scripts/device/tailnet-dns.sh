#!/bin/sh
# tailnet-dns.sh —— 让 OpenWrt / iStoreOS 的 LAN 客户端能用 tailnet 主机名解析
#
# 解决的问题（三段各自独立，缺一条 LAN 就解析不到）：
#   1. tailscaled 的 direct DNS manager 会和 netifd 抢 /etc/resolv.conf
#      → tailscale set --accept-dns=false
#   2. dnsmasq 不认识 *.ts.net
#      → list server '/<suffix>/100.100.100.100'
#   3. dnsmasq 的 rebind 防护会把 100.64.0.0/10（tailnet 地址段）的应答丢掉
#      → list rebind_domain '<suffix>'（只豁免这一个后缀，不关全局防护）
#
# 全部操作幂等：重复执行不会叠加条目，也不会无谓重启 dnsmasq。
#
# 用法：
#   ./tailnet-dns.sh                  应用（默认）
#   ./tailnet-dns.sh --check          与基线比对，发现漂移 exit 1（可挂 cron/监控）
#   ./tailnet-dns.sh --baseline       只重写基线文件
#   ./tailnet-dns.sh --rebuild        清掉同族历史配置后重建
#   ./tailnet-dns.sh --show           打印当前相关配置与基线
#   ./tailnet-dns.sh --suffix a.b.ts.net
#
# 退出码：0 正常 / 1 失败或检测到漂移 / 2 参数错误

set -eu

PROG=${0##*/}
STATE=${STATE:-/etc/tailnet-dns.state}
INITD=${INITD:-/etc/init.d/dnsmasq}
SECTION=${SECTION:-dhcp.@dnsmasq[0]}
TS=${TS:-tailscale}
TS_DNS_IP=100.100.100.100
SUFFIX=${TS_SUFFIX:-}

MODE=apply
FORCE=0
SELF=

usage() {
	cat <<'EOF'
用法: tailnet-dns.sh [选项]

  (无参数)          应用配置，幂等
  --check           与 /etc/tailnet-dns.state 基线比对，漂移时 exit 1
  --baseline        只重写基线，不改配置
  --rebuild         清掉所有指向 MagicDNS 的 server 条目与 tailnet 后缀豁免，再重建
  --show            打印当前配置与基线
  --suffix <域名>   显式指定 tailnet 后缀（默认从 tailscale status --json 取）
  -h, --help        本帮助
EOF
}

log()  { printf '[%s] %s\n' "$PROG" "$*"; }
warn() { printf '[%s] WARN: %s\n' "$PROG" "$*" >&2; }
die()  { printf '[%s] ERROR: %s\n' "$PROG" "$*" >&2; exit 1; }

# ---------- 读取 ----------

ts_json() { "$TS" status --json 2>/dev/null || true; }

detect_suffix() {
	[ -n "$SUFFIX" ] && return 0
	_json=$(ts_json)
	[ -n "$_json" ] || die "取不到 tailscale status --json，请用 --suffix 显式指定"
	SUFFIX=$(printf '%s' "$_json" | tr ',' '\n' | grep -m1 'MagicDNSSuffix' | cut -d'"' -f4 || true)
	[ -n "$SUFFIX" ] || die "未能从 status --json 解析 MagicDNSSuffix，请用 --suffix 指定"
}

detect_self() {
	_json=$(ts_json)
	[ -n "$_json" ] || return 0
	_self=$(printf '%s' "$_json" | grep -m1 '"DNSName"' | cut -d'"' -f4 || true)
	SELF=${_self%.}
}

corpdns() {
	_v=$("$TS" debug prefs 2>/dev/null | tr -d ' \n' | sed -n 's/.*"CorpDNS":\([a-z]*\).*/\1/p' || true)
	[ -n "$_v" ] || _v=unknown
	printf '%s' "$_v"
}

# 取 SECTION 下某个 list 选项的全部值，每行一个，已排序去空
list_values() {
	uci -q show "$SECTION" 2>/dev/null \
		| grep -F ".$1=" \
		| sed 's/^[^=]*=//' \
		| tr -d "'" \
		| tr ' ' '\n' \
		| grep -v '^$' \
		| sort || true
}

has_value() { list_values "$1" | grep -Fqx "$2"; }

# 形如 tailxxxx.ts.net：以 .ts.net 结尾且恰好两个点
is_tailnet_suffix() {
	case $1 in
		*.ts.net) [ "$(printf '%s' "$1" | tr -cd '.' | wc -c | tr -d ' ')" -eq 2 ] ;;
		*) return 1 ;;
	esac
}

# ---------- 变更 ----------

apply_conf() {
	detect_suffix
	detect_self
	_want_server="/$SUFFIX/$TS_DNS_IP"
	_changed=0

	# 1) tailscaled 不再接管 /etc/resolv.conf（幂等，重复设置无副作用）
	"$TS" set --accept-dns=false >/dev/null 2>&1 \
		|| die "tailscale set --accept-dns=false 失败（daemon 没起来？）"

	# 2) 清掉指向 MagicDNS 但后缀不对/重复的历史 server 条目
	for _v in $(list_values server); do
		case $_v in
			/*/"$TS_DNS_IP")
				[ "$_v" = "$_want_server" ] && [ "$FORCE" -eq 0 ] && continue
				uci -q del_list "$SECTION.server=$_v" || true
				_changed=1
				log "清理历史转发: $_v"
				;;
		esac
	done

	if ! has_value server "$_want_server"; then
		uci add_list "$SECTION.server=$_want_server" || die "写入 $SECTION.server 失败（dnsmasq 段不存在？）"
		_changed=1
		log "新增转发: $_want_server"
	fi

	# 3) rebind 豁免：只豁免当前 tailnet 后缀
	for _v in $(list_values rebind_domain); do
		[ "$_v" = "$SUFFIX" ] && [ "$FORCE" -eq 0 ] && continue
		if is_tailnet_suffix "$_v"; then
			uci -q del_list "$SECTION.rebind_domain=$_v" || true
			_changed=1
			log "清理历史豁免: $_v"
		fi
	done

	if ! has_value rebind_domain "$SUFFIX"; then
		uci add_list "$SECTION.rebind_domain=$SUFFIX" || die "写入 $SECTION.rebind_domain 失败"
		_changed=1
		log "新增豁免: $SUFFIX"
	fi

	if [ "$_changed" -eq 1 ]; then
		uci commit dhcp || die "uci commit dhcp 失败"
		if [ -x "$INITD" ]; then
			"$INITD" restart >/dev/null 2>&1 || die "$INITD restart 失败"
			log "已重启 dnsmasq"
		else
			warn "$INITD 不存在，跳过重启，配置在下次 dnsmasq 启动时生效"
		fi
	else
		log "配置无变化，未重启 dnsmasq"
	fi

	write_state
	verify_dns
}

verify_dns() {
	[ -n "$SELF" ] || { warn "取不到本机 FQDN，跳过解析校验"; return 0; }
	_i=0
	while [ "$_i" -lt 8 ]; do
		_out=$(nslookup "$SELF" 127.0.0.1 2>/dev/null || true)
		if printf '%s' "$_out" | grep -q '100\.'; then
			log "解析校验通过: $SELF"
			return 0
		fi
		_i=$((_i + 1))
		sleep 1
	done
	warn "解析校验失败: nslookup $SELF 未返回 100.x 地址，请查 logread | grep -i rebind"
	return 1
}

# ---------- 基线 ----------

canonical() {
	printf 'suffix=%s\n' "$SUFFIX"
	printf 'self=%s\n' "$SELF"
	printf 'corpdns=%s\n' "$(corpdns)"
	list_values server         | sed 's/^/server=/'
	list_values rebind_domain  | sed 's/^/rebind_domain=/'
}

state_body() {
	grep -v '^fingerprint=' "$1" 2>/dev/null || true
}

write_state() {
	_tmp="${STATE}.$$"
	canonical > "$_tmp"
	_fp=$(sha256sum "$_tmp" | cut -d' ' -f1)
	printf 'fingerprint=%s\n' "$_fp" >> "$_tmp"
	mv "$_tmp" "$STATE"
	log "基线已更新: $STATE ($_fp)"
}

check_state() {
	[ -f "$STATE" ] || die "缺基线 $STATE，先运行一次 apply 或 --baseline"
	detect_self

	[ -n "$SUFFIX" ] || SUFFIX=$(sed -n 's/^suffix=//p' "$STATE")
	[ -n "$SELF" ] || SELF=$(sed -n 's/^self=//p' "$STATE")
	_rc=0
	_stored=$(sed -n 's/^fingerprint=//p' "$STATE")
	_actual_fp=$(state_body "$STATE" | sha256sum | cut -d' ' -f1)
	if [ "$_stored" != "$_actual_fp" ]; then
		warn "基线文件自身被改动（sha256 不符），以当前基线内容为准继续比对"
		_rc=1
	fi

	_cur=$(canonical)
	_exp=$(state_body "$STATE")
	if [ "$_cur" = "$_exp" ]; then
		log "无漂移"
	else
		log "检测到漂移："
		printf '%s\n' "$_exp" > "${STATE}.expected.$$"
		printf '%s\n' "$_cur" > "${STATE}.actual.$$"
		if command -v diff >/dev/null 2>&1; then
			diff -u "${STATE}.expected.$$" "${STATE}.actual.$$" \
				| sed -e '1,2d' -e 's/^-/  基线: /' -e 's/^+/  当前: /' || true
		else
			sed 's/^/  基线: /' "${STATE}.expected.$$"
			sed 's/^/  当前: /' "${STATE}.actual.$$"
		fi
		rm -f "${STATE}.expected.$$" "${STATE}.actual.$$"
		_rc=1
	fi
	return "$_rc"
}

show_state() {
	detect_suffix
	detect_self
	log "当前配置（$SECTION）："
	canonical | sed 's/^/  /'
	if [ -f "$STATE" ]; then
		log "基线（$STATE）："
		sed 's/^/  /' "$STATE"
	else
		log "无基线文件"
	fi
}

# ---------- 入口 ----------

while [ $# -gt 0 ]; do
	case $1 in
		--check)    MODE=check ;;
		--baseline) MODE=baseline ;;
		--rebuild)  MODE=apply; FORCE=1 ;;
		--show)     MODE=show ;;
		--suffix)   [ $# -ge 2 ] || { usage >&2; exit 2; }; SUFFIX=$2; shift ;;
		--suffix=*) SUFFIX=${1#*=} ;;
		-h|--help)  usage; exit 0 ;;
		*)          printf '未知参数: %s\n' "$1" >&2; usage >&2; exit 2 ;;
	esac
	shift
done

case $MODE in
	apply)
		apply_conf
		;;
	baseline)
		detect_suffix; detect_self; write_state
		;;
	check)
		check_state || exit 1
		;;
	show)
		show_state
		;;
esac

exit 0
