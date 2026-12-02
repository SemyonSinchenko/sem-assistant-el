"""arXiv identifier parsing and canonical URLs.

New-style ids: YYMM.NNNN / YYMM.NNNNN (2007+). Old-style ids:
archive[.SUBJ]/YYMMNNN, e.g. hep-th/9901001 or math.GT/0309136.
Keep in sync with `sem-arxiv-url-p' in app/elisp/sem-arxiv.el.
"""

import re

from .errors import InvalidInput

NEW_ID = r"\d{4}\.\d{4,5}"
OLD_ID = r"[a-z]+(?:-[a-z]+)*(?:\.[A-Z]{2})?/\d{7}"
_ID = rf"(?P<id>{NEW_ID}|{OLD_ID})(?P<version>v\d+)?"

URL_RE = re.compile(
    rf"^https?://(?:www\.|export\.)?arxiv\.org/(?:abs|pdf|html|e-print|src)/{_ID}"
    r"(?:\.pdf)?/?(?:[?#].*)?$"
)
BARE_RE = re.compile(rf"^(?:arXiv:|arxiv:)?{_ID}$")


def parse(ref):
    """Return (id, version) for REF, a URL or bare id; version may be None."""
    ref = ref.strip()
    match = URL_RE.match(ref) or BARE_RE.match(ref)
    if not match:
        raise InvalidInput(f"not an arXiv URL or id: {ref}")
    return match.group("id"), match.group("version")


def canonical_url(arxiv_id):
    """Canonical abstract URL without version, used as ROAM_REFS."""
    return f"https://arxiv.org/abs/{arxiv_id}"


def category_tag(category):
    """Org tag for an arXiv category: cs.DB -> arxiv_cs_DB."""
    return "arxiv_" + re.sub(r"[.\-]", "_", category)
