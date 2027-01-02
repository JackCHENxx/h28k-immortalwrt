#!/usr/bin/env bash
# 一键构建 HINLINK H28K (RK3528) 的 ImmortalWrt 固件。
#
#   ./build.sh                         # 自动取 ImmortalWrt 最新 stable release 并全量编译
#   TAG=v25.12.3 ./build.sh            # 指定 release
#   JOBS=4 ./build.sh                  # 指定并行度（默认 nproc）
#   LAYOUTS="emmc:4096" ./build.sh     # 只出一种分区布局（默认两种都出）
#   ./build.sh --prepare-only          # 只拉源码 + 打 H28K 补丁 + 生成 .config，不编译
#
# 产物: $OUT (默认 <kit>/out) 下的 *-hinlink_h28k-<layout>-squashfs-sysupgrade.img.gz 及 sha256。
# layout 决定 rootfs 分区大小，其余完全一样：
#   emmc:4096  板载 eMMC 7456MiB 装得下（64MB kernel + 4GB rootfs）
#   sd8g:8192  ≥8GB 的 SD 卡，overlay 约 7.9GB，装 docker 也够
set -euo pipefail

REPO="${REPO:-https://github.com/immortalwrt/immortalwrt.git}"
KIT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TAG="${TAG:-}"
JOBS="${JOBS:-$(nproc)}"
SRC="${SRC:-$KIT_DIR/.build/immortalwrt}"
OUT="${OUT:-$KIT_DIR/out}"
CONFIG_SEED="${CONFIG_SEED:-$KIT_DIR/config/h28k.config}"
VARIANT="${VARIANT:-pure}"
FINGERPRINT="${FINGERPRINT:-}"
case "$CONFIG_SEED" in /*) ;; *) CONFIG_SEED="$KIT_DIR/$CONFIG_SEED" ;; esac
# 叠加片段：netmode 版 = 纯净版 seed + 一行 luci-app-netmode，避免两份 seed 各改各的
SEED_EXTRA="${SEED_EXTRA:-}"
if [ -n "$SEED_EXTRA" ]; then
	case "$SEED_EXTRA" in /*) ;; *) SEED_EXTRA="$KIT_DIR/$SEED_EXTRA" ;; esac
	[ -f "$SEED_EXTRA" ] || { echo "叠加配置不存在: $SEED_EXTRA" >&2; exit 1; }
fi
PREPARE_ONLY=0
# 分区布局清单 "name:rootfs_mb ..."。改分区只有 image 阶段重打包，不重编包，
# 所以一轮全量编译可以顺带出两种介质规格的镜像。
# emmc：64+4096=4160MiB，板载 8GB eMMC 实际 7456MiB，装得下。
# sd8g：64+8192=8256MiB，必须写 ≥8GB 的 SD 卡。
LAYOUTS="${LAYOUTS:-emmc:4096 sd8g:8192}"

while [ $# -gt 0 ]; do
	case "$1" in
	--prepare-only) PREPARE_ONLY=1; shift ;;
	--tag) TAG="$2"; shift 2 ;;
	--src) SRC="$2"; shift 2 ;;
	--out) OUT="$2"; shift 2 ;;
	--jobs) JOBS="$2"; shift 2 ;;
	*) echo "未知参数: $1" >&2; exit 2 ;;
	esac
done

# 0. 主机依赖预检（U-Boot 的 RK3528 打包需要 pyelftools；缺了会在跑很久之后才失败）
python3 -c 'import elftools' 2>/dev/null || {
	echo "缺少 Python3 pyelftools：Ubuntu/Debian 请 sudo apt install python3-pyelftools，"
	echo "或 python3 -m pip install --break-system-packages pyelftools" >&2
	exit 1
}

log() { printf '\n\033[1;32m==> %s\033[0m\n' "$*"; }

# collect_kmods <target 产物目录> <out 目录>
# 把编出来的 kmod 包（kmod-*.apk / *.ipk）打成 h28k-kmods-<vermagic>.tar.gz，
# 同时在 out/ 留一份 kmods-index.txt。成功时在 stdout 打印 vermagic，失败时打印空串。
collect_kmods() {
	local tdir="$1" out="$2" stage vermagic kname km=() f
	stage=$(mktemp -d)
	# 老构建（ipk）与新构建（apk）都认；kmods/ 子目录只有 buildbot 才有，顺带兼容
	local kmods_sub
	kmods_sub=$(ls -d "$tdir"/kmods/*/ 2>/dev/null | head -1 || true)
	if [ -n "$kmods_sub" ]; then
		cp -f "$kmods_sub"/*.apk "$kmods_sub"/*.ipk "$stage"/ 2>/dev/null || true
	else
		for f in "$tdir"/packages/kmod-*.apk "$tdir"/packages/kmod-*.ipk; do
			if [ -f "$f" ]; then km+=("$f"); fi
		done
		if [ "${#km[@]}" -gt 0 ]; then cp -f "${km[@]}" "$stage"/; fi
	fi
	if ! ls "$stage" | grep -qE '\.(apk|ipk)$'; then
		log "警告: 没找到 kmod 包（$tdir/packages/kmod-*），跳过 kmods 打包" >&2
		rm -rf "$stage"; return 0
	fi
	# vermagic 从内核包文件名取：kernel-6.12.103~<vermagic>-r1.apk
	vermagic=$(ls "$tdir"/packages/kernel-*.apk 2>/dev/null | head -1 || true)
	if [ -n "$vermagic" ]; then
		vermagic=$(basename "$vermagic")
		vermagic=${vermagic#kernel-}; vermagic=${vermagic#*~}; vermagic=${vermagic%-r*}
	fi
	case "$vermagic" in
		""|*/*|*' '*|kernel-*) vermagic="unknown" ;;
	esac
	[ -n "$vermagic" ] || vermagic="unknown"
	ls "$stage" | grep -E '\.(apk|ipk)$' | sed -E 's/\.(apk|ipk)$//' | sort > "$stage/kmods-index.txt"
	{
		echo "H28K kmods，vermagic=$vermagic"
		echo
		echo "只能在 vermagic 完全相同的固件上安装（同一次构建出来的镜像）。"
		echo "装法："
		echo "  cd /tmp && tar -xzf h28k-kmods-$vermagic.tar.gz"
		echo "  apk add --allow-untrusted /tmp/kmod-*.apk    # ipk 体系用 opkg install /tmp/kmod-*.ipk"
		echo
		echo "vermagic 对不上会报 breaks: world[kmod-xxx] / kernel dependency。"
		echo "设备上核对：uname -r 与 /etc/openwrt_release，或看本文件第一行。"
	} > "$stage/README.txt"
	tar -czf "$out/h28k-kmods-$vermagic.tar.gz" -C "$stage" .
	cp "$stage/kmods-index.txt" "$out/kmods-index.txt"
	log "已打包 kmods: h28k-kmods-$vermagic.tar.gz（$(grep -c . "$out/kmods-index.txt") 个包）" >&2
	rm -rf "$stage"
	printf '%s' "$vermagic"
}

