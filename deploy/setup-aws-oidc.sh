#!/bin/bash
# ONE-TIME setup, run manually from your local machine with your own
# admin AWS credentials. This is the only place long-lived AWS credentials
# are used at all — CI never sees them. After this runs, GitHub Actions
# authenticates purely via short-lived OIDC-issued STS tokens.
set -euo pipefail

GITHUB_ORG="YOUR_GITHUB_USERNAME"
GITHUB_REPO="zero-trust-cicd"
AWS_ACCOUNT_ID="123456789012" # replace with your account ID
ROLE_NAME="github-actions-deploy-role"

echo "== 1. Create (or confirm) the GitHub OIDC identity provider in AWS =="
aws iam create-open-id-connect-provider \
  --url "https://token.actions.githubusercontent.com" \
  --client-id-list "sts.amazonaws.com" \
  --thumbprint-list "6938fd4d98bab03faadb97b34396831e3780aea1" \
  || echo "OIDC provider likely already exists — continuing."

echo "== 2. Create the trust policy: ONLY this repo's main branch can assume this role =="
cat > /tmp/trust-policy.json <<EOF
{
  "Version": "2012-10-17",
  "Statement": [
    {
      "Effect": "Allow",
      "Principal": {
        "Federated": "arn:aws:iam::${AWS_ACCOUNT_ID}:oidc-provider/token.actions.githubusercontent.com"
      },
      "Action": "sts:AssumeRoleWithWebIdentity",
      "Condition": {
        "StringEquals": {
          "token.actions.githubusercontent.com:aud": "sts.amazonaws.com"
        },
        "StringLike": {
          "token.actions.githubusercontent.com:sub": "repo:${GITHUB_ORG}/${GITHUB_REPO}:ref:refs/heads/main"
        }
      }
    }
  ]
}
EOF

aws iam create-role \
  --role-name "$ROLE_NAME" \
  --assume-role-policy-document file:///tmp/trust-policy.json

echo "== 3. Attach a MINIMAL permissions policy — SSM send-command only, nothing else =="
cat > /tmp/permissions-policy.json <<EOF
{
  "Version": "2012-10-17",
  "Statement": [
    {
      "Effect": "Allow",
      "Action": [
        "ssm:SendCommand",
        "ssm:GetCommandInvocation",
        "ssm:ListCommandInvocations"
      ],
      "Resource": "*"
    }
  ]
}
EOF

aws iam put-role-policy \
  --role-name "$ROLE_NAME" \
  --policy-name "ssm-deploy-only" \
  --policy-document file:///tmp/permissions-policy.json

echo "== Done. Add these as GitHub repo secrets: =="
echo "  AWS_ACCOUNT_ID = ${AWS_ACCOUNT_ID}"
echo "  EC2_INSTANCE_ID = <your t2.micro instance id, e.g. i-0abcd1234>"
