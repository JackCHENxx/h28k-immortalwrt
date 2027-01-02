#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
给一份干净的 ImmortalWrt 源码树补上 HINLINK H28K (RK3528) 支持。

原则：对上游的改动只保留“不补就开不了机 / 上不了网”的部分，而且每一处
都与 OpenWrt master 里 h28k 的官方实现逐字一致 —— 将来上游收编这个设备时，
本套件只需要整体删除，不需要翻译。

补丁面（共 6 处，全部来自上游 OpenWrt）：
  1. 设备树            files/rk3528-hinlink-h28k.dts（上游 Linux 原文 + 7 行 LED）
  2. 镜像设备定义      image/armv8.mk 的 Device/hinlink_h28k
  3. 网口 LAN/WAN      armv8/base-files/etc/board.d/02_network
  4. MAC 地址生成      同上（mmcblk0 CID 派生）
  5. LED 与 IRQ        board.d/01_leds、hotplug.d/net/40-net-smp-affinity
  6. U-Boot 目标与板级  package/boot/uboot-rockchip（补丁与 OpenWrt 107 号补丁相同）

明确不做（避免“莫名其妙的地方出 bug”）：
  * 不改 dnsmasq 默认 DHCP 池、不改 swappiness/zram/flow offloading；
  * 默认版不投放调优 / wgctl（netmode 角色切换随 luci-app-netmode 包进镜像），
    这些只在 --with-extras（体验版）时作为 base-files overlay 投放。

用法: python3 scripts/adapt.py <immortalwrt 源码目录> [--with-extras] [--variant V] [--fingerprint FP] [--force]
  --variant / --fingerprint 写进镜像的 /etc/h28k-variant 与 /etc/h28k-build（设备端升级用）
"""

import argparse
import os
import re
import shutil
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
KIT = os.path.dirname(HERE)

DTS_REL = "target/linux/rockchip/files/arch/arm64/boot/dts/rockchip/rk3528-hinlink-h28k.dts"
STAMP = ".h28k-kit.applied"

# 以下四段全部照抄 OpenWrt master（target/linux/rockchip），不要凭记忆改写
DEVICE_BLOCK = """define Device/hinlink_h28k
  $(Device/rk3528)
  DEVICE_VENDOR := HINLINK
  DEVICE_MODEL := H28K
  DEVICE_ALT0_VENDOR := LinkStar
  DEVICE_ALT0_MODEL := H28K
  DEVICE_DTS := rk3528-hinlink-h28k
  UBOOT_DEVICE_NAME := hinlink-h28k-rk3528
  DEVICE_PACKAGES := kmod-button-hotplug kmod-input-adc-keys kmod-r8169
endef
TARGET_DEVICES += hinlink_h28k

"""

UBOOT_BLOCK = """define U-Boot/hinlink-h28k-rk3528
  $(U-Boot/rk3528/Default)
  NAME:=HINLINK H28K
  BUILD_DEVICES:= \\
    hinlink_h28k
endef

"""

# 网口：上游写法只声明 LAN/WAN，LAN 地址交给 config_generate 的官方默认 192.168.1.1
NET_ARM = """	hinlink,h28k)
		ucidef_set_interfaces_lan_wan 'eth0' 'eth1'
		;;
"""

MAC_ARM = """	hinlink,h28k)
		wan_mac=$(macaddr_generate_from_mmc_cid mmcblk0)
		lan_mac=$(macaddr_add "$wan_mac" 1)
		;;
"""

LED_ARM = """hinlink,h28k)
	ucidef_set_led_netdev "wan" "WAN" "blue:wan" "eth1"
	ucidef_set_led_netdev "lan" "LAN" "amber:lan" "eth0"
	;;
"""

AFF_ARM = """hinlink,h28k)
	set_interface_core 2 "eth0"
	set_interface_core 4 "eth1"
	;;
