#!/usr/bin/env bash
# Deploy frontend/vite (ef-pet-dex-catalog) to CapRover.
#
# Default flow: build a Docker image locally, tag it with the commit SHA and
# :latest, push both to GHCR, then deploy by image name using a CapRover app
# token. The image lives outside the VPS, so "No such image" after a prune
# can no longer break the app.
#
# Fallback: --tarball restores the old build-and-upload flow.
#
# Required environment variables (put them in the repo-root .env, which is
# git-ignored; never commit them):
#   GHCR_USER                  GitHub username (lowercase)
#   GHCR_TOKEN                 Classic PAT with read:packages + write:packages
#   CAPROVER_URL               e.g. https://caprover.example.com
#   CAPROVER_APP_TOKEN_EF_PET_DEX_CATALOG   App token from CapRover
#                              (Deployment -> Enable App Token). One variable
#                              per app, named CAPROVER_APP_TOKEN_<APP> with
#                              dashes replaced by underscores, uppercase.
#
# Optional:
#   GHCR_IMAGE_PREFIX          default: ghcr.io/$GHCR_USER
#   CAPROVER_APP_NAME          default: ef-pet-dex-catalog
#
# Flags:
#   --tarball       old flow: tar the source and upload it for VPS build
#   --yes           skip the production deploy confirmation
#   --no-push       build only (no push, no deploy)
#   --image TAG     rollback: redeploy an existing image tag (e.g. an old
#                   commit SHA) without building or pushing
#
# Usage:
#   support/deploy.sh                 # image flow
#   support/deploy.sh --tarball       # old flow
#   support/deploy.sh --yes           # no confirmation prompt

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
APP_DIR="$REPO_ROOT/frontend/vite"

USE_TARBALL=0
ASSUME_YES=0
PUSH=1
ROLLBACK_IMAGE=""
while [ $# -gt 0 ]; do
    case "$1" in
        --tarball) USE_TARBALL=1 ;;
        --yes)     ASSUME_YES=1 ;;
        --no-push) PUSH=0 ;;
        --image)
            [ $# -ge 2 ] || die "--image needs a tag argument"
            ROLLBACK_IMAGE="$2"; shift ;;
        *) echo "Unknown flag: $1" >&2; exit 1 ;;
    esac
    shift
done

# Load repo-root .env if present (user-owned, never written by this script).
if [ -f "$REPO_ROOT/.env" ]; then
    # shellcheck disable=SC1091
    set -a
    . "$REPO_ROOT/.env"
    set +a
fi

APP_NAME="${CAPROVER_APP_NAME:-ef-pet-dex-catalog}"
CAPROVER_URL="${CAPROVER_URL:?CAPROVER_URL is required (repo-root .env or environment)}"
CAPROVER_URL="${CAPROVER_URL%/}"

app_token_var() {
    # CAPROVER_APP_TOKEN_<APP>: uppercase, dashes -> underscores.
    printf 'CAPROVER_APP_TOKEN_%s' "$(printf '%s' "$1" | tr '[:lower:]-' '[:upper:]_')"
}

die() { echo "ERROR: $*" >&2; exit 1; }

if [ "$USE_TARBALL" = "1" ]; then
    # Old flow: tarball upload, CapRover builds on the VPS.
    cd "$APP_DIR"
    TAR_FILE="build-ef-pet-dex-catalog.tar"
    tar --exclude='*/node_modules*' --exclude='*/dist*' -cvf "$TAR_FILE" .
    caprover deploy \
        --caproverUrl "$CAPROVER_URL" \
        --appName "$APP_NAME" \
        --tarFile "./$TAR_FILE"
    exit 0
fi

# Image flow ----------------------------------------------------------------

