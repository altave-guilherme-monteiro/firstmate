#!/usr/bin/env python3
# Rules of the claims in the context store (docs/architecture/knowledge-base.md).
# bin/fm-context.sh is the only caller: it owns the command line, the
# configuration, the scope, and the write lock.

from __future__ import annotations

import datetime as dt
import hashlib
import json
import os
import re
import subprocess
import sys
import unicodedata
from collections import Counter
from dataclasses import dataclass, fields, replace
from enum import Enum
from functools import lru_cache
from itertools import chain, combinations
from pathlib import Path
from typing import Callable, Iterable, Iterator, Optional, Sequence, Union

MAX_CLAIM_CHARACTERS = 200
MAX_TEXT_CHARACTERS = 16000
TEXT_FIELDS = ("claim", "note", "origin", "different")
MIN_CLAIM_WORDS = 3
UNVERIFIED_DAYS = 30
TODAY = dt.date.today()
BRIEF_TOKENS = 1500
FIND_TOKENS = 500
BYTES_PER_TOKEN = 3
SIMILAR_VALUE = 0.55
REVIEW_SIMILAR_VALUE = 0.45
READY_SOURCES = 3
LEAD_WORDS = 2
MIN_WORDS_FOR_SHORTER_SHARE = 3
SHORTER_SHARE_WEIGHT = 0.9
LONG_WORD_LETTERS = 5
MIN_STEM_LETTERS = 4
MIN_REASON_WORDS = 3
READ_ATTEMPTS = 3
SEARCH_LIMIT = 6
OLD_FOLDERS = frozenset({"facts", "decisions"})
SEARCH_WORD = re.compile(r"[a-z0-9]{4,}")
KEY_SEGMENT = re.compile(r"[A-Za-z0-9_][A-Za-z0-9._-]*")
STOP_WORDS = frozenset(
    "a an the is are was were be been of in on at to for from by with and or as it its this that these those has "
    "have had do does did will can must may which who what "
    "o os as um uma uns umas de do da dos das no na nos nas em por para com e ou que se ao aos foi sao ser esta "
    "estao era tem deve pode pelo pela seu sua".split()
)
WORD_ENDINGS = tuple(
    "coes cao mente ments ment ings ing ados adas ado ada idos idas ido ida ed es s ar er ir ou am".split()
)
PENDING_WRITE = "fm-context.pending"
USER_ORIGIN = "user"

ABBREVIATIONS = frozenset(
    "e.g i.e etc vs approx no nr dr mr mrs ms st fig sec vol ed inc ltd co p pp ex sr sra dra art pag num "
    "prof tel av min max ca cf al jr aprox obs".split()
)
SECRET_WORDS = (
    r"password|passwd|passphrase|pin|senha|secret|segredo|token|credential|credencial|"
    r"api[ _-]?key|chave (?:de api|secreta)|access code|codigo de acesso"
)


def secret_name(words: str) -> str:
    return rf"(?<![a-z0-9])(?:{words})(?:_[a-z0-9]+)*\b"


SECRET_NAMES = secret_name(SECRET_WORDS)
SIGNED_NAMES = secret_name(f"{SECRET_WORDS}|pwd")
SECRET_OWNER = r"(?:\s+(?:of|for|to|do|da|de|dos|das|para)\s+[^=:]{1,40}?)?"
SHORT_NAMES = r"(?<![a-z0-9])(?:pass|passwords|senhas|access[ _-]?key)\b"
ANY_NAME = f"(?:{SIGNED_NAMES}|{SHORT_NAMES})"
VALUE_WITH_DIGIT = r"""["'`]?(?=[^\s"'`]*\d)(?![^\s]*/)[^\s"'`,.]{4,}"""
VALUE_BEGINS = r"\s*(?!(?:in|at|on|see|stored|kept|em|no|na|ver|veja)\b)"
VALUE_END = r"[^\s/]{4,}(?=[\s.]|$)"
VALUE_AFTER_SIGN = r"\s*[=:]" + VALUE_BEGINS + VALUE_END
NAMED_SECRETS = tuple(
    re.compile(pattern)
    for pattern in (
        SECRET_NAMES + SECRET_OWNER + r"\s*(?:=|:|\bis\b|\be\b)\s*" + VALUE_WITH_DIGIT,
        SECRET_NAMES + r"\s+" + VALUE_WITH_DIGIT,
        SECRET_NAMES + SECRET_OWNER + VALUE_AFTER_SIGN,
    )
)
NAME_NOTE = r"(?:\s*\([^()\n]{0,40}\))?"
SIGN = r"\s*(?:\b(?:is|e)\b\s*)?(?:->|[:=])"
ADDED_SECRETS = tuple(
    re.compile(pattern, re.MULTILINE)
    for pattern in (
        SIGNED_NAMES + SECRET_OWNER + NAME_NOTE + SIGN + VALUE_BEGINS + VALUE_END,
        SHORT_NAMES + SECRET_OWNER + NAME_NOTE + SIGN + r"\s*" + VALUE_WITH_DIGIT,
        r"^[^\S\n]*\|.*?" + ANY_NAME + SECRET_OWNER + r"\s*\|\s*" + VALUE_WITH_DIGIT,
        r"""\bauthorization\s*[:=]\s*["']?(?:(?:bearer|basic|token)\s+)?(?=[\w.~+/=-]*\d)[\w.~+/=-]{8,}""",
    )
)
def strong_value(length: int) -> str:
    return rf"""["'`]?(?=[^\s"'`,]*\d)(?=[^\s"'`,]*[a-z])(?![^\s]*/)[^\s"'`,]{{{length},}}"""


