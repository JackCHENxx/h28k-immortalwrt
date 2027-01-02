#!/usr/bin/env python3
"""构建前的静态审计：配置种子、WireGuard 防火墙、OpenClash 默认状态。

用法: audit_build.py <immortalwrt源树> <config种子> <variant>
失败时退出 1，build.sh 会在编译前中止。
"""
import re
import subprocess
import sys
from pathlib import Path

if len(sys.argv) not in (4, 5):
    sys.exit("用法: audit_build.py <src> <config-seed> <variant> [seed-extra]")

src = Path(sys.argv[1])
seed = Path(sys.argv[2])
variant = sys.argv[3]
kit = Path(__file__).resolve().parent.parent
errors = []


def fail(msg):
    errors.append(msg)
    print(f"[audit] FAIL: {msg}", file=sys.stderr)


def ok(msg):
    print(f"[audit] OK: {msg}")


def read(path):
    try:
        return Path(path).read_text(errors="replace")
    except OSError:
        return ""


seed_extra = Path(sys.argv[4]) if len(sys.argv) == 5 else None


def selected():
    # netmode 版 = 种子 + 叠加片段：必须一起算，否则它会被判成“纯净版缺 netmode”
    text = read(seed) + ("\n" + read(seed_extra) if seed_extra else "")
    return {m.group(1) for m in re.finditer(r"^CONFIG_PACKAGE_([^=]+)=y$", text, re.M)}


pkgs = selected()
# 默认版 = 官方包集合 + 板级支持，不装任何自研组件
base_required = {
    "luci",
    "owut",
    "luci-theme-argon",   # 三版统一 Argon 外观，不再用官方 bootstrap
}
for p in sorted(base_required - pkgs):
    fail(f"配置种子缺基础包 {p}")

self_made = {"luci-app-netmode", "kmod-wireguard", "wireguard-tools", "luci-proto-wireguard"}
# 三个版本各自允许的自研件：纯净版 0 个；netmode 版只多角色切换（主路由坏掉时没网装包）；
# 全功能版全给
SELF_MADE_BY_VARIANT = {
    "pure": set(),
    "netmode": {"luci-app-netmode"},
    "experience": set(self_made),
}
if variant not in SELF_MADE_BY_VARIANT:
    fail(f"未知 variant {variant}（pure / netmode / experience）")

experience_required = {
    "luci-app-netmode", "kmod-wireguard", "wireguard-tools", "luci-proto-wireguard",
    "autosamba", "luci-app-samba4", "luci-app-diskman", "luci-app-filemanager", "luci-app-minidlna",
    "luci-app-upnp", "luci-app-ddns", "luci-app-wol", "luci-app-sqm", "luci-app-mwan3",
    "luci-app-nlbwmon", "luci-app-vnstat2", "luci-app-statistics",
    "luci-app-frpc", "luci-app-frps", "luci-app-tailscale-community",
    "luci-app-dockerman",
    "luci-app-openclash",
}
forbidden_any = {"luci-app-passwall", "luci-app-homeproxy"}  # 与 OpenClash 互斥
if variant == "experience":
    for p in sorted(experience_required - pkgs):
        fail(f"体验版缺插件 {p}")
    for p in sorted(forbidden_any & pkgs):
        fail(f"体验版不应同时装互斥代理插件 {p}")
    if "CONFIG_RUBY_ENABLE_YJIT=y" in read(seed):
        fail("体验版开了 Ruby YJIT，会拉 rust/host 导致 Actions 编译失败")
else:
    forbidden = {"luci-app-openclash", "luci-app-dockerman",
                 "autosamba", "luci-app-diskman", "luci-app-filemanager"} \
        | (self_made - SELF_MADE_BY_VARIANT.get(variant, set()))
    for p in sorted(forbidden & pkgs):
        fail(f"{variant} 版不应包含 {p}")

# 只有全功能版才投放 overlay 附加件；纯净版/netmode 版树里只允许上游板级文件
base_files = src / "target/linux/rockchip/armv8/base-files"
extras_in_tree = (base_files / "etc/uci-defaults/99-h28k-tuning").exists()
if variant == "experience":
    if not extras_in_tree:
        fail("体验版树里没有 h28k 附加件（adapt.py 未被要求 --with-extras）")
