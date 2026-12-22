#!/usr/bin/env bash
# test-config.sh — structural, parity, secret-scan and docs asserts (task
# A-02..A-06, A-15, A-19..A-21, A-24, A-29..A-33, A-45).
#
# Reads only: writes nothing into the repo and never touches a live config.
# The parity section compares the repo copies against the live OpenCode home
# when it exists; otherwise it prints a SKIP note (not a failure).
#
# Secret scan: credential-shaped patterns with minimum lengths (the same
# shapes deploy.sh refuses at render time). Two verbatim-copied files are
# allowlisted because they *define* detection patterns: any hit inside them
# must sit on a pattern-definition line. Everywhere else must be zero hits.
# Shell tracing is never enabled in this harness.
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd -- "$SCRIPT_DIR/.." && pwd)"
TEMPLATE="$REPO_ROOT/config/opencode.template.json"

fail() {
  printf 'FAIL: %s\n' "$*" >&2
  exit 1
}

[[ -f "$TEMPLATE" ]] || fail "template not found: $TEMPLATE"
python3 -m json.tool "$TEMPLATE" >/dev/null \
  || fail "config/opencode.template.json is not valid JSON (json.tool)"

python3 - "$REPO_ROOT" <<'PY'
import hashlib
import json
import os
import re
import sys
from pathlib import Path

REPO = Path(sys.argv[1])
FAILURES = []


def check(cond, label):
    if cond:
        print(f"ok - {label}")
    else:
        FAILURES.append(label)
        print(f"FAIL - {label}")


def note(msg):
    print(f"NOTE - {msg}")


def iter_text_files():
    for path in sorted(REPO.rglob("*")):
        if ".git" in path.parts or not path.is_file():
            continue
        yield path


def read_text(path):
    return path.read_bytes().decode("utf-8", errors="ignore")


# --- 1. Template structure (A-02/A-03, R-01, B-08 title routing) ----------------
template_path = REPO / "config" / "opencode.template.json"
cfg = json.loads(read_text(template_path))

check(
    cfg.get("model") == "freellmapi/qwen3.8-flash-next"
    and cfg.get("small_model") == cfg.get("model"),
    "model == small_model == freellmapi/qwen3.8-flash-next",
)
check(cfg.get("default_agent") == "orchestrator", "default_agent is orchestrator")
check(cfg.get("$schema") == "https://opencode.ai/config.json", "$schema is https://opencode.ai/config.json")
check(cfg.get("autoupdate") == "notify", "autoupdate is notify")

perm = cfg.get("permission") or {}
for key in ("*", "bash", "edit", "external_directory", "doom_loop"):
    check(perm.get(key) == "allow", f"permission[{key!r}] == allow")

COMPANY_AGENTS = {
    "ceo-autopilot", "ceo-board", "cto-advisor", "venture-strategist",
    "market-analyst", "finance-pricing", "legal-compliance", "product-designer",
    "growth-marketer", "sales-closer", "customer-success",
}
ENGINEERING_AGENTS = {
    "frontend": ("freellmapi/qwen3.8-flash-next", 0.15),
    "mobile": ("freellmapi/qwen3.8-flash-next", 0.2),
    "qa": ("freellmapi/qwen3.8-flash-next", 0.05),
    "docs": ("freellmapi/qwen3.8-flash-next", 0.3),
    "build": ("freellmapi/deepseek-v4.1-flash", 0.1),
    "backend": ("freellmapi/deepseek-v4.1-flash", 0.1),
    "plan": ("freellmapi/llama-3.3-70b-instruct", 0.3),
    "architect": ("freellmapi/llama-3.3-70b-instruct", 0.1),
    "security": ("freellmapi/llama-3.3-70b-instruct", 0.05),
    "data": ("opencode/subq-savant-1.4-free", 0.1),
    "infra": ("opencode/subq-savant-1.4-free", 0.1),
    "perf": ("opencode/subq-savant-1.4-free", 0.1),
    "devops-sre": ("opencode/subq-savant-1.4-free", 0.2),
    "build-resolver": ("opencode/subq-savant-1.4-free", 0.05),
}
agents = cfg.get("agent") or {}
check(len(agents) == 25, "agent{} has exactly 25 entries")
check(
    set(agents) == COMPANY_AGENTS | set(ENGINEERING_AGENTS),
    "agent{} names match the expected 25 (11 company + 14 engineering)",
)
for name, (model, temp) in sorted(ENGINEERING_AGENTS.items()):
    entry = agents.get(name) or {}
    check(entry.get("model") == model, f"engineering agent {name} model == {model}")
    check(entry.get("temperature") == temp, f"engineering agent {name} temperature == {temp}")

