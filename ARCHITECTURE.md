# 项目架构文档（v2ray_script）

本文档基于仓库当前代码整理，描述 **v2ray_script** 的整体架构、模块职责、运行时流量拓扑、核心流程、文件系统布局以及演进注意事项。

---

## 1. 项目概览

**v2ray_script** 是一套面向 Linux（CentOS / Debian / Ubuntu，依赖 `systemd` 与 `yum` / `apt`）的代理服务一键部署与运维管理脚本合集，核心由纯 Bash 编写，统一管理以下组件：

- **V2Ray（v2fly/v2ray-core v5）**：以 **Trojan + TLS** 协议对外提供代理服务，内置 ALPN 回落（fallback）至 Nginx 伪装反代站点。
- **Shadowsocks（shadowsocks-rust）**：提供高性能 TCP/UDP 代理服务，支持多端口与多种 AEAD 加密算法。
- **Hysteria 2（apernet/hysteria）**：基于 QUIC (UDP) 的高速抗封锁代理服务，支持复用现有 ECC 证书、可选 Salamander 混淆与反向代理伪装，并在终端输出标准 `hysteria2://` 分享链接（不自动同步至 Clash 订阅）。
- **SOCKS5（独立 V2Fly 进程）**：通过 `proxy-socks5.service` 提供公网 TCP 代理，要求用户名和密码认证，支持自定义监听端口和终端导出 `socks5://` 链接。
- **Nginx**：承担 Trojan 异常/探测流量的伪装反向代理，以及 Clash 客户端订阅文件的静态托管。
- **SSL/TLS 证书自动化**：基于 `acme.sh` + Let's Encrypt（ECC-256），配套 `cron` 定时巡检、续期、备份与失败邮件告警。
- **Clash 订阅自动化与版本管理**：基于 `jq` + `yq` 自动汇总 V2Ray 与 Shadowsocks 节点，生成带时间戳的版本化配置文件并通过软链平滑切换与回滚。

---

## 2. 仓库结构与文件职责

```text
v2ray_script/
├── proxy_manage.sh            # 核心主脚本：统一管理 V2Ray、Shadowsocks、Hysteria 2、SOCKS5 和 Clash
├── clash_template.yml          # Clash 脱敏配置模板（无凭据）：6 个策略组 + 完整分流规则 + CFW 配置
├── v2ray_cert.sh               # 独立辅助脚本：基于 acme.sh standalone 模式签发单域名 ECC 证书
├── check_update_cert.sh        # 独立运维脚本：多目录证书到期检查、自动续期、备份与邮件告警
├── shadowsocks_install.sh      # 历史归档（不再维护）：原独立 SS 脚本，功能已合并至 proxy_manage.sh
├── v2ray_install_original.sh   # 上游参考（不再维护）：原 hicairo.com 上游脚本，保留用于对比
├── CLAUDE.md                   # AI/开发协作规范与脚本速查指南
├── README.md / README.en.md    # 仓库简介
└── .gitignore                  # 忽略 .idea/ 及含明文密码的现网 clash.yml
```

| 文件 | 角色定位 | 维护状态 | 说明 |
| :--- | :--- | :--- | :--- |
| `proxy_manage.sh` | **核心入口** | 活跃维护 | 管理 V2Ray、Shadowsocks、Hysteria 2、SOCKS5、防火墙、BBR、日志切割、证书定时任务、多端口及 Clash 版本 |
| `clash_template.yml` | **配置模板** | 活跃维护 | 当 `/usr/share/nginx/clash/config.yml` 不存在时，`update_clash_config` 自动从此模板初始化 |
| `v2ray_cert.sh` | **独立工具** | 辅助使用 | 接收 `<域名>` 参数，申请 Let's Encrypt ECC-256 证书至 `~/ssl/` 并同步到 `/etc/nginx/ssl/` |
| `check_update_cert.sh` | **独立工具** | 辅助/参考 | 独立部署的证书巡检脚本；注：`proxy_manage.sh` 安装时会自动内联生成 `/root/check_update_cert.sh` |
| `shadowsocks_install.sh` | **历史备份** | 归档冻结 | 已通过 `ss_*` 函数与 `ss-*` 子命令完整并入 `proxy_manage.sh` |
| `v2ray_install_original.sh` | **上游参考** | 归档冻结 | 原始上游版本（含宝塔面板与多协议标志位），仅用于差异对比 |