latest_tag() {
	git ls-remote --tags --refs "$REPO" 2>/dev/null \
		| awk '{print $2}' | sed 's#refs/tags/##' \
		| grep -E '^v[0-9]+\.[0-9]+\.[0-9]+$' | sort -V | tail -1
}

[ -n "$TAG" ] || TAG="$(latest_tag)"
[ -n "$TAG" ] || { echo "取不到 ImmortalWrt 的 release tag，请手动指定 TAG=" >&2; exit 1; }
printf '%s' "$TAG" | grep -Eq '^v[0-9]+\.[0-9]+\.[0-9]+$' \
	|| { echo "非法 release tag: $TAG（应为 vX.Y.Z）" >&2; exit 1; }
log "ImmortalWrt release: $TAG (variant=$VARIANT)"
[ -f "$CONFIG_SEED" ] || { echo "配置种子不存在: $CONFIG_SEED" >&2; exit 1; }

# 0.1 构建指纹：上游 tag + feeds 锁定 commit + 本仓库 commit + 配置哈希。
# workflow 预先算过一次；这里按同样算法复算，防止预检与真正编译的输入漂移。
FP_INFO="$(mktemp)"
trap 'rm -f "$FP_INFO"' EXIT
FP_ARGS=(--tag "$TAG" --variant "$VARIANT" --config "$CONFIG_SEED" --info "$FP_INFO")
[ -n "$SEED_EXTRA" ] && FP_ARGS+=(--extra "$SEED_EXTRA")
FINGERPRINT_CALC="$(python3 "$KIT_DIR/scripts/fingerprint.py" "${FP_ARGS[@]}")"
if [ -n "$FINGERPRINT" ] && [ "$FINGERPRINT" != "$FINGERPRINT_CALC" ]; then
	echo "构建指纹不一致：预检=$FINGERPRINT 当前=$FINGERPRINT_CALC" >&2
	echo "说明预检后仓库、配置或 feed 锁定有变化，停止构建。" >&2
	exit 1
fi
FINGERPRINT="$FINGERPRINT_CALC"
log "构建指纹: $FINGERPRINT"

