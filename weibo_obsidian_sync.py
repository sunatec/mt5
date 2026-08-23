#!/usr/bin/env python3
"""
Sync visible posts from a Weibo blogger page into an Obsidian note.
"""

from __future__ import annotations

import argparse
import hashlib
import html
import json
import re
from dataclasses import dataclass
from datetime import date, datetime, timedelta
from http.cookiejar import CookieJar
from pathlib import Path
from typing import Any
from urllib.request import Request, build_opener, HTTPCookieProcessor

from playwright.sync_api import BrowserContext, Error as PlaywrightError, Page, TimeoutError, sync_playwright


DEFAULT_CONFIG_PATH = Path(__file__).resolve().parent / "weibo" / "weibo_obsidian_config.json"


@dataclass
class Post:
    post_id: str
    bid: str
    author: str
    created_at: str
    text: str
    url: str
    is_repost: bool = False
    repost_author: str = ""
    repost_text: str = ""
    media_urls: list[str] | None = None
    repost_media_urls: list[str] | None = None
    media_local_paths: list[str] | None = None
    repost_media_local_paths: list[str] | None = None
    is_pinned: bool = False


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(description="Sync visible Weibo posts into an Obsidian markdown note.")
    parser.add_argument("--config", default=str(DEFAULT_CONFIG_PATH), help="Path to the JSON config file.")
    parser.add_argument("--login", action="store_true", help="Open a visible browser and pause for manual login.")
    parser.add_argument("--visible", action="store_true", help="Run sync with a visible browser window.")
    parser.add_argument("--date", dest="target_date", help="Only sync posts from this date, in YYYY-MM-DD format.")
    parser.add_argument("--ignore-state", action="store_true", help="Do not use the state file for deduplication.")
    parser.add_argument("--debug", action="store_true", help="Print captured post counts and filters.")
    return parser.parse_args()


def load_config(path: Path) -> dict[str, Any]:
    if not path.exists():
        raise FileNotFoundError(f"Config file not found: {path}")
    config = json.loads(path.read_text(encoding="utf-8"))
    config.setdefault("exclude_keywords", [])
    note_cfg = config.setdefault("note", {})
    category_cfg = note_cfg.setdefault("category_output", {})
    category_cfg.setdefault("enabled", False)
    category_cfg.setdefault("base_dir", "Inbox/Weibo")
    category_cfg.setdefault("filename_mode", "date")
    category_cfg.setdefault("filename", "weibo-tracker.md")
    category_cfg.setdefault("date_format", "%Y-%m-%d")
    category_cfg.setdefault(
        "folders",
        {
            "commodities": "贵金属与原油",
            "crypto": "加密货币",
            "other": "其他",
        },
    )
    category_cfg.setdefault(
        "keywords",
        {
            "commodities": ["白银", "黄金", "原油"],
            "crypto": [
                "比特币",
                "BTC",
                "ETH",
                "SOL",
                "DOGE",
                "BNB",
                "XRP",
                "加密货币",
                "以太坊",
                "狗狗币",
                "山寨币",
            ],
        },
    )
    return config


def strip_html(text: str) -> str:
    text = html.unescape(text or "")
    text = re.sub(r"<br\s*/?>", "\n", text, flags=re.IGNORECASE)
    text = re.sub(r"</p\s*>", "\n", text, flags=re.IGNORECASE)
    text = re.sub(r"<[^>]+>", "", text)
    text = re.sub(r"\r\n?", "\n", text)
    text = re.sub(r"\n{3,}", "\n\n", text)
    return text.strip()


def sanitize_path_part(value: str) -> str:
    cleaned = re.sub(r"[^A-Za-z0-9._-]+", "_", (value or "").strip())
    return cleaned.strip("._") or "item"


def normalize_image_url(url: str) -> str:
    url = (url or "").strip()
    if url.startswith("//"):
        return "https:" + url
    if url.startswith("http://"):
        return "https://" + url[len("http://") :]
    return url


def image_key_from_url(url: str) -> str:
    normalized = normalize_image_url(url)
    if "/" not in normalized:
        return normalized
    return normalized.rsplit("/", 1)[-1].split("?", 1)[0]


def best_pic_info_url(pic_info: dict[str, Any]) -> str:
    for key in ("original", "largest", "mw2000", "large", "largeb", "bmiddle", "thumbnail"):
        value = pic_info.get(key)
        if isinstance(value, dict):
            url = normalize_image_url(str(value.get("url") or ""))
            if url:
                return url

    url = normalize_image_url(str(pic_info.get("url") or ""))
    return url