else:
    if extras_in_tree:
        fail(f"{variant} 版树里出现自研附加件，最小化原则被破坏")
    for rel in ("usr/bin/netmode", "usr/bin/wgctl", "etc/uci-defaults/98-wireguard"):
        if (base_files / rel).exists():
            fail(f"{variant} 版树里出现自研文件 {rel}")

# 官方默认集是否仍在配置里
for p in ("default-settings", "autocore", "automount", "cpufreq"):
    if not (src / "feeds/base/emortal" / p).is_dir():
        fail(f"源码里找不到 emortal 包目录: {p}")
ok("配置种子包集合检查完成")

# WireGuard 后端：UCI 键名与防火墙三件套
wgctl = read(kit / "files/overlay/usr/bin/wgctl")
checks = {
    "DEFAULT_ADDR=10.0.0.1/24": "WireGuard 默认地址不是 10.0.0.1/24",
    "firewall.wg.masq=1": "WireGuard 缺 masq，客户端无法上网",
    "firewall.wg.mtu_fix=1": "WireGuard 缺 mtu_fix，LAN→WG 的 TCP 可能黑洞",
    "firewall.wg_lan": "WireGuard 缺 wg→lan 转发",
    "firewall.lan_wg": "WireGuard 缺 lan→wg 转发",
    "firewall.wg_wan": "WireGuard 缺 wg→wan 转发",
    "firewall.allow_wg": "WireGuard 缺 WAN 放行规则",
    "private_key": "WireGuard 缺正确 private_key 键名",
    "public_key": "WireGuard 缺正确 public_key 键名",
    "allowed_ips": "WireGuard 缺正确 allowed_ips 键名",
    "preshared_key": "WireGuard 缺正确 preshared_key 键名",
}
for needle, msg in checks.items():
    if needle not in wgctl:
        fail(msg)
if re.search(r"uci\s+(?:-q\s+)?delete\s+firewall\b", wgctl):
    fail("wgctl 出现删除整个 firewall 配置的危险操作")
if "uci set firewall.wg.forward=ACCEPT" not in wgctl:
    fail("WireGuard zone 的 forward 不是 ACCEPT")
ok("WireGuard 防火墙逻辑静态检查完成")

init = read(kit / "files/overlay/etc/uci-defaults/98-wireguard")
if "wgctl init" not in init:
    fail("98-wireguard 没有调用 wgctl init")
if not (kit / "files/overlay/etc/uci-defaults/98-wireguard").stat().st_mode & 0o111:
    fail("98-wireguard 没有执行权限")

guard = read(kit / "files/overlay/etc/uci-defaults/99-openclash-firewall-guard")
if "uci -q delete firewall.openclash" not in guard:
    fail("缺 OpenClash 防火墙 include 清理脚本")
if not (kit / "files/overlay/etc/uci-defaults/99-openclash-firewall-guard").stat().st_mode & 0o111:
    fail("99-openclash-firewall-guard 没有执行权限")

bootguard = kit / "files/overlay/etc/init.d/openclash-firewall-guard"
if not bootguard.exists():
    fail("缺每次开机执行的 OpenClash 防火墙 guard")
elif "uci -q delete firewall.openclash" not in read(bootguard):
    fail("开机 guard 没有清理 firewall.openclash")
elif not bootguard.stat().st_mode & 0o111:
    fail("开机 guard 没有执行权限")
rc = kit / "files/overlay/etc/rc.d/S18openclash-firewall-guard"
if not rc.is_symlink() or "openclash-firewall-guard" not in str(rc.resolve()):
    fail("S18openclash-firewall-guard 没有正确启用")

oc_cfg = read(src / "feeds/luci/applications/luci-app-openclash/root/etc/config/openclash")
if not re.search(r"option\s+enable\s+'0'", oc_cfg):
    fail("OpenClash 默认不是 enable=0，开机会改防火墙")
else:
    ok("OpenClash 默认关闭，只有启用时才接管 nftables")

# 脚本语法
for path in [
    kit / "build.sh",
    kit / "scripts/verify_image.sh",
    kit / "files/overlay/usr/bin/wgctl",
    kit / "files/overlay/etc/uci-defaults/98-wireguard",
    kit / "files/overlay/etc/uci-defaults/99-openclash-firewall-guard",
    kit / "files/overlay/etc/init.d/openclash-firewall-guard",
    kit / "package/luci-app-netmode/root/usr/bin/netmode",
    kit / "files/overlay/etc/uci-defaults/99-h28k-tuning",
    kit / "files/overlay/etc/init.d/netmode-luci-cmds",
    kit / "files/common/etc/uci-defaults/99-h28k-upgrade-pref",
]:
    cmd = ["bash", "-n", str(path)] if path.suffix == ".sh" or path.name == "build.sh" else ["sh", "-n", str(path)]
    r = subprocess.run(cmd, capture_output=True, text=True)
    if r.returncode:
        fail(f"语法检查失败 {path}: {r.stderr.strip()}")