---

## 3. 运行时部署与流量架构

### 3.1 网络流量与组件协作拓扑

```mermaid
flowchart TB
    subgraph Client["客户端"]
        ClashApp["Clash 客户端"]
        TrojanClient["Trojan 代理客户端"]
        SSClient["Shadowsocks 客户端"]
        SocksClient["SOCKS5 客户端"]
        Probe["普通浏览器 / 主动探测流量"]
    end

    subgraph Server["Linux VPS (systemd)"]
        subgraph Firewall["防火墙层 (firewalld / iptables / ufw)"]
            FW["端口放行策略 (80 / 443 / 动态端口)"]
        end

        subgraph V2RaySvc["v2ray.service (/usr/bin/v2ray/v2ray)"]
            V2Inbound["Trojan Inbound(s)\n默认 443 + 多端口\nTLS (ECC-256)"]
            V2Out["Outbounds\nfreedom / blackhole"]
        end

        subgraph NginxSvc["nginx.service"]
            NginxCamo["伪装反代站点\n:80 (http/1.1) / :81 (h2)\n<domain>.conf"]
            NginxClash["Clash 订阅托管\n:80 用户域名或服务器 IP\n/clash/ -> /usr/share/nginx/clash/"]
        end

        subgraph SSSvc["shadowsocks-rust.service (/usr/bin/shadowsocks/ssserver)"]
            SSInbound["SS Servers[]\nTCP & UDP 多端口监听"]
        end

        subgraph SocksSvc["proxy-socks5.service"]
            SocksInbound["SOCKS5 入站\nTCP 默认 1080"]
            SocksOut["freedom 出站"]
        end

        subgraph ConfigStore["配置与证书存储"]
            V2Cfg["/etc/v2ray/config.json"]
            SSCfg["/etc/shadowsocks/config.json"]
            SocksCfg["/etc/proxy-socks5/config.json"]
            Certs["/etc/v2ray/<domain>.pem/.key\n/etc/nginx/ssl/"]
            ClashDir["/usr/share/nginx/clash/\nconfig.yml -> config_YYYYMMDDHHMMSS.yml"]
        end

        subgraph Automation["自动化与运维任务"]
            Cron["Cron (每 3 天 03:00)\n/root/check_update_cert.sh"]
            Acme["/root/.acme.sh/acme.sh"]
            Logrotate["logrotate\n/etc/logrotate.d/v2ray"]
            Script["proxy_manage.sh\n(jq + yq 编排)"]
        end
    end

    Internet(("目标互联网"))
    CamoOrigin(("随机国内伪装源站\nSITES[]"))
    Mail(("sendmail 告警邮件"))

    TrojanClient -->|Trojan over TLS| FW --> V2Inbound
    Probe -->|HTTPS 探测| FW --> V2Inbound
    V2Inbound -->|校验通过| V2Out --> Internet
    V2Inbound -->|ALPN fallback\nhttp/1.1->80, h2->81| NginxCamo
    NginxCamo -->|proxy_pass + sub_filter| CamoOrigin

    SSClient -->|TCP/UDP AEAD| FW --> SSInbound --> Internet
    SocksClient -->|SOCKS5 over TCP| FW --> SocksInbound
    SocksInbound -->|账号密码校验通过| SocksOut --> Internet
    ClashApp -->|HTTPS/HTTP 拉取订阅| NginxClash -.读取软链.-> ClashDir

    Script -->|读写 JSON| V2Cfg
    Script -->|读写 JSON| SSCfg
    Script -->|读写 JSON| SocksCfg
    Script -->|yq 渲染版本文件 & 切软链| ClashDir
    V2Inbound -.加载.-> V2Cfg
    V2Inbound -.加载.-> Certs
    SSInbound -.加载.-> SSCfg
    SocksInbound -.加载.-> SocksCfg

    Cron -->|openssl 检测 <=30天| Certs
    Cron -->|续期并备份至 /root/ssl| Acme
    Acme -->|reload nginx & v2ray| V2RaySvc
    Cron -->|失败汇总| Mail
    Logrotate -.每日切割/保留7天.-> V2RaySvc
```