def extract_media_urls(mblog: dict[str, Any]) -> list[str]:
    urls: list[str] = []

    pic_infos = mblog.get("pic_infos")
    pic_ids = mblog.get("pic_ids")
    if isinstance(pic_infos, dict):
        ordered_ids = pic_ids if isinstance(pic_ids, list) and pic_ids else list(pic_infos.keys())
        for pic_id in ordered_ids:
            info = pic_infos.get(str(pic_id))
            if isinstance(info, dict):
                url = best_pic_info_url(info)
                if url:
                    urls.append(url)

    pics = mblog.get("pics")
    if isinstance(pics, list):
        for pic in pics:
            if not isinstance(pic, dict):
                continue
            url = best_pic_info_url(pic)
            if url:
                urls.append(url)
            for key in ("large", "bmiddle", "thumbnail"):
                value = pic.get(key)
                if isinstance(value, dict):
                    url = normalize_image_url(str(value.get("url") or ""))
                    if url:
                        urls.append(url)

    page_info = mblog.get("page_info")
    if isinstance(page_info, dict):
        page_pic = page_info.get("page_pic")
        if isinstance(page_pic, dict):
            url = normalize_image_url(str(page_pic.get("url") or ""))
            if url:
                urls.append(url)

    deduped: list[str] = []
    seen: set[str] = set()
    for url in urls:
        if url and url not in seen:
            seen.add(url)
            deduped.append(url)
    return deduped


def is_target_closed_error(exc: Exception) -> bool:
    text = str(exc).lower()
    return "target page, context or browser has been closed" in text or "target closed" in text


def parse_target_date(raw: str | None) -> date | None:
    if not raw:
        return None
    try:
        return datetime.strptime(raw, "%Y-%m-%d").date()
    except ValueError as exc:
        raise ValueError(f"Invalid --date value: {raw}. Expected YYYY-MM-DD.") from exc


def parse_weibo_created_date(raw: str, now: datetime | None = None) -> date | None:
    raw = (raw or "").strip()
    if not raw:
        return None

    now = now or datetime.now()
    today = now.date()

    cn_just_now = "\u521a\u521a"
    cn_seconds_ago = "\u79d2\u524d"
    cn_minutes_ago = "\u5206\u949f\u524d"
    cn_hours_ago = "\u5c0f\u65f6\u524d"
    cn_today = "\u4eca\u5929"
    cn_yesterday = "\u6628\u5929"
    cn_year = "\u5e74"
    cn_month = "\u6708"
    cn_day = "\u65e5"

    if raw in {cn_just_now, "just now"}:
        return today

    if (
        re.fullmatch(rf"\d+\s*{re.escape(cn_seconds_ago)}", raw)
        or re.fullmatch(rf"\d+\s*{re.escape(cn_minutes_ago)}", raw)
        or re.fullmatch(rf"\d+\s*{re.escape(cn_hours_ago)}", raw)
    ):
        return today

    if raw.startswith(cn_today):
        return today

    if raw.startswith(cn_yesterday):
        return today - timedelta(days=1)

    for fmt in (
        "%Y-%m-%d",
        "%Y-%m-%d %H:%M",
        "%Y-%m-%d %H:%M:%S",
        "%a %b %d %H:%M:%S %z %Y",
        "%a %b %d %H:%M:%S %Y",
    ):
        try:
            return datetime.strptime(raw, fmt).date()
        except ValueError:
            pass

    match = re.match(r"(\d{1,2})-(\d{1,2})(?:\s+\d{1,2}:\d{2})?$", raw)
    if match:
        return date(now.year, int(match.group(1)), int(match.group(2)))

    match = re.match(
        rf"(\d{{4}}){re.escape(cn_year)}(\d{{1,2}}){re.escape(cn_month)}(\d{{1,2}}){re.escape(cn_day)}",
        raw,
    )
    if match:
        return date(int(match.group(1)), int(match.group(2)), int(match.group(3)))

    match = re.match(
        rf"(\d{{1,2}}){re.escape(cn_month)}(\d{{1,2}}){re.escape(cn_day)}",
        raw,
    )
    if match:
        return date(now.year, int(match.group(1)), int(match.group(2)))

    return None


def looks_like_mblog(node: dict[str, Any]) -> bool:
    return bool(node.get("id")) and isinstance(node.get("user"), dict) and "text" in node


def collect_mblogs(node: Any, result: dict[str, dict[str, Any]]) -> None:
    if isinstance(node, dict):
        if "mblog" in node and isinstance(node["mblog"], dict):
            mblog = node["mblog"]
            if mblog.get("id"):
                result[str(mblog["id"])] = mblog
        elif looks_like_mblog(node):
            result[str(node["id"])] = node

        for value in node.values():
            collect_mblogs(value, result)
        return

    if isinstance(node, list):
        for item in node:
            collect_mblogs(item, result)


