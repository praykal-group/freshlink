#!/usr/bin/env bash
# Root disk use → CloudWatch ICCMS/DiskUsedPct (InstanceId), every 5 min from cron. The
# iccms-ec2-disk alarm fires above 80 % (and when the metric stops arriving).
set -euo pipefail
export AWS_REGION="${AWS_REGION:-ap-south-1}" AWS_PAGER=""
used="$(df --output=pcent / | tail -1 | tr -dc '0-9')"
# IMDSv2 (the instance requires tokens)
t="$(curl -fsS -X PUT http://169.254.169.254/latest/api/token -H 'X-aws-ec2-metadata-token-ttl-seconds: 60')"
id="$(curl -fsS -H "X-aws-ec2-metadata-token: $t" http://169.254.169.254/latest/meta-data/instance-id)"
aws cloudwatch put-metric-data --namespace ICCMS --metric-name DiskUsedPct --unit Percent \
  --dimensions InstanceId="$id" --value "$used"
