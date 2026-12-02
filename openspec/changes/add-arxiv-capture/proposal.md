## Why

The `:link:` pipeline captures web articles through trafilatura, which cannot
read PDFs. Most papers the operator reads are on arXiv, and a link to an arXiv
paper currently produces either a node built from the abstract page only or a
failed capture. arXiv serves the LaTeX source of almost every paper since 1991
(`/e-print/<id>`), which is a better LLM input than PDF text: formulas stay
intact, sections are explicit, and the bibliography can be kept for later
citation linking. Native PDF input to the LLM is rejected as too expensive in
tokens.

## What Changes

- New inbox tag `:arxiv:`; arXiv URLs are also auto-routed to the new flow when
  they arrive as `:link:` or as an untagged URL headline.
- New Python CLI `sem-arxiv` (installed with `uv tool install`, like
  trafilatura) that normalizes the arXiv id, fetches metadata from the arXiv
  API, downloads the e-print, safely unpacks it, prepares the LaTeX body
  (abstract first, main text up to `\appendix`, appendices only if budget
  remains, character limit), extracts the raw bibliography, and falls back to
  `pypdf` text extraction for PDF-only submissions. Metadata falls back to the
  abstract page when the API is unreachable. Output is one JSON object
  on stdout.
- New elisp module `sem-arxiv.el`: runs `sem-arxiv` asynchronously, builds a
  paper-specific prompt, reuses the url-capture umbrella/validation/save path,
  and post-processes the node deterministically:
  - `#+ROAM_REFS: https://arxiv.org/abs/<id>` (canonical, no version);
  - `#+filetags:` = `:paper:` plus one `arxiv_<category>` tag per arXiv
    category (primary and cross-lists);
  - metadata properties (`ARXIV_ID`, `ARXIV_PRIMARY`, `AUTHORS`, `DOI`);
  - `* References` heading with property `REFS: raw` holding the raw
    bibliography in `#+begin_export latex` (comma-escaped).
- `sem-url-capture--validate-and-save` gains an optional finalize function
  applied to the validated node text before it is written.
- org-ui: new `arXiv` capture template (tag `arxiv`) in the NEW menu.
- Dockerfile installs the `sem-arxiv` package.

## Non-goals

- No parsing of the bibliography into links (stored raw for a later offline
  pass).
- No arXiv category hub nodes (categories are tags only; hubs can be generated
  from tags later).
- No non-arXiv PDF support.
- No native PDF input to the LLM.

## Capabilities

### New Capabilities

- `arxiv-capture`: arXiv paper → org-roam `:paper:` node pipeline, the
  `sem-arxiv` CLI contract, node format, and the org-ui capture template.

### Modified Capabilities

- `inbox-processing`: `:arxiv:` headlines and arXiv URLs route to the arXiv
  flow.
- `url-capture`: `sem-url-capture-process` dispatches arXiv URLs to
  `sem-arxiv-process`; validate-and-save accepts a finalize function.

## Impact

- `app/python/sem-arxiv/` — new Python package + pytest tests.
- `app/elisp/sem-arxiv.el` — new module; `app/elisp/sem-prompts.el` — paper
  prompt; `app/elisp/sem-url-capture.el`, `app/elisp/sem-router.el` — dispatch.
- `app/elisp/init.el` — load order; `app/elisp/tests/` — new tests and mocks.
- `Dockerfile.emacs` — install `sem-arxiv`.
- `org-ui/src/config.ts`, `org-ui/src/ui/Icons.tsx` — capture template.
- `AGENTS.md` — module list, `arxiv` as a valid log MODULE.

### Privacy zones (AGENTS.md rule 6)

- Paper nodes are written to `/data/org-roam/org-files/` (**public** roam
  graph), the same zone as `:link:` nodes. Content is public: arXiv metadata,
  an LLM summary of a public paper, and the paper's public bibliography.
- Downloaded e-prints are processed in memory by the CLI; nothing is written
  to disk (**daemon internals**, never under `/data`).
- No new paths under `/data/org-roam`; `sem-git-sync-private-paths` is
  unchanged. Tests assert the node lands under the notes root and the CLI
  creates no files.
