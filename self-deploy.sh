#!/usr/bin/env bash
# Monolithic generator for GitLab CI/CD and Dockerfile based on repository analysis.
# Templates live in ./templates/<stack>/ to keep the script standalone but data-driven.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TEMPLATE_DIR="${SCRIPT_DIR}/templates"

usage() {
  cat <<'USAGE'
Usage: self-deploy.sh (--repo <git-url> | --path <local-path>) [--output <dir>] [--report <file>] [--keep-clone]

Options:
  --repo         Git URL to clone and analyze.
  --path         Existing local path to analyze.
  --output       Where to write generated files (.gitlab-ci.yml, Dockerfile, etc). Default: current directory.
  --report       Where to write JSON report. Default: report.json in output dir.
  --keep-clone   Do not delete the temporary clone (only relevant with --repo).
  -h, --help     Show this help.

Requires: bash >= 4, git, sed, grep; optional: python (better parsing of JSON/TOML).
USAGE
}

OUTPUT_DIR="$(pwd)"
REPORT_FILE=""
REPO_URL=""
LOCAL_PATH=""
KEEP_CLONE=0

while [[ $# -gt 0 ]]; do
  case "$1" in
    --repo) REPO_URL="$2"; shift 2;;
    --path) LOCAL_PATH="$2"; shift 2;;
    --output) OUTPUT_DIR="$2"; shift 2;;
    --report) REPORT_FILE="$2"; shift 2;;
    --keep-clone) KEEP_CLONE=1; shift 1;;
    -h|--help) usage; exit 0;;
    *) echo "Unknown argument: $1" >&2; usage; exit 1;;
  esac
done

if [[ -z "$REPO_URL" && -z "$LOCAL_PATH" ]]; then
  echo "Error: provide --repo or --path" >&2
  usage
  exit 1
fi

if [[ -n "$REPO_URL" && -n "$LOCAL_PATH" ]]; then
  echo "Error: use either --repo or --path, not both" >&2
  usage
  exit 1
fi

if ! command -v git >/dev/null 2>&1; then
  echo "git is required" >&2
  exit 1
fi

mkdir -p "$OUTPUT_DIR"

info() { echo "[INFO] $*" >&2; }
warn() { echo "[WARN] $*" >&2; }
fail() { echo "[ERROR] $*" >&2; exit 1; }

tmp_clone=""
cleanup() {
  if [[ -n "$tmp_clone" && $KEEP_CLONE -eq 0 ]]; then
    rm -rf "$tmp_clone"
  fi
}
trap cleanup EXIT

clone_repo() {
  local url="$1"
  tmp_clone="$(mktemp -d)"
  info "Cloning $url into $tmp_clone"
  git clone --depth=1 "$url" "$tmp_clone" >/dev/null 2>&1 || fail "Clone failed"
  echo "$tmp_clone"
}

# Light-weight helpers
contains_file() { [[ -f "$1" ]]; }
contains_dir() { [[ -d "$1" ]]; }

