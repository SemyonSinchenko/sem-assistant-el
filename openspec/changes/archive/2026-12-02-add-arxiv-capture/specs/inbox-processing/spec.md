## MODIFIED Requirements

### Requirement: :link: tagged headlines routed to url-capture
The system SHALL detect headlines tagged with `:link:` or `:arxiv:`. These headlines SHALL be routed to `sem-url-capture-process` instead of the task LLM pipeline. The URL SHALL be extracted from the bare headline title text. An `:arxiv:` headline whose URL is not recognized by `sem-arxiv-url-p` SHALL be sent to the Dead Letter Queue without dispatch and without consuming retry budget.

#### Scenario: :link: headline routed to url-capture
- **WHEN** a headline has the tag `:link:` (e.g. `* https://example.com :link:`)
- **THEN** `sem-router.el` calls `sem-url-capture-process` with the URL

#### Scenario: URL extracted from headline title
- **WHEN** processing a `:link:` headline
- **THEN** the URL is extracted directly from the headline title string

#### Scenario: :arxiv: headline routed to url-capture
- **WHEN** a headline is `* https://arxiv.org/abs/2401.12345 :arxiv:`
- **THEN** `sem-router.el` calls `sem-url-capture-process` with the URL

#### Scenario: :arxiv: headline with a non-arXiv URL
- **WHEN** a headline is `* https://example.com/paper :arxiv:`
- **THEN** the headline is written to the Dead Letter Queue, marked processed, and `sem-url-capture-process` is not called
