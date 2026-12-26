#!/usr/bin/env python3
from __future__ import annotations

import argparse
import ctypes
import errno
import fcntl
import hashlib
import ipaddress
import itertools
import json
import os
import pwd
import re
import resource
import secrets
import select
import shlex
import shutil
import signal
import socket
import stat
import subprocess
import sys
import termios
import threading
import time
import tty
from collections.abc import Callable, Iterator, Mapping, Sequence
from contextlib import contextmanager, suppress
from dataclasses import dataclass, replace
from enum import Enum
from functools import partial
from pathlib import Path
from typing import IO, BinaryIO, NoReturn

SCRIPT = Path(__file__).resolve()
OBJECT_NAME = re.compile(rb"[0-9a-f]{40}(?:[0-9a-f]{24})?")
REPORT_LINE = re.compile(
    rb"none|(?:other-refs|stash|detached-head|staged|nested)(?:,(?:stash|detached-head|staged|nested))*"
)
EXPORT_LINE_BYTES = 128
COLLECT_BYTES = 1 << 30
COLLECT_MEMORY = 1 << 30
COLLECT_SECONDS = 600
COLLECT_FILES = 200_000
CALL_SECONDS = 600.0
READ_SECONDS = 120.0
CALL_BYTES = 64 << 20
CALL_REFUSED = 128
READ_CALLS = frozenset({"status", "diff"})
RECORD_CALLS = frozenset(
    "rev-parse symbolic-ref show-ref for-each-ref log rev-list merge-base merge-tree ls-tree cat-file "
    "read-tree update-ref config remote worktree branch stash fetch push ls-remote ls-files".split()
)
FIRST_WORDS = {
    "config": frozenset({"--get", "--get-all", "--get-regexp"}),
    "remote": frozenset({"get-url"}),
    "worktree": frozenset({"list"}),
    "stash": frozenset({"list"}),
}
ONLY_FLAGS = {
    "read-tree": frozenset({"-m", "--empty", "--"}),
    "ls-files": frozenset({"--error-unmatch", "--stage", "--cached", "-s", "-c", "-z", "--"}),
}
REFUSED_STARTS = (
    "--no-index",
    "--ignore-submodules", "--ext-diff", "--textconv", "--filters", "--recurse-submodules",
    "--show-toplevel", "--show-prefix", "--show-cdup", "--is-inside-work-tree",
)
TOP_FOLDER_CALL = ("rev-parse", "--show-toplevel")
INSIDE_CALL = ("rev-parse", "--is-inside-work-tree")
STATUS_CALL = ("status", "--porcelain", "--untracked-files=normal", "--ignore-submodules=dirty")
COMMIT_RANGE = re.compile(r"[^-:.][^:]*\.\.\.?[^:]*[^:.]")
STUB_FILE = "limited-copy"
STUB_MODE = 0o555
OPEN_MODE = 0o700
POOL_FOLDER = "fm-tenant"
SAVED_POINTER = "gitfile"
REMOVAL_MARK = "removal-started"
SESSION_LOCK = "session"
SESSION_END_SECONDS = 60.0
SUBMODULE_MODE = "160000 "
MOUNT_ESCAPES = {ord("\\"): "\\134", ord(" "): "\\040", ord("\t"): "\\011", ord("\n"): "\\012"}
OPEN_FOLDERS = "find . -mindepth 1 -path ./.git -prune -o -type d ! -perm -u+rwx -execdir chmod u+rwx {} ;"
REMOVE_ENTRIES = "find . -mindepth 1 -maxdepth 1 ! -name .git -exec rm -rf --one-file-system -- {} +"
ADDED_WORDS = {
    "status": ("--ignore-submodules=dirty",),
    "diff": ("--ignore-submodules=dirty", "--no-ext-diff", "--no-textconv"),
    "log": ("--no-ext-diff", "--no-textconv"),
    "fetch": ("--no-recurse-submodules",),
    "push": ("--no-recurse-submodules",),
}
EXPORT_SCRIPT = """
set -eu
record=$1 copy=$2 branch=$3
g() { git -c core.fsmonitor=false -c core.hooksPath=/dev/null --git-dir="$record" --work-tree="$copy" "$@"; }
if g rev-parse -q --verify "refs/heads/$branch" >/dev/null; then
    tip=$(g rev-parse --verify "refs/heads/$branch^{commit}")
    mine=^refs/heads/$branch
else
    tip=$(printf '%040d' 0) mine=
fi
known=$(g cat-file --batch-check='%(objectname) %(objecttype)' | awk '$2 == "commit" { print "^" $1 }')
outside() { printf '%s\\n' $mine $known | g rev-list -n1 "$@" --stdin; }
words=
[ -z "$(outside --branches --tags)" ] || words="$words,other-refs"
! g rev-parse -q --verify refs/stash >/dev/null || [ -z "$(outside refs/stash)" ] || words="$words,stash"
g symbolic-ref -q HEAD >/dev/null || [ -z "$(outside HEAD)" ] || words="$words,detached-head"
g diff --cached --name-only >/tmp/staged
! g diff --ignore-submodules=all --name-only | grep -Fxq -f /tmp/staged || words="$words,staged"
examine='d=${1%/.git}
n() { git -c core.fsmonitor=false -c core.hooksPath=/dev/null --git-dir="$d/.git" --work-tree="$d" "$@"; }
if s=$(n status --porcelain --untracked-files=normal --ignore-submodules=all) &&
    h=$(n rev-list -n1 --all --not --remotes); then
    [ -z "$s$h" ] || echo unsaved
else
    echo unreadable
fi'
found=$(find "$copy" -mindepth 2 -name .git -prune -exec sh -c "$examine" examine {} \\; 2>/dev/null) || found=unreadable
[ -z "$found" ] || words="$words,nested"
words=${words#,}
printf '%s\\n%s\\n' "$tip" "${words:-none}"
[ -z "$mine" ] || printf '%s\\n' "$tip" $known | g pack-objects -q --revs --stdout
"""
TENANT_PATTERN = re.compile(r"[a-z][a-z0-9-]{0,31}")
ID_PATTERN = re.compile(r"[A-Za-z0-9][A-Za-z0-9._-]*")
SERVER_PATTERN = re.compile(r"[A-Za-z0-9_-]+|https://[A-Za-z0-9.-]+/[A-Za-z0-9._/*-]*")
TOKEN_PATTERN = re.compile(r"[A-Za-z0-9][A-Za-z0-9.:_-]*")
CONNECT_PATTERN = re.compile(r"CONNECT (\[[0-9A-Fa-f:.]+\]|[A-Za-z0-9._-]+):(\d{1,5}) HTTP/1\.[01]")
SUPPORTED_HARNESSES = ("claude",)
SUPPORTED_BACKENDS = ("tmux", "hc")
LIMITED_VARIABLE = "FM_TENANT_LIMITED"
HOST_POLICY_DIR = Path("/etc/claude-code")
POLICY_FILE = HOST_POLICY_DIR / "managed-settings.json"
WALK_FLAGS = getattr(os, "O_PATH", os.O_RDONLY) | os.O_NOFOLLOW
SYSTEM_DIRS = ("/usr", "/bin", "/sbin", "/lib", "/lib32", "/lib64", "/libx32")
SYSTEM_FILES = (
    "/etc/alternatives",
    "/etc/bash.bashrc",
    "/etc/ca-certificates",
    "/etc/group",
    "/etc/hosts",
    "/etc/ld.so.cache",
    "/etc/ld.so.conf",
    "/etc/ld.so.conf.d",
    "/etc/locale.alias",
    "/etc/localtime",
    "/etc/mime.types",
    "/etc/nsswitch.conf",
    "/etc/os-release",
    "/etc/passwd",
    "/etc/pki",
    "/etc/profile",
    "/etc/ssl",
    "/etc/terminfo",
)
PASSED_VARIABLES = (
    "COLORTERM",
    "COMPACT_ADVISER_DISABLE",
    "DISABLE_AUTOUPDATER",
    "FM_TASK_ID",
    "FM_TASK_INBOX",
    "GOTMPDIR",
    "HOME",
    "LANG",
    "LC_ALL",
    "LC_CTYPE",
    "LOGNAME",
    "PATH",
    "SHELL",
    "TERM",
    "TRACEPARENT",
    "TZ",
    "USER",
)
PROXY_VARIABLES = ("HTTPS_PROXY", "HTTP_PROXY", "https_proxy", "http_proxy")
ALLOWED_TOOLS = ("Agent", "Bash", "Edit", "Glob", "Grep", "NotebookEdit", "Read", "Skill", "ToolSearch", "WebFetch", "WebSearch", "Write")
RUNTIME_TOOLS = ("EndConversation",)
DENIED_TOOLS = (
    "mcp__claude-in-chrome",
    "mcp__claude-code-remote",
    "mcp__claude-artifacts",
    "Artifact",
    "ArtifactCheck",
    "ArtifactComments",
    "ArtifactData",
    "CronCreate",
    "CronDelete",
    "CronList",
    "PushNotification",
    "RemoteTrigger",
    "SendMessage",
    "SendToProject",
    "SendToProjectContext",
)
SHIM_DIR = "bin"
SHIM_TEXT = "#!/bin/sh\nexec {python} -I {script} {command} {real} \"$@\"\n"
SHIM_COMMAND = "claude-tools"
TOOLS_OPTION = "--tools"
EVERY_TOOL = "default"
TOOL_SEPARATOR = re.compile(r"[,\s]+")
KEPT_HOOKS_FILE = "kept-hooks.json"
PLAIN_WORD = re.compile(r"[A-Za-z0-9_.,:@%+=/-]+")
INLINE_OPTION = re.compile(r"-[A-Za-z]*c|--(?:command|eval)(?:=.*)?")
ATTACHED_OPTION = re.compile(r"^-[A-Za-z]+(?=/)")
DEVICE_DIRS = ("/dev", "/proc")
VERSION_SUFFIX = re.compile(r"[0-9.-]+$")
RUNNERS = frozenset(
    "sh bash dash zsh ksh ash fish csh tcsh busybox python pypy node nodejs deno bun ruby perl php lua java pwsh "
    "awk gawk mawk nawk sed env timeout nice nohup setsid stdbuf xargs flock ionice chrt taskset sudo time strace "
    "unshare make npm npx uv uvx".split()
)
DENIED_HOSTS = ("bridge.claudeusercontent.com",)
PERMITTED_PORT = 443
INNER_PORT = 3128
INNER_PYTHON = "/usr/bin/python3"
SETSID = "/usr/bin/setsid"
INNER_SOCKET = Path("/run/fm-tenant/relay.sock")
INNER_GIT_CONFIG = INNER_SOCKET.with_name("gitconfig")
GIT_IDENTITY_KEYS = ("user.name", "user.email")
INNER_HOST = "127.0.0.1"
BUFFER_SIZE = 65536
MAX_HEADER = 16384
CONNECT_SECONDS = 20
RELAY_SECONDS = 0.3
EXIT_SECONDS = 5
SIGNAL_CODE_BASE = 128
BUSY_SECONDS = 30
BUSY_EVENTS = "tenant-busy-events"
BUSY_SHIM = r"""line=$*
case "$record:$line" in
  "1:"*" --source claude-hook --event user-prompt-submit" | "1:"*" --source claude-hook --event session-end")
    STATE=$2
    . "$code/bin/fm-session-lock-lib.sh" >/dev/null 2>&1
    . "$code/bin/fm-wake-lib.sh" >/dev/null 2>&1
    path=$("$python" -I -c 'import json, sys; print(json.load(sys.stdin)["transcript_path"])' 2>/dev/null)
    process=unknown
    if identity=$(fm_pid_identity "$(fm_harness_ancestry_pids | head -n 1)"); then
      process=$(printf '%s' "$identity" | cksum)
      process=${process%% *}
    fi
    [ -z "$path" ] || line="$line"$'\t'"$process"$'\t'"$path"
    ;;
esac
printf '%s\n' "$line" >> "$target"
"""
SESSION_EVENTS = ("user-prompt-submit", "session-end")
SESSION_PATTERN = re.compile(r"(/[^\x00\t\n]*)/projects/[^\x00\t\n/]+/[^\x00\t\n/]+\.jsonl")
PROCESS_PATTERN = re.compile(r"[0-9]+|unknown")
SESSION_LIST_MAX_BYTES = 262144
SESSION_LIST_MAX_LINES = 1000
PR_SET_CHILD_SUBREAPER = 36
END_SECONDS = 10
END_PAUSE_SECONDS = 0.01
DRAIN_SECONDS = 1
POLL_SECONDS = 0.2
TENANT_LIMIT = "tenant limit"
WRITES_LIMIT = "system limit"
FRESH_DIRS = (Path("/tmp"), Path("/run"))
TERMINAL_PREFIXES = ("TMUX", "HC_", "ZELLIJ")
TERMINAL_VARIABLES = ("STY", "SSH_AUTH_SOCK")
CACHE_VARIABLES = ("XDG_CACHE_HOME", "GOCACHE", "npm_config_cache", "UV_CACHE_DIR")
ACCOUNT_SHARED = "projects"
ACCOUNT_PRIVATE = ("shell-snapshots", "session-env")
ACCOUNT_FILES = (".claude.json", ".credentials.json")
READ_ONLY_RECORDS = ("brief.md", "launch-brief.md", "contract.json")
STORE_LINE = re.compile(r"path(\.[a-z]+)?=/")


