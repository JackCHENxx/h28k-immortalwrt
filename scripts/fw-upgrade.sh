#!/bin/sh
# One-shot firmware upgrade for HINLINK H28K (RK3528), runs ON THE ROUTER.
#
# Pulls the newest image of one variant from this repo's GitHub Releases,
# verifies it against the published sha256sums.txt, then hands it to sysupgrade.
#
#   fw-upgrade.sh [pure|netmode|experience] [--layout emmc|sd8g] [--mirror <spec>] [--check] [--force] [--no-keep]
#
#   (no variant)  default: the variant stamped in /etc/h28k-variant at build time,
#                 or experience when that file is missing (running from the repo)
#   --layout      partition layout of the image; auto-detected from the boot medium
#                 when omitted (emmc = 64MB+4GB, fits the 7456MiB on-board eMMC;
#                 sd8g = 64MB+8GB, needs a >= 8GB SD card and gives ~7.9GB overlay)
#   --mirror      GitHub acceleration prefix (ghproxy-style):
#                 off | gh-proxy | ghproxy-net | gh-proxy-org | custom | https://…
#                 (default: uci h28k-upgrade.main.mirror, else off = github.com direct)
#                 The prefix is prepended to the original GitHub URL, e.g.
#                 https://gh-proxy.com/https://github.com/.../releases/download/...
#                 A failing mirror falls back to github.com directly.
#   --check       only report whether the remote build differs from the one last flashed;
#                 records the verdict in /etc/h28k-upgrade.status (read by the LuCI
#                 banner) and logs a syslog line when an update is available. Never flashes.
#   --force       flash even when the remote fingerprint matches the last flashed one
#   --no-keep     do not carry /etc/config over (sysupgrade -n)
#
# Config (/etc/config/h28k-upgrade, section main):
#   option mirror 'off|gh-proxy|ghproxy-net|gh-proxy-org|custom'
#   option mirror_url 'https://prefix'      (used when mirror=custom)
#
# Notes:
#   - Flashing rewrites the whole boot medium: the partition table comes from the
#     image, so an overlay grown by hand is reset to the layout's size.
#   - Config is kept by default; sysupgrade stashes it and restores it on first boot.
#
# Environment overrides: H28K_REPO (default JackCHENxx/h28k-immortalwrt),
#                       H28K_STATE (fingerprint file, default /etc/h28k-upgrade.last),
#                       H28K_STATUS (check verdict file, default /etc/h28k-upgrade.status),
#                       H28K_MIRROR (same values as --mirror)

set -eu

REPO="${H28K_REPO:-JackCHENxx/h28k-immortalwrt}"
VARIANT=""
LAYOUT=""
OPT_CHECK=0
OPT_FORCE=0
OPT_KEEP=1
STATE="${H28K_STATE:-/etc/h28k-upgrade.last}"
STATUS="${H28K_STATUS:-/etc/h28k-upgrade.status}"
OPT_MIRROR=""

say() { printf '%s\n' "$*"; }
die() { echo "fw-upgrade: $*" >&2; exit 1; }

notify() {
	command -v logger >/dev/null 2>&1 && logger -t h28k-upgrade "$*" 2>/dev/null || true
}

while [ $# -gt 0 ]; do
	a="$1"
	case "$a" in
		pure|netmode|experience) VARIANT="$a" ;;
		--layout)
			shift
			case "${1:-}" in
				emmc|sd8g) LAYOUT="$1" ;;
				*) echo "--layout needs emmc or sd8g" >&2; exit 2 ;;
			esac
			;;
		--layout=emmc|--layout=sd8g) LAYOUT="${a#--layout=}" ;;
		--mirror)
			shift
			[ -n "${1:-}" ] || { echo "--mirror needs a value" >&2; exit 2; }
			OPT_MIRROR="$1"
			;;
		--mirror=*) OPT_MIRROR="${a#--mirror=}" ;;
		--check) OPT_CHECK=1 ;;
		--force) OPT_FORCE=1 ;;
		--no-keep) OPT_KEEP=0 ;;
		-h|--help) sed -n '2,38p' "$0"; exit 0 ;;
		*) echo "unknown argument: $a" >&2; exit 2 ;;
	esac
	shift