detect_stack() {
  local repo="$1"
  local language="unknown"
  local build_tool="unknown"
  local package_manager="unknown"
  local framework="unknown"
  local version="unknown"
  local test_tool="unknown"
  local dockerfile="absent"

  if contains_file "$repo/pom.xml"; then
    language="java"
    build_tool="maven"
    framework=$(grep -i -m1 "spring-boot" "$repo/pom.xml" | sed -E 's/.*(spring-boot[^<]*).*/\1/' || true)
    dockerfile=$(contains_file "$repo/Dockerfile" && echo "present" || echo "absent")
    version=$(grep -m1 "<java.version>" "$repo/pom.xml" | sed -E 's/.*<java.version>([^<]+)<.*/\1/' || true)
    [[ -z "$version" ]] && version="17"
    test_tool=$(grep -m1 -i "junit" "$repo/pom.xml" >/dev/null && echo "junit" || echo "unknown")
  elif contains_file "$repo/build.gradle" || contains_file "$repo/build.gradle.kts"; then
    language="java"
    build_tool="gradle"
    local gradle_file="$repo/build.gradle"
    [[ -f "$repo/build.gradle.kts" ]] && gradle_file="$repo/build.gradle.kts"
    framework=$(grep -i -m1 "spring-boot" "$gradle_file" | sed -E 's/.*(spring-boot[^\" ]*).*/\1/' || true)
    dockerfile=$(contains_file "$repo/Dockerfile" && echo "present" || echo "absent")
    version=$(grep -i -m1 "sourceCompatibility" "$gradle_file" | sed -E 's/.*sourceCompatibility[^0-9]*([0-9.]+).*/\1/' || true)
    [[ -z "$version" ]] && version="17"
    test_tool=$(grep -m1 -i "junit" "$gradle_file" >/dev/null && echo "junit" || echo "unknown")
  elif contains_file "$repo/go.mod"; then
    language="go"
    build_tool="go"
    package_manager="modules"
    framework="stdlib"
    dockerfile=$(contains_file "$repo/Dockerfile" && echo "present" || echo "absent")
    version=$(grep -m1 "^go " "$repo/go.mod" | awk '{print $2}')
    test_tool="go test"
  elif contains_file "$repo/package.json"; then
    language="node"
    build_tool="npm"
    [[ -f "$repo/yarn.lock" ]] && build_tool="yarn"
    [[ -f "$repo/pnpm-lock.yaml" ]] && build_tool="pnpm"
    package_manager="$build_tool"
    dockerfile=$(contains_file "$repo/Dockerfile" && echo "present" || echo "absent")
    framework=$(grep -m1 -E "\"(next|nuxt|react|vue|angular|nestjs)\"" "$repo/package.json" | sed -E 's/.*\"(next|nuxt|react|vue|angular|nestjs)\".*/\1/' || true)
    if command -v python >/dev/null 2>&1; then
      version=$(python - <<'PY'
import json,sys
from pathlib import Path
data=json.load(open(sys.argv[1]))
print(data.get("engines",{}).get("node","unknown"))
PY
 "$repo/package.json")
    else
      version="unknown"
    fi
    test_tool=$(grep -m1 -E "\"(jest|vitest|mocha|ava|cypress)\"" "$repo/package.json" | sed -E 's/.*\"(jest|vitest|mocha|ava|cypress)\".*/\1/' || echo "unknown")
  elif contains_file "$repo/pyproject.toml" || contains_file "$repo/requirements.txt" || contains_file "$repo/Pipfile"; then
    language="python"
    build_tool="pip"
    [[ -f "$repo/poetry.lock" || $(grep -m1 -i "poetry" "$repo/pyproject.toml" 2>/dev/null || true) ]] && build_tool="poetry"
    package_manager="$build_tool"
    dockerfile=$(contains_file "$repo/Dockerfile" && echo "present" || echo "absent")
    framework=$(grep -im1 -E "(django|fastapi|flask)" "$repo/pyproject.toml" 2>/dev/null | sed -E 's/.*(django|fastapi|flask).*/\1/' || true)
    version=$(grep -m1 "^python" "$repo/pyproject.toml" 2>/dev/null | sed -E 's/.*= *\"?([0-9.]+).*/\1/' || echo "3.11")
    test_tool=$(grep -im1 -E "(pytest|unittest)" "$repo/pyproject.toml" "$repo/requirements.txt" 2>/dev/null | sed -E 's/.*(pytest|unittest).*/\1/' || echo "pytest")
  fi

  cat <<EOF
language=$language
build_tool=$build_tool
package_manager=$package_manager
framework=$framework
version=$version
test_tool=$test_tool
dockerfile=$dockerfile
EOF
}

select_template() {
  local lang="$1" tool="$2"
  case "$lang" in
    java)
      if [[ "$tool" == "maven" ]]; then echo "java-maven"; else echo "java-gradle"; fi;;
    go) echo "go";;
    node) echo "node";;
    python) echo "python";;
    *) echo "";;
  esac
}