### 3.2 关键技术设计

1. **伪装与抗探测设计（Trojan Fallback）**
   - V2Ray 监听 `443`（及用户新增端口）终结 TLS，当入站流量密码校验失败或为普通 HTTP/HTTPS 访问时，按 ALPN 协议回落至本机 Nginx 的 `80`（`http/1.1`）或 `81`（`h2`）端口。
   - Nginx 从预置 `SITES` 池中随机选取一个站点进行反向代理，启用 `proxy_ssl_server_name on`，并通过 `sub_filter` 将源站域名替换为当前伪装域名，同时写入 `/etc/hosts` 加速解析。
2. **多端口数据模型**
   - **V2Ray**：基于 `/etc/v2ray/config.json` 的 `.inbounds[]` 数组；新增端口时使用 `jq` 深度复制 `.inbounds[0]` 并覆盖 `.port` 与 `.settings.clients[0].password`；移除时保护至少保留 1 个端口。
   - **Shadowsocks**：基于 `/etc/shadowsocks/config.json` 的 `.servers[]` 数组；新增端口时使用 `jq` 深度复制 `.servers[0]` 并覆盖 `.server_port` 与 `.password`；同样禁止移除最后一个端口。
3. **Clash 订阅版本化与原子切换**
   - 每次更新基于当前生效配置生成精确到秒的新文件：`config_YYYYMMDDHHMMSS.yml`。
   - 统一代理命名规则：
     - V2Ray Trojan：`<SNI域名前缀>-trojan-<端口>`
     - Shadowsocks：`ss-<端口>`
   - 自动追加至 `proxies` 及 4 个代理组（`自动选择快速节点`、`PROXY`、`GlobalMedia`、`HKMTMedia`），并更新 `config.yml` 软链后执行 `systemctl reload nginx`。
   - 版本清理策略：默认删除超过 3 天的历史版本，但**强制保留当前软链指向版本及最新时间戳文件**，保证随时可回滚。

---

## 4. 核心脚本（`proxy_manage.sh`）模块分层

`proxy_manage.sh` 在单个 Bash 脚本中按职责组织各模块。

```mermaid
flowchart LR
    Entry["入口路由层\n(CLI 分发 / 0-38 交互菜单)"]
    Env["环境探测层\n(check_env / check_system)"]
    Infra["基础设施层\n(包管理 / 防火墙 / BBR / SELinux / Logrotate)"]
    WebCert["Nginx & 证书层\n(config_nginx / get_cert / cron)"]
    V2Mod["V2Ray 管理模块\n(安装 / 更新 / 启停 / 卸载 / 配置)"]
    SSMod["Shadowsocks 管理模块\n(安装 / 启停 / 卸载 / 配置)"]
    SocksMod["SOCKS5 管理模块\n(独立安装 / 启停 / 卸载 / 配置导出)"]
    PortMod["多端口管理模块\n(v2ray & ss 增删端口)"]
    ClashMod["Clash 版本管理模块\n(模板初始化 / 同步 / 切换 / 清理)"]

    Env --> Entry
    Entry --> V2Mod
    Entry --> SSMod
    Entry --> SocksMod
    Entry --> PortMod
    Entry --> ClashMod
    Entry --> WebCert
    V2Mod --> Infra
    V2Mod --> WebCert
    V2Mod --> ClashMod
    SSMod --> Infra
    SSMod --> ClashMod
    SocksMod --> Infra
    PortMod --> Infra
    PortMod --> ClashMod
```

