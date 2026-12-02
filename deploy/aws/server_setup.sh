#!/usr/bin/env bash
# One-time setup of the EC2 host (Section 17.4). Run on the instance, from the clone:
#   git clone https://github.com/<owner>/<repo>.git /opt/iccms/app   (after: sudo mkdir -p /opt/iccms && sudo chown ubuntu: /opt/iccms)
#   ADMIN_IP=<your public ip> CERT_EMAIL=<email> /opt/iccms/app/deploy/aws/server_setup.sh
# Needs: the DNS A records api./mqtt./sms.<domain> → this instance's Elastic IP (for certbot), the
# SSM parameters from provision.sh, the instance role. Safe to re-run.
set -euo pipefail
: "${ADMIN_IP:?set ADMIN_IP (your public IP: the only address allowed on the httpSMS dashboard)}"
: "${CERT_EMAIL:?set CERT_EMAIL (certificate expiry notices)}"
export AWS_REGION="${AWS_REGION:-ap-south-1}" AWS_PAGER=""
APP=/opt/iccms/app
step() { printf '\n== %s\n' "$*"; }

step "packages, Docker, swap"
sudo apt-get update -q
sudo DEBIAN_FRONTEND=noninteractive apt-get -yq upgrade
sudo DEBIAN_FRONTEND=noninteractive apt-get -yq install ca-certificates curl git nginx certbot postgresql-client unattended-upgrades fail2ban jq unzip gh
command -v aws >/dev/null || { curl -fsS https://awscli.amazonaws.com/awscli-exe-linux-x86_64.zip -o /tmp/awscli.zip && unzip -q -o /tmp/awscli.zip -d /tmp && sudo /tmp/aws/install && rm -rf /tmp/aws /tmp/awscli.zip; }
command -v docker >/dev/null || { curl -fsSL https://get.docker.com | sudo sh; sudo usermod -aG docker ubuntu; }
if ! swapon --show | grep -q /swapfile; then
  sudo fallocate -l 4G /swapfile && sudo chmod 600 /swapfile && sudo mkswap /swapfile >/dev/null && sudo swapon /swapfile
  grep -q '^/swapfile' /etc/fstab || echo '/swapfile none swap sw 0 0' | sudo tee -a /etc/fstab >/dev/null
fi
sudo dpkg-reconfigure -f noninteractive unattended-upgrades

DOMAIN="$(aws ssm get-parameter --name /iccms/prod/APP_DOMAIN --query Parameter.Value --output text)"
DB_HOST="$(aws ssm get-parameter --name /iccms/prod/DB_HOST --query Parameter.Value --output text)"

step "database roles on RDS (roles.sql, as the master user; passwords never echoed)"
curl -fsS -o /opt/iccms/rds-global-bundle.pem https://truststore.pki.rds.amazonaws.com/global/global-bundle.pem
PGPASSWORD="$(aws ssm get-parameter --name /iccms/prod/DB_MASTER_PASSWORD --with-decryption --query Parameter.Value --output text)" \
psql "host=$DB_HOST dbname=iccms user=iccms_master sslmode=verify-full sslrootcert=/opt/iccms/rds-global-bundle.pem" -v ON_ERROR_STOP=1 -q \
  -v app_password="$(aws ssm get-parameter --name /iccms/prod/DB_APP_PASSWORD --with-decryption --query Parameter.Value --output text)" \
  -v migrator_password="$(aws ssm get-parameter --name /iccms/prod/DB_MIGRATOR_PASSWORD --with-decryption --query Parameter.Value --output text)" \
  -f "$APP/server/prisma/sql/roles.sql"

step "TLS: one certificate for api./mqtt./sms.$DOMAIN (webroot)"
sudo mkdir -p /var/www/letsencrypt /opt/iccms/console-releases
sudo rm -f /etc/nginx/sites-enabled/default
# 1) HTTP only, so certbot can answer the challenge before any certificate exists
sed "s/__DOMAIN__/$DOMAIN/g" "$APP/deploy/nginx/iccms.conf" | awk '/^map \$http_upgrade/{exit} {print}' | sudo tee /etc/nginx/sites-available/iccms >/dev/null
sudo ln -sfn /etc/nginx/sites-available/iccms /etc/nginx/sites-enabled/iccms
sudo nginx -t -q && sudo systemctl reload nginx
sudo certbot certonly --webroot -w /var/www/letsencrypt -d "api.$DOMAIN" -d "mqtt.$DOMAIN" -d "sms.$DOMAIN" -m "$CERT_EMAIL" --agree-tos -n --keep-until-expiring
# 2) the full TLS configuration
sed "s/__DOMAIN__/$DOMAIN/g" "$APP/deploy/nginx/iccms.conf" | sudo tee /etc/nginx/sites-available/iccms >/dev/null
sed -e "s/__DOMAIN__/$DOMAIN/g" -e "s/__ADMIN_IP__/$ADMIN_IP/g" "$APP/deploy/nginx/httpsms.conf" | sudo tee /etc/nginx/sites-available/httpsms >/dev/null
sudo ln -sfn /etc/nginx/sites-available/httpsms /etc/nginx/sites-enabled/httpsms
sudo ln -sfn /opt/iccms/console /var/www/iccms-console
sudo nginx -t -q && sudo systemctl reload nginx
# Mosquitto gets its own copy of the certificate after every renewal (D-161)
sudo install -m 755 "$APP/scripts/certbot_mqtt_hook.sh" /etc/letsencrypt/renewal-hooks/deploy/iccms-mqtt.sh
sudo CERT_LINEAGE="/etc/letsencrypt/live/api.$DOMAIN" /etc/letsencrypt/renewal-hooks/deploy/iccms-mqtt.sh

step "CloudWatch log groups (14-day retention)"
for s in api worker migrate ml kafka mosquitto influxdb redis httpsms; do
  aws logs create-log-group --log-group-name "/iccms/$s" 2>/dev/null || true
  aws logs put-retention-policy --log-group-name "/iccms/$s" --retention-in-days 14
done

step "cron: disk metric, backups, weekly prune"
sudo install -m 644 "$APP/deploy/cron/iccms" /etc/cron.d/iccms

step "first render of /opt/iccms/.env"
# 755: Nginx (www-data) must traverse it to serve /opt/iccms/console; .env itself is 600
sudo install -d -o ubuntu -g ubuntu -m 755 /opt/iccms
"$APP/scripts/render_env.sh"

cat <<EOF

Host ready. Next:
  scripts/deploy.sh <tag>            # backend + console
  httpSMS: DEPLOYMENT.md "httpSMS" (render_httpsms_env.sh, override compose, system user, gateway phone)
EOF
