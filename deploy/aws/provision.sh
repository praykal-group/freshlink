#!/usr/bin/env bash
# One-time AWS provisioning for I-CCMS (Section 17.1–17.3), run from the developer machine with
# AWS CLI v2 and credentials for the target account:
#
#   DOMAIN=example.in ALERT_EMAIL=ops@example.in deploy/aws/provision.sh
#
# Creates (ap-south-1): 2 security groups, SSM SecureStrings (generated here, never printed), an
# RDS PostgreSQL 16 instance (private, encrypted, 7-day backups, deletion protection), a private S3
# bucket with lifecycle rules, an EC2 role + instance profile, a t3.large Ubuntu 24.04 instance with
# an Elastic IP, an SNS topic and the CloudWatch alarms (alarms.sh). Costs money (Section 17.1).
# Re-running skips what exists; secrets already in SSM are never overwritten. Resource IDs go to
# deploy/aws/outputs.env (gitignored), the SSH key to ~/.ssh/iccms-key.pem.
set -euo pipefail

: "${DOMAIN:?set DOMAIN (e.g. example.in): api./mqtt./sms.DOMAIN must point to the Elastic IP}"
: "${ALERT_EMAIL:?set ALERT_EMAIL for the CloudWatch alarm emails}"
export AWS_REGION="${AWS_REGION:-ap-south-1}" AWS_PAGER=""
APP=iccms
HERE="$(cd "$(dirname "$0")" && pwd)"
OUT="$HERE/outputs.env"
DB_VERSION="${DB_VERSION:-}"

say() { printf '\n== %s\n' "$*"; }
save() { touch "$OUT"; chmod 600 "$OUT"; grep -v "^$1=" "$OUT" > "$OUT.tmp" || true; echo "$1=$2" >> "$OUT.tmp"; mv "$OUT.tmp" "$OUT"; }

ACCOUNT_ID=$(aws sts get-caller-identity --query Account --output text)
VPC_ID=$(aws ec2 describe-vpcs --filters Name=isDefault,Values=true --query 'Vpcs[0].VpcId' --output text)
MY_IP="$(curl -fsS https://checkip.amazonaws.com | tr -d '[:space:]')/32"
BUCKET="$APP-files-$ACCOUNT_ID"

cat <<EOF
About to provision I-CCMS in account $ACCOUNT_ID, region $AWS_REGION, default VPC $VPC_ID:
  EC2 t3.large + 40 GB gp3 + Elastic IP, RDS db.t4g.micro (20 GB), S3 bucket $BUCKET,
  SSM parameters under /$APP/prod, IAM role $APP-ec2-role, SNS topic $APP-alerts → $ALERT_EMAIL,
  SSH allowed only from $MY_IP. These resources cost money until deleted (DEPLOYMENT.md).
EOF
if [[ "${YES:-}" != "1" ]]; then read -r -p "Type 'provision' to continue: " ok; [[ "$ok" == provision ]] || { echo "aborted"; exit 1; }; fi
save ACCOUNT_ID "$ACCOUNT_ID"; save AWS_REGION "$AWS_REGION"; save VPC_ID "$VPC_ID"; save DOMAIN "$DOMAIN"; save BUCKET "$BUCKET"

say "Security groups"
sg() { aws ec2 describe-security-groups --filters Name=group-name,Values="$1" Name=vpc-id,Values="$VPC_ID" --query 'SecurityGroups[0].GroupId' --output text 2>/dev/null | grep -v None || true; }
EC2_SG=$(sg $APP-ec2-sg)
if [[ -z "$EC2_SG" ]]; then
  EC2_SG=$(aws ec2 create-security-group --group-name $APP-ec2-sg --description "I-CCMS app" --vpc-id "$VPC_ID" --query GroupId --output text)
  aws ec2 authorize-security-group-ingress --group-id "$EC2_SG" --protocol tcp --port 22 --cidr "$MY_IP" >/dev/null
  for p in 80 443 8883; do aws ec2 authorize-security-group-ingress --group-id "$EC2_SG" --protocol tcp --port $p --cidr 0.0.0.0/0 >/dev/null; done
fi
RDS_SG=$(sg $APP-rds-sg)
if [[ -z "$RDS_SG" ]]; then
  RDS_SG=$(aws ec2 create-security-group --group-name $APP-rds-sg --description "I-CCMS db" --vpc-id "$VPC_ID" --query GroupId --output text)
  aws ec2 authorize-security-group-ingress --group-id "$RDS_SG" --protocol tcp --port 5432 --source-group "$EC2_SG" >/dev/null
fi
save EC2_SG "$EC2_SG"; save RDS_SG "$RDS_SG"