SHORT_STRONG = strong_value(6)
LONG_STRONG = strong_value(8)
OTHER_NAMES = secret_name(r"passcode|psk|palavra[ -]passe|chave de acesso|credenciais|contrasena")
NUMBERED_NAMES = r"(?<![a-z0-9])(?:password|passwd|senha|secret|token)\d{1,2}"
GAP = r"[^\S\n]+"
LINE_START = r"^[^\S\n]*(?:[-+>][^\S\n]*)?"
LINE_END = r"[^\S\n]*$"
NOT_A_PIN_NAME = r"""(?!["'`]?gpio ?\d)"""
COMMAND_VALUE = r"(?=\S*\d)\S{4,}"
SHELL_VARIABLE = r"\$[A-Z0-9_]+"
VARIABLE_AS_COMPLETE_VALUE = re.compile(
    r"""((?:\b(?i:curl)\b[^\n]{0,200}?[ \t](?:-u|--user)(?:[ \t]+|=)?["'`]?[\w.@-]+:|\b(?i:sshpass)[ \t]+-p[ \t]*)["']?)"""
    + SHELL_VARIABLE + r"""(?=["']?(?:[ \t\r]|$))|(\b(?i:identified[ \t]+by)[ \t]+')""" + SHELL_VARIABLE + r"(?=')",
    re.ASCII,
)
FOLLOW_UP_SECRETS = tuple(
    re.compile(pattern, re.MULTILINE)
    for pattern in (
        OTHER_NAMES + SECRET_OWNER + NAME_NOTE + SIGN + r"\s*" + VALUE_WITH_DIGIT,
        NUMBERED_NAMES + SIGN + r"\s*" + VALUE_WITH_DIGIT,
        SIGNED_NAMES + SECRET_OWNER + NAME_NOTE + r"\s*(?::=|=>)\s*" + VALUE_WITH_DIGIT,
        LINE_START + ANY_NAME + rf"[^\S\n]*(?:\|[^\S\n]*{NOT_A_PIN_NAME}{VALUE_WITH_DIGIT}|[-,]{GAP}{SHORT_STRONG})"
        + LINE_END,
        r"\bprivate[ _-]?key" + SIGN + r"\s*" + LONG_STRONG,
        rf"\bpwd{GAP}is{GAP}{SHORT_STRONG}",
        LINE_START + rf"pwd{GAP}{SHORT_STRONG}{LINE_END}",
        SIGNED_NAMES + rf"{GAP}(?:is|e){GAP}(?:now|agora){GAP}{SHORT_STRONG}",
        rf"\blogin[^\S\n]*[:=][^\S\n]*[\w.@-]+{GAP}/{GAP}{LONG_STRONG}",
        rf"""\bcurl\b[^\n]{{0,200}}?{GAP}(?:-u|--user)(?:{GAP}|=)?["'`]*[\w.@-]+:{COMMAND_VALUE}""",
        rf"\bsshpass{GAP}-p[^\S\n]*{COMMAND_VALUE}",
        rf"""\bidentified{GAP}by{GAP}["'`]+{COMMAND_VALUE}""",
        rf"\bbearer{GAP}(?=[\w.~+/=-]*\d)(?=[\w.~+/=-]*[a-z])[\w.~+/=-]{{8,}}",
        r"\botp[^\S\n]*[:=][^\S\n]*\d{6,8}\b",
    )
)
MARKED_SECRETS = tuple(
    re.compile(pattern)
    for pattern in (
        rf"(?:\*\*|<b>|<strong>){ANY_NAME}(?:\*\*|</b>|</strong>)[^\S\n]*:?[^\S\n]*{NOT_A_PIN_NAME}{VALUE_WITH_DIGIT}",
        r"<(?:password|passwd|senha|secret|token|pin)>(?=[^<\s]*\d)[^<\s]{4,}<",
    )
)
INVISIBLE_OR_ESCAPE = re.compile(r"""[\u200b-\u200d\u2060\ufeff]|\\(?=["'])""")
NO_VALUE = r"(?:none|null|nil|nada|nenhuma?)"
TIME_UNIT = r"(?:second|minute|hour|day|week|month|year|segundo|minuto|hora|dia|semana|mes|ano)"
CLOSING_SIGNS = r"""(?:[^\S\n]|["'`)\]}.;,|*_])*$"""
NORMAL_VALUES = tuple(
    re.compile(rf"({before}){value}{CLOSING_SIGNS}", re.MULTILINE)
    for before, value in (
        (r"""(?:[:=|]|\b(?:is|e)\b)\s*["'`]*""", NO_VALUE),
        (
            r"""\bpin\b["'`*_]*(?:\s*(?:(?:=>|:=)(?=\s)|[:=|])|\s+-(?=\s)|\s*,(?=\s)|\s+is\s+now(?=\s))\s*["'`]*""",
            r"gpio ?\d{1,3}",
        ),
        (r"""\btoken["'`*_]*\s*[:=|]\s*["'`]*""", rf"\d[\d.,_]* (?:per|por|a) {TIME_UNIT}"),
    )
)
SPACE_RUN = re.compile(r"[^\S\n]{2,}")
CAMEL_JOINT = re.compile(r"(?<=[a-z])(?=[A-Z])")
DECORATION = re.compile(r"""\*+|(?<![a-z0-9])_+|_+(?![a-z0-9])|["'`](?=\s*[:=|])""", re.IGNORECASE)
NAME_WITHOUT_VALUE = re.compile(
    ANY_NAME + SECRET_OWNER + NAME_NOTE + SIGN + r"""\s*[|>]?\s*["'`]*-?\s*$"""
    + r"|^\s*(?:#{1,6} .*?)?" + ANY_NAME + r"\s*:?\s*$"
)
VALUE_LINE = re.compile(
    r"\s*(?:(?:[-+>]|\d+[.)])\s*)*(?!-+\s*$|https?://|" + NO_VALUE + r"\W*$)\S{3,}[^\s:]\s*"
)
TABLE_RULE = re.compile(r"\s*\|(?:\s*:?-+:?\s*\|)+\s*")
NAMED_COLUMN = re.compile(ANY_NAME + r"\s*$")
COLUMN_VALUE = re.compile(r"(?!gpio ?\d{1,3}$)(?=\S*\d)\S{4,}")
VALUE_WITH_SLASH = re.compile(
    SECRET_NAMES + SECRET_OWNER + r"""\s*(?:=|:|\bis\b|\be\b|\s)\s*["'`]?([^\s"'`]*/[^\s"'`]*)""",
    re.IGNORECASE,
)
SECRET_CHARACTER_KINDS = ("[a-z]", "[A-Z]", r"\d")
RAW_SECRETS = (
    ("private key", re.compile(r"-----BEGIN [A-Z ]*PRIVATE KEY")),
    (
        "known token form",
        re.compile(
            r"\b(?:AKIA|ASIA)[0-9A-Z]{16}\b|\bgh[pousr]_[A-Za-z0-9]{20,}|\bgithub_pat_\w{20,}|\bglpat-[\w-]{16,}"
            r"|\bxox[abprs]-[\w-]{10,}|\bsk-[\w-]{16,}|\bAIza[\w-]{30,}|\beyJ[\w-]{8,}\.[\w-]{8,}\."
        ),
    ),
    ("password in a URL", re.compile(r"://[^/\s:@]+:[^/\s@]+@")),
)
ORIGIN = re.compile(
    r"https://[^/\s@:]+(?::\d+)?(?:/\S*)?|task:[A-Za-z0-9][\w.-]*/(?!.*\.\.)[^\s/]\S*|user|note:[a-z0-9][a-z0-9-]*"
)
DATE = r"\d{4}-\d\d-\d\d"
EVIDENCE_LINE = re.compile(rf"([+-]) ({DATE}) (seen|told|heard) (\S+)(?: (.+))?")
DIFFERENT_LINE = re.compile(rf"~ {DATE} [0-9a-f]{{8}} .+")
PIECE_FIELD = re.compile(r"([A-Za-z_][A-Za-z0-9_-]*):(?: (.*))?")
PRIVATE_KEY_END = re.compile(r"-----END [A-Z ]*PRIVATE KEY")
LESSON_FORM = re.compile(r"(when|if) .+, .+ because .+")
SEEN_RESULT = re.compile(r"\S => \S")
CLAIM_KEY = re.compile(r"(work|personal)/claims/[A-Za-z0-9_][A-Za-z0-9._-]*/[0-9a-f]{8}")
SUBJECT_NOTE = re.compile(r"([A-Za-z0-9_][A-Za-z0-9._-]*)\.md")


class Refusal(Exception):
    pass


class DamagedForm(Refusal):
    pass


class Kind(str, Enum):
    FACT = "fact"
    DECISION = "decision"
    LESSON = "lesson"
    QUESTION = "question"


class How(str, Enum):
    SEEN = "seen"
    TOLD = "told"
    HEARD = "heard"


class Sign(str, Enum):
    FOR = "+"
    AGAINST = "-"


class Level(Enum):
    DISPUTED = "disputed"
    CONFIRMED = "confirmed"
    REPORTED = "reported"
    OPEN = "open"
    UNVERIFIED = "unverified"
    REPLACED = "replaced"


LEVEL_ORDER = tuple(Level)


@dataclass(frozen=True)
class Evidence:
    sign: Sign
    date: str
    how: How
    origin: str
    note: str = ""

    def line(self) -> str:
        return " ".join(part for part in (self.sign.value, self.date, self.how.value, self.origin, self.note) if part)


@dataclass(frozen=True)
class Claim:
    key: str
    kind: Kind
    subject: str
    text: str
    valid_from: str
    evidence: tuple[Evidence, ...]
    replaces: str = ""
    review_by: str = ""
    ended: str = ""
    differences: tuple[str, ...] = ()

    @property
    def id(self) -> str:
        return self.key.rsplit("/", 1)[1]

    @property
    def replaced_names(self) -> tuple[str, ...]:
        return tuple(self.replaces.split())


@dataclass(frozen=True)
class Tenant:
    root: Path
    name: str
    claims: tuple[Claim, ...]
    damaged: tuple[str, ...]
    replaced_ids: frozenset[str]


@dataclass(frozen=True)
class AddRequest:
    kind: str = ""
    claim: str = ""
    how: str = ""
    origin: str = ""
    date: str = ""
    note: str = ""
    valid_from: str = ""
    review_by: str = ""
    different: str = ""


def without_accents(text: str) -> str:
    decomposed = unicodedata.normalize("NFKD", text)
    return "".join(mark for mark in decomposed if not unicodedata.combining(mark))


def fold(text: str) -> str:
    return without_accents(text).casefold()


def words_of(text: str) -> list[str]:
    return re.findall(r"[a-z0-9]+(?:[.:/_-][a-z0-9]+)*", fold(text))


@lru_cache(maxsize=None)
def normal_form(text: str) -> str:
    return " ".join(words_of(text))


def stem(word: str) -> str:
    if len(word) < LONG_WORD_LETTERS or any(mark.isdigit() for mark in word):
        return word
    for ending in WORD_ENDINGS:
        if word.endswith(ending) and len(word) - len(ending) >= MIN_STEM_LETTERS:
            word = word[: -len(ending)]
            break
    return word.rstrip("aeo") if len(word) > MIN_STEM_LETTERS else word


@lru_cache(maxsize=None)
def content_words(text: str) -> tuple[str, ...]:
    return tuple(stem(word) for word in words_of(text) if word not in STOP_WORDS)


def similarity(first: str, second: str) -> float:
    first_words, second_words = content_words(first), content_words(second)
    all_first, all_second = set(first_words), set(second_words)
    if not all_second & set(first_words[:LEAD_WORDS]) or not all_first & set(second_words[:LEAD_WORDS]):
        return 0.0
    common = len(all_first & all_second)
    both_share = 2 * common / (len(all_first) + len(all_second))
    shorter = min(len(all_first), len(all_second))
    if shorter < MIN_WORDS_FOR_SHORTER_SHARE:
        return both_share
    return max(both_share, SHORTER_SHARE_WEIGHT * common / shorter)


def claim_id(subject: str, text: str, again: str = "") -> str:
    return hashlib.sha256(f"{subject}\n{normal_form(text)}{again}".encode()).hexdigest()[:8]


