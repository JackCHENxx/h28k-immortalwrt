#!/bin/sh
# udhcpc 探测钩子：只记录对端信息，不配置接口。
# netmode 用它判断 LAN 侧有没有别的主路由在发 DHCP。
# udhcpc 以 -s 指定本脚本后就不会执行默认配置脚本，接口不会被改动。
case "$1" in
	bound|renew)
		printf 'serverid=%s\nrouter=%s\nip=%s\n' \
			"${serverid:-}" "${router:-}" "${ip:-}" > /tmp/netmode-probe.env
		chmod 600 /tmp/netmode-probe.env 2>/dev/null || true
		;;
esac
exit 0