class TenantError(Exception):
    pass


class Access(Enum):
    READ = "--ro-bind-fd"
    WRITE = "--bind-fd"


class FileAction(Enum):
    READ = "read"
    WRITE = "write"
    FOLDER = "folder"
    REMOVE = "remove"


@dataclass(frozen=True)
class Tenant:
    name: str
    read: tuple[Path, ...] = ()
    write: tuple[Path, ...] = ()
    tool: tuple[Path, ...] = ()
    servers: tuple[str, ...] = ()
    scrum_master: str = ""

    @property
    def private(self) -> tuple[Path, ...]:
        return self.read + self.write


@dataclass(frozen=True)
class Mount:
    source: Path
    target: Path
    access: Access


@dataclass(frozen=True)
class Task:
    identifier: str
    kind: str
    state: Path
    data: Path
    worktree: Path
    code: Path
    scratch: Path
    launch_dir: Path
    visible: tuple[Path, ...]


def refused_link(path: Path, link: Path) -> TenantError:
    return TenantError(
        f"{path}: {link} is a symbolic link, and a tenant start does not support links. "
        f"Use the real path, or put the file or folder itself at {link}."
    )


def open_without_links(path: Path, leaf_flags: int = WALK_FLAGS) -> int:
    descriptor = os.open(path.anchor, WALK_FLAGS)
    walked = Path(path.anchor)
    for position, name in enumerate(path.parts[1:], start=2):
        parent, walked = descriptor, walked / name
        try:
            descriptor = os.open(name, leaf_flags if position == len(path.parts) else WALK_FLAGS, dir_fd=parent)
        finally:
            os.close(parent)
        if stat.S_ISLNK(os.fstat(descriptor).st_mode):
            os.close(descriptor)
            raise refused_link(path, walked)
    return descriptor


def open_folder(path: Path) -> int:
    descriptor = os.open(path.anchor, WALK_FLAGS)
    walked = Path(path.anchor)
    for name in path.parts[1:]:
        parent, walked = descriptor, walked / name
        try:
            with suppress(FileExistsError):
                os.mkdir(name, dir_fd=parent)
            descriptor = os.open(name, WALK_FLAGS, dir_fd=parent)
        finally:
            os.close(parent)
        if not stat.S_ISDIR(os.fstat(descriptor).st_mode):
            os.close(descriptor)
            raise refused_link(path, walked)
    return descriptor


def make_folder(path: Path) -> None:
    os.close(open_folder(path))


def open_file(path: Path) -> int:
    try:
        descriptor = open_without_links(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK | os.O_CLOEXEC)
    except OSError as error:
        if error.errno == errno.ELOOP:
            raise refused_link(path, path) from None
        raise
    if not stat.S_ISREG(os.fstat(descriptor).st_mode):
        os.close(descriptor)
        raise TenantError(f"{path} is not a file")
    return descriptor


def replace_file(path: Path, source: BinaryIO, times: tuple[int, int] | None = None) -> None:
    fresh = f".{path.name[:100]}.{secrets.token_hex(8)}"
    parent = open_folder(path.parent)
    try:
        descriptor = os.open(fresh, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_CLOEXEC, 0o600, dir_fd=parent)
        try:
            with open(descriptor, "wb") as stream:
                shutil.copyfileobj(source, stream)
                stream.flush()
                if times:
                    os.utime(stream.fileno(), ns=times)
            os.rename(fresh, path.name, src_dir_fd=parent, dst_dir_fd=parent)
        except BaseException:
            os.unlink(fresh, dir_fd=parent)
            raise
    finally:
        os.close(parent)


def remove_file(path: Path) -> None:
    with suppress(FileNotFoundError):
        parent = open_without_links(path.parent)
        try:
            os.unlink(path.name, dir_fd=parent)
        finally:
            os.close(parent)


def snapshot_file(path: Path, folder: Path) -> None:
    snapshot = folder / hashlib.sha256(os.fsencode(path.parent)).hexdigest()[:16] / path.name
    print(snapshot)
    try:
        with open(open_file(path), "rb") as source:
            found = os.fstat(source.fileno())
            replace_file(snapshot, source, (found.st_atime_ns, found.st_mtime_ns))
    except (OSError, TenantError) as error:
        remove_file(snapshot)
        if not isinstance(error, FileNotFoundError):
            raise


def remove_links(folder: Path) -> None:
    for _, folders, files, descriptor in os.fwalk(folder, follow_symlinks=False):
        for name in (*folders, *files):
            if stat.S_ISLNK(os.stat(name, dir_fd=descriptor, follow_symlinks=False).st_mode):
                os.unlink(name, dir_fd=descriptor)


def refuse_links(path: Path) -> None:
    with suppress(FileNotFoundError):
        os.close(open_without_links(path))


def identity(found: os.stat_result) -> str:
    return f"{found.st_dev}:{found.st_ino}"


def refuse_swapped(mounted: Sequence[str]) -> None:
    for entry in mounted:
        device, inode, target = entry.split(":", 2)
        if identity(os.lstat(target)) != f"{device}:{inode}":
            raise TenantError(f"{target} changed during the start, so the start is stopped. Start the task again.")


def parse_path(value: str, where: str) -> Path:
    path = Path(value)
    if not path.is_absolute() or os.path.normpath(value) != value:
        raise TenantError(f"{where}: the path must be absolute and normal: {value}")
    if not path.exists():
        raise TenantError(f"{where}: the path does not exist: {value}")
    if path.resolve() != path:
        raise TenantError(f"{where}: the path has a symbolic link: {value}. Use the real path.")
    return path


def add_setting(tenant: Tenant, key: str, value: str, where: str) -> Tenant:
    if key == "read":
        return replace(tenant, read=(*tenant.read, parse_path(value, where)))
    if key == "write":
        return replace(tenant, write=(*tenant.write, parse_path(value, where)))
    if key == "tool":
        return replace(tenant, tool=(*tenant.tool, parse_path(value, where)))
    if key == "mcp" and SERVER_PATTERN.fullmatch(value):
        return replace(tenant, servers=(*tenant.servers, value))
    if key == "scrum_master" and not tenant.scrum_master and ID_PATTERN.fullmatch(value):
        return replace(tenant, scrum_master=value)
    raise TenantError(f"{where}: unknown or invalid setting: {key}={value}")


def parse_tenants(text: str, source: str) -> dict[str, Tenant]:
    tenants: dict[str, Tenant] = {}
    current = ""
    for number, raw in enumerate(text.splitlines(), start=1):
        line, where = raw.strip(), f"{source}:{number}"
        if not line or line.startswith("#"):
            continue
        if line.startswith("[") and line.endswith("]"):
            current = line[1:-1]
            if not TENANT_PATTERN.fullmatch(current) or current in tenants:
                raise TenantError(f"{where}: invalid or repeated tenant: {line}")
            tenants = {**tenants, current: Tenant(current)}
            continue
        key, separator, value = line.partition("=")
        if not current or not separator:
            raise TenantError(f"{where}: expected [tenant] or key=value")
        tenants = {**tenants, current: add_setting(tenants[current], key, value, where)}
    if not tenants:
        raise TenantError(f"{source}: no tenant is configured")
    return tenants


def related(first: Path, second: Path) -> bool:
    return first.is_relative_to(second) or second.is_relative_to(first)


def home_directory() -> Path:
    return Path(pwd.getpwuid(os.getuid()).pw_dir).resolve()


def refuse_overlap(paths: Sequence[Path], other: Tenant, owner: str) -> None:
    for path in paths:
        for private in other.private:
            if related(path, private):
                raise TenantError(f"{owner}: {path} overlaps a private path of tenant {other.name}")


def validate_tenants(tenants: Mapping[str, Tenant]) -> None:
    home = home_directory()
    masters = [tenant.scrum_master for tenant in tenants.values() if tenant.scrum_master]
    if len(masters) != len(set(masters)):
        raise TenantError("one scrum_master is configured for two tenants")
    for tenant in tenants.values():
        granted = tenant.private + tenant.tool
        for path in granted:
            if home.is_relative_to(path):
                raise TenantError(f"tenant {tenant.name}: {path} contains the home folder")
        for other in tenants.values():
            if other.name != tenant.name:
                refuse_overlap(granted, other, f"tenant {tenant.name}")


def refuse_writable_store(tenants: Mapping[str, Tenant], setting: Path) -> None:
    if not setting.is_file():
        return
    lines = setting.read_text(encoding="utf-8").splitlines()
    stores = [Path(line.split("=", 1)[1]).resolve() for line in lines if STORE_LINE.match(line)]
    for tenant in tenants.values():
        for path in tenant.write:
            if any(related(path, store) for store in stores):
                raise TenantError(f"tenant {tenant.name}: the context store {path} must be on a read= line")


def refuse_writable_repository(tenant: Tenant) -> None:
    for path in tenant.write:
        if os.path.lexists(path / ".git"):
            raise TenantError(f"tenant {tenant.name}: {path} is a Git repository, so it must be on a read= line")


def load_tenants(config: Path) -> dict[str, Tenant]:
    try:
        with open(open_without_links(config.absolute(), os.O_RDONLY | os.O_NOFOLLOW), encoding="utf-8") as stream:
            tenants = parse_tenants(stream.read(), str(config))
    except (OSError, UnicodeDecodeError) as error:
        raise TenantError(f"cannot read {config}: {error}") from error
    validate_tenants(tenants)
    refuse_writable_store(tenants, config.with_name("context-store"))
    return tenants


def select_tenant(tenants: Mapping[str, Tenant], kind: str, identifier: str, requested: str, recorded: str) -> str:
    known = ", ".join(sorted(tenants))
    if kind == "secondmate":
        owned = next((t.name for t in tenants.values() if t.scrum_master == identifier), "")
        if recorded and recorded != owned:
            raise TenantError(f"{identifier} is recorded with tenant {recorded}, but the configuration gives '{owned}'")
        if requested and requested != owned:
            raise TenantError(f"--tenant {requested} does not agree with scrum_master={identifier}")
        return owned
    if requested and recorded and requested != recorded:
        raise TenantError(f"the task is recorded with tenant {recorded}; --tenant cannot change it")
    selected = recorded or requested
    if not selected:
        raise TenantError(f"config/tenants is present, so --tenant is necessary ({known})")
    if selected not in tenants:
        raise TenantError(f"unknown tenant: {selected} (known: {known})")
    return selected


def find_bwrap() -> str:
    found = shutil.which("bwrap")
    if not found:
        raise TenantError("this host has no bwrap program, so it cannot apply the limit")
    return found