done
if [ -z "$VARIANT" ] && [ -r /etc/h28k-variant ]; then
	VARIANT="$(tr -d ' \r\n' < /etc/h28k-variant)"
fi
VARIANT="${VARIANT:-experience}"
case "$VARIANT" in
	pure|netmode|experience) ;;
	*) die "unknown variant: $VARIANT" ;;
esac
TAG="h28k-${VARIANT}"
BASE="https://github.com/${REPO}/releases/download/${TAG}"

# --- GitHub acceleration prefix (ghproxy-style mirror) ----------------------
#   off         download from github.com directly (default)
#   <preset>    gh-proxy | ghproxy-net | gh-proxy-org  (see mirror_preset)
#   custom      use mirror_url from uci h28k-upgrade.main.mirror_url
#   <url>       any http(s) prefix, also via --mirror / H28K_MIRROR
# The original GitHub URL is appended after the prefix; a failing mirror falls
# back to github.com directly so a dead mirror never blocks an update.
uci_get() {
	command -v uci >/dev/null 2>&1 && uci -q get "$1" 2>/dev/null | tr -d ' \r\n' || true
}

mirror_preset() {
	case "$1" in
		gh-proxy|ghproxy) echo "https://gh-proxy.com" ;;
		ghproxy-net) echo "https://ghproxy.net" ;;
		gh-proxy-org) echo "https://gh-proxy.org" ;;
		*) return 1 ;;
	esac
}

MIRROR_SPEC="${OPT_MIRROR:-${H28K_MIRROR:-}}"
MIRROR_URL_CFG=""
if [ -z "${MIRROR_SPEC}" ]; then
	MIRROR_SPEC="$(uci_get h28k-upgrade.main.mirror)"
	MIRROR_URL_CFG="$(uci_get h28k-upgrade.main.mirror_url)"
fi
MIRROR_SPEC="${MIRROR_SPEC:-off}"

MIRROR=""
MIRROR_NAME=""
case "${MIRROR_SPEC}" in
	off|none|direct|false|0) ;;
	custom)
		MIRROR="${MIRROR_URL_CFG%/}"
		MIRROR_NAME="custom"
		[ -n "${MIRROR}" ] || die "mirror=custom but mirror_url is empty in /etc/config/h28k-upgrade"
		case "${MIRROR}" in
			http://*|https://*) ;;
			*) die "mirror_url must start with http:// or https:// (got '${MIRROR}')" ;;
		esac
		;;
	http://*|https://*)
		MIRROR="${MIRROR_SPEC%/}"
		MIRROR_NAME="custom"
		;;
	*)
		MIRROR="$(mirror_preset "${MIRROR_SPEC}" || true)"
		[ -n "${MIRROR}" ] || die "unknown mirror '${MIRROR_SPEC}' (use off | gh-proxy | ghproxy-net | gh-proxy-org | https://…)"
		MIRROR_NAME="${MIRROR_SPEC}"
		;;
esac
case "${MIRROR}" in
	"") MIRROR_SHOW="off (direct github.com)" ;;
	*) MIRROR_SHOW="${MIRROR} (${MIRROR_NAME})" ;;
esac

# --- verdict file read by the LuCI banner (key=value lines)
#     $1 = state (update-available | up-to-date); other fields come from this run
write_status() {
	{
		printf 'checked=%s\n' "$(date -u '+%Y-%m-%dT%H:%M:%SZ')"
		printf 'variant=%s\n' "$VARIANT"
		printf 'layout=%s\n' "$LAYOUT"
		printf 'remote=%s\n' "$REMOTE_ID"
		printf 'built=%s\n' "$REMOTE_DATE"
		printf 'last=%s\n' "$LAST_ID"
		printf 'state=%s\n' "$1"
	} > "${STATUS}.tmp" 2>/dev/null && mv -f "${STATUS}.tmp" "$STATUS" 2>/dev/null || true
}