### 各模块核心函数清单

| 模块 | 核心函数 | 职责说明 |
| :--- | :--- | :--- |
| **1. 环境与系统探测** | `colorEcho`, `check_v4_v6`, `check_env`, `check_system` | 彩色输出；检测 Cloudflare WARP（临时暂停以获取真实公网 IP）；纯 IPv6 环境自动配置 DNS64（`2a01:4f8:c2c:123f::1`）；校验 root 权限、`yum`/`apt` 与 `systemctl` |
| **2. 基础设施与系统调优** | `install_pkg`, `install_nginx`, `install_yq`, `set_firewall`, `open_port_firewall`, `close_port_firewall`, `set_selinux`, `install_bbr`, `bbr_reboot`, `set_logrotate` | 跨发行版依赖安装；按 `firewalld -> iptables -> ufw` 顺序兼容防火墙操作；SELinux 降级为 `permissive`；内核 ≥4.9（非 OpenVZ）启用 BBR；配置 `/etc/logrotate.d/v2ray`（每日切割、保留 7 天） |
| **3. Nginx 与证书管理** | `config_need_nginx`, `start_nginx`, `stop_nginx`, `config_nginx`, `check_cert_expiry`, `check_cert_status`, `get_cert`, `setup_cert_cron`, `read_cert_alert_email` | Nginx 启停与反代配置。支持复用证书，或通过 `acme.sh` standalone 签发 ECC-256 证书。首次创建检查脚本时提示填写可选的续期失败通知邮箱，并配置每 3 天一次的 cron 任务 |
| **4. V2Ray 生命周期** | `v2ray_status`, `v2ray_status_result`, `get_version`, `normalizeVersion`, `v2ray_arch_affix`, `get_input`, `gen_password`, `install_v2ray_binary`, `config_v2ray`, `trojanConfig`, `trojanXTLSConfig`, `v2ray_install`, `update`, `v2ray_uninstall`, `v2ray_start`, `v2ray_stop`, `v2ray_restart`, `showConfig`, `showLog` | 兼容 v2ray v4/v5 版本探测；拉取 GitHub `v2fly/v2ray-core` 最新 Release（支持 12 种 CPU 架构）；生成 systemd 单元与 Trojan+TLS 配置（XTLS 函数保留但菜单不再启用）；提供 0–5 状态码诊断 |
| **5. Shadowsocks 生命周期** | `ss_arch_affix`, `ss_get_data`, `ss_install`, `ss_uninstall`, `ss_status`, `ss_status_result`, `ss_info`, `ss_start`, `ss_stop`, `ss_restart`, `ss_log` | 拉取固定版本 `shadowsocks-rust v1.22.0`（规避 GLIBC 版本过高问题）；支持 6 种加密算法（默认 `aes-256-gcm`）；生成 systemd 单元与 `servers[]` 配置；提供 0–2 状态码诊断 |
| **6. Hysteria 2 生命周期与分享链接** | `hy2_arch_affix`, `hy2_status`, `hy2_status_result`, `hy2_get_data`, `hy2_install`, `hy2_uninstall`, `hy2_start`, `hy2_stop`, `hy2_restart`, `hy2_parse_config`, `hy2_share_link`, `hy2_info`, `hy2_log` | 拉取官方最新 `apernet/hysteria` 二进制；复用 `/etc/v2ray/<domain>.pem/.key` 证书（或自动签发）；支持 UDP 443 共用、可选 Salamander 混淆与伪装反代；提供标准 `hysteria2://` 终端分享链接输出（不写入 Clash 订阅） |
| **7. 多端口动态管理** | `v2ray_add_port`, `v2ray_remove_port`, `ss_add_port`, `ss_remove_port` | 校验端口格式、配置冲突与系统 `ss -nutlp` 占用；通过 `jq` 原子写入临时文件并覆盖配置；自动联动防火墙开关、服务重启与 Clash 节点同步增删 |
| **8. Clash 订阅与版本管理** | `update_clash_config`, `configure_clash_nginx`, `list_clash_versions`, `switch_clash_version`, `cleanup_clash_versions` | 从模板初始化，合并 V2Ray 与 Shadowsocks 节点并去重。通过软链切换带时间戳的版本，支持按 3 天策略清理。Nginx 优先使用 V2Ray 配置中的域名托管订阅，否则使用服务器 IP |
| **9. SOCKS5 生命周期与配置导出** | `socks5_install`, `socks5_download`, `socks5_firewall`, `socks5_wait_listening`, `socks5_control`, `socks5_status`, `socks5_uninstall`, `socks5_export` | 单独下载并验证 V2Fly 内核；安装专用账号、配置和 systemd 单元；管理 TCP 放行、服务状态及配置导出 |
| **10. 入口与命令分发** | `menu`, `check_update`, 顶层 `case $action` | `socks5-*` 子命令启动时只执行 `check_system`。其余入口执行 `check_env` 与 `check_system`。无参数时进入 0–38 交互菜单 |

