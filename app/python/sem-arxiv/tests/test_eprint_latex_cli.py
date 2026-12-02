import gzip
import json
import os
import tarfile

import pytest

from sem_arxiv import cli, eprint, latex
from sem_arxiv.errors import InvalidInput, Transient

from conftest import FakeHttp, make_pdf, make_tar

MAIN = r"""\documentclass{article}
\usepackage{amsmath}
% \newcommand{\commented}{no}
\newcommand{\ours}{\textsc{FastJoin}}
\DeclareMathOperator{\argmax}{arg\,max}
\begin{document}
\begin{abstract}
We study joins.
\end{abstract}
\input{sections/intro}
% \input{sections/unused}
\section{Method}
Cost is 50\% lower. % a trailing comment
\begin{figure}
\includegraphics[width=\linewidth]{fig.png}
\caption{Speedup.}
\end{figure}
\begin{tikzpicture}\draw (0,0) -- (1,1);\end{tikzpicture}
\bibliographystyle{plain}
\bibliography{refs}
\appendix
\section{Proofs}
Long proof.
\end{document}
"""

INTRO = r"\section{Introduction}" + "\n\\ours{} is fast; see \\cite{knuth}.\n"

BBL = "\\begin{thebibliography}{1}\n* starred line\n#+begin_x\n\\bibitem{knuth} D.~Knuth.\n\\end{thebibliography}\n"


def tar_files(**extra):
    files = {"main.tex": MAIN, "sections/intro.tex": INTRO, "main.bbl": BBL,
             "fig.png": b"\x89PNG"}
    files.update(extra)
    return files


# --- eprint ---------------------------------------------------------------

def test_unpack_gzipped_tar_reads_only_sources():
    kind, files = eprint.unpack(make_tar(tar_files()))
    assert kind == "latex"
    assert set(files) == {"main.tex", "sections/intro.tex", "main.bbl"}


def test_unpack_plain_tar():
    kind, files = eprint.unpack(make_tar(tar_files(), gzipped=False))
    assert kind == "latex" and "main.tex" in files


def test_unpack_single_gzipped_tex():
    kind, files = eprint.unpack(gzip.compress(MAIN.encode()))
    assert kind == "latex" and files == {"main.tex": MAIN}


def test_unpack_pdf_raw_and_gzipped():
    pdf = make_pdf("Hello")
    assert eprint.unpack(pdf) == ("pdf", pdf)
    assert eprint.unpack(gzip.compress(pdf)) == ("pdf", pdf)


def test_unpack_plain_tex():
    plain = "\\input harvmac\n" + "\\def\\a{x} \\newsec{Intro} text \\ref\\b{y}\n" * 10 + "\\bye\n"
    kind, files = eprint.unpack(gzip.compress(plain.encode()))
    assert kind == "latex"
    result = latex.prepare(files, 100000)
    assert "newsec{Intro}" in result["body"] and result["bibliography"] is None


def test_fetch_falls_back_to_pdf_on_unknown_eprint(atom):
    http = FakeHttp({"export.arxiv.org": atom(), "/e-print/": b"\x00\x01 junk",
                     "/pdf/": make_pdf("Recovered")})
    assert cli.fetch("2401.12345", 100000, http=http)["source"] == "pdf"


def test_unpack_unknown_format():
    with pytest.raises(InvalidInput):
        eprint.unpack(b"\x00\x01binary junk")


def _symlink(info):
    info.type = tarfile.SYMTYPE
    info.linkname = "/etc/passwd"


def test_unsafe_members_are_ignored_and_nothing_is_written(tmp_path, monkeypatch):
    monkeypatch.chdir(tmp_path)
    data = make_tar(tar_files(**{
        "../evil.tex": "\\documentclass{x}\\begin{document}EVIL\\end{document}",
        "/abs/evil.tex": "EVIL",
        "link.tex": _symlink,
    }))
    _, files = eprint.unpack(data)
    assert not any("evil" in n for n in files)
    assert "link.tex" not in files
    assert list(tmp_path.iterdir()) == []
    assert not os.path.exists(tmp_path.parent / "evil.tex")


def test_oversized_archive_rejected(monkeypatch):
    monkeypatch.setattr(eprint, "MAX_UNPACKED_BYTES", 100)
    with pytest.raises(InvalidInput):
        eprint.unpack(make_tar({"main.tex": "x" * 1000}))


@pytest.mark.parametrize("name, expected", [
    ("./a/b.tex", "a/b.tex"), ("a/../b.tex", "b.tex"), ("../b.tex", None),
    ("/etc/x.tex", None), ("a/../../b.tex", None), ("", None),
])
def test_safe_name(name, expected):
    assert eprint.safe_name(name) == expected


# --- latex ----------------------------------------------------------------

def test_strip_comments_keeps_escaped_percent():
    text = "a 50\\% b % comment\n% whole line\nc \\\\% after escaped backslash\n"
    assert latex.strip_comments(text) == "a 50\\% b\nc \\\\\n"


