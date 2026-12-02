#!/usr/bin/env bash
# Weekly InfluxDB backup (Section 17.7): `influx backup` inside the container → tar.gz →
# s3://<bucket>/backups/influx/ (30 days). Raw telemetry older than 30 days is already tiered to S3
# by the worker (SYN-12); this protects the hot bucket and the metadata.
set -euo pipefail
export AWS_REGION="${AWS_REGION:-ap-south-1}" AWS_PAGER=""
BUCKET="$(aws ssm get-parameter --name /iccms/prod/S3_BUCKET --query Parameter.Value --output text)"
TOKEN="$(aws ssm get-parameter --name /iccms/prod/INFLUX_TOKEN --with-decryption --query Parameter.Value --output text)"
C="$(docker ps --format '{{.Names}}' | grep -m1 influxdb)"
stamp="$(date -u +%Y%m%dT%H%MZ)"
work="$(mktemp -d)"
trap 'rm -rf "$work"; docker exec "$C" rm -rf /tmp/iccms-backup >/dev/null 2>&1 || true' EXIT
docker exec -e INFLUX_TOKEN="$TOKEN" "$C" influx backup /tmp/iccms-backup >/dev/null
docker cp "$C:/tmp/iccms-backup" "$work/influx-$stamp"
tar -C "$work" -czf "$work/influx-$stamp.tar.gz" "influx-$stamp"
aws s3 cp --only-show-errors "$work/influx-$stamp.tar.gz" "s3://$BUCKET/backups/influx/"
echo "backup_influx: influx-$stamp.tar.gz → s3://$BUCKET/backups/influx/"