### 状态机编码规范

| 服务 | 返回码 | 含义 |
| :--- | :---: | :--- |
| **V2Ray (`v2ray_status`)** | `0` | 二进制 `/usr/bin/v2ray/v2ray` 不存在（未安装） |
| | `1` | 配置文件 `/etc/v2ray/config.json` 不存在（已安装未配置） |
| | `2` | 监听端口未在 `ss -nutlp` 中找到 `v2ray` 进程（已安装未运行） |
| | `3` | V2Ray 运行中，且配置无需 Nginx（不含 `wsSettings`） |
| | `4` | V2Ray 运行中，需要 Nginx 但 Nginx 未运行 |
| | `5` | V2Ray 与 Nginx 均运行中 |
| **Shadowsocks (`ss_status`)** | `0` | `ssserver` 二进制或 systemd 服务文件缺失（未安装） |
| | `1` | 已安装但 `ss -tulpn` 未检测到 `ssserver`（未启动） |
| | `2` | `ssserver` 运行中（已启动） |
| **Hysteria 2 (`hy2_status`)** | `0` | `hysteria` 二进制或 systemd 服务文件缺失（未安装） |
| | `1` | 已安装但 `ss -nulp` 未检测到 `hysteria` UDP 监听（未启动） |
| | `2` | `hysteria` 运行中（已启动） |

`socks5_status` 直接显示文本状态。单元、配置或可执行文件缺失时显示“未安装或安装不完整”，文件齐全时通过 `systemctl is-active` 显示“运行中”或“未运行”。

---

## 5. 核心业务流程

### 5.1 V2Ray 全量安装流程（`v2ray_install`）

```mermaid
sequenceDiagram
    actor User as 运维人员
    participant Script as proxy_manage.sh
    participant Net as 外部服务 (ipify/ipget/GitHub/LE)
    participant Sys as OS (yum/apt/防火墙/BBR/systemd)
    participant Nginx as Nginx
    participant V2Ray as V2Ray

    User->>Script: 执行 proxy_manage.sh (选项 1 / v2ray-install)
    Script->>Net: check_env() 检测 WARP & 获取真实公网 IPv4/IPv6
    Script->>Sys: check_system() 校验 root / 包管理器 / systemd
    Script->>User: get_input() 采集域名、端口(443)、密码、BBR 开关
    Script->>Net: 校验域名 DNS 解析指向当前服务器 IP (自有证书时跳过)
    Script->>Sys: 更新软件源 & 安装依赖 (jq/openssl/bind-utils/nginx 等)
    Script->>Sys: set_firewall() 放行 80 / 443 / 自定义端口
    Script->>Net: get_cert() 停 Nginx -> acme.sh 申请 ECC-256 证书
    Script->>Sys: setup_cert_cron() 生成 /root/check_update_cert.sh & 注册 cron
    Script->>Nginx: config_nginx() 写入主配置与伪装站点反代配置
    Script->>Net: get_version() & install_v2ray_binary() 下载最新 v2ray-core
    Script->>V2Ray: config_v2ray() 生成 Trojan+TLS 配置 (含 ALPN fallback)
    Script->>Sys: set_selinux() & install_bbr() & set_logrotate()
    Script->>V2Ray: v2ray_start() 启动 Nginx & V2Ray 并验证监听端口
    Script->>Nginx: update_clash_config() 初始化/同步 Clash 订阅配置并 reload
    Script->>User: showConfig() 输出连接参数 & 按需触发 bbr_reboot()
```

