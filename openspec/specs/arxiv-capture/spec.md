# arxiv-capture Specification

## Purpose
This capability turns arXiv links from the inbox (`:arxiv:`, `:link:` or a bare URL) into `:paper:` org-roam nodes built from the paper's LaTeX source via the `sem-arxiv` CLI, with deterministic metadata, `arxiv_<category>` tags and the raw bibliography kept for later processing.

## Requirements

### Requirement: arXiv URLs and ids are recognized and canonicalized
The system SHALL recognize arXiv references in the forms
`https?://(www.|export.)?arxiv.org/(abs|pdf|html|e-print)/<id>[vN][.pdf]` for
both new-style ids (`YYMM.NNNN` / `YYMM.NNNNN`) and old-style ids
(`archive[.SUBJ]/YYMMNNN`). The canonical reference SHALL be
`https://arxiv.org/abs/<id>` without a version suffix.

#### Scenario: New-style PDF URL with version
- **WHEN** the URL is `https://arxiv.org/pdf/2401.12345v2`
- **THEN** the id is `2401.12345` and the canonical URL is `https://arxiv.org/abs/2401.12345`

#### Scenario: Old-style id
- **WHEN** the URL is `http://arxiv.org/abs/hep-th/9901001v1`
- **THEN** the id is `hep-th/9901001` and the canonical URL is `https://arxiv.org/abs/hep-th/9901001`

#### Scenario: Non-arXiv URL
- **WHEN** the URL is `https://example.com/paper.pdf`
- **THEN** `sem-arxiv-url-p` returns nil

### Requirement: sem-arxiv CLI fetches metadata and prepared text
The system SHALL install a `sem-arxiv` CLI in the Emacs container via
`uv tool install`. `sem-arxiv fetch <url-or-id> --max-chars N` SHALL print one
JSON object with keys `id`, `version`, `abs_url`, `title`, `authors`,
`abstract`, `primary_category`, `categories`, `category_tags`, `doi`, `source`,
`body`, `bibliography`, `truncated`. It SHALL exit 0 on success, 2 on invalid
input or a paper that does not exist, and 1 on transient failures.

#### Scenario: LaTeX tarball
- **WHEN** the e-print is a gzipped tar with a main `.tex` using `\input` and a `.bbl`
- **THEN** `source` is `latex`, `body` contains the expanded text without comments, figures or bibliography, and `bibliography` equals the raw `.bbl` content

#### Scenario: Single gzipped tex
- **WHEN** the e-print is a single gzipped `.tex` file with an inline `thebibliography`
- **THEN** `body` excludes the bibliography and `bibliography` contains the raw `thebibliography` block

#### Scenario: PDF-only submission
- **WHEN** the e-print bytes start with `%PDF`
- **THEN** `source` is `pdf`, `body` is the extracted text, and `bibliography` is null

#### Scenario: Body exceeds the budget
- **WHEN** the prepared text is longer than `--max-chars`
- **THEN** `body` starts with the abstract, appendices are dropped before main text is cut, and `truncated` is true

#### Scenario: Transient network error
- **WHEN** the arXiv API or e-print request fails with a network error, 5xx or 429
- **THEN** the CLI exits 1

### Requirement: Metadata and source fallbacks
Metadata SHALL come from the arXiv API and fall back to the `citation_*` meta
tags of `https://arxiv.org/abs/<id>` when the API call fails. Plain TeX
sources SHALL be treated as LaTeX. An unrecognized or unusable e-print SHALL
fall back to the text of `https://arxiv.org/pdf/<id>`.

#### Scenario: API blocked
- **WHEN** the arXiv API answers HTTP 403
- **THEN** metadata is read from the abstract page and the fetch succeeds

#### Scenario: Plain TeX source
- **WHEN** the e-print is a gzipped plain TeX file without `\documentclass`
- **THEN** `source` is `latex` and `body` contains the TeX text

#### Scenario: Unrecognized e-print
- **WHEN** the e-print is neither TeX, tar nor PDF
- **THEN** the body is extracted from the PDF and `source` is `pdf`