def has_two_sentences(text: str) -> bool:
    if ";" in text:
        return True
    for end in re.finditer(r"""(\S+?)([.!?])["')\]]*\s+(?=\S)""", text):
        word = fold(end[1]).lstrip("(\"'")
        abbreviated = word in ABBREVIATIONS or re.fullmatch(r"(?:[a-z]\.)*[a-z]", word)
        if end[2] != "." or not abbreviated:
            return True
    return False


def looks_random(token: str) -> bool:
    if len(token) < 20 or "/" in token or re.fullmatch(r"[0-9a-f]+|[0-9a-f-]{36}", token):
        return False
    mixed = re.search("[a-z]", token) and re.search("[A-Z]", token) and len(re.findall(r"\d", token)) >= 2
    return bool(mixed) and not re.search(r"[.:]", token)


def without_normal_values(text: str) -> str:
    for pattern in NORMAL_VALUES:
        text = pattern.sub(r"\1-", text)
    return text


def lines_of(match: re.Match[str], text: str) -> range:
    first = text.count("\n", 0, match.start())
    return range(first, first + match[0].count("\n") + 1)


def matched_lines(patterns: Sequence[re.Pattern[str]], text: str) -> Iterator[int]:
    for pattern in patterns:
        for match in pattern.finditer(text):
            yield from lines_of(match, text)


def joined_spaces(text: str) -> str:
    return SPACE_RUN.sub(" ", text)


def slash_lines(text: str) -> Iterator[int]:
    plain = joined_spaces(without_accents(text))
    for match in VALUE_WITH_SLASH.finditer(plain):
        if all(re.search(kind, match[1]) for kind in SECRET_CHARACTER_KINDS):
            yield from lines_of(match, plain)


def value_lines(rows: Sequence[str]) -> Iterator[int]:
    awaits_value = False
    for index, row in enumerate(rows):
        if awaits_value and row.strip(" \t\r-") and not row.lstrip().startswith("```"):
            if VALUE_LINE.fullmatch(row):
                yield index
            awaits_value = False
        awaits_value = awaits_value or bool(NAME_WITHOUT_VALUE.search(row))


def cells_of(row: str) -> list[str]:
    return [cell.strip() for cell in row.strip().strip("|").split("|")]


def column_lines(rows: Sequence[str]) -> Iterator[int]:
    columns: frozenset[int] = frozenset()
    for index, row in enumerate(rows):
        if not row.lstrip().startswith("|"):
            columns = frozenset()
        elif index + 1 < len(rows) and TABLE_RULE.fullmatch(rows[index + 1]):
            columns = frozenset(number for number, cell in enumerate(cells_of(row)) if NAMED_COLUMN.search(cell))
        elif any(number in columns and COLUMN_VALUE.fullmatch(cell) for number, cell in enumerate(cells_of(row))):
            yield index


def secret_lines(text: str) -> Iterator[int]:
    written = joined_spaces(without_normal_values(fold(text)))
    meant = joined_spaces(without_normal_values(DECORATION.sub("", fold(CAMEL_JOINT.sub(" ", text)))))
    rows = meant.split("\n")
    return chain(
        matched_lines(NAMED_SECRETS, written),
        matched_lines(ADDED_SECRETS, meant),
        matched_lines(FOLLOW_UP_SECRETS, written),
        matched_lines(FOLLOW_UP_SECRETS, meant),
        matched_lines(MARKED_SECRETS, written),
        slash_lines(text),
        slash_lines(DECORATION.sub("", text)),
        value_lines(rows),
        column_lines(rows),
    )


def numbered_secret_lines(lines: Sequence[str]) -> Iterator[int]:
    numbers = [number for number, line in enumerate(lines) if line.strip()]
    text = joined_spaces("\n".join(lines[number] for number in numbers))
    return (numbers[number] for number in secret_lines(text))


def named_lines(written_lines: Sequence[str]) -> frozenset[int]:
    lines = [VARIABLE_AS_COMPLETE_VALUE.sub(r"\1\2-", line) for line in written_lines]
    cleaned =[INVISIBLE_OR_ESCAPE.sub("", line) for line in lines]
    found = set(numbered_secret_lines(lines))
    if cleaned != list(lines):
        found.update(numbered_secret_lines(cleaned))
    return frozenset(found)


def raw_secret(line: str) -> Optional[str]:
    return next((name for name, pattern in RAW_SECRETS if pattern.search(line)), None)


def random_secret(line: str) -> Optional[str]:
    tokens = re.split(r"[\s=]+", line)
    return "long random text" if any(looks_random(token.strip("\"'`,.()")) for token in tokens) else None


def secrets_of(lines: Sequence[str]) -> Iterator[Optional[str]]:
    named = named_lines(lines)
    for index, line in enumerate(lines):
        named_here = "named secret" if index in named else None
        yield raw_secret(line) or named_here or random_secret(line)


def secret_in(text: str) -> Optional[str]:
    return next(filter(None, secrets_of(text.split("\n"))), None)


def shown_note(root: Path, key: str) -> str:
    if secret_in(key) is None:
        return key
    folder = "/".join(key.split("/")[:2])
    names = sorted(path.relative_to(root).as_posix() for path in (root / folder).rglob("*.md"))
    return f"note {names.index(f'{key}.md') + 1} of {folder}"


def command_clean(arguments: Sequence[str]) -> None:
    for argument in arguments:
        name, separator, value = argument.partition("=")
        field = name if separator and name in TEXT_FIELDS else "an argument"
        text = argument if field == "an argument" else value
        require_length(field, text, MAX_CLAIM_CHARACTERS if field == "claim" else MAX_TEXT_CHARACTERS)
        secret = secret_in(text) or secret_in(argument)
        if secret:
            raise Refusal(f"{field} has a possible secret ({secret}); the text is not shown")


def require_length(name: str, text: str, limit: int, advice: str = "") -> None:
    if len(text) > limit:
        raise Refusal(f"{name} has {len(text)} characters; {limit} is the limit{advice}")


def require_clean(name: str, text: str, limit: int = MAX_TEXT_CHARACTERS) -> None:
    require_length(name, text, limit)
    secret = secret_in(text)
    if secret:
        raise Refusal(f"{name} has a possible secret ({secret}); the text is not shown")
    if any(unicodedata.category(mark) in ("Cc", "Cf", "Cs", "Zl", "Zp") for mark in text):
        raise Refusal(f"{name} has a control or direction character")


def date_of(name: str, text: str) -> dt.date:
    if re.fullmatch(DATE, text):
        try:
            return dt.date.fromisoformat(text)
        except ValueError:
            pass
    raise Refusal(f"{name} is not a date in the form YYYY-MM-DD")


def past_date(name: str, text: str) -> str:
    if date_of(name, text) > TODAY:
        raise Refusal(f"{name} is in the future: {text}")
    return text


def source_of(origin: str) -> str:
    if origin.startswith("note:"):
        return "note"
    if origin.startswith("task:"):
        return origin.split("/")[0]
    if not origin.startswith("https://"):
        return origin
    host, _, path = re.split(r"[?#]", origin.removeprefix("https://"))[0].partition("/")
    path = re.sub(r"^([^/]+/.+?)/(?:-/)?(?:blob|raw)/[^/]+/", r"\1/blob/", path)
    return f"https://{host.removesuffix(':443').lower()}/{path.rstrip('/')}"


def told_by_user(line: Evidence) -> bool:
    return line.how is How.TOLD and line.origin == USER_ORIGIN


def is_disputed(evidence: Sequence[Evidence]) -> bool:
    against = [index for index, line in enumerate(evidence) if line.sign is Sign.AGAINST]
    if not against:
        return False
    newest_doubt = max(evidence[index].date for index in against)
    return not any(
        line.sign is Sign.FOR and (line.how is How.SEEN or told_by_user(line)) and line.date >= newest_doubt
        for line in evidence[against[-1] + 1 :]
    )


def sources_of(evidence: Sequence[Evidence]) -> frozenset[str]:
    return frozenset(source_of(line.origin) for line in evidence if line.sign is Sign.FOR and line.how is not How.HEARD)


def level_of(kind: Kind, evidence: Sequence[Evidence], ended: bool) -> Level:
    if ended:
        return Level.REPLACED
    if kind is Kind.QUESTION:
        return Level.OPEN
    if is_disputed(evidence):
        return Level.DISPUTED
    support = [line for line in evidence if line.sign is Sign.FOR]
    if any(line.how is How.SEEN or (kind is Kind.DECISION and told_by_user(line)) for line in support):
        return Level.CONFIRMED
    sources = sources_of(evidence)
    if len(sources) >= 2:
        return Level.CONFIRMED
    return Level.REPORTED if sources else Level.UNVERIFIED


def claim_level(tenant: Tenant, claim: Claim) -> Level:
    return level_of(claim.kind, claim.evidence, bool(claim.ended) or claim.id in tenant.replaced_ids)


