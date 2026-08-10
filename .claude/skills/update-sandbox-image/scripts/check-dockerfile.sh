#!/usr/bin/env bash
# Pre-rebuild checks for the sandbox Dockerfile.
#
# Runs BuildKit's own linter, confirms the base image tag exists, and flags the
# pitfalls that come from RUN executing under sh rather than bash.
#
# Usage: check-dockerfile.sh [path/to/Dockerfile]
# Exit:  0 = no structural problems (warnings may still be printed)
#        1 = a structural problem that would break or misbuild the image
#        2 = usage error

set -uo pipefail

DOCKERFILE="${1:-.devcontainer/Dockerfile}"

if [ ! -r "$DOCKERFILE" ]; then
    echo "Cannot read $DOCKERFILE" >&2
    exit 2
fi

CONTEXT=$(dirname "$DOCKERFILE")
fails=0
warns=0

fail() { echo "FAIL  $*"; fails=$((fails + 1)); }
warn() { echo "WARN  $*"; warns=$((warns + 1)); }
ok()   { echo "ok    $*"; }

# Collapse line continuations so each instruction is one logical line, which is
# how the shell ultimately sees a RUN body.
logical=$(sed -e ':a' -e '/\\$/{N;s/\\\n//;ta}' "$DOCKERFILE")

# --- 1. BuildKit lint -------------------------------------------------------
if command -v docker >/dev/null && docker info >/dev/null 2>&1; then
    if out=$(docker build --check -f "$DOCKERFILE" --build-arg TZ="${TZ:-UTC}" "$CONTEXT" 2>&1); then
        ok "docker build --check passed"
    else
        fail "docker build --check reported problems:"
        echo "$out" | sed 's/^/        /'
    fi
else
    warn "docker unavailable, skipped build --check and the base image probe"
fi

# --- 2. Base image tag exists ----------------------------------------------
base=$(awk '/^FROM /{print $2; exit}' "$DOCKERFILE")
if [ -n "$base" ]; then
    if command -v docker >/dev/null && docker info >/dev/null 2>&1; then
        if docker manifest inspect "$base" >/dev/null 2>&1; then
            ok "base image $base exists in the registry"
        else
            fail "base image $base cannot be resolved - typo, or the tag does not exist"
        fi
    fi
else
    fail "no FROM instruction found"
fi

# --- 3. USER bracketing -----------------------------------------------------
# Any root step must return to node; the image must not end as root.
last_user=$(awk '/^USER /{u=$2} END{print u}' "$DOCKERFILE")
if [ -z "$last_user" ]; then
    warn "no USER instruction; the image runs as the base image's default user"
elif [ "$last_user" = "node" ]; then
    ok "final USER is node"
else
    fail "final USER is '$last_user' - a root-bracketed step was not closed with USER node"
fi

# --- 4. sh semantics inside RUN --------------------------------------------
# A pipe reports only the last command's status and sh has no pipefail, so a
# truncated download is indistinguishable from a good one.
# Match tar as a word after the pipe: a glob on "*tar*" also hits --target.
while IFS= read -r line; do
    if [[ "$line" == RUN* && "$line" == *curl* && "$line" =~ \|[[:space:]]*tar[[:space:]] ]]; then
        warn "curl piped into tar - sh has no pipefail, so a truncated download passes:"
        echo "        ${line:0:110}..."
    fi
done <<< "$logical"

# An &&-chained loop body that fails simply moves to the next iteration, and the
# instruction can still exit 0.
while IFS= read -r line; do
    case "$line" in
        RUN*for\ *\;\ do*)
            case "$line" in
                *"|| exit 1"*) : ;;
                *) warn "for loop in RUN without '|| exit 1' - a failing iteration is swallowed:"
                   echo "        ${line:0:110}..." ;;
            esac
            ;;
    esac
done <<< "$logical"

# --- 5. Heredoc styles (informational) -------------------------------------
# Unquoted <<EOF expands at build time; <<'EOF' reaches the file verbatim for
# per-shell evaluation. Both are used deliberately here, so only report them.
unquoted=$(grep -c "<<[A-Za-z]" "$DOCKERFILE" || true)
quoted=$(grep -c "<<'" "$DOCKERFILE" || true)
if [ "$unquoted" -gt 0 ] || [ "$quoted" -gt 0 ]; then
    ok "heredocs: $unquoted build-time expanding, $quoted verbatim - confirm each is intended"
fi

echo
echo "$fails failing, $warns warning(s)"
[ "$fails" -eq 0 ]
