#!/usr/bin/env python3
"""
Swift compiler AST auditor for JustRemote.

Uses `swiftc -parse-as-library -dump-parse` (real Apple Swift compiler AST, zero external
dependencies) across `macos/Sources/` and `ios/JustRemoteiOS/` to:
  1. Extract every non-trivial numeric literal (magic number) with its AST scope and enforce
     that every magic number is registered and marked `verified` in `docs/MAGIC_NUMBERS.md`.
  2. Extract every function declaration (`func_decl`) and maintain/verify `docs/FUNCTION_REGISTRY.md`
     (including a cross-file duplicate-name watchlist to prevent under-reuse).

Usage:
  scripts/ast_audit.py --check                 # Strict CI/test check (exits non-zero on failure)
  scripts/ast_audit.py --sync-functions        # Regenerate docs/FUNCTION_REGISTRY.md from AST
  scripts/ast_audit.py --seed-magic-numbers    # Append missing magic numbers as `unverified`
  scripts/ast_audit.py --stats                 # Print concise summary counts
"""

from __future__ import annotations

import argparse
import collections
import dataclasses
import pathlib
import re
import subprocess
import sys
from typing import Dict, List, Optional, Sequence, Set, Tuple

REPO_ROOT = pathlib.Path(__file__).resolve().parent.parent
MAGIC_REGISTRY_PATH = REPO_ROOT / "docs" / "MAGIC_NUMBERS.md"
FUNCTION_REGISTRY_PATH = REPO_ROOT / "docs" / "FUNCTION_REGISTRY.md"

TARGET_ROOTS = [
    ("macOS", REPO_ROOT / "macos" / "Sources"),
    ("iOS", REPO_ROOT / "ios" / "JustRemoteiOS"),
]

# Trivial math identities and universal SI/IEC unit conversion bases (ms/us/ns/KiB).
TRIVIAL_LITERALS: Set[str] = {
    "0", "1", "2", "0.0", "0.5", "1.0", "2.0",
    "1000", "1000.0", "1000000", "1000000.0", "1000000000", "1024",
}

# Pure visual/UI layout & synthetic mock-canvas files are excluded from magic-number gating
# EXCEPT for explicit behavioral/policy/geometry scopes listed in UI_AUDITED_SCOPES below.
# Note: ALL files in macos/Sources/ and ios/JustRemoteiOS/ remain in the AST Function Registry.
MAGIC_SKIP_FILE_PREFIXES = (
    "macos/Sources/JustRemoteApp/",
    "ios/JustRemoteiOS/App/",
    "ios/JustRemoteiOS/UI/",
)
MAGIC_SKIP_EXACT_FILES = {
    "macos/Sources/JustRemoteCore/MockCaptureProvider.swift",
}
UI_AUDITED_SCOPE_PREFIXES = (
    "MacInputFocusPolicy",
    "HoverModifierKeyPolicy",
    "RemoteCanvasZoomController",
    "UnifiedFloatingPill.connectionHealth",
    "UnifiedFloatingPill.isLowQualityLink",
    "SessionView.scheduleAdaptiveVirtualDisplaySync",
)

SOURCE_FILE_RE = re.compile(r'^\(source_file "([^"]+)"')
TYPE_DECL_RE = re.compile(
    r'^\((?:class|struct|enum|protocol|actor)_decl\b[^\n]*?"([^"]+)"'
)
EXT_DECL_RE = re.compile(r'^\(extension_decl\b[^\n]*?extended_type="([^"]+)"')
FUNC_DECL_RE = re.compile(
    r'^\(func_decl\b[^\n]*?range=\[([^:\]]+):(\d+):\d+\s*-\s*line:(\d+):\d+\]\s*"([^"]+)"'
)
VAR_DECL_RE = re.compile(r'^\(var_decl\b[^\n]*?"([^"]+)"')
PATTERN_NAMED_RE = re.compile(r'\(pattern_named "([^"]+)"\)')
ENUM_ELEM_RE = re.compile(r'^\(enum_element_decl\b[^\n]*?"([^"]+)"')
ACCESS_ATTR_RE = re.compile(r'access_level=(public|internal|private|fileprivate|package|open)')
LITERAL_RE = re.compile(
    r'\((?:original_init=|raw_value_expr=)?(integer|float)_literal_expr\b[^\n]*?value="([^"]+)"'
)
RANGE_LINE_RE = re.compile(r'range=\[([^:\]]+):(\d+):\d+')


@dataclasses.dataclass(frozen=True)
class MagicOccurrence:
    file: str
    scope: str
    value: str
    line: int


