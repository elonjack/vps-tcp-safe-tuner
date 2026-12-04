#!/usr/bin/env bash
set -Eeuo pipefail

[[ ${EUID:-$(id -u)} -eq 0 ]] || { printf 'qdisc 集成测试需要 root。\n' >&2; exit 1; }
SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
export VPS_TCP_TUNE_LIBRARY=1
# shellcheck source=../vps-tcp-tune.sh
source "$SCRIPT_DIR/../vps-tcp-tune.sh"

iface="vqt$$"
namespace="vqt-mq-$$"
fixture=$(mktemp -d /tmp/vps-tuner-qdisc.XXXXXX)
cleanup() {
  ip link del "$iface" >/dev/null 2>&1 || true
  ip netns del "$namespace" >/dev/null 2>&1 || true
  rm -f -- "$fixture/tuner.sh" "$fixture/mq-before" "$fixture/mq-after" "$fixture"/state/*
  rmdir "$fixture/state" "$fixture" 2>/dev/null || true
}
trap cleanup EXIT

ip link add "$iface" type dummy
ip link set "$iface" up
tc qdisc replace dev "$iface" root fq_codel limit 2048 flows 512 target 5ms interval 100ms
snapshot=$(qdisc_snapshot "$iface")
IFS=$'\t' read -r original_kind original_spec <<<"$snapshot"
[[ $original_kind == fq_codel ]] || { printf '未取得 fq_codel 快照。\n' >&2; exit 1; }
[[ $original_spec == *'limit 2048p'* ]] || { printf '测试内核没有返回预期的 tc limit 显示格式。\n' >&2; exit 1; }

apply_fq_candidate "$iface" "$original_kind" "$original_spec"
active_qdisc_is_fq "$iface" || { printf '活动 FQ 未生效。\n' >&2; exit 1; }
restore_root_qdisc "$iface" "$original_kind" "$original_spec"
restored=$(tc qdisc show dev "$iface")
[[ $restored == *'qdisc fq_codel'* && $restored == *'limit 2048p'* ]] || {
  printf 'fq_codel 快照恢复后参数不一致：%s\n' "$restored" >&2
  exit 1
}

printf '真实 Linux fq_codel 根队列恢复测试通过。\n'

sed "s@^readonly STATE_DIR=.*@readonly STATE_DIR='$fixture/state'@" "$SCRIPT_DIR/../vps-tcp-tune.sh" >"$fixture/tuner.sh"
ip netns add "$namespace"
ip netns exec "$namespace" bash -s "$fixture" <<'QDISC_TEST'
set -Eeuo pipefail
fixture=$1
source "$fixture/tuner.sh"

ip link add mq0 numtxqueues 2 numrxqueues 2 type veth peer name mqpeer
ip link set mq0 up
ip link set mqpeer up
tc qdisc replace dev mq0 root handle 1: mq
tc qdisc replace dev mq0 parent 1:1 fq limit 4096 quantum 1514 initial_quantum 16384
tc qdisc replace dev mq0 parent 1:2 fq_codel limit 8192 flows 512
[[ $(qdisc_snapshot mq0 "$fixture/mq-before") == $'mq\t'* ]]

(
  begin_qdisc_trial mq0
  apply_shape mq0 30
  [[ $(tc qdisc show dev mq0) == *'qdisc htb 2: root'* ]]
  finish_qdisc_trial
)
[[ ! -e $QDISC_TRIAL_STATE ]]
[[ $(qdisc_snapshot mq0 "$fixture/mq-after") == $'mq\t'* ]]
diff -u <(sort "$fixture/mq-before") <(sort "$fixture/mq-after")
printf '临时 HTB 结束后，两条真实 mq 子队列及参数均已恢复。\n'

status=0
(
  begin_qdisc_trial mq0 || exit 10
  apply_shape mq0 30 || exit 11
  ip link set mq0 down || exit 12
  ip link set mq0 name parked0 || exit 13
  kill -TERM "$BASHPID"
) || status=$?
(( status == 1 ))
IFS=$'\t' read -r saved_iface saved_kind saved_snapshot <"$QDISC_TRIAL_STATE"
[[ $saved_iface == mq0 && $saved_kind == mq ]]
diff -u <(sort "$fixture/mq-before") <(sort "$saved_snapshot")

ip link set parked0 name mq0
ip link set mq0 up
recover_qdisc_trial
[[ ! -e $QDISC_TRIAL_STATE && ! -e $saved_snapshot ]]
[[ $(qdisc_snapshot mq0 "$fixture/mq-after") == $'mq\t'* ]]
diff -u <(sort "$fixture/mq-before") <(sort "$fixture/mq-after")
printf '真实网卡暂时不可用时快照被保留，恢复网卡后重试成功。\n'
QDISC_TEST