# 磁盘检查：全量编译需要 ~30GB
avail=$(df -Pk "$KIT_DIR" | awk 'NR==2{print int($4/1024/1024)}')
[ "$avail" -ge 20 ] || echo "警告: 可用空间仅 ${avail}GB，全量编译建议 >= 30GB"

# 1. 拉源码（浅克隆到指定 tag）
if [ -d "$SRC/.git" ]; then
	if [ "$(git -C "$SRC" describe --tags --exact-match 2>/dev/null || true)" = "$TAG" ]; then
		log "复用已有源码树: $SRC"
	else
		log "源码树版本不符，重新克隆: $SRC"
		rm -rf "$SRC"
	fi
fi
if [ ! -d "$SRC/.git" ]; then
	log "克隆 $REPO ($TAG)"
	mkdir -p "$(dirname "$SRC")"
	git clone --depth 1 --branch "$TAG" "$REPO" "$SRC"
fi

# 2. 打 H28K 适配补丁（默认版只补上游板级文件；体验版额外投放自研脚本）
log "补 H28K 设备支持（variant=$VARIANT）"
ADAPT_ARGS=(--variant "$VARIANT" --fingerprint "$FINGERPRINT")
[ "$VARIANT" = "experience" ] && ADAPT_ARGS+=(--with-extras)
python3 "$KIT_DIR/scripts/adapt.py" "$SRC" "${ADAPT_ARGS[@]}"

# 3. feeds
if [ "${SKIP_FEEDS:-0}" = 1 ]; then
	log "跳过 feeds（SKIP_FEEDS=1，复用源码树里已有的 feeds）"
else
	log "更新 feeds"
	( cd "$SRC" && ./scripts/feeds update -a && ./scripts/feeds install -a )
fi

# 4. 生成 .config
log "写入 H28K 配置"
cp "$CONFIG_SEED" "$SRC/.config"
[ -n "$SEED_EXTRA" ] && cat "$SEED_EXTRA" >> "$SRC/.config"
make -C "$SRC" defconfig
grep -q 'CONFIG_TARGET_rockchip_armv8_DEVICE_hinlink_h28k=y' "$SRC/.config" \
	|| { echo "配置里没有 hinlink_h28k 设备，补丁未生效" >&2; exit 1; }
# defconfig 之后再落分区大小，免得被 seed 里的值或默认值盖回去
apply_partsize() {
	local mb="$1"
	if grep -q '^CONFIG_TARGET_ROOTFS_PARTSIZE=' "$SRC/.config"; then
		sed -i "s/^CONFIG_TARGET_ROOTFS_PARTSIZE=.*/CONFIG_TARGET_ROOTFS_PARTSIZE=$mb/" "$SRC/.config"
	else
		printf 'CONFIG_TARGET_ROOTFS_PARTSIZE=%s\n' "$mb" >> "$SRC/.config"
	fi
}
for spec in $LAYOUTS; do
	case "$spec" in
	*:*[0-9]*) ;;
	*) echo "LAYOUTS 格式应为 name:rootfs_mb，收到: $spec" >&2; exit 2 ;;
	esac
done
first_layout="${LAYOUTS%% *}"
apply_partsize "${first_layout#*:}"   # 首轮取值；编译循环里会逐轮重写
case "$VARIANT" in
pure|netmode|experience) ;;
*) echo "非法 variant: $VARIANT（pure / netmode / experience）" >&2; exit 1 ;;
esac

want_pkg() {
	grep -q "CONFIG_PACKAGE_$1=y" "$SRC/.config" \
		|| { echo "variant=$VARIANT 缺包 $1（固件里不会有它）" >&2; exit 1; }
}
deny_pkg() {
	if grep -q "CONFIG_PACKAGE_$1=y" "$SRC/.config"; then
		echo "variant=$VARIANT 不应包含自研组件 $1" >&2
		exit 1
	fi
}
if [ "$VARIANT" = "experience" ]; then
	want_pkg luci-app-netmode
	for pkg in kmod-wireguard wireguard-tools luci-proto-wireguard; do want_pkg "$pkg"; done
elif [ "$VARIANT" = "netmode" ]; then
	want_pkg luci-app-netmode
	for pkg in kmod-wireguard wireguard-tools luci-proto-wireguard; do deny_pkg "$pkg"; done
else
	for pkg in luci-app-netmode kmod-wireguard wireguard-tools luci-proto-wireguard; do deny_pkg "$pkg"; done
fi

