#!/usr/bin/env bash
# Builds /opt/iccms/.env from SSM /iccms/prod (Section 17.6). Runs on the EC2 host (instance role).
# Never prints values. The RDS master password and httpSMS-only secrets are NOT written here: the
# app connects as iccms_app (DML only) and migrations as iccms_migrator (W-4, roles.sql).
set -euo pipefail
OUT="${ENV_OUT:-/opt/iccms/.env}"
export AWS_REGION="${AWS_REGION:-ap-south-1}" AWS_PAGER=""
command -v jq >/dev/null || { echo "render_env: jq is required" >&2; exit 1; }

json="$(aws ssm get-parameters-by-path --path /iccms/prod --recursive --with-decryption --query 'Parameters[].{n:Name,v:Value}' --output json)"
get() { jq -r --arg n "/iccms/prod/$1" '.[] | select(.n==$n) | .v' <<<"$json"; }
need() { local v; v="$(get "$1")"; [[ -n "$v" ]] || { echo "render_env: SSM /iccms/prod/$1 is missing" >&2; exit 1; }; printf '%s' "$v"; }

# Required values are assigned first: a failing $(need …) inside a command's arguments would not
# stop the script under `set -e`, and a URL with an empty password could be written.
DOMAIN="$(need APP_DOMAIN)"
DB_HOST="$(need DB_HOST)"
APP_PW="$(need DB_APP_PASSWORD)"
MIG_PW="$(need DB_MIGRATOR_PASSWORD)"
SUPABASE_URL="$(need SUPABASE_URL)"
API="https://api.$DOMAIN"

# Kept out of the app env on purpose; everything else in /iccms/prod is passed through by name.
SKIP='^(DB_MASTER_PASSWORD|DB_APP_PASSWORD|DB_MIGRATOR_PASSWORD|DB_HOST|APP_DOMAIN|HTTPSMS_DB_PASSWORD|HTTPSMS_FIREBASE_CREDENTIALS_JSON|HTTPSMS_TURNSTILE_SECRET)$'

tmp="$(mktemp "$(dirname "$OUT")/.env.XXXXXX")"
chmod 600 "$tmp"
trap 'rm -f "$tmp"' EXIT
line() { # KEY VALUE — single-quoted (literal in compose env files); refuse what cannot be quoted
  case "$2" in *"'"*|*$'\n'*) echo "render_env: $1 contains a quote or a newline; store it base64" >&2; exit 1;; esac
  printf "%s='%s'\n" "$1" "$2" >> "$tmp"
}

line NODE_ENV production
line PORT 3000
line APP_BASE_URL "$API"
line CORS_ORIGINS "$API"
line LOG_LEVEL info
line AWS_REGION "$AWS_REGION"
line DATABASE_URL "postgresql://iccms_app:$APP_PW@$DB_HOST:5432/iccms?sslmode=require"
line MIGRATION_DATABASE_URL "postgresql://iccms_migrator:$MIG_PW@$DB_HOST:5432/iccms?sslmode=require"
line REDIS_URL redis://redis:6379
line KAFKA_BROKERS kafka:9092
line INFLUX_URL http://influxdb:8086
line INFLUX_ORG iccms
line INFLUX_BUCKET telemetry
line MQTT_URL mqtt://mosquitto:1883
line MQTT_BRIDGE_USERNAME iccms-bridge
line ML_SERVICE_URL http://ml:8000
line SMS_PROVIDER httpsms
line HTTPSMS_API_URL http://httpsms-api:8000
line GITHUB_RELEASES_REPO "$(get GITHUB_RELEASES_REPO)"
[[ -n "$(get SUPABASE_JWKS_URL)" ]] || line SUPABASE_JWKS_URL "$SUPABASE_URL/auth/v1/.well-known/jwks.json"

# Values travel base64-encoded (jq @tsv would escape newlines and backslashes). JSON credentials
# stay base64 in the file (FIREBASE_CREDENTIALS_JSON accepts raw or base64); others are decoded.
while IFS=$'	' read -r name b64; do
  key="${name##*/}"
  [[ "$key" =~ $SKIP ]] && continue
  grep -q "^$key=" "$tmp" && continue
  if [[ "$key" == *_JSON ]]; then value="$b64"; else value="$(base64 -d <<<"$b64")"; fi
  line "$key" "$value"
done < <(jq -r '.[] | "\(.n)	\(.v | @base64)"' <<<"$json")

mv "$tmp" "$OUT"
trap - EXIT
echo "render_env: wrote $OUT ($(wc -l < "$OUT") variables, values not shown)"
