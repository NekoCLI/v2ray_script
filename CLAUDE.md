# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## 项目概述

V2Ray、Shadowsocks、Hysteria 2 和 SOCKS5 代理服务器的一键部署与管理脚本合集。所有脚本均为 Bash 编写，面向 CentOS/Debian/Ubuntu 系统，依赖 systemd。

## 脚本架构

### 主要脚本

- **`proxy_manage.sh`** — 核心脚本。通过菜单和 CLI 管理 **V2Ray、Shadowsocks、Hysteria 2 与 SOCKS5** 的安装、卸载、启停和状态。V2Ray 提供 Trojan+TLS 模式及更新、Nginx、acme.sh 证书、BBR 和多端口管理。XTLS 代码作为旧版参考保留。Clash 订阅同步 V2Ray 与 Shadowsocks 节点。Hysteria 2 和 SOCKS5 的分享链接在终端导出。
- **SOCKS5 管理** — `socks5_install` 单独下载并校验 V2Fly 内核，使用专用系统账号运行 `proxy-socks5.service`。服务使用可配置的 TCP 端口（默认 `1080`）和必填的连接凭据，出口为 `freedom`。安装成功后调用 `socks5_export` 打印 `socks5://` 链接，别名为 `地址前缀-socks5-端口`。菜单 **38** 和 `socks5-export` 可再次导出同一链接。
- **`v2ray_install_original.sh`** — 上游原始参考版本（来自 hicairo.com），伪装站点和部分逻辑不同，保留用于对比。
- **`shadowsocks_install.sh`** — Shadowsocks-rust 脚本的**备份/参考版本**。功能已合并进 `proxy_manage.sh`（`ss_*` 函数与 `ss-*` 子命令），此文件保留用于对比，不再维护。
- **`clash_template.yml`** — Clash 订阅配置模板（无真实凭据，`proxies` 为空 + 6 个代理组 + 完整 rules/cfw）。当 `/usr/share/nginx/clash/config.yml` 不存在时，`update_clash_config` 会从同目录的该模板初始化。Nginx 托管优先使用 V2Ray 的配置域名，否则使用服务器地址。

### 辅助脚本

- **`v2ray_cert.sh`** — 独立 SSL 证书签发工具。接收域名作为参数，安装 acme.sh，通过 standalone 模式申请 Let's Encrypt 证书，并将证书复制到 `/etc/nginx/ssl/`。
- **`check_update_cert.sh`** — 定时证书监控和自动续期脚本。遍历配置目录中的 `.pem` 文件，续期即将过期的证书。独立部署时可将 `ADMIN_EMAIL` 设为自己的可收信邮箱，启用 `sendmail` 失败告警。预期通过 cron 每 3 天执行一次。

### 共享模式

- **彩色输出**：所有脚本使用 `RED`、`GREEN`、`YELLOW`、`BLUE`、`PLAIN` 颜色变量和 `colorEcho()` 函数。
- **包管理器检测**：按优先级检测 `yum` → `apt`，命令存储在 `PMT`、`CMD_INSTALL`、`CMD_REMOVE`、`CMD_UPGRADE` 变量中。
- **状态检查**：V2Ray、Shadowsocks 和 Hysteria 2 由对应的 `*_result()` 函数格式化状态码。`socks5_status` 检查独立服务文件、二进制与配置，再通过 `systemctl is-active` 显示状态。
- 所有脚本要求 root 权限，主脚本使用了 Bash 4.0+ 语法。

### 关键路径

| 路径 | 用途 |
|------|------|
| `/etc/v2ray/config.json` | V2Ray 服务端配置 |
| `/etc/v2ray/` | V2Ray 证书目录 |
| `/usr/bin/v2ray/` | V2Ray 可执行文件和 geo 数据 |
| `/etc/nginx/conf.d/<domain>.conf` | 按域名的 Nginx 反向代理配置 |
| `/etc/nginx/ssl/` | Nginx SSL 证书（从 V2Ray 目录复制） |
| `/etc/shadowsocks/config.json` | Shadowsocks 配置 |
| `/etc/hysteria/config.yaml` | Hysteria 2 服务端配置 |
| `/usr/bin/hysteria/hysteria` | Hysteria 2 可执行文件 |
| `/etc/proxy-socks5/config.json` | SOCKS5 入站、认证凭据和直连出站 |
| `/etc/proxy-socks5/export-host` | 导出链接使用的公网地址 |
| `/usr/local/bin/proxy-socks5-v2ray` | SOCKS5 专用 V2Fly 可执行文件 |
| `/root/.acme.sh/` | acme.sh 安装目录和证书数据 |
| `/root/check_update_cert.sh` | 部署后的证书检查脚本 |
| `/root/ssl/` | SSL 证书备份目录 |
| `/var/log/v2ray/` | V2Ray 日志 |
| `/etc/systemd/system/v2ray.service` | V2Ray systemd 单元 |
| `/etc/systemd/system/shadowsocks-rust.service` | Shadowsocks systemd 单元 |
| `/etc/systemd/system/hysteria-server.service` | Hysteria 2 systemd 单元 |
| `/etc/systemd/system/proxy-socks5.service` | SOCKS5 systemd 单元 |
| `/usr/share/nginx/clash/` | Clash 订阅配置目录（`config.yml` 软链 + `config_*.yml` 版本文件） |

### 合并后脚本支持的子命令

```
proxy_manage.sh menu              # 默认交互菜单，SOCKS5 选项为 33–38
# V2Ray（v2ray- 前缀）
proxy_manage.sh v2ray-install|v2ray-update|v2ray-uninstall
proxy_manage.sh v2ray-start|v2ray-restart|v2ray-stop
proxy_manage.sh v2ray-showConfig|v2ray-showLog|v2ray-check_cert_status
proxy_manage.sh v2ray-add_port|v2ray-remove_port
# Shadowsocks（ss- 前缀）
proxy_manage.sh ss-install|ss-uninstall|ss-start|ss-restart|ss-stop|ss-info|ss-log
proxy_manage.sh ss-add_port|ss-remove_port
# Hysteria2（hy2- 前缀，仅终端打印 hysteria2:// 分享链接，不同步 Clash）
proxy_manage.sh hy2-install|hy2-uninstall|hy2-start|hy2-restart|hy2-stop|hy2-info|hy2-log|hy2-link
# SOCKS5（socks5- 前缀，安装子命令会提示输入，导出子命令打印 URI）
proxy_manage.sh socks5-install|socks5-uninstall|socks5-start|socks5-restart|socks5-stop|socks5-status|socks5-export
# Clash（共享，无前缀）
proxy_manage.sh update_clash_config|list_clash_versions|switch_clash_version|cleanup_clash_versions
```

### 定时任务

V2Ray 安装脚本配置证书自动续期 cron：`0 3 */3 * * /root/check_update_cert.sh >> /var/log/check_update_cert.log 2>&1`（每 3 天凌晨 3 点执行）。

主脚本首次生成证书检查脚本时会提示填写自己的可收信邮箱，并保存到生成文件的 `ADMIN_EMAIL`。留空时仅记录续期结果。

## 仓库同步

本仓库与 GitHub 仓库同步。提交信息使用中文。remote 可能配置了双推送（Gitee + GitHub）。