# Title routing lives in the plural V2 map; built-in must not enter agent{}.
title_entry = (cfg.get("agents") or {}).get("title") or {}
check(title_entry.get("model") == "opencode/subq-savant-1.4-free", "agents.title.model == opencode/subq-savant-1.4-free")
check("title" not in agents, "title is not in agent{} (plural agents.title only)")

# Routing-scoped negative (never a whole-template grep): the provider catalog
# legitimately keeps glm/ollama model IDs, but agent routing must not use them.
routing_models = {name: (entry or {}).get("model") or "" for name, entry in agents.items()}
routing_models["model"] = cfg.get("model") or ""
routing_models["small_model"] = cfg.get("small_model") or ""
routing_models["agents.title"] = title_entry.get("model") or ""
for route_name, route_model in sorted(routing_models.items()):
    check(
        not route_model.startswith("ollama/") and "glm" not in route_model,
        f"routing {route_name} model is not ollama/ and contains no glm (got {route_model})",
    )

check(
    cfg.get("plugin") == ["@dv.nghiem/flowdeck", "opencode-mem"],
    "plugin list is exactly the 2 expected plugins",
)

EXPECTED_MCP = {
    "playwright", "sqlite", "github_mcp", "fetch", "filesystem", "time",
    "memory", "magic", "sequentialThinking", "tokenOptimizer", "context7",
    "grep_app", "websearch",
}
mcp = cfg.get("mcp") or {}
check(set(mcp) == EXPECTED_MCP, "mcp ids are exactly the expected 13")
check(len(mcp) == 13, "mcp has exactly 13 entries")

PIN_RE = re.compile(r"@[0-9]+\.[0-9]+\.[0-9]+|==[0-9]+\.[0-9]+\.[0-9]+")
for mcp_id in sorted(mcp):
    entry = mcp[mcp_id] or {}
    check(entry.get("enabled") is True, f"mcp {mcp_id} enabled")
    mcp_type = entry.get("type")
    if mcp_type == "local":
        cmd = entry.get("command") or []
        check(isinstance(cmd, list) and len(cmd) >= 2, f"mcp {mcp_id} local command present")
        check(all("@latest" not in part for part in cmd), f"mcp {mcp_id} has no @latest")
        check(any(PIN_RE.search(part) for part in cmd), f"mcp {mcp_id} command pinned (@x.y.z or ==x.y.z)")
    elif mcp_type == "remote":
        url = entry.get("url") or ""
        check(url.startswith("https://"), f"mcp {mcp_id} remote url is https")
    else:
        check(False, f"mcp {mcp_id} type is local or remote (got {mcp_type!r})")

providers = cfg.get("provider") or {}
check(set(providers) == {"freellmapi", "ollama"}, "providers are exactly freellmapi + ollama (no betelgeuse)")
for prov_name in sorted(providers):
    prov = providers[prov_name] or {}
    opts = prov.get("options") or {}
    models = prov.get("models") or {}
    check(len(models) >= 1, f"provider {prov_name} has models")
    all_tool = all((m or {}).get("tool_call") is True for m in models.values())
    check(all_tool, f"provider {prov_name}: all {len(models)} models have tool_call:true")

free_opts = (providers.get("freellmapi") or {}).get("options") or {}
check(free_opts.get("apiKey") == "{env:FREELLMAPI_API_KEY}", "freellmapi apiKey is {env:FREELLMAPI_API_KEY}")
check(free_opts.get("baseURL") == "http://127.0.0.1:3001/v1", "freellmapi baseURL is loopback :3001")

