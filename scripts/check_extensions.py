#!/usr/bin/env python3
"""Checks every extension before it can reach main, which is what the Heme store installs from.

  check_extensions.py static [--base REF]   read files only; never runs extension code
  check_extensions.py run --heme PATH       build and start every extension

These checks catch mistakes and point reviewers at risky code. They cannot prove an extension is safe.
"""

import argparse
import json
import os
import re
import subprocess
import sys
import tempfile
import tomllib
import unicodedata
from pathlib import Path

ID_RE = re.compile(r"[a-z0-9][a-z0-9-]{0,63}")
VERSION_RE = re.compile(r"(0|[1-9]\d*)\.(0|[1-9]\d*)\.(0|[1-9]\d*)")
BUILD_RE = re.compile(r"blood build [a-z0-9_]+(?:\.[a-z0-9_]+)+ --release -o (bin/[a-z0-9-]+)")
PATH_RE = re.compile(r"[A-Za-z0-9._/-]+")

TEXT_TYPES = {".blood", ".json", ".lock", ".lua", ".md", ".svg", ".toml", ".txt"}
IMAGE_TYPES = {".png": b"\x89PNG\r\n\x1a\n", ".jpg": b"\xff\xd8\xff", ".jpeg": b"\xff\xd8\xff", ".icns": b"icns"}
TEXT_NAMES = {".gitignore", "LICENSE"}
MAX_TEXT = 256 * 1024
MAX_IMAGE = 1024 * 1024

CATALOG_REPO = {
    "repo": "xchrisbailey/heme-extensions",
    "repo_url": "https://github.com/xchrisbailey/heme-extensions",
    "install_script_url": "https://raw.githubusercontent.com/xchrisbailey/heme-extensions/main/install.sh",
}
ENTRY_KEYS = {"id", "name", "version", "icon", "description", "category", "runtime", "requirements", "permissions", "commands"}
COMMAND_KEYS = {"id", "title", "keyword"}
VIEWS = {"list", "detail", "form", "none"}
FILTERS = {"heme", "extension"}

SECRETS = {
    "a private key": r"-----BEGIN (?:[A-Z]+ )*PRIVATE KEY-----",
    "a GitHub token": r"\b(?:gh[pousr]_[A-Za-z0-9]{36,}|github_pat_[A-Za-z0-9_]{50,})",
    "an AWS access key": r"\b(?:AKIA|ASIA)[A-Z0-9]{16}\b",
    "a Slack token": r"\bxox[abeprs]-[A-Za-z0-9-]{20,}",
    "a Google API key": r"\bAIza[A-Za-z0-9_-]{35}",
    "a Stripe key": r"\b[rs]k_live_[A-Za-z0-9]{20,}",
    "an OpenAI or Anthropic key": r"\bsk-(?:ant-|proj-)[A-Za-z0-9_-]{20,}",
}

SCRIPT_FLAG_RE = re.compile(r"-[A-Za-z]{0,2}[ce]|--eval|--command")
INTERPRETERS = {"sh", "bash", "zsh", "dash", "ksh", "fish", "osascript", "python", "python3", "perl", "ruby", "node", "bun", "deno"}
HIDES_CALLS = {"_G", "getfenv", "setfenv", "rawget"}
BLOOD_REVIEW = {
    r"\bstd\.sys\.(?:\w*Process|Command)\b": "runs other programs",
    r"\bstd\.sys\.\w*Net\b|\bstd\.(?:net|http)\b|\bhttps?\.": "uses the network",
    r"\b(?:extern|unsafe)\b": "uses foreign or unsafe code",
}


