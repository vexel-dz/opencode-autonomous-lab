#!/usr/bin/env bash
# test-config.sh — structural, parity, secret-scan and docs asserts for the
# solo-operator local build factory.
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
import subprocess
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


# The approved free-tier set: exactly these three model ids may be routed.
APPROVED_MODELS = {
    "freellmapi/deepseek-v4.1-flash",
    "freellmapi/llama-3.3-70b-instruct",
    "opencode/subq-savant-1.4-free",
}
PRIMARY_MODEL = "opencode/subq-savant-1.4-free"
SMALL_MODEL = "freellmapi/deepseek-v4.1-flash"

# --- 1. Template structure ------------------------------------------------------
template_path = REPO / "config" / "opencode.template.json"
cfg = json.loads(read_text(template_path))

check(cfg.get("model") == PRIMARY_MODEL, f"model == {PRIMARY_MODEL}")
check(cfg.get("small_model") == SMALL_MODEL, f"small_model == {SMALL_MODEL}")
check(cfg.get("default_agent") == "orchestrator", "default_agent is orchestrator")
check(cfg.get("$schema") == "https://opencode.ai/config.json", "$schema is https://opencode.ai/config.json")
check(cfg.get("autoupdate") == "notify", "autoupdate is notify")

perm = cfg.get("permission") or {}
for key in ("*", "bash", "edit", "external_directory", "doom_loop"):
    check(perm.get(key) == "allow", f"permission[{key!r}] == allow")

# --- 2. Agent roster + model allowlist --------------------------------------------
AGENT_ROSTER = {
    "advisor", "build", "plan", "architect", "backend", "frontend",
    "security", "qa", "devops-sre", "docs", "build-resolver", "data", "infra",
}
agents = cfg.get("agent") or {}
check(len(agents) == 13, f"agent{{}} has exactly 13 entries (got {len(agents)})")
check(set(agents) == AGENT_ROSTER, f"agent{{}} names match the expected 13-agent roster (got {sorted(agents)})")
check("advisor" in agents, "advisor is present in agent{}")

# Title routing lives in the plural V2 map; built-in must not enter agent{}.
title_entry = (cfg.get("agents") or {}).get("title") or {}
check("title" not in agents, "title is not in agent{} (plural agents.title only)")
check(
    cfg.get("model") == title_entry.get("model") == PRIMARY_MODEL,
    f"model == agents.title.model == {PRIMARY_MODEL}",
)

# Allowlist every routing field. The provider catalog legitimately lists many
# other model ids, so it is never asserted here.
routing_models = {
    "model": cfg.get("model"),
    "small_model": cfg.get("small_model"),
    "agents.title": title_entry.get("model"),
}
for agent_name, entry in agents.items():
    routing_models[f"agent.{agent_name}"] = (entry or {}).get("model")
for route_name, route_model in sorted(routing_models.items()):
    check(
        route_model in APPROVED_MODELS,
        f"routing {route_name} model is in the approved free-tier set (got {route_model!r})",
    )

check(
    cfg.get("plugin") == ["@dv.nghiem/flowdeck", "opencode-mem"],
    "plugin list is exactly the 2 expected plugins",
)

# --- 3. MCP servers ----------------------------------------------------------------
EXPECTED_MCP = {
    "playwright", "sqlite", "github_mcp", "fetch", "filesystem", "time",
    "memory", "magic", "sequentialThinking", "context7",
    "grep_app", "websearch",
}
DISABLED_MCP = {"fetch", "magic", "grep_app", "websearch"}
mcp = cfg.get("mcp") or {}
check(set(mcp) == EXPECTED_MCP, f"mcp ids are exactly the expected 12 (got {sorted(mcp)})")
check(len(mcp) == 12, f"mcp has exactly 12 entries (got {len(mcp)})")
check("tokenOptimizer" not in mcp, "tokenOptimizer is no longer shipped in mcp")