def parse_post(mblog: dict[str, Any]) -> Post | None:
    post_id = str(mblog.get("id") or "")
    if not post_id:
        return None

    bid = str(mblog.get("bid") or post_id)
    user = mblog.get("user") or {}
    author = str(user.get("screen_name") or "unknown")
    text = strip_html(str(mblog.get("text") or ""))
    created_at = str(mblog.get("created_at") or "")

    retweeted_status = mblog.get("retweeted_status") or {}
    repost_author = ""
    repost_text = ""
    repost_media_urls: list[str] = []
    is_repost = isinstance(retweeted_status, dict) and bool(retweeted_status)
    if is_repost:
        repost_user = retweeted_status.get("user") or {}
        repost_author = str(repost_user.get("screen_name") or "")
        repost_text = strip_html(str(retweeted_status.get("text") or ""))
        repost_media_urls = extract_media_urls(retweeted_status)

    media_urls = extract_media_urls(mblog)
    title_block = mblog.get("title")
    title_text = ""
    if isinstance(title_block, dict):
        title_text = str(title_block.get("text") or "")
    elif isinstance(title_block, str):
        title_text = title_block

    return Post(
        post_id=post_id,
        bid=bid,
        author=author,
        created_at=created_at,
        text=text,
        url=f"https://m.weibo.cn/detail/{bid}",
        is_repost=is_repost,
        repost_author=repost_author,
        repost_text=repost_text,
        media_urls=media_urls,
        repost_media_urls=repost_media_urls,
        is_pinned="\u7f6e\u9876" in title_text,
    )


def extract_posts_from_payload(payload: Any) -> list[Post]:
    mblogs: dict[str, dict[str, Any]] = {}
    collect_mblogs(payload, mblogs)
    posts: list[Post] = []
    for mblog in mblogs.values():
        post = parse_post(mblog)
        if post:
            posts.append(post)
    return posts


def load_seen_ids(state_path: Path) -> set[str]:
    if not state_path.exists():
        return set()
    data = json.loads(state_path.read_text(encoding="utf-8"))
    seen = data.get("seen", {})
    if isinstance(seen, dict):
        return set(seen.keys())
    if isinstance(seen, list):
        return {str(item) for item in seen}
    return set()


def save_seen_ids(state_path: Path, seen_ids: set[str], max_entries: int) -> None:
    state_path.parent.mkdir(parents=True, exist_ok=True)
    trimmed_ids = sorted(seen_ids)[-max_entries:]
    payload = {
        "updated_at": datetime.now().isoformat(timespec="seconds"),
        "seen": {post_id: True for post_id in trimmed_ids},
    }
    state_path.write_text(json.dumps(payload, ensure_ascii=False, indent=2), encoding="utf-8")


def resolve_note_path(note_cfg: dict[str, Any], file_date: date | None = None) -> Path:
    vault_root = Path(note_cfg["vault_root"])
    mode = str(note_cfg.get("mode", "fixed")).lower()
    if mode == "daily":
        daily_dir = Path(note_cfg.get("daily_dir", "Daily"))
        daily_format = str(note_cfg.get("daily_format", "%Y-%m-%d"))
        filename_date = file_date or datetime.now().date()
        filename = f"{filename_date.strftime(daily_format)}.md"
        return vault_root / daily_dir / filename
    fixed_note_path = Path(note_cfg.get("fixed_note_path", "Inbox/weibo-tracker.md"))
    return vault_root / fixed_note_path


def classify_post(post: Post, note_cfg: dict[str, Any]) -> str:
    category_cfg = note_cfg.get("category_output", {})
    keywords_cfg = category_cfg.get("keywords", {})
    haystack = "\n".join(filter(None, [post.text, post.repost_text])).lower()

    for keyword in keywords_cfg.get("commodities", []):
        if str(keyword).strip() and str(keyword).lower() in haystack:
            return "commodities"

    for keyword in keywords_cfg.get("crypto", []):
        if str(keyword).strip() and str(keyword).lower() in haystack:
            return "crypto"

    return "other"


def resolve_note_path_for_category(note_cfg: dict[str, Any], category: str, file_date: date | None = None) -> Path:
    category_cfg = note_cfg.get("category_output", {})
    if not bool(category_cfg.get("enabled", False)):
        return resolve_note_path(note_cfg, file_date=file_date)

    vault_root = Path(note_cfg["vault_root"])
    base_dir = Path(category_cfg.get("base_dir", "Inbox/Weibo"))
    folders_cfg = category_cfg.get("folders", {})
    folder_name = str(folders_cfg.get(category, category))
    filename_mode = str(category_cfg.get("filename_mode", "date")).lower()
    if filename_mode == "date":
        date_format = str(category_cfg.get("date_format", "%Y-%m-%d"))
        filename_date = file_date or datetime.now().date()
        filename = f"{filename_date.strftime(date_format)}.md"
    else:
        filename = str(category_cfg.get("filename", "weibo-tracker.md"))
    return vault_root / base_dir / folder_name / filename


