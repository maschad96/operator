from __future__ import annotations

import argparse
import importlib.util
import json
import os
import re
import socket
import subprocess
import sys
import time
from pathlib import Path
from typing import Any
from urllib.parse import quote

import httpx

from .config import Settings, load_settings
from .system import FULL_PATH, resolve_binary

# --- Pure-Python ISO 18004 QR Code Encoder (Versions 1-10, Byte Mode, ECC L) ---

_GF_EXP = [0] * 512
_GF_LOG = [0] * 256
_x = 1
for _i in range(255):
    _GF_EXP[_i] = _x
    _GF_EXP[_i + 255] = _x
    _GF_LOG[_x] = _i
    _x <<= 1
    if _x & 0x100:
        _x ^= 0x11D

# version -> (total_cw, ec_per_block, g1_blocks, g1_data, g2_blocks, g2_data)
_QR_L_SPECS: dict[int, tuple[int, int, int, int, int, int]] = {
    1: (26, 7, 1, 19, 0, 0),
    2: (44, 10, 1, 34, 0, 0),
    3: (70, 15, 1, 55, 0, 0),
    4: (100, 20, 1, 80, 0, 0),
    5: (134, 26, 1, 108, 0, 0),
    6: (172, 18, 2, 68, 0, 0),
    7: (196, 20, 2, 78, 0, 0),
    8: (242, 24, 2, 97, 0, 0),
    9: (292, 30, 2, 116, 0, 0),
    10: (346, 18, 2, 68, 2, 69),
}

_ALIGNMENT_POS: dict[int, tuple[int, ...]] = {
    1: (),
    2: (6, 18),
    3: (6, 22),
    4: (6, 26),
    5: (6, 30),
    6: (6, 34),
    7: (6, 22, 38),
    8: (6, 24, 42),
    9: (6, 26, 46),
    10: (6, 28, 50),
}


def _gf_mul(a: int, b: int) -> int:
    if a == 0 or b == 0:
        return 0
    return _GF_EXP[_GF_LOG[a] + _GF_LOG[b]]


def _rs_generator(degree: int) -> list[int]:
    poly = [1]
    for i in range(degree):
        factor = [1, _GF_EXP[i]]
        nxt = [0] * (len(poly) + 1)
        for p_idx, p_val in enumerate(poly):
            for f_idx, f_val in enumerate(factor):
                nxt[p_idx + f_idx] ^= _gf_mul(p_val, f_val)
        poly = nxt
    return poly


def _rs_remainder(data: list[int], ec_count: int) -> list[int]:
    gen = _rs_generator(ec_count)
    res = list(data) + [0] * ec_count
    for i in range(len(data)):
        coef = res[i]
        if coef != 0:
            for j in range(1, len(gen)):
                res[i + j] ^= _gf_mul(gen[j], coef)
    return res[len(data) :]


def _format_bits(mask: int) -> int:
    # ECC L = 01 -> 5-bit data = (0b01 << 3) | mask
    data = (0b01 << 3) | (mask & 0b111)
    rem = data << 10
    for shift in range(4, -1, -1):
        if rem & (1 << (shift + 10)):
            rem ^= 0x537 << shift
    return ((data << 10) | rem) ^ 0x5412


def _version_bits(version: int) -> int:
    rem = version << 12
    for shift in range(5, -1, -1):
        if rem & (1 << (shift + 12)):
            rem ^= 0x1F25 << shift
    return (version << 12) | rem