def test_find_main_prefers_document_with_preamble():
    files = {"z.tex": "\\section{x}", "paper.tex": "\\documentclass{a}\\begin{document}",
             "big.tex": "\\documentclass{a}\\begin{document}" + "x" * 100}
    assert latex.find_main(files) == "paper.tex"
    del files["paper.tex"]
    assert latex.find_main(files) == "big.tex"
    assert latex.find_main({"a.tex": "no document"}) is None


def test_prepare_full_pipeline():
    _, files = eprint.unpack(make_tar(tar_files()))
    result = latex.prepare(files, 100000)
    body = result["body"]
    assert "\\ours{} is fast" in body            # \input expanded
    assert "\\newcommand{\\ours}{\\textsc{FastJoin}}" in body   # macro kept
    assert "\\DeclareMathOperator{\\argmax}" in body
    assert "commented" not in body and "unused" not in body
    assert "50\\%" in body and "trailing comment" not in body
    assert "includegraphics" not in body and "tikzpicture" not in body
    assert "\\caption{Speedup.}" in body
    assert "\\bibliography" not in body and "usepackage" not in body
    assert body.index("Method") < body.index("Proofs")  # appendix last
    assert result["bibliography"] == BBL                 # raw, unmodified
    assert result["truncated"] is False


def test_prepare_inline_bibliography():
    doc = ("\\documentclass{a}\\begin{document}\nText.\n"
           "\\begin{thebibliography}{9}\\bibitem{a} A.\\end{thebibliography}\n\\end{document}")
    result = latex.prepare({"paper.tex": doc}, 100000)
    assert "thebibliography" not in result["body"]
    assert result["bibliography"].startswith("\\begin{thebibliography}")


def test_prepare_without_main_concatenates():
    result = latex.prepare({"b.tex": "\\section{B}", "a.tex": "\\section{A}"}, 1000)
    assert result["body"].index("A") < result["body"].index("B")


def test_budget_drops_appendix_before_main():
    body = "\\section{Main}\n" + "m" * 50 + "\n\\appendix\n" + "a" * 100
    text, truncated = latex.apply_budget("", body, 80)
    assert "m" * 50 in text and truncated
    text, truncated = latex.apply_budget("", body, 30)
    assert len(text) == 30 and truncated
    text, truncated = latex.apply_budget("", body, 10000)
    assert "a" * 100 in text and not truncated


def test_bibliography_selection():
    assert latex.pick_bibliography({"x/main.bbl": "M", "other.bbl": "O"}, "x/main.tex", "") == "M"
    assert latex.pick_bibliography({"only.bbl": "O"}, "main.tex", "") == "O"
    assert latex.pick_bibliography({}, "main.tex", "no bib") is None


# --- cli ------------------------------------------------------------------

def test_fetch_latex(atom):
    http = FakeHttp({"export.arxiv.org": atom(), "/e-print/": make_tar(tar_files())})
    paper = cli.fetch("https://arxiv.org/pdf/2401.12345v2", 100000, http=http)
    assert paper["source"] == "latex"
    assert paper["abs_url"] == "https://arxiv.org/abs/2401.12345"
    assert paper["category_tags"] == ["arxiv_cs_DB", "arxiv_physics_soc_ph"]
    assert paper["bibliography"] == BBL
    assert len(http.requested) == 2


def test_fetch_pdf_only(atom):
    http = FakeHttp({"export.arxiv.org": atom(), "/e-print/": make_pdf("Quantum results")})
    paper = cli.fetch("2401.12345", 100000, http=http)
    assert paper["source"] == "pdf"
    assert "Quantum results" in paper["body"]
    assert paper["bibliography"] is None


def test_fetch_falls_back_to_pdf_when_latex_is_empty(atom):
    http = FakeHttp({"export.arxiv.org": atom(),
                     "/e-print/": make_tar({"main.tex": "\\documentclass{a}\\begin{document}\\end{document}"}),
                     "/pdf/": make_pdf("Fallback text")})
    paper = cli.fetch("2401.12345", 100000, http=http)
    assert paper["source"] == "pdf" and "Fallback text" in paper["body"]


def test_main_exit_codes(atom, monkeypatch, capsys):
    assert cli.main(["fetch", "https://example.com/x"]) == 2
    monkeypatch.setattr(cli, "Http", lambda: FakeHttp({"export.arxiv.org": Transient("down")}))
    assert cli.main(["fetch", "2401.12345"]) == 1
    monkeypatch.setattr(cli, "Http", lambda: FakeHttp({"export.arxiv.org": atom(),
                                                       "/e-print/": make_tar(tar_files())}))
    assert cli.main(["fetch", "2401.12345"]) == 0
    out = json.loads(capsys.readouterr().out)
    assert out["id"] == "2401.12345" and out["title"] == "A Fast Join Algorithm"


def test_pdf_text_rejects_garbage():
    with pytest.raises(InvalidInput):
        cli.pdf_text(b"%PDF-1.4 garbage")
