#!/usr/bin/env python3
"""Validate the active handbook without importing app code or writing files."""

import re
import sys
from pathlib import Path
from urllib.parse import unquote, urlsplit

ROOT = Path(__file__).resolve().parents[4]
SKILLS = ROOT / ".agents" / "skills"
EXPECTED = {
    "screenquicksplit-architecture",
    "screenquicksplit-context",
    "screenquicksplit-development",
    "screenquicksplit-macos",
}
HISTORICAL = {
    "dell-firmware-analysis",
    "dell-monitor-controls",
    "dellquicksplit-context",
    "display-diagnostics-and-recovery",
    "implementation-and-validation",
    "macos-display-internals",
    "native-output-attachment",
    "research_notes",
}
INLINE_LINK = re.compile(r"!?\[[^\]\n]*\]\(\s*(<[^>]+>|[^\s)]+)(?:\s+[^)]*)?\)")
REFERENCE_LINK = re.compile(r"^\s{0,3}\[[^\]]+\]:\s*(<[^>]+>|\S+)", re.MULTILINE)


def without_fences(text: str) -> str:
    """Keep line numbers stable while ignoring Markdown fenced code examples."""
    result = []
    fence = ""
    for line in text.splitlines():
        marker = re.match(r"^\s{0,3}(`{3,}|~{3,})", line)
        if marker and not fence:
            fence = marker.group(1)
            result.append("")
        elif fence:
            if marker and marker.group(1)[0] == fence[0] and len(marker.group(1)) >= len(fence):
                fence = ""
            result.append("")
        else:
            result.append(line)
    return "\n".join(result)


def heading_ids(text: str) -> set[str]:
    result = set()
    counts: dict[str, int] = {}
    for line in without_fences(text).splitlines():
        match = re.match(r"^#{1,6}\s+(.+?)\s*#*\s*$", line)
        if not match:
            continue
        heading = re.sub(r"\[([^\]]+)\]\([^)]*\)", r"\1", match.group(1))
        slug = re.sub(r"[^\w\- ]", "", heading.lower()).replace(" ", "-")
        suffix = counts.get(slug, 0)
        counts[slug] = suffix + 1
        result.add(f"{slug}-{suffix}" if suffix else slug)
    return result


def validate() -> list[str]:
    errors = []
    actual = {path.name for path in SKILLS.iterdir() if path.is_dir()}
    if actual != EXPECTED:
        errors.append(f"skill directories: expected {sorted(EXPECTED)}, found {sorted(actual)}")

    agents = ROOT / "AGENTS.md"
    if agents.is_file():
        instructions = agents.read_text(encoding="utf-8")
        for name in sorted(EXPECTED):
            if f".agents/skills/{name}/SKILL.md" not in instructions:
                errors.append(f"AGENTS.md: missing skill route {name}")

    for name in sorted(EXPECTED):
        path = SKILLS / name / "SKILL.md"
        if not path.is_file():
            errors.append(f"missing skill: {path.relative_to(ROOT)}")
            continue
        text = path.read_text(encoding="utf-8")
        frontmatter = re.match(r"\A---\n(.*?)\n---\n", text, re.DOTALL)
        if not frontmatter:
            errors.append(f"{name}: missing YAML frontmatter")
            continue
        fields = {}
        for line in frontmatter.group(1).splitlines():
            key, separator, value = line.partition(":")
            if separator:
                fields[key.strip()] = value.strip().strip("\"'")
        if fields.get("name") != name or not fields.get("description"):
            errors.append(f"{name}: frontmatter requires matching name and nonempty description")

    documents = [ROOT / "AGENTS.md", *sorted(SKILLS.rglob("*.md"))]
    for document in documents:
        if not document.is_file():
            errors.append(f"missing document: {document.relative_to(ROOT)}")
            continue
        content = without_fences(document.read_text(encoding="utf-8"))
        for pattern in (INLINE_LINK, REFERENCE_LINK):
            for match in pattern.finditer(content):
                target = match.group(1).strip("<>")
                line = content.count("\n", 0, match.start()) + 1
                label = f"{document.relative_to(ROOT)}:{line}"
                parsed = urlsplit(target)
                if parsed.scheme or parsed.netloc:
                    continue
                relative = unquote(parsed.path)
                if HISTORICAL.intersection(Path(relative).parts):
                    errors.append(f"{label}: historical active link: {target}")
                    continue
                resolved = (document.parent / relative).resolve() if relative else document
                if not resolved.is_relative_to(ROOT):
                    errors.append(f"{label}: local link escapes repository: {target}")
                elif not resolved.exists():
                    errors.append(f"{label}: missing local target: {target}")
                elif parsed.fragment and resolved.suffix == ".md":
                    anchors = heading_ids(resolved.read_text(encoding="utf-8"))
                    if unquote(parsed.fragment) not in anchors:
                        errors.append(f"{label}: missing heading: {target}")
    return errors


def main() -> int:
    errors = validate()
    if errors:
        for error in errors:
            print(error, file=sys.stderr)
        return 1
    references = sum(1 for path in SKILLS.glob("*/references/**/*.md") if path.is_file())
    print(f"Handbook valid: {len(EXPECTED)} skills, {references} references; local links checked.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
