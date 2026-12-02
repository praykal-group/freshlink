#!/usr/bin/env bash
# Writes httpSMS's api/.env from its own api/.env.docker template + SSM (Section 17.11), so no
# secret is typed by hand. Also writes /opt/iccms/httpsms.env (the database password for the
# compose override). Never prints values. The web UI's .env (Firebase web config, Turnstile site
# key) holds public values and is filled by hand from the httpSMS README.
set -euo pipefail
H=/opt/iccms/httpsms
export AWS_REGION="${AWS_REGION:-ap-south-1}" AWS_PAGER=""
p() { aws ssm get-parameter --name "/iccms/prod/$1" ${2:+--with-decryption} --query Parameter.Value --output text 2>/dev/null || true; }
need() { local v; v="$(p "$1" x)"; [[ -n "$v" && "$v" != None ]] || { echo "render_httpsms_env: SSM /iccms/prod/$1 is missing" >&2; exit 1; }; printf '%s' "$v"; }

DOMAIN="$(need APP_DOMAIN)"
DB_PW="$(need HTTPSMS_DB_PASSWORD)"
FIREBASE="$(need HTTPSMS_FIREBASE_CREDENTIALS_JSON)"
TURNSTILE="$(need HTTPSMS_TURNSTILE_SECRET)"
SMTP_PASS="$(p SMTP_PASS x)"

[[ -f "$H/api/.env.docker" ]] || { echo "render_httpsms_env: clone httpSMS to $H first" >&2; exit 1; }
tmp="$(mktemp "$H/api/.env.XXXXXX")"; chmod 600 "$tmp"; trap 'rm -f "$tmp"' EXIT
cp "$H/api/.env.docker" "$tmp"
setkv() { # KEY VALUE: replace the KEY= line of the template (append if absent); value kept on one line
  local k="$1" v; v="$(printf '%s' "$2" | tr -d '\n')"
  python3 - "$tmp" "$k" "$v" <<'PY'
import sys
path, key, val = sys.argv[1:4]
lines = open(path, encoding='utf-8').read().splitlines()
out, done = [], False
for l in lines:
    if l.split('=', 1)[0].strip() == key:
        out.append(f'{key}={val}'); done = True
    else:
        out.append(l)
if not done: out.append(f'{key}={val}')
open(path, 'w', encoding='utf-8').write('\n'.join(out) + '\n')
PY
}
setkv ENV production
setkv GCP_PROJECT_ID iccms-httpsms
setkv APP_URL "https://sms.$DOMAIN"
setkv SWAGGER_HOST "sms.$DOMAIN"
setkv DATABASE_URL "postgresql://dbusername:$DB_PW@postgres:5432/httpsms"
setkv DATABASE_URL_DEDICATED "postgresql://dbusername:$DB_PW@postgres:5432/httpsms"
setkv REDIS_URL "redis://redis:6379"
setkv FIREBASE_CREDENTIALS "$FIREBASE"
setkv CLOUDFLARE_TURNSTILE_SECRET_KEY "$TURNSTILE"
for k in SMTP_HOST SMTP_PORT SMTP_USERNAME SMTP_FROM_EMAIL; do v="$(p "$k")"; [[ -n "$v" && "$v" != None ]] && setkv "$k" "$v"; done
[[ -n "$SMTP_PASS" && "$SMTP_PASS" != None ]] && setkv SMTP_PASSWORD "$SMTP_PASS"
# the "system user" of the events queue (httpSMS README); stored once in SSM
for k in EVENTS_QUEUE_USER_ID EVENTS_QUEUE_USER_API_KEY; do v="$(p "HTTPSMS_$k" x)"; [[ -n "$v" && "$v" != None ]] && setkv "$k" "$v"; done
mv "$tmp" "$H/api/.env"; trap - EXIT
umask 077; printf "HTTPSMS_DB_PASSWORD='%s'\n" "$DB_PW" > /opt/iccms/httpsms.env
echo "render_httpsms_env: wrote $H/api/.env and /opt/iccms/httpsms.env (values not shown)"
