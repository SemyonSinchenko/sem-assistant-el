"""Shared fixtures: in-memory archives, a fake HTTP client, a tiny PDF."""

import gzip
import io
import tarfile

import pytest

ATOM = """<?xml version="1.0" encoding="UTF-8"?>
<feed xmlns="http://www.w3.org/2005/Atom" xmlns:arxiv="http://arxiv.org/schemas/atom">
  <entry>
    <id>http://arxiv.org/abs/{id}v2</id>
    <title>A   Fast
      Join Algorithm</title>
    <summary>  We present a join.  </summary>
    <author><name>Ada Lovelace</name></author>
    <author><name>Jürgen Müller</name></author>
    <arxiv:doi>10.1145/1234.5678</arxiv:doi>
    <arxiv:primary_category term="cs.DB"/>
    <category term="physics.soc-ph"/>
    <category term="cs.DB"/>
  </entry>
</feed>
"""


def make_tar(members, gzipped=True):
    """Tar bytes from MEMBERS: name -> str/bytes, or a TarInfo-configuring callable."""
    buf = io.BytesIO()
    with tarfile.open(fileobj=buf, mode="w") as tar:
        for name, content in members.items():
            info = tarfile.TarInfo(name)
            if callable(content):
                content(info)
                tar.addfile(info)
                continue
            data = content.encode() if isinstance(content, str) else content
            info.size = len(data)
            tar.addfile(info, io.BytesIO(data))
    raw = buf.getvalue()
    return gzip.compress(raw) if gzipped else raw


def make_pdf(text):
    """A minimal one-page PDF showing TEXT (Helvetica)."""
    stream = f"BT /F1 12 Tf 72 720 Td ({text}) Tj ET".encode()
    objects = [
        b"<< /Type /Catalog /Pages 2 0 R >>",
        b"<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
        b"<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] "
        b"/Resources << /Font << /F1 5 0 R >> >> /Contents 4 0 R >>",
        b"<< /Length %d >>\nstream\n" % len(stream) + stream + b"\nendstream",
        b"<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>",
    ]
    out = io.BytesIO()
    out.write(b"%PDF-1.4\n")
    offsets = []
    for i, body in enumerate(objects, 1):
        offsets.append(out.tell())
        out.write(b"%d 0 obj\n" % i + body + b"\nendobj\n")
    xref = out.tell()
    out.write(b"xref\n0 %d\n0000000000 65535 f \n" % (len(objects) + 1))
    for off in offsets:
        out.write(b"%010d 00000 n \n" % off)
    out.write(b"trailer\n<< /Size %d /Root 1 0 R >>\nstartxref\n%d\n%%%%EOF\n"
              % (len(objects) + 1, xref))
    return out.getvalue()


class FakeHttp:
    """Serves canned bodies by URL substring; records requested URLs."""

    def __init__(self, routes):
        self.routes = routes
        self.requested = []

    def get(self, url, max_bytes):
        self.requested.append(url)
        for key, body in self.routes.items():
            if key in url:
                if isinstance(body, Exception):
                    raise body
                return body
        raise AssertionError(f"unexpected URL {url}")


@pytest.fixture
def atom():
    return lambda arxiv_id="2401.12345": ATOM.format(id=arxiv_id).encode()