say "SSM parameters (generated secrets; existing ones are kept)"
param_exists() { aws ssm get-parameter --name "$1" --query Parameter.Name --output text >/dev/null 2>&1; }
put_secret() { param_exists "/$APP/prod/$1" || aws ssm put-parameter --name "/$APP/prod/$1" --type SecureString --value "$2" >/dev/null; }
put_secret DB_MASTER_PASSWORD "$(openssl rand -base64 48 | tr -dc 'A-Za-z0-9' | head -c 32)"
for k in TRACE_SIGNING_KEY OFFER_TOKEN_SECRET ML_INTERNAL_TOKEN INFLUX_TOKEN INFLUX_ADMIN_PASSWORD MQTT_BRIDGE_PASSWORD DB_APP_PASSWORD DB_MIGRATOR_PASSWORD GITHUB_WEBHOOK_SECRET HTTPSMS_WEBHOOK_SECRET HTTPSMS_DB_PASSWORD; do
  put_secret "$k" "$(openssl rand -hex 32)"
done
param_exists "/$APP/prod/APP_DOMAIN" || aws ssm put-parameter --name "/$APP/prod/APP_DOMAIN" --type String --value "$DOMAIN" >/dev/null
param_exists "/$APP/prod/S3_BUCKET" || aws ssm put-parameter --name "/$APP/prod/S3_BUCKET" --type String --value "$BUCKET" >/dev/null

say "RDS PostgreSQL 16 (private)"
if ! aws rds describe-db-instances --db-instance-identifier $APP-db >/dev/null 2>&1; then
  SUBNETS=$(aws ec2 describe-subnets --filters Name=vpc-id,Values="$VPC_ID" --query 'Subnets[].SubnetId' --output text)
  aws rds describe-db-subnet-groups --db-subnet-group-name $APP-db-subnets >/dev/null 2>&1 ||
    aws rds create-db-subnet-group --db-subnet-group-name $APP-db-subnets --db-subnet-group-description "I-CCMS" --subnet-ids $SUBNETS >/dev/null
  [[ -n "$DB_VERSION" ]] || DB_VERSION=$(aws rds describe-db-engine-versions --engine postgres --query "DBEngineVersions[?starts_with(EngineVersion,'16.')].EngineVersion" --output text | tr '\t' '\n' | sort -V | tail -1)
  DB_MASTER_PW=$(aws ssm get-parameter --name /$APP/prod/DB_MASTER_PASSWORD --with-decryption --query Parameter.Value --output text)
  aws rds create-db-instance --db-instance-identifier $APP-db --engine postgres --engine-version "$DB_VERSION" \
    --db-instance-class db.t4g.micro --allocated-storage 20 --storage-type gp3 --storage-encrypted \
    --master-username iccms_master --master-user-password "$DB_MASTER_PW" \
    --db-subnet-group-name $APP-db-subnets --vpc-security-group-ids "$RDS_SG" --no-publicly-accessible \
    --backup-retention-period 7 --deletion-protection --auto-minor-version-upgrade --db-name iccms >/dev/null
  unset DB_MASTER_PW
  echo "waiting for RDS (10–15 min)…"
  aws rds wait db-instance-available --db-instance-identifier $APP-db
fi
RDS_HOST=$(aws rds describe-db-instances --db-instance-identifier $APP-db --query 'DBInstances[0].Endpoint.Address' --output text)
aws ssm put-parameter --name /$APP/prod/DB_HOST --type String --value "$RDS_HOST" --overwrite >/dev/null
save RDS_HOST "$RDS_HOST"

say "S3 bucket $BUCKET (private, lifecycle)"
if ! aws s3api head-bucket --bucket "$BUCKET" 2>/dev/null; then
  aws s3api create-bucket --bucket "$BUCKET" --create-bucket-configuration LocationConstraint="$AWS_REGION" >/dev/null
fi
aws s3api put-public-access-block --bucket "$BUCKET" --public-access-block-configuration BlockPublicAcls=true,IgnorePublicAcls=true,BlockPublicPolicy=true,RestrictPublicBuckets=true
aws s3api put-bucket-encryption --bucket "$BUCKET" --server-side-encryption-configuration '{"Rules":[{"ApplyServerSideEncryptionByDefault":{"SSEAlgorithm":"AES256"}}]}'
aws s3api put-bucket-lifecycle-configuration --bucket "$BUCKET" --lifecycle-configuration "file://$HERE/s3-lifecycle.json"