def probe_host() -> None:
    bwrap = find_bwrap()
    root = os.open("/", WALK_FLAGS)
    command = [bwrap, "--unshare-all", "--ro-bind", "/", "/", Access.READ.value, str(root), "/tmp"]
    command += ["--dev", "/dev", "--proc", "/proc", "true"]
    try:
        result = subprocess.run(command, capture_output=True, text=True, timeout=CONNECT_SECONDS, check=False, pass_fds=(root,))
    finally:
        os.close(root)
    if result.returncode != 0:
        raise TenantError(f"this host cannot apply the tenant limit: {result.stderr.strip()}")
    for program in (INNER_PYTHON, SETSID):
        if not Path(program).exists():
            raise TenantError(f"this host has no {program}, so it cannot apply the tenant limit")
    if HOST_POLICY_DIR.exists():
        raise TenantError(f"{HOST_POLICY_DIR} exists; the limit cannot combine it with its own tool policy")


def covered(path: Path, roots: Sequence[Path]) -> bool:
    return any(path.is_relative_to(root) for root in roots)


def validate_account(tenant: Tenant, account: str) -> None:
    if not account:
        raise TenantError(f"tenant {tenant.name}: the session needs an account folder of its own, not the default folder")
    refuse_links(Path(account).absolute())
    if not covered(Path(account).resolve(), tenant.write):
        raise TenantError(f"tenant {tenant.name}: the account folder {account} is on no write= line")


def validate_program(tenant: Tenant, name: str) -> None:
    found = shutil.which(name)
    if not found:
        raise TenantError(f"the program {name} is not found")
    visible = tuple(Path(entry) for entry in SYSTEM_DIRS) + tenant.tool + tenant.private
    for path in (Path(found), Path(found).resolve()):
        if not covered(path, visible):
            raise TenantError(f"tenant {tenant.name}: {path} is on no tool= line")


def validate_launch(tenant: Tenant, harness: str, backend: str, raw: bool, account: str) -> None:
    if raw:
        raise TenantError("a raw launch command cannot have a tenant limit")
    if harness not in SUPPORTED_HARNESSES:
        raise TenantError(f"the worker runtime {harness} has no proven tenant limit")
    if backend not in SUPPORTED_BACKENDS:
        raise TenantError(f"the terminal backend {backend} has no proven tenant limit")
    refuse_writable_repository(tenant)
    validate_account(tenant, account)
    validate_program(tenant, harness)
    probe_host()


def git_path(worktree: Path, name: str) -> Path:
    command = ["git", "-C", str(worktree), "rev-parse", "--path-format=absolute", name]
    environment = {key: value for key, value in os.environ.items() if not key.startswith("GIT_")}
    result = subprocess.run(command, capture_output=True, text=True, check=False, env=environment)
    if result.returncode != 0:
        raise TenantError(f"cannot find the Git data of {worktree}: {result.stderr.strip()}")
    return Path(result.stdout.strip())


def guarded_command(git_dir: Path, *arguments: str) -> list[str]:
    settings = ("core.fsmonitor=false", "core.hooksPath=/dev/null", "core.bigFileThreshold=1m", "core.packedGitLimit=256m")
    options = [word for setting in settings for word in ("-c", setting)]
    return ["git", *options, "--git-dir", str(git_dir), *arguments]


def guarded_environment(extra: Mapping[str, str]) -> dict[str, str]:
    return {key: value for key, value in os.environ.items() if not key.startswith("GIT_")} | dict(extra)


def limit_memory() -> None:
    resource.setrlimit(resource.RLIMIT_AS, (COLLECT_MEMORY, COLLECT_MEMORY))


def git_output(git_dir: Path, *arguments: str, extra: Mapping[str, str] | None = None) -> str:
    result = subprocess.run(
        guarded_command(git_dir, *arguments),
        capture_output=True,
        text=True,
        check=False,
        env=guarded_environment(extra or {}),
        timeout=COLLECT_SECONDS,
        preexec_fn=limit_memory,
    )
    if result.returncode != 0:
        name = next((word for word in arguments if not word.startswith("-")), arguments[0])
        raise TenantError(f"the Git command '{name}' failed in {git_dir}: {result.stderr.strip()}")
    return result.stdout


def refuse_shared_objects(common: Path) -> None:
    if (common / "objects" / "info" / "alternates").exists():
        raise TenantError(f"{common} has alternates, and a tenant start does not support that")
    names = git_output(common, "config", "--name-only", "--list").split()
    if any(name == "extensions.partialclone" or name.endswith(".promisor") for name in names):
        raise TenantError(f"{common} is a partial clone, and a tenant start does not support that")


def link_or_copy(source: str, target: str) -> None:
    try:
        os.link(source, target, follow_symlinks=False)
    except OSError:
        shutil.copy2(source, target, follow_symlinks=False)


def take_snapshot(shared: Path, snapshot: Path) -> None:
    shutil.rmtree(snapshot, ignore_errors=True)
    shutil.copytree(
        shared, snapshot, symlinks=True, ignore=shutil.ignore_patterns("tmp_*"), copy_function=link_or_copy
    )


def copy_entries(source: Path, target: Path, names: Sequence[str]) -> None:
    target.mkdir(parents=True, exist_ok=True)
    for name in names:
        if (source / name).is_dir():
            shutil.copytree(source / name, target / name, symlinks=True)
        elif os.path.lexists(source / name):
            shutil.copy2(source / name, target / name, follow_symlinks=False)


def complete_record(common: Path, record: Path, folder: Path) -> None:
    store = folder / "store"
    own = store / record.relative_to(common)
    copy_entries(common, store, ("HEAD", "config", "packed-refs", "shallow", "info", "refs", "hooks"))
    copy_entries(record, own, ("HEAD", "index", "commondir", "gitdir", "config.worktree"))
    (store / "objects" / "info").mkdir(parents=True)
    (store / "objects" / "info" / "alternates").write_text(f"{folder / 'objects'}\n", encoding="utf-8")
    for attempt in (1, 2):
        take_snapshot(common / "objects", folder / "objects")
        try:
            git_output(own, "rev-list", "--objects", "--quiet", "--all", "--indexed-objects", "HEAD")
            return
        except TenantError:
            if attempt == 2:
                raise


def private_record(folder: Path, record: Path, common: Path, pointer: Path) -> Path:
    staging = folder.with_name(f".{folder.name}.new")
    shutil.rmtree(staging, ignore_errors=True)
    if folder.is_dir():
        if not (folder / "store" / record.relative_to(common)).is_dir():
            raise TenantError(f"{folder} does not hold the Git record of this copy")
        return folder
    refuse_shared_objects(common)
    folder.parent.mkdir(parents=True, exist_ok=True)
    staging.mkdir()
    complete_record(common, record, staging)
    started = git_output(common, "for-each-ref", "--format=%(refname:lstrip=2) %(objectname)", "refs/heads")
    (staging / "start-refs").write_text(started, encoding="utf-8")
    (staging / "store" / "objects" / "info" / "alternates").write_text(f"{folder / 'objects'}\n", encoding="utf-8")
    (staging / "store" / record.relative_to(common) / "commondir").write_text(f"{common}\n", encoding="utf-8")
    shutil.copyfile(pointer, staging / SAVED_POINTER)
    staging.rename(folder)
    return folder


def saved_git(folder: Path, copy: Path) -> tuple[Path, Path]:
    saved = folder / SAVED_POINTER
    if not saved.is_file():
        raise TenantError(f"there is no private record in {folder}")
    record = (copy / saved.read_text(encoding="utf-8").removeprefix("gitdir:").strip()).resolve()
    return record, Path(git_output(record, "rev-parse", "--path-format=absolute", "--git-common-dir").strip())


def is_stub(copy: Path) -> bool:
    pointer = copy / ".git"
    return stat.S_ISDIR(os.lstat(pointer).st_mode) and os.listdir(pointer) in ([STUB_FILE], [])


def is_linked(folder: Path, copy: Path) -> bool:
    pointer = copy / ".git"
    regular = stat.S_ISREG(os.lstat(pointer).st_mode)
    return regular and pointer.read_bytes() == (folder / SAVED_POINTER).read_bytes()


def refuse_foreign_pointer(folder: Path, copy: Path) -> None:
    if os.path.lexists(copy / ".git") and not is_stub(copy) and not is_linked(folder, copy):
        raise TenantError(f"{copy / '.git'} is not the entry that the limit made, so nothing changes")


def place_stub(folder: Path, copy: Path) -> None:
    pointer = copy / ".git"
    refuse_foreign_pointer(folder, copy)
    if pointer.is_file():
        pointer.unlink()
    pointer.mkdir(exist_ok=True)
    pointer.chmod(OPEN_MODE)
    (pointer / STUB_FILE).touch()
    pointer.chmod(STUB_MODE)
    plain = ["git", "-C", str(copy), "rev-parse", "--git-dir"]
    if subprocess.run(plain, capture_output=True, check=False, env=guarded_environment({})).returncode == 0:
        raise TenantError(f"a plain Git call in {copy} still finds a repository, so the start is stopped")


def restore_pointer(folder: Path, copy: Path) -> None:
    pointer, fresh = copy / ".git", copy / ".git.new"
    if os.path.lexists(pointer) and is_stub(copy):
        pointer.chmod(OPEN_MODE)
        shutil.rmtree(pointer)
    if not os.path.lexists(pointer):
        shutil.copyfile(folder / SAVED_POINTER, fresh)
        fresh.rename(pointer)


def remove_files(folder: Path, copy: Path) -> None:
    refuse_links(copy)
    refuse_foreign_pointer(folder, copy)
    copy.chmod(OPEN_MODE)
    environment = guarded_environment({"PATH": "/usr/bin:/bin"})
    for command in (OPEN_FOLDERS, REMOVE_ENTRIES):
        subprocess.run(command.split(), cwd=copy, env=environment, check=True, stdin=subprocess.DEVNULL)
    if left := [name for name in os.listdir(copy) if name != ".git"]:
        raise TenantError(f"{copy} still has files after the removal: {left[0]!r}")
    restore_pointer(folder, copy)


def holds_mount(process: Path, target: str) -> bool:
    with suppress(OSError):
        lines = (process / "mountinfo").read_text(encoding="utf-8", errors="surrogateescape").splitlines()
        return any(line.split(" ")[4] == target for line in lines)
    return False


def wait_for_session_end(copy: Path) -> None:
    target = str(copy / ".git").translate(MOUNT_ESCAPES)
    deadline = time.monotonic() + SESSION_END_SECONDS
    while any(holds_mount(entry, target) for entry in Path("/proc").iterdir() if entry.name.isdigit()):
        if time.monotonic() > deadline:
            raise TenantError(f"a process of the session still runs in {copy}, so nothing changes")
        time.sleep(END_PAUSE_SECONDS)


@contextmanager
def session_lock(folder: Path, seconds: float) -> Iterator[int]:
    if not folder.is_dir():
        raise TenantError(f"there is no private record in {folder}")
    descriptor = os.open(folder / SESSION_LOCK, os.O_RDWR | os.O_CREAT | os.O_NOFOLLOW | os.O_CLOEXEC, 0o600)
    deadline = time.monotonic() + seconds
    try:
        while True:
            try:
                fcntl.flock(descriptor, fcntl.LOCK_EX | fcntl.LOCK_NB)
                break
            except BlockingIOError:
                if time.monotonic() >= deadline:
                    raise TenantError(f"a session of task {folder.name} still runs, so nothing changes") from None
                time.sleep(END_PAUSE_SECONDS)
        yield descriptor
    finally:
        os.close(descriptor)


def refuse_branch(common: Path, worktree: Path, branch: str) -> None:
    git_output(common, "check-ref-format", f"refs/heads/{branch}")
    remote = common / "refs" / "remotes" / "origin" / "HEAD"
    named = remote.read_text(encoding="utf-8").split("refs/remotes/origin/")[-1].strip() if remote.is_file() else ""
    if branch in {"main", "master", named}:
        raise TenantError(f"{branch} is a default branch, and a collect does not move it")
    for block in git_output(common, "worktree", "list", "--porcelain").split("\n\n"):
        lines = block.splitlines()
        if f"branch refs/heads/{branch}" in lines and Path(lines[0].removeprefix("worktree ")) != worktree:
            raise TenantError(f"a different copy has the branch {branch}: {lines[0].removeprefix('worktree ')}")