for path in [kit / "scripts/fingerprint.py", kit / "scripts/audit_build.py"]:
    r = subprocess.run([sys.executable, "-m", "py_compile", str(path)], capture_output=True, text=True)
    if r.returncode:
        fail(f"Python 语法检查失败 {path}: {r.stderr.strip()}")

wf = read(kit / ".github/workflows/build-h28k.yml")
for bad in ('REL="${{ inputs.tag }}"', 'VARIANT="${{ inputs.variant }}"'):
    if bad in wf:
        fail(f"工作流仍把输入直接插值进 shell: {bad}")
if "INPUT_TAG:" not in wf:
    fail("工作流发布步骤没有通过 env 传 tag")
if "scripts/fingerprint.py" not in wf or "should_build" not in wf:
    fail("工作流没有接入 fingerprint 预检门禁")
if "fingerprint: " not in read(kit / "scripts/fingerprint.py"):
    fail("build-info.txt 没有记录 fingerprint")


# 网络向导后端（netmode）：默认地址、非交互确认、IPv6 一致性、状态退出码
nm = read(kit / "package/luci-app-netmode/root/usr/bin/netmode")
if "DEFAULT_LAN_ROUTER=192.168.1.1" not in nm:
    fail("netmode：主路由默认地址不是 OpenWrt 官方 192.168.1.1")
# 旁路由本机地址、上游都不再写死，出现写死常量说明改回老逻辑了
for hard in ("DEFAULT_LAN_BYPASS=", "DEFAULT_UPSTREAM="):
    if hard in nm:
        fail(f"netmode：又出现写死常量 {hard}，应改为按上游网段挑空闲/显式指定")
if "pick_free_lan" not in nm:
    fail("netmode：旁路由没有按上游网段挑空闲地址")
if re.search(r"(?ms)^pick_upstream\(\) \{.*?^\}", nm) and \
        "return 1" not in re.search(r"(?ms)^pick_upstream\(\) \{.*?^\}", nm).group(0):
    fail("netmode：pick_upstream 探测不到上游时应 return 1，不能回落一个猜的地址")
if "[ -t 0 ] || return 0" in nm:
    fail("netmode：need_yes 又在非 TTY 时静默放行，无确认就会改网络")
if "NETMODE_YES=1" not in nm:
    fail("netmode：缺少 NETMODE_YES 自动化约定")
if "-y|--yes)" not in nm:
    fail("netmode：缺少 --yes 参数支持（LuCI 一键命令依赖它）")
status_fn = re.search(r"(?ms)^cmd_status\(\) \{.*?^\}", nm)
if not status_fn or "return 0" not in status_fn.group(0):
    fail("netmode：cmd_status 没有显式 return 0，LuCI 会把只读状态页判为失败")
# 被 $( ) 调用的辅助函数里不能出现 die：die 只退出子 shell，父进程会拿空值继续写配置
helper = re.search(r"(?ms)^resolve_bypass_lan\(\) \{.*?^\}", nm)
if not helper:
    fail("netmode：找不到 resolve_bypass_lan")
elif "die " in helper.group(0):
    fail("netmode：resolve_bypass_lan 里用了 die，在 $( ) 中会静默失败（LAN IP 可能被写成空）")

dhcp_off = re.search(r"(?ms)off\)(.*?);;", nm)
if not dhcp_off or "ra='disabled'" not in dhcp_off.group(1) or "dhcpv6='disabled'" not in dhcp_off.group(1):
    fail("netmode：dhcp off 没有同时关 RA/DHCPv6，客户端仍会拿到 IPv6 网关")

if "network.lan.proto='static'" not in nm:
    fail("netmode：改 LAN 地址前没有先把 proto 设成 static，DHCP/客户端模式下会静默失效")
if nm.count("uci -q set network.lan.proto='static'") < 4:
    fail("netmode：bypass/router/lanip/setup 都应在改地址前设 proto=static")
