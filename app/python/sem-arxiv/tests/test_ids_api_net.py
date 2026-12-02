import urllib.error

import pytest

from sem_arxiv import api, ids
from sem_arxiv.errors import InvalidInput, Transient
from sem_arxiv.net import Http


@pytest.mark.parametrize("ref, expected", [
    ("https://arxiv.org/pdf/2401.12345v2", ("2401.12345", "v2")),
    ("https://arxiv.org/pdf/2401.12345v2.pdf", ("2401.12345", "v2")),
    ("http://arxiv.org/abs/2401.12345", ("2401.12345", None)),
    ("https://www.arxiv.org/html/2401.1234v1/", ("2401.1234", "v1")),
    ("https://export.arxiv.org/abs/2401.12345?context=cs", ("2401.12345", None)),
    ("http://arxiv.org/abs/hep-th/9901001v1", ("hep-th/9901001", "v1")),
    ("https://arxiv.org/abs/math.GT/0309136", ("math.GT/0309136", None)),
    ("https://arxiv.org/e-print/cond-mat/0101001", ("cond-mat/0101001", None)),
    ("arXiv:2401.12345", ("2401.12345", None)),
    ("2401.12345v3", ("2401.12345", "v3")),
])
def test_parse_valid(ref, expected):
    assert ids.parse(ref) == expected


@pytest.mark.parametrize("ref", [
    "https://example.com/paper.pdf",
    "https://arxiv.org/list/cs.DB/recent",
    "https://notarxiv.org/abs/2401.12345",
    "2401.123",
    "",
])
def test_parse_invalid(ref):
    with pytest.raises(InvalidInput):
        ids.parse(ref)


def test_canonical_url_and_tags():
    assert ids.canonical_url("hep-th/9901001") == "https://arxiv.org/abs/hep-th/9901001"
    assert ids.category_tag("cs.DB") == "arxiv_cs_DB"
    assert ids.category_tag("physics.soc-ph") == "arxiv_physics_soc_ph"
    assert ids.category_tag("quant-ph") == "arxiv_quant_ph"


def test_parse_atom(atom):
    meta = api.parse_atom(atom(), "2401.12345")
    assert meta["title"] == "A Fast Join Algorithm"
    assert meta["abstract"] == "We present a join."
    assert meta["authors"] == ["Ada Lovelace", "Jürgen Müller"]
    assert meta["version"] == "v2"
    assert meta["doi"] == "10.1145/1234.5678"
    # primary first, no duplicates
    assert meta["categories"] == ["cs.DB", "physics.soc-ph"]
    assert meta["primary_category"] == "cs.DB"


def test_parse_atom_not_found():
    empty = b'<feed xmlns="http://www.w3.org/2005/Atom"></feed>'
    with pytest.raises(InvalidInput):
        api.parse_atom(empty, "9999.99999")
    error_entry = (b'<feed xmlns="http://www.w3.org/2005/Atom"><entry>'
                   b"<id>http://arxiv.org/api/errors#incorrect_id_format_for_x</id>"
                   b"<title>Error</title></entry></feed>")
    with pytest.raises(InvalidInput):
        api.parse_atom(error_entry, "x")


class FakeResponse:
    def __init__(self, body):
        self.body = body

    def read(self, n):
        return self.body[:n]

    def __enter__(self):
        return self

    def __exit__(self, *exc):
        return False


def test_http_spacing_and_user_agent(monkeypatch):
    monkeypatch.setenv("SEM_ARXIV_CONTACT", "ops@example.org")
    now = [100.0]
    slept = []
    seen = []

    def opener(request, timeout):
        seen.append(request.get_header("User-agent"))
        return FakeResponse(b"ok")

    http = Http(clock=lambda: now[0], sleep=lambda s: (slept.append(s), now.__setitem__(0, now[0] + s)),
                opener=opener)
    http.get("https://arxiv.org/a", 10)
    now[0] += 1.0
    http.get("https://arxiv.org/b", 10)
    assert slept == [pytest.approx(2.0)]
    assert "mailto:ops@example.org" in seen[0]


@pytest.mark.parametrize("code, error", [(404, InvalidInput), (429, Transient),
                                         (503, Transient), (403, InvalidInput)])
def test_http_error_classification(code, error):
    def opener(request, timeout):
        raise urllib.error.HTTPError(request.full_url, code, "x", {}, None)

    with pytest.raises(error):
        Http(opener=opener).get("https://arxiv.org/x", 10)


def test_http_network_error_is_transient():
    def opener(request, timeout):
        raise urllib.error.URLError("dns")

    with pytest.raises(Transient):
        Http(opener=opener).get("https://arxiv.org/x", 10)


def test_http_size_limit():
    with pytest.raises(InvalidInput):
        Http(opener=lambda r, timeout: FakeResponse(b"x" * 11)).get("https://arxiv.org/x", 10)


ABS_PAGE = b"""<html><head>
<meta name="citation_title" content="Attention Is All You Need" />
<meta name="citation_author" content="Vaswani, Ashish" />
<meta name="citation_author" content="M&#252;ller, J." />
<meta name="citation_abstract" content="The dominant &amp; sequence
  models." />
</head><body>
<a href="https://arxiv.org/abs/1706.03762v1">v1</a> <a href="https://arxiv.org/abs/1706.03762v7">v7</a>
<td class="tablecell subjects">Machine Learning (cs.LG); <span class="primary-subject">Computation and Language (cs.CL)</span></td>
<td class="tablecell doi"><a href="https://doi.org/10.1000/xyz">10.1000/xyz</a></td>
</body></html>"""


def test_parse_abs_page():
    meta = api.parse_abs_page(ABS_PAGE, "1706.03762")
    assert meta["title"] == "Attention Is All You Need"
    assert meta["authors"] == ["Ashish Vaswani", "J. M\u00fcller"]
    assert meta["abstract"] == "The dominant & sequence models."
    assert meta["version"] == "v7"
    assert meta["categories"] == ["cs.CL", "cs.LG"]
    assert meta["primary_category"] == "cs.CL"
    assert meta["doi"] == "10.1000/xyz"


def test_fetch_metadata_falls_back_to_abs_page():
    from conftest import FakeHttp
    http = FakeHttp({"export.arxiv.org": InvalidInput("HTTP 403"), "arxiv.org/abs/": ABS_PAGE})
    assert api.fetch_metadata(http, "1706.03762")["title"] == "Attention Is All You Need"
    assert len(http.requested) == 2


def test_fetch_metadata_unknown_paper():
    from conftest import FakeHttp
    http = FakeHttp({"export.arxiv.org": InvalidInput("HTTP 403"),
                     "arxiv.org/abs/": InvalidInput("not found")})
    with pytest.raises(InvalidInput):
        api.fetch_metadata(http, "9999.99999")
