"""Command line entry point.

    sem-arxiv fetch <url-or-id> [--max-chars N]

Prints one JSON object on stdout. Exit codes: 0 success, 2 permanent
failure (invalid reference, unknown paper, unusable source), 1 transient
failure (network, HTTP 5xx/429). Diagnostics go to stderr.
"""

import argparse
import io
import json
import sys

from . import api, eprint, ids, latex
from .errors import ArxivError, InvalidInput
from .net import Http

DEFAULT_MAX_CHARS = 200000


def pdf_text(data):
    """Plain text of all pages of the PDF DATA."""
    from pypdf import PdfReader
    from pypdf.errors import PdfReadError

    try:
        reader = PdfReader(io.BytesIO(data))
        pages = [(page.extract_text() or "").strip() for page in reader.pages]
    except (PdfReadError, ValueError, KeyError) as err:
        raise InvalidInput(f"unreadable PDF: {err}") from err
    return "\n\n".join(p for p in pages if p)


def fetch(ref, max_chars, http=None):
    """Return the paper dict for REF (URL or id)."""
    http = http or Http()
    arxiv_id, _ = ids.parse(ref)
    meta = api.fetch_metadata(http, arxiv_id)
    try:
        kind, payload = eprint.fetch_eprint(http, arxiv_id)
    except InvalidInput as err:
        # Unusable source (unknown format, too large): every paper has a PDF.
        print(f"sem-arxiv: {err}; falling back to the PDF", file=sys.stderr)
        kind, payload = None, None
    prepared = latex.prepare(payload, max_chars) if kind == "latex" else None
    if prepared is not None:
        source = "latex"
    else:
        pdf = payload if kind == "pdf" else eprint.fetch_pdf(http, arxiv_id)
        text = pdf_text(pdf)
        if not text.strip():
            raise InvalidInput(f"no text could be extracted for {arxiv_id}")
        source = "pdf"
        prepared = {"body": text[:max_chars], "bibliography": None,
                    "truncated": len(text) > max_chars}
    return {
        **meta,
        "abs_url": ids.canonical_url(arxiv_id),
        "category_tags": [ids.category_tag(c) for c in meta["categories"]],
        "source": source,
        **prepared,
    }


def main(argv=None):
    parser = argparse.ArgumentParser(prog="sem-arxiv", description=__doc__.split("\n\n")[0])
    sub = parser.add_subparsers(dest="command", required=True)
    p = sub.add_parser("fetch", help="print paper metadata, body and bibliography as JSON")
    p.add_argument("ref", help="arXiv URL or id")
    p.add_argument("--max-chars", type=int, default=DEFAULT_MAX_CHARS)
    args = parser.parse_args(argv)
    try:
        paper = fetch(args.ref, max(args.max_chars, 1000))
    except ArxivError as err:
        print(f"sem-arxiv: {err}", file=sys.stderr)
        return err.exit_code
    except Exception as err:  # noqa: BLE001 - unexpected bug: report, retry later
        print(f"sem-arxiv: unexpected error: {err!r}", file=sys.stderr)
        return 1
    json.dump(paper, sys.stdout, ensure_ascii=False)
    sys.stdout.write("\n")
    return 0


if __name__ == "__main__":
    sys.exit(main())
