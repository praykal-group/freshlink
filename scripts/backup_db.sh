#!/usr/bin/env bash
# Daily logical backup (Section 17.7, cron 02:30 IST): pg_dump -Fc as iccms_migrator (owner of the
# schema) → s3://<bucket>/backups/db/ (the lifecycle rule keeps 30 days). Besides the RDS automated
# backups (7 days, point in time) and the pre-deploy snapshots. Values are never printed.
set -euo pipefail
export AWS_REGION="${AWS_REGION:-ap-south-1}" AWS_PAGER=""
p() { aws ssm get-parameter --name "/iccms/prod/$1" ${2:+--with-decryption} --query Parameter.Value --output text; }
HOST="$(p DB_HOST)"
BUCKET="$(p S3_BUCKET)"
PGPASSWORD="$(p DB_MIGRATOR_PASSWORD x)"
export PGPASSWORD
f="/tmp/iccms-$(date -u +%Y%m%dT%H%MZ).dump"
trap 'rm -f "$f"; unset PGPASSWORD' EXIT
pg_dump "host=$HOST dbname=iccms user=iccms_migrator sslmode=require" -Fc --no-owner -f "$f"
aws s3 cp --only-show-errors "$f" "s3://$BUCKET/backups/db/$(basename "$f")"
echo "backup_db: $(basename "$f") $(du -h "$f" | cut -f1) → s3://$BUCKET/backups/db/"