render_template() {
  local template="$1" outfile="$2"
  local project_name="$3"
  local lang="$4" tool="$5" pkg_mgr="$6" framework="$7" version="$8"
  local sonar_key="${project_name}"
  local image_tag="\$CI_COMMIT_SHA"

  [[ -f "$template" ]] || fail "Template not found: $template"
  local content
  content="$(cat "$template")"
  content="${content//__PROJECT_NAME__/$project_name}"
  content="${content//__LANGUAGE__/$lang}"
  content="${content//__BUILD_TOOL__/$tool}"
  content="${content//__PACKAGE_MANAGER__/$pkg_mgr}"
  content="${content//__FRAMEWORK__/$framework}"
  content="${content//__VERSION__/$version}"
  content="${content//__SONAR_KEY__/$sonar_key}"
  content="${content//__IMAGE_TAG__/$image_tag}"
  printf "%s\n" "$content" > "$outfile"
}

write_report() {
  local report_path="$1"
  local meta="$2"
  local template_used="$3"
  local outputs="$4"
  cat > "$report_path" <<EOF
{
  "repo": "$meta",
  "template": "$template_used",
  "generated": "$outputs",
  "timestamp": "$(date -u +"%Y-%m-%dT%H:%M:%SZ")"
}
EOF
  info "Report written to $report_path"
}

main() {
  local source_path="$LOCAL_PATH"
  if [[ -n "$REPO_URL" ]]; then
    source_path="$(clone_repo "$REPO_URL")"
  fi

  [[ -d "$source_path" ]] || fail "Path not found: $source_path"
  info "Analyzing $source_path"
  mapfile -t lines < <(detect_stack "$source_path")
  declare -A meta
  for line in "${lines[@]}"; do
    k="${line%%=*}"
    v="${line#*=}"
    meta["$k"]="$v"
  done
  info "Detected language=${meta[language]} build_tool=${meta[build_tool]} framework=${meta[framework]} version=${meta[version]}"

  local template_name
  template_name="$(select_template "${meta[language]}" "${meta[build_tool]}")"
  [[ -n "$template_name" ]] || fail "No template for detected stack"

  local out_gitlab="${OUTPUT_DIR}/.gitlab-ci.yml"
  local out_docker="${OUTPUT_DIR}/Dockerfile"
  mkdir -p "$OUTPUT_DIR"

  render_template "${TEMPLATE_DIR}/${template_name}/gitlab-ci.yml.tmpl" "$out_gitlab" \
    "$(basename "$source_path")" "${meta[language]}" "${meta[build_tool]}" "${meta[package_manager]}" "${meta[framework]}" "${meta[version]}"
  info "Generated $out_gitlab"

  render_template "${TEMPLATE_DIR}/${template_name}/Dockerfile.tmpl" "$out_docker" \
    "$(basename "$source_path")" "${meta[language]}" "${meta[build_tool]}" "${meta[package_manager]}" "${meta[framework]}" "${meta[version]}"
  info "Generated $out_docker"

  if [[ -f "${TEMPLATE_DIR}/${template_name}/sonar-project.properties.tmpl" ]]; then
    render_template "${TEMPLATE_DIR}/${template_name}/sonar-project.properties.tmpl" "${OUTPUT_DIR}/sonar-project.properties" \
      "$(basename "$source_path")" "${meta[language]}" "${meta[build_tool]}" "${meta[package_manager]}" "${meta[framework]}" "${meta[version]}"
    info "Generated ${OUTPUT_DIR}/sonar-project.properties"
  fi

  local report_path="${REPORT_FILE:-${OUTPUT_DIR}/report.json}"
  write_report "$report_path" "${REPO_URL:-$LOCAL_PATH}" "$template_name" "${out_gitlab},${out_docker}"
}

main "$@"