@dataclasses.dataclass(frozen=True)
class FuncEntry:
    platform: str
    file: str
    scope: str
    signature: str
    start_line: int
    end_line: int
    access: str
    is_static: bool

    @property
    def line_count(self) -> int:
        return max(1, self.end_line - self.start_line + 1)

    @property
    def base_name(self) -> str:
        return self.signature.split("(", 1)[0]


@dataclasses.dataclass
class MagicRegistryRow:
    file: str
    scope: str
    value: str
    status: str
    basis: str


def list_swift_files(root: pathlib.Path) -> List[pathlib.Path]:
    return sorted(p for p in root.rglob("*.swift") if p.is_file())


def dump_parse_ast(files: Sequence[pathlib.Path]) -> str:
    if not files:
        return ""
    rel_paths = [str(p.relative_to(REPO_ROOT)) for p in files]
    cmd = ["swiftc", "-parse-as-library", "-dump-parse", *rel_paths]
    proc = subprocess.run(
        cmd,
        cwd=REPO_ROOT,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
    )
    if proc.returncode != 0:
        raise RuntimeError(
            f"swiftc -dump-parse failed (exit {proc.returncode}):\n{proc.stderr[:1200]}"
        )
    # Swift writes `-dump-parse` S-expressions to stderr.
    return proc.stderr


def should_audit_magic(rel_file: str, scope: str) -> bool:
    if rel_file in MAGIC_SKIP_EXACT_FILES:
        return False
    if any(rel_file.startswith(p) for p in MAGIC_SKIP_FILE_PREFIXES):
        return any(scope == pref or scope.startswith(pref + ".") for pref in UI_AUDITED_SCOPE_PREFIXES)
    return True


def is_exempt_literal(value: str) -> bool:
    return value in TRIVIAL_LITERALS


def parse_ast(ast_text: str, platform: str) -> Tuple[List[FuncEntry], List[MagicOccurrence]]:
    functions: List[FuncEntry] = []
    magic_numbers: List[MagicOccurrence] = []

    current_file: Optional[str] = None
    # Stack of (indent, kind, name)
    scope_stack: List[Tuple[int, str, str]] = []
    # Track indentation of `processed_init=` subtrees to avoid double-counting pattern bindings.
    skip_until_indent: Optional[int] = None
    # Pending function awaiting optional access_control_attr on immediate child line.
    pending_func: Optional[Tuple[int, FuncEntry]] = None
    # Track last pattern_named inside pattern_binding_decl so top-level/member constants get exact names.
    last_line_no: int = 1

    def flush_pending_func() -> None:
        nonlocal pending_func
        if pending_func is not None:
            functions.append(pending_func[1])
            pending_func = None

    def current_scope_label() -> str:
        parts = [name for _, kind, name in scope_stack if kind in ("type", "func", "var", "enum_case")]
        return ".".join(parts) if parts else "<top-level>"

    def current_type_label() -> str:
        parts = [name for _, kind, name in scope_stack if kind == "type"]
        return ".".join(parts) if parts else "<top-level>"

    for raw_line in ast_text.splitlines():
        if not raw_line:
            continue
        stripped = raw_line.lstrip(" ")
        indent = len(raw_line) - len(stripped)

        if skip_until_indent is not None:
            if indent > skip_until_indent:
                continue
            skip_until_indent = None

        if stripped.startswith("(processed_init="):
            skip_until_indent = indent
            continue

        # Update pending function access modifier if child attribute is present.
        if pending_func is not None:
            pf_indent, pf_entry = pending_func
            if indent <= pf_indent:
                flush_pending_func()
            else:
                m_acc = ACCESS_ATTR_RE.search(stripped)
                if m_acc and stripped.startswith("(access_control_attr"):
                    pending_func = (
                        pf_indent,
                        dataclasses.replace(pf_entry, access=m_acc.group(1)),
                    )
                elif not stripped.startswith("(") or stripped.startswith("(parameter") or stripped.startswith("(brace_stmt"):
                    flush_pending_func()

        # Pop closed scopes.
        while scope_stack and scope_stack[-1][0] >= indent:
            scope_stack.pop()

        # Track file switches.
        m_file = SOURCE_FILE_RE.match(stripped)
        if m_file:
            flush_pending_func()
            scope_stack.clear()
            current_file = m_file.group(1)
            last_line_no = 1
            continue

        if current_file is None:
            continue

        m_range = RANGE_LINE_RE.search(stripped)
        if m_range and m_range.group(1) == current_file:
            last_line_no = int(m_range.group(2))

        # Type / extension scopes.
        m_type = TYPE_DECL_RE.match(stripped)
        if m_type:
            scope_stack.append((indent, "type", m_type.group(1)))
            continue
        m_ext = EXT_DECL_RE.match(stripped)
        if m_ext:
            scope_stack.append((indent, "type", m_ext.group(1)))
            continue

        # Enum element scope (for raw values).
        m_enum = ENUM_ELEM_RE.match(stripped)
        if m_enum:
            scope_stack.append((indent, "enum_case", m_enum.group(1)))
            continue

        # Pattern binding scope (named let/var constants).
        if stripped.startswith("(pattern_binding_decl"):
            scope_stack.append((indent, "binding", ""))
            continue
        m_pat = PATTERN_NAMED_RE.search(stripped)
        if m_pat and scope_stack and scope_stack[-1][1] == "binding":
            b_indent = scope_stack[-1][0]
            scope_stack[-1] = (b_indent, "var", m_pat.group(1))
            continue

        # Function declarations (skip compiler-synthesized `$defer` blocks).
        m_func = FUNC_DECL_RE.match(stripped)
        if m_func:
            flush_pending_func()
            f_file, start_s, end_s, sig = m_func.groups()
            if f_file == current_file and not sig.startswith("$"):
                is_static = (" static" in stripped) or stripped.endswith(" static")
                entry = FuncEntry(
                    platform=platform,
                    file=current_file,
                    scope=current_type_label(),
                    signature=sig,
                    start_line=int(start_s),
                    end_line=int(end_s),
                    access="internal",
                    is_static=is_static,
                )
                pending_func = (indent, entry)
                scope_stack.append((indent, "func", sig.split("(", 1)[0]))
            continue

        # Numeric literals (magic numbers).
        for m_lit in LITERAL_RE.finditer(stripped):
            val = m_lit.group(2)
            scope = current_scope_label()
            if not is_exempt_literal(val) and should_audit_magic(current_file, scope):
                magic_numbers.append(
                    MagicOccurrence(
                        file=current_file,
                        scope=scope,
                        value=val,
                        line=last_line_no,
                    )
                )

    flush_pending_func()
    return functions, magic_numbers