class Report:
    def __init__(self):
        self.errors = []
        self.reviews = []

    def error(self, path, message, line=1):
        self.errors.append((str(path), line, message))

    def review(self, path, message, line=1):
        self.reviews.append((str(path), line, message))

    def finish(self):
        # File names and messages come from the pull request, so they must not start a workflow command.
        def esc(value):
            return value.replace("%", "%25").replace("\r", "%0D").replace("\n", "%0A")

        def esc_path(value):
            return esc(value).replace(":", "%3A").replace(",", "%2C")

        ci = os.environ.get("GITHUB_ACTIONS") == "true"
        for level, title, found in (("warning", "Needs review", self.reviews), ("error", "Failed", self.errors)):
            for path, line, message in sorted(set(found)):
                if ci:
                    print(f"::{level} file={esc_path(path)},line={line},title={title}::{esc(message)}")
                else:
                    print(f"{level}: {path!r}:{line}: {message!r}" if not (path + message).isprintable() else f"{level}: {path}:{line}: {message}")
        summary = os.environ.get("GITHUB_STEP_SUMMARY")
        if summary and self.reviews:
            with open(summary, "a", encoding="utf-8") as out:
                out.write("### Look at these before merging\n\n")
                for path, line, message in sorted(set(self.reviews)):
                    out.write(f"- `{ascii(path)[1:-1].replace('`', '')}:{line}` {message}\n")
        print(f"{len(set(self.errors))} errors, {len(set(self.reviews))} to review")
        return 1 if self.errors else 0


def git(root, *args):
    return subprocess.run(["git", "-C", str(root), *args], check=True, capture_output=True).stdout


def git_paths(root, *args):
    return [os.fsdecode(p) for p in git(root, *args, "-z").split(b"\0") if p]


def repo_files(root):
    return sorted(set(git_paths(root, "ls-files", "--cached", "--others", "--exclude-standard")))


def line_of(text, offset):
    return text.count("\n", 0, offset) + 1


# Files


def hidden_character(char):
    code = ord(char)
    # Emoji need the zero-width joiner and the two presentation selectors.
    if char in "\n\t\r" or code in (0x200D, 0xFE0E, 0xFE0F):
        return False
    return unicodedata.category(char) in ("Cc", "Cf", "Co", "Cn") or 0xFE00 <= code <= 0xFE0D or 0xE0100 <= code <= 0xE01EF


def check_file(root, path, report):
    """Returns the text of a valid text file, or None."""
    full = root / path
    if not PATH_RE.fullmatch(path):
        report.error(path, "File names may only use letters, digits, dots, hyphens and underscores")
        return None
    if full.is_symlink():
        report.error(path, "Symlinks are not allowed")
        return None
    if not full.is_file():
        report.error(path, "Only regular files are allowed (no submodules)")
        return None

    size = full.stat().st_size
    magic = IMAGE_TYPES.get(full.suffix.lower())
    if magic:
        if size > MAX_IMAGE:
            report.error(path, "Images must be 1 MB or smaller")
        if not full.read_bytes().startswith(magic):
            report.error(path, f"This is not a real {full.suffix} image")
        return None
    if full.suffix not in TEXT_TYPES and full.name not in TEXT_NAMES:
        report.error(path, "This file type is not allowed in an extension; commit source, not binaries")
        return None
    if size > MAX_TEXT:
        report.error(path, "Text files must be 256 KB or smaller")
        return None
    try:
        text = full.read_bytes().decode("utf-8")
    except UnicodeDecodeError:
        report.error(path, "This file is not UTF-8 text")
        return None
    for offset, char in enumerate(text):
        if hidden_character(char):
            report.error(path, f"Hidden character U+{ord(char):04X}", line_of(text, offset))
            return None
    return text


def check_secrets(root, path, report):
    full = root / path
    if full.is_symlink() or not full.is_file():
        return
    text = full.read_bytes().decode("utf-8", "replace")
    for name, pattern in SECRETS.items():
        for match in re.finditer(pattern, text):
            report.error(path, f"This looks like {name}; remove it and revoke it", line_of(text, match.start()))


# Manifests and catalog


def is_text(value):
    return isinstance(value, str) and value.strip() != ""


def check_raw_line(path, text, key, value, report):
    # install.sh and the store read these keys line by line, not as TOML. Any other spelling could show
    # reviewers one value while users run another.
    found = [n for n, line in enumerate(text.splitlines(), 1) if re.match(rf"\s*[\"']?{key}\b", line)]
    lines = text.splitlines()
    if value is None:
        for number in found:
            report.error(path, f"Unexpected {key} line", number)
    elif len(found) != 1 or lines[found[0] - 1] != f'{key} = "{value}"':
        report.error(path, f'{key} must appear once, written exactly as {key} = "..."', found[0] if found else 1)