ollama = providers.get("ollama") or {}
ollama_opts = ollama.get("options") or {}
check("apiKey" not in ollama_opts, "ollama apiKey is absent (keyless local provider)")
check(ollama_opts.get("baseURL") == "http://127.0.0.1:11434/v1", "ollama baseURL fixed to 127.0.0.1:11434/v1")
ollama_model = ((ollama.get("models") or {}).get("qwen2.5-coder:7b")) or {}
limit = ollama_model.get("limit") or {}
check(limit.get("context") == 16384 and limit.get("output") == 4096, "ollama qwen2.5-coder:7b limits 16384/4096")

gh_env = ((mcp.get("github_mcp") or {}).get("environment") or {}).get("GITHUB_PERSONAL_ACCESS_TOKEN")
check(gh_env == "{env:GITHUB_PERSONAL_ACCESS_TOKEN}", "github_mcp token env is the {env:...} sentinel")

# A-32: the two deprecated pins are documented accepted risk (README table),
# retained pinned — this fixture records the expected drift explicitly.
EXPECTED_DEPRECATED_PINS = {
    "github_mcp": "@modelcontextprotocol/server-github@2025.4.8",
    "tokenOptimizer": "token-optimizer-mcp@2.17.0",
}
for mcp_id, pin in sorted(EXPECTED_DEPRECATED_PINS.items()):
    cmd = (mcp.get(mcp_id) or {}).get("command") or []
    check(any(pin in part for part in cmd), f"A-32 fixture: {mcp_id} pinned at documented deprecated {pin}")

# Sentinel must exist in the template so rendering has work to do.
def contains_sentinel(value):
    if isinstance(value, str):
        return "@WORKSPACE_ROOT@" in value
    if isinstance(value, list):
        return any(contains_sentinel(v) for v in value)
    if isinstance(value, dict):
        return any(contains_sentinel(v) for v in value.values())
    return False

check(contains_sentinel(cfg), "template contains the @WORKSPACE_ROOT@ sentinel")

# --- 2. Whole-repo scans: live workspace path + credentials (A-04/A-06/A-20) -----
DEVLAB_NEEDLE = "/root/dev" "-lab"
SECRET_PATTERNS = [
    r"gho_[A-Za-z0-9]{20,}",
    r"ghp_[A-Za-z0-9]{20,}",
    r"ghs_[A-Za-z0-9]{20,}",
    r"github_pat_[A-Za-z0-9_]{20,}",
    r"freellmapi-[a-f0-9]{20,}",
    r"sk-[A-Za-z0-9]{20,}",
    r"AKIA[0-9A-Z]{16}",
    r"xox[baprs]-[A-Za-z0-9-]{10,}",
    r"AIza[0-9A-Za-z_-]{35}",
    r"eyJ[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}\.",
    r"-----BEGIN [A-Z ]*PRIVATE KEY-----",
]
SECRET_RES = [re.compile(p) for p in SECRET_PATTERNS]

# Allowlisted verbatim copies: hits allowed only on pattern-definition lines.
def is_scanner_pattern_line(line):
    return "regex=" in line


def is_standards_pattern_line(line):
    return '"' in line and ("[" in line or "{" in line)


ALLOWLIST = {
    "config/skills/senior-security/scripts/secret_scanner.py": is_scanner_pattern_line,
    "config/skills/security/security-standards.md": is_standards_pattern_line,
}
for rel in ALLOWLIST:
    check((REPO / rel).is_file(), f"allowlisted file exists: {rel}")

