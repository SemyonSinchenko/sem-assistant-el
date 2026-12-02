## Context

`:link:` headlines go through `sem-url-capture-process`: async trafilatura
fetch → `sem-url-capture--sanitize-text` (flatten + truncate to
`sem-url-capture-max-chars`) → umbrella-node lookup → `sem-llm-request` →
`sem-url-capture--validate-and-save` (ROAM_REFS / Source contract, atomic
write into `org-files/`). The router owns retry, DLQ and batch-barrier
accounting through the completion callback's `:failure-kind`
(`timeout`, `rate-limited`, `security-malformed`).

arXiv exposes:
- metadata: `export.arxiv.org/api/query?id_list=<id>` (Atom XML: title,
  authors, abstract, `arxiv:primary_category`, `category` terms, `arxiv:doi`);
- source: `arxiv.org/e-print/<id>` — a gzipped tar, a single gzipped `.tex`,
  or a PDF for PDF-only submissions;
- terms of use: at most one request every 3 seconds, single connection,
  identifying User-Agent.

The graph is also consumed by org-roam-ladybug, whose `Node` schema exposes
`tags` (including filetags) and `refs` but not property drawers, and whose
`body` strips drawers and `#+` keywords only.

## Goals / Non-Goals

**Goals:**
- Any arXiv paper (old `hep-th/9901001` and new `2401.12345v2` ids) becomes a
  `:paper:` org-roam node built from its LaTeX source.
- Categories are queryable as tags; canonical `ROAM_REFS` enables later
  citation reflinks.
- The raw bibliography is preserved losslessly for an offline pass.
- Reuse the router's retry/DLQ/barrier machinery unchanged.

**Non-Goals:**
- Bibliography parsing, citation links, category hub nodes.
- Non-arXiv PDFs; LLM-native PDF input.
- Changes to org-roam-ladybug (follow-up noted below).

## Decisions

1. **Dispatch inside url-capture, not a new router branch.**
   `sem-router--is-link-headline` also accepts the `arxiv` tag;
   `sem-url-capture-process` calls `sem-arxiv-process` when
   `sem-arxiv-url-p` matches. Auto-routing of arXiv links and all existing
   retry/DLQ/barrier behavior come for free. The router only adds one guard:
   an `:arxiv:` headline whose URL is not an arXiv URL goes straight to DLQ
   (non-retryable `invalid-input`, handled like `security-malformed`).
   Alternative rejected: a separate router branch would duplicate ~80 lines
   of callback/retry logic.

2. **All fetching and preprocessing in a Python CLI (`sem-arxiv`).** Installed
   like trafilatura (`uv tool install` from `app/python/sem-arxiv`). Stdlib
   `tarfile`, XML and HTTP; the only third-party dependency is `pypdf` (pure
   Python, works on Alpine/musl, no `apk add poppler`). Archives are read in
   memory (`tarfile` over `BytesIO`, `extractfile` per member), so nothing is
   ever written to disk and traversal/links cannot reach the filesystem.
   Metadata: arXiv API, falling back to the abstract page's `citation_*` meta
   tags; during implementation export.arxiv.org returned HTTP 403 for every
   User-Agent from a hosting IP while arxiv.org served the same paper.
   Contract:
   - `sem-arxiv fetch <url-or-id> --max-chars N` → stdout: one JSON object
     `{id, version, abs_url, title, authors[], abstract, primary_category,
     categories[], doi, source: "latex"|"pdf", body, bibliography,
     truncated}` (`bibliography` is `null` when absent);
   - exit 0 success; exit 2 invalid input (not an arXiv id/URL) or paper not
     found — non-retryable; exit 1 transient failure (network, 5xx, 429) —
     retryable; diagnostic message on stderr.
   - `category_tags` (`arxiv_<cat>`, `.`/`-` → `_`) is computed by the CLI so
     the tag rule lives in one place.

