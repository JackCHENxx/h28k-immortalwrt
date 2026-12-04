#!/usr/bin/env python3
"""构建前的静态审计：配置种子、WireGuard 防火墙、OpenClash 默认状态。

用法: audit_build.py <immortalwrt源树> <config种子> <variant>
失败时退出 1，build.sh 会在编译前中止。
"""
import re
import subprocess
import sys
from pathlib import Path

if len(sys.argv) != 4:
    sys.exit("用法: audit_build.py <src> <config-seed> <variant>")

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


def selected():
    text = read(seed)
    return {m.group(1) for m in re.finditer(r"^CONFIG_PACKAGE_([^=]+)=y$", text, re.M)}


pkgs = selected()
base_required = {
    "luci",
    "luci-app-netmode",
    "kmod-wireguard",
    "wireguard-tools",
    "luci-proto-wireguard",
    "owut",
}
for p in sorted(base_required - pkgs):
    fail(f"配置种子缺基础包 {p}")

experience_required = {
    "luci-theme-argon", "luci-app-argon-config",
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
    for p in sorted({"luci-theme-argon", "luci-app-openclash", "luci-app-dockerman",
                     "autosamba", "luci-app-diskman", "luci-app-filemanager"} & pkgs):
        fail(f"默认版不应包含体验插件 {p}")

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
    kit / "files/overlay/usr/bin/netmode",
    kit / "files/overlay/etc/uci-defaults/99-h28k-tuning",
    kit / "files/overlay/etc/init.d/netmode-luci-cmds",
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
nm = read(kit / "files/overlay/usr/bin/netmode")
if "DEFAULT_LAN_ROUTER=192.168.2.1" not in nm:
    fail("netmode：主路由默认地址不是 192.168.2.1")
if "DEFAULT_LAN_BYPASS=192.168.2.10" not in nm:
    fail("netmode：旁路由默认地址不是 192.168.2.10")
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
    fail("netmode：is_ipv4 没拒绝前导零（192.168.2.010 会导致 LAN 起不来）")

# LuCI 一键命令：每次开机由 init 脚本刷新（uci-defaults 只在首次开机跑，升级会漏）
cmds = kit / "files/overlay/etc/init.d/netmode-luci-cmds"
if not cmds.exists():
    fail("缺 /etc/init.d/netmode-luci-cmds，升级保留配置后一键按钮会失效")
else:
    text = read(cmds)
    for verb, expect in (("bypass", "192.168.2.10"), ("router", "192.168.2.1")):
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
    if not cmds.stat().st_mode & 0o111:
        fail("netmode-luci-cmds 没有执行权限")
    rc = kit / "files/overlay/etc/rc.d/S19netmode-luci-cmds"
    if not rc.is_symlink() or "netmode-luci-cmds" not in str(rc.resolve()):
        fail("S19netmode-luci-cmds 没有正确启用")

tuning = read(kit / "files/overlay/etc/uci-defaults/99-h28k-tuning")
if "netmode-luci-cmds start" not in tuning:
    fail("99-h28k-tuning 首次开机没有注册 LuCI 一键命令")

ok("netmode 默认地址 / 非交互确认 / 命令注册检查完成")

if errors:
    print(f"[audit] {len(errors)} 项失败，停止构建", file=sys.stderr)
    sys.exit(1)
print("[audit] 全部静态审计通过")