# Every local command must carry an exact pin: a package version (@x.y.z or
# ==x.y.z) or a container digest (@sha256:<64 hex>). github_mcp is additionally
# asserted as an exact argv below, so a truncated or wrong digest cannot pass.
PIN_RE = re.compile(
    r"@[0-9]+\.[0-9]+\.[0-9]+|==[0-9]+\.[0-9]+\.[0-9]+|@sha256:[0-9a-f]{64}"
)
GITHUB_MCP_IMAGE = (
    "ghcr.io/github/github-mcp-server@sha256:"
    "7eae7f2c66ead4304e5695676cdcb17469fbf3eaa557c1fcb664adb934af7bf6"
)
GITHUB_MCP_COMMAND = [
    "docker", "run", "-i", "--rm", "-e", "GITHUB_PERSONAL_ACCESS_TOKEN",
    GITHUB_MCP_IMAGE,
]
for mcp_id in sorted(mcp):
    entry = mcp[mcp_id] or {}
    want_enabled = mcp_id not in DISABLED_MCP
    check(
        entry.get("enabled") is want_enabled,
        f"mcp {mcp_id} enabled is {want_enabled}",
    )
    mcp_type = entry.get("type")
    if mcp_type == "local":
        cmd = entry.get("command") or []
        check(isinstance(cmd, list) and len(cmd) >= 2, f"mcp {mcp_id} local command present")
        check(all("@latest" not in part for part in cmd), f"mcp {mcp_id} has no @latest")
        check(
            any(PIN_RE.search(part) for part in cmd),
            f"mcp {mcp_id} command pinned (@x.y.z, ==x.y.z or @sha256:<64 hex>)",
        )
    elif mcp_type == "remote":
        url = entry.get("url") or ""
        check(url.startswith("https://"), f"mcp {mcp_id} remote url is https")
    else:
        check(False, f"mcp {mcp_id} type is local or remote (got {mcp_type!r})")

# github_mcp: exact argv equality (fixed string), full digest, token by name only.
gh_cmd = (mcp.get("github_mcp") or {}).get("command") or []
check(gh_cmd == GITHUB_MCP_COMMAND, f"github_mcp command is exactly {GITHUB_MCP_COMMAND} (got {gh_cmd})")
check(GITHUB_MCP_IMAGE in gh_cmd, "github_mcp image is pinned by the exact full sha256 digest")
if "GITHUB_PERSONAL_ACCESS_TOKEN" in gh_cmd:
    token_index = gh_cmd.index("GITHUB_PERSONAL_ACCESS_TOKEN")
    check(
        token_index > 0 and gh_cmd[token_index - 1] == "-e",
        "github_mcp passes GITHUB_PERSONAL_ACCESS_TOKEN by name after -e (no token value)",
    )
else:
    check(False, "github_mcp command references GITHUB_PERSONAL_ACCESS_TOKEN")

# --- 4. Providers ---------------------------------------------------------------
providers = cfg.get("provider") or {}
check(set(providers) == {"freellmapi"}, "providers are exactly {freellmapi}")
check("ollama" not in providers, "provider has no ollama entry")
free = providers.get("freellmapi") or {}
models = free.get("models") or {}
check(len(models) >= 1, "freellmapi provider has models")
all_tool = all((m or {}).get("tool_call") is True for m in models.values())
check(all_tool, f"freellmapi: all {len(models)} models have tool_call:true")

free_opts = free.get("options") or {}
check(free_opts.get("apiKey") == "{env:FREELLMAPI_API_KEY}", "freellmapi apiKey is {env:FREELLMAPI_API_KEY}")
check(free_opts.get("baseURL") == "http://127.0.0.1:3001/v1", "freellmapi baseURL is loopback :3001")


# Every apiKey anywhere in the template must be an {env:...} sentinel.
def iter_api_keys(value, path="config"):
    if isinstance(value, dict):
        for key, item in value.items():
            child = f"{path}.{key}"
            if key == "apiKey":
                yield child, item
            yield from iter_api_keys(item, child)
    elif isinstance(value, list):
        for index, item in enumerate(value):
            yield from iter_api_keys(item, f"{path}[{index}]")


for api_key_path, api_key_value in iter_api_keys(cfg):
    check(
        isinstance(api_key_value, str)
        and api_key_value.startswith("{env:")
        and api_key_value.endswith("}"),
        f"apiKey at {api_key_path} is an {{env:...}} sentinel, not a literal",
    )

