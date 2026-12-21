#!/bin/bash
# CI の同じ実行の中で、名前で指したジョブが成功するまで待つ。UI テストの組のジョブが、テスト用のビルドを
# needs で待たずにシミュレータの起動と重ねるために使う（.github/workflows/ci.yml の ios-test）。
#
#   scripts/ci-wait-job.sh <ジョブの名前>
#
# 成功したら 0、成功以外で終わったら（failure / cancelled / skipped）すぐ 1 で抜ける。
# ジョブは jobs?filter=latest で探す。失敗したジョブだけやり直したときは前の回の成功したジョブが、
# 全部やり直したときは今回のジョブが見えるので、前の回の出来上がりを今回のビルドの前に取らない。
# 待つのは、ジョブが始まらないまま START_LIMIT 秒、または合わせて TOTAL_LIMIT 秒まで。組のジョブは runner を
# 持ったまま待つので、実行が重なってビルドのジョブが始まれないと、待ち続けて止まりうるため。
# TOTAL_LIMIT は、待つ相手のふだんの時間（テスト用のビルドは 5〜10 分）に余裕を足した値で、相手の timeout-minutes より短い。
# 要るもの: GH_TOKEN（actions: read）、GITHUB_REPOSITORY、GITHUB_RUN_ID
set -euo pipefail

name=${1:?ジョブの名前}
START_LIMIT=${START_LIMIT:-600}
TOTAL_LIMIT=${TOTAL_LIMIT:-1200}
INTERVAL=${INTERVAL:-15}

start=$(date +%s)
while :; do
  elapsed=$(( $(date +%s) - start ))
  # API が一時的に失敗しても、待つ上限の中ではもう一度聞く
  if job=$(gh api "repos/$GITHUB_REPOSITORY/actions/runs/$GITHUB_RUN_ID/jobs?filter=latest&per_page=100" \
      --jq "[.jobs[] | select(.name == \"${name}\")][0] | \"\(.status) \(.conclusion)\"" 2>/dev/null); then
    read -r status conclusion <<< "$job"
  else
    status=unknown conclusion=
  fi
  case "$status" in
    completed)
      if [ "$conclusion" = success ]; then
        echo "「${name}」が成功した（待った時間: ${elapsed} 秒）"
        exit 0
      fi
      echo "::error::「${name}」が成功しなかった: $conclusion"
      exit 1
      ;;
    in_progress) started=1 ;;
  esac
  if [ -z "${started:-}" ] && [ "$elapsed" -ge "$START_LIMIT" ]; then
    if [ "$status" = null ]; then
      echo "::error::名前が「${name}」のジョブが見つからない（ジョブの名前を変えたら、呼び出し側も直す）"
    else
      echo "::error::「${name}」が ${START_LIMIT} 秒たっても始まらない（runner が空かない。ほかの実行が終わってからやり直す）"
    fi
    exit 1
  fi
  if [ "$elapsed" -ge "$TOTAL_LIMIT" ]; then
    echo "::error::「${name}」が ${TOTAL_LIMIT} 秒たっても終わらない（状態: ${status}）"
    exit 1
  fi
  sleep "$INTERVAL"
done
