#!/usr/bin/env bash
# Discord 로 한 줄 알림을 보냅니다 (config/secrets/webhook).
# 사용법: ops/notify.sh <메시지...>
source "$(dirname "$0")/lib.sh"
[ $# -gt 0 ] || { echo "사용법: ops/notify.sh <메시지>"; exit 1; }
notify "🤖 [main] $*"
echo "보냄: $*"