gh_env = ((mcp.get("github_mcp") or {}).get("environment") or {}).get("GITHUB_PERSONAL_ACCESS_TOKEN")
check(gh_env == "{env:GITHUB_PERSONAL_ACCESS_TOKEN}", "github_mcp token env is the {env:...} sentinel")

# No deprecated pins are shipped: the only container image is pinned by digest
# and tokenOptimizer was removed from the blueprint.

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

# --- 5. Whole-repo scans: live workspace path + credentials -----------------------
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

# Operator-host path literals must never be committed. The two documented
# placeholders stand in for them: @WORKSPACE_ROOT@ (the reference home) and
# <KEYGEN_HOME> (the keygen install dir). Prose such as "required/optional"
# or "references/optimization_guide.md" is not a path: a hit only counts when
# "/root" or "/opt" is followed by a path boundary (end, "/" or punctuation).
HOST_PATH_RE = re.compile(r"(?<![\w.-])/(?:root|opt)(?![\w.-])")
denylist_targets = sorted((REPO / "config").rglob("*"))
denylist_targets += [REPO / "README.md", REPO / "ARCHITECTURE.md"]
host_path_hits = []
for path in denylist_targets:
    if not path.is_file() or ".git" in path.parts:
        continue
    rel = path.relative_to(REPO).as_posix()
    for lineno, line in enumerate(read_text(path).splitlines(), 1):
        if HOST_PATH_RE.search(line):
            host_path_hits.append(f"{rel}:{lineno}: {line.strip()[:100]}")
check(
    host_path_hits == [],
    f"config/** and README/ARCHITECTURE contain no /root or /opt path literals (only @WORKSPACE_ROOT@ and <KEYGEN_HOME>); hits={host_path_hits[:5]}",
)

# --- 6. Repo counts ------------------------------------------------------------------
agents_dir = REPO / "config" / "agents"
skills_dir = REPO / "config" / "skills"
agent_files = sorted(p.name for p in agents_dir.glob("*.md")) if agents_dir.is_dir() else []
EXPECTED_AGENT_FILES = {
    "advisor.md", "ai-engineer.md", "api-documenter.md", "backend-architect.md",
    "cloud-architect.md", "code-reviewer.md", "database-architect.md",
    "database-optimizer.md", "debugger.md", "devops-troubleshooter.md",
    "frontend-developer.md", "kubernetes-architect.md", "penetration-tester.md",
    "performance-engineer.md", "prompt-engineer.md", "security-auditor.md",
    "test-automator.md",
}
check(len(agent_files) == 17, f"config/agents has exactly 17 agent .md files (got {len(agent_files)})")
check(set(agent_files) == EXPECTED_AGENT_FILES, f"config/agents file set is the expected 17 (got {sorted(set(agent_files) ^ EXPECTED_AGENT_FILES)})")
check(
    not any(name.endswith(".template.md") for name in agent_files),
    "config/agents has no *.template.md files",
)
RETIRED_AGENT_NAMES = [
    "ceo-autopilot", "ceo-board", "cto-advisor", "venture-strategist",
    "market-analyst", "finance-pricing", "legal-compliance", "product-designer",
    "growth-marketer", "sales-closer", "customer-success",
]
retired_present = sorted(name for name in RETIRED_AGENT_NAMES if (agents_dir / f"{name}.md").exists())
check(retired_present == [], f"config/agents has no retired company agents (found={retired_present})")
retired_memory = sorted(
    p.name for p in agents_dir.iterdir()
    if p.name.startswith(("COMPANY_PULSE", "CTO_MEMORY"))
) if agents_dir.is_dir() else []
check(retired_memory == [], f"config/agents has no COMPANY_PULSE*/CTO_MEMORY* files (found={retired_memory})")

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


# --- 7. Markdown agents: frontmatter + approved model ------------------------------
agent_fm = {}
for name in agent_files:
    fm = parse_frontmatter(read_text(agents_dir / name))
    check(fm is not None, f"{name} has YAML frontmatter")
    agent_fm[name] = fm or {}
    md_model = agent_fm[name].get("model")
    check(md_model in APPROVED_MODELS, f"{name} frontmatter model is in the approved set (got {md_model!r})")