3. **LaTeX preparation (Python).**
   - Format detection by magic bytes (`1f8b` gzip, then `ustar` at offset 257
     for tar; `%PDF`), never by HTTP headers. A non-tar text with many TeX
     control sequences is plain TeX (1990s harvmac papers have no
     `\documentclass`). Anything else, or an over-limit archive, falls back
     to `arxiv.org/pdf/<id>`.
   - Limits: download ≤ 50 MB, unpacked total ≤ 200 MB, ≤ 5000 members, only
     regular `*.tex` / `*.bbl` members read.
   - Main file: the `.tex` containing both `\documentclass` and
     `\begin{document}`; on ties prefer `main.tex` / `ms.tex`, then the
     largest. `\input{}` / `\include{}` expanded recursively (depth ≤ 10,
     paths confined to the unpack dir).
   - Cleaning order: strip comments (`%` to EOL, not `\%`) **first**; keep
     `\newcommand` / `\renewcommand` / `\def` / `\DeclareMathOperator` from
     the preamble and drop the rest; drop `\includegraphics` and picture
     environments (`tikzpicture`, `pgfpicture`, `axis`, `forest`) but keep
     figure captions and tables (results live there); drop the bibliography
     (`thebibliography` env, `\bibliography{}`, `\printbibliography`).
   - Budget: abstract, then main text up to `\appendix`, then appendices while
     the `--max-chars` budget remains; `truncated` reports a cut.
   - Bibliography: the `.bbl` matching the main file stem (else the only
     `.bbl`), else the inline `thebibliography` block; raw, unmodified.
   - PDF-only: `pypdf` text of all pages, then the same budget; `bibliography`
     is `null`.
   - Politeness: 3 s pause between the API and e-print requests, User-Agent
     `sem-assistant/<version> (mailto from env SEM_ARXIV_CONTACT)`.

4. **Cross-item rate limiting in elisp.** The queue slot is released when the
   CLI exits, not after the LLM call: only arXiv requests need spacing. One batch can dispatch several arXiv
   captures at once. `sem-arxiv.el` keeps a FIFO queue and runs at most one
   `sem-arxiv` process at a time, with ≥ 3 s between process starts. A
   capture's 5-minute deadline starts when its process starts, so queue wait
   does not consume it.

5. **Length limit.** Env `ARXIV_MAX_CHARS`, read at call time, default
   `200000`, passed as `--max-chars`. The elisp side collapses whitespace but
   does not truncate again (bypasses `sem-url-capture-max-chars`).

6. **Deterministic node fields; the LLM writes only prose.** Prompts live in
   `sem-arxiv.el`, like the url-capture prompt in `sem-url-capture.el`; the LLM
   call, validation and atomic save are shared through
   `sem-url-capture--request-node`. The LLM gets
   metadata + body and returns the node in the url-capture format with
   sections `* Summary` (first line `Source: [[<abs_url>][<abs_url>]]`),
   `* Contributions`, `* Method`, `* Results`, `* Limitations`, `* Notes`
   (umbrella links as today). A finalize function then, before the atomic
   write:
   - sets `#+title:` to the arXiv title (whitespace-normalized; no
     LLM compression — paper titles are identifiers);
   - sets `#+ROAM_REFS:` to `abs_url`;
   - replaces `#+filetags:` with `:paper:` + `arxiv_<cat>` for every category,
     where `.` and `-` in the code become `_` (`physics.soc-ph` →
     `arxiv_physics_soc_ph`), order: primary first;
   - adds `ARXIV_ID`, `ARXIV_PRIMARY`, `AUTHORS` (`; `-joined), `DOI` (when
     present) to the top property drawer;
   - appends, when `bibliography` is non-nil:
     ```org
     * References
     :PROPERTIES:
     :REFS:     raw
     :END:
     #+begin_export latex
     <org-escape-code-in-string bibliography>
     #+end_export
     ```
   Properties are for humans and Emacs; ladybug queries rely on tags and refs.
   `validate-and-save` gets an optional FINALIZE-FN applied after validation
   and sensitive-block restoration, so the URL contract check is unchanged
   and the raw bibliography never passes through `sem-security`.

7. **Slug and file path.** Reuse `sem-url-capture--make-slug` on the arXiv
   title and `sem-url-capture--next-node-filepath`.

## Risks / Trade-offs

- [LaTeX that defeats main-file detection or `\input` expansion] → fall back to
  concatenating all `.tex` files in name order; if still empty, use the PDF
  path via `arxiv.org/pdf/<id>`.
- [Raw bibliography inflates the ladybug `body` and adds search noise] →
  follow-up in org-roam-ladybug: option to drop `#+begin_export` blocks from
  `body` (`org-roam-lbug-build--subtract` already supports holes). Out of scope
  here.
- [Custom macros dropped with the preamble] → macro definitions are kept;
  unknown package commands remain as text, which LLMs tolerate.
- [Withdrawn papers or empty source] → exit 2, DLQ with a clear message.
- [Category tags proliferate] → accepted: tags are cheap; hubs can be derived
  later.

## Migration Plan

- Rebuild the image (installs `sem-arxiv`), restart the daemon. No data
  migration; existing `:link:` nodes for arXiv URLs are left as is.
- org-ui: the template is in both `DEFAULT_CONFIG` and the tracked
  `org-ui/public/config.json`; `make rollout` rebuilds the UI.
- Rollback: `git revert`; created paper nodes remain valid org-roam nodes.

## Open Questions

None.
