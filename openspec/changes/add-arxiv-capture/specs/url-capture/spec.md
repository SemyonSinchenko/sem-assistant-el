## ADDED Requirements

### Requirement: arXiv URLs dispatched to the arXiv pipeline
`sem-url-capture-process` SHALL call `sem-arxiv-process` with the same URL and
callback when `sem-arxiv-url-p` matches the URL, regardless of whether the
headline was tagged `:link:`, `:arxiv:`, or untagged. trafilatura SHALL NOT be
invoked for arXiv URLs.

#### Scenario: arXiv link under :link:
- **WHEN** `sem-url-capture-process` is called with `https://arxiv.org/pdf/2401.12345v2`
- **THEN** `sem-arxiv-process` is called and trafilatura is not run

#### Scenario: Non-arXiv link unchanged
- **WHEN** `sem-url-capture-process` is called with `https://example.com/post`
- **THEN** the existing trafilatura pipeline runs

### Requirement: validate-and-save accepts a finalize function
`sem-url-capture--validate-and-save` SHALL accept an optional FINALIZE-FN. When
provided, it SHALL be called with the validated, sensitive-block-restored node
text and its return value SHALL be written instead. Validation SHALL run on the
text before FINALIZE-FN. Without FINALIZE-FN, behavior SHALL be unchanged.

#### Scenario: Finalize output is written
- **WHEN** FINALIZE-FN appends a `* References` section
- **THEN** the saved file contains that section and validation was performed on the text without it

#### Scenario: Finalize function signals
- **WHEN** FINALIZE-FN signals an error
- **THEN** no file is written and the failure is logged and reported through the callback