def is_past_review(claim: Claim) -> bool:
    return bool(claim.review_by) and claim.review_by < TODAY.isoformat()


def reason_unknown(kind: Kind, text: str) -> bool:
    return kind in (Kind.DECISION, Kind.LESSON) and " because " not in fold(text)


def describe(tenant: Tenant, claim: Claim) -> str:
    review = f" (review {claim.review_by})" if is_past_review(claim) else ""
    reason = " (reason unknown)" if reason_unknown(claim.kind, claim.text) else ""
    return f"{claim.id} {claim_level(tenant, claim).value}{review}{reason}: {claim.text}"


def render(claim: Claim) -> str:
    front = (
        ("kind", claim.kind.value),
        ("subject", claim.subject),
        ("claim", claim.text),
        ("valid_from", claim.valid_from),
        ("replaces", claim.replaces),
        ("review_by", claim.review_by),
        ("ended", claim.ended),
    )
    lines = ["---", *(f"{name}: {value}" for name, value in front if value), "---"]
    lines += [line.line() for line in claim.evidence]
    lines += claim.differences
    return "\n".join(lines) + "\n"


def parse_claim(key: str, content: str) -> Claim:
    lines = content.removesuffix("\n").split("\n")
    if lines[0] != "---":
        raise DamagedForm("no front matter")
    if "---" not in lines[1:]:
        raise DamagedForm("front matter not closed")
    close = lines.index("---", 1)
    front: dict[str, str] = {}
    for line in lines[1:close]:
        name, separator, value = line.partition(": ")
        known = name in ("kind", "subject", "claim", "valid_from", "replaces", "review_by", "ended")
        if not separator or not known or name in front:
            raise DamagedForm("bad front matter line")
        front = {**front, name: value}
    for name in ("kind", "subject", "claim", "valid_from"):
        if not front.get(name):
            raise DamagedForm(f"missing {name}")
    if front["kind"] not in {kind.value for kind in Kind}:
        raise DamagedForm("incorrect kind")
    if front["subject"] != key.split("/")[2]:
        raise DamagedForm("the subject differs from the folder")
    evidence: list[Evidence] = []
    differences: list[str] = []
    for line in lines[close + 1 :]:
        match = EVIDENCE_LINE.fullmatch(line)
        if match:
            evidence.append(Evidence(Sign(match[1]), match[2], How(match[3]), match[4], match[5] or ""))
        elif DIFFERENT_LINE.fullmatch(line):
            differences.append(line)
        else:
            raise DamagedForm("bad evidence line")
    if not evidence:
        raise DamagedForm("no evidence line")
    return Claim(
        key=key,
        kind=Kind(front["kind"]),
        subject=front["subject"],
        text=front["claim"],
        valid_from=front["valid_from"],
        evidence=tuple(evidence),
        replaces=front.get("replaces", ""),
        review_by=front.get("review_by", ""),
        ended=front.get("ended", ""),
        differences=tuple(differences),
    )


def read_claim(root: Path, key: str) -> Claim:
    if not CLAIM_KEY.fullmatch(key):
        raise DamagedForm("invalid claim key")
    try:
        return parse_claim(key, (root / f"{key}.md").read_text(encoding="utf-8"))
    except UnicodeDecodeError as error:
        raise DamagedForm("not UTF-8 text") from error


def refuse_links(root: Path, relative: str) -> None:
    walked = root
    for segment in relative.split("/"):
        walked = walked / segment
        if walked.is_symlink():
            raise Refusal(f"symbolic link in the store path: {walked.relative_to(root)}")


def read_notes(root: Path, name: str) -> Tenant:
    claims: list[Claim] = []
    damaged: list[str] = []
    refuse_links(root, f"{name}/claims")
    for path in sorted((root / name / "claims").glob("*/*.md")):
        if path.is_symlink() or path.parent.is_symlink() or path.name.startswith("."):
            continue
        key = path.relative_to(root).as_posix().removesuffix(".md")
        try:
            claims.append(read_claim(root, key))
        except DamagedForm:
            damaged.append(key)
    replaced_ids = frozenset(replaced for claim in claims for replaced in claim.replaced_names)
    return Tenant(root, name, tuple(claims), tuple(damaged), replaced_ids)


def has_every_successor(tenant: Tenant) -> bool:
    identifiers = {claim.id for claim in tenant.claims}
    return all(claim.ended.split()[-1] in identifiers for claim in tenant.claims if claim.ended)


def read_tenant(root: Path, name: str) -> Tenant:
    tenant = read_notes(root, name)
    for _ in range(READ_ATTEMPTS - 1):
        if has_every_successor(tenant):
            break
        tenant = read_notes(root, name)
    return tenant


def listed_subjects(tenant: Tenant) -> frozenset[str]:
    refuse_links(tenant.root, f"{tenant.name}/subjects")
    return frozenset(
        match[1]
        for path in (tenant.root / tenant.name / "subjects").glob("*.md")
        if not path.is_symlink() and (match := SUBJECT_NOTE.fullmatch(path.name))
    )


def require_subject(tenant: Tenant, subject: str) -> None:
    require_clean("subject", subject)
    if subject not in listed_subjects(tenant):
        raise Refusal("the subject is not in the list of this tenant; it is not shown")


def current_claims(tenant: Tenant, subject: str) -> list[Claim]:
    return [
        claim
        for claim in tenant.claims
        if claim.subject == subject and claim_level(tenant, claim) is not Level.REPLACED
    ]


def damaged_in(tenant: Tenant, subject: str) -> list[str]:
    return [key for key in tenant.damaged if key.split("/")[2] == subject]


def checked_evidence(how: str, origin: str, note: str, date: str) -> Evidence:
    if how not in {value.value for value in How}:
        raise Refusal(f"how must be one of {', '.join(value.value for value in How)}")
    require_clean("origin", origin)
    require_clean("note", note)
    if not ORIGIN.fullmatch(origin):
        raise Refusal(
            f"the claim has no valid origin; use {USER_ORIGIN}, note:<name>, task:<id>/<path>, or https://<host>/<path>"
        )
    unchecked = origin == USER_ORIGIN or origin.startswith("note:") or not SEEN_RESULT.search(note)
    if How(how) is How.SEEN and unchecked:
        raise Refusal('seen needs a task: or https: origin, and note="<check> => <result>"')
    return Evidence(Sign.FOR, past_date("date", date or TODAY.isoformat()), How(how), origin, note)


def require_claim_form(kind: Kind, text: str, needs_reason: bool) -> None:
    require_clean("claim", text, MAX_CLAIM_CHARACTERS)
    if text != text.strip() or len(words_of(text)) < MIN_CLAIM_WORDS:
        raise Refusal("the claim is not a sentence")
    if has_two_sentences(text):
        raise Refusal("the claim has two sentences; make two claims")
    if (kind is Kind.QUESTION) != text.endswith("?"):
        raise Refusal('a question, and only a question, ends with "?"')
    if needs_reason and kind is Kind.LESSON and not LESSON_FORM.match(fold(text)):
        raise Refusal('a lesson has the form "When X, do Y, because Z"')
    if needs_reason and reason_unknown(kind, text):
        raise Refusal('a decision gives its reason with "because"')


def require_undamaged(tenant: Tenant, subject: str) -> None:
    damaged = damaged_in(tenant, subject)
    if damaged:
        raise Refusal(f"a note of the subject is damaged; correct it first: {', '.join(damaged)}")


def same_claim(tenant: Tenant, subject: str, text: str) -> Optional[Claim]:
    matches = (claim for claim in current_claims(tenant, subject) if normal_form(claim.text) == normal_form(text))
    return next(matches, None)


def require_new_claim(tenant: Tenant, subject: str, text: str) -> None:
    require_undamaged(tenant, subject)
    present = same_claim(tenant, subject, text)
    if present:
        raise Refusal(f"the claim is already in the store\n  {tenant.name}/{describe(tenant, present)}")


def claim_with_id(tenant: Tenant, identifier: str) -> Optional[Claim]:
    return next((claim for claim in tenant.claims if claim.id == identifier), None)


def ended_suffix(claim: Claim) -> str:
    return f" ({claim.ended})" if claim.ended else ""


def free_id(tenant: Tenant, subject: str, text: str, revived_from: str) -> str:
    identifier = claim_id(subject, text)
    holder = claim_with_id(tenant, identifier)
    if holder and revived_from and normal_form(holder.text) == normal_form(text):
        identifier = claim_id(subject, text, f"\n{revived_from}")
        holder = claim_with_id(tenant, identifier)
    if not holder:
        return identifier
    if normal_form(holder.text) != normal_form(text):
        raise Refusal(f"the key {identifier} is in use by a different claim; change one word")
    if revived_from:
        raise Refusal(f"{tenant.name}/{identifier} was this claim from this date; give a different valid_from")
    raise Refusal(
        f"{tenant.name}/{identifier} was this claim, and it is replaced{ended_suffix(holder)}; "
        "use replace on the current claim"
    )