def expected_value(folder: Path, common: Path, branch: str) -> str:
    accepted = folder / "accepted"
    if accepted.is_file():
        expected = accepted.read_text(encoding="utf-8").strip()
    else:
        started = (folder / "start-refs").read_text(encoding="utf-8").splitlines()
        expected = dict(line.split(" ", 1) for line in started).get(branch, "")
    current = git_output(common, "for-each-ref", "--format=%(objectname)", f"refs/heads/{branch}").strip()
    if current != expected:
        raise TenantError(f"a different process moved the branch {branch}, so the collect does not change it")
    return expected


def export_arguments(folder: Path, worktree: Path, record: Path, common: Path, branch: str) -> list[str]:
    snapshot = folder / "objects"
    return [
        find_bwrap(),
        "--unshare-all",
        "--die-with-parent",
        "--new-session",
        "--clearenv",
        "--setenv",
        "PATH",
        "/usr/bin:/bin",
        *system_arguments(),
        *("--proc", "/proc", "--dev", "/dev", "--tmpfs", "/tmp"),
        *("--ro-bind", str(folder / "store"), str(common)),
        *("--ro-bind", str(snapshot), str(snapshot)),
        *("--ro-bind", str(worktree), str(worktree)),
        *("timeout", "--signal=KILL", str(COLLECT_SECONDS)),
        *("sh", "-c", EXPORT_SCRIPT, "export", str(record), str(worktree), branch),
    ]


def read_export_line(stream: IO[bytes], pattern: re.Pattern[bytes]) -> str:
    line = stream.readline(EXPORT_LINE_BYTES)
    if not line.endswith(b"\n") or not pattern.fullmatch(line[:-1]):
        raise TenantError("the export from the private record does not have the expected form")
    return line[:-1].decode("ascii")


def refuse_many_files(common: Path, tip: str, quarantine: Mapping[str, str]) -> None:
    listed = guarded_command(common, "ls-tree", "-r", "--name-only", tip)
    command = ["timeout", "--signal=KILL", str(COLLECT_SECONDS), *listed]
    with subprocess.Popen(
        command, stdout=subprocess.PIPE, env=guarded_environment(quarantine), preexec_fn=limit_memory
    ) as listing:
        count = sum(1 for _ in itertools.islice(listing.stdout or (), COLLECT_FILES + 1))
        if count > COLLECT_FILES:
            listing.kill()
            raise TenantError(f"the tip has more than {COLLECT_FILES} files, so the collect does not accept it")
    if listing.returncode != 0:
        raise TenantError("the collect could not count the files of the tip in the time and memory limits")


def import_export(arguments: list[str], common: Path, quarantine: Mapping[str, str]) -> tuple[str, str]:
    known = git_output(common, "for-each-ref", "--format=%(objectname)")
    with subprocess.Popen(
        arguments, stdin=subprocess.PIPE, stdout=subprocess.PIPE, bufsize=0, preexec_fn=limit_memory
    ) as export:
        try:
            export.stdin.write(known.encode("ascii"))
            export.stdin.close()
            tip = read_export_line(export.stdout, OBJECT_NAME)
            report = read_export_line(export.stdout, REPORT_LINE)
            if not tip.strip("0"):
                return tip, report
            index = guarded_command(common, "index-pack", "--stdin", "--strict", f"--max-input-size={COLLECT_BYTES}")
            subprocess.run(
                index,
                stdin=export.stdout,
                stdout=subprocess.DEVNULL,
                check=True,
                env=guarded_environment(quarantine),
                timeout=COLLECT_SECONDS,
                preexec_fn=limit_memory,
            )
            if export.wait(timeout=COLLECT_SECONDS) != 0:
                raise TenantError("the export from the private record failed")
        finally:
            export.kill()
    git_output(common, "rev-list", "--objects", "--quiet", tip, "--not", "--all", extra=quarantine)
    refuse_many_files(common, tip, quarantine)
    return tip, report


def collect(folder: Path, worktree: Path, identifier: str, branch: str) -> str:
    record, common = saved_git(folder, worktree)
    with (folder / "lock").open("w") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        refuse_branch(common, worktree, branch)
        expected = expected_value(folder, common, branch)
        holding = common / f"tenant-quarantine.{identifier}"
        shutil.rmtree(holding, ignore_errors=True)
        (holding / "pack").mkdir(parents=True)
        quarantine = {
            "GIT_OBJECT_DIRECTORY": str(holding),
            "GIT_ALTERNATE_OBJECT_DIRECTORIES": str(common / "objects"),
        }
        try:
            arguments = export_arguments(folder, worktree, record, common, branch)
            tip, report = import_export(arguments, common, quarantine)
            if not tip.strip("0"):
                return f"{tip} {report}"
            for packed in sorted((holding / "pack").iterdir(), key=lambda path: path.suffix == ".idx"):
                os.replace(packed, common / "objects" / "pack" / packed.name)
            git_output(common, "update-ref", f"refs/heads/{branch}", tip, expected or "0" * len(tip))
        finally:
            shutil.rmtree(holding, ignore_errors=True)
        (folder / "accepted").write_text(f"{tip}\n", encoding="utf-8")
        git_output(record, f"--work-tree={worktree}", "symbolic-ref", "HEAD", f"refs/heads/{branch}")
        git_output(record, f"--work-tree={worktree}", "read-tree", tip)
    return f"{tip} {report}"


def collect_at_end(folder: Path, task: Task) -> None:
    record = task.state / f"{task.identifier}.meta"
    lines = record.read_text(encoding="utf-8").splitlines() if record.is_file() else []
    names = [line.removeprefix("branch=") for line in lines if line.startswith("branch=")]
    if not names or not names[-1]:
        return
    try:
        collect(folder, task.worktree, task.identifier, names[-1])
    except (TenantError, OSError, subprocess.SubprocessError) as error:
        report(f"the branch {names[-1]} did not come back: {error}")


def checked_call(words: Sequence[str]) -> list[str]:
    name, rest = (words[0], list(words[1:])) if words else ("", [])
    allowed = name in READ_CALLS | RECORD_CALLS
    allowed = allowed and (name not in FIRST_WORDS or bool(rest) and rest[0] in FIRST_WORDS[name])
    allowed = allowed or list(words) == ["remote"]
    flags = [word for word in rest if word.startswith("-")]
    allowed = allowed and (name not in ONLY_FLAGS or all(flag in ONLY_FLAGS[name] for flag in flags))
    if not allowed or any(flag.startswith(REFUSED_STARTS) for flag in flags):
        raise TenantError(f"Git on a copy of a limited task does not run: {' '.join(words)}")
    return [name, *ADDED_WORDS.get(name, ()), *rest]


def task_copy(state: Path, identifier: str) -> Path:
    lines = (state / f"{identifier}.meta").read_text(encoding="utf-8").splitlines()
    copy = Path(dict(line.split("=", 1) for line in lines if "=" in line).get("worktree", ""))
    if not copy.is_absolute():
        raise TenantError(f"the task record of {identifier} does not name a copy")
    return copy


def excludes_file() -> Path | None:
    command = ["git", "config", "--global", "--type=path", "--get", "core.excludesFile"]
    named = subprocess.run(command, capture_output=True, text=True, check=False, env=guarded_environment({}))
    config = os.environ.get("XDG_CONFIG_HOME") or f"{os.environ.get('HOME', '/')}/.config"
    path = Path(named.stdout.strip() or f"{config}/git/ignore")
    return path if path.is_file() else None


def read_call_arguments(folder: Path, copy: Path, git: tuple[Path, Path], words: Sequence[str]) -> list[str]:
    record, common = git
    snapshot, excludes = folder / "objects", excludes_file()
    return [
        find_bwrap(),
        *("--unshare-all", "--die-with-parent", "--new-session", "--clearenv"),
        *("--setenv", "PATH", "/usr/bin:/bin", "--setenv", "GIT_OPTIONAL_LOCKS", "0"),
        *system_arguments(),
        *("--proc", "/proc", "--dev", "/dev", "--tmpfs", "/tmp"),
        *("--ro-bind", str(folder / "store"), str(common)),
        *("--ro-bind", str(snapshot), str(snapshot)),
        *("--ro-bind", str(copy), str(copy)),
        *(("--ro-bind", str(excludes), str(excludes)) if excludes else ()),
        *("git", "-c", "core.fsmonitor=false", "-c", f"core.excludesFile={excludes or os.devnull}"),
        *("-C", str(copy), f"--git-dir={record}", f"--work-tree={copy}", *words),
    ]


def run_bounded(command: Sequence[str], folder: Path, seconds: float, source: int | None) -> int:
    bounded = ["timeout", "--signal=KILL", str(seconds), *command]
    environment = guarded_environment({"GIT_TERMINAL_PROMPT": "0"})
    with subprocess.Popen(bounded, cwd=folder, env=environment, stdin=source, stdout=subprocess.PIPE) as process:
        output = process.stdout.read(CALL_BYTES + 1) if process.stdout else b""
    if len(output) > CALL_BYTES:
        raise TenantError("the output of the Git call is over the limit")
    if process.returncode in {-signal.SIGKILL, 128 + signal.SIGKILL}:
        raise TenantError(f"the Git call did not end in {seconds} seconds")
    sys.stdout.buffer.write(output)
    return process.returncode


def fixed_answer(copy: Path, words: Sequence[str]) -> str:
    return {TOP_FOLDER_CALL: str(copy.resolve()), INSIDE_CALL: "true"}.get(tuple(words), "")


def compares_commits(call: Sequence[str]) -> bool:
    revisions = itertools.takewhile("--".__ne__, call[1:])
    return call[0] == "diff" and any(COMMIT_RANGE.fullmatch(word) for word in revisions)


def run_copy_git(state: Path, identifier: str, words: Sequence[str]) -> int:
    copy, folder = task_copy(state, identifier), state / "tenant-git" / identifier
    git = saved_git(folder, copy)
    if not is_stub(copy):
        raise TenantError(f"{copy} does not have the stub of the limit, so it cannot be examined")
    if answer := fixed_answer(copy, words):
        print(answer)
        return 0
    call = checked_call(words)
    empty = folder / "empty"
    empty.mkdir(exist_ok=True)
    if call[0] in READ_CALLS and not compares_commits(call):
        return run_bounded(read_call_arguments(folder, copy, git, call), empty, READ_SECONDS, subprocess.DEVNULL)
    return run_bounded(guarded_command(git[0], *call), empty, CALL_SECONDS, None)


def command_git(options: argparse.Namespace) -> int:
    words = options.words[1:] if options.words[:1] == ["--"] else options.words
    try:
        return run_copy_git(absolute(options.state), options.id, words)
    except (TenantError, OSError, subprocess.SubprocessError) as error:
        report(str(error))
        return CALL_REFUSED


def command_collect(options: argparse.Namespace) -> int:
    folder, copy = absolute(options.state) / "tenant-git" / options.id, absolute(options.worktree)
    if options.ended:
        with session_lock(folder, SESSION_END_SECONDS):
            wait_for_session_end(copy)
            print(collect(folder, copy, options.id, options.branch))
        return 0
    print(collect(folder, copy, options.id, options.branch))
    return 0


def refuse_lost_work(folder: Path, copy: Path, options: argparse.Namespace) -> None:
    if not options.branch:
        return
    report = collect(folder, copy, options.id, options.branch).split(" ", 1)[1]
    if report != "none" and not options.force:
        raise TenantError(f"task {options.id} has work that does not come back from its private record: {report}")


def refuse_any_work(folder: Path, copy: Path) -> None:
    git = saved_git(folder, copy)
    absent = f"release-{secrets.token_hex(16)}"
    _, report = import_export(export_arguments(folder, copy, *git, absent), git[1], {})
    changed = subprocess.run(
        read_call_arguments(folder, copy, git, STATUS_CALL),
        capture_output=True,
        check=True,
        env=guarded_environment({}),
        timeout=READ_SECONDS,
    ).stdout
    if report != "none" or changed:
        raise TenantError(f"the session left work in {copy}, so the slot is kept: {report}, changed files: {bool(changed)}")


