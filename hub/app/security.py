from __future__ import annotations

import asyncio
import hmac
import ipaddress
import re
import socket
import threading
import time
from collections import defaultdict, deque
from html.parser import HTMLParser
from pathlib import Path
from typing import Iterable
from urllib.parse import urljoin, urlparse

import httpx


class SecurityError(ValueError):
    """Raised when a URL or filesystem path fails safety checks."""


def verify_bearer_token(auth_header: str | None, expected_token: str) -> bool:
    if not auth_header or not expected_token:
        return False
    parts = auth_header.split(" ", 1)
    if len(parts) != 2 or parts[0].lower() != "bearer":
        return False
    supplied = parts[1].strip()
    if not supplied:
        return False
    return hmac.compare_digest(supplied.encode("utf-8"), expected_token.encode("utf-8"))


class SlidingWindowRateLimiter:
    def __init__(self) -> None:
        self._buckets: dict[str, deque[float]] = defaultdict(deque)
        self._lock = threading.Lock()

    def allow(self, key: str, limit: int, window_seconds: float = 60.0) -> bool:
        now = time.monotonic()
        cutoff = now - window_seconds
        with self._lock:
            dq = self._buckets[key]
            while dq and dq[0] < cutoff:
                dq.popleft()
            if len(dq) >= limit:
                return False
            dq.append(now)
            return True


def safe_resolve_under(roots: Iterable[Path], target: str | Path) -> Path:
    raw = Path(target).expanduser()
    resolved = raw.resolve()
    for root in roots:
        root_resolved = root.resolve()
        if resolved == root_resolved or resolved.is_relative_to(root_resolved):
            return resolved
    raise SecurityError("Requested path is outside allowed workspaces.")


def sanitize_filename(name: str, fallback: str = "note") -> str:
    cleaned = re.sub(r"[^A-Za-z0-9\s-]+", "", name)
    cleaned = re.sub(r"[\s-]+", "-", cleaned).strip("-_")
    cleaned = cleaned[:64]
    return cleaned or fallback


def _is_forbidden_ip(ip_str: str) -> bool:
    ip = ipaddress.ip_address(ip_str)
    if ip.is_private or ip.is_loopback or ip.is_link_local or ip.is_multicast:
        return True
    if ip.is_reserved or ip.is_unspecified:
        return True
    # Extra explicit guard for cloud metadata / CGNAT Tailscale addresses
    if isinstance(ip, ipaddress.IPv4Address) and ip in ipaddress.ip_network("100.64.0.0/10"):
        return True
    return False


async def validate_public_url(url: str) -> str:
    parsed = urlparse(url.strip())
    if parsed.scheme not in ("http", "https"):
        raise SecurityError("Only http and https URLs are allowed.")
    if not parsed.hostname:
        raise SecurityError("URL must include a hostname.")
    if parsed.username or parsed.password:
        raise SecurityError("Embedded URL credentials are not allowed.")
    hostname = parsed.hostname.lower()
    if hostname in ("localhost", "localhost.localdomain") or hostname.endswith(".local"):
        raise SecurityError("Local hostnames are blocked.")
    if hostname.endswith(".ts.net"):
        raise SecurityError("Internal tailnet URLs are blocked from external fetch.")

    loop = asyncio.get_running_loop()
    port = parsed.port or (443 if parsed.scheme == "https" else 80)
    try:
        infos = await loop.getaddrinfo(hostname, port, type=socket.SOCK_STREAM)
    except socket.gaierror as exc:
        raise SecurityError(f"Could not resolve hostname: {hostname}") from exc
    if not infos:
        raise SecurityError("Hostname resolved to no addresses.")
    for info in infos:
        addr = info[4][0]
        if _is_forbidden_ip(addr):
            raise SecurityError("Target resolves to a non-public IP address.")
    return parsed.geturl()


class _TextExtractor(HTMLParser):
    _SKIP_TAGS = {"script", "style", "noscript", "svg", "nav", "footer", "aside"}

    def __init__(self) -> None:
        super().__init__()
        self._skip_depth = 0
        self._in_title = False
        self.title_parts: list[str] = []
        self.chunks: list[str] = []

    def handle_starttag(self, tag: str, attrs) -> None:
        t = tag.lower()
        if t in self._SKIP_TAGS:
            self._skip_depth += 1
        elif t == "title":
            self._in_title = True
        elif t in ("p", "br", "div", "li", "h1", "h2", "h3", "h4", "tr", "article", "section"):
            self.chunks.append("\n")

    def handle_endtag(self, tag: str) -> None:
        t = tag.lower()
        if t in self._SKIP_TAGS and self._skip_depth > 0:
            self._skip_depth -= 1
        elif t == "title":
            self._in_title = False
        elif t in ("p", "h1", "h2", "h3", "h4", "li"):
            self.chunks.append("\n")

    def handle_data(self, data: str) -> None:
        if self._skip_depth > 0:
            return
        if self._in_title:
            self.title_parts.append(data)
        self.chunks.append(data)

    def get_result(self) -> tuple[str, str]:
        title = re.sub(r"\s+", " ", "".join(self.title_parts)).strip()
        raw_text = "".join(self.chunks)
        lines = [re.sub(r"[ \t]+", " ", ln).strip() for ln in raw_text.splitlines()]
        cleaned = "\n".join(ln for ln in lines if ln)
        return title, cleaned


async def fetch_url_text(url: str, max_chars: int = 16000, timeout_s: float = 10.0) -> dict[str, str]:
    current = await validate_public_url(url)
    max_bytes = 2 * 1024 * 1024
    headers = {
        "User-Agent": "OperatorHub/1.0 (+private-research-reader)",
        "Accept": "text/html,application/xhtml+xml,text/plain,application/json;q=0.9,*/*;q=0.5",
    }

    async with httpx.AsyncClient(timeout=timeout_s, follow_redirects=False) as client:
        for _ in range(4):
            async with client.stream("GET", current, headers=headers) as resp:
                if resp.status_code in (301, 302, 303, 307, 308):
                    loc = resp.headers.get("location")
                    if not loc:
                        raise SecurityError("Redirect missing Location header.")
                    next_url = urljoin(current, loc)
                    current = await validate_public_url(next_url)
                    continue
                if resp.status_code >= 400:
                    raise SecurityError(f"Upstream returned HTTP {resp.status_code}.")
                content_type = resp.headers.get("content-type", "").lower()
                buf = bytearray()
                async for chunk in resp.aiter_bytes():
                    buf.extend(chunk)
                    if len(buf) > max_bytes:
                        break
                text = buf.decode("utf-8", errors="replace")
                if "html" in content_type or "<html" in text[:500].lower():
                    parser = _TextExtractor()
                    parser.feed(text)
                    title, extracted = parser.get_result()
                else:
                    title = urlparse(current).netloc
                    extracted = text.strip()
                return {
                    "url": current,
                    "title": title[:240],
                    "text": extracted[:max_chars],
                }
    raise SecurityError("Too many redirects.")
