#!/usr/bin/env bash
# Deploys a backend tag on the EC2 host (Section 17.6):
#   scripts/deploy.sh v1.4.0
# 1 checkout the tag · 2 render /opt/iccms/.env from SSM · 3 RDS snapshot if the tag brings new
# migrations · 4 build api/worker/ml · 5 prisma migrate deploy (as iccms_migrator) · 6 up -d ·
# 7 web console from the matching console-v* release (if any) · 8 poll /health/ready for 90 s ·
# 9 on failure: back to the previous tag and exit 1 (a DB restore from the snapshot is manual).
# The env is never printed.
set -euo pipefail
TAG="${1:?usage: deploy.sh <git-tag>}"
APP=/opt/iccms/app
cd "$APP"
export AWS_REGION="${AWS_REGION:-ap-south-1}" AWS_PAGER=""
COMPOSE=(docker compose -f "$APP/deploy/docker-compose.prod.yml" --env-file /opt/iccms/.env)
log() { echo "[deploy $(date -u +%H:%M:%S)] $*"; }

PREV="$(git describe --tags --exact-match 2>/dev/null || git rev-parse --short HEAD)"
git fetch --tags --quiet origin
git rev-parse -q --verify "refs/tags/$TAG" >/dev/null || { echo "deploy: no tag $TAG" >&2; exit 2; }

NEW_MIGRATIONS="$(git diff --name-only "$PREV" "$TAG" -- server/prisma/migrations | head -1)"
log "$PREV → $TAG"
git -c advice.detachedHead=false checkout --quiet "$TAG"

rollback() {
  log "FAILED — rolling back to $PREV"
  git -c advice.detachedHead=false checkout --quiet "$PREV"
  RELEASE_TAG="$PREV" "${COMPOSE[@]}" up -d --build api worker ml >/dev/null 2>&1 || true
  [[ -n "$NEW_MIGRATIONS" ]] && log "migrations of $TAG ran: restore from snapshot $SNAPSHOT if they broke data (DEPLOYMENT.md)"
  exit 1
}

log "render env"
"$APP/scripts/render_env.sh" >/dev/null

SNAPSHOT=""
if [[ -n "$NEW_MIGRATIONS" ]]; then
  SNAPSHOT="iccms-pre-${TAG//./-}-$(date -u +%Y%m%d%H%M)"
  log "new migrations: RDS snapshot $SNAPSHOT"
  aws rds create-db-snapshot --db-instance-identifier iccms-db --db-snapshot-identifier "$SNAPSHOT" >/dev/null
  aws rds wait db-snapshot-available --db-snapshot-identifier "$SNAPSHOT"
fi

export RELEASE_TAG="$TAG"
log "build"
"${COMPOSE[@]}" build api worker ml migrate >/dev/null || rollback
log "migrate"
"${COMPOSE[@]}" --profile tools run --rm migrate || rollback
log "start"
"${COMPOSE[@]}" up -d || rollback

# Web console of the same version, if the release exists (release-console.yml publishes it).
CONSOLE_TAG="console-${TAG}"
if command -v gh >/dev/null && gh release view "$CONSOLE_TAG" >/dev/null 2>&1; then
  dir="/opt/iccms/console-releases/$CONSOLE_TAG"
  mkdir -p "$dir"
  gh release download "$CONSOLE_TAG" --pattern 'iccms-console-*.tar.gz' --dir /tmp --clobber
  tar -xzf "/tmp/iccms-console-$CONSOLE_TAG.tar.gz" -C "$dir"
  ln -sfn "$dir" /opt/iccms/console
  log "console $CONSOLE_TAG"
fi

DOMAIN="$(aws ssm get-parameter --name /iccms/prod/APP_DOMAIN --query Parameter.Value --output text)"
log "health (90 s)"
for _ in $(seq 1 30); do
  if curl -fsS --max-time 3 "https://api.$DOMAIN/api/v1/health/ready" >/dev/null; then
    log "OK $TAG is live"
    exit 0
  fi
  sleep 3
done
rollback
