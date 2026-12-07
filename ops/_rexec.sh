#!/usr/bin/env bash
# 내부용: rbash_t 가 timeout 아래에서 실행하는 도우미. 사용법: _rexec.sh <서버> "<스크립트>" 인자...
source "$(dirname "$0")/lib.sh"
load_server "$1"; shift
rbash "$@"
