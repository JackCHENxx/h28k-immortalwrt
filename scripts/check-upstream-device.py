#!/usr/bin/env python3
"""检查 ImmortalWrt / OpenWrt 官方是否已经原生支持 hinlink_h28k。

只读 downloads 索引（firmware-selector 用的同一份 profiles.json），不改任何东西。
用途：一旦 ImmortalWrt 官方出现 hinlink_h28k，本仓库里的 dts / U-Boot / armv8.mk /
02_network 补丁就可以退役，只留 netmode 与调优 overlay。

两级判定：
    精确命中  profile 名 / 标题里出现 hinlink_h28k 或 h28k
    相关命中  profile 名 / 标题 / 镜像名里出现 3528（同 SoC 的别的板子，或改了命名）
相关命中只用来兜底"改名导致精确匹配失效"的情形，需要人工判断，不能直接当已支持。

退出码：
    0   官方尚未支持（正常状态，不需要做事）
    10  官方已支持（精确命中；可以退役板级补丁了）
    12  只出现 RK3528 相关设备，未见 H28K 本体（需要人工确认）
    3   所有数据源都取不到（网络问题，不要把"取不到"当成"还没支持"）
"""

import argparse
import json
import sys
import urllib.error
import urllib.request

TARGET = "rockchip/armv8"
PROFILE = "hinlink_h28k"
EXACT_KEYS = ("hinlink_h28k", "h28k")
RELATED_KEYWORD = "3528"

IMMORTALWRT = "https://downloads.immortalwrt.org"
OPENWRT = "https://downloads.openwrt.org"

EXIT_NOT_YET = 0
EXIT_READY = 10
EXIT_RELATED = 12
EXIT_NETWORK = 3


def fetch_json(url, timeout=25, retries=3):
    last = None
    for _ in range(retries):
        try:
            req = urllib.request.Request(url, headers={"User-Agent": "h28k-upstream-watch"})
            with urllib.request.urlopen(req, timeout=timeout) as resp:
                return json.loads(resp.read().decode("utf-8"))
        except urllib.error.HTTPError as exc:
            # 404 = 该版本没有这个 target 的索引，属于正常缺省，不是网络故障
            if exc.code == 404:
                return None
            last = exc
        except Exception as exc:  # noqa: BLE001 - 网络层异常一律重试
            last = exc
    raise RuntimeError("{} 取不到: {}".format(url, last))


def scan(data):
    """返回 (profile 数, 精确命中列表, 相关命中列表)。"""
    profiles = data.get("profiles", {})
    exact, related = [], []
    for key, meta in profiles.items():
        blob = (key + " " + json.dumps(meta, ensure_ascii=False)).lower()
        if any(token in blob for token in EXACT_KEYS):
            exact.append(key)
        elif RELATED_KEYWORD in blob:
            related.append(key)
    return len(profiles), exact, related


def check_profiles(base, path, timeout=25):
    """返回 dict：url / count / exact / related / note。"""
    url = "{}/{}/targets/{}/profiles.json".format(base.rstrip("/"), path, TARGET)
    data = fetch_json(url, timeout=timeout)
    if data is None:
        return {"url": url, "count": None, "exact": [], "related": [], "note": "无该索引（404）"}
    count, exact, related = scan(data)
    return {"url": url, "count": count, "exact": exact, "related": related, "note": ""}


def latest_stable(timeout=25):
    data = fetch_json("{}/.versions.json".format(IMMORTALWRT), timeout=timeout)
    return (data or {}).get("stable_version", "")


def build_report(args):
    sources, errors = [], []

    try:
        stable = latest_stable(args.timeout)
        if not stable:
            errors.append("ImmortalWrt .versions.json 里没有 stable_version")
        else:
            sources.append(("ImmortalWrt {}（稳定版）".format(stable), True,
                            check_profiles(IMMORTALWRT, "releases/" + stable, args.timeout)))
    except RuntimeError as exc:
        errors.append(str(exc))

    try:
        sources.append(("ImmortalWrt snapshots", True,
                        check_profiles(IMMORTALWRT, "snapshots", args.timeout)))
    except RuntimeError as exc:
        errors.append(str(exc))

    try:
        sources.append(("OpenWrt snapshots（参考）", False,
                        check_profiles(OPENWRT, "snapshots", args.timeout)))
    except RuntimeError as exc:
        errors.append(str(exc))

    # 只有 ImmortalWrt 的命中才算数；OpenWrt 只作参考
    ready = [name for name, counts, r in sources if counts and r["exact"]]
    related = [name for name, counts, r in sources if counts and r["related"]]
    return sources, errors, ready, related


def main():
    ap = argparse.ArgumentParser(description="检查官方是否已支持 hinlink_h28k / RK3528")
    ap.add_argument("--timeout", type=int, default=25)
    ap.add_argument("--json", action="store_true", help="输出 JSON，便于其它脚本消费")
    args = ap.parse_args()

    sources, errors, ready, related = build_report(args)

    if args.json:
        print(json.dumps({
            "profile": PROFILE,
            "target": TARGET,
            "ready": bool(ready),
            "ready_sources": ready,
            "related_only": bool(related) and not ready,
            "related_sources": related,
            "sources": [
                {"name": name, "counts_to_ready": counts, "url": r["url"],
                 "profiles": r["count"], "exact": r["exact"],
                 "related": r["related"], "note": r["note"]}
                for name, counts, r in sources
            ],
            "errors": errors,
        }, ensure_ascii=False, indent=2))
    else:
        print("目标：{} / {}（相关关键字：{}）".format(TARGET, PROFILE, RELATED_KEYWORD))
        print("")
        for name, _counts, r in sources:
            if r["count"] is None:
                state = "跳过：{}".format(r["note"])
            elif r["exact"]:
                state = "{} 个 profile，已包含 {}".format(r["count"], "、".join(r["exact"]))
            elif r["related"]:
                state = "{} 个 profile，含 RK3528 相关 {}".format(r["count"], "、".join(r["related"]))
            else:
                state = "{} 个 profile，不含 {}".format(r["count"], PROFILE)
            print("  {:<28} {}".format(name, state))
        print("")
        for err in errors:
            print("  取数失败：{}".format(err), file=sys.stderr)
        if ready:
            print("结论：官方已支持（{}）——本仓库的板级补丁可以退役。".format("、".join(ready)))
        elif related:
            print("结论：只看到 RK3528 相关设备（{}），未见 H28K 本体。".format("、".join(related)))
            print("      可能是上游改了命名，需要人工确认这是不是同一块板子。")
        else:
            print("结论：官方尚未支持，继续用本仓库自建镜像。")

    if not sources:
        return EXIT_NETWORK
    if ready:
        return EXIT_READY
    if related:
        return EXIT_RELATED
    if len(errors) == len(sources):
        return EXIT_NETWORK
    return EXIT_NOT_YET


if __name__ == "__main__":
    sys.exit(main())