if "sync_dhcp_pool" not in nm:
    fail("netmode：缺 DHCP 池按掩码重算（/25 及更小掩码会溢出子网）")
if nm.count("sync_dhcp_pool") < 5:
    fail("netmode：sync_dhcp_pool 没有接到 lanip/router/setup/dhcp on 上")
if "/^0[0-9]/" not in nm:
    fail("netmode：is_ipv4 没拒绝前导零（192.168.1.010 会导致 LAN 起不来）")
if 'DEFAULT_BYPASS_DNS="223.5.5.5 223.6.6.6"' not in nm:
    fail("netmode：旁路由默认 DNS 不是阿里 DNS（223.5.5.5 223.6.6.6）")
if "normalize_dns_list()" not in nm:
    fail("netmode：缺旁路由 DNS 校验/归一化函数")
if 'uci -q set network.lan.dns="$dns"' not in nm:
    fail("netmode：旁路由没有写入可配置 DNS（仍写死上游）")

# 网络向导一级菜单 + 旁路由 DNS 输入框（前端）
menu_txt = read(kit / "package/luci-app-netmode/root/usr/share/luci/menu.d/luci-app-netmode.json")
if '"admin/netmode"' not in menu_txt:
    fail("luci-app-netmode 菜单：网络向导应放在一级菜单 admin/netmode")
if '"admin/network/netmode"' in menu_txt:
    fail("luci-app-netmode 菜单：网络向导仍挂在 Network 二级菜单")
guide_txt = read(kit / "package/luci-app-netmode/htdocs/luci-static/resources/view/netmode/guide.js")
if "DEFAULT_BYPASS_DNS = '223.5.5.5 223.6.6.6'" not in guide_txt:
    fail("网络向导页：旁路由默认 DNS 不是阿里 DNS")
if "DNS 服务器" not in guide_txt or not re.search(
    r"\[\s*'setup'\s*,\s*'bypass'\s*,\s*up\s*,\s*ip\s*\|\|\s*'-'\s*,\s*dns\s*\]",
    guide_txt,
):
    fail("网络向导页：旁路由参数页没有 DNS 输入框或没有传给后端")
if "args[3] !== '-'" not in guide_txt:
    fail("网络向导页：本机地址留空自动挑地址时，不能把占位符 '-' 当成最终 IP")
ok("网络向导一级菜单 / 旁路由 DNS 默认阿里 / 前端传参检查完成")

# 首次开机更新检查：预设 attendedsysupgrade=1，避免 attendedsysupgrade 弹窗询问是否检查更新
pref = kit / "files/common/etc/uci-defaults/99-h28k-upgrade-pref"
if not pref.exists():
    fail("缺 files/common/etc/uci-defaults/99-h28k-upgrade-pref（首次开机仍会弹窗问是否检查更新）")
else:
    ptxt = read(pref)
    if not pref.stat().st_mode & 0o111:
        fail("99-h28k-upgrade-pref 没有执行权限")
    if "login_check_for_upgrades='1'" not in ptxt:
        fail("99-h28k-upgrade-pref 没有把 login_check_for_upgrades 设为 1")
if not (base_files / "etc/uci-defaults/99-h28k-upgrade-pref").exists():
    fail("adapt.py 没有给当前 variant 投放 99-h28k-upgrade-pref（三版首次开机都会弹窗）")
ok("首次开机默认开启固件更新检查（无弹窗）检查完成")

# LuCI 一键命令：每次开机由 init 脚本刷新（uci-defaults 只在首次开机跑，升级会漏）
cmds = kit / "files/overlay/etc/init.d/netmode-luci-cmds"
if not cmds.exists():
    fail("缺 /etc/init.d/netmode-luci-cmds，升级保留配置后一键按钮会失效")
