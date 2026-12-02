"""Paper metadata from the arXiv Atom API, with the abstract page as fallback.

export.arxiv.org rejects some hosting IP ranges (HTTP 403) while arxiv.org
itself still serves them, so a failed API call falls back to the
citation_* meta tags of https://arxiv.org/abs/<id>.
"""

import html
import re
import sys
import urllib.parse
import xml.etree.ElementTree as ET

from .errors import ArxivError, InvalidInput

API_URL = "https://export.arxiv.org/api/query?id_list={id}&max_results=1"
ABS_URL = "https://arxiv.org/abs/{id}"
MAX_BYTES = 2 * 1024 * 1024
NS = {"atom": "http://www.w3.org/2005/Atom", "arxiv": "http://arxiv.org/schemas/atom"}


def _text(element):
    return " ".join((element.text or "").split()) if element is not None else ""


def parse_atom(xml_bytes, arxiv_id):
    """Return the metadata dict for ARXIV_ID from an Atom feed."""
    try:
        root = ET.fromstring(xml_bytes)
    except ET.ParseError as err:
        raise InvalidInput(f"malformed API response for {arxiv_id}: {err}") from err
    entry = root.find("atom:entry", NS)
    if entry is None:
        raise InvalidInput(f"paper not found: {arxiv_id}")
    entry_id = _text(entry.find("atom:id", NS))
    if "/api/errors" in entry_id or not entry_id:
        raise InvalidInput(f"paper not found: {arxiv_id} ({_text(entry.find('atom:summary', NS))})")
    version = re.search(r"(v\d+)$", entry_id)
    primary = entry.find("arxiv:primary_category", NS)
    primary_category = primary.get("term") if primary is not None else None
    categories = []
    for cat in entry.findall("atom:category", NS):
        term = cat.get("term")
        if term and term not in categories:
            categories.append(term)
    if primary_category and primary_category in categories:
        categories.remove(primary_category)
    if primary_category:
        categories.insert(0, primary_category)
    doi = entry.find("arxiv:doi", NS)
    return {
        "id": arxiv_id,
        "version": version.group(1) if version else None,
        "title": _text(entry.find("atom:title", NS)),
        "authors": [_text(a.find("atom:name", NS)) for a in entry.findall("atom:author", NS)],
        "abstract": _text(entry.find("atom:summary", NS)),
        "primary_category": primary_category or (categories[0] if categories else None),
        "categories": categories,
        "doi": _text(doi) or None,
    }


def _meta(page, name):
    return [html.unescape(" ".join(m.split()))
            for m in re.findall(rf'<meta name="{name}" content="([^"]*)"', page)]


def _first_last(name):
    """'Vaswani, Ashish' -> 'Ashish Vaswani'."""
    last, sep, first = name.partition(", ")
    return f"{first} {last}" if sep and first else name


def parse_abs_page(page_bytes, arxiv_id):
    """Return the metadata dict for ARXIV_ID from its abstract page HTML."""
    page = page_bytes.decode("utf-8", errors="replace")
    titles = _meta(page, "citation_title")
    if not titles:
        raise InvalidInput(f"paper not found: {arxiv_id}")
    subjects = re.search(r'class="tablecell subjects">(.*?)</td>', page, re.S)
    code_re = r"\(([a-z\-]+(?:\.[A-Za-z\-]+)?)\)"
    categories = re.findall(code_re, subjects.group(1)) if subjects else []
    primary = re.search(r'class="primary-subject">[^<]*?' + code_re, page)
    versions = [int(v) for v in re.findall(rf"arxiv\.org/abs/{re.escape(arxiv_id)}v(\d+)", page)]
    doi = re.search(r'class="tablecell doi">.*?href="https://doi\.org/([^"]+)"', page, re.S)
    abstract = _meta(page, "citation_abstract")
    if primary and primary.group(1) in categories:
        categories.remove(primary.group(1))
        categories.insert(0, primary.group(1))
    return {
        "id": arxiv_id,
        "version": f"v{max(versions)}" if versions else None,
        "title": titles[0],
        "authors": [_first_last(a) for a in _meta(page, "citation_author")],
        "abstract": abstract[0] if abstract else "",
        "primary_category": primary.group(1) if primary else (categories[0] if categories else None),
        "categories": categories,
        "doi": urllib.parse.unquote(html.unescape(doi.group(1))) if doi else None,
    }


def fetch_metadata(http, arxiv_id):
    """Metadata from the API; on any API failure, from the abstract page."""
    try:
        return parse_atom(http.get(API_URL.format(id=arxiv_id), MAX_BYTES), arxiv_id)
    except ArxivError as err:
        print(f"sem-arxiv: API failed ({err}), using the abstract page", file=sys.stderr)
    return parse_abs_page(http.get(ABS_URL.format(id=arxiv_id), MAX_BYTES), arxiv_id)