# --- which layout fits the medium we are actually running from?
# export_bootdevice maps root=PARTUUID back to a block device by reading the MBR
# disk signature, the same way sysupgrade decides its target.
# The helper lib is not `set -eu` clean (it expands optional vars like
# IPKG_INSTROOT / PARTN), so this subshell turns both off before sourcing.
boot_disk() {
	(
		set +eu
		. /lib/functions.sh 2>/dev/null
		. /lib/upgrade/common.sh 2>/dev/null
		export_bootdevice >/dev/null 2>&1 || exit 1
		export_partdevice d 0 >/dev/null 2>&1 || exit 1
		printf '%s' "$d"
	) 2>/dev/null
}

DISK_MB=""
LAYOUT_NOTE=""
AUTO_FAIL=0
if [ -z "${LAYOUT}" ]; then
	disk="$(boot_disk || true)"
	if [ -n "${disk}" ] && [ -r "/sys/class/block/${disk}/size" ]; then
		DISK_MB=$(( $(cat "/sys/class/block/${disk}/size") / 2048 ))
	fi
	if [ -n "${DISK_MB}" ] && [ "${DISK_MB}" -ge 8300 ]; then
		LAYOUT=sd8g
	else
		LAYOUT=emmc
	fi
	if [ -n "${DISK_MB}" ]; then
		LAYOUT_NOTE=" (auto, ${disk}, ${DISK_MB}MiB)"
	else
		AUTO_FAIL=1
		LAYOUT_NOTE=" (auto-detect failed, default; pass --layout emmc|sd8g)"
	fi
fi

IMG="immortalwrt-rockchip-armv8-hinlink_h28k-${LAYOUT}-squashfs-sysupgrade.img.gz"

# --- downloader (ImmortalWrt flavors differ: curl, wget-ssl or uclient-fetch)
if command -v curl >/dev/null 2>&1; then
	_fetch() { curl -fsSL --connect-timeout 20 --max-time 900 -o "$2" "$1"; }
elif command -v wget >/dev/null 2>&1; then
	_fetch() { wget -q -T 30 -O "$2" "$1"; }
elif command -v uclient-fetch >/dev/null 2>&1; then
	_fetch() { uclient-fetch -q -T 30 -O "$2" "$1"; }
else
	die "no curl / wget / uclient-fetch on this system"
fi

# download URL DEST: go through the GitHub acceleration prefix first (when set),
# then fall back to github.com directly.
download() {
	if [ -n "${MIRROR}" ]; then
		if _fetch "${MIRROR}/$1" "$2"; then
			return 0
		fi
		say "mirror download failed (${MIRROR_SHOW}), retrying direct" >&2
		rm -f "$2"
	fi
	_fetch "$1" "$2"
}

command -v sysupgrade >/dev/null 2>&1 || die "sysupgrade not found"
command -v sha256sum >/dev/null 2>&1 || die "sha256sum not found"

say "variant   : ${VARIANT}"
say "release   : ${TAG}"
say "layout    : ${LAYOUT}${LAYOUT_NOTE}"
say "image     : ${IMG}"
say "mirror    : ${MIRROR_SHOW}"
# shellcheck disable=SC1091
say "running   : $(. /etc/openwrt_release 2>/dev/null; printf '%s' "${DISTRIB_DESCRIPTION:-unknown}")"

TMP="$(mktemp -d /tmp/fwup.XXXXXX)"
trap 'rm -rf "$TMP"' EXIT

# --- remote build identity: the fingerprint only changes when the source,
# --- upstream tag, feeds or config change, so a scheduled rebuild that produces
# --- the same bytes is not treated as a new version.
if ! download "${BASE}/build-info.txt" "${TMP}/build-info.txt"; then
	if [ "${OPT_CHECK}" -eq 1 ]; then
		# a failed check is not a verdict: keep the previous status file (it may
		# still say update-available) and only leave a syslog line
		say "check failed: cannot download build-info.txt" >&2
		notify "upgrade check failed: cannot reach GitHub"
		exit 1
	fi
	die "cannot download ${BASE}/build-info.txt"