### 5.2 端口变更与 Clash 同步联动

- **新增端口（`v2ray_add_port` / `ss_add_port`）**：校验输入及系统端口占用 -> `jq` 复制首项模板追加至数组 -> `open_port_firewall` -> 重启对应服务 -> 调用 `update_clash_config()` 生成新版本化 YAML 并切换软链 -> `reload nginx`。
- **移除端口（`v2ray_remove_port` / `ss_remove_port`）**：校验至少保留 1 个端口 -> 二次确认 -> `jq del(...)` 更新配置 -> `close_port_firewall` -> 重启对应服务 -> `yq` 生成新版本化 YAML 并从 `proxies` 及 4 个策略组中移除对应节点（兼容旧版无端口后缀命名）-> 切换软链并 `reload nginx`。

### 5.3 独立 SOCKS5 部署与配置导出

1. 菜单 **33** 或 `socks5-install` 读取监听端口、导出地址和认证凭据。端口默认为 `1080`，用户名默认为 `socks5`，密码留空时自动生成。脚本通过 `ss` 检查 TCP 端口占用。
2. 下载当前 CPU 架构的 V2Fly 内核并校验 SHA-256。创建专用系统账号 `proxy-socks5`，写入须经用户名和密码认证的 SOCKS5 入站以及 `freedom` 出站配置，再用内核的 `test` 子命令校验配置。
3. 启动 `proxy-socks5.service` 并启用开机自启。确认服务进程已监听指定端口后，依次检测 firewalld、UFW 或 iptables/ip6tables 并放行 TCP 端口。iptables/ip6tables 回退使用运行时规则。安装后续步骤失败时会尝试回滚，卸载会移除脚本创建的服务、文件、账号和防火墙规则。
4. 安装成功后调用 `socks5_export`。菜单 **38** 和 `socks5-export` 也调用该函数，从 `/etc/proxy-socks5/export-host` 和 `config.json` 读取地址、端口与凭据，输出 `socks5://用户名:密码@地址:端口#别名`。别名使用 `地址前缀-socks5-端口`。域名和 IPv4 地址取第一个点之前的部分，IPv6 取去掉方括号的完整地址。用户名、密码和别名使用 URI 百分号编码。

---

## 6. CLI 接口与交互菜单映射

脚本支持无参交互菜单（`menu`）和 CLI 子命令。`socks5-install` 包含交互式输入。

