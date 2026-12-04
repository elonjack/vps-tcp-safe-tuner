#!/usr/bin/env bash
set -Eeuo pipefail

SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
client="vqt-client-$$"
server="vqt-server-$$"
server_pid=''
cleanup() {
  if [[ -n $server_pid ]]; then kill "$server_pid" 2>/dev/null || true; wait "$server_pid" 2>/dev/null || true; fi
  ip netns del "$client" 2>/dev/null || true
  ip netns del "$server" 2>/dev/null || true
}
trap cleanup EXIT

ip netns add "$client"
ip netns add "$server"
ip -n "$client" link add veth0 type veth peer name veth1 netns "$server"
ip -n "$client" addr add 198.18.0.1/30 dev veth0
ip -n "$server" addr add 198.18.0.2/30 dev veth1
ip -n "$client" link set veth0 up
ip -n "$server" link set veth1 up
ip netns exec "$server" iperf3 -s -B 198.18.0.2 -p 55201 >/dev/null &
server_pid=$!
for ((attempt = 0; attempt < 50; attempt++)); do
  [[ -z $(ip netns exec "$server" ss -Hlnt 'sport = :55201') ]] || break
  sleep 0.1
done
(( attempt < 50 )) || { printf '隔离网络内的 iperf3 服务未启动。\n' >&2; exit 1; }

export VPS_TCP_TUNE_LIBRARY=1
ip netns exec "$client" bash -s "$SCRIPT_DIR/../vps-tcp-tune.sh" <<'TRAFFIC_TEST'
set -Eeuo pipefail
source "$1"

MAX_TEST_GIB=1
limit=$(( 1024 * 1024 * 1024 ))
TRAFFIC_USED_BYTES=$(( limit - 12 * 1024 * 1024 ))
initial=$TRAFFIC_USED_BYTES
peer=(-c 198.18.0.2 -p 55201 -P 1)
run_budgeted_iperf 6 "${peer[@]}" -n 1M
(( TRAFFIC_USED_BYTES >= initial + 1048576 && TRAFFIC_USED_BYTES < limit ))
printf '正向测速成功，真实网卡累计 %s 字节。\n' "$(( TRAFFIC_USED_BYTES - initial ))"

before_failure=$TRAFFIC_USED_BYTES
test_status=0
run_budgeted_iperf 1 "${peer[@]}" -b 16M -t 10 || test_status=$?
(( test_status == 124 && TRAFFIC_USED_BYTES > before_failure && TRAFFIC_BUDGET_BLOCKED == 0 ))
printf '测速超时，仍计入 %s 字节。\n' "$(( TRAFFIC_USED_BYTES - before_failure ))"
sleep 0.3

started=$SECONDS
test_status=0
run_budgeted_iperf 18 "${peer[@]}" -R -b 24M -t 12 || test_status=$?
(( test_status == 1 && TRAFFIC_BUDGET_BLOCKED == 1 && TRAFFIC_USED_BYTES >= limit ))
(( SECONDS - started < 12 ))
printf '反向测速已按累计预算提前停止，采样超额 %s 字节。\n' "$(( TRAFFIC_USED_BYTES - limit ))"

completed=$TRAFFIC_USED_BYTES
test_status=0
run_budgeted_iperf 6 "${peer[@]}" -n 1M || test_status=$?
(( test_status == 1 && TRAFFIC_USED_BYTES == completed ))
[[ -z $IPERF_OUTPUT ]]
printf '预算耗尽后未发起新的 iperf3 测试。\n'
TRAFFIC_TEST