def clean_copy(folder: Path, copy: Path, refuse: Callable[[Path, Path], None]) -> None:
    with session_lock(folder, SESSION_END_SECONDS):
        wait_for_session_end(copy)
        mark = folder / REMOVAL_MARK
        if not mark.exists():
            refuse(folder, copy)
            mark.touch()
        remove_files(folder, copy)


def command_clean(options: argparse.Namespace) -> int:
    folder, copy = absolute(options.state) / "tenant-git" / options.id, absolute(options.worktree)
    clean_copy(folder, copy, partial(refuse_lost_work, options=options))
    for writable in (absolute(options.data) / options.id, absolute(options.state) / f"{options.id}.inbox"):
        remove_links(writable)
    return 0


def command_file(options: argparse.Namespace) -> int:
    path = absolute(options.path)
    match FileAction(options.action):
        case FileAction.READ:
            snapshot_file(path, absolute(options.state) / "tenant-read" / options.id)
        case FileAction.WRITE:
            replace_file(path, sys.stdin.buffer)
        case FileAction.FOLDER:
            make_folder(path)
        case FileAction.REMOVE:
            remove_file(path)
    return 0


def command_release(options: argparse.Namespace) -> int:
    state, copy = absolute(options.state), absolute(options.worktree)
    if os.path.lexists(state / f"{options.id}.meta"):
        raise TenantError(f"task {options.id} has a task record, so its cleanup removes the copy")
    folder = state / "tenant-git" / options.id
    clean_copy(folder, copy, refuse_any_work)
    shutil.rmtree(folder)
    shutil.rmtree(state / "tenant-read" / options.id, ignore_errors=True)
    print(f"The slot can go back now: treehouse return --force {shlex.quote(str(copy))}")
    return 0


def linked_git(copy: Path) -> tuple[Path, Path]:
    own, common = git_path(copy, "--git-dir"), git_path(copy, "--git-common-dir")
    if own == common:
        raise TenantError(
            f"{copy} has its own .git folder, so a session in the tenant limit cannot commit there. "
            "Use a linked Git worktree as the copy (git worktree add), or no limit."
        )
    return own, common


def refuse_foreign_pool(copy: Path, tenant: str) -> None:
    for root in copy.parents:
        if root.name == tenant and root.parent.name == POOL_FOLDER and (root / ".git").is_file():
            return
    raise TenantError(f"{copy} is not in the pool of tenant {tenant}, which is a folder {POOL_FOLDER}/{tenant}")


def refuse_repositories(copy: Path, record: Path) -> None:
    staged = git_output(record, "ls-files", "--stage").splitlines()
    if os.path.lexists(copy / ".gitmodules") or any(line.startswith(SUBMODULE_MODE) for line in staged):
        raise TenantError(f"{copy} has submodules, and a tenant start does not support that")
    for root, folders, files in os.walk(copy):
        if Path(root) != copy and ".git" in (*folders, *files):
            raise TenantError(f"{copy} has a nested repository, and a tenant start does not support that: {root}")


def refuse_copy(copy: Path, tenant: str) -> None:
    if os.path.lexists(copy / ".git") and is_stub(copy):
        refuse_foreign_pool(copy, tenant)
        return
    record, _ = linked_git(copy)
    refuse_foreign_pool(copy, tenant)
    refuse_repositories(copy, record)


def git_mounts(folder: Path, worktree: Path, record: Path, common: Path) -> tuple[Mount, ...]:
    snapshot = folder / "objects"
    return (
        Mount(folder / "store", common, Access.WRITE),
        Mount(snapshot, snapshot, Access.READ),
        Mount(folder / "store" / record.relative_to(common), worktree / ".git", Access.WRITE),
    )


def tenant_mounts(tenant: Tenant) -> tuple[Mount, ...]:
    readable = tuple(Mount(path, path, Access.READ) for path in tenant.read + tenant.tool)
    writable = tuple(Mount(path, path, Access.WRITE) for path in tenant.write)
    return readable + writable


def session_folder(task: Task) -> Path:
    return task.state / f"{task.identifier}.worker-type"


def type_sources(home: Path) -> tuple[Path, ...]:
    try:
        settings = json.loads(home.read_text(encoding="utf-8"))
        named = [*settings.get("skills", {}).values(), *settings.get("rules", [])]
        return tuple(Path(entry).resolve() for entry in named)
    except (ValueError, TypeError, AttributeError) as error:
        raise TenantError(f"cannot read the sources of the worker type in {home}: {error}") from error


def start_records(task: Task) -> Path:
    return task.data / ".start-records" / task.identifier


def task_mounts(task: Task, private: Path) -> tuple[Mount, ...]:
    inbox = f"{task.identifier}.inbox"
    code = tuple(task.code / name for name in ("bin", ".agents", "docs", "AGENTS.md"))
    record = task.state / f"{task.identifier}.meta"
    readable = (*code, session_folder(task), record, *task.visible)
    mounts = (
        Mount(private / "state", task.state, Access.WRITE),
        Mount(task.state / inbox, task.state / inbox, Access.WRITE),
        Mount(task.scratch, task.scratch, Access.WRITE),
        Mount(private / "busy-shim", task.code / "bin/fm-busy-event.sh", Access.READ),
        Mount(task.worktree, task.worktree, Access.WRITE),
        *(Mount(path, path, Access.READ) for path in readable if os.path.lexists(path)),
    )
    if task.kind == "secondmate":
        return mounts
    own, records = task.data / task.identifier, start_records(task)
    if absent := [name for name in READ_ONLY_RECORDS if not os.path.lexists(records / name)]:
        raise TenantError(f"task {task.identifier} has no {absent[0]} in {records}")
    return (*mounts, Mount(own, own, Access.WRITE), Mount(records, records, Access.READ))


def ordered(mounts: Sequence[Mount]) -> list[Mount]:
    unique = {mount.target: mount for mount in mounts}
    return sorted(unique.values(), key=lambda mount: len(mount.target.parts))


def system_arguments() -> Iterator[str]:
    for name in (*SYSTEM_DIRS, *SYSTEM_FILES):
        path = Path(name)
        if path.is_symlink():
            yield from ("--symlink", os.readlink(path), name)
        elif path.exists():
            yield from ("--ro-bind", name, name)


def limited_environment(environment: Mapping[str, str], scratch: Path, tenant: Tenant) -> dict[str, str]:
    passed = {name: environment[name] for name in PASSED_VARIABLES if name in environment}
    proxy = {name: f"http://{INNER_HOST}:{INNER_PORT}" for name in PROXY_VARIABLES}
    extra = {"TMPDIR": str(scratch), LIMITED_VARIABLE: tenant.name, "GIT_CONFIG_GLOBAL": str(INNER_GIT_CONFIG)}
    shim_path = f"{INNER_SOCKET.parent / SHIM_DIR}:{passed.get('PATH', '/usr/bin:/bin')}"
    return {**passed, **proxy, **extra, "PATH": shim_path}


def server_entry(server: str) -> dict[str, str]:
    return {"serverUrl" if server.startswith("https://") else "serverName": server}


def tool_policy(tenant: Tenant) -> str:
    return json.dumps(
        {
            "permissions": {"deny": list(DENIED_TOOLS)},
            "allowedMcpServers": [server_entry(server) for server in tenant.servers],
        }
    )


def limit_arguments(
    tenant: Tenant, task: Task, git: Sequence[Mount], private: Path, command: str
) -> tuple[list[str], tuple[int, ...]]:
    mounts = ordered((*tenant_mounts(tenant), *git, *task_mounts(task, private)))
    descriptors = tuple(open_without_links(mount.source) for mount in mounts)
    arguments = [find_bwrap(), "--unshare-all", "--die-with-parent", *system_arguments()]
    arguments += ["--proc", "/proc", "--dev", "/dev", "--tmpfs", "/tmp", "--tmpfs", "/run"]
    arguments += ["--dir", str(home_directory()), "--dir", str(task.launch_dir)]
    for mount, descriptor in zip(mounts, descriptors, strict=True):
        arguments += [mount.access.value, str(descriptor), str(mount.target)]
    checks = [
        f"--mounted={identity(os.fstat(descriptor))}:{mount.target}"
        for mount, descriptor in zip(mounts, descriptors, strict=True)
    ]
    arguments += ["--ro-bind", str(private / "policy.json"), str(POLICY_FILE)]
    arguments += ["--ro-bind", str(private / "net"), str(INNER_SOCKET.parent)]
    arguments += ["--chdir", str(task.worktree)]
    return [*arguments, "--", INNER_PYTHON, "-I", str(SCRIPT), "inner", *checks, "--", command], descriptors


def public_address(address: str) -> bool:
    parsed = ipaddress.ip_address(address)
    mapped = getattr(parsed, "ipv4_mapped", None)
    checked = mapped or parsed
    return checked.is_global and not checked.is_multicast


def open_public(host: str, port: int) -> socket.socket:
    name = host.strip("[]").rstrip(".").lower()
    if port != PERMITTED_PORT or name in DENIED_HOSTS:
        raise TenantError(f"refused destination: {name}:{port}")
    failure: OSError | None = None
    for family, _, _, _, target in socket.getaddrinfo(name, port, type=socket.SOCK_STREAM):
        if not public_address(str(target[0])):
            raise TenantError(f"refused address: {name} is not public")
        upstream = socket.socket(family, socket.SOCK_STREAM)
        upstream.settimeout(CONNECT_SECONDS)
        try:
            upstream.connect(target)
        except OSError as error:
            upstream.close()
            failure = error
            continue
        if upstream.getsockname()[0] == upstream.getpeername()[0]:
            upstream.close()
            raise TenantError(f"refused address: {name} is this host")
        upstream.settimeout(None)
        return upstream
    raise failure or TenantError(f"no address for {name}")


def pump(source: socket.socket, target: socket.socket) -> None:
    try:
        while data := source.recv(BUFFER_SIZE):
            target.sendall(data)
        target.shutdown(socket.SHUT_WR)
    except OSError:
        for end in (source, target):
            try:
                end.shutdown(socket.SHUT_RDWR)
            except OSError:
                continue


def join_sockets(first: socket.socket, second: socket.socket) -> None:
    back = threading.Thread(target=pump, args=(second, first), daemon=True)
    back.start()
    pump(first, second)
    back.join()


def read_header(client: socket.socket) -> tuple[str, bytes]:
    data = b""
    while b"\r\n\r\n" not in data:
        chunk = client.recv(BUFFER_SIZE)
        if not chunk or len(data) > MAX_HEADER:
            raise TenantError("incomplete proxy request")
        data += chunk
    head, _, rest = data.partition(b"\r\n\r\n")
    return head.split(b"\r\n")[0].decode("latin-1"), rest


def serve_proxy(client: socket.socket) -> None:
    with client:
        try:
            client.settimeout(CONNECT_SECONDS)
            request, rest = read_header(client)
            match = CONNECT_PATTERN.fullmatch(request)
            if not match:
                raise TenantError("only CONNECT is permitted")
            upstream = open_public(match.group(1), int(match.group(2)))
        except (TenantError, OSError, UnicodeError) as error:
            client.sendall(f"HTTP/1.1 403 Forbidden\r\nConnection: close\r\n\r\nfm-tenant: {error}\n".encode())
            return
        with upstream:
            client.settimeout(None)
            client.sendall(b"HTTP/1.1 200 Connection established\r\n\r\n")
            upstream.sendall(rest)
            join_sockets(client, upstream)


def serve_forward(client: socket.socket) -> None:
    with client, socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as upstream:
        try:
            upstream.connect(str(INNER_SOCKET))
        except OSError:
            return
        join_sockets(client, upstream)


def serve_safely(serve: Callable[[socket.socket], None], client: socket.socket) -> None:
    try:
        serve(client)
    except OSError:
        client.close()