def declared_different(text: str) -> dict[str, str]:
    declared: dict[str, str] = {}
    require_length("different", text, MAX_TEXT_CHARACTERS)
    for part in filter(None, (piece.strip() for piece in text.split("|"))):
        require_clean("different", part)
        identifier, _, reason = part.partition(": ")
        if not re.fullmatch("[0-9a-f]{8}", identifier) or len(reason.split()) < MIN_REASON_WORDS:
            raise Refusal('different needs "<id>: <reason of three words or more>"')
        declared = {**declared, identifier: reason}
    return declared


def require_not_similar(tenant: Tenant, subject: str, text: str, declared: dict[str, str]) -> None:
    scored = [(similarity(text, claim.text), claim) for claim in current_claims(tenant, subject)]
    similar = [
        claim
        for score, claim in sorted(scored, key=lambda pair: (-pair[0], pair[1].id))
        if score >= SIMILAR_VALUE
    ]
    unnamed = [claim for claim in similar if claim.id not in declared]
    if unnamed:
        printed = "".join(f"\n  {tenant.name}/{describe(tenant, claim)}" for claim in unnamed)
        raise Refusal(
            "similar claims exist; confirm, contradict or replace one, "
            f'or give different="<id>: <reason>" for each{printed}'
        )
    if set(declared) - {claim.id for claim in similar}:
        raise Refusal("different names a claim that is not similar")


def checked_kind(text: str) -> Kind:
    if text not in {kind.value for kind in Kind}:
        raise Refusal(f"kind must be one of {', '.join(kind.value for kind in Kind)}")
    return Kind(text)


def new_claim(
    tenant: Tenant, subject: str, request: AddRequest, imported: bool = False, replaces: str = ""
) -> Claim:
    evidence = checked_evidence(request.how, request.origin, request.note, request.date)
    require_subject(tenant, subject)
    kind = checked_kind(request.kind)
    finished_task_lesson = kind is Kind.LESSON and evidence.origin.startswith("task:")
    require_claim_form(kind, request.claim, needs_reason=not (imported or finished_task_lesson))
    require_new_claim(tenant, subject, request.claim)
    valid_from = past_date("valid_from", request.valid_from or evidence.date)
    identifier = free_id(tenant, subject, request.claim, valid_from if replaces else "")
    declared = declared_different(request.different)
    require_not_similar(tenant, subject, request.claim, declared)
    review_by = request.review_by
    if review_by:
        date_of("review_by", review_by)
    elif evidence.how is How.HEARD:
        review_by = (TODAY + dt.timedelta(days=UNVERIFIED_DAYS)).isoformat()
    return Claim(
        key=f"{tenant.name}/claims/{subject}/{identifier}",
        kind=kind,
        subject=subject,
        text=request.claim,
        valid_from=valid_from,
        evidence=(evidence,),
        replaces=replaces,
        review_by=review_by,
        differences=tuple(f"~ {TODAY.isoformat()} {identifier} {reason}" for identifier, reason in declared.items()),
    )


def git(root: Path, *arguments: str) -> subprocess.CompletedProcess[str]:
    return subprocess.run(["git", "-C", str(root), *arguments], capture_output=True, text=True, errors="replace")


def require_git(root: Path, *arguments: str) -> None:
    result = git(root, *arguments)
    if result.returncode:
        raise Refusal(f"git {arguments[0]} failed; the text of Git is not shown")


def temporary_path(path: Path) -> Path:
    return path.with_name(f".{path.name}.tmp")


def write_in_one_step(path: Path, content: str) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    temporary_path(path).write_text(content, encoding="utf-8")
    os.replace(temporary_path(path), path)


def restore_pending_write(root: Path, git_dir: Path) -> None:
    marker = git_dir / PENDING_WRITE
    lock = git_dir / "index.lock"
    if lock.exists():
        raise Refusal(
            f"{lock} blocks the repair of an interrupted write; "
            "remove this file only when no git command runs on the store"
        )
    for relative in marker.read_text(encoding="utf-8").split("\n"):
        temporary_path(root / relative).unlink(missing_ok=True)
        require_git(root, "reset", "-q", "--", relative)
        if git(root, "cat-file", "-e", f"HEAD:{relative}").returncode == 0:
            require_git(root, "checkout", "-q", "HEAD", "--", relative)
        else:
            (root / relative).unlink(missing_ok=True)
    marker.unlink()


def write_claims(
    root: Path, git_dir: Path, claims: Sequence[Claim], message: str, removed: Sequence[str] = ()
) -> None:
    written = [f"{claim.key}.md" for claim in claims]
    paths = [*written, *removed]
    for relative in paths:
        refuse_links(root, relative)
    write_in_one_step(git_dir / PENDING_WRITE, "\n".join(paths))
    try:
        for claim, relative in zip(claims, written):
            write_in_one_step(root / relative, render(claim))
        for relative in removed:
            (root / relative).unlink()
        require_git(root, "add", "--", *paths)
        require_git(root, "commit", "-q", "-m", message, "--", *paths)
    except (OSError, Refusal) as error:
        restore_pending_write(root, git_dir)
        raise Refusal("the commit failed; the store did not change") from error
    (git_dir / PENDING_WRITE).unlink()


def parse_fields(pairs: Sequence[str], known: frozenset[str]) -> dict[str, str]:
    values: dict[str, str] = {}
    for pair in pairs:
        name, separator, value = pair.partition("=")
        if not separator or not re.fullmatch("[a-z_]+", name):
            raise Refusal("each argument after the subject has the form name=value")
        if name not in known:
            raise Refusal(f"unknown field; the fields are: {', '.join(sorted(known))}")
        if name in values:
            raise Refusal(f"the field is given two times: {name}")
        values = {**values, name: value}
    return values


def limit_of(values: dict[str, str], default: int) -> int:
    text = values.get("limit", str(default))
    if not re.fullmatch("[1-9][0-9]{0,8}", text):
        raise Refusal("limit must be a number of tokens, 1 or more")
    return int(text)


def token_cost(line: str) -> int:
    return len(line.encode()) // BYTES_PER_TOKEN + 1


def within_limit(lines: Sequence[str], limit: int) -> list[str]:
    spent = 0
    for count, line in enumerate(lines):
        spent += token_cost(line)
        if spent > limit:
            return list(lines[:count])
    return list(lines)


def cut_to_limit(lines: Sequence[str], limit: int, advice: str = "use a higher limit") -> list[str]:
    if len(within_limit(lines, limit)) == len(lines):
        return list(lines)
    longest_more_line = f"{len(lines)} more; {advice}"
    shown = within_limit(lines, limit - token_cost(longest_more_line))
    return [*shown, f"{len(lines) - len(shown)} more; {advice}"]


ADD_FIELDS = frozenset(field.name for field in fields(AddRequest))


def origin_is_absent(data_dir: str, origin: str) -> bool:
    return origin.startswith("task:") and not os.path.exists(f"{data_dir}/{origin.removeprefix('task:')}")


def command_add(arguments: Sequence[str]) -> None:
    root, git_dir, data_dir, name, subject, *pairs = arguments
    request = AddRequest(**parse_fields(pairs, ADD_FIELDS))
    tenant = read_tenant(Path(root), name)
    claim = new_claim(tenant, subject, request)
    write_claims(tenant.root, Path(git_dir), [claim], f"add {claim.key}")
    if origin_is_absent(data_dir, request.origin):
        print(f"the origin is not in this home: {request.origin}", file=sys.stderr)
    print(f"added {name}/{describe(tenant, claim)}")


def is_repeat(claim: Claim, evidence: Evidence) -> bool:
    doubts = [index for index, line in enumerate(claim.evidence) if line.sign is Sign.AGAINST]
    newest_doubt = max((claim.evidence[index].date for index in doubts), default="")
    confirms_again = evidence.sign is Sign.FOR and bool(doubts) and evidence.date >= newest_doubt
    source = (evidence.sign, evidence.how, source_of(evidence.origin))
    return any(
        (line.sign, line.how, source_of(line.origin)) == source
        and (not confirms_again or (index > doubts[-1] and line.date >= newest_doubt))
        for index, line in enumerate(claim.evidence)
    )


def with_evidence(claim: Claim, evidence: Evidence, review_by: str) -> Claim:
    keeps_date = evidence.sign is Sign.AGAINST or evidence.how is How.HEARD
    return replace(
        claim,
        evidence=(*claim.evidence, evidence),
        review_by=review_by or (claim.review_by if keeps_date else ""),
    )


def locate_claim(tenant: Tenant, reference: str) -> Claim:
    for key in tenant.damaged:
        if reference in (key, f"{tenant.name}/{key.rsplit('/', 1)[1]}"):
            raise Refusal(f"damaged note: {key}; run check")
    for claim in tenant.claims:
        if reference in (claim.key, f"{tenant.name}/{claim.id}"):
            return claim
    raise Refusal("no claim with this id or key; give <scope>/<id> or a claim key")