def check_manifest(root, ext_id, files, texts, report):
    folder = f"extensions/{ext_id}"
    path = f"{folder}/extension.toml"
    text = texts.get(path)
    if text is None:
        report.error(path, "Missing or unreadable extension.toml")
        return None
    try:
        manifest = tomllib.loads(text)
    except tomllib.TOMLDecodeError as err:
        report.error(path, f"Not valid TOML: {err}")
        return None

    if type(manifest.get("api")) is not int or manifest["api"] != 1:
        report.error(path, "api must be 1")
    if manifest.get("id") != ext_id:
        report.error(path, "id must match the folder name")
    if not is_text(manifest.get("name")):
        report.error(path, "name must be text")

    entry, build, runtime = manifest.get("entry"), manifest.get("build"), manifest.get("runtime")
    has_package = f"{folder}/package.blood" in files
    if not isinstance(entry, str) or ".." in entry.split("/") or entry.startswith("/"):
        report.error(path, "entry must be a path inside the extension folder")
        return None
    check_raw_line(path, text, "entry", entry, report)
    if runtime == "lua" and not has_package:
        kind = "lua"
        if build is not None:
            report.error(path, "Lua extensions must not have a build command")
        if f"{folder}/{entry}" not in texts or not entry.endswith(".lua"):
            report.error(path, "entry must be a .lua file in the extension folder")
        check_raw_line(path, text, "build", None, report)
    elif runtime == "exec" and has_package:
        kind = "blood"
        match = BUILD_RE.fullmatch(build) if isinstance(build, str) else None
        if not match or match.group(1) != entry:
            report.error(path, "build must be exactly: blood build <package>.main --release -o <entry>, with entry under bin/")
        check_raw_line(path, text, "build", build, report)
        if f"{folder}/{entry}" in files:
            report.error(path, "Do not commit the built program; it would be installed without being built from source")
        package = texts.get(f"{folder}/package.blood") or ""
        for match in re.finditer(r"\b(ffi|allow_ffi|grants)\b", package):
            report.error(f"{folder}/package.blood", f"{match.group(1)} is not allowed: it can change what the build runs", line_of(package, match.start()))
        for match in re.finditer(r"\bsource\s*:\s*(?!\.Blood\b)", package):
            report.review(f"{folder}/package.blood", "Uses a dependency from outside Blood", line_of(package, match.start()))
    else:
        report.error(path, "Only Lua extensions and Blood extensions (runtime = \"exec\" with package.blood) are supported")
        return None

    commands = manifest.get("commands")
    if not isinstance(commands, list) or not commands or not all(isinstance(c, dict) for c in commands):
        report.error(path, "At least one [[commands]] entry is required")
        return None
    out = []
    for command in commands:
        keyword = command.get("keyword", "")
        if not is_text(command.get("id")) or not is_text(command.get("title")) or not isinstance(keyword, str) or re.search(r"\s", keyword):
            report.error(path, "Each command needs an id, a title and a keyword without spaces")
            return None
        if command.get("view", "list") not in VIEWS or command.get("filter", "heme") not in FILTERS:
            report.error(path, f"Command {command['id']} has an unknown view or filter")
        out.append((command["id"], command["title"], keyword))
    keywords = [k for _, _, k in out if k]
    if len({i for i, _, _ in out}) != len(out) or len(set(keywords)) != len(keywords):
        report.error(path, "Command ids and keywords must be unique")
    return {"name": manifest.get("name"), "runtime": kind, "commands": out, "permissions": manifest.get("permissions")}


def unique_keys(pairs):
    out = dict(pairs)
    if len(out) != len(pairs):
        raise ValueError("a key is used twice in one object")
    return out


def check_catalog(text, report):
    path = "extensions.json"
    try:
        catalog = json.loads(text, object_pairs_hook=unique_keys)
        entries = catalog["extensions"]
        ids = [entry["id"] for entry in entries]
    except (ValueError, KeyError, TypeError) as err:
        report.error(path, f"Not a valid catalog: {err}")
        return {}
    if {k: v for k, v in catalog.items() if k != "extensions"} != CATALOG_REPO:
        report.error(path, "Only the extensions list may change")
    if len({str(i) for i in ids}) != len(ids):
        report.error(path, "Each extension may be listed once")

    out = {}
    for entry in entries:
        label = f"Entry {entry['id']!r}"
        # An extra field such as download_url would make the store install something that is not in this repo.
        if set(entry) != ENTRY_KEYS:
            report.error(path, f"{label} must have exactly these fields: {', '.join(sorted(ENTRY_KEYS))}")
            continue
        commands = entry["commands"]
        if not all(is_text(entry[k]) for k in ENTRY_KEYS - {"commands", "permissions"}) or not isinstance(commands, list):
            report.error(path, f"{label} has an empty or wrong field")
            continue
        if not all(isinstance(c, dict) and set(c) == COMMAND_KEYS for c in commands):
            report.error(path, f"{label} commands must have exactly: id, keyword, title")
            continue
        if not VERSION_RE.fullmatch(entry["version"]):
            report.error(path, f"{label} version must look like 1.2.3")
            continue
        out[entry["id"]] = entry
    return out