def accept_loop(server: socket.socket, serve: Callable[[socket.socket], None]) -> None:
    while True:
        try:
            client, _ = server.accept()
        except OSError:
            return
        threading.Thread(target=serve_safely, args=(serve, client), daemon=True).start()


def start_server(server: socket.socket, serve: Callable[[socket.socket], None]) -> None:
    server.listen()
    threading.Thread(target=accept_loop, args=(server, serve), daemon=True).start()


def read_new(path: Path, offset: int) -> tuple[list[str], int]:
    try:
        descriptor = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
    except OSError:
        return [], offset
    with os.fdopen(descriptor, "rb") as stream:
        if not stat.S_ISREG(os.fstat(stream.fileno()).st_mode):
            return [], offset
        stream.seek(offset)
        data = stream.read(BUFFER_SIZE)
    complete = data.rfind(b"\n") + 1
    if not complete and len(data) == BUFFER_SIZE:
        return [], offset + len(data)
    lines = data[:complete].decode("utf-8", "replace").split("\n")[:-1]
    return lines, offset + complete


def busy_arguments(line: str, task: Task) -> list[str]:
    words = line.split(" ")
    shape = ["apply", str(task.state), task.identifier]
    if words[:3] != shape or len(words) != 10 or words[3] not in ("busy", "idle"):
        return []
    if (words[4], words[6], words[8]) != ("--gen", "--source", "--event"):
        return []
    return words if all(TOKEN_PATTERN.fullmatch(words[place]) for place in (5, 7, 9)) else []


def add_once(path: Path, line: str) -> None:
    descriptor = os.open(path, os.O_RDWR | os.O_APPEND | os.O_CREAT | os.O_NOFOLLOW | os.O_NONBLOCK, 0o600)
    with os.fdopen(descriptor, "r+b") as stream:
        if not stat.S_ISREG(os.fstat(stream.fileno()).st_mode):
            return
        entry = line.encode()
        content = stream.read(SESSION_LIST_MAX_BYTES + 1)
        above = len(content) > SESSION_LIST_MAX_BYTES or content.count(b"\n") > SESSION_LIST_MAX_LINES
        if not above and entry not in content.split(b"\n"):
            stream.write(entry + b"\n")


class StatusRelay:
    def __init__(self, task: Task, private: Path, tenant: Tenant, ledger: Path, account: str) -> None:
        self.task = task
        self.tenant = tenant
        self.account = account and os.path.normpath(account)
        self.ledger = ledger
        self.inside = private / "state"
        self.offsets = {name: 0 for name in (self.status_name, BUSY_EVENTS)}
        self.turn = 0
        self.stopped = threading.Event()
        self.thread = threading.Thread(target=self.run, daemon=True)

    @property
    def status_name(self) -> str:
        return f"{self.task.identifier}.status"

    def take(self, name: str) -> list[str]:
        lines, self.offsets[name] = read_new(self.inside / name, self.offsets[name])
        return lines

    def copy_status(self) -> None:
        lines = [line for line in self.take(self.status_name) if line]
        if lines:
            with open(self.task.state / self.status_name, "a", encoding="utf-8") as stream:
                stream.write("".join(f"{line}\n" for line in lines))

    def copy_busy(self) -> None:
        for line in self.take(BUSY_EVENTS):
            event, _, session = line.partition("\t")
            arguments = busy_arguments(event, self.task)
            if arguments:
                script = str(self.task.code / "bin/fm-busy-event.sh")
                applied = subprocess.run(
                    [script, *arguments], stdin=subprocess.DEVNULL, capture_output=True, timeout=BUSY_SECONDS, check=False
                )
                if applied.returncode == 0 and session and arguments[7] == "claude-hook" and arguments[9] in SESSION_EVENTS:
                    self.record_session(arguments[9], session)

    def record_session(self, event: str, session: str) -> None:
        process, _, path = session.partition("\t")
        found = SESSION_PATTERN.fullmatch(path)
        if not (found and PROCESS_PATTERN.fullmatch(process) and os.path.normpath(path) == path and self.ledger.exists()):
            return
        if found[1] != self.account:
            report("the session is not recorded: its path is not in the account folder of this worker")
            return
        try:
            validate_account(self.tenant, found[1])
            refuse_links(Path(path))
            if event != "session-end" or Path(path).is_file():
                add_once(self.task.state / f"{self.task.identifier}.sessions", f"{process}\t{path}")
        except (OSError, TenantError) as error:
            report(f"the session is not recorded: {error}")

    def copy_turn(self) -> None:
        name = f"{self.task.identifier}.turn-ended"
        try:
            changed = os.lstat(self.inside / name).st_mtime_ns
        except OSError:
            return
        if changed != self.turn:
            self.turn = changed
            (self.task.state / name).touch()

    def copy_all(self) -> None:
        for step in (self.copy_status, self.copy_busy, self.copy_turn):
            try:
                step()
            except (OSError, subprocess.SubprocessError) as error:
                report(f"the status relay failed: {error}")

    def run(self) -> None:
        while not self.stopped.wait(RELAY_SECONDS):
            self.copy_all()

    def stop(self, before_last_copy: Callable[[], None] = lambda: None) -> None:
        self.stopped.set()
        self.thread.join()
        before_last_copy()
        self.copy_all()


def write_private(path: Path, text: str, mode: int) -> None:
    path.write_text(text, encoding="utf-8")
    path.chmod(mode)


def write_git_identity(target: Path) -> None:
    for key in GIT_IDENTITY_KEYS:
        value = subprocess.run(["git", "config", "--get", key], capture_output=True, text=True, check=False).stdout.strip()
        if value:
            subprocess.run(["git", "config", "--file", str(target), key, value], capture_output=True, check=False)


def write_tool_shim(folder: Path, harness: str) -> None:
    real = shutil.which(harness)
    if not real:
        raise TenantError(f"the program {harness} is not found")
    folder.mkdir(mode=0o700)
    words = {"python": INNER_PYTHON, "script": str(SCRIPT), "command": SHIM_COMMAND, "real": real}
    text = SHIM_TEXT.format_map({name: shlex.quote(word) for name, word in words.items()})
    write_private(folder / harness, text, 0o500)


def busy_shim(task: Task, ledger: Path) -> str:
    words = {"target": str(task.state / BUSY_EVENTS), "code": str(task.code), "python": INNER_PYTHON}
    settings = "".join(f"{name}={shlex.quote(word)}\n" for name, word in words.items())
    return f"#!/bin/bash\n{settings}record={int(ledger.exists())}\n{BUSY_SHIM}"


def tool_names(value: str) -> set[str]:
    return set(TOOL_SEPARATOR.split(value)) - {""}


def one_tool_list(arguments: Sequence[str]) -> list[str]:
    requested: set[str] | None = None
    kept: list[str] = []
    listing = False
    for word in arguments:
        option, equals, value = word.partition("=")
        if option == TOOLS_OPTION:
            requested = (requested or set()) | tool_names(value)
            listing = not equals
        elif listing and not word.startswith("-"):
            requested = (requested or set()) | tool_names(word)
        else:
            kept.append(word)
            listing = False
    narrowed = requested is not None and EVERY_TOOL not in requested
    names = [name for name in ALLOWED_TOOLS if not narrowed or name in requested]
    return [f"{TOOLS_OPTION}={','.join(names)}", *kept]


def prepare_private(task: Task, tenant: Tenant, harness: str, ledger: Path) -> Path:
    private = task.launch_dir / f"tenant.{os.getpid()}"
    for folder in (private, private / "net", private / "state", private / "state/operational-inbox"):
        folder.mkdir(mode=0o700)
    make_folder(task.state / f"{task.identifier}.inbox/handled")
    write_private(private / "policy.json", tool_policy(tenant), 0o400)
    write_git_identity(private / "net" / INNER_GIT_CONFIG.name)
    write_tool_shim(private / "net" / SHIM_DIR, harness)
    write_private(private / "busy-shim", busy_shim(task, ledger), 0o500)
    return private


def copy_size(source: int, target: int) -> None:
    fcntl.ioctl(target, termios.TIOCSWINSZ, fcntl.ioctl(source, termios.TIOCGWINSZ, b"\0" * 8))


def write_all(descriptor: int, data: bytes) -> None:
    while data:
        data = data[os.write(descriptor, data):]


def relay_terminal(master: int, child: subprocess.Popen[bytes]) -> None:
    sources = [sys.stdin.fileno(), master]
    drain_end = None
    while True:
        if drain_end is None and child.poll() is not None:
            drain_end = time.monotonic() + DRAIN_SECONDS
        ready, _, _ = select.select(sources, [], [], POLL_SECONDS)
        if drain_end is not None and (master not in ready or time.monotonic() > drain_end):
            return
        if master in ready:
            try:
                data = os.read(master, BUFFER_SIZE)
            except OSError:
                return
            if not data:
                return
            write_all(sys.stdout.fileno(), data)
        if sys.stdin.fileno() in ready:
            typed = os.read(sys.stdin.fileno(), BUFFER_SIZE)
            if not typed:
                sources = [master]
                continue
            write_all(master, typed)


def run_in_terminal(arguments: Sequence[str], environment: Mapping[str, str], descriptors: Sequence[int]) -> int:
    outer = sys.stdin.fileno()
    master, slave = os.openpty()
    copy_size(outer, slave)
    child = subprocess.Popen(
        [SETSID, "--ctty", *arguments], stdin=slave, stdout=slave, stderr=slave, env=environment, pass_fds=descriptors
    )
    os.close(slave)
    signal.signal(signal.SIGWINCH, lambda *_: copy_size(outer, master))
    for name in (signal.SIGTERM, signal.SIGHUP):
        signal.signal(name, lambda *_: child.kill())
    saved = termios.tcgetattr(outer)
    try:
        tty.setraw(outer)
        relay_terminal(master, child)
    finally:
        code = finish(child)
        with suppress(termios.error):
            termios.tcsetattr(outer, termios.TCSADRAIN, saved)
        os.close(master)
    return code


def run_command(arguments: Sequence[str], environment: Mapping[str, str], descriptors: Sequence[int]) -> int:
    if sys.stdin.isatty():
        return run_in_terminal(arguments, environment, descriptors)
    return subprocess.run(arguments, env=environment, check=False, pass_fds=descriptors).returncode


def finish(child: subprocess.Popen[bytes]) -> int:
    try:
        code = child.wait(timeout=EXIT_SECONDS)
    except subprocess.TimeoutExpired:
        child.kill()
        code = child.wait()
    return code if code >= 0 else SIGNAL_CODE_BASE - code


def adopt_lost_processes() -> None:
    if ctypes.CDLL(None).prctl(PR_SET_CHILD_SUBREAPER, 1, 0, 0, 0) != 0:
        raise TenantError("the host cannot give the limit the processes that a session leaves, so it cannot end them")


def child_processes(parent: int) -> list[int]:
    found = []
    for entry in Path("/proc").iterdir():
        if entry.name.isdigit():
            with suppress(OSError):
                if int((entry / "stat").read_text(errors="replace").rpartition(")")[2].split()[1]) == parent:
                    found.append(int(entry.name))
    return found


def kill_process(child: int) -> None:
    with suppress(ProcessLookupError, PermissionError):
        if os.getsid(child) != os.getsid(0):
            os.killpg(os.getpgid(child), signal.SIGKILL)
    with suppress(ProcessLookupError):
        os.kill(child, signal.SIGKILL)


def end_processes(task: Task) -> None:
    deadline = time.monotonic() + END_SECONDS
    while children := child_processes(os.getpid()):
        if time.monotonic() > deadline:
            report_blocked(
                task,
                ["processes of the session did not end in time and can still write. End them before the next start."],
            )
            return
        for child in children:
            kill_process(child)
        for child in children:
            with suppress(ChildProcessError):
                os.waitpid(child, os.WNOHANG)
        time.sleep(END_PAUSE_SECONDS)


def bind_in(server: socket.socket, folder: Path) -> None:
    descriptor = os.open(folder, os.O_PATH | os.O_DIRECTORY)
    try:
        server.bind(f"/proc/self/fd/{descriptor}/{INNER_SOCKET.name}")
    finally:
        os.close(descriptor)