GHCR_USER="${GHCR_USER:?GHCR_USER is required (GitHub username, lowercase)}"
GHCR_TOKEN="${GHCR_TOKEN:?GHCR_TOKEN is required (classic PAT with write:packages)}"
GHCR_IMAGE_PREFIX="${GHCR_IMAGE_PREFIX:-ghcr.io/$GHCR_USER}"
# Guard: the prefix must point at GHCR. Without a registry host, Docker
# silently falls back to Docker Hub and the push fails with "denied".
case "$GHCR_IMAGE_PREFIX" in
    */*) ;; # already has a host (e.g. ghcr.io/user)
    *) echo "WARNING: GHCR_IMAGE_PREFIX has no registry host; using ghcr.io/$GHCR_IMAGE_PREFIX" >&2
       GHCR_IMAGE_PREFIX="ghcr.io/$GHCR_IMAGE_PREFIX" ;;
esac

TOKEN_VAR="$(app_token_var "$APP_NAME")"
APP_TOKEN="${!TOKEN_VAR:-}"
if [ -z "$APP_TOKEN" ]; then
    # Fallback: master password (less privileged apps prefer the app token).
    APP_TOKEN="${CAPROVER_PASSWORD:-}"
    [ -n "$APP_TOKEN" ] || die "$TOKEN_VAR (or CAPROVER_PASSWORD) is required"
    echo "WARNING: using CAPROVER_PASSWORD fallback; prefer $TOKEN_VAR" >&2
fi

# Image references must be lowercase for GHCR.
IMAGE_PREFIX="$(printf '%s' "$GHCR_IMAGE_PREFIX" | tr '[:upper:]' '[:lower:]')"
IMAGE_APP="$(printf '%s' "$APP_NAME" | tr '[:upper:]' '[:lower:]')"
IMAGE_BASE="$IMAGE_PREFIX/$IMAGE_APP"

# Rollback flow ---------------------------------------------------------------

if [ -n "$ROLLBACK_IMAGE" ]; then
    [ "$USE_TARBALL" = "0" ] || die "--image cannot be combined with --tarball"
    case "$ROLLBACK_IMAGE" in
        "$IMAGE_BASE"/*) ;;                 # full ref already
        *) ROLLBACK_IMAGE="$IMAGE_BASE:$ROLLBACK_IMAGE" ;;  # bare tag -> full ref
    esac
    echo "==> rollback deploy $ROLLBACK_IMAGE"
    if [ "$ASSUME_YES" != "1" ]; then
        printf 'Deploy %s to CapRover (%s)? [y/N] ' "$ROLLBACK_IMAGE" "$APP_NAME"
        read -r REPLY
        case "$REPLY" in
            y|Y|yes|Yes) ;;
            *) echo "Aborted."; exit 1 ;;
        esac
    fi
    caprover deploy \
        --caproverUrl "$CAPROVER_URL" \
        --appName "$APP_NAME" \
        --imageName "$ROLLBACK_IMAGE" \
        --appToken "$APP_TOKEN"
    echo "==> rolled back to $ROLLBACK_IMAGE"
    exit 0
fi

# 1. Quality checks, same order as the manual flow.
echo "==> lint"
(cd "$APP_DIR" && npm run lint)
echo "==> npm audit"
(cd "$APP_DIR" && npm audit --audit-level=high)

# 2. Resolve the commit SHA for the tags.
cd "$REPO_ROOT"
SHA="$(git rev-parse --short=12 HEAD)"
if [ -n "$(git status --porcelain)" ]; then
    echo "WARNING: working tree is dirty; the tag will not match a clean commit."
fi

SHA_TAG="$IMAGE_BASE:$SHA"
LATEST_TAG="$IMAGE_BASE:latest"

# 3. Collect VITE_* vars from .env.production into a single build-arg
#    (base64 so any characters survive). Vite inlines them at build time.
VITE_ARG=""
if [ -f "$APP_DIR/.env.production" ]; then
    VITE_ENVS="$(grep -E '^\s*VITE_[A-Za-z0-9_]+=' "$APP_DIR/.env.production" \
        | sed 's/\r$//' || true)"
    if [ -n "$VITE_ENVS" ]; then
        VITE_ARG="--build-arg VITE_ENV_FILE_B64=$(printf '%s' "$VITE_ENVS" | base64 -w0)"
        echo "==> passing $(printf '%s' "$VITE_ENVS" | grep -cE '^VITE_') VITE_* vars as build args"
    fi
fi

echo "==> docker build $SHA_TAG (+ :latest)"
docker build -f "$APP_DIR/Dockerfile" $VITE_ARG \
    -t "$SHA_TAG" -t "$LATEST_TAG" "$APP_DIR"

if [ "$PUSH" = "0" ]; then
    echo "==> --no-push: build finished, stopping here."
    exit 0
fi

# 4. Push. Token goes to Docker via stdin, never argv, never logs.
printf '%s' "$GHCR_TOKEN" | docker login ghcr.io -u "$GHCR_USER" --password-stdin
docker push "$SHA_TAG"
docker push "$LATEST_TAG"

# 5. Deploy by image name. Confirmation required for production.
if [ "$ASSUME_YES" != "1" ]; then
    printf 'Deploy %s to CapRover (%s)? [y/N] ' "$SHA_TAG" "$APP_NAME"
    read -r REPLY
    case "$REPLY" in
        y|Y|yes|Yes) ;;
        *) echo "Aborted."; exit 1 ;;
    esac
fi

echo "==> caprover deploy $SHA_TAG"
# Note: the caprover CLI only accepts the app token as a CLI option (no
# stdin/env support). The value comes from the env var above, so the secret
# never appears in the script, shell history, or output.
caprover deploy \
    --caproverUrl "$CAPROVER_URL" \
    --appName "$APP_NAME" \
    --imageName "$SHA_TAG" \
    --appToken "$APP_TOKEN"

echo "==> deployed $SHA_TAG to $APP_NAME"
echo "    rollback: support/deploy.sh --image <old-sha> --yes"