def check_versions(root, base, changed, catalog, report):
    try:
        old = {e["id"]: e["version"] for e in json.loads(git(root, "show", f"{base}:extensions.json"))["extensions"]}
    except (subprocess.CalledProcessError, ValueError, KeyError, TypeError):
        report.error("extensions.json", "Could not read the catalog from the base branch")
        return
    for ext_id in changed & old.keys() & catalog.keys():
        before, after = (tuple(map(int, v.split("."))) for v in (old[ext_id], catalog[ext_id]["version"]))
        if after <= before:
            report.error("extensions.json", f"{ext_id} changed, so its version must be higher than {old[ext_id]}; otherwise users are not offered the update")


# Lua and Blood source

LUA_RE = re.compile(
    r"""(?P<skip>\s+|--\[(?P<c>=*)\[.*?\](?P=c)\]|--[^\n]*)
      | (?P<long>\[(?P<l>=*)\[.*?\](?P=l)\])
      | (?P<string>"(?:\\.|[^"\\\n])*"|'(?:\\.|[^'\\\n])*')
      | (?P<name>[A-Za-z_]\w*)
      | (?P<number>\d[\w.]*)
      | (?P<op>\.\.\.|\.\.|[=~<>]=|.)""",
    re.S | re.X,
)
ESCAPES = {"n": "\n", "t": "\t", "r": "\r", "a": "\a", "b": "\b", "f": "\f", "v": "\v"}


def lua_tokens(text):
    out = []
    for match in LUA_RE.finditer(text):
        kind, value = match.lastgroup, match.group()
        if match.group("skip") is not None:
            continue
        if match.group("long") is not None:
            level = len(match.group("l")) + 2
            kind, value = "string", value[level:-level]
        elif match.group("string") is not None:
            # Decoded so that "\45c" is seen as "-c".
            kind = "string"
            value = re.sub(
                r"\\(\d{1,3}|.)",
                lambda m: chr(int(m[1])) if m[1].isdigit() else ESCAPES.get(m[1], m[1]),
                value[1:-1],
                flags=re.S,
            )
        else:
            kind = next(k for k in ("name", "number", "op") if match.group(k) is not None)
        out.append((kind, value, line_of(text, match.start())))
    return out


def lua_constants(tokens):
    """Names that are only ever set once, to a plain string."""
    values = [(k, v) for k, v, _ in tokens] + [("end", "")] * 4
    assigned, constant = {}, set()
    for i, (kind, value) in enumerate(values):
        if (kind, value) == ("op", "="):
            j = i - 1
            while j >= 0 and values[j][0] == "name":
                assigned[values[j][1]] = assigned.get(values[j][1], 0) + 1
                if values[j - 1] != ("op", ","):
                    break
                j -= 2
            if values[i - 1][0] == "name" and values[i - 2] == ("name", "local") and values[i + 1][0] == "string":
                after = values[i + 2]
                if after[0] in ("name", "end") or after == ("op", ";"):
                    constant.add(values[i - 1][1])
        elif (kind, value) in (("name", "function"), ("name", "for")):
            stop = {")"} if value == "function" else {"in", "="}
            j = i + 1
            while j < len(tokens) and values[j][1] not in stop:
                if values[j][0] == "name":
                    assigned[values[j][1]] = assigned.get(values[j][1], 0) + 2
                j += 1
    return {name for name in constant if assigned.get(name) == 1}