allowlist_hits = 0
for path in iter_text_files():
    rel = path.relative_to(REPO).as_posix()
    text = read_text(path)
    if DEVLAB_NEEDLE in text:
        FAILURES.append(f"live workspace path found in {rel}")
        print(f"FAIL - live workspace path found in {rel}")
    for lineno, line in enumerate(text.splitlines(), 1):
        for pattern in SECRET_RES:
            if pattern.search(line):
                if rel in ALLOWLIST:
                    if ALLOWLIST[rel](line):
                        allowlist_hits += 1
                    else:
                        FAILURES.append(f"non-pattern credential hit in allowlisted {rel}:{lineno}")
                        print(f"FAIL - non-pattern credential hit in allowlisted {rel}:{lineno}")
                else:
                    FAILURES.append(f"credential-shaped hit in {rel}:{lineno}")
                    print(f"FAIL - credential-shaped hit in {rel}:{lineno}: {line.strip()[:120]}")
                break
note(f"allowlisted pattern-definition hits (expected false positives): {allowlist_hits}")
check(DEVLAB_NEEDLE not in read_text(template_path), "template has no live workspace path")

# --- 3. Repo counts + parity vs live config (A-01 counts, A-05) -------------------
agents_dir = REPO / "config" / "agents"
skills_dir = REPO / "config" / "skills"
agent_files = (
    sorted(p.name for p in agents_dir.glob("*.md") if not p.name.endswith(".template.md"))
    if agents_dir.is_dir()
    else []
)
check(
    len(agent_files) == 27,
    f"config/agents has exactly 27 agent .md files excluding *.template.md (got {len(agent_files)})",
)
check("cto-advisor.md" in agent_files, "config/agents includes cto-advisor.md")
skill_top = [d for d in skills_dir.iterdir() if d.is_dir()] if skills_dir.is_dir() else []
check(len(skill_top) == 20, f"config/skills has 20 top-level dirs (got {len(skill_top)})")


def scalar(raw):
    if raw in ("true", "false"):
        return raw == "true"
    if len(raw) >= 2 and raw[0] == raw[-1] and raw[0] in "\"'":
        return raw[1:-1]
    try:
        return float(raw)
    except ValueError:
        return raw


def parse_frontmatter(text):
    lines = text.splitlines()
    if not lines or lines[0].strip() != "---":
        return None
    try:
        end = next(i for i in range(1, len(lines)) if lines[i].strip() == "---")
    except StopIteration:
        return None
    data = {}
    current = None
    for line in lines[1:end]:
        if not line.strip() or line.lstrip().startswith("#"):
            continue
        indent = len(line) - len(line.lstrip())
        key, _, raw = line.strip().partition(":")
        key = key.strip().strip("\"'")
        raw = raw.strip()
        if indent == 0:
            if raw:
                data[key] = scalar(raw)
                current = None
            else:
                current = data[key] = {}
        elif current is not None:
            current[key] = scalar(raw)
    return data


cto_path = agents_dir / "cto-advisor.md"
check(cto_path.is_file(), "config/agents/cto-advisor.md exists")
cto_fm = (parse_frontmatter(read_text(cto_path)) if cto_path.is_file() else None) or {}
check(cto_fm.get("mode") == "primary", "cto-advisor mode is primary")
check(
    cto_fm.get("model") == "opencode/subq-savant-1.4-free",
    "cto-advisor model is opencode/subq-savant-1.4-free",
)
check(cto_fm.get("temperature") == 0.25, "cto-advisor temperature is 0.25")
cto_tools = cto_fm.get("tools") or {}
for tool_name in ("write", "edit", "bash", "task"):
    check(cto_tools.get(tool_name) is False, f"cto-advisor tools.{tool_name} is false")
check(cto_tools.get("read") is True, "cto-advisor tools.read is true")
cto_perm = cto_fm.get("permission") or {}
check(cto_perm.get("*") == "deny", 'cto-advisor permission["*"] is deny')
CTO_READ_ONLY_PERMS = {
    "read", "glob", "grep", "list", "webfetch", "websearch", "memory", "sequentialThinking",
}
cto_non_star = {k: v for k, v in cto_perm.items() if k != "*"}
check(
    set(cto_non_star) == CTO_READ_ONLY_PERMS,
    f"cto-advisor permission keys are exactly the read-only set (got {sorted(cto_non_star)})",
)
check(all(v == "allow" for v in cto_non_star.values()), "cto-advisor all non-* permissions are allow")