def resolve_attachments_root(note_cfg: dict[str, Any]) -> Path:
    vault_root = Path(note_cfg["vault_root"])
    attachments_dir = Path(note_cfg.get("attachments_dir", "_assets/weibo"))
    return vault_root / attachments_dir


def to_vault_relative(vault_root: Path, file_path: Path) -> str:
    return file_path.relative_to(vault_root).as_posix()


def build_cookie_header(context: BrowserContext, url: str) -> str:
    try:
        cookies = context.cookies([url])
    except PlaywrightError:
        return ""
    return "; ".join(f"{item['name']}={item['value']}" for item in cookies)


def guess_image_extension_from_url(url: str) -> str:
    path = url.split("?", 1)[0].lower()
    for ext in (".jpg", ".jpeg", ".png", ".webp", ".gif"):
        if path.endswith(ext):
            return ".jpg" if ext == ".jpeg" else ext
    return ".jpg"


def image_url_rank(url: str) -> int:
    lowered = (url or "").lower()
    if "/original/" in lowered:
        return 0
    if "/mw2000/" in lowered:
        return 1
    if "/large/" in lowered:
        return 2
    if "/largeb/" in lowered:
        return 3
    if "/orj360/" in lowered:
        return 4
    if "/bmiddle/" in lowered:
        return 5
    if "/wap360/" in lowered:
        return 6
    if "/thumb" in lowered:
        return 8
    return 7


def expand_high_res_image_urls(url: str) -> list[str]:
    normalized = normalize_image_url(url)
    if not normalized or "sinaimg" not in normalized:
        return [normalized] if normalized else []

    variants: list[str] = []
    seen: set[str] = set()

    def add(candidate: str) -> None:
        candidate = normalize_image_url(candidate)
        if candidate and candidate not in seen:
            seen.add(candidate)
            variants.append(candidate)

    add(normalized)
    for size in ("original", "mw2000", "large", "largeb", "bmiddle"):
        add(re.sub(r"/(thumb\d+|thumbnail|orj\d+|wap\d+|mw\d+|large|largeb|bmiddle|original)/", f"/{size}/", normalized))

    return sorted(variants, key=image_url_rank)


def expand_high_res_image_candidates(urls: list[str]) -> list[str]:
    expanded: list[str] = []
    seen: set[str] = set()
    for url in urls:
        for candidate in expand_high_res_image_urls(url):
            if candidate and candidate not in seen:
                seen.add(candidate)
                expanded.append(candidate)
    return expanded


def download_binary_with_cookies(context: BrowserContext, url: str, referer: str) -> bytes:
    cookie_header = build_cookie_header(context, referer)
    headers = {
        "User-Agent": (
            "Mozilla/5.0 (Windows NT 10.0; Win64; x64) "
            "AppleWebKit/537.36 (KHTML, like Gecko) "
            "Chrome/124.0.0.0 Safari/537.36"
        ),
        "Referer": referer,
    }
    if cookie_header:
        headers["Cookie"] = cookie_header

    request = Request(url, headers=headers)
    with build_opener(HTTPCookieProcessor(CookieJar())).open(request, timeout=20) as response:
        return response.read()


def split_post_sections(markdown: str) -> tuple[str, list[str]]:
    text = markdown.replace("\r\n", "\n")
    if not text.strip():
        return "", []

    sections: list[str] = []
    current: list[str] = []
    header = ""

    for line in text.split("\n"):
        if line.startswith("## "):
            if current:
                sections.append("\n".join(current).rstrip() + "\n")
                current = []
            current.append(line)
        elif current:
            current.append(line)
        else:
            header += line + "\n"

    if current:
        sections.append("\n".join(current).rstrip() + "\n")

    return header.rstrip("\n"), sections


def extract_post_id_from_section(section: str) -> str | None:
    match = re.search(r"^- Post ID:\s*(.+)$", section, flags=re.MULTILINE)
    if match:
        return match.group(1).strip()
    match = re.search(r"_assets/weibo/\d{4}-\d{2}-\d{2}/(\d+)/", section)
    if match:
        return match.group(1).strip()
    return None


def format_post_markdown(post: Post) -> str:
    lines = [
        "",
        f"## {post.author} | {post.created_at}",
    ]

    if post.is_repost:
        lines.extend([
            "- Type: repost",
            f"- Repost Author: {post.repost_author or 'unknown'}",
        ])

    lines.extend([
        "",
        "```text",
        post.text or "[empty text]",
        "```",
    ])

    if post.media_local_paths:
        lines.extend(["", "Saved images:"])
        for index, path in enumerate(post.media_local_paths, start=1):
            lines.append(f"- Image {index}: ![[{path}]]")

    if post.is_repost and post.repost_text:
        lines.extend([
            "",
            "Original repost content:",
            "```text",
            post.repost_text,
            "```",
        ])

    if post.is_repost and post.repost_media_urls:
        lines.extend(["", "Original repost images:"])
        for index, url in enumerate(post.repost_media_urls, start=1):
            lines.append(f"- Image {index}: {url}")

    return "\n".join(lines) + "\n"