def check_lua(path, text, report):
    tokens = lua_tokens(text)
    constants = lua_constants(tokens)
    values = [(k, v) for k, v, _ in tokens] + [("end", "")] * 4

    def fixed(token):
        return token[0] == "string" or (token[0] == "name" and token[1] in constants)

    for i, (kind, value, line) in enumerate(tokens):
        before = values[i - 1] if i else ("end", "")
        after = values[i + 1]
        if kind == "name":
            if value in HIDES_CALLS or (value == "heme" and after != ("op", ".") and before != ("op", ".")):
                report.error(path, f"Do not use {value} this way: it hides what the extension calls. Write heme.<function> directly", line)
            elif value == "heme" and values[i + 2] == ("name", "http"):
                report.review(path, "Uses the network", line)
            elif value == "heme" and values[i + 2] == ("name", "run") and values[i + 3] != ("op", "("):
                report.review(path, "Stores heme.run under another name", line)
            elif value == "cmd" and after == ("op", "=") and before in (("op", "{"), ("op", ",")) and not fixed(values[i + 2]):
                report.review(path, "Runs a program whose name is computed", line)
        elif kind == "string":
            if SCRIPT_FLAG_RE.fullmatch(value):
                inline = before[1] in ("{", ",", "(", ";") and after == ("op", ",") and fixed(values[i + 2]) and values[i + 3][1] in (",", "}", ")", ";")
                if not inline:
                    report.error(path, f"The script after {value} must be a fixed string. Pass data as separate arguments after it", line)
            if value.rsplit("/", 1)[-1] in INTERPRETERS:
                report.review(path, f"Runs {value}", line)
            if re.search(r"\bdo\s+script\b|\bkeystroke\b", value):
                report.review(path, "Types text into another app; check that values cannot contain control characters", line)
            if re.search(r"\bdo\s+shell\s+script\b", value):
                report.review(path, "Runs a shell command from AppleScript", line)
            if re.search(r"(?:^|/)security$|keychain", value, re.I):
                report.review(path, "May read the Keychain", line)


def check_blood(path, text, report):
    for pattern, reason in BLOOD_REVIEW.items():
        match = re.search(pattern, text)
        if match:
            report.review(path, reason[0].upper() + reason[1:], line_of(text, match.start()))


# Permissions

SETTING_RE = re.compile(r"\$setting:[a-z][a-z0-9_]*")
FROM_ENV_RE = re.compile(r"\$env:[A-Z_][A-Z0-9_]*(/.+)?")
PATH_CHARS_RE = re.compile(r"[\w ./~+@()-]+")
HOST_RE = re.compile(r"(?:\*\.(?=[^.]+\.))?(?:[a-z0-9](?:[a-z0-9-]*[a-z0-9])?\.)*[a-z0-9](?:[a-z0-9-]*[a-z0-9])?")
RUN_RE = re.compile(r"(?:/[A-Za-z0-9_+-][A-Za-z0-9_.+-]*)+")
ENV_RE = re.compile(r"[A-Z_][A-Z0-9_]*")
COMMAND_RE = re.compile(r"[A-Za-z0-9_+][A-Za-z0-9_.+-]*")
APP_RE = re.compile(r"[A-Za-z0-9][\w .()+&-]*")
SCHEME_RE = re.compile(r"[a-z][a-z0-9+.-]*:")
PROGRAM_RE = re.compile(r"(?<![\w~/.$-])/(?:usr/(?:local/)?|opt/homebrew/)?(?:s?bin|libexec)/[A-Za-z0-9_.+-]*[A-Za-z0-9_+-]")
TOO_BROAD = {"/", "/private", "/system", "/users", "/volumes", "~", "~/library"}
# An extension that can write here could give itself more access.
HEME_FOLDERS = ("~/.config/heme", "~/library/application support/heme", "~/library/caches/heme")


def file_problem(value, writing):
    if SETTING_RE.fullmatch(value):
        return None
    from_env = FROM_ENV_RE.fullmatch(value)
    rest = (from_env.group(1) or "/x") if from_env else value
    if not PATH_CHARS_RE.fullmatch(rest) or not rest.startswith(("/", "~/")):
        return "must start with ~/, /, $setting:<name> or $env:<NAME>, without wildcards"
    if any(part in ("", ".", "..") for part in rest.lstrip("~").split("/")[1:]):
        return "must be a plain path without . or .. or a trailing slash"
    if from_env:
        return None
    # macOS treats ~/Library and ~/library as the same folder.
    lower = value.lower()
    if lower in TOO_BROAD or lower.startswith("/users/"):
        return "is too broad or names one person's home; list the exact folders, starting with ~/"
    if writing and any(f"{lower}/".startswith(f"{h}/") or h.startswith(f"{lower}/") for h in HEME_FOLDERS):
        return "would let the extension change Heme or other extensions"
    return None


