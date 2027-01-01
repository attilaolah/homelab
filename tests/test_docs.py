"""Tests for documentation wiki structure and links.

SPDX-FileCopyrightText: 2026 Attila Oláh
SPDX-License-Identifier: MIT OR Apache-2.0
"""

import re
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
DOCS = ROOT / "docs"
INDEX = DOCS / "index.md"

LINK_RE = re.compile(r"(?<!\!)\[[^\]]*\]\(([^)\s]+)\)")
FENCE_RE = re.compile(r"^\s*(```|~~~)")
HEADING_RE = re.compile(r"^(#{1,6})\s+(.*?)\s*#*\s*$")


def _slug(heading: str) -> str:
    """Approximate GitHub's heading anchor generation.

    Returns:
        Anchor slug for a Markdown heading.

    """
    text = heading.strip().lower()
    text = re.sub(r"[^\w\- ]", "", text)
    return text.replace(" ", "-")


def _visible_lines(path: Path) -> list[tuple[int, str]]:
    """Return line numbers and text outside fenced code blocks.

    Returns:
        Visible line number and line pairs.

    """
    lines: list[tuple[int, str]] = []
    in_fence = False
    source_lines = path.read_text(encoding="utf-8").splitlines()
    for number, line in enumerate(source_lines, start=1):
        if FENCE_RE.match(line):
            in_fence = not in_fence
            continue
        if not in_fence:
            lines.append((number, line))
    return lines


def _anchors(path: Path) -> set[str]:
    """Collect heading anchors from a Markdown file.

    Returns:
        Anchor slugs present in the file.

    """
    found: set[str] = set()
    counts: dict[str, int] = {}
    for _, line in _visible_lines(path):
        match = HEADING_RE.match(line)
        if not match:
            continue
        base = _slug(match.group(2))
        seen = counts.get(base, 0)
        counts[base] = seen + 1
        found.add(base if seen == 0 else f"{base}-{seen}")
    return found


def _markdown_files() -> list[Path]:
    """Return Markdown files that are part of the docs contract.

    Returns:
        Markdown files to validate.

    """
    files = [ROOT / "README.md", ROOT / "AGENTS.md"]
    files.extend(sorted(DOCS.rglob("*.md")))
    return [path for path in files if path.exists()]


def _link_errors(path: Path) -> list[str]:
    """Validate relative Markdown links and anchors in a file.

    Returns:
        Broken-link and missing-anchor errors.

    """
    errors: list[str] = []
    for number, line in _visible_lines(path):
        for match in LINK_RE.finditer(line):
            target = match.group(1)
            if re.match(r"^[a-z][a-z0-9+.-]*:", target):
                continue
            raw_path, _, fragment = target.partition("#")
            resolved = path if not raw_path else (path.parent / raw_path).resolve()
            location = f"{path.relative_to(ROOT)}:{number}"
            if not resolved.exists():
                errors.append(f"{location}: broken link {target}")
                continue
            if (
                fragment
                and resolved.suffix == ".md"
                and fragment
                not in _anchors(
                    resolved,
                )
            ):
                errors.append(f"{location}: missing anchor {target}")
    return errors


def test_markdown_relative_links_resolve() -> None:
    """Relative Markdown links and anchors resolve."""
    errors: list[str] = []
    for path in _markdown_files():
        errors.extend(_link_errors(path))
    assert not errors, "\n".join(errors)


def test_docs_pages_listed_in_index() -> None:
    """Every docs page is listed from docs/index.md."""
    index_targets: set[Path] = set()
    for _, line in _visible_lines(INDEX):
        for match in LINK_RE.finditer(line):
            target = match.group(1)
            if re.match(r"^[a-z][a-z0-9+.-]*:", target):
                continue
            raw_path, _, _ = target.partition("#")
            if raw_path:
                index_targets.add((INDEX.parent / raw_path).resolve())
    missing = [
        str(page.relative_to(ROOT))
        for page in sorted(DOCS.rglob("*.md"))
        if page != INDEX and page.resolve() not in index_targets
    ]
    assert not missing, "not listed in docs/index.md:\n" + "\n".join(missing)