pulse_path = agents_dir / "COMPANY_PULSE.template.md"
check(pulse_path.is_file(), "config/agents/COMPANY_PULSE.template.md exists")
pulse_text = read_text(pulse_path) if pulse_path.is_file() else ""
check(not pulse_text.startswith("---"), "COMPANY_PULSE template has no frontmatter block")
pulse_fm_lines = [line for line in pulse_text.splitlines() if re.match(r"^(mode|model):", line)]
check(pulse_fm_lines == [], f"COMPANY_PULSE template has no mode:/model: lines (got {pulse_fm_lines})")
check("/root" not in pulse_text, "COMPANY_PULSE template has no /root path")
check(
    re.search(r"(?<![\w/])/[\w.-]", pulse_text) is None,
    "COMPANY_PULSE template has no absolute path",
)
EMAIL_RE = re.compile(r"[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}")
check(EMAIL_RE.search(pulse_text) is None, "COMPANY_PULSE template has no email address")
pulse_token_hits = [p.pattern for p in SECRET_RES if p.search(pulse_text)]
check(pulse_token_hits == [], f"COMPANY_PULSE template has no token patterns (got {pulse_token_hits})")
ALLOWED_PULSE_PLACEHOLDERS = {
    "FOUNDER_NAME", "ORG_NAME", "GITHUB_ORG", "OPENCODE_HOME",
    "WORKSPACE_ROOT", "PROJECT_NAME", "SERVER_HOST",
}
pulse_placeholders = re.findall(r"\{\{(.*?)\}\}", pulse_text)
pulse_unknown = sorted(set(pulse_placeholders) - ALLOWED_PULSE_PLACEHOLDERS)
check(
    pulse_unknown == [],
    f"COMPANY_PULSE template placeholders come from the allowed 7-name set (unknown={pulse_unknown})",
)

# Privacy cross-check: read the operator's private live pulse (when present),
# extract distinctive tokens at runtime and assert none leaked into the public
# seed template. Private values are never printed or written into the repo.
GENERIC_PULSE_TOKENS = {
    "opencode", "github", "localhost", "127.0.0.1", "0.0.0.0", "main", "master",
    "http", "https", "json", "sqlite", "postgres", "postgresql", "systemd", "docker",
}
LIVE_PULSE = Path("/root/.config/opencode/agents/COMPANY_PULSE.md")


def distinctive_pulse_tokens(pulse):
    tokens = set()
    tokens.update(EMAIL_RE.findall(pulse))
    tokens.update(re.findall(r"(?<![\w/])/(?:[\w.-]+/)*[\w.-]+", pulse))
    tokens.update(re.findall(r"\b\d{1,3}(?:\.\d{1,3}){3}\b", pulse))
    for span in re.findall(r"`([^`\n]+)`", pulse):
        span = span.strip()
        if len(span) >= 3 and re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9._:/@+-]*", span):
            tokens.add(span)
    identity_labels = {
        "founder", "organization", "github", "opencode home", "workspace root", "server",
    }
    for label, value in re.findall(r"\*\*([^*:\n]+):\*\*\s*([^|\n]+)", pulse):
        if label.strip().lower() not in identity_labels:
            continue
        value = re.sub(r"\([^)]*\)", "", value)
        tokens.update(re.findall(r"[A-Za-z][A-Za-z0-9._-]{2,}", value))
    return {token for token in tokens if token.lower() not in GENERIC_PULSE_TOKENS}


if LIVE_PULSE.is_file():
    live_pulse_tokens = distinctive_pulse_tokens(read_text(LIVE_PULSE))
    if live_pulse_tokens:
        leaked = sorted(token for token in live_pulse_tokens if token in pulse_text)
        check(
            leaked == [],
            "privacy: no distinctive live COMPANY_PULSE token appears in the public "
            f"template (checked {len(live_pulse_tokens)} tokens, leaked {len(leaked)})",
        )
    else:
        note("SKIP privacy cross-check: no distinctive tokens extracted from the live pulse")
