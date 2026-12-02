"""Turn a set of LaTeX sources into an LLM-ready body and a raw bibliography.

Order matters: comments are stripped first, so a commented-out \\input or
bibliography is never expanded or extracted.
"""

import posixpath
import re

MAX_INPUT_DEPTH = 10
MAIN_NAMES = ("main.tex", "ms.tex", "paper.tex", "article.tex")

INPUT_RE = re.compile(r"\\(?:input|include|subfile)\s*\{([^}]*)\}|\\input\s+([^\s{}\\]+)")
MACRO_START_RE = re.compile(
    r"^[ \t]*\\(?:newcommand|renewcommand|providecommand|DeclareMathOperator|"
    r"DeclareRobustCommand|newenvironment|renewenvironment|def|let)(?![a-zA-Z])",
    re.M,
)
THEBIB_RE = re.compile(r"\\begin\{thebibliography\}.*?\\end\{thebibliography\}", re.S)
BIB_COMMAND_RE = re.compile(
    r"\\(?:bibliography|bibliographystyle|addbibresource)\s*\{[^}]*\}|\\printbibliography(?:\[[^\]]*\])?"
)
DROP_ENVS = ("tikzpicture", "pgfpicture", "axis", "forest")
GRAPHICS_RE = re.compile(r"\\includegraphics\*?\s*(?:\[[^\]]*\])?\s*\{[^}]*\}")
APPENDIX_RE = re.compile(r"\\appendix(?![a-zA-Z])|\\begin\{appendices\}")


def strip_comments(text):
    """Remove %-comments (not \\%) and lines that held only a comment."""
    out = []
    for line in text.split("\n"):
        cut = None
        backslashes = 0
        for i, ch in enumerate(line):
            if ch == "\\":
                backslashes += 1
                continue
            if ch == "%" and backslashes % 2 == 0:
                cut = i
                break
            backslashes = 0
        if cut is None:
            out.append(line)
        elif line[:cut].strip():
            out.append(line[:cut].rstrip())
    return "\n".join(out)


def find_main(files):
    """Name of the main .tex file among FILES, or None."""
    tex = {n: t for n, t in files.items() if n.lower().endswith(".tex")}
    full = [n for n, t in tex.items() if "\\documentclass" in t and "\\begin{document}" in t]
    if not full:
        full = [n for n, t in tex.items() if "\\begin{document}" in t]
    if not full:
        return None
    for preferred in MAIN_NAMES:
        for name in full:
            if posixpath.basename(name).lower() == preferred:
                return name
    return max(full, key=lambda n: (len(tex[n]), n))


def _resolve(target, base_dir, files):
    target = target.strip().strip('"')
    candidates = [target] if target.lower().endswith(".tex") else [target + ".tex", target]
    for cand in candidates:
        for root in (base_dir, ""):
            name = posixpath.normpath(posixpath.join(root, cand))
            if name in files:
                return name
    return None


def expand_inputs(name, files, depth=0, seen=None):
    """Text of NAME with \\input / \\include recursively inlined."""
    seen = set() if seen is None else seen
    seen.add(name)
    base_dir = posixpath.dirname(name)

    def replace(match):
        target = match.group(1) or match.group(2)
        resolved = _resolve(target, base_dir, files)
        if resolved is None or resolved in seen or depth >= MAX_INPUT_DEPTH:
            return ""
        return expand_inputs(resolved, files, depth + 1, seen)

    return INPUT_RE.sub(replace, files[name])


def _balanced_end(text, start):
    """End of a definition starting at START: first newline at brace depth 0."""
    depth = 0
    seen_brace = False
    i = start
    while i < len(text):
        ch = text[i]
        if ch == "\\":
            i += 2
            continue
        if ch == "{":
            depth += 1
            seen_brace = True
        elif ch == "}":
            depth -= 1
        elif ch == "\n" and depth <= 0 and (seen_brace or i > start):
            return i
        i += 1
    return len(text)


def extract_macros(preamble):
    """Macro and environment definitions from PREAMBLE, one per line."""
    macros = []
    pos = 0
    while True:
        match = MACRO_START_RE.search(preamble, pos)
        if not match:
            break
        end = _balanced_end(preamble, match.start())
        macros.append(preamble[match.start():end].strip())
        pos = end
    return "\n".join(macros)


def _drop_env(text, env):
    pattern = re.compile(rf"\\begin\{{{re.escape(env)}\*?\}}.*?\\end\{{{re.escape(env)}\*?\}}", re.S)
    return pattern.sub("", text)


def clean_body(body):
    """Remove graphics, picture environments and bibliography commands."""
    for env in DROP_ENVS:
        body = _drop_env(body, env)
    body = GRAPHICS_RE.sub("", body)
    body = THEBIB_RE.sub("", body)
    body = BIB_COMMAND_RE.sub("", body)
    return re.sub(r"\n{3,}", "\n\n", body).strip()


def split_document(text):
    """Return (preamble, body) of a full document; body excludes \\end{document}."""
    begin = text.find("\\begin{document}")
    if begin < 0:
        return "", text
    body = text[begin + len("\\begin{document}"):]
    end = body.find("\\end{document}")
    return text[:begin], body if end < 0 else body[:end]


def apply_budget(macros, body, max_chars):
    """Main text first, appendices only while the budget lasts.

    Returns (text, truncated).
    """
    match = APPENDIX_RE.search(body)
    main, appendix = (body[:match.start()], body[match.start():]) if match else (body, "")
    head = (macros + "\n\n") if macros else ""
    text = head + main.strip()
    truncated = False
    if len(text) > max_chars:
        return text[:max_chars], True
    if appendix:
        room = max_chars - len(text) - 2
        if room >= len(appendix):
            text += "\n\n" + appendix.strip()
        else:
            truncated = True
            if room > 0:
                text += "\n\n" + appendix[:room]
    return text, truncated


def pick_bibliography(bbls, main_name, expanded):
    """Raw bibliography: the main file's .bbl, the only .bbl, or inline thebibliography.

    BBLS maps .bbl names to their unmodified text.
    """
    if main_name:
        stem = posixpath.splitext(main_name)[0] + ".bbl"
        if stem in bbls:
            return bbls[stem]
    if len(bbls) == 1:
        return next(iter(bbls.values()))
    if bbls:
        return max(bbls.values(), key=len)
    inline = THEBIB_RE.search(expanded)
    return inline.group(0) if inline else None


def prepare(files, max_chars):
    """Return {"body", "bibliography", "truncated"} or None when no usable text."""
    raw_bbls = {n: t for n, t in files.items() if n.lower().endswith(".bbl")}
    stripped = {n: strip_comments(t) for n, t in files.items() if n.lower().endswith(".tex")}
    main = find_main(stripped)
    if main:
        expanded = expand_inputs(main, stripped)
    else:
        expanded = "\n\n".join(stripped[n] for n in sorted(stripped))
    preamble, body = split_document(expanded)
    bibliography = pick_bibliography(raw_bbls, main, expanded)
    body = clean_body(body)
    if not body.strip():
        return None
    text, truncated = apply_budget(extract_macros(preamble), body, max_chars)
    return {"body": text, "bibliography": bibliography, "truncated": truncated}
