# BUGS.md — 待验证事项

## OBS-4：eBPF Compose 运行时待验证

`docker-compose.ebpf.yml` 已通过 `docker compose config --quiet`，但配置校验不能证明 eBPF 能在目标宿主机上加载或处理流量。尚未进行端到端验证；需在支持 eBPF 的隔离宿主机上验证容器启动和流量转发。
