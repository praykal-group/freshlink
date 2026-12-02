#!/usr/bin/env bash
# certbot deploy hook (Section 17.4): after a renewal, copy the certificate (one cert covers api.,
# mqtt. and sms.<domain>; certbot names it after the first, api.<domain>) where the Mosquitto
# container (uid 1883) can read it, then restart the broker so it loads it. The files under
# /etc/letsencrypt/live are root-only symlinks, so they are not mounted directly.
#
# Installed by deploy/aws/server_setup.sh as /etc/letsencrypt/renewal-hooks/deploy/iccms-mqtt.sh.
# certbot sets RENEWED_LINEAGE; by hand: sudo CERT_LINEAGE=/etc/letsencrypt/live/api.<domain> $0
set -euo pipefail
lineage="${RENEWED_LINEAGE:-${CERT_LINEAGE:-}}"
[[ -n "$lineage" && -f "$lineage/fullchain.pem" ]] || { echo "certbot_mqtt_hook: no certificate lineage" >&2; exit 1; }
dest=/opt/iccms/mqtt-certs
install -d -m 750 -o 1883 -g 1883 "$dest"
install -m 640 -o 1883 -g 1883 "$lineage/fullchain.pem" "$dest/fullchain.pem"
install -m 600 -o 1883 -g 1883 "$lineage/privkey.pem" "$dest/privkey.pem"
name="$(docker ps --format '{{.Names}}' | grep -m1 mosquitto || true)"
[[ -n "$name" ]] && docker restart "$name" >/dev/null
echo "certbot_mqtt_hook: certificate from $(basename "$lineage") installed${name:+, $name restarted}"