| 功能分区 | 菜单序号 | CLI 子命令 | 底层函数 |
| :--- | :---: | :--- | :--- |
| **V2Ray 安装管理** | 1 / 2 / 3 | `v2ray-install` / `v2ray-update` / `v2ray-uninstall` | `v2ray_install` / `update` / `v2ray_uninstall` |
| **Shadowsocks 安装管理** | 4 / 5 | `ss-install` / `ss-uninstall` | `ss_install` / `ss_uninstall` |
| **Hysteria 2 安装管理** | 6 / 7 | `hy2-install` / `hy2-uninstall` | `hy2_install` / `hy2_uninstall` |
| **V2Ray 服务控制** | 8 / 9 / 10 | `v2ray-start` / `v2ray-restart` / `v2ray-stop` | `v2ray_start` / `v2ray_restart` / `v2ray_stop` |
| **Shadowsocks 服务控制** | 11 / 12 / 13 | `ss-start` / `ss-restart` / `ss-stop` | `ss_start` / `ss_restart` / `ss_stop` |
| **Hysteria 2 服务控制** | 14 / 15 / 16 | `hy2-start` / `hy2-restart` / `hy2-stop` | `hy2_start` / `hy2_restart` / `hy2_stop` |
| **V2Ray 配置与观测** | 17 / 18 / 19 | `v2ray-showConfig` / `v2ray-showLog` / `v2ray-check_cert_status` | `showConfig` / `showLog` / `check_cert_status` |
| **Shadowsocks 配置与观测** | 20 / 21 | `ss-info` / `ss-log` | `ss_info` / `ss_log` |
| **Hysteria 2 配置与分享链接** | 22 / 23 / 24 | `hy2-info` / `hy2-log` / `hy2-link` | `hy2_info` / `hy2_log` / `hy2_share_link` |
| **多端口管理** | 25 / 26 / 27 / 28 | `v2ray-add_port` / `v2ray-remove_port` / `ss-add_port` / `ss-remove_port` | `v2ray_add_port` / `v2ray_remove_port` / `ss_add_port` / `ss_remove_port` |
| **Clash 版本管理** | 29 / 30 / 31 / 32 | `list_clash_versions` / `switch_clash_version` / `cleanup_clash_versions` / `update_clash_config` | 同名函数 |
| **SOCKS5 安装管理** | 33 / 34 | `socks5-install` / `socks5-uninstall` | `socks5_install` / `socks5_uninstall` |
| **SOCKS5 服务控制** | 35 / 36 / 37 | `socks5-start` / `socks5-restart` / `socks5-stop` | `socks5_control` |
| **SOCKS5 状态与配置导出** | 菜单顶部 / 38 | `socks5-status` / `socks5-export` | `socks5_status` / `socks5_export` |

---

## 7. 关键路径与外部依赖

### 7.1 宿主机文件系统布局

| 分类 | 路径 | 用途 |
| :--- | :--- | :--- |
| **V2Ray** | `/usr/bin/v2ray/v2ray` 及 `geo*` | V2Ray 可执行文件与地理路由数据 |
| | `/etc/v2ray/config.json` | V2Ray 服务端主配置 |
| | `/etc/v2ray/<domain>.pem` / `.key` | V2Ray TLS 证书与私钥 |
| | `/etc/systemd/system/v2ray.service` | V2Ray systemd 服务单元 |
| | `/var/log/v2ray/` & `/etc/logrotate.d/v2ray` | 运行日志与每日日志轮转配置 |
| **Shadowsocks** | `/usr/bin/shadowsocks/ssserver` | shadowsocks-rust 服务端二进制 |
| | `/etc/shadowsocks/config.json` | Shadowsocks 多端口配置 |
| | `/etc/systemd/system/shadowsocks-rust.service` | Shadowsocks systemd 服务单元 |
| **Hysteria 2** | `/usr/bin/hysteria/hysteria` | Hysteria 2 官方服务端二进制 |
| | `/etc/hysteria/config.yaml` | Hysteria 2 服务端配置（含 TLS、认证、可选混淆与伪装） |
| | `/etc/systemd/system/hysteria-server.service` | Hysteria 2 systemd 服务单元 |
| **SOCKS5** | `/usr/local/bin/proxy-socks5-v2ray` | 独立的 V2Fly 内核可执行文件 |
| | `/etc/proxy-socks5/config.json` | SOCKS5 入站、认证凭据与出站配置 |
| | `/etc/proxy-socks5/export-host` | 导出配置时使用的公网 IP 或域名 |
| | `/etc/systemd/system/proxy-socks5.service` | SOCKS5 systemd 服务单元 |
| **Nginx** | `/etc/nginx/nginx.conf`（备份 `.bak`） | Nginx 全局配置（含 JSON 访问日志） |
| | `/etc/nginx/conf.d/<domain>.conf` | V2Ray 伪装反代虚拟主机配置 |
| | `/etc/nginx/conf.d/clash-subscription.conf` | 独立 Clash 订阅站点。共用 V2Ray 域名时，`/clash/` 位于该域名已有的站点配置内 |
| | `/etc/nginx/ssl/` | Nginx SSL 证书目录 |
| **证书与运维** | `/root/.acme.sh/` | acme.sh 客户端与证书签发状态 |
| | `/root/check_update_cert.sh` | 自动生成的证书巡检续期脚本 |
| | `/root/ssl/` | 续期证书备份目录 |
| | `/var/log/check_update_cert.log` | 证书定时续期任务日志 |
| **Clash 订阅** | `/usr/share/nginx/clash/config.yml` | 指向当前生效版本文件的符号链接 |
| | `/usr/share/nginx/clash/config_YYYYMMDDHHMMSS.yml` | 带时间戳的 Clash 历史配置快照 |