def run_problem(value):
    if value == "/usr/bin/open":
        return "does not work within limits; return an open, reveal or launch effect instead"
    return None if RUN_RE.fullmatch(value) else "must be the full path of a program"


def launch_problem(value):
    if value in ("http:", "https:", "mailto:"):
        return "never needs to be listed"
    if value in ("file:", "javascript:", "data:"):
        return "is not allowed"
    if SETTING_RE.fullmatch(value) or SCHEME_RE.fullmatch(value) or APP_RE.fullmatch(value):
        return None
    return "must be the name of an app, a kind of link such as obsidian:, or $setting:<name>"


PERMISSION_LISTS = {
    "read": lambda v: file_problem(v, False),
    "write": lambda v: file_problem(v, True),
    "http": lambda v: None if HOST_RE.fullmatch(v) else "must be a site name such as api.example.com or *.example.com",
    "run": run_problem,
    "env": lambda v: None if ENV_RE.fullmatch(v) else "must be the name of an environment variable",
    "terminal": lambda v: None if COMMAND_RE.fullmatch(v) or RUN_RE.fullmatch(v) else "must be the name or full path of a program",
    "launch": launch_problem,
}


def check_permissions(path, permissions, report):
    if not isinstance(permissions, dict):
        report.error(path, "permissions must be a table")
        return False
    before = len(report.errors)
    for key in sorted(permissions.keys() - PERMISSION_LISTS.keys() - {"network", "calendar", "full_access"}):
        report.error(path, f"Unknown permission {key!r}")
    for key in ("network", "calendar"):
        if type(permissions.get(key, False)) is not bool:
            report.error(path, f"{key} must be true or false")
    if "full_access" in permissions:
        reason = permissions["full_access"]
        if not isinstance(reason, str) or not reason.isprintable() or not 10 <= len(reason.strip()) <= 200:
            report.error(path, "full_access must be a reason, 10 to 200 characters long")
        if len(permissions) > 1:
            report.error(path, "full_access already allows everything, so list nothing else")
    for key, problem_with in PERMISSION_LISTS.items():
        values = permissions.get(key, [])
        if not isinstance(values, list) or not all(isinstance(v, str) for v in values):
            report.error(path, f"{key} must be a list of text")
            continue
        if len(set(values)) != len(values):
            report.error(path, f"{key} lists something twice")
        for value in values:
            problem = problem_with(value)
            if problem:
                report.error(path, f"{key} {value!r} {problem}")
    return len(report.errors) == before


def describe(permissions):
    if "full_access" in permissions:
        return f"Asks for full access: {permissions['full_access']}"
    asks = [f"{key} {', '.join(permissions[key])}" for key in PERMISSION_LISTS if permissions.get(key)]
    if permissions.get("network"):
        asks.append("any network access")
    if permissions.get("calendar"):
        asks.append("calendar events")
    return f"Asks for: {'; '.join(asks)}" if asks else "Asks for nothing"


def used_by_lua(text):
    """Programs, sites and variables named in the code, as {(permission, value): line}."""
    tokens = lua_tokens(text)
    values = [(k, v) for k, v, _ in tokens] + [("end", "")] * 5
    used = {}
    for i, (kind, value, line) in enumerate(tokens):
        if kind == "string":
            for program in PROGRAM_RE.findall(value):
                used.setdefault(("run", program), line)
        elif value == "heme" and values[i + 1] == ("op", "."):
            name = values[i + 2][1]
            if name in ("run", "http"):
                used.setdefault((name, None), line)
            elif name == "calendar_events":
                used.setdefault(("calendar", None), line)
            elif name == "env" and values[i + 4][0] == "string":
                used.setdefault(("env", values[i + 4][1]), line)
        elif value == "type" and values[i + 1] == ("op", "=") and values[i + 2] in (("string", "terminal"), ("string", "launch")):
            used.setdefault((values[i + 2][1], None), line)
        elif value == "url" and values[i + 1] == ("op", "=") and values[i + 2][0] == "string":
            # Kept whole: in "https://a.com@b.com" and "https://a.com\@b.com" the site is not a.com.
            site = re.match(r"https?://([^/?#]+)", values[i + 2][1], re.I)
            if site:
                used.setdefault(("http", re.sub(r":\d+$", "", site[1]).lower()), line)
    return used


