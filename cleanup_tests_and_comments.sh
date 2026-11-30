#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DRY_RUN=0
DO_TESTS=1
DO_COMMENTS=1

for arg in "$@"; do
  case "$arg" in
    --dry-run)
      DRY_RUN=1
      ;;
    --tests-only)
      DO_TESTS=1
      DO_COMMENTS=0
      ;;
    --comments-only)
      DO_TESTS=0
      DO_COMMENTS=1
      ;;
    *)
      echo "Usage: $0 [--dry-run] [--tests-only] [--comments-only]" >&2
      exit 1
      ;;
  esac
done

remove_test_directories() {
  python3 - "$ROOT_DIR" "$DRY_RUN" <<'PY'
import os
import re
import shutil
import sys
from pathlib import Path

root = Path(sys.argv[1]).resolve()
dry_run = sys.argv[2] == "1"

ignored_dirs = {".git", ".build", "build", "DerivedData", ".swiftpm", "xcuserdata"}
test_dir_names = {"tests", "test", "uitests", "unittests"}
test_import_re = re.compile(r"^\s*(?:@testable\s+)?import\s+(?:XCTest|Testing)\b|^\s*@Test\b", re.MULTILINE)

candidate_dirs: set[Path] = set()

for current_root, dirs, files in os.walk(root):
    dirs[:] = [
        d for d in dirs
        if d not in ignored_dirs and not d.endswith(".xcodeproj") and not d.endswith(".xcworkspace")
    ]
    cur = Path(current_root)
    lower_name = cur.name.lower()
    if lower_name in test_dir_names or lower_name.endswith("tests") or lower_name.endswith("testsupport"):
        candidate_dirs.add(cur)
        continue
    for fname in files:
        fpath = cur / fname
        lower_file = fname.lower()
        if lower_file.endswith("tests.swift") or lower_file.endswith("test.swift"):
            candidate_dirs.add(cur)
            break
        if fpath.suffix == ".swift":
            try:
                content = fpath.read_text(encoding="utf-8", errors="ignore")
            except OSError:
                continue
            if test_import_re.search(content):
                candidate_dirs.add(cur)
                break

collapsed: list[Path] = []
for d in sorted(candidate_dirs, key=lambda p: len(p.parts)):
    if d == root:
        continue
    if not any(parent in collapsed for parent in d.parents):
        collapsed.append(d)

for target in collapsed:
    rel = target.relative_to(root)
    if dry_run:
        print(f"[dry-run] Would remove test directory: {rel}")
    else:
        if target.exists():
            shutil.rmtree(target)
            print(f"Removed test directory: {rel}")
PY
}