### 7.2 外部命令与网络依赖

- **系统命令工具**：`curl`, `jq`, `yq`（自动从 `mikefarah/yq` 下载）, `openssl`, `socat`, `dig`（`bind-utils`）, `ss`, `unzip`, `tar`, `bc`, `logrotate`, `cron`/`cronie`, `sendmail`, `hostnamectl`, `systemctl`。
- **SOCKS5**：使用 `flock` 锁定服务管理操作，使用 `sha256sum` 校验发布包。运行日志可用 `journalctl -u proxy-socks5.service` 查看。
- **外部网络服务**：
  - IP 与网络探测：`api64.ipify.org`、`www.cloudflare.com/cdn-cgi/trace`、`ipget.net`
  - 软件发行源：`api.github.com` / `github.com`（`v2fly/v2ray-core`、`shadowsocks/shadowsocks-rust`、`mikefarah/yq`）
  - 证书签发：`get.acme.sh`、Let's Encrypt CA

---

## 8. 架构约束与已知演进注意点

在后续二次开发或跨环境迁移时，建议重点关注以下源码现状：

1. **硬编码配置项**：
   - `acme.sh` 安装时可通过环境变量 `ADMIN_EMAIL` 指定账户邮箱。续期失败告警的 `ADMIN_EMAIL` 由安装者填写，保存在 `/root/check_update_cert.sh`。
2. **CPU 架构覆盖差异**：
   - `v2ray_arch_affix()` 已覆盖 `aarch64/arm64` 等 12 种架构，但 `ss_arch_affix()` 尚未包含 `aarch64/arm64` 分支，在 ARM64 服务器上安装 Shadowsocks 前需补齐对应 release 包名映射。
3. **Bash 版本特性**：
   - 尽管整体按传统 Bash 习惯编写，脚本中多处使用了 `${var,,}` 小写转换语法（Bash 4.0+ 特性），在老旧 Bash 3.x 环境运行需替换为 `tr '[:upper:]' '[:lower:]'`。
4. **独立脚本与内嵌脚本的微小偏差**：
   - 仓库根目录的 `check_update_cert.sh` 在调用 `acme.sh --renew` 时未显式指定 `--ecc`，而 `proxy_manage.sh` 的 `setup_cert_cron()` 内联生成的版本包含 `--ecc`，维护时建议保持两处一致或改为直接部署仓库文件。
5. **Nginx 配置模板变量转义**：
   - `config_nginx()` 生成 `/etc/nginx/nginx.conf` 时使用了未加引号的 `<<EOF`，`log_format json` 中的 `$time_iso8601`、`$remote_addr` 等未加反斜杠转义的变量会被 Shell 展开为空字符串，后续排查 Nginx JSON 日志时需补齐转义。
6. **敏感信息管理**：
   - 包含明文密码的现网 `clash.yml` 已在 `.gitignore` 中排除，仓库仅保留无凭据的 `clash_template.yml`。