def scan_repository() -> Tuple[List[FuncEntry], List[MagicOccurrence]]:
    all_funcs: List[FuncEntry] = []
    all_magic: List[MagicOccurrence] = []
    for platform, root in TARGET_ROOTS:
        files = list_swift_files(root)
        ast_text = dump_parse_ast(files)
        funcs, magic = parse_ast(ast_text, platform)
        all_funcs.extend(funcs)
        all_magic.extend(magic)
    return all_funcs, all_magic


def render_function_registry(functions: Sequence[FuncEntry]) -> str:
    lines: List[str] = [
        "# Function Registry (AST Auto-Maintained)",
        "",
        "Generated from Swift compiler AST (`swiftc -parse-as-library -dump-parse`) by `scripts/ast_audit.py`.",
        "Before adding a new helper or handler, check this registry and the duplicate-name watchlist to reuse existing code.",
        "",
        f"- Total functions: **{len(functions)}**",
        f"- macOS: **{sum(1 for f in functions if f.platform == 'macOS')}** | iOS: **{sum(1 for f in functions if f.platform == 'iOS')}**",
        "",
    ]

    # Reuse watchlist: functions with the same non-trivial base name appearing across >= 2 files within the same platform.
    ignore_common_names = {
        "body", "makeUIView", "updateUIView", "makeUIViewController", "updateUIViewController",
        "makeCoordinator", "viewDidLoad", "viewDidAppear", "viewWillAppear", "viewWillDisappear",
        "viewDidDisappear", "viewDidLayoutSubviews", "layoutSubviews", "didMoveToWindow",
        "touchesBegan", "touchesMoved", "touchesEnded", "touchesCancelled",
        "pressesBegan", "pressesEnded", "pressesCancelled", "hitTest", "sizeThatFits",
        "encode", "start", "stop", "reset", "cancel", "clear", "close", "send", "receive",
        "handle", "refresh", "update", "setup", "teardown", "load", "save", "delete",
        "connect", "disconnect", "log", "format", "clamp", "hash", "decode", "parse",
    }
    by_plat_name: Dict[Tuple[str, str], Set[str]] = collections.defaultdict(set)
    for fn in functions:
        if fn.base_name not in ignore_common_names and not fn.base_name.startswith("_"):
            by_plat_name[(fn.platform, fn.base_name)].add(fn.file)

    duplicates = sorted(
        ((plat, name, sorted(files)) for (plat, name), files in by_plat_name.items() if len(files) >= 2),
        key=lambda x: (-len(x[2]), x[0], x[1]),
    )
    lines.append("## Cross-File Reuse Watchlist")
    lines.append("")
    if duplicates:
        lines.append("| Platform | Function | Files |")
        lines.append("| :--- | :--- | :--- |")
        for plat, name, files in duplicates:
            files_md = ", ".join(f"`{pathlib.Path(f).name}`" for f in files)
            lines.append(f"| {plat} | `{name}` | {files_md} |")
    else:
        lines.append("_No cross-file duplicate function names detected._")
    lines.append("")

    # Per-file full AST function index.
    by_file: Dict[str, List[FuncEntry]] = collections.defaultdict(list)
    for fn in functions:
        by_file[fn.file].append(fn)

    lines.append("## Full Function Index")
    lines.append("")
    for rel_file in sorted(by_file.keys()):
        entries = sorted(by_file[rel_file], key=lambda f: (f.start_line, f.signature))
        lines.append(f"### `{rel_file}` ({len(entries)})")
        lines.append("")
        lines.append("| Scope | Signature | Access | Lines |")
        lines.append("| :--- | :--- | :--- | ---: |")
        for fn in entries:
            qual = f"{fn.scope}" + (" (static)" if fn.is_static else "")
            lines.append(f"| `{qual}` | `{fn.signature}` | `{fn.access}` | {fn.line_count} |")
        lines.append("")

    return "\n".join(lines).rstrip() + "\n"