else:
    note("SKIP privacy cross-check: live agents/COMPANY_PULSE.md not present")

# ---- Company-agent consistency: agent{} JSON vs markdown frontmatter -----------
for company_name in sorted(COMPANY_AGENTS):
    company_md = agents_dir / f"{company_name}.md"
    check(company_md.is_file(), f"company agent markdown exists: {company_name}.md")
    if not company_md.is_file():
        continue
    company_fm = parse_frontmatter(read_text(company_md)) or {}
    company_entry = agents.get(company_name) or {}
    for field in ("mode", "model"):
        check(
            company_entry.get(field) == company_fm.get(field),
            f"consistency {company_name}: {field} agent{{}}={company_entry.get(field)!r} "
            f"frontmatter={company_fm.get(field)!r}",
        )
    if "temperature" in company_fm:
        check(
            company_entry.get("temperature") == company_fm.get("temperature"),
            f"consistency {company_name}: temperature agent{{}}={company_entry.get('temperature')!r} "
            f"frontmatter={company_fm.get('temperature')!r}",
        )
    json_permissions = company_entry.get("permission") or {}
    fm_permissions = company_fm.get("permission") or {}
    check(
        json_permissions == fm_permissions,
        f"consistency {company_name}: permission map agent{{}}={json_permissions!r} "
        f"frontmatter={fm_permissions!r}",
    )


def regular_file_count(root):
    total = 0
    for dirpath, dirnames, filenames in os.walk(root):
        dirnames[:] = [d for d in dirnames if d != "node_modules"]
        for name in filenames:
            full = Path(dirpath) / name
            if not full.is_symlink() and full.is_file():
                total += 1
    return total


check(regular_file_count(skills_dir) == 99, "config/skills has 99 regular files")


def tree_map(root):
    result = {}
    for dirpath, dirnames, filenames in os.walk(root):
        dirnames[:] = [d for d in dirnames if d != "node_modules"]
        for name in list(filenames):
            full = Path(dirpath) / name
            rel = full.relative_to(root).as_posix()
            if full.is_symlink():
                result[rel] = ("link", os.readlink(full))
            elif full.is_file():
                result[rel] = ("file", hashlib.sha256(full.read_bytes()).hexdigest())
        for name in list(dirnames):
            full = Path(dirpath) / name
            if full.is_symlink():
                rel = full.relative_to(root).as_posix()
                result[rel] = ("link", os.readlink(full))
    return result


LIVE = Path("/root/.config/opencode")
if LIVE.is_dir():
    live_agents = LIVE / "AGENTS.md"
    repo_agents = REPO / "config" / "AGENTS.md"
    same = (
        live_agents.is_file()
        and repo_agents.is_file()
        and hashlib.sha256(repo_agents.read_bytes()).digest()
        == hashlib.sha256(live_agents.read_bytes()).digest()
    )
    check(same, "parity: config/AGENTS.md hash equals live AGENTS.md")
    # Seed templates are repo-only; the operator's filled memory file and the
    # private company pulse are live-only. Each side is filtered by its own set
    # (never blindly on both sides).
    AGENTS_REPO_ONLY = {"COMPANY_PULSE.template.md"}
    AGENTS_LIVE_ONLY = {"COMPANY_PULSE.md"}
    for label, repo_sub, live_sub in (
        ("agents", REPO / "config" / "agents", LIVE / "agents"),
        ("skills", REPO / "config" / "skills", LIVE / "skills"),
    ):
        if live_sub.is_dir():
            repo_map = tree_map(repo_sub)
            live_map = tree_map(live_sub)
            if label == "agents":
                check(
                    "COMPANY_PULSE.template.md" not in live_map,
                    "parity: live agents has no COMPANY_PULSE.template.md (repo-only seed)",
                )
                check(
                    "COMPANY_PULSE.md" not in repo_map,
                    "parity: repo agents has no COMPANY_PULSE.md (gitignored, live-only)",
                )
                for rel in AGENTS_REPO_ONLY:
                    repo_map.pop(rel, None)
                for rel in AGENTS_LIVE_ONLY:
                    live_map.pop(rel, None)
            if repo_map == live_map:
                check(True, f"parity: config/{label} tree hashes equal live ({len(repo_map)} entries)")
            else:
                only_repo = sorted(set(repo_map) - set(live_map))[:5]
                only_live = sorted(set(live_map) - set(repo_map))[:5]
                differ = sorted(k for k in repo_map if k in live_map and repo_map[k] != live_map[k])[:5]
                check(False, f"parity: config/{label} differs (repo-only={only_repo} live-only={only_live} differ={differ})")
        else:
            note(f"SKIP parity for {label}: live directory {live_sub} not present")