# --- 8. Advisor: read-only primary role ---------------------------------------------
advisor_fm = agent_fm.get("advisor.md") or {}
ADVISOR_READ_ONLY_PERMS = {"read", "glob", "grep", "list", "memory"}
check(advisor_fm.get("mode") == "primary", "advisor frontmatter mode is primary")
advisor_perm = advisor_fm.get("permission") or {}
check(advisor_perm.get("*") == "deny", 'advisor permission["*"] is deny')
advisor_non_star = {k: v for k, v in advisor_perm.items() if k != "*"}
check(
    advisor_non_star == {name: "allow" for name in ADVISOR_READ_ONLY_PERMS},
    f"advisor permission map is exactly the read-only set as allow (got {advisor_non_star})",
)
for tool_name in ("write", "edit", "bash", "task"):
    check(tool_name not in advisor_perm, f"advisor permission has no {tool_name} entry")
advisor_tools = advisor_fm.get("tools") or {}
for tool_name in ("write", "edit", "bash", "task"):
    check(advisor_tools.get(tool_name) is False, f"advisor tools.{tool_name} is false")
for tool_name in ("read", "glob", "grep", "list", "memory"):
    check(advisor_tools.get(tool_name) is True, f"advisor tools.{tool_name} is true")

# Advisor JSON entry and markdown frontmatter must not drift.
advisor_json = agents.get("advisor") or {}
for field in ("mode", "model", "temperature"):
    check(
        advisor_json.get(field) == advisor_fm.get(field),
        f"consistency advisor: {field} agent{{}}={advisor_json.get(field)!r} frontmatter={advisor_fm.get(field)!r}",
    )
