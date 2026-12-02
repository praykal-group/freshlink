#!/usr/bin/env bash
# Runs the PRODUCTION compose locally and checks it (M14, before any AWS spend):
#   deploy/prod_check/run.sh          (KEEP=1 leaves the stack running)
# 1 roles.sql on a fresh Postgres as the master user (as on RDS) · 2 migrations as iccms_migrator
# (migrate image) · 3 W-4: iccms_app may INSERT but not UPDATE/DELETE trace_events · 4 every
# service up with NODE_ENV=production (env schema) · 5 /health/ready · 6 a device publishes over
# MQTT TLS on 8883 (private CA) and the point reaches InfluxDB · 7 a client without credentials is
# refused; the plain 1883 listener is not reachable from the host.
# Needs Docker, openssl, python + paho-mqtt (simulator/requirements.txt). Throwaway secrets only.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
W="$(mktemp -d)"
# Windows (Git Bash): one C:/… path that bash, openssl, docker and python all accept, and no MSYS
# argument rewriting (it would turn -subj "/CN=…" into a path). Linux: unchanged.
if command -v cygpath >/dev/null; then W="$(cygpath -m "$W")"; ROOT="$(cygpath -m "$ROOT")"; export MSYS_NO_PATHCONV=1; fi
WD="$W"
DB_MASTER_PASSWORD="$(openssl rand -hex 16)"; export DB_MASTER_PASSWORD
APP_PW="$(openssl rand -hex 16)" MIG_PW="$(openssl rand -hex 16)" BRIDGE_PW="$(openssl rand -hex 16)"
INFLUX_TOKEN="$(openssl rand -hex 24)" ML_TOKEN="$(openssl rand -hex 16)" DEVICE_SECRET="$(openssl rand -hex 12)"
PASS=0 FAIL=0
ok() { echo "  PASS $*"; PASS=$((PASS + 1)); }
bad() { echo "  FAIL $*"; FAIL=$((FAIL + 1)); }
step() { printf '\n== %s\n' "$*"; }

# private CA + broker certificate (SAN: mosquitto, localhost)
step "TLS material (throwaway CA)"
mkdir -p "$W/certs"
openssl req -x509 -newkey rsa:2048 -nodes -days 1 -subj "/CN=iccms-check-ca" -keyout "$W/ca.key" -out "$W/ca.pem" 2>/dev/null
openssl req -newkey rsa:2048 -nodes -subj "/CN=localhost" -keyout "$W/certs/privkey.pem" -out "$W/srv.csr" 2>/dev/null
printf 'subjectAltName=DNS:localhost,DNS:mosquitto,IP:127.0.0.1\n' > "$W/san.ext"
openssl x509 -req -in "$W/srv.csr" -CA "$W/ca.pem" -CAkey "$W/ca.key" -CAcreateserial -days 1 -extfile "$W/san.ext" -out "$W/certs/fullchain.pem" 2>/dev/null
chmod 644 "$W/certs/"*.pem