def require_current(tenant: Tenant, claim: Claim) -> None:
    if claim_level(tenant, claim) is Level.REPLACED:
        raise Refusal(f"{tenant.name}/{claim.id} is replaced{ended_suffix(claim)}")


def require_open_to_evidence(tenant: Tenant, claim: Claim, evidence: Evidence) -> None:
    require_current(tenant, claim)
    if claim.kind is Kind.QUESTION:
        raise Refusal(f"{tenant.name}/{claim.id} is a question; replace it with its answer")
    if is_repeat(claim, evidence):
        raise Refusal(f"{source_of(evidence.origin)} is already a source of {tenant.name}/{claim.id}; it is one source")


def add_evidence_line(sign: Sign, verb: str, arguments: Sequence[str]) -> None:
    root, git_dir, data_dir, name, reference, *pairs = arguments
    known = {"how", "origin", "date", "note"} | ({"review_by"} if sign is Sign.FOR else set())
    values = parse_fields(pairs, frozenset(known))
    how, origin, note = values.get("how", ""), values.get("origin", ""), values.get("note", "")
    if sign is Sign.AGAINST and (how not in (How.SEEN.value, How.TOLD.value) or not note):
        raise Refusal("a contradiction needs how=seen or how=told, and a note")
    tenant = read_tenant(Path(root), name)
    claim = locate_claim(tenant, reference)
    evidence = replace(checked_evidence(how, origin, note, values.get("date", "")), sign=sign)
    if values.get("review_by"):
        date_of("review_by", values["review_by"])
    require_open_to_evidence(tenant, claim, evidence)
    changed = with_evidence(claim, evidence, values.get("review_by", ""))
    write_claims(tenant.root, Path(git_dir), [changed], f"{verb} {claim.key}")
    if origin_is_absent(data_dir, origin):
        print(f"the origin is not in this home: {origin}", file=sys.stderr)
    print(f"{name}/{claim.id} {claim_level(tenant, claim).value} -> {claim_level(tenant, changed).value}")


def command_confirm(arguments: Sequence[str]) -> None:
    add_evidence_line(Sign.FOR, "confirm", arguments)


def command_contradict(arguments: Sequence[str]) -> None:
    add_evidence_line(Sign.AGAINST, "contradict", arguments)


def has_line(claim: Claim, evidence: Evidence) -> bool:
    return any(replace(line, note=evidence.note) == evidence for line in claim.evidence)


def require_end_after_start(tenant: Tenant, claim: Claim, ended: str) -> None:
    if ended < claim.valid_from:
        raise Refusal(
            f"{tenant.name}/{claim.id}: the end date {ended} is before the valid_from {claim.valid_from}; "
            "leave out date, or give a later valid_from for a new claim"
        )


def duplicate_successor(
    tenant: Tenant, present: Claim, request: AddRequest, evidence: Evidence
) -> tuple[Claim, list[Claim]]:
    require_claim_form(present.kind, request.claim, needs_reason=False)
    if request.kind and checked_kind(request.kind) is not present.kind:
        raise Refusal(f"{tenant.name}/{present.id} has the same words and the kind {present.kind.value}")
    if request.review_by:
        date_of("review_by", request.review_by)
    if present.kind is Kind.QUESTION or has_line(present, evidence):
        return present, []
    joined = with_evidence(present, evidence, request.review_by)
    return joined, [joined]


def command_replace(arguments: Sequence[str]) -> None:
    root, git_dir, data_dir, name, reference, *pairs = arguments
    request = AddRequest(**parse_fields(pairs, ADD_FIELDS))
    tenant = read_tenant(Path(root), name)
    old = locate_claim(tenant, reference)
    require_current(tenant, old)
    if request.how == How.HEARD.value:
        raise Refusal("replace needs how=seen or how=told; write a doubt as a question")
    evidence = checked_evidence(request.how, request.origin, request.note, request.date)
    if claim_level(tenant, old) is Level.DISPUTED and is_disputed((*old.evidence, evidence)):
        raise Refusal(
            f"{name}/{old.id} is disputed; replace needs how=seen, or how=told origin=user, "
            "not older than the contradiction"
        )
    if normal_form(request.claim) == normal_form(old.text):
        raise Refusal("the new claim is the same as the old claim")
    require_undamaged(tenant, old.subject)
    others = replace(tenant, claims=tuple(claim for claim in tenant.claims if claim.key != old.key))
    present = same_claim(others, old.subject, request.claim)
    if present:
        successor, added = duplicate_successor(others, present, request, evidence)
        ended = evidence.date
    else:
        as_new = replace(request, kind=request.kind or old.kind.value)
        successor = new_claim(others, old.subject, as_new, replaces=old.id)
        added, ended = [successor], successor.valid_from
    require_end_after_start(tenant, old, ended)
    written = [replace(old, ended=f"{ended} {successor.id}"), *added]
    write_claims(tenant.root, Path(git_dir), written, f"replace {old.key}")
    if origin_is_absent(data_dir, request.origin):
        print(f"the origin is not in this home: {request.origin}", file=sys.stderr)
    print(f"{name}/{old.id} replaced by {name}/{describe(others, successor)}")


def joined_claim(tenant: Tenant, claim: Claim, request: AddRequest, evidence: Evidence) -> Optional[Claim]:
    if checked_kind(request.kind) is not claim.kind:
        raise Refusal(f"{tenant.name}/{claim.id} has the same words and the kind {claim.kind.value}")
    if has_line(claim, evidence) or is_repeat(claim, evidence):
        return None
    if claim.kind is Kind.QUESTION:
        raise Refusal(f"{tenant.name}/{claim.id} is a question; replace it with its answer")
    added = with_evidence(claim, evidence, request.review_by)
    was_disputed = claim_level(tenant, claim) is Level.DISPUTED
    if was_disputed and claim_level(tenant, added) is not Level.DISPUTED:
        raise Refusal(f"{tenant.name}/{claim.id} is disputed; only confirm or replace can close it")
    return added


def imported_claim(tenant: Tenant, subject: str, request: AddRequest) -> tuple[Optional[Claim], bool]:
    evidence = checked_evidence(request.how, request.origin, request.note, request.date)
    require_claim_form(checked_kind(request.kind), request.claim, needs_reason=False)
    if request.review_by:
        date_of("review_by", request.review_by)
    if request.valid_from:
        past_date("valid_from", request.valid_from)
    require_undamaged(tenant, subject)
    present = same_claim(tenant, subject, request.claim)
    if present:
        return joined_claim(tenant, present, request, evidence), False
    return new_claim(tenant, subject, request, imported=True), True


def unique_fields(pairs: list[tuple[str, object]]) -> dict[str, object]:
    if len({name for name, _ in pairs}) != len(pairs):
        raise Refusal("the line gives a field two times")
    return dict(pairs)


def load_line(text: str) -> object:
    try:
        return json.loads(text, object_pairs_hook=unique_fields)
    except (ValueError, RecursionError) as error:
        raise Refusal("the line is not JSON") from error


def claim_line(data: object) -> tuple[str, AddRequest]:
    known = ADD_FIELDS | {"subject"}
    if not isinstance(data, dict) or set(data) - known or not all(isinstance(value, str) for value in data.values()):
        raise Refusal("the line has an unknown field or a value that is not text")
    missing = [name for name in ("subject", "kind", "claim", "how", "origin", "date") if not data.get(name)]
    if missing:
        raise Refusal(f"the line has no {', '.join(missing)}")
    return data["subject"], AddRequest(**{name: value for name, value in data.items() if name != "subject"})


def parse_list_line(text: str) -> tuple[str, AddRequest]:
    return claim_line(load_line(text))


def read_pieces(
    path: Path, key: str, view: Callable[[list[str]], Iterable[str]] = iter
) -> tuple[list[tuple[str, str]], list[str]]:
    try:
        text = path.read_text(encoding="utf-8")
    except UnicodeDecodeError as error:
        shown = shown_note(path.parents[key.count("/")], key)
        raise Refusal(f"{shown} is not UTF-8 text; correct the note first") from error
    require_length("the note", text, MAX_TEXT_CHARACTERS, "; read the file")
    lines = list(view(text.split("\n")))
    if lines[0] != "---" or "---" not in lines[1:]:
        raise Refusal(f"no front matter in {shown_note(path.parents[key.count('/')], key)}; correct the note first")
    close = lines.index("---", 1)
    pieces: list[tuple[str, str]] = []
    empty: list[str] = []
    for line in filter(str.strip, lines[1:close]):
        match = PIECE_FIELD.fullmatch(line)
        if not match:
            pieces.append(("line", line.strip()))
        elif (match[2] or "").strip():
            pieces.append((match[1], match[2].strip()))
        else:
            empty.append(match[1])
    pieces += [("body", line.strip()) for line in lines[close + 1 :] if line.strip()]
    return pieces, empty