def append_posts(note_path: Path, posts: list[Post], note_cfg: dict[str, Any]) -> None:
    note_path.parent.mkdir(parents=True, exist_ok=True)
    header = str(note_cfg.get("header", "")).strip()
    existing_header = ""
    existing_sections: list[str] = []
    if note_path.exists():
        existing_header, existing_sections = split_post_sections(note_path.read_text(encoding="utf-8"))

    sections_by_post_id: dict[str, str] = {}
    ordered_ids: list[str] = []

    for section in existing_sections:
        post_id = extract_post_id_from_section(section)
        if not post_id:
            continue
        sections_by_post_id[post_id] = section
        if post_id not in ordered_ids:
            ordered_ids.append(post_id)

    for post in posts:
        rendered = format_post_markdown(post)
        if post.post_id not in sections_by_post_id:
            ordered_ids.append(post.post_id)
        sections_by_post_id[post.post_id] = rendered

    final_header = header or existing_header
    final_sections = [sections_by_post_id[post_id] for post_id in ordered_ids if post_id in sections_by_post_id]

    with note_path.open("w", encoding="utf-8", newline="\n") as handle:
        if final_header:
            handle.write(final_header.rstrip() + "\n")
        for section in final_sections:
            if not section.startswith("\n"):
                handle.write("\n")
            handle.write(section.rstrip() + "\n")


def append_posts_by_category(posts: list[Post], note_cfg: dict[str, Any], target_date: date | None = None) -> None:
    category_cfg = note_cfg.get("category_output", {})
    if not bool(category_cfg.get("enabled", False)):
        append_posts(resolve_note_path(note_cfg, file_date=target_date), posts, note_cfg)
        return

    grouped: dict[tuple[str, date | None], list[Post]] = {}
    for post in posts:
        category = classify_post(post, note_cfg)
        file_date = target_date or parse_weibo_created_date(post.created_at)
        grouped.setdefault((category, file_date), []).append(post)

    for (category, file_date), category_posts in grouped.items():
        note_path = resolve_note_path_for_category(note_cfg, category, file_date=file_date)
        append_posts(note_path, category_posts, note_cfg)


def contains_excluded_keyword(post: Post, exclude_keywords: list[str]) -> bool:
    if not exclude_keywords:
        return False
    haystacks = [post.text or "", post.repost_text or ""]
    return any(keyword and keyword in haystack for keyword in exclude_keywords for haystack in haystacks)


def filter_posts_by_keywords(posts: list[Post], exclude_keywords: list[str]) -> tuple[list[Post], list[Post]]:
    kept: list[Post] = []
    removed: list[Post] = []
    for post in posts:
        if contains_excluded_keyword(post, exclude_keywords):
            removed.append(post)
        else:
            kept.append(post)
    return kept, removed


def split_posts_by_date_match(posts: list[Post], target_date: date) -> tuple[list[Post], list[Post]]:
    matched: list[Post] = []
    unmatched: list[Post] = []
    for post in posts:
        post_date = parse_weibo_created_date(post.created_at)
        if post_date == target_date:
            matched.append(post)
        else:
            unmatched.append(post)
    return matched, unmatched


def describe_post_brief(post: Post) -> str:
    flags: list[str] = []
    if post.is_pinned:
        flags.append("pinned")
    suffix = f" ({', '.join(flags)})" if flags else ""
    return f"{post.post_id} | {post.created_at}{suffix}"


def summarize_post_dates(posts: list[Post]) -> str:
    counts: dict[str, int] = {}
    for post in posts:
        parsed = parse_weibo_created_date(post.created_at)
        key = parsed.isoformat() if parsed else f"unparsed:{post.created_at}"
        counts[key] = counts.get(key, 0) + 1
    return ", ".join(f"{key}={value}" for key, value in sorted(counts.items()))


def launch_context(playwright_obj: Any, config: dict[str, Any], force_visible: bool) -> BrowserContext:
    profile_dir = Path(config["profile_dir"])
    profile_dir.mkdir(parents=True, exist_ok=True)
    return playwright_obj.chromium.launch_persistent_context(
        str(profile_dir),
        headless=False if force_visible else bool(config.get("headless", True)),
        viewport={"width": 1440, "height": 1080},
    )


def login_flow(context: BrowserContext, config: dict[str, Any]) -> None:
    page = context.new_page()
    page.goto(str(config.get("login_url", "https://m.weibo.cn")), wait_until="domcontentloaded")
    print("A browser window was opened.")
    print("Log into Weibo with the account that can view the paid posts.")
    print("After login is complete and the homepage is visible, press Enter here.")
    input()
    try:
        page.close()
    except PlaywrightError as exc:
        if not is_target_closed_error(exc):
            raise