def used_by_blood(text):
    used = {}
    for pattern, key in ((r"\bstd\.sys\.(?:\w*Process|Command)\b", ("run", None)), (r"\bstd\.sys\.\w*Net\b|\bstd\.(?:net|http)\b|\bhttps?\.", ("network", None))):
        match = re.search(pattern, text)
        if match:
            used[key] = line_of(text, match.start())
    for match in re.finditer(r'\bEnv\.var\(\s*"([^"]*)"', text):
        used.setdefault(("env", match[1]), line_of(text, match.start()))
    return used


def declared(permissions, key, value):
    allowed = permissions.get(key)
    if value is None or key in ("network", "calendar"):
        return bool(allowed)
    if key == "http":
        return any(value == a or (a.startswith("*.") and value.endswith(a[1:])) for a in allowed or [])
    return value in (allowed or []) or (key, value) == ("env", "HOME")


def check_usage(ext_id, permissions, texts, report):
    """Compares the code with what it declares. Code can hide what it uses, so only Heme can enforce this."""
    if "full_access" in permissions:
        return
    folder = f"extensions/{ext_id}/"
    seen, source = set(), ""
    for path, text in texts.items():
        if not path.startswith(folder) or not path.endswith((".lua", ".blood")):
            continue
        source += text
        for (key, value), line in (used_by_lua if path.endswith(".lua") else used_by_blood)(text).items():
            seen.add((key, value))
            if not declared(permissions, key, value):
                what = f"{value!r}" if value else "this"
                report.error(path, f"Uses {what} without declaring it under {key} in [permissions]", line)
    for key in ("run", "http", "env", "terminal", "launch"):
        for value in permissions.get(key, []):
            if value.startswith("$setting:"):
                continue
            if value.removeprefix("*.") not in source:
                report.error(f"{folder}extension.toml", f"{key} lists {value!r}, but the code never names it")
    if permissions.get("calendar") and ("calendar", None) not in seen:
        report.error(f"{folder}extension.toml", "calendar is true, but the code never uses heme.calendar_events")


def static(root, base):
    report = Report()
    files = repo_files(root)
    changed_files = set(files)
    if base:
        base = git(root, "merge-base", base, "HEAD").decode().strip()
        untracked = git_paths(root, "ls-files", "--others", "--exclude-standard")
        changed_files = set(git_paths(root, "diff", "--name-only", "--no-renames", base)) | set(untracked)
    changed = {p.split("/")[1] for p in changed_files if p.startswith("extensions/")}

    present = {p for p in files if os.path.lexists(root / p)}
    texts = {}
    for path in sorted(present):
        check_secrets(root, path, report)
        if path.startswith("extensions/") or path == "extensions.json":
            text = check_file(root, path, report)
            if text is not None:
                texts[path] = text
        if path.rsplit("/", 1)[-1] == ".gitattributes":
            report.error(path, "Git attributes can make the download differ from the reviewed files")

    ids = {p.split("/")[1] for p in present if p.startswith("extensions/")}
    catalog = check_catalog(texts.get("extensions.json", ""), report)
    for ext_id in sorted(ids | catalog.keys()):
        folder = f"extensions/{ext_id}"
        if not ID_RE.fullmatch(ext_id):
            report.error(folder, "Extension folders use lowercase letters, digits and hyphens")
            continue
        if ext_id not in ids:
            report.error("extensions.json", f"{ext_id} is listed but has no folder")
            continue
        manifest = check_manifest(root, ext_id, present, texts, report)
        entry = catalog.get(ext_id)
        if entry is None:
            report.error("extensions.json", f"{ext_id} has no valid catalog entry")
        elif manifest:
            listed = [(c["id"], c["title"], c["keyword"]) for c in entry["commands"]]
            for field, value in (("name", entry["name"]), ("runtime", entry["runtime"]), ("commands", listed), ("permissions", entry["permissions"])):
                if value != manifest[field]:
                    report.error("extensions.json", f"{ext_id} {field} does not match its extension.toml")
        if manifest is None:
            continue
        permissions = manifest["permissions"]
        if permissions is None:
            report.error(f"{folder}/extension.toml", "Add a [permissions] table; leave it empty if the extension needs nothing")
        elif check_permissions(f"{folder}/extension.toml", permissions, report):
            check_usage(ext_id, permissions, texts, report)
            report.review(f"{folder}/extension.toml", describe(permissions))
            if permissions.get("terminal"):
                report.review(f"{folder}/extension.toml", f"Can run {', '.join(permissions['terminal'])} in a terminal with no limits; check which arguments it passes")
            if (permissions.get("read") or permissions.get("env") or permissions.get("calendar")) and (permissions.get("http") or permissions.get("network")):
                report.review(f"{folder}/extension.toml", "Can read your files, variables or calendar and also reach the network, so it could send them out")

    if base:
        check_versions(root, base, changed, catalog, report)

    source = Report()
    for path, text in texts.items():
        if path.endswith(".lua"):
            check_lua(path, text, source)
        elif path.endswith(".blood"):
            check_blood(path, text, source)
    report.errors += source.errors
    # Extensions this change does not touch were reviewed when they were added.
    report.reviews = [r for r in report.reviews + source.reviews if r[0].split("/")[1:2] and r[0].split("/")[1] in changed]
    for path in sorted(changed_files) if base else []:
        if path.startswith((".github/", "scripts/")) or path == "install.sh":
            report.review(path, "Changes the checks, the release or the installer")
    return report


