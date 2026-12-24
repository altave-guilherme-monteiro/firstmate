#!/usr/bin/env python3
from __future__ import annotations

import argparse
import re
import sys
from collections import Counter
from collections.abc import Iterator
from pathlib import Path

ACCEPTED = Path("bin") / "fm-tenant-git-audit.accepted"
NAMES_ONLY = frozenset(
    {
        "cat-file",
        "check-ref-format",
        "config",
        "for-each-ref",
        "ls-tree",
        "log",
        "merge-base",
        "reflog",
        "remote",
        "rev-list",
        "rev-parse",
        "show-ref",
        "symbolic-ref",
        "version",
        "worktree",
        "--version",
    }
)
GITHUB_NAMES_ONLY = frozenset({"api", "auth status", "pr checks", "pr list", "pr view", "repo view", "--version"})
OPTIONS_WITH_A_VALUE = frozenset({"-C", "-c", "--git-dir", "--work-tree", "--namespace"})
LEAD = (
    r"(?:^|[;&|(){}`!]|\$\(|\b(?:then|do|else|if|elif|while|until)\s|\b(?:env|command|exec|nohup|timeout|xargs)\b"
    r"[^;&|()]*?\s|\b[A-Za-z_]\w*=(?:\"[^\"]*\"|'[^']*'|[^\s\"';]*)\s|-c\s+['\"])\s*"
)
SHELL_CALL = re.compile(LEAD + r"(git|gh|gh-axi|treehouse|no-mistakes)(?=\s|$)")
PYTHON_CALL = re.compile(r"""[\[(]\s*["'](git|gh)["']\s*,(.*)""")
PYTHON_WORD = re.compile(r""""([^"]*)"|'([^']*)'|([*\w][\w().\[\]]*)""")
NOT_A_COMMAND = re.compile(r"^(?:\d?>|\||&|;|\]|then$|#)")
OVERRIDE = re.compile(
    r"--ignore-submodules=(?:none|untracked|dirty)|\bsubmodule\b[^;|]*\b(?:foreach|update)\b|\benv\s+-i\b"
    r"|\bunset\b[^;&|]*\bGIT_CONFIG_(?:COUNT|PARAMETERS)\b|\bGIT_CONFIG_SYSTEM GIT_CONFIG_NOSYSTEM GIT_CONFIG_COUNT\b"
    r"|\bGIT_CONFIG_COUNT=|--local-env-vars"
)
STARTS_IN_A_COPY = re.compile(
    r"\bcd\s+(?:--\s+)?\"\$\{?\w*(?:WT|wt|worktree|copy|COPY|child_home|home_path)\w*\}?[^\"]*\"(?!.*\bpwd\b)"
)


def joined_lines(text: str) -> Iterator[tuple[int, str]]:
    start, parts = 0, []
    for number, line in enumerate(text.splitlines(), 1):
        start = start or number
        if line.endswith("\\"):
            parts.append(line[:-1])
            continue
        yield start, " ".join([*parts, line])
        start, parts = 0, []


def subcommand(words: list[str]) -> list[str]:
    remaining = [word.strip("\"'();") for word in words]
    while remaining and remaining[0].startswith("-") and remaining[0] != "--version":
        remaining = remaining[2 if remaining[0] in OPTIONS_WITH_A_VALUE else 1 :]
    return remaining


def is_names_only(tool: str, words: list[str]) -> bool:
    command = subcommand(words)
    if not command:
        return False
    if tool == "git":
        return command[0] in NAMES_ONLY and not {"--filters", "--textconv", "--patch", "-p"} & set(command)
    if tool in {"gh", "gh-axi"}:
        return bool({command[0], " ".join(command[:2])} & GITHUB_NAMES_ONLY)
    return False


def shell_calls(line: str) -> Iterator[tuple[str, list[str]]]:
    for match in SHELL_CALL.finditer(line):
        words = line[match.end() :].split()
        looked_up = re.search(r"\bcommand\s+-v\s+$", line[: match.start(1)])
        if words and not looked_up and not NOT_A_COMMAND.match(words[0]):
            yield match.group(1), words


def python_calls(line: str) -> Iterator[tuple[str, list[str]]]:
    for match in PYTHON_CALL.finditer(line):
        yield match.group(1), [first or second or third for first, second, third in PYTHON_WORD.findall(match.group(2))]


def calls(path: Path) -> Iterator[tuple[int, str, bool]]:
    python = path.suffix == ".py"
    for number, line in joined_lines(path.read_text(encoding="utf-8", errors="replace")):
        if line.lstrip().startswith("#"):
            continue
        found = [*python_calls(line), *([] if python else shell_calls(line))]
        removes = bool(OVERRIDE.search(line))
        starts = not python and bool(STARTS_IN_A_COPY.search(line))
        if found or removes or starts:
            names_only = not removes and not starts and all(is_names_only(tool, words) for tool, words in found)
            yield number, " ".join(line.split()), names_only


def main() -> int:
    parser = argparse.ArgumentParser(prog="fm-tenant-git-audit.py")
    parser.add_argument("--root", required=True, type=Path)
    parser.add_argument("--list", action="store_true")
    options = parser.parse_args()
    listed = options.root / ACCEPTED
    accepted = Counter(listed.read_text(encoding="utf-8").splitlines() if listed.is_file() else [])
    refused = 0
    for path in sorted((options.root / "bin").rglob("*")):
        if path.suffix not in {".sh", ".py"} or not path.is_file():
            continue
        relative = path.relative_to(options.root)
        for number, text, names_only in calls(path):
            entry = f"{path.relative_to(options.root / 'bin')}|{text}"
            if names_only:
                result = "safe: reads names only"
            elif accepted[entry] > 0:
                accepted[entry] -= 1
                result = "accepted line"
            else:
                result = "not accepted"
                refused += 1
                print(f"{relative}:{number}: not on the accepted list: {entry}", file=sys.stderr)
            if options.list:
                print(f"| {relative} | {number} | {result} |")
    return 1 if refused else 0


if __name__ == "__main__":
    sys.exit(main())