"""

UBOOT_PATCH_SRC = os.path.join(KIT, "patches", "uboot-board-rockchip-add-HINLINK-H28K.patch")

log = []


def note(msg):
    log.append(msg)
    print("[adapt] " + msg)


def read(path):
    with open(path, "r", encoding="utf-8") as f:
        return f.read()


def write(path, text):
    with open(path, "w", encoding="utf-8") as f:
        f.write(text)


def die(msg):
    sys.exit("[adapt] 失败: " + msg)


def prepend_case_arm(path, arm, marker_regex):
    """把一条 case 分支插到第 occurrence 个 case 的第一条分支之前（先匹配先执行，最稳）。

    纯插入，不改上游任何一行，也不依赖相邻板子的名字。
    """
    body = read(path)
    if re.search(marker_regex, body):
        note("跳过（已存在分支 %s）: %s" % (marker_regex, os.path.relpath(path, SRC)))
        return
    need = getattr(prepend_case_arm, "_occurrence", 1)
    matches = list(re.finditer(r'(?m)^\s*case\s+[^;\n]+?\s+in\s*$', body))
    if len(matches) < need:
        die("%s 里找不到第 %d 个 case 分支（上游结构变了）" % (os.path.relpath(path, SRC), need))
    match = matches[need - 1]
    line_end = body.find("\n", match.end())
    if line_end < 0:
        die("%s 的 case 行不完整" % os.path.relpath(path, SRC))
    body = body[:line_end + 1] + arm + body[line_end + 1:]
    write(path, body)
    note("已插入分支 %s: %s" % (marker_regex, os.path.relpath(path, SRC)))


def set_case_occurrence(n):
    prepend_case_arm._occurrence = n


def copy_base_overlay(src_root):
    """把一套 overlay 文件拷进 target/linux/rockchip/armv8/base-files。"""
    target = os.path.join(SRC, "target/linux/rockchip")
    for root, _dirs, files in os.walk(src_root):
        for f in files:
            src_file = os.path.join(root, f)
            rel = os.path.relpath(src_file, src_root)
            dst_file = os.path.join(target, "armv8/base-files", rel)
            os.makedirs(os.path.dirname(dst_file), exist_ok=True)
            if os.path.islink(src_file):
                if os.path.lexists(dst_file):
                    os.unlink(dst_file)
                os.symlink(os.readlink(src_file), dst_file)
                continue
            shutil.copyfile(src_file, dst_file)
            os.chmod(dst_file, 0o755 if os.access(src_file, os.X_OK) else 0o644)


def install_extras():
    """体验版附加件：netmode / wgctl / 调优 / OpenClash guard，作为 base-files overlay 投放。"""
    target = os.path.join(SRC, "target/linux/rockchip")
    overlay_src = os.path.join(KIT, "files/overlay")
    tuning_dst = os.path.join(target, "armv8/base-files/etc/uci-defaults/99-h28k-tuning")
    copy_base_overlay(overlay_src)
    note("已投放体验版附加件: " + os.path.relpath(tuning_dst, SRC))


def main():
    global SRC
    ap = argparse.ArgumentParser()
    ap.add_argument("src", help="ImmortalWrt 源码目录")
    ap.add_argument("--with-extras", action="store_true",
                    help="额外投放自研脚本（netmode / wgctl / 调优），仅体验版使用")
    ap.add_argument("--variant", choices=["pure", "netmode", "experience"], default="experience",
                    help="镜像 variant，写进 /etc/h28k-variant（fw-upgrade.sh 缺省按它选 Release）")
    ap.add_argument("--fingerprint", default="",
                    help="构建指纹，写进 /etc/h28k-build（每日检查的对照基线）")
    ap.add_argument("--force", action="store_true", help="即使检测到上游已支持 H28K 也继续")
    args = ap.parse_args()
    SRC = os.path.abspath(args.src)

    target = os.path.join(SRC, "target/linux/rockchip")
    if not os.path.isdir(target):
        die("%s 不像 ImmortalWrt 源码树" % SRC)

    image_mk = os.path.join(target, "image/armv8.mk")
    uboot_mk = os.path.join(SRC, "package/boot/uboot-rockchip/Makefile")
    base_etc = os.path.join(target, "armv8/base-files/etc")

    # 0. 上游已收录则停下：宁可失败，也不要覆盖上游更新的板级实现
    stamped = os.path.exists(os.path.join(SRC, STAMP))
    ours_marker = re.search(r"hinlink,h28k\)\s*\n\s*ucidef_set_interfaces_lan_wan",
                            read(os.path.join(base_etc, "board.d/02_network"))) is not None
    if not stamped and not ours_marker and re.search(r"(?m)^define Device/hinlink_h28k\b", read(image_mk)):
        if not args.force:
            die("上游 ImmortalWrt 已收录 H28K（出现 Device/hinlink_h28k）。"
                "本套件不应覆盖上游实现，请人工合并 dts/board.d/U-Boot 后再发布；"
                "确认要沿用本套件时加 --force。")
        note("检测到上游已支持 H28K，--force 继续覆盖")

    # 1. 内核设备树：上游已有就保留，避免把上游的修复覆盖掉
    dts_dst = os.path.join(SRC, DTS_REL)
    if os.path.exists(dts_dst) and not stamped and not ours_marker:
        note("已存在上游设备树，保留不覆盖: " + DTS_REL)
    else:
        os.makedirs(os.path.dirname(dts_dst), exist_ok=True)
        shutil.copyfile(os.path.join(KIT, "files/rk3528-hinlink-h28k.dts"), dts_dst)
        note("已投放内核设备树: " + DTS_REL)

    # 2. 镜像设备定义：锚点没了就追加到文件末尾（makefile 顺序不影响）
    body = read(image_mk)
    if "Device/hinlink_h28k" in body:
        note("跳过（已存在 设备定义）")
    elif "define Device/radxa_e20c\n" in body and body.count("define Device/radxa_e20c\n") == 1:
        write(image_mk, body.replace("define Device/radxa_e20c\n", DEVICE_BLOCK + "define Device/radxa_e20c\n", 1))
        note("已插入设备定义（radxa_e20c 之前）")
    else:
        write(image_mk, body + "\n" + DEVICE_BLOCK)
        note("已追加设备定义（文件末尾）")

    # 3. U-Boot 目标
    body = read(uboot_mk)
    if "U-Boot/hinlink-h28k-rk3528" not in body:
        if "define U-Boot/radxa-e20c-rk3528\n" in body:
            body = body.replace("define U-Boot/radxa-e20c-rk3528\n", UBOOT_BLOCK + "define U-Boot/radxa-e20c-rk3528\n", 1)
        else:
            anchor = "$(eval $(call BuildPackage/U-Boot))"
            if anchor not in body:
                die("U-Boot Makefile 结构变化：既没有 radxa-e20c 锚点，也没有 BuildPackage/U-Boot")
            body = body.replace(anchor, UBOOT_BLOCK + anchor, 1)
        write(uboot_mk, body)
        note("已插入 U-Boot 目标")
    else:
        note("跳过（已存在 U-Boot 目标）")

    body = read(uboot_mk)
    if "  hinlink-h28k-rk3528 \\\n" not in body:
        if "  radxa-e20c-rk3528 \\\n" in body:
            body = body.replace("  radxa-e20c-rk3528 \\\n", "  hinlink-h28k-rk3528 \\\n  radxa-e20c-rk3528 \\\n", 1)
        elif "UBOOT_TARGETS := \\\n" in body:
            body = body.replace("UBOOT_TARGETS := \\\n", "UBOOT_TARGETS := \\\n  hinlink-h28k-rk3528 \\\n", 1)
        else:
            die("UBOOT_TARGETS 列表结构变化，找不到插入点")
        write(uboot_mk, body)
        note("已加入 UBOOT_TARGETS 列表")

    # 4. U-Boot 板级补丁（U-Boot 2025.10 还没有这块板，补丁内容与 OpenWrt 107 号一致）
    up_dir = os.path.join(SRC, "package/boot/uboot-rockchip/patches")
    if any("HINLINK-H28K" in f for f in os.listdir(up_dir)):
        note("跳过（U-Boot 补丁已存在）")
    else:
        for n in range(117, 200):
            dst = os.path.join(up_dir, "%03d-board-rockchip-add-HINLINK-H28K.patch" % n)
            if not os.path.exists(dst):
                shutil.copyfile(UBOOT_PATCH_SRC, dst)
                note("已加入 U-Boot 板级补丁: " + os.path.basename(dst))
                break
        else:
            die("U-Boot patches 目录里没有空号可用")

    # 5. base-files：网口 / MAC / LED / IRQ（全部为上游原文）
    leds = os.path.join(base_etc, "board.d/01_leds")
    set_case_occurrence(1)
    prepend_case_arm(leds, LED_ARM, r'ucidef_set_led_netdev "wan" "WAN" "blue:wan" "eth1"')

    net = os.path.join(base_etc, "board.d/02_network")
    set_case_occurrence(1)
    prepend_case_arm(net, NET_ARM, r"hinlink,h28k\)\s*\n\s*ucidef_set_interfaces_lan_wan")
    set_case_occurrence(2)
    prepend_case_arm(net, MAC_ARM, r"hinlink,h28k\)\s*\n\s*wan_mac=\$\(macaddr_generate_from_mmc_cid mmcblk0\)")

    aff = os.path.join(base_etc, "hotplug.d/net/40-net-smp-affinity")
    set_case_occurrence(1)
    prepend_case_arm(aff, AFF_ARM, r'hinlink,h28k\)\s*\n\tset_interface_core 2 "eth0"')

    # 6. 可选附加件（体验版）与 LuCI 应用（默认版也不装，仅入库备用）
    if args.with_extras:
        install_extras()
    else:
        note("默认版：不投放任何自研脚本（netmode / wgctl / 调优）")

    # 三版通用：首次开机预设 attendedsysupgrade 检查更新=开，避免状态页弹窗问 Yes/No
    copy_base_overlay(os.path.join(KIT, "files/common"))
    upgrade_pref_dst = os.path.join(target, "armv8/base-files/etc/uci-defaults/99-h28k-upgrade-pref")
    note("已投放首次开机更新检查预设: " + os.path.relpath(upgrade_pref_dst, SRC))

    legacy = os.path.join(SRC, "package", "luci-app-h28k-mode")
    if os.path.isdir(legacy):
        shutil.rmtree(legacy)
        note("已清理旧应用目录: package/luci-app-h28k-mode")

    pkg_src = os.path.join(KIT, "package", "luci-app-netmode")
    pkg_dst = os.path.join(SRC, "package", "luci-app-netmode")
    if os.path.isdir(pkg_dst):
        shutil.rmtree(pkg_dst)
    shutil.copytree(pkg_src, pkg_dst)
    note("已投放 LuCI 网络向导源码: package/luci-app-netmode")

    # 设备端升级与每日检查（三版通用，只检查不自动刷）：
    #   /usr/bin/fw-upgrade.sh  fw-upgrade.sh（--check 只回报，不刷）
    #   /etc/h28k-variant       本镜像的 variant；fw-upgrade.sh 缺省按它选 Release
    #   /etc/h28k-build         本镜像的构建指纹；没有刷写记录时的对照基线
    #   /etc/crontabs/root      每天 04:15（设备时区）跑一次 --check：
    #                           有新构建 -> 写 syslog + LuCI 网络向导页顶部横幅
    bf = os.path.join(target, "armv8/base-files")
    up_dst = os.path.join(bf, "usr/bin/fw-upgrade.sh")
    os.makedirs(os.path.dirname(up_dst), exist_ok=True)
    shutil.copyfile(os.path.join(KIT, "scripts", "fw-upgrade.sh"), up_dst)
    os.chmod(up_dst, 0o755)
    var_dst = os.path.join(bf, "etc/h28k-variant")
    build_dst = os.path.join(bf, "etc/h28k-build")
    os.makedirs(os.path.dirname(var_dst), exist_ok=True)
    write(var_dst, args.variant + "\n")
    write(build_dst, (args.fingerprint or "") + "\n")
    cron_dst = os.path.join(bf, "etc/crontabs/root")
    os.makedirs(os.path.dirname(cron_dst), exist_ok=True)
    write(cron_dst,
          "# daily firmware check: report only (syslog + LuCI banner), never flashes\n"
          "15 4 * * * /usr/bin/fw-upgrade.sh --check >/dev/null 2>&1\n")
    note("已投放升级脚本与每日检查（variant=%s）" % args.variant)

    # 7. 自检
    net_txt = read(net)
    dhcp_tpl = os.path.join(SRC, "package/network/services/dnsmasq/files/dhcp.conf")
    tuning_dst = os.path.join(target, "armv8/base-files/etc/uci-defaults/99-h28k-tuning")
    checks = {
        "设备定义": "Device/hinlink_h28k" in read(image_mk),
        "U-Boot 目标": "U-Boot/hinlink-h28k-rk3528" in read(uboot_mk),
        "U-Boot 列表": "  hinlink-h28k-rk3528 \\\n" in read(uboot_mk),
        "网口映射": 'ucidef_set_interfaces_lan_wan \'eth0\' \'eth1\'' in net_txt,
        "未写死 LAN 地址": 'ipaddr "192.168.1.1"' not in net_txt,
        "LED 配置": re.search(r'hinlink,h28k\)[^\n]*\n\s*ucidef_set_led_netdev "wan"', read(leds)) is not None,
        "IRQ 绑核": re.search(r'hinlink,h28k\)[^\n]*\n\tset_interface_core 2 "eth0"', read(aff)) is not None,
        "内核 dts": os.path.exists(dts_dst),
        "dnsmasq 默认池未改": re.search(r"(?m)^\toption start\s+100$", read(dhcp_tpl)) is not None,
        "升级脚本可执行": os.access(up_dst, os.X_OK),
        "variant 标记": read(var_dst).strip() == args.variant,
        "指纹标记": (not args.fingerprint) or read(build_dst).strip() == args.fingerprint,
        "每日检查 cron": "/usr/bin/fw-upgrade.sh --check" in read(cron_dst),
        "首次开机默认检查更新": os.access(upgrade_pref_dst, os.X_OK)
            and "login_check_for_upgrades='1'" in read(upgrade_pref_dst),
    }
    if args.with_extras:
        checks["附加件已投放"] = os.access(tuning_dst, os.X_OK)
        checks["wgctl 已投放"] = os.access(os.path.join(target, "armv8/base-files/usr/bin/wgctl"), os.X_OK)
    else:
        checks["无附加件"] = not os.path.exists(tuning_dst)
        checks["无 wgctl"] = not os.path.exists(os.path.join(target, "armv8/base-files/usr/bin/wgctl"))
    bad = [k for k, v in checks.items() if not v]
    print("\n[adapt] 自检: " + ", ".join("%s=%s" % (k, "OK" if v else "FAIL") for k, v in checks.items()))
    if bad:
        die("自检未通过: " + ", ".join(bad))

    with open(os.path.join(SRC, STAMP), "w", encoding="utf-8") as f:
        f.write("h28k-kit patched\n")
    print("[adapt] 完成：H28K 支持已就绪")


if __name__ == "__main__":
    main()
