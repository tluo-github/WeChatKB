#!/usr/bin/env python3
"""下载微信视频号分享链接（weixin.qq.com/sph/xxx）为可播放 mp4。

解析链参考 GitHub codersjj/sph-downloader：sph 短链 → content_id（id##1）
→ sph.miuistore.com /sph/public/quick（需 enc.js 本地 AlgoSign 签名）
→ 返回加密视频流地址 + base64 XOR 密钥 → 下载并把文件头部按密钥 XOR 还原。
依赖：node（生成签名）、ffprobe（可选，用于完整性校验）。
"""
import base64
import hashlib
import json
import os
import pathlib
import re
import subprocess
import sys
import tempfile
import time
import urllib.error
import urllib.parse
import urllib.request

SIGN_MJS = pathlib.Path(__file__).resolve().parent / "sign.mjs"
API = "https://sph.miuistore.com/sph/public/quick"
CACHE_DIR = pathlib.Path(tempfile.gettempdir()) / "wechatkb-sph-cache"
CACHE_TTL_SECONDS = 30 * 60
MAX_FILENAME_STEM_BYTES = 180
UA = ("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 "
      "(KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36")


def content_id(url: str) -> str:
    m = re.search(r"/sph/([A-Za-z0-9_-]+)", url) or re.search(r"[?&]id=([A-Za-z0-9_-]+)", url)
    if not m:
        sys.exit(f"无法识别的链接：{url}")
    return m.group(1) + "##1"


def safe_stem(raw: str | None, fallback: str, max_bytes: int = MAX_FILENAME_STEM_BYTES) -> str:
    """把视频号多行标题清理为安全文件名，并按 UTF-8 字节长度截断，避免 macOS/Linux Errno 63。"""
    text = (raw or "").strip()
    if text:
        # 视频号标题常包含多行简介与标签，优先取首个非空行；再清理非法字符与多余空白
        first_line = next((line.strip() for line in text.splitlines() if line.strip()), "")
        text = first_line or text
    cleaned = re.sub(r'[\\/:*?"<>|\x00-\x1f\r\n]+', "_", text)
    cleaned = re.sub(r"\s+", " ", cleaned).strip(" ._")
    if not cleaned:
        cleaned = re.sub(r"[^A-Za-z0-9_-]+", "_", fallback).strip(" ._") or "wechat-video"

    encoded = cleaned.encode("utf-8")
    if len(encoded) > max_bytes:
        # 逐字符截断，避免切坏多字节 UTF-8 字符
        chars: list[str] = []
        used = 0
        for ch in cleaned:
            ch_bytes = len(ch.encode("utf-8"))
            if used + ch_bytes > max_bytes:
                break
            chars.append(ch)
            used += ch_bytes
        cleaned = "".join(chars).rstrip(" ._") or "wechat-video"
    return cleaned


def _cache_path(cid: str) -> pathlib.Path:
    digest = hashlib.sha256(cid.encode("utf-8")).hexdigest()[:16]
    return CACHE_DIR / f"{digest}.json"


def load_cached_resolve(cid: str) -> dict | None:
    path = _cache_path(cid)
    try:
        if not path.is_file():
            return None
        if time.time() - path.stat().st_mtime > CACHE_TTL_SECONDS:
            return None
        data = json.loads(path.read_text(encoding="utf-8"))
        if data.get("error") == 0 and data.get("url"):
            return data
    except OSError:
        return None
    except json.JSONDecodeError:
        return None
    return None


def save_cached_resolve(cid: str, data: dict) -> None:
    try:
        CACHE_DIR.mkdir(parents=True, exist_ok=True)
        _cache_path(cid).write_text(json.dumps(data, ensure_ascii=False), encoding="utf-8")
    except OSError:
        pass


def make_sign(cid: str) -> str:
    r = subprocess.run(["node", str(SIGN_MJS), cid], capture_output=True, text=True)
    if r.returncode != 0:
        sys.exit("签名失败：" + r.stderr.strip())
    return r.stdout.strip()


def resolve(cid: str, use_cache: bool = True) -> dict:
    if use_cache:
        cached = load_cached_resolve(cid)
        if cached is not None:
            return cached
    q = urllib.parse.urlencode({"id": cid, "sign": make_sign(cid), "_from": "", "title": ""})
    req = urllib.request.Request(f"{API}?{q}", headers={"User-Agent": UA,
                                                       "Referer": "https://sph.miuistore.com/"})
    data = json.loads(urllib.request.urlopen(req, timeout=30).read())
    if data.get("error") != 0 or not data.get("url"):
        sys.exit(f"解析失败：{data.get('message') or data}")
    save_cached_resolve(cid, data)
    return data


def download(url: str, key: bytes, out: pathlib.Path) -> int:
    req = urllib.request.Request(url, headers={"User-Agent": UA})
    resp = urllib.request.urlopen(req, timeout=60)
    part = out.with_name(out.name + ".part")
    written = 0
    try:
        with open(part, "wb") as f:
            while chunk := resp.read(1 << 16):
                if written < len(key):
                    n = min(len(key) - written, len(chunk))
                    chunk = bytes(b ^ key[written + i] for i, b in enumerate(chunk[:n])) + chunk[n:]
                f.write(chunk)
                written += len(chunk)
                print(f"\r下载中 {written / 1048576:.1f} MB", end="", flush=True)
        print()
        os.replace(part, out)
    except Exception:
        part.unlink(missing_ok=True)
        raise
    return written


def verify(path: pathlib.Path) -> None:
    try:
        r = subprocess.run(["ffprobe", "-v", "error", "-show_entries",
                            "format=duration", "-of", "csv=p=0", str(path)],
                           capture_output=True, text=True)
        print(f"ffprobe 时长: {r.stdout.strip() or '未知'}s" if r.returncode == 0
              else "ffprobe 校验失败：" + r.stderr.strip())
    except FileNotFoundError:
        pass


def main() -> None:
    url = sys.argv[1] if len(sys.argv) > 1 else sys.exit("用法: save_video.py <视频号分享链接> [输出目录]")
    outdir = pathlib.Path(sys.argv[2] if len(sys.argv) > 2 else pathlib.Path.home() / "Downloads")
    outdir.mkdir(parents=True, exist_ok=True)
    cid = content_id(url)
    used_cache = load_cached_resolve(cid) is not None
    info = resolve(cid, use_cache=True)
    stem = safe_stem((info.get("media") or {}).get("title"), fallback=cid.split("##", 1)[0])
    out = outdir / f"{stem}.mp4"
    try:
        size = download(info["url"], base64.b64decode(info.get("_data") or ""), out)
    except urllib.error.HTTPError:
        if not used_cache:
            raise
        info = resolve(cid, use_cache=False)
        stem = safe_stem((info.get("media") or {}).get("title"), fallback=cid.split("##", 1)[0])
        out = outdir / f"{stem}.mp4"
        size = download(info["url"], base64.b64decode(info.get("_data") or ""), out)
    print(f"已保存: {out} ({size / 1048576:.2f} MB)")
    verify(out)


if __name__ == "__main__":
    main()