def parse_magic_registry(path: pathlib.Path) -> List[MagicRegistryRow]:
    if not path.exists():
        return []
    rows: List[MagicRegistryRow] = []
    for raw in path.read_text(encoding="utf-8").splitlines():
        line = raw.strip()
        if not line.startswith("|") or line.startswith("| :---") or line.startswith("| File"):
            continue
        cells = [c.strip() for c in line.strip("|").split("|")]
        if len(cells) < 5:
            continue
        file_s = cells[0].strip("`")
        scope_s = cells[1].strip("`")
        val_s = cells[2].strip("`")
        status_s = cells[3].strip("`")
        basis_s = cells[4]
        rows.append(MagicRegistryRow(file=file_s, scope=scope_s, value=val_s, status=status_s, basis=basis_s))
    return rows


def render_magic_registry(rows: Sequence[MagicRegistryRow]) -> str:
    sorted_rows = sorted(rows, key=lambda r: (r.file, r.scope, r.value))
    verified = sum(1 for r in sorted_rows if r.status == "verified")
    unverified = len(sorted_rows) - verified
    lines = [
        "# Magic Number Registry (AST Enforced)",
        "",
        "Every non-trivial numeric literal in `macos/Sources/` and `ios/JustRemoteiOS/` must be",
        "registered here with `status = verified` and a concrete verification basis.",
        "`make test` runs `scripts/ast_audit.py --check` and **fails** if any magic number is",
        "unregistered, unverified, missing a basis, or stale.",
        "",
        f"- Total registered entries: **{len(sorted_rows)}** (`verified`: **{verified}**, `unverified`: **{unverified}**)",
        "",
        "| File | AST Scope | Value | Status | Verification Basis |",
        "| :--- | :--- | :--- | :--- | :--- |",
    ]
    for r in sorted_rows:
        basis = r.basis.replace("|", "\\|").strip()
        lines.append(f"| `{r.file}` | `{r.scope}` | `{r.value}` | `{r.status}` | {basis} |")
    return "\n".join(lines) + "\n"


def unique_magic_keys(occurrences: Sequence[MagicOccurrence]) -> Dict[Tuple[str, str, str], List[int]]:
    grouped: Dict[Tuple[str, str, str], List[int]] = collections.defaultdict(list)
    for occ in occurrences:
        grouped[(occ.file, occ.scope, occ.value)].append(occ.line)
    return grouped


