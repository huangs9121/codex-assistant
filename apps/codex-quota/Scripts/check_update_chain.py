#!/usr/bin/env python3
"""发版后验证：模拟上一正式版客户端，走一遍 GitHub 自动更新链路。

用法（仓库根或任意目录）：
    python3 apps/codex-quota/Scripts/check_update_chain.py

校验 releases/latest 是否就是 version.env 中的版本，以及旧版客户端
发现、校验、下载该版本所需的全部条件。全部输出 PASS 才算通过。
"""
import tempfile
import plistlib
import hashlib
import json
import re
import subprocess
import sys
import urllib.request
from pathlib import Path

ROOT = Path(__file__).resolve().parents[3]
env = (ROOT / "apps/codex-quota/Scripts/version.env").read_text()
current = re.search(r"APP_VERSION=([\d.]+)", env).group(1)
expected_tag = f"v{current}"

RELEASES_URL = "https://api.github.com/repos/huangs9121/codex-assistant/releases"


def previous_public_tag():
    # A checkout may be shallow or contain local-only tags. Use publication
    # order so the simulated client corresponds to a release users could install.
    releases = {}
    page = 1
    while True:
        request = urllib.request.Request(
            f"{RELEASES_URL}?per_page=100&page={page}",
            headers={"Accept": "application/vnd.github+json", "User-Agent": f"Codex-Quota-Check/{current}"},
        )
        with urllib.request.urlopen(request, timeout=15) as response:
            items = json.load(response)
        for item in items:
            tag = item["tag_name"]
            if (not item["draft"] and not item["prerelease"] and item.get("published_at")
                    and re.fullmatch(r"v[0-9]+\.[0-9]+\.[0-9]+", tag)):
                releases[tag] = item["published_at"]
        if len(items) < 100:
            break
        page += 1

    published = releases.get(expected_tag)
    if not published:
        sys.exit(f"FAIL 未找到当前公开正式版 {expected_tag}")
    prior = [(date, tag) for tag, date in releases.items() if date < published]
    if not prior:
        sys.exit("FAIL 未找到可用于模拟旧客户端的上一公开正式版")
    return max(prior)[1]


prev_tag = previous_public_tag()
UA = f"Codex-Quota/{prev_tag[1:]}"  # 模拟上一正式版客户端

failures = 0
def finish():
    print("---")
    print("RESULT:", "ALL-PASS" if failures == 0 else f"{failures} FAILURES")
    sys.exit(0 if failures == 0 else 1)


def check(name, cond, detail=""):
    global failures
    print(("PASS" if cond else "FAIL"), name, detail)
    if not cond:
        failures += 1

req = urllib.request.Request(
    f"{RELEASES_URL}/latest",
    headers={"Accept": "application/vnd.github+json", "User-Agent": UA},
)
with urllib.request.urlopen(req, timeout=15) as response:
    d = json.load(response)

tag = d["tag_name"]
check("latest 即当前版本", tag == expected_tag, f"{tag} (期望 {expected_tag})")
check("非草稿非预发", not d["draft"] and not d["prerelease"])
expected = f"https://github.com/huangs9121/codex-assistant/releases/tag/{expected_tag}"
check(
    "html_url 精确匹配",
    d["html_url"] == expected,
)
check(
    f"版本比较 {current} > {prev_tag[1:]}",
    tuple(map(int, current.split("."))) > tuple(map(int, prev_tag[1:].split("."))),
)

assets = [a for a in d["assets"] if a["name"] == "Codex.Quota-arm64.zip"]
check("匹配资产唯一", len(assets) == 1, f"共 {len(assets)} 个")
if failures:
    finish()
a = assets[0]
check("contentType", a["content_type"] == "application/zip", a["content_type"])
check("size 范围", 0 < a["size"] <= 100 * 1024 * 1024, f"{a['size']} bytes")
digest = a.get("digest") or ""
check(
    "sha256 digest 存在",
    re.fullmatch(r"sha256:[0-9a-f]{64}", digest) is not None,
)
expected_download = (
    f"https://github.com/huangs9121/codex-assistant/releases/download/{tag}/Codex.Quota-arm64.zip"
)
check(
    "下载 URL 精确匹配",
    a["browser_download_url"] == expected_download,
)
if failures:
    finish()
with urllib.request.urlopen(
    urllib.request.Request(
        a["browser_download_url"],
        headers={"Accept": "application/octet-stream", "User-Agent": UA},
    ),
    timeout=60,
) as response:
    data = response.read(a["size"] + 1)
check("下载 SHA-256 与 digest 一致", hashlib.sha256(data).hexdigest() == digest[7:])
check("下载大小与声明一致", len(data) == a["size"], str(len(data)))
if failures:
    finish()
# Match the old client's extraction contract, not just HTTP and digest checks.
with tempfile.TemporaryDirectory(prefix="codex-update-chain-") as temp:
    temp = Path(temp)
    archive = temp / "update.zip"
    archive.write_bytes(data)
    expanded = temp / "expanded"
    expanded.mkdir()
    extraction = subprocess.run(["/usr/bin/ditto", "-x", "-k", str(archive), str(expanded)], capture_output=True)
    check("旧客户端解压成功", extraction.returncode == 0)
    if failures:
        finish()
    items = list(expanded.iterdir())
    valid_root = len(items) == 1 and items[0].name == "Codex Quota.app" and items[0].is_dir() and not items[0].is_symlink()
    check("旧客户端要求 ZIP 根目录只有应用", valid_root, str([p.name for p in items]))
    if valid_root:
        app = items[0]
        check("应用不含符号链接", not any(p.is_symlink() for p in app.rglob("*")))
        if failures:
            finish()
        info = plistlib.loads((app / "Contents/Info.plist").read_bytes())
        check("应用版本与 Release 一致", info.get("CFBundleShortVersionString") == current)
        check("Bundle ID 正确", info.get("CFBundleIdentifier") == "local.openclaw.codexquota")
        check("应用签名有效", subprocess.run(["/usr/bin/codesign", "--verify", "--deep", "--strict", str(app)], capture_output=True).returncode == 0)
        binary = app / "Contents/MacOS" / info["CFBundleExecutable"]
        check("arm64 架构", subprocess.run(["/usr/bin/lipo", str(binary), "-verify_arch", "arm64"], capture_output=True).returncode == 0)

finish()