def hidden_line(line: str, secret: str) -> str:
    notice = f"possible secret ({secret}); the text is not shown; read the file"
    field = PIECE_FIELD.fullmatch(line)
    return f"{field[1]}: {notice}" if field and not secret_in(field[1]) else notice


def holds_no_value(line: str) -> bool:
    field = PIECE_FIELD.fullmatch(line)
    return line.strip() == "---" or bool(field) and not (field[2] or "").strip()


def masked(lines: Sequence[str]) -> Iterator[str]:
    in_private_key = False
    for line, found in zip(lines, secrets_of(lines)):
        secret = "private key" if in_private_key else found
        if secret == "private key":
            in_private_key = not PRIVATE_KEY_END.search(line)
        yield hidden_line(line, secret) if secret and not holds_no_value(line) else line


def command_mask(arguments: Sequence[str]) -> None:
    text = Path(arguments[0]).read_bytes().decode("utf-8", "surrogateescape")
    require_length("the note", text, MAX_TEXT_CHARACTERS, "; read the file")
    sys.stdout.buffer.write("\n".join(masked(text.split("\n"))).encode("utf-8", "surrogateescape"))


def command_pieces(arguments: Sequence[str]) -> None:
    root, key = arguments
    pieces, empty = read_pieces(Path(root) / f"{key}.md", key, masked)
    for number, (name, value) in enumerate(pieces, 1):
        print(f"{number} {name}: {value}")
    print(f"empty fields: {', '.join(empty) or 'none'}")


def parse_move_line(text: str, shown: str, piece_count: int) -> tuple[frozenset[int], Union[str, tuple[str, AddRequest]]]:
    data = load_line(text)
    if not isinstance(data, dict):
        raise Refusal("the line is not a JSON object")
    numbers = data.get("pieces")
    if not isinstance(numbers, list) or not numbers or not all(type(number) is int for number in numbers):
        raise Refusal("pieces is a list of piece numbers")
    absent = [number for number in numbers if not 1 <= number <= piece_count]
    if absent:
        raise Refusal(f"{shown} has no piece {absent[0]}")
    rest = {name: value for name, value in data.items() if name != "pieces"}
    if "leave_out" not in rest:
        return frozenset(numbers), claim_line(rest)
    reason = rest["leave_out"]
    if len(rest) > 1:
        raise Refusal("a line with leave_out has no other field")
    if not isinstance(reason, str) or len(reason.split()) < MIN_REASON_WORDS:
        raise Refusal("leave_out needs a reason of three words or more")
    require_clean("leave_out", reason)
    return frozenset(numbers), reason


def moved_claim(tenant: Tenant, key: str, subject: str, request: AddRequest) -> tuple[Optional[Claim], bool]:
    present = same_claim(tenant, subject, request.claim)
    claim, is_new = imported_claim(tenant, subject, request)
    linked = claim or present
    if key in linked.replaced_names:
        return claim, is_new
    return replace(linked, replaces=" ".join((*linked.replaced_names, key))), is_new


def require_committed_note(root: Path, key: str) -> None:
    relative = f"{key}.md"
    refuse_links(root, relative)
    untracked = git(root, "ls-files", "--error-unmatch", "--", relative).returncode
    if untracked or git(root, "status", "--porcelain", "--", relative).stdout:
        shown = shown_note(root, key)
        raise Refusal(f"{shown} has a change without a commit; commit it or remove the change first")


def command_move(arguments: Sequence[str]) -> None:
    root, git_dir, data_dir, name, key, list_path = arguments
    require_committed_note(Path(root), key)
    pieces, _ = read_pieces(Path(root) / f"{key}.md", key)
    shown = shown_note(Path(root), key)
    lines: list[tuple[int, frozenset[int], Union[str, tuple[str, AddRequest]]]] = []
    for number, line in enumerate(list_lines(Path(list_path)), 1):
        if not line.strip():
            continue
        try:
            lines.append((number, *parse_move_line(line, shown, len(pieces))))
        except Refusal as error:
            raise Refusal(f"line {number}: {error}; nothing changed") from error
    named = frozenset().union(*(numbers for _, numbers, _ in lines))
    missing = [f"{number} ({piece[0]})" for number, piece in enumerate(pieces, 1) if number not in named]
    if missing:
        raise Refusal(f"{shown}: pieces without a line: {', '.join(missing)}; nothing changed")
    tenant = read_tenant(Path(root), name)
    changed: dict[str, Claim] = {}
    outcomes: Counter[str] = Counter()
    reasons: list[str] = []
    for number, numbers, proposed in lines:
        if isinstance(proposed, str):
            outcomes["left"] += 1
            reasons.append(f"left out {','.join(map(str, sorted(numbers)))}: {proposed}")
            continue
        subject, request = proposed
        try:
            claim, is_new = moved_claim(tenant, key, subject, request)
        except Refusal as error:
            raise Refusal(f"line {number}: {error}; nothing changed") from error
        outcomes["new" if is_new else "joined"] += 1
        if origin_is_absent(data_dir, request.origin):
            print(f"the origin is not in this home: {request.origin}", file=sys.stderr)
        if claim:
            changed[claim.key] = claim
            tenant = replace(tenant, claims=(*(c for c in tenant.claims if c.key != claim.key), claim))
    counts = f"{outcomes['new']} new claims, {outcomes['joined']} joined, {outcomes['left']} left out"
    message = f"move {key}: {len(pieces)} pieces, {counts}"
    body = "\n".join([message, "", *reasons]) if reasons else message
    write_claims(tenant.root, Path(git_dir), list(changed.values()), body, removed=[f"{key}.md"])
    print(f"moved {shown}: {len(pieces)} pieces = all named; {counts}")


def command_moved(arguments: Sequence[str]) -> None:
    root, key = arguments
    name = key.partition("/")[0]
    tenant = read_tenant(Path(root), name)
    identifiers = sorted(claim.id for claim in tenant.claims if key in claim.replaced_names)
    if not identifiers:
        raise Refusal("no note for the key; a key has the form <scope>/<folder>/<name>")
    moved = " ".join(f"{name}/{identifier}" for identifier in identifiers)
    raise Refusal(f"no note for the key: {key}; moved to {moved}")


def read_mapping(tenant: Tenant, path: Path) -> dict[str, str]:
    subjects = listed_subjects(tenant)
    mapping: dict[str, str] = {}
    for number, line in enumerate(path.read_text(encoding="utf-8-sig", errors="surrogateescape").splitlines(), 1):
        if not line.strip():
            continue
        old_name, separator, subject = line.partition("\t")
        require_clean("a name in the mapping", old_name)
        require_clean("a subject in the mapping", subject)
        if not separator or not old_name or subject not in subjects:
            raise Refusal(f"the mapping has a line without a subject of the store: line {number}")
        if mapping.get(old_name, subject) != subject:
            raise Refusal(f"the mapping gives two subjects for one name: line {number}; the name is not shown")
        mapping = {**mapping, old_name: subject}
    return mapping


def list_lines(path: Path) -> list[str]:
    text = path.read_text(encoding="utf-8-sig", errors="surrogateescape")
    return text.removesuffix("\n").split("\n") if text else []


def command_import(arguments: Sequence[str]) -> int:
    root, git_dir, data_dir, name, list_path, *mapping_path = arguments
    tenant = read_tenant(Path(root), name)
    mapping = read_mapping(tenant, Path(mapping_path[0])) if mapping_path else {}
    subjects = listed_subjects(tenant)
    lines = list_lines(Path(list_path))
    changed: frozenset[str] = frozenset()
    outcomes: Counter[str] = Counter()
    unmapped: Counter[str] = Counter()
    refusals: list[str] = []
    for number, line in enumerate(lines, 1):
        try:
            old_name, request = parse_list_line(line)
            require_clean("subject", old_name)
            subject = mapping.get(old_name, old_name)
            if subject not in subjects:
                unmapped[old_name] += 1
                continue
            claim, is_new = imported_claim(tenant, subject, request)
        except Refusal as error:
            refusals.append(f"line {number}: {' '.join(str(error).splitlines())}")
            continue
        outcomes["accepted" if is_new else "joined"] += 1
        outcomes["absent"] += origin_is_absent(data_dir, request.origin)
        if claim is None:
            outcomes["unchanged"] += 1
            continue
        changed = changed | {claim.key}
        tenant = replace(tenant, claims=(*(other for other in tenant.claims if other.key != claim.key), claim))
    refused = len(refusals) + sum(unmapped.values())
    summary = f"lines {len(lines)} = accepted {outcomes['accepted']} + joined {outcomes['joined']} + refused {refused}"
    if changed:
        written = [claim for claim in tenant.claims if claim.key in changed]
        write_claims(tenant.root, Path(git_dir), written, f"import {summary}")
    print(summary)
    print(f"joined without a change: {outcomes['unchanged']}")
    if outcomes["absent"]:
        print(f"origins not in this home: {outcomes['absent']}")
    if unmapped:
        print(f"subjects without a mapping: {len(unmapped)} names, {sum(unmapped.values())} lines")
        for old_name, count in sorted(unmapped.items(), key=lambda item: (-item[1], item[0])):
            print(f"  {count}\t{old_name}")
    for refusal in refusals:
        print(refusal)
    return 1 if refused else 0