say "IAM role for EC2"
POLICY="$(mktemp)"; trap 'rm -f "$POLICY"' EXIT
sed -e "s/__BUCKET__/$BUCKET/g" -e "s/__ACCOUNT__/$ACCOUNT_ID/g" -e "s/__REGION__/$AWS_REGION/g" "$HERE/ec2-policy.template.json" > "$POLICY"
aws iam get-role --role-name $APP-ec2-role >/dev/null 2>&1 || aws iam create-role --role-name $APP-ec2-role --assume-role-policy-document "file://$HERE/ec2-trust.json" >/dev/null
aws iam put-role-policy --role-name $APP-ec2-role --policy-name $APP-ec2 --policy-document "file://$POLICY"
if ! aws iam get-instance-profile --instance-profile-name $APP-ec2-profile >/dev/null 2>&1; then
  aws iam create-instance-profile --instance-profile-name $APP-ec2-profile >/dev/null
  aws iam add-role-to-instance-profile --instance-profile-name $APP-ec2-profile --role-name $APP-ec2-role
  sleep 15 # the profile must propagate before run-instances can use it
fi

say "EC2 t3.large, Ubuntu 24.04"
INSTANCE_ID=$(aws ec2 describe-instances --filters Name=tag:Name,Values=$APP-app Name=instance-state-name,Values=pending,running,stopped --query 'Reservations[0].Instances[0].InstanceId' --output text | grep -v None || true)
if [[ -z "$INSTANCE_ID" ]]; then
  if [[ ! -f ~/.ssh/$APP-key.pem ]]; then
    mkdir -p ~/.ssh
    aws ec2 create-key-pair --key-name $APP-key --query KeyMaterial --output text > ~/.ssh/$APP-key.pem
    chmod 400 ~/.ssh/$APP-key.pem
  fi
  AMI=$(aws ssm get-parameter --name /aws/service/canonical/ubuntu/server/24.04/stable/current/amd64/hvm/ebs-gp3/ami-id --query Parameter.Value --output text)
  INSTANCE_ID=$(aws ec2 run-instances --image-id "$AMI" --instance-type t3.large --key-name $APP-key \
    --security-group-ids "$EC2_SG" --iam-instance-profile Name=$APP-ec2-profile \
    --block-device-mappings 'DeviceName=/dev/sda1,Ebs={VolumeSize=40,VolumeType=gp3,Encrypted=true}' \
    --metadata-options HttpTokens=required,HttpPutResponseHopLimit=2 \
    --tag-specifications "ResourceType=instance,Tags=[{Key=Name,Value=$APP-app}]" \
    --query 'Instances[0].InstanceId' --output text)
  aws ec2 wait instance-running --instance-ids "$INSTANCE_ID"
fi
save INSTANCE_ID "$INSTANCE_ID"
EIP_ALLOC=$(aws ec2 describe-addresses --filters Name=instance-id,Values="$INSTANCE_ID" --query 'Addresses[0].AllocationId' --output text | grep -v None || true)
if [[ -z "$EIP_ALLOC" ]]; then
  EIP_ALLOC=$(aws ec2 allocate-address --domain vpc --query AllocationId --output text)
  aws ec2 associate-address --instance-id "$INSTANCE_ID" --allocation-id "$EIP_ALLOC" >/dev/null
fi
EIP=$(aws ec2 describe-addresses --allocation-ids "$EIP_ALLOC" --query 'Addresses[0].PublicIp' --output text)
save EIP_ALLOC "$EIP_ALLOC"; save ELASTIC_IP "$EIP"

say "Monitoring"
TOPIC=$(aws sns create-topic --name $APP-alerts --query TopicArn --output text)
aws sns list-subscriptions-by-topic --topic-arn "$TOPIC" --query 'Subscriptions[].Endpoint' --output text | grep -q "$ALERT_EMAIL" ||
  aws sns subscribe --topic-arn "$TOPIC" --protocol email --notification-endpoint "$ALERT_EMAIL" >/dev/null
save SNS_TOPIC "$TOPIC"
INSTANCE_ID="$INSTANCE_ID" TOPIC="$TOPIC" "$HERE/alarms.sh"

cat <<EOF

Done. Next (DEPLOYMENT.md):
  1. Confirm the SNS subscription email sent to $ALERT_EMAIL.
  2. DNS: A records api.$DOMAIN, mqtt.$DOMAIN, sms.$DOMAIN → $EIP
  3. Provider keys into SSM by hand (SecureString): SUPABASE_SERVICE_ROLE_KEY, SUPABASE_SEND_SMS_HOOK_SECRET,
     SMTP_PASS, FIREBASE_CREDENTIALS_JSON, GITHUB_TOKEN, HTTPSMS_API_KEY (later); String: SUPABASE_URL, SMTP_HOST, …
  4. ssh -i ~/.ssh/$APP-key.pem ubuntu@$EIP, clone the repo, run deploy/aws/server_setup.sh
EOF
