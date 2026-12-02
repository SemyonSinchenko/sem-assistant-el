## 1. Python CLI `sem-arxiv`

- [x] 1.1 Create `app/python/sem-arxiv/` (`pyproject.toml`, console script `sem-arxiv`, dependency `pypdf`, stdlib otherwise). Verify: `uv run sem-arxiv --help`
- [x] 1.2 Id parsing and canonicalization (new + old style, `abs|pdf|html|e-print|src`, version and `.pdf` suffix). Verify: pytest table covering the spec scenarios
- [x] 1.3 Metadata from the arXiv Atom API with abstract-page fallback (title, authors, abstract, primary + all categories, DOI); HTTP layer injectable for tests; exit codes 1/2 per spec. Verify: pytest with inline Atom/HTML fixtures, no network
- [x] 1.4 E-print download with size limit, magic-byte detection, in-memory reading (regular `.tex`/`.bbl` members only, normalized names, 200 MB / 5000-member caps, nothing written to disk). Verify: pytest fixtures built in memory: tar.gz, tar, single gz, PDF, plain TeX, `../evil.tex`, absolute path, symlink, oversized
- [x] 1.5 Main-file detection, recursive `\input`/`\include`, comment stripping before everything else, preamble macro retention, graphics/picture/bibliography removal, fallback to concatenation. Verify: pytest on multi-file fixture incl. `\%` and `%` at line end
- [x] 1.6 Budget: main text → appendices, `truncated` flag. Verify: pytest with small `--max-chars`
- [x] 1.7 Bibliography extraction (`.bbl` by stem, single `.bbl`, inline `thebibliography`), `.bbl` bytes preserved. Verify: pytest equality against fixture
- [x] 1.8 PDF path via `pypdf` for PDF-only, unrecognized or empty sources. Verify: pytest with a generated one-page PDF
- [x] 1.9 3 s pause between requests, User-Agent with optional `SEM_ARXIV_CONTACT`. Verify: pytest with a fake clock
- [x] 1.10 Manual smoke run against arxiv.org: 1706.03762 (LaTeX, API 403 → abstract page) and hep-th/9711200 (plain TeX)

## 2. Elisp `sem-arxiv.el`

- [x] 2.1 Module skeleton (header, `lexical-binding`, `provide`), `sem-arxiv-url-p`, canonical URL. Verify: ERT in `app/elisp/tests/sem-arxiv-test.el`
- [x] 2.2 Async runner (`make-process`, JSON parse, exit-code → result kind) with FIFO queue: one process at a time, ≥ 3 s between starts, slot released when the CLI exits, deadline starts at process start. Verify: ERT with controlled clock and a local fake CLI script
- [x] 2.3 Mocks in `sem-mock.el`: `sem-mock-arxiv-paper` / `sem-mock-arxiv-fetch-async` / `sem-mock-arxiv-reset`
- [x] 2.4 Paper prompt in `sem-arxiv.el` (metadata + body, sections per design, umbrella links, OUTPUT_LANGUAGE). Verify: ERT end-to-end asserts prompt content and that the bibliography is not sent
- [x] 2.5 Finalize function: title, ROAM_REFS, filetags, Source line, properties, `* References` with `REFS: raw` and escaped `#+begin_export latex`. Verify: ERT incl. lossless round trip via `org-element` and no References when bibliography is nil
- [x] 2.6 `sem-arxiv-process` (URL, CALLBACK) wired through the shared `sem-url-capture--request-node` with FINALIZE-FN; all paths in `condition-case`, callback exactly once. Verify: ERT end-to-end with mocks, file written under a temp notes root
- [x] 2.7 `ARXIV_MAX_CHARS` read at call time (default 200000), horizontal whitespace collapse without re-truncation. Verify: ERT
- [x] 2.8 Register in `init.el` load order. Verify: full suite

## 3. Integration into url-capture and router

- [x] 3.1 `sem-url-capture--validate-and-save`: optional FINALIZE-FN per spec; LLM request/validate/save extracted into `sem-url-capture--request-node`. Verify: existing url-capture tests unchanged + ERT for finalize error
- [x] 3.2 `sem-url-capture-process`: dispatch to `sem-arxiv-process` when `sem-arxiv-url-p`. Verify: ERT that the trafilatura fetch is not called for arXiv URLs
- [x] 3.3 Router: `sem-router--is-link-headline` accepts `arxiv` tag; `:arxiv:` + non-arXiv URL → DLQ; `invalid-input` failure kind handled like `security-malformed`. Verify: ERT in `sem-arxiv-test.el`
- [x] 3.4 Privacy: node path is under the notes root; CLI writes no files. Verify: ERT + pytest

## 4. Container, UI, docs

- [x] 4.1 `Dockerfile.emacs`: copy `app/python/sem-arxiv` + `uv tool install`, build-time `--help` check. Verify: operator builds the image (`make rollout`)
- [x] 4.2 org-ui: `arxiv` template in `DEFAULT_CONFIG.templates` and `public/config.json`, `paper` icon. Verify: `tsc -b` and `vitest run` in `org-ui/`
- [x] 4.3 `AGENTS.md`: module list, `arxiv` as valid log MODULE; README: `:arxiv:` usage, `ARXIV_MAX_CHARS`, `SEM_ARXIV_CONTACT`; compose and `.env.example` variables; `make test-python`
- [ ] 4.4 Follow-up (not in this change): org-roam-ladybug option to drop `#+begin_export` blocks from `body`

## 5. Verification sweep

- [x] 5.1 `sh dev/elisplint.sh` on all touched elisp files — no unmatched delimiters
- [x] 5.2 Full suite `eask test ert app/elisp/tests/sem-test-runner.el` passes
- [x] 5.3 pytest for `app/python/sem-arxiv` passes
- [x] 5.4 `openspec validate add-arxiv-capture --type change` passes
