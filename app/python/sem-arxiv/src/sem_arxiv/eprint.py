"""Read an arXiv e-print (tar, gzipped tar, gzipped tex, or PDF) in memory.

Nothing is written to disk: tar members are read straight from the
in-memory archive, so path traversal, links and devices cannot touch the
filesystem. Only regular .tex/.bbl members are read, under size limits.
"""

import io
import posixpath
import re
import tarfile
import zlib

from .errors import InvalidInput

EPRINT_URL = "https://arxiv.org/e-print/{id}"
PDF_URL = "https://arxiv.org/pdf/{id}"
MAX_DOWNLOAD_BYTES = 50 * 1024 * 1024
MAX_UNPACKED_BYTES = 200 * 1024 * 1024
MAX_MEMBERS = 5000
SOURCE_SUFFIXES = (".tex", ".bbl")
TEX_COMMAND_RE = re.compile(r"\\[A-Za-z]+")


def _gunzip(data):
    """Decompress gzip DATA with the unpacked size limit."""
    decomp = zlib.decompressobj(zlib.MAX_WBITS | 16)
    try:
        out = decomp.decompress(data, MAX_UNPACKED_BYTES + 1)
    except zlib.error as err:
        raise InvalidInput(f"corrupt gzip e-print: {err}") from err
    if len(out) > MAX_UNPACKED_BYTES or decomp.unconsumed_tail:
        raise InvalidInput(f"e-print unpacks to more than {MAX_UNPACKED_BYTES} bytes")
    return out


def _is_tar(data):
    return len(data) > 262 and data[257:262] == b"ustar"


def decode(raw):
    """Decode LaTeX bytes: UTF-8 when valid, else Latin-1 (never fails)."""
    try:
        return raw.decode("utf-8")
    except UnicodeDecodeError:
        return raw.decode("latin-1")


def looks_like_tex(text):
    """True for LaTeX or plain TeX (e.g. 1990s harvmac papers) source text."""
    if "\x00" in text[:4096]:
        return False
    if any(marker in text for marker in ("\\documentclass", "\\begin{document}", "\\bye")):
        return True
    return len(TEX_COMMAND_RE.findall(text[:20000])) >= 20


def safe_name(name):
    """Normalized relative member name, or None when it escapes the root."""
    name = (name or "").replace("\\", "/")
    if name.startswith("/"):
        return None
    norm = posixpath.normpath(name)
    if norm in ("", ".", "..") or norm.startswith("../"):
        return None
    return norm


def _read_tar(data):
    files = {}
    total = 0
    try:
        with tarfile.open(fileobj=io.BytesIO(data), mode="r:") as tar:
            for count, member in enumerate(tar):
                if count >= MAX_MEMBERS:
                    raise InvalidInput(f"e-print has more than {MAX_MEMBERS} members")
                if not member.isfile() or not member.name.lower().endswith(SOURCE_SUFFIXES):
                    continue
                name = safe_name(member.name)
                if name is None:
                    continue
                total += member.size
                if total > MAX_UNPACKED_BYTES:
                    raise InvalidInput(f"e-print sources exceed {MAX_UNPACKED_BYTES} bytes")
                handle = tar.extractfile(member)
                if handle is not None:
                    files[name] = decode(handle.read())
    except tarfile.TarError as err:
        raise InvalidInput(f"corrupt tar e-print: {err}") from err
    return files


def unpack(data):
    """Classify e-print DATA.

    Returns ("latex", {name: text}) or ("pdf", pdf_bytes).
    """
    if data.startswith(b"%PDF"):
        return "pdf", data
    if data[:2] == b"\x1f\x8b":
        data = _gunzip(data)
        if data.startswith(b"%PDF"):
            return "pdf", data
    if _is_tar(data):
        return "latex", _read_tar(data)
    text = decode(data)
    if looks_like_tex(text):
        return "latex", {"main.tex": text}
    raise InvalidInput("unrecognized e-print format")


def fetch_eprint(http, arxiv_id):
    return unpack(http.get(EPRINT_URL.format(id=arxiv_id), MAX_DOWNLOAD_BYTES))


def fetch_pdf(http, arxiv_id):
    return http.get(PDF_URL.format(id=arxiv_id), MAX_DOWNLOAD_BYTES)