def collect_feed_posts(page: Page, config: dict[str, Any]) -> dict[str, Post]:
    posts: dict[str, Post] = {}

    def on_response(response: Any) -> None:
        content_type = response.headers.get("content-type", "")
        if "json" not in content_type.lower():
            return
        try:
            payload = response.json()
        except Exception:
            return
        for post in extract_posts_from_payload(payload):
            posts[post.post_id] = post

    page.on("response", on_response)

    timeout = int(config.get("request_timeout_ms", 30000))
    page.goto(str(config["blogger_url"]), wait_until="domcontentloaded", timeout=timeout)
    page.wait_for_timeout(int(config.get("initial_wait_ms", 5000)))

    scroll_count = int(config.get("scroll_count", 3))
    scroll_delay_ms = int(config.get("scroll_delay_ms", 2500))
    for _ in range(scroll_count):
        page.mouse.wheel(0, 3000)
        page.wait_for_timeout(scroll_delay_ms)

    return posts


def fetch_full_post_via_session(context: BrowserContext, post_id: str) -> dict[str, Any] | None:
    page = context.new_page()
    try:
        page.goto("https://m.weibo.cn", wait_until="domcontentloaded", timeout=15000)
        payload = page.evaluate(
            """async (id) => {
                try {
                    const response = await fetch(`https://m.weibo.cn/statuses/show?id=${id}`, {
                        credentials: "include"
                    });
                    return await response.json();
                } catch (error) {
                    return { ok: 0, error: String(error) };
                }
            }""",
            post_id,
        )
        return payload
    finally:
        try:
            page.close()
        except PlaywrightError as exc:
            if not is_target_closed_error(exc):
                raise