# Running extensions


def start(command, home):
    """Sends `initialize` and returns an error message, or None if the extension started."""
    request = {
        "jsonrpc": "2.0",
        "id": 1,
        "method": "initialize",
        "params": {"api": 1, "heme_version": "0.0.0", "extension_id": "ci", "settings": {}, "data_dir": home, "cache_dir": home, "appearance": "dark"},
    }
    try:
        done = subprocess.run(command, input=json.dumps(request) + "\n", capture_output=True, text=True, errors="replace", timeout=30, env={**os.environ, "HOME": home})
    except (OSError, subprocess.TimeoutExpired) as err:
        return f"Did not start: {err}"
    # Heme's Lua host exits with 0 even when the extension fails, so only the reply counts.
    for line in done.stdout.splitlines():
        try:
            reply = json.loads(line)
        except ValueError:
            continue
        if isinstance(reply, dict) and reply.get("id") == 1:
            if "result" in reply:
                return None
            return f"Did not start: {(reply.get('error') or {}).get('message')}"
    return f"Did not answer initialize (exit code {done.returncode}): {done.stderr.strip()[-500:]}"


def run(root, heme):
    report = Report()
    for path in sorted((root / "extensions").glob("*/extension.toml")):
        folder, label = path.parent, str(path.relative_to(root))
        manifest = tomllib.loads(path.read_text(encoding="utf-8"))
        print(f"{folder.name}", flush=True)
        command = [heme, "--extension-host", "lua", str(folder)]
        if manifest["runtime"] != "lua":
            build = manifest["build"]
            if not BUILD_RE.fullmatch(build):
                report.error(label, "Refusing to run this build command")
                continue
            (folder / "bin").mkdir(exist_ok=True)
            steps = (["blood", "check"], ["blood", "lint"], build.split(" "))
            failed = next((s for s in steps if subprocess.run(s, cwd=folder).returncode != 0), None)
            if failed:
                report.error(label, f"{' '.join(failed[:2])} failed; see the log")
                continue
            command = [str(folder / manifest["entry"])]
        with tempfile.TemporaryDirectory() as home:
            problem = start(command, home)
        if problem:
            report.error(label, problem)
    return report


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--root", type=Path, default=Path.cwd())
    modes = parser.add_subparsers(dest="mode", required=True)
    modes.add_parser("static").add_argument("--base", help="compare with this branch or commit")
    modes.add_parser("run").add_argument("--heme", default="/Applications/Heme.app/Contents/MacOS/heme")
    args = parser.parse_args()
    root = args.root.resolve()
    report = static(root, args.base) if args.mode == "static" else run(root, args.heme)
    return report.finish()


if __name__ == "__main__":
    sys.exit(main())