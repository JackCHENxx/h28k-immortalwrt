#!/bin/sh
# Build luci-app-netmode as a standalone apk (apk-tools v3 / ADB container)
# installable on any OpenWrt 25.12+ or ImmortalWrt 25.12+ system.
#
# Why not plain tar: apk-tools 3.x rejects v2 (tar) packages with
# "v2 package format error". The v3 container starts with the "ADBd" magic and
# can only be produced by `apk mkpkg`, so this script bootstraps the static
# apk-tools binary from Alpine when the host has no suitable apk.
#
# Usage: scripts/pack-netmode-apk.sh [out-dir]
#   out-dir defaults to <repo>/dist
#   Set APK_TOOLS_VER to pin a different apk-tools-static release.
#   Set APK_BIN to reuse an already extracted apk binary.
set -eu

KIT_DIR=$(cd "$(dirname "$0")/.." && pwd)
PKG_DIR="$KIT_DIR/package/luci-app-netmode"
OUT_DIR=${1:-$KIT_DIR/dist}
CACHE_DIR=${APK_TOOLS_CACHE:-$KIT_DIR/.cache/apk-tools}
APK_TOOLS_VER=${APK_TOOLS_VER:-3.0.15-r1}

PKG_NAME=luci-app-netmode
PKG_VERSION=$(sed -n 's/^PKG_VERSION:=//p' "$PKG_DIR/Makefile")
PKG_RELEASE=$(sed -n 's/^PKG_RELEASE:=//p' "$PKG_DIR/Makefile")
PKG_LICENSE=$(sed -n 's/^PKG_LICENSE:=//p' "$PKG_DIR/Makefile")
[ -n "$PKG_VERSION" ] && [ -n "$PKG_RELEASE" ] || { echo "无法从 Makefile 读到版本" >&2; exit 1; }

case "$(uname -s)" in
	Linux) ;;
	*) echo "需要 Linux 主机或容器：macOS 跑不了 apk.static（ELF 二进制）" >&2; exit 1 ;;
esac

case "$(uname -m)" in
	x86_64 | amd64) ALP_ARCH=x86_64 ;;
	aarch64 | arm64) ALP_ARCH=aarch64 ;;
	*) echo "不支持的架构 $(uname -m)" >&2; exit 1 ;;
esac

# 1. apk binary with mkpkg support
APK_BIN=${APK_BIN:-$CACHE_DIR/sbin/apk.static}
if [ ! -x "$APK_BIN" ]; then
	mkdir -p "$CACHE_DIR"
	URL="https://dl-cdn.alpinelinux.org/alpine/edge/main/$ALP_ARCH/apk-tools-static-$APK_TOOLS_VER.apk"
	echo "==> 取 apk-tools-static $APK_TOOLS_VER ($ALP_ARCH)"
	curl -fsSL --max-time 120 -o "$CACHE_DIR/apk-tools-static.apk" "$URL"
	tar -xzf "$CACHE_DIR/apk-tools-static.apk" -C "$CACHE_DIR" 2>/dev/null || {
		echo "解包 apk-tools-static 失败" >&2; exit 1; }
	chmod +x "$CACHE_DIR/sbin/apk.static"
	APK_BIN="$CACHE_DIR/sbin/apk.static"
fi
"$APK_BIN" --version >/dev/null 2>&1 || { echo "apk.static 无法执行：$APK_BIN" >&2; exit 1; }

# 2. stage the file tree exactly like the Makefile install section
STAGE=$(mktemp -d)
trap 'rm -rf "$STAGE"' EXIT
D="$STAGE/data"
mkdir -p "$D/etc/config" "$D/usr/bin" "$D/usr/lib/netmode" "$D/usr/share/luci/menu.d" \
	"$D/usr/share/rpcd/acl.d" "$D/www/luci-static/resources/view/netmode"
install -m 600 "$PKG_DIR/root/etc/config/h28k-upgrade" "$D/etc/config/h28k-upgrade"
install -m 755 "$PKG_DIR/root/usr/bin/netmode" "$D/usr/bin/netmode"
install -m 755 "$PKG_DIR/root/usr/bin/h28k-mode" "$D/usr/bin/h28k-mode"
install -m 755 "$PKG_DIR/root/usr/lib/netmode/dhcp-probe.sh" "$D/usr/lib/netmode/dhcp-probe.sh"
install -m 644 "$PKG_DIR/root/usr/share/luci/menu.d/luci-app-netmode.json" "$D/usr/share/luci/menu.d/"
install -m 644 "$PKG_DIR/root/usr/share/rpcd/acl.d/luci-app-netmode.json" "$D/usr/share/rpcd/acl.d/"
install -m 644 "$PKG_DIR/htdocs/luci-static/resources/view/netmode/guide.js" "$D/www/luci-static/resources/view/netmode/"
install -m 644 "$PKG_DIR/htdocs/luci-static/resources/view/netmode/wireguard.js" "$D/www/luci-static/resources/view/netmode/"

# 3. build the v3 package
mkdir -p "$OUT_DIR"
APK_FILE="$OUT_DIR/$PKG_NAME-$PKG_VERSION-r$PKG_RELEASE.apk"
"$APK_BIN" mkpkg \
	--info "name:$PKG_NAME" \
	--info "version:$PKG_VERSION-r$PKG_RELEASE" \
	--info 'description:网络向导：主路由/旁路由一键切换（PPPoE、DHCP 开关、改错 IP 回滚）+ WireGuard 设置页' \
	--info 'arch:noarch' \
	--info "license:$PKG_LICENSE" \
	--info "origin:$PKG_NAME" \
	--info 'url:https://github.com/JackCHENxx/h28k-immortalwrt' \
	--info 'maintainer:netmode kit' \
	--info 'depends:luci-base' \
	--files "$D" \
	--output "$APK_FILE" >/dev/null

# 4. sanity check: v3 container magic, not a tar.gz
HEAD=$(head -c 4 "$APK_FILE" 2>/dev/null || true)
[ "$HEAD" = "ADBd" ] || { echo "产出不是 v3(ADB) 容器，前 4 字节: $HEAD" >&2; exit 1; }
echo "==> $APK_FILE"
ls -lh "$APK_FILE" | awk '{print "    " $5}'
sha256sum "$APK_FILE" | awk '{print "    sha256 " $1}'