check(
    advisor_json.get("permission") == advisor_perm,
    f"consistency advisor: permission map agent{{}}={advisor_json.get('permission')!r} frontmatter={advisor_perm!r}",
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


# --- 9. Parity vs live OpenCode home ------------------------------------------------
LIVE = Path("/root/.config/opencode")
if LIVE.is_dir():
    # config/AGENTS.md is the sanitized copy: it keeps @WORKSPACE_ROOT@ and
    # <KEYGEN_HOME> placeholders instead of the operator host's paths. Parity
    # therefore compares the file with those placeholders expanded back to the
    # live values (never the other way around: the live file is not edited).
    repo_constitution = REPO / "config" / "AGENTS.md"
    live_constitution = LIVE / "AGENTS.md"
    check(
        repo_constitution.is_file() and live_constitution.is_file(),
        "parity: config/AGENTS.md and live AGENTS.md both exist",
    )
    repo_constitution_text = read_text(repo_constitution) if repo_constitution.is_file() else ""
    live_constitution_text = read_text(live_constitution) if live_constitution.is_file() else ""
    workspace_root = os.environ.get("HOME", "/root")
    keygen_home = os.environ.get("KEYGEN_HOME", "/opt/vexel-keygen")
    normalized_constitution = (
        repo_constitution_text
        .replace("@WORKSPACE_ROOT@", workspace_root)
        .replace("<KEYGEN_HOME>", keygen_home)
    )
    check(
        normalized_constitution == live_constitution_text,
        "parity: config/AGENTS.md with placeholders normalized equals live AGENTS.md",
    )
    check(
        repo_constitution_text.count("@WORKSPACE_ROOT@") == 4,
        f"config/AGENTS.md has exactly 4 @WORKSPACE_ROOT@ placeholders (got {repo_constitution_text.count('@WORKSPACE_ROOT@')})",
    )
    check(
        repo_constitution_text.count("<KEYGEN_HOME>") == 2,
        f"config/AGENTS.md has exactly 2 <KEYGEN_HOME> placeholders (got {repo_constitution_text.count('<KEYGEN_HOME>')})",
    )
    check(
        repo_constitution_text.endswith("\n"),
        "config/AGENTS.md preserves the trailing newline",
    )
    check(
        len(repo_constitution_text.splitlines()) == len(live_constitution_text.splitlines()),
        f"config/AGENTS.md line count equals live AGENTS.md (got {len(repo_constitution_text.splitlines())} vs {len(live_constitution_text.splitlines())})",
    )
    live_agents_dir = LIVE / "agents"
    if live_agents_dir.is_dir():
        diff_run = subprocess.run(
            ["diff", "-r", "-x", "*.bak.*", str(agents_dir), str(live_agents_dir)],
            capture_output=True,
            text=True,
        )
        detail = ""
        if diff_run.returncode != 0:
            detail = f" (diff rc={diff_run.returncode}: {(diff_run.stdout + diff_run.stderr).strip()[:300]})"
        check(
            diff_run.returncode == 0,
            "parity: config/agents equals live agents (diff -r -x '*.bak.*')" + detail,
        )
    else:
        note(f"SKIP parity for agents: live directory {live_agents_dir} not present")
    live_skills_dir = LIVE / "skills"
    if live_skills_dir.is_dir():
        repo_map = tree_map(skills_dir)
        live_map = tree_map(live_skills_dir)
        if repo_map == live_map:
            check(True, f"parity: config/skills tree hashes equal live ({len(repo_map)} entries)")
        else:
            only_repo = sorted(set(repo_map) - set(live_map))[:5]
            only_live = sorted(set(live_map) - set(repo_map))[:5]
            differ = sorted(k for k in repo_map if k in live_map and repo_map[k] != live_map[k])[:5]
            check(False, f"parity: config/skills differs (repo-only={only_repo} live-only={only_live} differ={differ})")
    else:
        note(f"SKIP parity for skills: live directory {live_skills_dir} not present")
else:
    note("SKIP parity vs live /root/.config/opencode: live directory not present")

# --- 10. Docs: LICENSE, English-only, factory narrative, path refs ------------------
license_text = read_text(REPO / "LICENSE") if (REPO / "LICENSE").is_file() else ""
check("MIT License" in license_text, "LICENSE is MIT")
check("Copyright (c) 2026 vexel-dz" in license_text, "LICENSE copyright 2026 vexel-dz")

readme_path = REPO / "README.md"
arch_path = REPO / "ARCHITECTURE.md"
check(readme_path.is_file() and readme_path.stat().st_size > 0, "README.md exists and is non-empty")
check(arch_path.is_file() and arch_path.stat().st_size > 0, "ARCHITECTURE.md exists and is non-empty")
readme = read_text(readme_path) if readme_path.is_file() else ""
arch = read_text(arch_path) if arch_path.is_file() else ""


def has_non_english(text):
    for ch in text:
        code = ord(ch)
        if 0x0600 <= code <= 0x06FF or 0x4E00 <= code <= 0x9FFF:
            return True
    return False


check(not has_non_english(readme), "README.md has no Arabic/CJK ranges (English-only heuristic)")
check(not has_non_english(arch), "ARCHITECTURE.md has no Arabic/CJK ranges (English-only heuristic)")

GATES_RE = re.compile(r"four[^\n]{0,80}gates?", re.IGNORECASE)
check(GATES_RE.search(readme) is not None, "README.md describes the four mandatory human gates")
check(GATES_RE.search(arch) is not None, "ARCHITECTURE.md describes the four mandatory human gates")
for doc_name, doc_text in (("README.md", readme), ("ARCHITECTURE.md", arch)):
    check("$0" in doc_text, f"{doc_name} states the $0 token/build discipline")
    check("127.0.0.1" in doc_text, f"{doc_name} binds the control plane to 127.0.0.1")

# Project setup wizard: exactly seven numbered dimensions plus Phase 2.
WIZARD_DIMENSIONS = [
    "Target Platforms",
    "Backend Language & DB",
    "Frontend Language & UI",
    "Dynamic Multi-Device UI & Custom Branding",
    "Deployment & Hosting Mode",
    "Licensing Model",
    "Build & Export Targets",
]


def markdown_section(text, heading):
    start = text.find(heading)
    if start < 0:
        return ""
    rest = text[start + len(heading):]
    match = re.search(r"^#{2,3} ", rest, re.MULTILINE)
    return rest[: match.start()] if match else rest


for doc_name, doc_text in (("README.md", readme), ("ARCHITECTURE.md", arch)):
    wizard = markdown_section(doc_text, "Project setup wizard")
    check(wizard != "", f"{doc_name} has a project setup wizard section")
    numbered = re.findall(r"^(\d+)\. \*\*", wizard, re.MULTILINE)
    check(
        numbered == [str(i) for i in range(1, 8)],
        f"{doc_name} wizard lists exactly 7 numbered dimensions (got {numbered})",
    )
    for index, dimension in enumerate(WIZARD_DIMENSIONS, 1):
        check(
            re.search(rf"^{index}\. \*\*{re.escape(dimension)}\*\*", wizard, re.MULTILINE) is not None,
            f"{doc_name} wizard dimension {index} is {dimension}",
        )
    check("Phase 2" in wizard, f"{doc_name} wizard documents Phase 2")

# License keygen + Ed25519 offline gate, on the loopback boundary.
for doc_name, doc_text in (("README.md", readme), ("ARCHITECTURE.md", arch)):
    check("vexel-keygen" in doc_text, f"{doc_name} documents the vexel-keygen CLI")
    check("Ed25519" in doc_text, f"{doc_name} documents Ed25519 offline verification")
    check("127.0.0.1:8095" in doc_text, f"{doc_name} binds the keygen to loopback 127.0.0.1:8095")
    check(
        "@WORKSPACE_ROOT@/.vexel-secrets/vexel-public.pem" in doc_text,
        f"{doc_name} references the public pem via the @WORKSPACE_ROOT@ placeholder",
    )
    check(
        re.search(r"(?:Human )?Gate #?2\b", doc_text) is not None,
        f"{doc_name} names license key issuance as human gate 2",
    )

# Retired 6-department company model: docs must not mention it again.
RETIRED_COMPANY_TERMS = [
    "COMPANY_PULSE", "CTO_MEMORY", "cto-advisor", "6-department", "six departments",
    "ceo-autopilot", "ceo-board", "venture-strategist", "market-analyst",
    "finance-pricing", "legal-compliance", "product-designer", "growth-marketer",
    "sales-closer", "customer-success",
]
for doc_name, doc_text in (("README.md", readme), ("ARCHITECTURE.md", arch)):
    lowered = doc_text.lower()
    found = sorted(term for term in RETIRED_COMPANY_TERMS if term.lower() in lowered)
    check(found == [], f"{doc_name} has no retired company terms (found={found})")

REF_RE = re.compile(r"`((?:config|scripts|systemd|caddy|tests)/[^`\s]+)`")
for doc_name, doc_text in (("README.md", readme), ("ARCHITECTURE.md", arch)):
    refs = sorted({m.group(1).rstrip(".,;:") for m in REF_RE.finditer(doc_text)})
    for ref in refs:
        check((REPO / ref).exists(), f"{doc_name} referenced path exists: {ref}")

# --- 11. Shipped unit template ------------------------------------------------------
unit_path = REPO / "systemd" / "opencode-web.service"
check(unit_path.is_file(), "systemd/opencode-web.service exists")
unit = read_text(unit_path) if unit_path.is_file() else ""
unit_lines = unit.splitlines()
deploy_text = read_text(REPO / "deploy.sh") if (REPO / "deploy.sh").is_file() else ""
check("--auto" not in unit, "unit template contains no --auto flag")
check("--cors" not in unit, "unit template contains no --cors flag")
check(
    re.search(r"SERVICE_HOSTNAME:-127\.0\.0\.1", deploy_text) is not None,
    "deploy.sh default SERVICE_HOSTNAME is 127.0.0.1",
)
check(
    "--hostname 127.0.0.1" in unit
    or ("--hostname @HOSTNAME@" in unit and re.search(r"SERVICE_HOSTNAME:-127\.0\.0\.1", deploy_text) is not None),
    "unit template binds loopback (--hostname 127.0.0.1, or @HOSTNAME@ with the 127.0.0.1 default)",
)
check(
    any(line.startswith("EnvironmentFile=@OPENCODE_HOME@/opencode.env") for line in unit_lines),
    "unit template has absolute-placeholder EnvironmentFile=@OPENCODE_HOME@/opencode.env",
)
check(
    any(line == "Environment=FLOWDECK_DISABLE_MCP=websearch,grep_app,magic" for line in unit_lines),
    "unit template disables MCPs websearch,grep_app,magic",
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

# --- 12. No shell tracing anywhere in shipped/test scripts --------------------------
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