def cmd_check(functions: Sequence[FuncEntry], occurrences: Sequence[MagicOccurrence]) -> int:
    errors: List[str] = []

    # 1. Function registry must exist and match live AST.
    expected_fn_md = render_function_registry(functions)
    if not FUNCTION_REGISTRY_PATH.exists():
        errors.append("Missing docs/FUNCTION_REGISTRY.md. Run `scripts/ast_audit.py --sync-functions`.")
    else:
        actual_fn_md = FUNCTION_REGISTRY_PATH.read_text(encoding="utf-8")
        if actual_fn_md != expected_fn_md:
            errors.append(
                "docs/FUNCTION_REGISTRY.md is out of sync with live Swift AST. "
                "Review reuse watchlist and run `scripts/ast_audit.py --sync-functions`."
            )

    # 2. Magic number registry must exist and strictly cover every AST magic number with status == verified.
    if not MAGIC_REGISTRY_PATH.exists():
        errors.append("Missing docs/MAGIC_NUMBERS.md.")
    else:
        rows = parse_magic_registry(MAGIC_REGISTRY_PATH)
        reg_map: Dict[Tuple[str, str, str], MagicRegistryRow] = {}
        dup_rows: List[Tuple[str, str, str]] = []
        for r in rows:
            k = (r.file, r.scope, r.value)
            if k in reg_map:
                dup_rows.append(k)
            reg_map[k] = r
        if dup_rows:
            errors.append(f"Duplicate entries in docs/MAGIC_NUMBERS.md ({len(dup_rows)}): {dup_rows[:5]}")

        live = unique_magic_keys(occurrences)
        missing = sorted(set(live.keys()) - set(reg_map.keys()))
        stale = sorted(set(reg_map.keys()) - set(live.keys()))
        unverified = sorted(
            k for k, r in reg_map.items()
            if k in live and (r.status != "verified" or not r.basis or r.basis.upper().startswith("TODO"))
        )

        if missing:
            sample = "\n".join(
                f"  - {f}:{live[(f, s, v)][0]} [{s}] = {v}" for (f, s, v) in missing[:25]
            )
            errors.append(f"Unregistered magic numbers ({len(missing)}):\n{sample}")
        if unverified:
            sample = "\n".join(
                f"  - {f} [{s}] = {v} (status={reg_map[(f, s, v)].status})"
                for (f, s, v) in unverified[:25]
            )
            errors.append(f"Unverified magic numbers ({len(unverified)}):\n{sample}")
        if stale:
            sample = "\n".join(f"  - {f} [{s}] = {v}" for (f, s, v) in stale[:25])
            errors.append(f"Stale entries in docs/MAGIC_NUMBERS.md ({len(stale)}):\n{sample}")

    if errors:
        print("AST AUDIT FAILED:", file=sys.stderr)
        for err in errors:
            print(err, file=sys.stderr)
        return 1

    print(
        f"AST AUDIT PASSED: {len(functions)} functions synced, "
        f"{len(unique_magic_keys(occurrences))} unique magic numbers verified."
    )
    return 0


def main() -> int:
    parser = argparse.ArgumentParser(description="JustRemote Swift AST auditor")
    parser.add_argument("--check", action="store_true", help="Verify function and magic-number registries against AST")
    parser.add_argument("--sync-functions", action="store_true", help="Regenerate docs/FUNCTION_REGISTRY.md from AST")
    parser.add_argument("--seed-magic-numbers", action="store_true", help="Sync docs/MAGIC_NUMBERS.md (new entries marked unverified)")
    parser.add_argument("--stats", action="store_true", help="Print AST stats")
    args = parser.parse_args()

    functions, occurrences = scan_repository()
    live_magic = unique_magic_keys(occurrences)

    if args.stats or not (args.check or args.sync_functions or args.seed_magic_numbers):
        by_file = collections.Counter(f for (f, _, _) in live_magic)
        print(f"Functions: {len(functions)} | Unique magic entries: {len(live_magic)} (raw occurrences: {len(occurrences)})")
        print("Top 15 files by unique magic numbers:")
        for rel_file, cnt in by_file.most_common(15):
            print(f"  {cnt:4d}  {rel_file}")
        return 0

    if args.sync_functions:
        FUNCTION_REGISTRY_PATH.write_text(render_function_registry(functions), encoding="utf-8")
        print(f"Updated {FUNCTION_REGISTRY_PATH.relative_to(REPO_ROOT)} ({len(functions)} functions).")

    if args.seed_magic_numbers:
        existing = {(r.file, r.scope, r.value): r for r in parse_magic_registry(MAGIC_REGISTRY_PATH)}
        merged: List[MagicRegistryRow] = []
        for k in sorted(live_magic.keys()):
            if k in existing:
                merged.append(existing[k])
            else:
                merged.append(MagicRegistryRow(file=k[0], scope=k[1], value=k[2], status="unverified", basis="TODO"))
        MAGIC_REGISTRY_PATH.write_text(render_magic_registry(merged), encoding="utf-8")
        print(f"Updated {MAGIC_REGISTRY_PATH.relative_to(REPO_ROOT)} ({len(merged)} unique magic entries).")

    if args.check:
        return cmd_check(functions, occurrences)

    return 0


if __name__ == "__main__":
    raise SystemExit(main())