def capture_post_images_from_detail(
    context: BrowserContext,
    post: Post,
    config: dict[str, Any],
    debug: bool = False,
) -> tuple[list[str], list[str]]:
    note_cfg = config["note"]
    vault_root = Path(note_cfg["vault_root"])
    attachments_root = resolve_attachments_root(note_cfg)
    post_date = parse_weibo_created_date(post.created_at)
    folder_name = post_date.isoformat() if post_date else "unknown-date"
    target_dir = attachments_root / folder_name / sanitize_path_part(post.post_id)
    target_dir.mkdir(parents=True, exist_ok=True)

    page = context.new_page()
    try:
        response_bodies: dict[str, bytes] = {}
        saved_hashes: set[str] = set()
        min_bytes = int(config.get("min_saved_image_bytes", 12000))
        max_images = int(config.get("max_captured_images_per_post", 12))
        media_urls = post.media_urls or []
        media_keys = [image_key_from_url(url) for url in media_urls if image_key_from_url(url)]
        expected_images = min(max_images, max(len(media_keys), 1))

        def on_response(resp: Any) -> None:
            url = resp.url
            if "sinaimg" not in url:
                return
            try:
                content_type = resp.header_value("content-type") or ""
            except Exception:
                content_type = ""
            if "image" not in content_type.lower() and not any(
                token in url.lower() for token in (".jpg", ".jpeg", ".png", ".webp", ".gif")
            ):
                return
            try:
                body = resp.body()
            except Exception:
                return
            if body:
                response_bodies[url] = body

        def pick_best_candidate(candidate_urls: list[str], referer: str, used_urls: set[str]) -> tuple[str, bytes] | None:
            best: tuple[int, int, str, bytes] | None = None
            for raw_url in expand_high_res_image_candidates(candidate_urls):
                url = normalize_image_url(raw_url)
                if not url or "sinaimg" not in url or url in used_urls:
                    continue

                data = response_bodies.get(url, b"")
                if not data:
                    try:
                        data = download_binary_with_cookies(context, url, referer)
                    except Exception:
                        continue
                if not data or len(data) < min_bytes:
                    continue

                digest = hashlib.sha1(data).hexdigest()
                if digest in saved_hashes:
                    continue

                score = (image_url_rank(url), -len(data), url, data)
                if best is None or score < best:
                    best = score

            if best is None:
                return None
            return (best[2], best[3])

        page.on("response", on_response)
        timeout = int(config.get("request_timeout_ms", 30000))
        detail_url = f"https://weibo.com/detail/{post.bid}"
        page.goto(detail_url, wait_until="domcontentloaded", timeout=timeout)
        page.wait_for_timeout(max(int(config.get("detail_image_wait_ms", 4000)), 7000))
        saved: list[str] = []
        chosen_urls: list[str] = []
        used_urls: set[str] = set()

        # Force image blocks into view so the PC page loads larger variants.
        try:
            page.mouse.wheel(0, 1200)
            page.wait_for_timeout(1200)
            page.mouse.wheel(0, -1200)
            page.wait_for_timeout(800)
        except PlaywrightError:
            pass

        thumb_sources: list[tuple[int, str]] = []
        try:
            thumbs = page.locator("img.woo-picture-img")
            raw_thumb_count = thumbs.count()
            for idx in range(raw_thumb_count):
                locator = thumbs.nth(idx)
                try:
                    src = str(locator.evaluate("(img) => img.currentSrc || img.src || ''"))
                except PlaywrightError:
                    continue
                thumb_key = image_key_from_url(src)
                if media_keys and thumb_key not in media_keys:
                    continue
                thumb_sources.append((idx, thumb_key))
                if len(thumb_sources) >= expected_images:
                    break
        except PlaywrightError:
            thumb_sources = []

        for order, (thumb_index, thumb_key) in enumerate(thumb_sources, start=1):
            try:
                locator = thumbs.nth(thumb_index)
                before_urls = set(response_bodies.keys())
                locator.scroll_into_view_if_needed(timeout=2500)
                page.wait_for_timeout(200)
                locator.click(timeout=4000, force=True)
                page.wait_for_timeout(max(int(config.get("viewer_image_wait_ms", 2500)), 3500))

                overlay_candidates = page.evaluate(
                    """(key) => Array.from(document.images)
                        .map((img) => ({ src: img.currentSrc || img.src || '', cls: img.className || '' }))
                        .filter((item) => item.src.includes('sinaimg'))
                        .filter((item) => !key || item.src.includes(key) || item.cls.includes('_pic_'))
                        .map((item) => item.src)""",
                    thumb_key,
                )
                new_response_urls = [
                    url for url in response_bodies.keys() if url not in before_urls and (not thumb_key or thumb_key in url)
                ]
                candidate_urls = expand_high_res_image_candidates(list(new_response_urls) + list(overlay_candidates))
                picked = pick_best_candidate(candidate_urls, page.url, used_urls)

                try:
                    page.keyboard.press("Escape")
                    page.wait_for_timeout(300)
                except PlaywrightError:
                    pass

                if not picked:
                    if debug:
                        print(f"[detail-image] {post.post_id} thumb#{order}: no candidate for {thumb_key}")
                    continue

                media_url, data = picked
                used_urls.add(media_url)
                saved_hashes.add(hashlib.sha1(data).hexdigest())
                ext = guess_image_extension_from_url(media_url)
                file_path = target_dir / f"{sanitize_path_part(post.post_id)}_{len(saved) + 1:02d}{ext}"
                file_path.write_bytes(data)
                saved.append(to_vault_relative(vault_root, file_path))
                chosen_urls.append(media_url)

                if debug:
                    print(
                        f"[detail-image] {post.post_id} thumb#{order}: "
                        f"{media_url} ({len(data)} bytes)"
                    )
            except PlaywrightError:
                continue

        if len(saved) < expected_images:
            for missing_key in media_keys:
                if len(saved) >= expected_images:
                    break
                if any(missing_key in url for url in used_urls):
                    continue
                matching_urls = [url for url in response_bodies.keys() if missing_key in url]
                picked = pick_best_candidate(expand_high_res_image_candidates(matching_urls), page.url, used_urls)
                if not picked:
                    continue
                chosen_url, data = picked
                used_urls.add(chosen_url)
                saved_hashes.add(hashlib.sha1(data).hexdigest())
                ext = guess_image_extension_from_url(chosen_url)
                file_path = target_dir / f"{sanitize_path_part(post.post_id)}_{len(saved) + 1:02d}{ext}"
                file_path.write_bytes(data)
                saved.append(to_vault_relative(vault_root, file_path))
                chosen_urls.append(chosen_url)

                if debug:
                    print(
                        f"[detail-image] {post.post_id} fallback#{len(saved)}: "
                        f"{chosen_url} ({len(data)} bytes)"
                    )

        deduped: list[str] = []
        seen: set[str] = set()
        for path in saved:
            if path not in seen:
                seen.add(path)
                deduped.append(path)
        deduped_urls: list[str] = []
        seen_urls: set[str] = set()
        for url in chosen_urls:
            if url not in seen_urls:
                seen_urls.add(url)
                deduped_urls.append(url)
        return deduped, deduped_urls
    finally:
        try:
            page.close()
        except PlaywrightError as exc:
            if not is_target_closed_error(exc):
                raise


