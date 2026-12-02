"""Error classes; each maps to a CLI exit code."""


class ArxivError(Exception):
    """Base class. EXIT_CODE is what the CLI returns."""

    exit_code = 1


class InvalidInput(ArxivError):
    """Permanent failure: not an arXiv reference, unknown paper, unusable source."""

    exit_code = 2


class Transient(ArxivError):
    """Retryable failure: network error, HTTP 5xx or 429."""

    exit_code = 1