def run_limited(tenant: Tenant, task: Task, git: Sequence[Mount], options: argparse.Namespace, lock: int) -> int:
    command, harness, ledger = options.command, options.harness, Path(options.config).with_name("fleet-ledger")
    private = prepare_private(task, tenant, harness, ledger)
    relay = StatusRelay(task, private, tenant, ledger, options.account)
    with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as server:
        try:
            bind_in(server, private / "net")
            start_server(server, serve_proxy)
            arguments, descriptors = limit_arguments(tenant, task, git, private, command)
            relay.thread.start()
            held = [arguments[0], "--sync-fd", str(lock), *arguments[1:]]
            code = run_command(held, limited_environment(os.environ, task.scratch, tenant), (*descriptors, lock))
            relay.stop()
            return code
        finally:
            shutil.rmtree(private, ignore_errors=True)


def run_inner(command: str) -> int:
    server = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    server.bind((INNER_HOST, INNER_PORT))
    if os.fork() == 0:
        os.setpgid(0, 0)
        start_server(server, serve_forward)
        while True:
            signal.pause()
    server.close()
    os.execv("/bin/bash", ["bash", "-c", command])


def report(message: str, limit: str = TENANT_LIMIT) -> None:
    print(f"error: {limit}: {message}", file=sys.stderr)


def absolute(value: str) -> Path:
    return Path(value).absolute()


def task_from(options: argparse.Namespace) -> Task:
    return Task(
        identifier=options.id,
        kind=options.kind,
        state=absolute(options.state),
        data=absolute(options.data),
        worktree=absolute(options.worktree),
        code=absolute(options.code),
        scratch=absolute(options.scratch),
        launch_dir=absolute(options.launch_dir),
        visible=tuple(absolute(path) for path in options.visible),
    )


def validate_task(
    tenants: Mapping[str, Tenant], tenant: Tenant, task: Task, git: Sequence[Mount], copied: Sequence[Path]
) -> None:
    granted = tuple(mount.source for mount in git) + (task.worktree, task.data / task.identifier, start_records(task), *copied)
    for other in tenants.values():
        if other.name != tenant.name:
            refuse_overlap(granted, other, f"task {task.identifier}")
    for path in tenant.private + tenant.tool:
        if task.state.is_relative_to(path) or task.data.is_relative_to(path):
            raise TenantError(f"tenant {tenant.name}: {path} contains the task records")


def kept_hooks(listed: Path) -> list[tuple[str, dict[str, object]]]:
    try:
        groups = json.loads(listed.read_text(encoding="utf-8"))["PreToolUse"]
        return [
            (f"PreToolUse[{group_at}][{hook_at}]", dict(hook))
            for group_at, group in enumerate(groups)
            for hook_at, hook in enumerate(group["hooks"])
        ]
    except (OSError, ValueError, TypeError, KeyError) as error:
        raise TenantError(f"cannot read the hooks of the worker type in {listed}: {error}") from error


def plain_words(hook: Mapping[str, object]) -> list[str]:
    command, arguments = hook.get("command"), hook.get("args")
    if hook.get("type") != "command" or not isinstance(command, str):
        return []
    words = [word for word in command.split(" ") if word] if arguments is None else [command, *arguments]
    if not words or not all(isinstance(word, str) and PLAIN_WORD.fullmatch(word) for word in words):
        return []
    if not words[0].startswith("/") or any(map(INLINE_OPTION.fullmatch, words[1:])):
        return []
    return words


def is_runner(program: str) -> bool:
    names = (Path(program).name, Path(program).resolve().name)
    return any(VERSION_SUFFIX.sub("", name) in RUNNERS for name in names)


def names_its_script(words: Sequence[str]) -> bool:
    while is_runner(words[0]):
        words = words[1:]
        if not words or not words[0].startswith("/") or not Path(words[0]).is_file():
            return False
    return True


def names_relative_file(words: Sequence[str], folder: Path) -> bool:
    parts = (part for word in words[1:] for part in re.split("[=,:]", word))
    return any(part and not part.startswith("/") and (folder / part).exists() for part in parts)


def named_paths(words: Sequence[str]) -> Iterator[Path]:
    yield Path(words[0])
    for part in (part for word in words[1:] for part in re.split("[=,:]", word)):
        value = ATTACHED_OPTION.sub("", part)
        if value.startswith("/"):
            yield Path(value)


def refuse_hidden_hooks(tenant: Tenant, task: Task, git: Sequence[Mount]) -> None:
    mounts = (*tenant_mounts(tenant), *git, *task_mounts(task, task.launch_dir))
    shown = tuple(map(Path, (*SYSTEM_DIRS, *SYSTEM_FILES, *DEVICE_DIRS)))
    shown += tuple(mount.target for mount in mounts if mount.source == mount.target)
    listed = session_folder(task) / KEPT_HOOKS_FILE
    for place, hook in kept_hooks(listed):
        words = plain_words(hook)
        subject = f"tenant {tenant.name}: the hook {place} before a tool, in {listed},"
        if not words or not names_its_script(words) or names_relative_file(words, task.worktree):
            raise TenantError(
                f"{subject} has a form that the limit does not accept. Use one absolute program path with plain "
                "arguments, or remove the hook in dropped.preToolUse."
            )
        if not Path(words[0]).is_file() or not all(
            path.exists() and covered(path, shown) and covered(path.resolve(), shown) for path in named_paths(words)
        ):
            raise TenantError(
                f"{subject} names a path that the limit does not show. Put its folder on a tool= line, "
                "or remove the hook in dropped.preToolUse."
            )


def command_select(options: argparse.Namespace) -> int:
    tenants = load_tenants(Path(options.config))
    name = select_tenant(tenants, options.kind, options.id, options.requested, options.recorded)
    if name:
        validate_launch(tenants[name], options.harness, options.backend, options.raw == "1", options.account)
        print(name)
    return 0


def command_programs(options: argparse.Namespace) -> int:
    tenants = load_tenants(Path(options.config))
    if options.tenant not in tenants:
        raise TenantError(f"unknown tenant: {options.tenant}")
    for name in options.names:
        validate_program(tenants[options.tenant], name)
    return 0


def command_name(options: argparse.Namespace) -> int:
    tenants = load_tenants(Path(options.config))
    print(select_tenant(tenants, options.kind, options.id, "", options.recorded))
    return 0


def refuse_open_route(tenant: str) -> NoReturn:
    raise TenantError(
        f"tenant {tenant}: no session starts in the tenant limit at this time, because a route stays open: a link that "
        "a session puts into the Git folder of its copy makes Git outside write a file outside the repository. "
        "The limit starts sessions again when each session has its own Git record."
    )


def command_check(options: argparse.Namespace) -> int:
    if options.mode == "local-only":
        raise TenantError(
            f"tenant {options.tenant}: a local-only task cannot end in the tenant limit, because its done writes to "
            "the task record, which is read-only there. Use a different delivery mode, or no limit."
        )
    if options.copy:
        refuse_copy(Path(options.copy), options.tenant)
    refuse_open_route(options.tenant)


def command_run(options: argparse.Namespace) -> int:
    if sys.orig_argv[0] != options.harness:
        os.execv(sys.executable, [options.harness, "-I", str(SCRIPT), *sys.argv[1:]])
    tenants = load_tenants(Path(options.config))
    if options.tenant not in tenants:
        raise TenantError(f"unknown tenant: {options.tenant}")
    probe_host()
    tenant, task = tenants[options.tenant], task_from(options)
    refuse_writable_repository(tenant)
    if task.kind == "secondmate":
        raise TenantError(f"{task.identifier} is a Scrum Master, and its session does not start in the tenant limit")
    refuse_links(task.worktree / ".git")
    refuse_copy(task.worktree, tenant.name)
    folder = task.state / "tenant-git" / task.identifier
    record, common = saved_git(folder, task.worktree) if folder.is_dir() else linked_git(task.worktree)
    git = git_mounts(folder, task.worktree, record, common)
    typed = os.path.lexists(session_folder(task))
    copied = type_sources(Path(options.config).with_name("worker-types.json")) if typed else ()
    validate_task(tenants, tenant, task, git, (*copied, common))
    private_record(folder, record, common, task.worktree / ".git")
    with session_lock(folder, 0.0) as lock:
        wait_for_session_end(task.worktree)
        if (folder / REMOVAL_MARK).exists():
            raise TenantError(f"the cleanup of task {task.identifier} started, so its session does not start again")
        place_stub(folder, task.worktree)
        if typed:
            refuse_hidden_hooks(tenant, task, git)
        code = run_limited(tenant, task, git, options, lock)
        collect_at_end(folder, task)
    return code


def command_inner(options: argparse.Namespace) -> int:
    refuse_swapped(options.mounted)
    if options.writes:
        os.execv("/bin/bash", ["bash", "-c", options.command])
    return run_inner(options.command)


def refuse_special_rights(bwrap: str) -> None:
    try:
        capable = bool(os.getxattr(bwrap, "security.capability"))
    except OSError:
        capable = False
    if capable or os.stat(bwrap).st_mode & (stat.S_ISUID | stat.S_ISGID):
        raise TenantError(f"{bwrap} has special rights, so it cannot give the session its own user namespace")


def probe_writes() -> None:
    bwrap = find_bwrap()
    refuse_special_rights(bwrap)
    command = [bwrap, "--unshare-user", "--ro-bind", "/", "/", "--dev", "/dev", "true"]
    result = subprocess.run(command, capture_output=True, text=True, timeout=CONNECT_SECONDS, check=False)
    if result.returncode != 0:
        raise TenantError(f"this host cannot apply the limit: {result.stderr.strip()}")


def account_parts(account: Path) -> tuple[Path, ...]:
    return tuple(account / name for name in (ACCOUNT_SHARED, *ACCOUNT_PRIVATE, *ACCOUNT_FILES))


def own_account(value: str) -> Path:
    account = Path(value).absolute() if value else None
    if account is None or account == home_directory() / ".claude":
        raise TenantError("the session needs an account folder of its own, not the default folder")
    refuse_links(account)
    if not account.is_dir():
        raise TenantError(f"the account folder does not exist: {account}")
    for part in account_parts(account):
        refuse_links(part)
    return account


def refuse_opened(folders: Sequence[Path], closed: Sequence[Path]) -> None:
    for folder in folders:
        for other in closed:
            if related(folder, other):
                raise TenantError(f"systemLimit.write: {folder} overlaps {other}, which the limit keeps closed")


def extra_folders(values: Sequence[str], kept: Sequence[Path]) -> tuple[Path, ...]:
    folders = tuple(parse_path(value, "systemLimit.write") for value in values)
    for folder in folders:
        if not folder.is_dir():
            raise TenantError(f"systemLimit.write: not a folder: {folder}")
        if folder == Path("/tmp"):
            raise TenantError("systemLimit.write: /tmp is a new folder in the limit, so it cannot be listed")
    refuse_opened(folders, kept)
    return folders


def validate_writes(options: argparse.Namespace) -> tuple[Path, tuple[Path, ...]]:
    if options.copy != "read":
        raise TenantError("a type that writes the copy needs the Git rule of this limit, which is not built")
    account = own_account(options.account)
    kept = (absolute(options.state), absolute(options.data), absolute(options.code), absolute(options.config), account)
    folders = extra_folders(options.write, (*kept, Path("/run"), home_directory() / ".ssh"))
    probe_writes()
    return account, folders


def make_account_places(account: Path) -> None:
    for name in (ACCOUNT_SHARED, *ACCOUNT_PRIVATE):
        (account / name).mkdir(mode=0o700, exist_ok=True)
    for name in ACCOUNT_FILES:
        with suppress(FileExistsError):
            descriptor = os.open(account / name, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o600)
            try:
                write_all(descriptor, b"{}")
            finally:
                os.close(descriptor)


