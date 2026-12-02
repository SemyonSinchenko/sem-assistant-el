## 1. Python CLI `sem-arxiv`

- [ ] 1.1 Create `app/python/sem-arxiv/` (`pyproject.toml`, console script `sem-arxiv`, dependency `pypdf`, stdlib otherwise). Verify: `uv tool install ./app/python/sem-arxiv && sem-arxiv --help`
- [ ] 1.2 Id parsing and canonicalization (new + old style, `abs|pdf|html|e-print`, version and `.pdf` suffix). Verify: pytest table covering the spec scenarios
- [ ] 1.3 Metadata from the arXiv Atom API (title, authors, abstract, primary + all categories, DOI); HTTP layer injectable for tests; exit codes 1/2 per spec. Verify: pytest with recorded XML fixtures, no network
- [ ] 1.4 E-print download with size limit, magic-byte detection, safe unpacking (`filter='data'`, `.tex`/`.bbl` only, 200 MB cap, `mkdtemp` + cleanup in `finally`). Verify: pytest fixtures built in tmp: tar.gz, single gz, PDF, `../evil.tex`, absolute path, symlink, oversized
- [ ] 1.5 Main-file detection, recursive `\input`/`\include`, comment stripping before everything else, preamble macro retention, figure/bibliography removal, fallback to concatenation. Verify: pytest on multi-file fixture incl. `\%` and `%` at line end
- [ ] 1.6 Budget: abstract → main text → appendices, `truncated` flag. Verify: pytest with small `--max-chars`
- [ ] 1.7 Bibliography extraction (`.bbl` by stem, single `.bbl`, inline `thebibliography`), raw bytes preserved. Verify: pytest equality against fixture
- [ ] 1.8 PDF-only path via `pypdf`. Verify: pytest with a generated one-page PDF
- [ ] 1.9 3 s pause between requests, User-Agent with `SEM_ARXIV_CONTACT`. Verify: pytest with a fake clock

## 2. Elisp `sem-arxiv.el`

- [ ] 2.1 Module skeleton (header, `lexical-binding`, `provide`), `sem-arxiv-url-p`, tag normalization `arxiv_<cat>`. Verify: ERT in `app/elisp/tests/sem-arxiv-test.el`
- [ ] 2.2 Async runner (`make-process`, JSON parse, exit-code → failure-kind) with FIFO queue: one process at a time, ≥ 3 s between starts, deadline starts at process start. Verify: ERT with a stubbed `make-process`, no real timers waited on
- [ ] 2.3 Mocks in `sem-mock.el`: `sem-mock-arxiv-success` / `sem-mock-arxiv-failure` / `sem-mock-arxiv-reset`, mirroring trafilatura mocks
- [ ] 2.4 Paper prompt in `sem-prompts.el` (metadata + body, sections per design, umbrella links, OUTPUT_LANGUAGE). Verify: ERT in `sem-prompts-test.el`
- [ ] 2.5 Finalize function: title, ROAM_REFS, filetags, properties, `* References` with `REFS: raw` and escaped `#+begin_export latex`. Verify: ERT incl. lossless round trip for lines starting with `*` and `#+`, and no References when bibliography is nil
- [ ] 2.6 `sem-arxiv-process` (URL, CALLBACK) wired through `sem-llm-request` and `validate-and-save` with FINALIZE-FN; whole body in `condition-case`. Verify: ERT end-to-end with mocks, file written under a temp notes root
- [ ] 2.7 `ARXIV_MAX_CHARS` read at call time (default 200000), whitespace collapse without re-truncation. Verify: ERT
- [ ] 2.8 Register in `init.el` load order. Verify: `sem-init-test.el` in the full suite

## 3. Integration into url-capture and router

- [ ] 3.1 `sem-url-capture--validate-and-save`: optional FINALIZE-FN per spec. Verify: existing url-capture tests unchanged + new ERT for finalize/raise
- [ ] 3.2 `sem-url-capture-process`: dispatch to `sem-arxiv-process` when `sem-arxiv-url-p`. Verify: ERT that trafilatura mock is not called for arXiv URLs
- [ ] 3.3 Router: `sem-router--is-link-headline` accepts `arxiv` tag; `:arxiv:` + non-arXiv URL → DLQ; `invalid-input` failure kind handled like `security-malformed`. Verify: ERT in `sem-router-test.el` incl. barrier resolved exactly once
- [ ] 3.4 Privacy test: node path is under `org-files/`; CLI temp dir does not start with `/data/`. Verify: ERT + pytest

## 4. Container, UI, docs

- [ ] 4.1 `Dockerfile.emacs`: `COPY app/python/sem-arxiv` + `uv tool install`. Verify: operator builds the image
- [ ] 4.2 org-ui: `arxiv` template in `DEFAULT_CONFIG.templates`, icon in `Icons.tsx`. Verify: `npm test` and `npm run build` in `org-ui/`
- [ ] 4.3 `AGENTS.md`: module list, `arxiv` as valid log MODULE; README: `:arxiv:` usage, `ARXIV_MAX_CHARS`, `SEM_ARXIV_CONTACT`
- [ ] 4.4 Follow-up issue (not in this change): org-roam-ladybug option to drop `#+begin_export` blocks from `body`

## 5. Verification sweep

- [ ] 5.1 `sh dev/elisplint.sh` on all touched elisp files — no unmatched delimiters
- [ ] 5.2 Full suite `eask test ert app/elisp/tests/sem-test-runner.el` passes
- [ ] 5.3 pytest for `app/python/sem-arxiv` passes
- [ ] 5.4 `openspec validate add-arxiv-capture --type change` passes