def _mask_condition(mask: int, r: int, c: int) -> bool:
    if mask == 0:
        return (r + c) % 2 == 0
    if mask == 1:
        return r % 2 == 0
    if mask == 2:
        return c % 3 == 0
    if mask == 3:
        return (r + c) % 3 == 0
    if mask == 4:
        return ((r // 2) + (c // 3)) % 2 == 0
    if mask == 5:
        return ((r * c) % 2 + (r * c) % 3) == 0
    if mask == 6:
        return (((r * c) % 2) + ((r * c) % 3)) % 2 == 0
    return (((r + c) % 2) + ((r * c) % 3)) % 2 == 0


def _penalty_score(grid: list[list[int]]) -> int:
    size = len(grid)
    score = 0

    # N1: 5+ consecutive same-color modules in row/col
    for r in range(size):
        run = 1
        for c in range(1, size):
            if grid[r][c] == grid[r][c - 1]:
                run += 1
            else:
                if run >= 5:
                    score += 3 + (run - 5)
                run = 1
        if run >= 5:
            score += 3 + (run - 5)

    for c in range(size):
        run = 1
        for r in range(1, size):
            if grid[r][c] == grid[r - 1][c]:
                run += 1
            else:
                if run >= 5:
                    score += 3 + (run - 5)
                run = 1
        if run >= 5:
            score += 3 + (run - 5)

    # N2: 2x2 blocks
    for r in range(size - 1):
        for c in range(size - 1):
            v = grid[r][c]
            if v == grid[r][c + 1] == grid[r + 1][c] == grid[r + 1][c + 1]:
                score += 3

    # N3: finder-like 1:1:3:1:1 patterns with 4 light modules on either side
    p1 = [1, 0, 1, 1, 1, 0, 1, 0, 0, 0, 0]
    p2 = [0, 0, 0, 0, 1, 0, 1, 1, 1, 0, 1]
    for r in range(size):
        row = grid[r]
        for c in range(size - 10):
            sl = row[c : c + 11]
            if sl == p1 or sl == p2:
                score += 40
    for c in range(size):
        col = [grid[r][c] for r in range(size)]
        for r in range(size - 10):
            sl = col[r : r + 11]
            if sl == p1 or sl == p2:
                score += 40

    # N4: dark ratio balance
    dark = sum(sum(row) for row in grid)
    total = size * size
    pct = (dark * 100) / total
    k = int(abs(pct - 50) // 5)
    score += k * 10
    return score


def generate_qr_matrix(text: str) -> list[list[int]]:
    payload = text.encode("utf-8")
    chosen_version = None
    for ver in range(1, 11):
        _, _, g1_b, g1_d, g2_b, g2_d = _QR_L_SPECS[ver]
        total_data_cw = g1_b * g1_d + g2_b * g2_d
        header_bits = 4 + (8 if ver <= 9 else 16)
        max_bytes = (total_data_cw * 8 - header_bits) // 8
        if len(payload) <= max_bytes:
            chosen_version = ver
            break
    if chosen_version is None:
        raise ValueError("QR payload exceeds Version 10 Byte-mode capacity")

    ver = chosen_version
    _, ec_len, g1_b, g1_d, g2_b, g2_d = _QR_L_SPECS[ver]
    total_data_cw = g1_b * g1_d + g2_b * g2_d

    # Encode data bits
    bits: list[int] = []

    def _push(val: int, width: int) -> None:
        for shift in range(width - 1, -1, -1):
            bits.append((val >> shift) & 1)

    _push(0b0100, 4)  # Byte mode
    _push(len(payload), 8 if ver <= 9 else 16)
    for b in payload:
        _push(b, 8)
    cap_bits = total_data_cw * 8
    term = min(4, cap_bits - len(bits))
    bits.extend([0] * term)
    while len(bits) % 8 != 0:
        bits.append(0)

    data_cw: list[int] = []
    for i in range(0, len(bits), 8):
        val = 0
        for bit in bits[i : i + 8]:
            val = (val << 1) | bit
        data_cw.append(val)

    pad_bytes = (0xEC, 0x11)
    pad_idx = 0
    while len(data_cw) < total_data_cw:
        data_cw.append(pad_bytes[pad_idx % 2])
        pad_idx += 1

    # Split into blocks and compute RS error correction
    data_blocks: list[list[int]] = []
    ec_blocks: list[list[int]] = []
    offset = 0
    for count, size_d in ((g1_b, g1_d), (g2_b, g2_d)):
        for _ in range(count):
            blk = data_cw[offset : offset + size_d]
            offset += size_d
            data_blocks.append(blk)
            ec_blocks.append(_rs_remainder(blk, ec_len))

    interleaved: list[int] = []
    max_d = max(len(b) for b in data_blocks)
    for i in range(max_d):
        for blk in data_blocks:
            if i < len(blk):
                interleaved.append(blk[i])
    for i in range(ec_len):
        for blk in ec_blocks:
            interleaved.append(blk[i])

    stream_bits: list[int] = []
    for cw in interleaved:
        for shift in range(7, -1, -1):
            stream_bits.append((cw >> shift) & 1)

    size = 17 + 4 * ver
    base = [[0] * size for _ in range(size)]
    is_func = [[False] * size for _ in range(size)]

    def _set_func(r: int, c: int, val: int) -> None:
        base[r][c] = val
        is_func[r][c] = True

    def _draw_finder(top: int, left: int) -> None:
        for dr in range(-1, 8):
            for dc in range(-1, 8):
                r, c = top + dr, left + dc
                if not (0 <= r < size and 0 <= c < size):
                    continue
                if dr in (-1, 7) or dc in (-1, 7):
                    _set_func(r, c, 0)
                elif dr in (0, 6) or dc in (0, 6) or (2 <= dr <= 4 and 2 <= dc <= 4):
                    _set_func(r, c, 1)
                else:
                    _set_func(r, c, 0)

    _draw_finder(0, 0)
    _draw_finder(0, size - 7)
    _draw_finder(size - 7, 0)

    # Alignment patterns
    centers = _ALIGNMENT_POS[ver]
    for ar in centers:
        for ac in centers:
            if is_func[ar][ac]:
                continue
            for dr in range(-2, 3):
                for dc in range(-2, 3):
                    val = 1 if (abs(dr) == 2 or abs(dc) == 2 or (dr == 0 and dc == 0)) else 0
                    _set_func(ar + dr, ac + dc, val)

    # Timing patterns
    for i in range(8, size - 8):
        bit = 1 if i % 2 == 0 else 0
        if not is_func[6][i]:
            _set_func(6, i, bit)
        if not is_func[i][6]:
            _set_func(i, 6, bit)

    # Dark module
    _set_func(4 * ver + 9, 8, 1)

    # Reserve format info cells
    for i in range(9):
        if i != 6:
            is_func[8][i] = True
            is_func[i][8] = True
    for i in range(8):
        is_func[8][size - 1 - i] = True
    for i in range(7):
        is_func[size - 1 - i][8] = True

    # Version info for V7..V10
    if ver >= 7:
        vbits = _version_bits(ver)
        for i in range(18):
            bit = (vbits >> i) & 1
            a = size - 11 + (i % 3)
            b = i // 3
            _set_func(a, b, bit)
            _set_func(b, a, bit)

    # Place data bits in zig-zag
    bit_idx = 0
    col = size - 1
    upward = True
    while col > 0:
        if col == 6:
            col -= 1
        rows = range(size - 1, -1, -1) if upward else range(size)
        for r in rows:
            for dc in (0, -1):
                c = col + dc
                if not is_func[r][c]:
                    b = stream_bits[bit_idx] if bit_idx < len(stream_bits) else 0
                    base[r][c] = b
                    bit_idx += 1
        upward = not upward
        col -= 2

    # Evaluate all 8 masks and pick lowest penalty
    best_grid: list[list[int]] | None = None
    best_score = 10**9
    for m in range(8):
        cand = [row[:] for row in base]
        for r in range(size):
            for c in range(size):
                if not is_func[r][c] and _mask_condition(m, r, c):
                    cand[r][c] ^= 1
        fmt = _format_bits(m)
        for i in range(6):
            bit = (fmt >> i) & 1
            cand[i][8] = bit
            cand[8][size - 1 - i] = bit
        cand[7][8] = (fmt >> 6) & 1
        cand[8][size - 7] = (fmt >> 6) & 1
        cand[8][8] = (fmt >> 7) & 1
        cand[8][size - 8] = (fmt >> 7) & 1
        cand[8][7] = (fmt >> 8) & 1
        cand[size - 7][8] = (fmt >> 8) & 1
        for i in range(9, 15):
            bit = (fmt >> i) & 1
            cand[8][14 - i] = bit
            cand[size - 15 + i][8] = bit

        sc = _penalty_score(cand)
        if sc < best_score:
            best_score = sc
            best_grid = cand

    assert best_grid is not None
    return best_grid


def render_qr_terminal(text: str, quiet: int = 4) -> str:
    matrix = generate_qr_matrix(text)
    n = len(matrix)
    padded: list[list[int]] = [[0] * (n + 2 * quiet) for _ in range(quiet)]
    for row in matrix:
        padded.append([0] * quiet + row + [0] * quiet)
    for _ in range(quiet):
        padded.append([0] * (n + 2 * quiet))

    lines: list[str] = []
    # Half-block compression: 0 = light (white block), 1 = dark (space on dark terminal)
    for r in range(0, len(padded), 2):
        top_row = padded[r]
        bot_row = padded[r + 1] if r + 1 < len(padded) else [0] * len(top_row)
        chars: list[str] = []
        for t, b in zip(top_row, bot_row):
            if t == 0 and b == 0:
                chars.append("█")
            elif t == 0 and b == 1:
                chars.append("▀")
            elif t == 1 and b == 0:
                chars.append("▄")
            else:
                chars.append(" ")
        lines.append("".join(chars))
    return "\n".join(lines)


# --- Diagnostics & Setup Helpers ---


def _run_cmd_sync(args: list[str], timeout: float = 3.0) -> tuple[int, str]:
    env = os.environ.copy()
    env["PATH"] = FULL_PATH + ":" + env.get("PATH", "")
    try:
        res = subprocess.run(
            args,
            env=env,
            stdin=subprocess.DEVNULL,
            capture_output=True,
            text=True,
            timeout=timeout,
            check=False,
        )
        return res.returncode, (res.stdout or res.stderr).strip()
    except (subprocess.SubprocessError, OSError):
        return 1, ""


def _is_hub_listening(host: str, port: int) -> bool:
    sock = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    sock.settimeout(0.3)
    try:
        return sock.connect_ex((host, port)) == 0
    except OSError:
        return False
    finally:
        try:
            sock.close()
        except OSError:
            pass


def _check_tailscale(cfg: Settings) -> dict[str, Any]:
    ts_bin = resolve_binary("tailscale")
    if not ts_bin:
        return {"installed": False, "online": False, "serve_configured": False, "url": cfg.tailscale_url}
    rc_st, out_st = _run_cmd_sync([ts_bin, "status", "--json"], timeout=2.5)
    online = False
    dns_name = ""
    if rc_st == 0 and out_st:
        try:
            data = json.loads(out_st)
            self_info = data.get("Self") or {}
            online = bool(self_info.get("Online") or self_info.get("TailscaleIPs"))
            dns_name = str(self_info.get("DNSName") or "").rstrip(".")
        except Exception:
            pass
    rc_sv, out_sv = _run_cmd_sync([ts_bin, "serve", "status"], timeout=2.5)
    serve_ok = rc_sv == 0 and (f"127.0.0.1:{cfg.port}" in out_sv or f"localhost:{cfg.port}" in out_sv)
    resolved_url = f"https://{dns_name}:{cfg.port}" if dns_name else cfg.tailscale_url
    return {
        "installed": True,
        "online": online,
        "serve_configured": serve_ok,
        "url": resolved_url,
    }


def _check_codesigning() -> dict[str, Any]:
    sec_bin = resolve_binary("security") or "/usr/bin/security"
    if not Path(sec_bin).exists():
        return {"available": False, "count": 0, "identities": []}
    rc, out = _run_cmd_sync([sec_bin, "find-identity", "-v", "-p", "codesigning"], timeout=3.0)
    identities: list[str] = []
    if rc == 0 and out:
        for ln in out.splitlines():
            m = re.search(r'"([^"]+)"', ln)
            if m:
                identities.append(m.group(1))
    return {"available": bool(identities), "count": len(identities), "identities": identities}


def _check_ollama(cfg: Settings) -> dict[str, Any]:
    try:
        with httpx.Client(timeout=1.5) as client:
            r = client.get(f"{cfg.ollama_url}/api/tags")
            if r.status_code == 200:
                models = [str(m.get("name") or "") for m in r.json().get("models", [])]
                return {"online": True, "models_count": len(models)}
    except Exception:
        pass
    return {"online": False, "models_count": 0}


def collect_diagnostics(cfg: Settings) -> dict[str, Any]:
    deps = {pkg: (importlib.util.find_spec(pkg) is not None) for pkg in ("fastapi", "uvicorn", "httpx", "pydantic")}
    agents = {name: bool(resolve_binary(name)) for name in ("claude", "codex", "gemini", "agy")}
    tailscale = _check_tailscale(cfg)
    signing = _check_codesigning()
    ollama = _check_ollama(cfg)
    hub_up = _is_hub_listening(cfg.host, cfg.port)
    return {
        "python": {
            "version": sys.version.split()[0],
            "executable": sys.executable,
            "in_venv": sys.prefix != sys.base_prefix,
        },
        "dependencies": deps,
        "agents": agents,
        "tailscale": tailscale,
        "signing": signing,
        "ollama": ollama,
        "hub": {
            "host": cfg.host,
            "port": cfg.port,
            "listening": hub_up,
        },
        "token_configured": bool(cfg.bearer_token and len(cfg.bearer_token) >= 24),
    }


def _spawn_hub_detached(cfg: Settings) -> bool:
    hub_root = Path(__file__).resolve().parent.parent
    log_path = cfg.scratch_dir / "operator-hub-cli.log"
    log_path.parent.mkdir(parents=True, exist_ok=True)
    with open(log_path, "ab") as logf:
        subprocess.Popen(
            [
                sys.executable,
                "-m",
                "uvicorn",
                "app.main:app",
                "--host",
                cfg.host,
                "--port",
                str(cfg.port),
            ],
            cwd=str(hub_root),
            stdin=subprocess.DEVNULL,
            stdout=logf,
            stderr=logf,
            start_new_session=True,
        )
    for _ in range(15):
        if _is_hub_listening(cfg.host, cfg.port):
            return True
        time.sleep(0.2)
    return _is_hub_listening(cfg.host, cfg.port)


def _configure_tailscale_serve(cfg: Settings) -> bool:
    ts_bin = resolve_binary("tailscale")
    if not ts_bin:
        return False
    rc, _ = _run_cmd_sync([ts_bin, "serve", "--bg", f"http://127.0.0.1:{cfg.port}"], timeout=5.0)
    return rc == 0


def run_up(args: argparse.Namespace, cfg: Settings | None = None) -> int:
    settings = cfg or load_settings()
    diag = collect_diagnostics(settings)

    if not args.check_only:
        if not args.no_start and not diag["hub"]["listening"]:
            diag["hub"]["started_by_cli"] = _spawn_hub_detached(settings)
            diag["hub"]["listening"] = _is_hub_listening(settings.host, settings.port)
        if not args.no_serve and diag["tailscale"]["installed"] and diag["tailscale"]["online"]:
            if not diag["tailscale"]["serve_configured"]:
                diag["tailscale"]["serve_configured"] = _configure_tailscale_serve(settings)

    should_qr = bool((args.qr or sys.stdout.isatty()) and not args.check_only and not args.json)
    diag["qr_rendered"] = should_qr

    if args.json:
        # Never expose bearer token or plaintext pairing URI
        print(json.dumps(diag, indent=2))
        return 0

    print(f"Operator Hub v{settings.version}")
    print(f"  Python:     {diag['python']['version']} ({'venv' if diag['python']['in_venv'] else 'system'})")
    missing_deps = [k for k, ok in diag["dependencies"].items() if not ok]
    print(f"  Deps:       {'ok' if not missing_deps else 'missing ' + ', '.join(missing_deps)}")
    avail_agents = [k for k, ok in diag["agents"].items() if ok]
    print(f"  Agents:     {', '.join(avail_agents) if avail_agents else 'none detected'}")
    print(f"  Hub:        {'listening' if diag['hub']['listening'] else 'stopped'} ({settings.host}:{settings.port})")
    ts_state = "online" if diag["tailscale"]["online"] else ("installed" if diag["tailscale"]["installed"] else "missing")
    print(f"  Tailscale:  {ts_state} · serve={'ready' if diag['tailscale']['serve_configured'] else 'off'}")
    print(f"  Signing:    {diag['signing']['count']} codesigning identities")
    print(f"  Ollama:     {'online' if diag['ollama']['online'] else 'offline'} ({diag['ollama']['models_count']} models)")

    if should_qr:
        pair_url = diag["tailscale"].get("url") or settings.tailscale_url
        pairing_uri = f"operator://pair?url={quote(pair_url, safe='')}&token={quote(settings.bearer_token, safe='')}"
        print("\nScan with iPhone Camera to pair Operator:\n")
        print(render_qr_terminal(pairing_uri))
        print(f"\nHub URL: {pair_url}")

    return 0


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(prog="operator", description="Operator Hub CLI")
    sub = parser.add_subparsers(dest="command")
    up_p = sub.add_parser("up", help="Verify environment, start Hub, configure Tailscale Serve, and show pairing QR")
    up_p.add_argument("--no-start", action="store_true", help="Do not start uvicorn if Hub is not listening")
    up_p.add_argument("--no-serve", action="store_true", help="Do not configure tailscale serve")
    up_p.add_argument("--check-only", action="store_true", help="Run diagnostics only without starting services or printing QR")
    up_p.add_argument("--json", action="store_true", help="Output diagnostics as JSON")
    up_p.add_argument("--qr", action="store_true", help="Render pairing QR code even in non-TTY output")
    return parser


def main(argv: list[str] | None = None) -> int:
    parser = build_parser()
    args = parser.parse_args(argv)
    if args.command == "up":
        return run_up(args)
    parser.print_help()
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
