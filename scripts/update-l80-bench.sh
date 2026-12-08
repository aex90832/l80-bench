#!/usr/bin/env bash
# =============================================================================
# update-l80-bench.sh — keep the l80-bench image's pins current.
#
#   ./scripts/update-l80-bench.sh           dry-run: show current vs available
#   ./scripts/update-l80-bench.sh --apply   rewrite versions.env + rebuild + smoke-check
#
# Policy:
#   * L80_VERSION tracks the newest L80-CLI release.
#   * Tool commits (BB_REF / QB_REF) are taken from the pinned L80 release's
#     own manifest (internal/pytool/manifest.json), NOT from upstream's newest
#     tag. Rationale (L80-CLI docs/tools.md): a tool newer than the manifest
#     pin may emit a results.json the older renderer can't parse; the manifest
#     pin is the combination that L80 release was built and tested with.
#     Newer tools can still be forced at runtime via L80_BETTERBENCH /
#     L80_QUALITYBENCH env overrides.
#   * If L80-CLI itself has no newer release, nothing changes — a newer
#     upstream tag alone is not a reason to rebuild.
#
# Env overrides:
#   REPO_ROOT  — directory holding versions.env + docker-compose.yml (default:
#                parent of this script's directory)
#   GH_TOKEN   — GitHub token to lift API rate limits (60/hr unauthenticated)
#   DRY_RUN=1  — force dry-run even with --apply
# Requires: curl, python3, and docker (only for --apply).
# =============================================================================
set -euo pipefail

REPO_ROOT="${REPO_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
VERSIONS_FILE="${REPO_ROOT}/versions.env"
L80_REPO="launch80/L80-CLI"
API="https://api.github.com"

APPLY=0
[[ "${1:-}" == "--apply" ]] && APPLY=1
[[ "${DRY_RUN:-}" == "1" ]] && APPLY=0

[[ -f "$VERSIONS_FILE" ]] || { echo "FATAL: $VERSIONS_FILE not found" >&2; exit 1; }
# shellcheck disable=SC1090
source "$VERSIONS_FILE"

gh_get() { # gh_get <url> — GitHub raw/API GET with optional token
    if [[ -n "${GH_TOKEN:-}" ]]; then
        curl -fsSL -H "Authorization: Bearer ${GH_TOKEN}" "$1"
    else
        curl -fsSL "$1"
    fi
}

manifest_field() { # manifest_field <l80-version> <tool> <field> -> value
    gh_get "https://raw.githubusercontent.com/${L80_REPO}/${1}/internal/pytool/manifest.json" \
        | python3 -c "import json,sys; print(json.load(sys.stdin)['tools']['$2']['$3'])"
}

echo "=== l80-bench pin check =========================================="
echo "Current pins (${VERSIONS_FILE}):"
echo "  L80_VERSION  = ${L80_VERSION}"
echo "  BetterBench  = ${BB_TAG:-?} @ ${BB_REF}"
echo "  QualityBench = ${QB_TAG:-?} @ ${QB_REF}"
echo

echo "Checking upstream for L80-CLI..."
if ! NEW_L80=$(gh_get "${API}/repos/${L80_REPO}/releases/latest" \
        | python3 -c "import json,sys; print(json.load(sys.stdin)['tag_name'])" 2>/dev/null); then
    echo "ERROR: could not query ${L80_REPO} releases (rate limit? set GH_TOKEN)." >&2
    exit 2
fi
echo "  L80-CLI latest release: ${NEW_L80}"

if [[ "$NEW_L80" == "$L80_VERSION" ]]; then
    echo
    echo "Already up to date (${L80_VERSION})."
    echo "Per policy, tool pins follow the L80 manifest — no rebuild needed."
    echo
    echo "For reference, upstream tool tags (NOT auto-applied):"
    for repo in GGZ14/BetterBench launch80/QualityBench; do
        tag=$(gh_get "${API}/repos/${repo}/releases/latest" \
              | python3 -c "import json,sys; print(json.load(sys.stdin)['tag_name'])" 2>/dev/null || echo "?")
        echo "  ${repo}: ${tag}"
    done
    exit 0
fi

echo
echo "New L80 release available: ${L80_VERSION} -> ${NEW_L80}"
echo "Reading tool pins from L80 ${NEW_L80}'s manifest..."

BB_REF_NEW=$(manifest_field "$NEW_L80" betterbench commit)
BB_TAG_NEW=$(manifest_field "$NEW_L80" betterbench ref)
QB_REF_NEW=$(manifest_field "$NEW_L80" qualitybench commit)
QB_TAG_NEW=$(manifest_field "$NEW_L80" qualitybench ref)

echo
echo "Planned changes to versions.env:"
echo "  L80_VERSION: ${L80_VERSION} -> ${NEW_L80}"
echo "  BB_REF:      ${BB_REF} -> ${BB_REF_NEW}   (${BB_TAG_NEW})"
echo "  QB_REF:      ${QB_REF} -> ${QB_REF_NEW}   (${QB_TAG_NEW})"

if [[ "$APPLY" != "1" ]]; then
    echo
    echo "Dry run complete. Re-run with --apply to update versions.env and rebuild."
    exit 0
fi

cp "$VERSIONS_FILE" "${VERSIONS_FILE}.bak"
sed -i \
    -e "s|^L80_VERSION=.*|L80_VERSION=${NEW_L80}|" \
    -e "s|^BB_REF=.*|BB_REF=${BB_REF_NEW}|" \
    -e "s|^BB_TAG=.*|BB_TAG=${BB_TAG_NEW}|" \
    -e "s|^QB_REF=.*|QB_REF=${QB_REF_NEW}|" \
    -e "s|^QB_TAG=.*|QB_TAG=${QB_TAG_NEW}|" \
    "$VERSIONS_FILE"
echo
echo "Updated ${VERSIONS_FILE} (backup: ${VERSIONS_FILE}.bak)"

echo "Rebuilding image..."
docker compose -f "${REPO_ROOT}/docker-compose.yml" build --no-cache l80-bench

echo
echo "Smoke check..."
docker compose -f "${REPO_ROOT}/docker-compose.yml" run --rm l80-bench L80 version
docker compose -f "${REPO_ROOT}/docker-compose.yml" run --rm l80-bench L80 tools check
echo
echo "Done. Review the 'L80 tools check' output above before running benchmarks."