strip_code_comments() {
  python3 - "$ROOT_DIR" "$DRY_RUN" <<'PY'
import ast
import io
import os
import sys
import tokenize
from pathlib import Path

root = Path(sys.argv[1]).resolve()
dry_run = sys.argv[2] == "1"
ignored_dirs = {".git", ".build", "build", "DerivedData", ".swiftpm", "xcuserdata"}


def strip_swift_comments(source: str, is_package_manifest: bool) -> str:
    preserved_header = ""
    body = source
    if is_package_manifest and source.startswith("// swift-tools-version:"):
        nl = source.find("\n")
        if nl == -1:
            return source
        preserved_header = source[: nl + 1]
        body = source[nl + 1 :]

    n = len(body)
    i = 0
    lines_out: list[str] = []
    cur_line: list[str] = []
    line_had_code = False
    line_had_comment = False

    mode = "NORMAL"
    str_multiline = False
    str_hashes = 0
    interp_stack: list[tuple[int, bool, int]] = []

    def finish_line() -> None:
        nonlocal cur_line, line_had_code, line_had_comment
        text = "".join(cur_line)
        if line_had_comment and not line_had_code:
            pass
        elif line_had_comment and line_had_code:
            lines_out.append(text.rstrip(" \t"))
        else:
            lines_out.append(text)
        cur_line = []
        line_had_code = False
        line_had_comment = False

    while i < n:
        if mode == "NORMAL":
            ch = body[i]
            if ch == "\n":
                finish_line()
                i += 1
                continue

            if interp_stack:
                depth, saved_multi, saved_hashes = interp_stack[-1]
                if ch == "(":
                    interp_stack[-1] = (depth + 1, saved_multi, saved_hashes)
                    cur_line.append(ch)
                    line_had_code = True
                    i += 1
                    continue
                if ch == ")":
                    if depth == 0:
                        interp_stack.pop()
                        mode = "STRING"
                        str_multiline = saved_multi
                        str_hashes = saved_hashes
                        cur_line.append(ch)
                        line_had_code = True
                        i += 1
                        continue
                    interp_stack[-1] = (depth - 1, saved_multi, saved_hashes)
                    cur_line.append(ch)
                    line_had_code = True
                    i += 1
                    continue

            if ch == "/" and i + 1 < n and body[i + 1] == "/":
                line_had_comment = True
                i += 2
                while i < n and body[i] != "\n":
                    i += 1
                continue

            if ch == "/" and i + 1 < n and body[i + 1] == "*":
                line_had_comment = True
                depth = 1
                had_nl = False
                i += 2
                while i < n and depth > 0:
                    if body[i : i + 2] == "/*":
                        depth += 1
                        i += 2
                    elif body[i : i + 2] == "*/":
                        depth -= 1
                        i += 2
                    else:
                        if body[i] == "\n":
                            had_nl = True
                        i += 1
                if had_nl:
                    if line_had_code:
                        finish_line()
                        line_had_comment = True
                else:
                    if cur_line and not cur_line[-1].isspace() and i < n and not body[i].isspace():
                        cur_line.append(" ")
                continue

            if ch == "#":
                k = 0
                while i + k < n and body[i + k] == "#":
                    k += 1
                if i + k < n and body[i + k] == '"':
                    if body[i + k : i + k + 3] == '"""':
                        delim = "#" * k + '"""'
                        cur_line.append(delim)
                        line_had_code = True
                        i += k + 3
                        mode = "STRING"
                        str_multiline = True
                        str_hashes = k
                        continue
                    else:
                        delim = "#" * k + '"'
                        cur_line.append(delim)
                        line_had_code = True
                        i += k + 1
                        mode = "STRING"
                        str_multiline = False
                        str_hashes = k
                        continue

            if ch == '"':
                if body[i : i + 3] == '"""':
                    cur_line.append('"""')
                    line_had_code = True
                    i += 3
                    mode = "STRING"
                    str_multiline = True
                    str_hashes = 0
                    continue
                else:
                    cur_line.append('"')
                    line_had_code = True
                    i += 1
                    mode = "STRING"
                    str_multiline = False
                    str_hashes = 0
                    continue

            cur_line.append(ch)
            if not ch.isspace():
                line_had_code = True
            i += 1

        else:
            hashes = "#" * str_hashes
            esc_prefix = "\\" + hashes
            esc_len = 1 + str_hashes

            if body[i : i + esc_len] == esc_prefix:
                if i + esc_len < n and body[i + esc_len] == "(":
                    token = body[i : i + esc_len + 1]
                    cur_line.append(token)
                    line_had_code = True
                    interp_stack.append((0, str_multiline, str_hashes))
                    mode = "NORMAL"
                    i += esc_len + 1
                    continue
                if i + esc_len < n and body[i + esc_len] != "\n":
                    token = body[i : i + esc_len + 1]
                    cur_line.append(token)
                    line_had_code = True
                    i += esc_len + 1
                    continue

            if str_multiline:
                close_delim = '"""' + hashes
                close_len = 3 + str_hashes
                if body[i : i + close_len] == close_delim:
                    if str_hashes == 0 and body[i : i + 4] == '""""':
                        cur_line.append('"')
                        line_had_code = True
                        i += 1
                        continue
                    cur_line.append(close_delim)
                    line_had_code = True
                    i += close_len
                    mode = "NORMAL"
                    continue
            else:
                close_delim = '"' + hashes
                close_len = 1 + str_hashes
                if body[i : i + close_len] == close_delim:
                    cur_line.append(close_delim)
                    line_had_code = True
                    i += close_len
                    mode = "NORMAL"
                    continue

            ch = body[i]
            if ch == "\n":
                lines_out.append("".join(cur_line))
                cur_line = []
                line_had_code = False
                line_had_comment = False
                i += 1
                continue
            cur_line.append(ch)
            line_had_code = True
            i += 1

    if cur_line or line_had_code or line_had_comment:
        finish_line()

    cleaned: list[str] = []
    blank_run = 0
    for ln in lines_out:
        if ln.strip() == "":
            blank_run += 1
            if blank_run <= 1 and cleaned:
                cleaned.append("")
        else:
            blank_run = 0
            cleaned.append(ln)

    while cleaned and cleaned[-1] == "":
        cleaned.pop()

    result = "\n".join(cleaned)
    if result or preserved_header:
        result = preserved_header + (result + "\n" if result else "")
    return result


def strip_yaml_comments(source: str) -> str:
    out_lines: list[str] = []
    for raw_line in source.splitlines():
        in_single = False
        in_double = False
        i = 0
        n = len(raw_line)
        cut = None
        while i < n:
            ch = raw_line[i]
            if ch == "\\" and in_double and i + 1 < n:
                i += 2
                continue
            if ch == "'" and not in_double:
                in_single = not in_single
            elif ch == '"' and not in_single:
                in_double = not in_double
            elif ch == "#" and not in_single and not in_double:
                if i == 0 or raw_line[i - 1].isspace():
                    cut = i
                    break
            i += 1
        if cut is not None:
            prefix = raw_line[:cut].rstrip()
            if prefix == "":
                continue
            out_lines.append(prefix)
        else:
            out_lines.append(raw_line)
    return "\n".join(out_lines) + "\n"


def strip_python_comments(source: str) -> str:
    shebang = ""
    lines = source.splitlines(keepends=True)
    if lines and lines[0].startswith("#!"):
        shebang = lines[0]

    comment_lines: set[int] = set()
    inline_cuts: dict[int, int] = {}
    tokens = list(tokenize.generate_tokens(io.StringIO(source).readline))
    for tok in tokens:
        if tok.type == tokenize.COMMENT:
            lineno, col = tok.start
            if lineno == 1 and shebang:
                continue
            line_text = lines[lineno - 1]
            if line_text[:col].strip() == "":
                comment_lines.add(lineno)
            else:
                inline_cuts[lineno] = col

    out: list[str] = []
    for idx, line in enumerate(lines, start=1):
        if idx in comment_lines:
            continue
        if idx in inline_cuts:
            out.append(line[: inline_cuts[idx]].rstrip() + "\n")
        else:
            out.append(line)

    candidate = "".join(out)
    ast.parse(candidate)
    return candidate


modified_count = 0
for current_root, dirs, files in os.walk(root):
    dirs[:] = [
        d for d in dirs
        if d not in ignored_dirs and not d.endswith(".xcodeproj") and not d.endswith(".xcworkspace")
    ]
    cur = Path(current_root)
    for fname in sorted(files):
        fpath = cur / fname
        if fpath.name == "cleanup_tests_and_comments.sh":
            continue
        suffix = fpath.suffix.lower()
        if suffix not in {".swift", ".yml", ".yaml", ".py"}:
            continue
        original = fpath.read_text(encoding="utf-8")
        if suffix == ".swift":
            updated = strip_swift_comments(original, is_package_manifest=(fname == "Package.swift"))
        elif suffix in {".yml", ".yaml"}:
            updated = strip_yaml_comments(original)
        elif suffix == ".py":
            updated = strip_python_comments(original)
        else:
            continue

        if updated != original:
            modified_count += 1
            rel = fpath.relative_to(root)
            if dry_run:
                print(f"[dry-run] Would strip comments from: {rel}")
            else:
                fpath.write_text(updated, encoding="utf-8")

print(f"{'[dry-run] Would update' if dry_run else 'Updated'} {modified_count} file(s).")
PY
}

if [[ "$DO_TESTS" -eq 1 ]]; then
  remove_test_directories
fi

if [[ "$DO_COMMENTS" -eq 1 ]]; then
  strip_code_comments
fi