# the env render_env.sh would write, with throwaway values and the local db instead of RDS
cat > "$W/iccms.env" <<EOF
NODE_ENV='production'
PORT='3000'
APP_BASE_URL='https://api.iccms.test'
CORS_ORIGINS='https://api.iccms.test'
LOG_LEVEL='info'
DATABASE_URL='postgresql://iccms_app:$APP_PW@db:5432/iccms'
MIGRATION_DATABASE_URL='postgresql://iccms_migrator:$MIG_PW@db:5432/iccms'
REDIS_URL='redis://redis:6379'
KAFKA_BROKERS='kafka:9092'
INFLUX_URL='http://influxdb:8086'
INFLUX_TOKEN='$INFLUX_TOKEN'
INFLUX_ADMIN_PASSWORD='$(openssl rand -hex 12)'
INFLUX_ORG='iccms'
INFLUX_BUCKET='telemetry'
MQTT_URL='mqtt://mosquitto:1883'
MQTT_BRIDGE_USERNAME='iccms-bridge'
MQTT_BRIDGE_PASSWORD='$BRIDGE_PW'
MQTT_DEVICE_USERS='dev-001:DEV-001:$DEVICE_SECRET'
ML_SERVICE_URL='http://ml:8000'
ML_INTERNAL_TOKEN='$ML_TOKEN'
SUPABASE_URL='https://example.supabase.co'
TRACE_SIGNING_KEY='$(openssl rand -hex 32)'
OFFER_TOKEN_SECRET='$(openssl rand -hex 32)'
SMS_PROVIDER='httpsms'
HTTPSMS_API_URL='http://httpsms-api:8000'
HTTPSMS_API_KEY='check-only'
HTTPSMS_FROM_NUMBER='+910000000000'
SEED_DEVICE_SECRET='$DEVICE_SECRET'
EOF
export ICCMS_ENV_FILE="$WD/iccms.env" MQTT_CERTS_DIR="$WD/certs" RELEASE_TAG=prodcheck MQTT_TLS_PORT="${MQTT_TLS_PORT:-18883}"
C=(docker compose -p iccms-prodcheck -f "$ROOT/deploy/docker-compose.prod.yml" -f "$ROOT/deploy/prod_check/docker-compose.local.yml" --env-file "$WD/iccms.env")
cleanup() { if [[ "${KEEP:-}" != 1 ]]; then "${C[@]}" --profile tools down -v >/dev/null 2>&1 || true; rm -rf "$W"; fi; }
trap cleanup EXIT
psql_as() { "${C[@]}" exec -T -e PGPASSWORD="$2" db psql -h 127.0.0.1 -U "$1" -d iccms -v ON_ERROR_STOP=1 -qtA "${@:3}"; }

step "build (api/worker, migrate, ml)"
"${C[@]}" --profile tools build api migrate ml >/dev/null && ok "images built" || { bad "build"; exit 1; }

step "roles.sql on a fresh Postgres 16 as the master user"
"${C[@]}" up -d --wait db >/dev/null
psql_as iccms_master "$DB_MASTER_PASSWORD" -v app_password="$APP_PW" -v migrator_password="$MIG_PW" -f - < "$ROOT/server/prisma/sql/roles.sql" && ok "roles created (before any table exists, as on a new RDS)" || { bad "roles.sql"; exit 1; }

step "migrations as iccms_migrator, seed"
"${C[@]}" --profile tools run --rm -T -e DATABASE_URL="postgresql://iccms_migrator:$MIG_PW@db:5432/iccms" migrate npx prisma migrate deploy > "$W/migrate.log" 2>&1 \
  && ok "prisma migrate deploy ($(grep -c 'Applying migration' "$W/migrate.log" || true) migrations)" || { bad "migrate"; tail -20 "$W/migrate.log"; exit 1; }
"${C[@]}" --profile tools run --rm -T -e DATABASE_URL="postgresql://iccms_migrator:$MIG_PW@db:5432/iccms" -e SEED_DEVICE_SECRET="$DEVICE_SECRET" migrate npx prisma db seed > "$W/seed.log" 2>&1 && ok "seed" || { bad "seed"; tail -20 "$W/seed.log"; }

step "W-4 permissions of iccms_app"
[[ "$(psql_as iccms_app "$APP_PW" -c "SELECT has_table_privilege('trace_events','INSERT') AND has_table_privilege('trace_events','SELECT')")" == t ]] && ok "iccms_app can INSERT/SELECT trace_events" || bad "insert/select"
# Output captured first: under `set -o pipefail`, `psql … | grep -q` takes psql's failing exit
# code, so a correctly refused statement would read as "allowed".
denied() { local out; out="$(psql_as iccms_app "$APP_PW" -c "$1" 2>&1 || true)"; grep -q 'permission denied' <<<"$out"; }
denied "UPDATE trace_events SET seq = seq WHERE false" && ok "UPDATE trace_events → permission denied" || bad "UPDATE allowed"
denied "DELETE FROM trace_events WHERE false" && ok "DELETE trace_events → permission denied" || bad "DELETE allowed"
denied "CREATE TABLE x_check(i int)" && ok "iccms_app cannot create tables (DML only)" || bad "DDL allowed"
denied "UPDATE batches SET weight_kg = weight_kg WHERE false" && bad "UPDATE on batches refused (should be allowed)" || ok "iccms_app can UPDATE ordinary tables"