### Requirement: Untrusted archives are read in memory
The CLI SHALL read e-prints entirely in memory and SHALL NOT write any file.
It SHALL read only regular `.tex` and `.bbl` tar members whose normalized name
stays inside the archive root, and SHALL enforce download (50 MB) and unpacked
(200 MB) size limits.

#### Scenario: Path traversal and link members
- **WHEN** the tar contains `../evil.tex`, an absolute path, or a symlink
- **THEN** those members are ignored and no file is created on disk

#### Scenario: Oversized archive
- **WHEN** the unpacked size exceeds 200 MB
- **THEN** the e-print is rejected and the CLI falls back to the PDF

### Requirement: arXiv requests respect rate limits
The system SHALL run at most one `sem-arxiv` process at a time with at least
3 seconds between process starts, and the CLI SHALL wait at least 3 seconds
between its own arXiv requests. A capture's timeout budget SHALL start when its
process starts.

#### Scenario: Two arXiv captures in one batch
- **WHEN** two arXiv headlines are dispatched in the same batch
- **THEN** the second `sem-arxiv` process starts after the first one exits and at least 3 seconds after the first one started

### Requirement: Paper node format
The saved node SHALL have `#+title:` equal to the arXiv title,
`#+ROAM_REFS:` equal to the canonical abs URL, `#+filetags:` equal to `paper`
plus one `arxiv_<category>` tag per arXiv category (primary first; `.` and `-`
replaced by `_`), and properties `ARXIV_ID`, `ARXIV_PRIMARY`, `AUTHORS` and,
when known, `DOI`. These fields SHALL be set by code, overriding LLM output.
The first line of `* Summary` SHALL be `Source: [[<abs_url>][<abs_url>]]`.

#### Scenario: Categories become tags
- **WHEN** a paper has primary category `cs.DB` and cross-list `physics.soc-ph`
- **THEN** the node has `#+filetags: :paper:arxiv_cs_DB:arxiv_physics_soc_ph:`

#### Scenario: LLM writes a different title or tags
- **WHEN** the LLM output contains `#+title: Short name` and `#+filetags: :article:`
- **THEN** the saved node has the arXiv title and the deterministic filetags

### Requirement: Raw bibliography preserved in a References section
When `bibliography` is non-null, the node SHALL end with a `* References`
heading with property `REFS: raw`, followed by the bibliography inside
`#+begin_export latex` / `#+end_export`, escaped with
`org-escape-code-in-string`. The bibliography SHALL NOT be sent to the LLM and
SHALL NOT pass through `sem-security`.

#### Scenario: Lossless round trip
- **WHEN** the bibliography contains lines starting with `*` or `#+`
- **THEN** the saved file parses as a single export block and `org-unescape-code-in-string` of its contents equals the original bibliography

#### Scenario: No bibliography
- **WHEN** `bibliography` is null
- **THEN** no `* References` heading is written

### Requirement: arXiv capture failures map to router failure kinds
`sem-arxiv-process` SHALL report CLI timeouts as `timeout`, LLM 429 as
`rate-limited`, CLI exit 2 as `invalid-input`, and CLI exit 1 without a
failure kind (generic retry). The router SHALL
treat `invalid-input` like `security-malformed`: DLQ without consuming retry
budget.

#### Scenario: Paper not found
- **WHEN** the CLI exits 2 for `https://arxiv.org/abs/9999.99999`
- **THEN** the headline goes to DLQ and is marked processed

### Requirement: Paper capture data stays in its privacy zone
Paper nodes SHALL be written only to the public `org-files/` directory, and the
CLI SHALL not write files anywhere.

#### Scenario: Node location
- **WHEN** a paper capture succeeds
- **THEN** the node file is under the notes root (`org-files/`)

#### Scenario: No CLI files
- **WHEN** the CLI processes an e-print
- **THEN** no file is created on disk

### Requirement: org-ui arXiv capture template
org-ui's default configuration and `org-ui/public/config.json` SHALL include a
capture template with id `arxiv`, label `arXiv`, tag `arxiv`, title
`firstLine`.

#### Scenario: NEW menu entry
- **WHEN** the operator opens the NEW menu in org-ui
- **THEN** an `arXiv` entry is shown and saving it appends `* <url> :arxiv:` to `inbox-mobile.org`