fi
REMOTE_ID="$(sed -n 's/^fingerprint: *//p' "${TMP}/build-info.txt" | head -n1)"
[ -n "${REMOTE_ID}" ] || REMOTE_ID="$(sha256sum "${TMP}/build-info.txt" | cut -c1-16)"
REMOTE_DATE="$(sed -n 's/^built: *//p' "${TMP}/build-info.txt" | head -n1)"
LAST_ID="$(cat "${STATE}" 2>/dev/null || true)"
# no state file yet (fresh flash, or state lost on sysupgrade): the image itself
# carries the fingerprint it was built from
[ -n "${LAST_ID}" ] || LAST_ID="$(head -n1 /etc/h28k-build 2>/dev/null | tr -d ' \r\n' || true)"

say "remote    : ${REMOTE_ID}${REMOTE_DATE:+ (${REMOTE_DATE})}"
say "last flash: ${LAST_ID:-none}"

if [ "${OPT_CHECK}" -eq 1 ]; then
	if [ "${REMOTE_ID}" = "${LAST_ID}" ]; then
		say "up to date"
		write_status up-to-date
	else
		say "newer build available; run without --check to flash it"
		write_status update-available
		notify "new firmware available: ${VARIANT} ${LAYOUT} ${REMOTE_ID} (${REMOTE_DATE:-unknown}); run fw-upgrade.sh to flash"
	fi
	exit 0
fi

if [ "${AUTO_FAIL}" -eq 1 ] && [ "${OPT_CHECK}" -eq 0 ]; then
	die "cannot auto-detect the boot medium; pass --layout emmc or --layout sd8g"
fi

if [ "${REMOTE_ID}" = "${LAST_ID}" ] && [ "${OPT_FORCE}" -eq 0 ]; then
	say "already on this build (${REMOTE_ID}); use --force to reflash anyway"
	exit 0
fi

# --- fetch and verify the image
say "downloading ${IMG} ..."
download "${BASE}/${IMG}" "${TMP}/image.gz" || die "image download failed"
download "${BASE}/sha256sums.txt" "${TMP}/sha256sums.txt" \
	|| die "cannot download sha256sums.txt"

# sha256sums.txt is produced with `sha256sum ./*`, so names may carry a ./ prefix
WANT="$(awk -v f="${IMG}" '{n=$2; sub(/^\*/, "", n); sub(/^\.\//, "", n); if (n == f) {print $1; exit}}' "${TMP}/sha256sums.txt")"
[ -n "${WANT}" ] || die "image is not listed in sha256sums.txt"
GOT="$(sha256sum "${TMP}/image.gz" | cut -d' ' -f1)"
[ "${WANT}" = "${GOT}" ] || die "sha256 mismatch (want ${WANT}, got ${GOT})"
say "sha256 ok : ${GOT}"

# --- flash
say "flashing; the router will reboot when done"
# Record the fingerprint first so the next --check does not offer the same build,
# but roll it back if sysupgrade refuses, otherwise a failed run stalls upgrades.
printf '%s\n' "${REMOTE_ID}" > "${STATE}"
rm -f "${STATUS}"   # the "update available" banner must not survive the flash
if [ "${OPT_KEEP}" -eq 1 ]; then
	if ! sysupgrade -v "${TMP}/image.gz"; then
		if [ -n "${LAST_ID}" ]; then printf '%s\n' "${LAST_ID}" > "${STATE}"; else rm -f "${STATE}"; fi
		die "sysupgrade failed, nothing was written"
	fi
else
	if ! sysupgrade -v -n "${TMP}/image.gz"; then
		if [ -n "${LAST_ID}" ]; then printf '%s\n' "${LAST_ID}" > "${STATE}"; else rm -f "${STATE}"; fi
		die "sysupgrade failed, nothing was written"
	fi
fi