def terminal_sockets(environment: Mapping[str, str]) -> tuple[Path, ...]:
    tmux = Path(environment.get("TMUX", "").split(",")[0])
    if not tmux.is_absolute() or not tmux.is_socket():
        raise TenantError("cannot find the terminal socket, so the limit cannot hide it")
    named = (tmux, Path(environment.get("HC_TERMINAL_SOCKET", "")))
    found = (path.resolve() for path in named if path.is_absolute() and path.is_socket())
    return tuple(path for path in found if not covered(path, FRESH_DIRS))


def writes_environment(environment: Mapping[str, str], scratch: Path) -> dict[str, str]:
    passed = {
        name: value
        for name, value in environment.items()
        if not name.startswith(TERMINAL_PREFIXES) and name not in TERMINAL_VARIABLES
    }
    caches = {name: str(scratch / "cache" / name) for name in CACHE_VARIABLES}
    return {**passed, **caches, "DISABLE_AUTOUPDATER": "1", LIMITED_VARIABLE: "system"}


def writes_mounts(task: Task, private: Path, account: Path, folders: Sequence[Path]) -> list[Mount]:
    own = task.data / task.identifier
    inbox = task.state / f"{task.identifier}.inbox"
    resolver = Path("/etc/resolv.conf").resolve()
    git = (git_path(task.worktree, "--git-dir"), git_path(task.worktree, "--git-common-dir"))
    readable = [task.code, task.data, task.worktree, *git, account, *task.visible]
    if covered(resolver, FRESH_DIRS):
        readable.append(resolver)
    shared = (inbox, task.scratch, own, account / ACCOUNT_SHARED, *folders, *(account / name for name in ACCOUNT_FILES))
    mounts = [Mount(path, path, Access.READ) for path in readable if os.path.lexists(path)]
    mounts += [Mount(path, path, Access.WRITE) for path in shared]
    mounts += [Mount(private / name, account / name, Access.WRITE) for name in ACCOUNT_PRIVATE]
    mounts += [Mount(own / name, own / name, Access.READ) for name in READ_ONLY_RECORDS if os.path.lexists(own / name)]
    mounts.append(Mount(private / "state", task.state, Access.WRITE))
    mounts.append(Mount(private / "busy-shim", task.code / "bin/fm-busy-event.sh", Access.READ))
    return ordered(mounts)


def writes_arguments(
    task: Task, mounts: Sequence[Mount], sockets: Sequence[Path], command: str
) -> tuple[list[str], tuple[int, ...]]:
    descriptors = tuple(open_without_links(mount.source) for mount in mounts)
    arguments = [find_bwrap(), "--unshare-user", "--die-with-parent", "--ro-bind", "/", "/", "--dev", "/dev"]
    for folder in FRESH_DIRS:
        arguments += ["--tmpfs", str(folder)]
    arguments += ["--dir", str(task.launch_dir)]
    checks = []
    for mount, descriptor in zip(mounts, descriptors, strict=True):
        arguments += [mount.access.value, str(descriptor), str(mount.target)]
        checks.append(f"--mounted={identity(os.fstat(descriptor))}:{mount.target}")
    for path in sockets:
        arguments += ["--ro-bind", os.devnull, str(path)]
    arguments += ["--chdir", str(task.worktree)]
    inner = [INNER_PYTHON, "-I", str(SCRIPT), "inner", "--writes", *checks, "--", command]
    return [*arguments, "--", *inner], descriptors


def prepare_writes(task: Task, ledger: Path) -> Path:
    private = task.launch_dir / f"writes.{os.getpid()}"
    for name in ("", "state", "state/operational-inbox", *ACCOUNT_PRIVATE):
        (private / name).mkdir(mode=0o700)
    make_folder(task.state / f"{task.identifier}.inbox/handled")
    write_private(private / "busy-shim", busy_shim(task, ledger), 0o500)
    status = f"{task.identifier}.status"
    with suppress(FileNotFoundError):
        shutil.copyfile(task.state / status, private / "state" / status)
    return private


def links_below(folder: Path) -> set[str]:
    found = (os.path.join(root, name) for root, folders, files in os.walk(folder) for name in (*folders, *files))
    return {path for path in found if os.path.islink(path)}


def unclosed_paths(task: Task, account: Path) -> set[str]:
    records = (task.data / task.identifier / name for name in READ_ONLY_RECORDS)
    return links_below(account / ACCOUNT_SHARED) | {str(path) for path in records if os.path.lexists(path)}


def report_blocked(task: Task, texts: Sequence[str]) -> None:
    with open(task.state / f"{task.identifier}.status", "a", encoding="utf-8") as stream:
        for text in texts:
            stream.write(f"blocked [key=system-limit]: {text}\n")


def report_made(task: Task, made: set[str]) -> None:
    report_blocked(
        task,
        [
            f"the session made {path!r}, which the limit cannot keep closed. "
            "Examine it and remove it before the next start on this task or account."
            for path in sorted(made)
        ],
    )


def run_writes(task: Task, account: Path, folders: Sequence[Path], options: argparse.Namespace) -> int:
    ledger = Path(options.config) / "fleet-ledger"
    sockets = terminal_sockets(os.environ)
    adopt_lost_processes()
    make_account_places(account)
    before = unclosed_paths(task, account)
    private = prepare_writes(task, ledger)
    relay = StatusRelay(task, private, Tenant("system", write=(account,)), ledger, str(account))
    with suppress(FileNotFoundError):
        relay.offsets[relay.status_name] = (relay.inside / relay.status_name).stat().st_size
    try:
        arguments, descriptors = writes_arguments(task, writes_mounts(task, private, account, folders), sockets, options.command)
        relay.thread.start()
        try:
            code = run_command(arguments, writes_environment(os.environ, task.scratch), descriptors)
        finally:
            relay.stop(partial(end_processes, task))
            made = unclosed_paths(task, account) - before
            if made:
                report_made(task, made)
        return code
    finally:
        shutil.rmtree(private, ignore_errors=True)


def command_select_writes(options: argparse.Namespace) -> int:
    if options.harness not in SUPPORTED_HARNESSES or options.raw == "1":
        raise TenantError("the limit works only with Claude Code and its normal start command")
    if options.backend != "tmux":
        raise TenantError("the limit works only with the tmux backend")
    if options.mode == "no-mistakes":
        raise TenantError("a no-mistakes task writes to a local repository that the limit keeps closed")
    validate_writes(options)
    return 0


def command_run_writes(options: argparse.Namespace) -> int:
    if sys.orig_argv[0] != options.harness:
        os.execv(sys.executable, [options.harness, "-I", str(SCRIPT), *sys.argv[1:]])
    account, folders = validate_writes(options)
    task = task_from(options)
    refuse_links(task.worktree / ".git")
    git = (git_path(task.worktree, "--git-dir"), git_path(task.worktree, "--git-common-dir"))
    refuse_opened(folders, (task.worktree, *git, task.launch_dir))
    return run_writes(task, account, folders, options)


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(description="Apply the file, process, tool, and network limit of one tenant.")
    commands = parser.add_subparsers(required=True)
    select_parser = commands.add_parser("select", help="Print the tenant of a start, or refuse the start.")
    for name in ("config", "kind", "id", "requested", "recorded", "harness", "backend", "raw", "account"):
        select_parser.add_argument(f"--{name}", required=True)
    select_parser.set_defaults(run=command_select)
    programs_parser = commands.add_parser("programs", help="Refuse a program that a tenant cannot run.")
    for name in ("config", "tenant"):
        programs_parser.add_argument(f"--{name}", required=True)
    programs_parser.add_argument("names", nargs="+")
    programs_parser.set_defaults(run=command_programs)
    name_parser = commands.add_parser("name", help="Print the tenant of a task record.")
    for name in ("config", "kind", "id", "recorded"):
        name_parser.add_argument(f"--{name}", required=True)
    name_parser.set_defaults(run=command_name)
    check_parser = commands.add_parser("check", help="Refuse a task that cannot end in the limit.")
    for name in ("tenant", "mode", "copy"):
        check_parser.add_argument(f"--{name}", required=True)
    check_parser.set_defaults(run=command_check)
    run_parser = commands.add_parser("run", help="Run one shell command in the limit.")
    for name in ("config", "tenant", "harness", "kind", "id", "state", "data", "worktree", "code", "scratch", "launch-dir"):
        run_parser.add_argument(f"--{name}", required=True)
    run_parser.add_argument("--visible", action="append", default=[], help="One more file that the session can read.")
    run_parser.add_argument("--account", default="", help="The account folder of this worker.")
    run_parser.add_argument("command")
    run_parser.set_defaults(run=command_run)
    git_parser = commands.add_parser("git", help="Run one Git call on the copy of a limited task.")
    git_parser.add_argument("--state", required=True)
    git_parser.add_argument("--id", required=True)
    git_parser.add_argument("words", nargs=argparse.REMAINDER)
    git_parser.set_defaults(run=command_git)
    collect_parser = commands.add_parser("collect", help="Bring the branch of a task back from its private record.")
    for name in ("state", "id", "worktree", "branch"):
        collect_parser.add_argument(f"--{name}", required=True)
    collect_parser.add_argument("--ended", action="store_true", help="Wait for the end of the session first.")
    collect_parser.set_defaults(run=command_collect)
    clean_parser = commands.add_parser("clean", help="Bring the branch back, then remove the files of the copy.")
    for name in ("state", "id", "worktree", "branch"):
        clean_parser.add_argument(f"--{name}", required=True)
    clean_parser.add_argument("--data", required=True, help="The folder of the task folders.")
    clean_parser.add_argument("--force", action="store_true", help="Discard the work that does not come back.")
    clean_parser.set_defaults(run=command_clean)
    release_parser = commands.add_parser("release", help="Free the copy of a start that stopped and left no work.")
    for name in ("state", "id", "worktree"):
        release_parser.add_argument(f"--{name}", required=True)
    release_parser.set_defaults(run=command_release)
    file_parser = commands.add_parser("file", help="Use one path that a session can write, and refuse each link in it.")
    file_parser.add_argument("--state", required=True)
    file_parser.add_argument("--id", required=True)
    file_parser.add_argument("action", choices=[action.value for action in FileAction])
    file_parser.add_argument("path")
    file_parser.set_defaults(run=command_file)
    inner_parser = commands.add_parser("inner", help="Internal: the first process in the limit.")
    inner_parser.add_argument("--mounted", action="append", default=[], help="Device, file number, and path of a mount.")
    inner_parser.add_argument("command")
    inner_parser.add_argument("--writes", action="store_true", help="The writes limit, which has no network relay.")
    inner_parser.set_defaults(run=command_inner)
    check_parser = commands.add_parser("select-writes", help="Refuse a start that the writes limit cannot hold.")
    for name in ("harness", "backend", "raw", "mode", "copy", "account", "config", "state", "data", "code"):
        check_parser.add_argument(f"--{name}", required=True)
    check_parser.add_argument("--write", action="append", default=[], help="One more folder that the session can write.")
    check_parser.set_defaults(run=command_select_writes, limit=WRITES_LIMIT)
    writes_parser = commands.add_parser("run-writes", help="Run one shell command in the writes limit.")
    for name in (
        "harness", "copy", "account", "config", "kind", "id", "state", "data", "worktree", "code", "scratch", "launch-dir"
    ):
        writes_parser.add_argument(f"--{name}", required=True)
    writes_parser.add_argument("--write", action="append", default=[], help="One more folder that the session can write.")
    writes_parser.add_argument("--visible", action="append", default=[], help="One more file that the session can read.")
    writes_parser.add_argument("command")
    writes_parser.set_defaults(run=command_run_writes, limit=WRITES_LIMIT)
    return parser


def main() -> int:
    if sys.argv[1:2] == [SHIM_COMMAND]:
        os.execv(sys.argv[2], [sys.argv[2], *one_tool_list(sys.argv[3:])])
    options = build_parser().parse_args()
    try:
        code: int = options.run(options)
        return code
    except (TenantError, OSError, subprocess.SubprocessError) as error:
        report(str(error), getattr(options, "limit", TENANT_LIMIT))
        return 1


if __name__ == "__main__":
    sys.exit(main())
