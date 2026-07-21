#!/bin/bash
# ONE-TIME setup for the EC2 instance ITSELF (separate from the GitHub
# Actions deploy role above). This grants the instance just enough
# permission to read one specific secret — nothing else.
set -euo pipefail

ROLE_NAME="ec2-ztapp-instance-role"
INSTANCE_PROFILE_NAME="ec2-ztapp-instance-profile"

cat > /tmp/ec2-trust-policy.json <<'EOF'
{
  "Version": "2012-10-17",
  "Statement": [
    {
      "Effect": "Allow",
      "Principal": { "Service": "ec2.amazonaws.com" },
      "Action": "sts:AssumeRole"
    }
  ]
}
EOF

aws iam create-role \
  --role-name "$ROLE_NAME" \
  --assume-role-policy-document file:///tmp/ec2-trust-policy.json

# Required so SSM Send-Command can even reach the instance
aws iam attach-role-policy \
  --role-name "$ROLE_NAME" \
  --policy-arn arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore

cat > /tmp/ec2-permissions-policy.json <<'EOF'
{
  "Version": "2012-10-17",
  "Statement": [
    {
      "Effect": "Allow",
      "Action": ["secretsmanager:GetSecretValue"],
      "Resource": "arn:aws:secretsmanager:*:*:secret:ghcr-read-only-token-*"
    }
  ]
}
EOF

aws iam put-role-policy \
  --role-name "$ROLE_NAME" \
  --policy-name "read-ghcr-secret-only" \
  --policy-document file:///tmp/ec2-permissions-policy.json

aws iam create-instance-profile --instance-profile-name "$INSTANCE_PROFILE_NAME"
aws iam add-role-to-instance-profile \
  --instance-profile-name "$INSTANCE_PROFILE_NAME" \
  --role-name "$ROLE_NAME"

echo "== Attach this instance profile to your t2.micro EC2 instance =="
echo "aws ec2 associate-iam-instance-profile --instance-id <i-xxxx> --iam-instance-profile Name=${INSTANCE_PROFILE_NAME}"

echo "== Now store the GHCR read-only PAT (scope: read:packages ONLY) =="
echo 'aws secretsmanager create-secret --name ghcr-read-only-token --secret-string "ghp_xxxxxxxxxxxx"'
