# v6.5.3 队列恢复与共享测速预算

- 临时整形前保存网卡和原队列参数。HTB 避开原根队列句柄，恢复时保留多队列原有的非零根句柄。恢复成功后才删除快照。恢复失败时，`status` 会提示待恢复状态，`rollback` 可以重试。若已有基础调优快照，`rollback` 也会撤销本工具的基础调优。
- 默认每次命令共享 50 GiB 测速预算，包含公共选点、预热、失败尝试、正反向测速和复测。在 `iperf3` 运行时按非回环网卡的收发字节采样，达到阈值就中止测试。采样和连接关闭期间仍可能产生流量，请给服务商配额留出余量。
- 菜单的普通确认不会解除预算。可用 `--max-test-gib` 指定其他预算，或用 `--allow-high-traffic` 显式放开限制。
- CI 增加真实 Linux 多队列恢复，以及隔离网络内 `iperf3` 超时、累计预算和反向测试提前停止的检查。

```bash
curl -fLO https://github.com/elonjack/vps-tcp-safe-tuner/releases/download/v6.5.3/install.sh
bash install.sh
```

安装器会校验脚本的 SHA-256。发布资产附带 `SHA256SUMS`。
