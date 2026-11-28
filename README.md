# reF1nd Sing-Box Docker

[reF1nd/sing-box](https://github.com/reF1nd/sing-box) 的第三方 Docker 打包，使用[上游发布的 musl 二进制](https://github.com/reF1nd/sing-box-releases/releases)，支持 `amd64`、`arm64`。

## 镜像

- 仓库：`ghcr.io/cary17/sing-box`、`cary17/sing-box`。
- 标签：稳定版 `latest`、`stable`；测试版 `testing`。也可使用具体版本标签固定镜像。

## 使用

将 sing-box 配置放入同目录的 `conf/`：

```bash
mkdir -p conf
docker compose up -d
```

更新：`docker compose pull && docker compose up -d`。

`conf/` 挂载到容器，重建时会保留。`/var/lib/sing-box` 默认未挂载，其内容会随容器重建丢失。自动下载的面板可重新下载，但 `experimental.cache_file` 启用后写入该目录的状态不会自动恢复。

如需保留该目录的数据，请在升级或重建前备份，为 `/var/lib/sing-box` 添加卷或绑定挂载，再将备份恢复到挂载的存储。若旧版使用了 `sing-box-data` 命名卷，确认迁移成功前不要删除旧卷或运行 `docker compose down -v`。

### eBPF

`docker-compose.ebpf.yml` 只启动一个 `sing-box` 服务，按 `conf/` 中的配置选择 cgroup 或 TC：

```bash
docker compose -f docker-compose.ebpf.yml up -d
```

只改 sing-box 配置时，用 `docker compose -f docker-compose.ebpf.yml restart sing-box` 切换；改动 Compose 权限（如取消注释项）时，需重新执行 `up -d`。

默认权限面向 `local=cgroup`，不执行 `/proc/sys/net` 重挂载。如果配置需要写入该目录（例如此前依赖这些权限的 TC 部署），且宿主机安全策略允许，请在 [eBPF Compose 文件](docker-compose.ebpf.yml) 中同时取消 `SYS_ADMIN` 和整个 `entrypoint` 块的注释。若 AppArmor 等策略禁止挂载或写入，不要关闭宿主机安全策略来启动 TC。

TC 会在所选网卡上挂接，也能修改宿主机网络参数；先在隔离网络中验证，不要与其他服务同时接管同一接口。

## 构建

在 GitHub Actions 手动构建，选择 `stable`、`testing` 或 `both`。

- `version` 留空：检测所选渠道最新版本，使用 `force_build` 可强制重建。
- 指定版本（如 `1.14.4`）：须与所选渠道匹配；渠道最新版更新浮动标签和版本记录，旧版仅发布版本标签。

## 许可

本仓库按 [GPL-3.0-or-later](LICENSE) 授权；上游版权及附加命名、关联声明条款原文见 [NOTICE](NOTICE)。

本项目不代表上游官方。sing-box 和镜像内其他组件保留各自版权与许可证；再分发时须保留声明，并提供 GPL 要求的对应源代码。
