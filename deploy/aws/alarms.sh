#!/usr/bin/env bash
# CloudWatch alarms → SNS (Section 17.3 "Monitoring", 5 alarms). Called by provision.sh; safe to
# re-run (put-metric-alarm overwrites). Needs INSTANCE_ID and TOPIC (the SNS topic ARN).
#   ec2 status check, ec2 CPU > 85 % for 15 min, disk used > 80 % (ICCMS/DiskUsedPct from
#   scripts/disk_check.sh), RDS free storage < 2 GB, RDS CPU > 80 % for 15 min.
# Test one: aws cloudwatch set-alarm-state --alarm-name iccms-ec2-cpu --state-value ALARM --state-reason test
set -euo pipefail
: "${INSTANCE_ID:?}" "${TOPIC:?}"
export AWS_PAGER=""
alarm() { aws cloudwatch put-metric-alarm --alarm-actions "$TOPIC" --ok-actions "$TOPIC" "$@"; }

alarm --alarm-name iccms-ec2-status --namespace AWS/EC2 --metric-name StatusCheckFailed \
  --dimensions Name=InstanceId,Value="$INSTANCE_ID" --statistic Maximum --period 300 --evaluation-periods 1 \
  --threshold 1 --comparison-operator GreaterThanOrEqualToThreshold
alarm --alarm-name iccms-ec2-cpu --namespace AWS/EC2 --metric-name CPUUtilization \
  --dimensions Name=InstanceId,Value="$INSTANCE_ID" --statistic Average --period 300 --evaluation-periods 3 \
  --threshold 85 --comparison-operator GreaterThanThreshold
alarm --alarm-name iccms-ec2-disk --namespace ICCMS --metric-name DiskUsedPct \
  --dimensions Name=InstanceId,Value="$INSTANCE_ID" --statistic Maximum --period 300 --evaluation-periods 1 \
  --threshold 80 --comparison-operator GreaterThanThreshold --treat-missing-data breaching
alarm --alarm-name iccms-rds-storage --namespace AWS/RDS --metric-name FreeStorageSpace \
  --dimensions Name=DBInstanceIdentifier,Value=iccms-db --statistic Minimum --period 300 --evaluation-periods 1 \
  --threshold 2147483648 --comparison-operator LessThanThreshold
alarm --alarm-name iccms-rds-cpu --namespace AWS/RDS --metric-name CPUUtilization \
  --dimensions Name=DBInstanceIdentifier,Value=iccms-db --statistic Average --period 300 --evaluation-periods 3 \
  --threshold 80 --comparison-operator GreaterThanThreshold
echo "alarms: 5 set → $TOPIC"