# 内置 kmod 守门：这些是 apk 按需装 tailscale / docker / OpenClash / USB 网卡 / NAS 的硬依赖。
# 自编译固件的 vermagic 对不上官方 kmod 源，只能 =y 进镜像；只给 =m 时设备上会报
# "kmod-tun (no such package)"（2027-01-02 实测 apk add tailscale 踩过）。
for pkg in kmod-tun kmod-veth kmod-br-netfilter kmod-macvlan kmod-nft-tproxy kmod-nft-socket \
	kmod-sched-cake kmod-ifb kmod-fs-vfat kmod-fs-exfat kmod-fs-ntfs3 kmod-fuse \
	kmod-usb-net kmod-usb-net-cdc-ether kmod-usb-net-rndis kmod-usb-net-cdc-ncm \
	kmod-usb-net-qmi-wwan kmod-usb-net-cdc-mbim kmod-usb-serial-option \
	kmod-bluetooth kmod-btusb kmod-usb-printer kmod-usb-storage-uas; do
	want_pkg "$pkg"
done

log "静态审计（配置/防火墙/OpenClash 默认状态）"
AUDIT_ARGS=("$SRC" "$CONFIG_SEED" "$VARIANT")
[ -n "$SEED_EXTRA" ] && AUDIT_ARGS+=("$SEED_EXTRA")
python3 "$KIT_DIR/scripts/audit_build.py" "${AUDIT_ARGS[@]}"

[ "$PREPARE_ONLY" = 1 ] && { log "仅准备阶段完成: $SRC"; exit 0; }

# 6. 编译：每个 layout 一轮。分区大小只影响 image 打包，第二轮起是增量，
#    只重新生成镜像（几分钟），不会重编包。
mkdir -p "$OUT"
collect_layout() {
	local layout="$1" dir="$SRC/bin/targets/rockchip/armv8" f b
	find "$dir" -maxdepth 1 -name '*hinlink_h28k*' \
		\( -name '*.img.gz' -o -name '*.bin' -o -name '*.itb' -o -name '*.dtb' \) \
		! -name '*-ext4-*' | while read -r f; do
		b="$(basename "$f")"
		cp -f "$f" "$OUT/${b/hinlink_h28k/hinlink_h28k-$layout}"
	done
	if [ "${KEEP_EXT4:-0}" = 1 ]; then
		find "$dir" -maxdepth 1 \
			\( -name '*-ext4-sysupgrade.img.gz' -o -name '*-ext4-rootfs.img.gz' \) \
			| while read -r f; do
			b="$(basename "$f")"
			cp -f "$f" "$OUT/${b/hinlink_h28k/hinlink_h28k-$layout}"
		done
	fi
}

for spec in $LAYOUTS; do
	layout="${spec%%:*}"
	rootfs_mb="${spec#*:}"
	apply_partsize "$rootfs_mb"
	log "编译 layout=$layout（kernel 64MB + rootfs ${rootfs_mb}MB），jobs=$JOBS"
	make -C "$SRC" -j"$JOBS"
	log "收集 layout=$layout 的镜像"
	collect_layout "$layout"
done

# 自编译固件唯一能 apk add 的内核模块来源。
# 注意：普通 make 不会生成 buildbot 那种 bin/targets/<t>/<s>/kmods/<vermagic>/ 目录，
# kmod 包就躺在 bin/targets/<t>/<s>/packages/ 里（apk 体系下是 *.apk），这里挑出来单独发一份。
KMODS_NAME=$(collect_kmods "$SRC/bin/targets/rockchip/armv8" "$OUT" || true)

{
	echo "ImmortalWrt release: $TAG"
	echo "device: hinlink_h28k (HINLINK H28K / Seeed LinkStar H28K, RK3528)"
	echo "variant: $VARIANT"
	echo "config: $(basename "$CONFIG_SEED")"
	if [ -n "$SEED_EXTRA" ]; then echo "seed-extra: $(basename "$SEED_EXTRA")"; fi
	echo "layouts: $LAYOUTS"
	echo "built: $(date -u '+%Y-%m-%dT%H:%M:%SZ')"
	if [ -n "$KMODS_NAME" ]; then echo "kmods: $KMODS_NAME"; fi
} > "$OUT/build-info.txt"
cat "$FP_INFO" >> "$OUT/build-info.txt"

# 校验和必须在 build-info.txt 写完之后算，否则本地跑出来是空的；
# 逐个判存在，缺文件不能让 set -e 把整个脚本杀掉
: > "$OUT/sha256sums.txt"
( cd "$OUT"
  for f in ./*-squashfs-sysupgrade.img.gz build-info.txt h28k-kmods-*.tar.gz kmods-index.txt; do
    if [ -f "$f" ]; then sha256sum "$f" >> sha256sums.txt; fi
  done )

ls -lh "$OUT"
log "完成: $OUT"