def enrich_posts_with_detail(
    context: BrowserContext,
    posts: list[Post],
    config: dict[str, Any],
    enabled: bool,
    debug: bool = False,
) -> list[Post]:
    if not enabled:
        return posts

    enriched: list[Post] = []
    for post in posts:
        payload = fetch_full_post_via_session(context, post.post_id)
        if payload:
            candidates = extract_posts_from_payload(payload)
            if candidates:
                primary = candidates[0]
                if primary.text:
                    post.text = primary.text
                if primary.repost_text:
                    post.repost_text = primary.repost_text
                if primary.created_at:
                    post.created_at = primary.created_at
                if primary.media_urls:
                    post.media_urls = primary.media_urls
                if primary.repost_media_urls:
                    post.repost_media_urls = primary.repost_media_urls

        if bool(config.get("capture_detail_images", False)):
            local_paths, detail_urls = capture_post_images_from_detail(context, post, config, debug=debug)
            post.media_local_paths = local_paths
            if detail_urls:
                post.media_urls = detail_urls
        enriched.append(post)
    return enriched


def sync_once(
    context: BrowserContext,
    config: dict[str, Any],
    target_date: date | None = None,
    ignore_state: bool = False,
    debug: bool = False,
) -> int:
    page = context.new_page()
    try:
        posts_by_id = collect_feed_posts(page, config)
    finally:
        try:
            page.close()
        except PlaywrightError as exc:
            if not is_target_closed_error(exc):
                raise

    if not posts_by_id:
        raise RuntimeError("No posts were captured from the blogger page.")

    state_path = Path(config["state_file"])
    seen_ids = set() if ignore_state else load_seen_ids(state_path)
    all_posts = list(posts_by_id.values())

    if debug:
        print(f"Captured posts: {len(all_posts)}")
        print(f"Captured dates: {summarize_post_dates(all_posts) or 'none'}")
        print(f"Seen IDs loaded: {len(seen_ids)}")

    new_posts = [post for post_id, post in posts_by_id.items() if post_id not in seen_ids]
    new_posts.sort(key=lambda item: item.post_id)

    exclude_keywords = [str(item) for item in config.get("exclude_keywords", []) if str(item).strip()]
    if exclude_keywords:
        kept_posts, removed_posts = filter_posts_by_keywords(new_posts, exclude_keywords)
        if debug:
            print(
                "Pre-detail keyword filter: "
                f"kept={len(kept_posts)}, removed={len(removed_posts)}, keywords={exclude_keywords}"
            )
            if removed_posts:
                preview = ", ".join(describe_post_brief(post) for post in removed_posts[:5])
                print(f"Removed before detail: {preview}")
        new_posts = kept_posts

    if target_date is not None:
        matched_posts, unmatched_posts = split_posts_by_date_match(new_posts, target_date)
        if debug:
            print(
                "Pre-detail date filter "
                f"({target_date.isoformat()}): matched={len(matched_posts)}, skipped={len(unmatched_posts)}"
            )
            if unmatched_posts:
                preview = ", ".join(describe_post_brief(post) for post in unmatched_posts[:5])
                print(f"Skipped before detail: {preview}")
        new_posts = matched_posts

    new_posts = enrich_posts_with_detail(
        context,
        new_posts,
        config,
        enabled=bool(config.get("detail_fetch", True)),
        debug=debug,
    )

    if exclude_keywords:
        kept_posts, removed_posts = filter_posts_by_keywords(new_posts, exclude_keywords)
        if debug and removed_posts:
            preview = ", ".join(describe_post_brief(post) for post in removed_posts[:5])
            print(f"Removed after detail by keywords: {preview}")
        new_posts = kept_posts

    if target_date is not None:
        new_posts = [post for post in new_posts if parse_weibo_created_date(post.created_at) == target_date]
        if debug:
            print(f"After date filter ({target_date.isoformat()}): {len(new_posts)}")

    if not new_posts:
        return 0

    append_posts_by_category(new_posts, config["note"], target_date=target_date)

    if not ignore_state:
        for post in new_posts:
            seen_ids.add(post.post_id)
        save_seen_ids(state_path, seen_ids, max_entries=int(config.get("state_max_entries", 2000)))

    return len(new_posts)


def main() -> int:
    args = parse_args()
    config_path = Path(args.config).expanduser().resolve()
    config = load_config(config_path)
    target_date = parse_target_date(args.target_date)

    with sync_playwright() as playwright_obj:
        context = launch_context(playwright_obj, config, force_visible=args.login or bool(args.visible))
        try:
            if args.login:
                login_flow(context, config)
                print("Login session saved.")
                return 0

            count = sync_once(
                context,
                config,
                target_date=target_date,
                ignore_state=bool(args.ignore_state),
                debug=bool(args.debug),
            )
            print(f"Synced {count} new post(s).")
            return 0
        except ValueError as exc:
            print(str(exc))
            return 1
        except TimeoutError as exc:
            print(f"Timed out while loading Weibo: {exc}")
            return 1
        finally:
            try:
                context.close()
            except PlaywrightError as exc:
                if not is_target_closed_error(exc):
                    raise


if __name__ == "__main__":
    raise SystemExit(main())