step "the whole stack with NODE_ENV=production"
if "${C[@]}" up -d --wait --wait-timeout 300 > "$W/up.log" 2>&1; then ok "all services healthy"; else bad "services"; "${C[@]}" ps; tail -30 "$W/up.log"; fi
code="$(curl -s -o "$W/ready.json" -w '%{http_code}' http://127.0.0.1:3000/api/v1/health/ready || true)"
[[ "$code" == 200 ]] && ok "/api/v1/health/ready 200 $(cat "$W/ready.json")" || { bad "/health/ready $code"; cat "$W/ready.json" 2>/dev/null; "${C[@]}" logs --tail 30 api; }
"${C[@]}" logs worker 2>&1 | grep -qi "invalid environment" && bad "worker env" || ok "worker started with the production env schema"

step "MQTT over TLS ($MQTT_TLS_PORT → 8883, private CA) → Kafka → InfluxDB"
# The bridge's persistent session (QoS 1) only queues packets once it has subscribed for the first
# time: on a brand-new stack, publish after that (on a running host it survives worker restarts).
for _ in $(seq 1 60); do "${C[@]}" logs worker 2>&1 | grep -q "mqtt bridge subscribed" && break; sleep 2; done
"${PYTHON:-python}" "$ROOT/simulator/sim.py" --devices 1 --scenario "$ROOT/simulator/scenarios/normal.yaml" --broker "mqtts://localhost:$MQTT_TLS_PORT" --cafile "$W/ca.pem" \
  --secret "$DEVICE_SECRET" --duration-min 5 --interval 60 --speedup 120 > "$W/sim.log" 2>&1 && ok "simulator published over TLS: $(tail -1 "$W/sim.log")" || { bad "simulator"; tail -5 "$W/sim.log"; }
n=0
for _ in $(seq 1 30); do
  n="$("${C[@]}" exec -T influxdb influx query -t "$INFLUX_TOKEN" -o iccms 'from(bucket:"telemetry") |> range(start:-30d) |> filter(fn:(r)=> r._field=="temp_c") |> count()' 2>/dev/null | awk 'NF && $NF ~ /^[0-9]+$/ {s+=$NF} END{print s+0}')"
  [[ "$n" -gt 0 ]] && break
  sleep 2
done
[[ "$n" -gt 0 ]] && ok "InfluxDB has $n temperature points from the TLS device" || bad "no telemetry in InfluxDB"

step "refusals"
"${PYTHON:-python}" - "$W/ca.pem" "$MQTT_TLS_PORT" <<'PY' && ok "TLS client without credentials refused" || bad "anonymous client accepted"
import sys, ssl, paho.mqtt.client as mqtt
rc = {}
c = mqtt.Client(mqtt.CallbackAPIVersion.VERSION2)
c.tls_set(ca_certs=sys.argv[1])
c.on_connect = lambda cl, u, f, reason, p: rc.setdefault('r', reason)
c.connect('localhost', int(sys.argv[2])); c.loop_start()
import time
for _ in range(20):
    if 'r' in rc: break
    time.sleep(0.5)
c.loop_stop()
sys.exit(0 if rc.get('r') is not None and rc['r'].is_failure else 1)
PY
if "${PYTHON:-python}" -c "import socket;s=socket.socket();s.settimeout(2);s.connect(('127.0.0.1',1883))" 2>/dev/null; then bad "port 1883 reachable from the host"; else ok "plain 1883 not reachable from the host"; fi

printf '\nprod_check: %d passed, %d failed\n' "$PASS" "$FAIL"
[[ "$FAIL" -eq 0 ]]