def command_brief(arguments: Sequence[str]) -> None:
    root, name, subject, *pairs = arguments
    limit = limit_of(parse_fields(pairs, frozenset({"limit"})), BRIEF_TOKENS)
    tenant = read_tenant(Path(root), name)
    require_subject(tenant, subject)
    claims = sorted(
        current_claims(tenant, subject),
        key=lambda claim: (LEVEL_ORDER.index(claim_level(tenant, claim)), claim.id),
    )
    hidden = [c for c in claims if claim_level(tenant, c) is Level.UNVERIFIED and is_past_review(c)]
    shown = [claim for claim in claims if claim not in hidden]
    header = f"{name}/{subject} {TODAY.isoformat()}: {len(shown)} claims"
    notes = [f"damaged note: {key}" for key in damaged_in(tenant, subject)]
    if hidden:
        notes = [*notes, f"hidden unverified claims past the review date: {len(hidden)}"]
    room = limit - sum(token_cost(line) for line in (header, *notes))
    claim_lines = cut_to_limit([describe(tenant, claim) for claim in shown], room)
    print("\n".join([header, *claim_lines, *notes]))


def claim_overlap(wanted: set[str], claim: Claim) -> int:
    return len(wanted & set(content_words(f"{claim.text} {claim.subject.replace('-', ' ')}")))


def note_keys(root: Path, name: str) -> Iterator[str]:
    top = root / name
    for folder, folders, files in os.walk(top):
        if Path(folder) == top and "claims" in folders:
            folders.remove("claims")
        for file in files:
            path = Path(folder, file)
            key = path.relative_to(root).as_posix().removesuffix(".md")
            if file.endswith(".md") and not path.is_symlink() and all(map(KEY_SEGMENT.fullmatch, key.split("/"))):
                yield key


def note_counts(root: Path, name: str, words: set[str]) -> dict[str, int]:
    counts = {}
    for key in note_keys(root, name):
        text = (root / f"{key}.md").read_text(encoding="utf-8", errors="replace")
        lines = text.split("\n")
        if key.split("/")[1] in OLD_FOLDERS:
            if len(text) > MAX_TEXT_CHARACTERS:
                print(f"fm-context: {shown_note(root, key)} has more than {MAX_TEXT_CHARACTERS} characters; "
                      "the search reads its key only", file=sys.stderr)
                lines = []
            lines = [line for line, shown in zip(lines, masked(lines)) if line == shown]
        searched = "\n".join([key, *lines]).lower()
        counts[key] = sum(word in searched for word in words)
    return counts


def command_search(arguments: Sequence[str]) -> None:
    root, name, with_claims, text = arguments
    counts = note_counts(Path(root), name, set(SEARCH_WORD.findall(text.lower())))
    if with_claims == "yes":
        wanted = set(content_words(text))
        found = find_claims(read_tenant(Path(root), name), text, False)[0]
        counts.update({claim.key: claim_overlap(wanted, claim) for claim in found})
    ranked = sorted((key for key, count in counts.items() if count), key=lambda key: (-counts[key], key))
    print("".join(f"{key}\n" for key in ranked[:SEARCH_LIMIT]), end="")


def find_claims(tenant: Tenant, question: str, with_replaced: bool) -> tuple[list[Claim], int]:
    wanted = set(content_words(question))
    ranked: list[tuple[int, int, str, Claim]] = []
    hidden = 0
    for claim in tenant.claims:
        level = claim_level(tenant, claim)
        common = claim_overlap(wanted, claim)
        if not common or (level is Level.REPLACED and not with_replaced):
            continue
        if level is Level.UNVERIFIED and is_past_review(claim) and not with_replaced:
            hidden += 1
            continue
        ranked.append((-common, LEVEL_ORDER.index(level), claim.key, claim))
    return [entry[-1] for entry in sorted(ranked, key=lambda entry: entry[:-1])], hidden


def command_find(arguments: Sequence[str]) -> None:
    root, name, *words = arguments
    options = [word for word in words if re.match("[a-z_]+=", word)]
    question = " ".join(word for word in words if word not in options)
    values = parse_fields(options, frozenset({"limit", "replaced"}))
    limit = limit_of(values, FIND_TOKENS)
    if values.get("replaced", "yes") != "yes":
        raise Refusal("replaced takes only yes")
    if not question:
        raise Refusal("find needs one or more words")
    tenant = read_tenant(Path(root), name)
    matches, hidden = find_claims(tenant, question, "replaced" in values)
    lines = [f"{describe(tenant, claim)} [{claim.subject}]" for claim in matches]
    shown = cut_to_limit(lines, limit, "use other words or a higher limit")
    if hidden:
        shown = [*shown, f"hidden unverified claims past the review date: {hidden}; use replaced=yes"]
    for line in shown:
        print(line)


def review_claim(tenant: Tenant, claim: Claim) -> Iterator[str]:
    name = f"{tenant.name}/{claim.id}"
    level = claim_level(tenant, claim)
    if level is Level.DISPUTED:
        doubt = [line for line in claim.evidence if line.sign is Sign.AGAINST][-1]
        yield f"disputed {name}: {doubt.note}"
    if reason_unknown(claim.kind, claim.text):
        yield f"reason-unknown {name}"
    if is_past_review(claim):
        yield f"review {name}: {level.value}, date {claim.review_by}"
    sources = len(sources_of(claim.evidence))
    if claim.kind is Kind.LESSON and level is Level.CONFIRMED and sources >= READY_SOURCES:
        yield f"ready {name}: {sources} sources"
    for difference in claim.differences:
        _, date, identifier, reason = difference.split(" ", 3)
        yield f"stated-different {name} {identifier} {date}: {reason}"


def declares_different(claim: Claim, other: Claim) -> bool:
    return any(difference.split(" ", 3)[2] == other.id for difference in claim.differences)


def possible_duplicates(tenant: Tenant, claims: Sequence[Claim]) -> Iterator[str]:
    for first, second in combinations(sorted(claims, key=lambda claim: claim.id), 2):
        if first.subject != second.subject or declares_different(first, second) or declares_different(second, first):
            continue
        if similarity(first.text, second.text) >= REVIEW_SIMILAR_VALUE:
            yield f"similar {tenant.name}/{first.id} {tenant.name}/{second.id}"


def command_review(arguments: Sequence[str]) -> None:
    root, name = arguments
    tenant = read_tenant(Path(root), name)
    current = [claim for claim in tenant.claims if claim_level(tenant, claim) is not Level.REPLACED]
    lines = [line for claim in current for line in review_claim(tenant, claim)]
    lines += possible_duplicates(tenant, current)
    for line in [*sorted(lines), *(f"damaged {key}" for key in sorted(tenant.damaged))]:
        print(line)


def command_locate(arguments: Sequence[str]) -> None:
    root, reference = arguments
    name = reference.partition("/")[0]
    tenant = read_tenant(Path(root), name)
    claim = locate_claim(tenant, reference)
    print(f"{claim.key}\t{claim_level(tenant, claim).value}")


def command_defects(arguments: Sequence[str]) -> None:
    (root,) = arguments
    for key in sys.stdin.read().splitlines():
        if (Path(root) / f"{key}.md").is_symlink():
            continue
        try:
            read_claim(Path(root), key)
        except DamagedForm as defect:
            print(f"{key}\t{defect}")


def command_repair(arguments: Sequence[str]) -> None:
    root, git_dir = arguments
    restore_pending_write(Path(root), Path(git_dir))
    print(
        "fm-context: an earlier write was interrupted; look for its claim before you write it again",
        file=sys.stderr,
    )


COMMANDS = {
    "clean": command_clean,
    "add": command_add,
    "confirm": command_confirm,
    "contradict": command_contradict,
    "replace": command_replace,
    "brief": command_brief,
    "find": command_find,
    "search": command_search,
    "review": command_review,
    "import": command_import,
    "mask": command_mask,
    "pieces": command_pieces,
    "move": command_move,
    "moved": command_moved,
    "locate": command_locate,
    "defects": command_defects,
    "repair": command_repair,
}


def main(arguments: Sequence[str]) -> int:
    try:
        return COMMANDS[arguments[0]](arguments[1:]) or 0
    except Refusal as error:
        print(f"fm-context: {error}", file=sys.stderr)
        return 1
    except OSError as error:
        print(f"fm-context: cannot read or write a file ({error.strerror}); its name is not shown", file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
