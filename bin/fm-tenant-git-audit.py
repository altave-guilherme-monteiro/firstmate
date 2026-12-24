#!/usr/bin/env python3
from __future__ import annotations

import argparse
import re
import sys
from collections.abc import Iterator
from dataclasses import dataclass
from pathlib import Path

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
SOURCE_LINE = re.compile(r"""(?:^|[;&|{]|\bthen\b)\s*(?:\.|source)\s+[^\n;]*?(fm-[\w-]+\.sh)""", re.MULTILINE)
GUARD_CALL = re.compile(r"^\s*fm_tenant_guard_home\s", re.MULTILINE)
GUARD_LIBRARY = "fm-wake-lib.sh"


@dataclass(frozen=True)
class Call:
    line: int
    text: str
    names_only: bool = False
    override: bool = False


SESSION = "runs only in a session, where the limit is the protection"
OWN_CODE = "reads only this repository, which no session writes"
ALLOWED: dict[str, tuple[int, str]] = {
    "bin/fm-agy-trust.sh": (1, "clears Git variables before calls that read names only"),
    "bin/fm-bearings-snapshot.sh": (2, "gh reads a pull request list by repository name; one line is a message"),
    "bin/fm-claude-trust.sh": (1, "clears Git variables before calls that read names only"),
    "bin/fm-commit-check.sh": (1, SESSION),
    "bin/fm-config-inherit-lib.sh": (1, "check-ignore in a lead home; a repository inside it is refused by git()"),
    "bin/fm-context-claims.py": (1, "started by bin/fm-context.sh, which loads the guard"),
    "bin/fm-doc-audience-check.sh": (1, OWN_CODE),
    "bin/fm-git-strip-ai-trailers.sh": (6, "writes and runs the hooks of a session"),
    "bin/fm-graphify-setup.sh": (6, SESSION),
    "bin/fm-inventory.sh": (3, OWN_CODE),
    "bin/fm-lint.sh": (3, OWN_CODE),
    "bin/fm-live-lab.sh": (9, "builds its own scratch repositories"),
    "bin/fm-on.sh": (1, OWN_CODE),
    "bin/fm-proof.sh": (5, SESSION),
    "bin/fm-remote-doctor.sh": (3, "lists of tool names"),
    "bin/fm-remote-entrypoint.sh": (1, "the program that it starts loads the guard itself"),
    "bin/fm-remote-job-worker.sh": (1, "the program that it starts loads the guard itself"),
    "bin/fm-role-lib.sh": (1, "a message"),
    "bin/fm-skill-gate.sh": (3, SESSION),
    "bin/fm-spawn.sh": (4, "the start environment of a session, and one message"),
    "bin/fm-t3code-codex-env.sh": (4, "started by bin/fm-spawn.sh and bin/fm-teardown.sh, which load the guard"),
    "bin/fm-teardown.sh": (2, "lead project copies; git() refuses these calls in a repository that a session made"),
    "bin/fm-tenant-git-audit.py": (1, "the pattern of this audit"),
    "bin/fm-tenant-lib.sh": (2, "the settings of the guard"),
    "bin/fm-tenant-limit.py": (1, "guarded_command gives its own safe settings"),
    "bin/fm-test-isolation-proof.sh": (1, "test tool on its own scratch repositories"),
    "bin/fm-test-linux.sh": (5, "test tool on its own scratch repositories"),
    "bin/fm-test-run.sh": (4, "test tool on this repository"),
    "bin/fm-tool-update-check.sh": (1, "a message"),
    "bin/fm-worker-account-lib.sh": (1, "starts an account probe that runs no Git"),
}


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


def calls(path: Path) -> Iterator[Call]:
    finder = python_calls if path.suffix == ".py" else shell_calls
    for number, line in joined_lines(path.read_text(encoding="utf-8", errors="replace")):
        if line.lstrip().startswith("#"):
            continue
        found = [*finder(line), *(python_calls(line) if finder is shell_calls else ())]
        for tool, words in found:
            yield Call(number, line.strip(), names_only=is_names_only(tool, words))
        for _ in OVERRIDE.finditer(line):
            yield Call(number, line.strip(), override=True)


def guarded_files(files: dict[str, str]) -> set[str]:
    sources = {name: set(SOURCE_LINE.findall(text)) for name, text in files.items()}
    guarded = {name for name, text in files.items() if GUARD_CALL.search(text)} | {GUARD_LIBRARY}
    while True:
        added = {name for name, loaded in sources.items() if loaded & guarded}
        for name in files:
            users = {user for user, loaded in sources.items() if name in loaded and user != name}
            if name.endswith("-lib.sh") and users and users <= guarded:
                added.add(name)
        if added <= guarded:
            return guarded
        guarded |= added


def scripts(root: Path) -> dict[str, Path]:
    found = sorted(path for path in (root / "bin").rglob("*") if path.is_file() and path.suffix in {".sh", ".py"})
    return {path.name: path for path in found}


def verdict(call: Call, guarded: bool) -> str:
    if call.override:
        return "overrides the guard"
    if call.names_only:
        return "safe: reads names only"
    return "safe: the guard is loaded" if guarded else "no guard"


def main() -> int:
    parser = argparse.ArgumentParser(prog="fm-tenant-git-audit.py")
    parser.add_argument("--root", required=True, type=Path)
    parser.add_argument("--list", action="store_true")
    options = parser.parse_args()
    found = scripts(options.root)
    guarded = guarded_files({name: path.read_text(encoding="utf-8", errors="replace") for name, path in found.items()})
    refused = 0
    for name, path in found.items():
        relative = path.relative_to(options.root)
        judged = [(call, verdict(call, name in guarded)) for call in calls(path)]
        if options.list:
            for call, word in judged:
                print(f"| {relative} | {call.line} | {word} |")
        unsafe = [(call, word) for call, word in judged if not word.startswith("safe")]
        allowed = ALLOWED.get(str(relative), (0, ""))[0]
        if len(unsafe) <= allowed:
            continue
        refused += 1
        for call, word in unsafe:
            print(f"{relative}:{call.line}: {word}: {call.text[:160]}", file=sys.stderr)
    return 1 if refused else 0


if __name__ == "__main__":
    sys.exit(main())