else:
    note("SKIP parity vs live /root/.config/opencode: live directory not present")

# --- 4. Docs: LICENSE, English-only, verbatim security lines, paths (A-15/A-45) --
license_text = read_text(REPO / "LICENSE") if (REPO / "LICENSE").is_file() else ""
check("MIT License" in license_text, "LICENSE is MIT")
check("Copyright (c) 2026 vexel-dz" in license_text, "LICENSE copyright 2026 vexel-dz")

readme_path = REPO / "README.md"
arch_path = REPO / "ARCHITECTURE.md"
check(readme_path.is_file() and readme_path.stat().st_size > 0, "README.md exists and is non-empty")
check(arch_path.is_file() and arch_path.stat().st_size > 0, "ARCHITECTURE.md exists and is non-empty")
readme = read_text(readme_path) if readme_path.is_file() else ""
arch = read_text(arch_path) if arch_path.is_file() else ""
readme_flat = " ".join(readme.split())
arch_flat = " ".join(arch.split())


def has_non_english(text):
    for ch in text:
        code = ord(ch)
        if 0x0600 <= code <= 0x06FF or 0x4E00 <= code <= 0x9FFF:
            return True
    return False


check(not has_non_english(readme), "README.md has no Arabic/CJK ranges (English-only heuristic)")
check(not has_non_english(arch), "ARCHITECTURE.md has no Arabic/CJK ranges (English-only heuristic)")
check("CTO_MEMORY" not in readme, "README.md has no CTO_MEMORY references")
check("CTO_MEMORY" not in arch, "ARCHITECTURE.md has no CTO_MEMORY references")
DEPARTMENT_RE = re.compile(r"6-department|six departments", re.IGNORECASE)
check(DEPARTMENT_RE.search(readme) is not None, "README.md describes the 6-department company")
check(DEPARTMENT_RE.search(arch) is not None, "ARCHITECTURE.md describes the 6-department company")

check(
    "grants full autonomy and disables OpenCode's built-in `*.env` read prompt" in readme_flat,
    "README verbatim (a): env read prompt disabled by permission allow",
)
check(
    "grants full autonomy AND disables the built-in `*.env` read prompt" in arch_flat,
    "ARCHITECTURE verbatim: env read prompt disabled by permission allow",
)
check("Rotate both plaintext-found credentials" in readme_flat, "README verbatim (b): rotate both credentials")
check(
    "must be rotated and treated as compromised" in readme_flat,
    "README verbatim (b): rotated and treated as compromised",
)
check("4096 must never be exposed publicly" in readme_flat, "README verbatim (c): 4096 never public")
check(
    "does NOT inline `FREELLMAPI_API_KEY`" in readme_flat,
    "README verbatim (d): shipped unit does not inline the gateway key",
)

REF_RE = re.compile(r"`((?:config|scripts|systemd|caddy|tests)/[^`\s]+)`")
for doc_name, doc_text in (("README.md", readme), ("ARCHITECTURE.md", arch)):
    refs = sorted({m.group(1).rstrip(".,;:") for m in REF_RE.finditer(doc_text)})
    for ref in refs:
        check((REPO / ref).exists(), f"{doc_name} referenced path exists: {ref}")