else:
    text = read(cmds)
    for verb, expect in (("bypass", "旁路由"), ("router", "192.168.1.1")):
        m = re.search(r"luci\.netmode_%s\.command='([^']*)'" % verb, text)
        if not m:
            fail(f"netmode-luci-cmds：没有注册 netmode_{verb}")
        elif "--yes" not in m.group(1):
            # 必须是 --yes：luci-app-commands 会给含 "=" 的参数补单引号，
            # 'NETMODE_YES=1' 会被 dash 当命令名，按钮直接 not found
            fail(f"netmode-luci-cmds：netmode_{verb} 没有用 --yes，LuCI 里会执行失败")
        n = re.search(r"luci\.netmode_%s\.name='([^']*)'" % verb, text)
        if n and expect not in n.group(1):
            fail(f"netmode-luci-cmds：netmode_{verb} 按钮名没有写明目标地址 {expect}")
    m = re.search(r"luci\.netmode_auto\.command='([^']*)'", text)
    if not m or "--yes auto" not in m.group(1):
        fail("netmode-luci-cmds：没有注册 netmode_auto（或没带 --yes，LuCI 里会失败）")
    m = re.search(r"luci\.netmode_auto_dry\.command='([^']*)'", text)
    if not m or "--dry-run" not in m.group(1):
        fail("netmode-luci-cmds：缺只探测按钮 netmode_auto_dry")
    if not cmds.stat().st_mode & 0o111:
        fail("netmode-luci-cmds 没有执行权限")
    rc = kit / "files/overlay/etc/rc.d/S19netmode-luci-cmds"
    if not rc.is_symlink() or "netmode-luci-cmds" not in str(rc.resolve()):
        fail("S19netmode-luci-cmds 没有正确启用")

tuning = read(kit / "files/overlay/etc/uci-defaults/99-h28k-tuning")
if "netmode-luci-cmds start" not in tuning:
    fail("99-h28k-tuning 首次开机没有注册 LuCI 一键命令")

# 自动适配：探测钩子只读、被 $( ) 调用的函数不得 die、失败必须回滚、默认不开机自启
probe = kit / "package/luci-app-netmode/root/usr/lib/netmode/dhcp-probe.sh"
if not probe.exists():
    fail("缺 usr/lib/netmode/dhcp-probe.sh，netmode auto 无法探测 LAN 侧 DHCP")
else:
    pt = read(probe)
    if not probe.stat().st_mode & 0o111:
        fail("dhcp-probe.sh 没有执行权限，udhcpc 调不起来")
    for bad in ("ip addr", "ifconfig", "uci set", "uci -q set"):
        if bad in pt:
            fail(f"dhcp-probe.sh 里出现 `{bad}`：探测不能改接口/配置，会直接改坏现场")
if "/usr/lib/netmode/dhcp-probe.sh" not in nm:
    fail("netmode 没有把 udhcpc 指到只读探测钩子")
if "cmd_auto()" not in nm or "auto)    shift; cmd_auto" not in nm:
    fail("netmode 缺 auto 子命令或没有接入 dispatch")
for fn in ("probe_peer", "pick_free_lan", "addr_free", "verify_net"):
    blk = re.search(r"(?ms)^%s\(\) \{.*?^\}" % fn, nm)
    if not blk:
        fail(f"netmode 缺自动适配辅助函数 {fn}")
    elif fn in ("probe_peer", "pick_free_lan", "addr_free") and "die " in blk.group(0):
        fail(f"{fn} 里用了 die，而它在 $( ) 中被调用，父进程会拿空值继续写配置")
auto_fn = re.search(r"(?ms)^cmd_auto\(\) \{.*?^\}", nm)
if not auto_fn or "cmd_restore" not in auto_fn.group(0):
    fail("cmd_auto 没有在自检失败时回滚（必须调 cmd_restore）")
if "verify_net" not in (auto_fn.group(0) if auto_fn else ""):
    fail("cmd_auto 应用后没有验证")
init_auto = kit / "files/overlay/etc/init.d/netmode-auto"
if not init_auto.exists():
    fail("缺 /etc/init.d/netmode-auto（开机自动适配入口）")
else:
    it = read(init_auto)
    if "@mode[0].auto" not in it:
        fail("netmode-auto 没有读 auto 开关，会无条件改网络")
    if not init_auto.stat().st_mode & 0o111:
        fail("netmode-auto 没有执行权限")
    if (kit / "files/overlay/etc/rc.d/S99netmode-auto").exists():
        fail("netmode-auto 被默认启用：自动改网络必须默认关闭")
if "netmode.@mode[0].auto='0'" not in tuning:
    fail("99-h28k-tuning 没有把开机自动适配默认设为关")

ok("netmode 默认地址 / 非交互确认 / 命令注册 / 自动适配检查完成")

if errors:
    print(f"[audit] {len(errors)} 项失败，停止构建", file=sys.stderr)
    sys.exit(1)
print("[audit] 全部静态审计通过")
