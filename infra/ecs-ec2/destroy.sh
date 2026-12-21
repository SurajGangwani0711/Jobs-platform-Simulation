#!/usr/bin/env bash
# Tear down ECS demo: all jobs-platform-* services, EC2, cluster. IAM roles unchanged by default.
set -euo pipefail

require_env() {
  local missing=()
  for v in "$@"; do
    if [[ -z "${!v:-}" ]]; then missing+=("$v"); fi
  done
  if ((${#missing[@]})); then
    echo "Missing required env: ${missing[*]}" >&2
    exit 1
  fi
}

export AWS_REGION="${AWS_REGION:?Set AWS_REGION}"
export PROJECT="${PROJECT:-jobs-platform}"
export CLUSTER="${CLUSTER:-jobs-platform-ec2}"
export SERVICE="${SERVICE:-jobs-platform-service}"

require_env AWS_REGION

DELETE_ECR=0
for a in "$@"; do
  if [[ "$a" == "--delete-ecr" ]]; then DELETE_ECR=1; fi
done

echo "[destroy] CLUSTER=$CLUSTER REGION=$AWS_REGION"

# Delete all ECS services named jobs-platform-* in this cluster
while read -r arn; do
  [[ -z "$arn" ]] && continue
  name="${arn##*/}"
  echo "[destroy] scaling down and deleting ECS service: $name"
  aws ecs update-service --cluster "$CLUSTER" --service "$name" --desired-count 0 --region "$AWS_REGION" >/dev/null 2>&1 || true
  aws ecs delete-service --cluster "$CLUSTER" --service "$name" --force --region "$AWS_REGION" >/dev/null 2>&1 || true
done < <(aws ecs list-services --cluster "$CLUSTER" --region "$AWS_REGION" --query 'serviceArns[*]' --output text 2>/dev/null | tr '\t' '\n' | grep 'jobs-platform' || true)

# Legacy single-service name from older bootstrap docs
if [[ -n "$SERVICE" ]]; then
  aws ecs update-service --cluster "$CLUSTER" --service "$SERVICE" --desired-count 0 --region "$AWS_REGION" >/dev/null 2>&1 || true
  aws ecs delete-service --cluster "$CLUSTER" --service "$SERVICE" --force --region "$AWS_REGION" >/dev/null 2>&1 || true
fi

echo "[destroy] terminating EC2 instances tagged Name=jobs-platform-ecs-ec2"
IIDS=$(aws ec2 describe-instances \
  --filters "Name=tag:Name,Values=jobs-platform-ecs-ec2" "Name=instance-state-name,Values=running,stopped,stopping,pending" \
  --query 'Reservations[].Instances[].InstanceId' --output text --region "$AWS_REGION" || true)
if [[ -n "${IIDS// /}" ]]; then
  # shellcheck disable=SC2086
  aws ec2 terminate-instances --instance-ids $IIDS --region "$AWS_REGION" >/dev/null || true
else
  echo "[destroy] no matching EC2 instances"
fi

if aws ecs describe-clusters --clusters "$CLUSTER" --region "$AWS_REGION" --query 'clusters[0].clusterArn' --output text 2>/dev/null | grep -q '^arn:'; then
  echo "[destroy] deleting ECS cluster $CLUSTER"
  aws ecs delete-cluster --cluster "$CLUSTER" --region "$AWS_REGION" >/dev/null || true
else
  echo "[destroy] ECS cluster not found"
fi

if [[ "$DELETE_ECR" == 1 ]]; then
  echo "[destroy] deleting ECR repositories jobs-platform/*"
  for r in \
    jobs-platform/backend \
    jobs-platform/auth_service \
    jobs-platform/recruiter_company_service \
    jobs-platform/member_profile_service \
    jobs-platform/jobs_service \
    jobs-platform/applications_service \
    jobs-platform/messaging_connections_service \
    jobs-platform/analytics_service \
    jobs-platform/ai_orchestrator_service \
    jobs-platform/frontend \
    jobs-platform/mysql \
    jobs-platform/mongo \
    jobs-platform/kafka-topics-viewer; do
    aws ecr delete-repository --repository-name "$r" --force --region "$AWS_REGION" >/dev/null 2>&1 || true
  done
else
  echo "[destroy] skipping ECR (pass --delete-ecr to remove repositories)"
fi

echo "[destroy] IAM roles were NOT deleted."
echo "Done."