# --- 5. Shipped unit template (A-29/A-30) ------------------------------------------
unit_path = REPO / "systemd" / "opencode-web.service"
check(unit_path.is_file(), "systemd/opencode-web.service exists")
unit = read_text(unit_path) if unit_path.is_file() else ""
unit_lines = unit.splitlines()
check("--auto" not in unit, "unit template contains no --auto flag")
check("--cors" not in unit, "unit template contains no --cors flag")
check(
    any(line.startswith("EnvironmentFile=@OPENCODE_HOME@/opencode.env") for line in unit_lines),
    "unit template has absolute-placeholder EnvironmentFile=@OPENCODE_HOME@/opencode.env",
)
check(
    any(line.startswith("Environment=PATH=@SERVICE_PATH@") for line in unit_lines),
    "unit template has Environment=PATH=@SERVICE_PATH@ (rendered by deploy)",
)
backup_unit_path = REPO / "systemd" / "opencode-backup.service"
check(backup_unit_path.is_file(), "systemd/opencode-backup.service exists")
backup_unit = read_text(backup_unit_path) if backup_unit_path.is_file() else ""
check("@BACKUP_KEY_FILE@" in backup_unit, "backup unit template has @BACKUP_KEY_FILE@ placeholder")
check("@BACKUP_SYNC_REPO@" in backup_unit, "backup unit template has @BACKUP_SYNC_REPO@ placeholder")
inline_secret_lines = [
    line for line in unit_lines
    if line.startswith("Environment=")
    and not line.startswith("EnvironmentFile=")
    and any(word in line for word in ("KEY", "TOKEN", "SECRET", "PASSWORD"))
]
check(inline_secret_lines == [], "unit template has no inline Environment= KEY/TOKEN/SECRET")
for token in (
    "NoNewPrivileges=yes", "PrivateTmp=yes", "ProtectKernelTunables=yes",
    "ProtectKernelModules=yes", "ProtectControlGroups=yes", "RestrictSUIDSGID=yes",
    "LockPersonality=yes", "SystemCallArchitectures=native",
    "StartLimitIntervalSec=60", "StartLimitBurst=5", "RestartSec=5",
):
    check(token in unit, f"unit template hardening present: {token}")
exec_lines = [line for line in unit_lines if line.startswith("ExecStart=")]
check(len(exec_lines) == 1, "unit template has exactly one ExecStart")
exec_line = exec_lines[0] if exec_lines else ""
check("serve" in exec_line, "unit ExecStart runs serve")
check("--port @PORT@" in exec_line, "unit ExecStart uses @PORT@ placeholder")
check("--hostname @HOSTNAME@" in exec_line, "unit ExecStart uses @HOSTNAME@ placeholder (loopback by default)")
check("@AUTO_FLAG@" in exec_line, "unit ExecStart carries the probed @AUTO_FLAG@ placeholder")
deploy_text = read_text(REPO / "deploy.sh") if (REPO / "deploy.sh").is_file() else ""
check(
    re.search(r"SERVICE_HOSTNAME:-127\.0\.0\.1", deploy_text) is not None,
    "deploy.sh default SERVICE_HOSTNAME is 127.0.0.1 (rendered unit binds loopback)",
)

# --- 6. No shell tracing anywhere in shipped/test scripts (A-24) -------------------
TRACE_RE = re.compile(r"^[ \t]*set[ \t]+-[A-Za-z]*x", re.MULTILINE)
trace_targets = [
    REPO / "deploy.sh", REPO / "bootstrap-server.sh",
    REPO / "scripts" / "new-lab-project", REPO / "scripts" / "opencode-backup",
]
trace_targets += sorted((REPO / "tests").glob("*.sh")) if (REPO / "tests").is_dir() else []
for target in trace_targets:
    if target.is_file():
        check(TRACE_RE.search(read_text(target)) is None, f"no shell tracing enabled in {target.relative_to(REPO).as_posix()}")

if FAILURES:
    print(f"test-config python asserts FAILED: {len(FAILURES)} failure(s)", file=sys.stderr)
    for label in FAILURES:
        print(f"  - {label}", file=sys.stderr)
    sys.exit(1)
print("test-config python asserts passed")
PY

printf 'PASS: test-config\n'
