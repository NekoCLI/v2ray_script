# v2ray_script

面向使用 systemd 的 Linux 服务器，提供 V2Ray、Shadowsocks、Hysteria 2 和 SOCKS5 的部署与管理，以及 Clash 订阅配置管理。

## 开始之前

在使用 systemd、Bash 4.0 或更高版本及 `apt` 或 `yum` 的 Linux 服务器上，以 root 权限运行脚本。服务器需要能访问软件包仓库和 GitHub 发布源。若使用云安全组，按下表放行所选端口。

| 代理 | 默认端口 | 部署准备 |
| --- | --- | --- |
| V2Ray（Trojan + TLS） | `443/TCP` | 指向服务器的域名和 TLS 证书，脚本可自动申请证书 |
| Shadowsocks | `12345/TCP` 和 `12345/UDP` | 客户端可访问的 IPv4 地址和匹配的加密方式 |
| Hysteria 2 | `443/UDP` | 指向服务器的域名和 TLS 证书，可复用 V2Ray 的证书 |
| SOCKS5 | `1080/TCP` | 客户端可访问的 IP 或域名，以及用户名和密码 |

### 1. 配置域名解析

V2Ray（Trojan + TLS）和 Hysteria 2 需要一个你能管理 DNS 的域名。Shadowsocks 和 SOCKS5 可以直接使用服务器公网 IP。下面以 `proxy.example.com` 为例。执行时请换成自己的域名和公网 IP。

1. 在云服务器控制台找到实例的**公网 IPv4**。如果服务器提供可从公网访问的 IPv6，也可记录该地址。
2. 登录当前托管域名 DNS 的服务商，进入 `example.com` 的解析记录页面，添加 `proxy` 子域名的记录。记录名称表单若要求填完整域名，则填 `proxy.example.com`。TTL 可保留默认值。

   | 记录类型 | 名称或主机记录 | 目标值示例 | 何时添加 |
   | --- | --- | --- | --- |
   | `A` | `proxy` | `203.0.113.10` | 服务器的公网 IPv4 |
   | `AAAA` | `proxy` | `2001:db8::10` | 服务器具备可达的公网 IPv6 时选填 |

   如果在 Cloudflare 管理 DNS，请将这个子域名的代理状态设为 **仅 DNS（DNS only，灰云）**，让解析直接返回服务器 IP。[Cloudflare 代理状态说明](https://developers.cloudflare.com/dns/proxy-status/)

3. 保存后，在自己的电脑或服务器上查询刚创建的记录。`dig` 可用时运行以下命令。

   ```bash
   dig +short proxy.example.com A
   dig +short proxy.example.com AAAA
   ```

   在 Windows 命令行也可以运行 `nslookup -type=A proxy.example.com` 和 `nslookup -type=AAAA proxy.example.com`。核对结果是否与服务器的公网 IP 一致。只有 IPv4 时，`AAAA` 无结果是正常的。结果为空或返回旧地址时，检查主机记录和值是否填对，并等 DNS 缓存更新后再查。
4. 进入 V2Ray 或 Hysteria 2 向导时，域名字段填 `proxy.example.com` 这样的主机名。客户端若有 SNI（服务器名称）字段，也填同一个域名。当前脚本的自动域名校验只从查询结果中提取 IPv4，全新部署这两种服务时可按上面的 `A` 记录流程操作。

### 2. 放行端口并准备证书

- 在云平台的安全组或入站规则中放行所选代理的端口和协议。使用自定义端口时，以向导中输入的端口为准。若服务器还有主机防火墙，也要确认同一端口可达。
- V2Ray 或 Hysteria 2 需要自动签发证书时，再放行公网入站 `80/TCP`。脚本使用 Let’s Encrypt 的 HTTP-01 验证，签发流程会临时停止 Nginx，并检查 `80/TCP` 和 `443/TCP` 是否被其他进程占用。使用脚本自动续期时，保持 `80/TCP` 可达。[Let’s Encrypt HTTP-01 说明](https://letsencrypt.org/docs/challenge-types/#http-01-challenge)
- 若设置了 `AAAA`，确认 IPv6 上的 `80/TCP` 同样可达，并且地址指向这台服务器。Let’s Encrypt 会优先通过 IPv6 发起验证。[Let’s Encrypt IPv6 验证说明](https://letsencrypt.org/docs/ipv6-support/)
- 已有有效证书时，检查证书覆盖所填域名。V2Ray 和 Hysteria 2 可共用 `/etc/v2ray/<域名>.pem`（完整证书链）和 `/etc/v2ray/<域名>.key`（私钥）。证书剩余有效期为 30 天或更短时，脚本会尝试重新签发。
- 首次配置续期定时任务时，按提示输入你自己的可收信邮箱，用于接收续期失败通知。留空时照常续期并写入 `/var/log/check_update_cert.log`。邮件通知需要服务器的 `sendmail` 可用。已有定时任务的收件人可在 `/root/check_update_cert.sh` 中修改 `ADMIN_EMAIL`。

### 3. 登录服务器并运行脚本

用云控制台提供的账号和方式登录服务器。已安装 `git` 时，在服务器执行以下命令。也可把仓库上传到服务器，再进入包含 `proxy_manage.sh` 和 `clash_template.yml` 的目录运行最后一行。

```bash
git clone https://gitee.com/neko_gitee/v2ray_script.git
cd v2ray_script
sudo bash proxy_manage.sh
```

菜单打开后，按下面对应的代理章节选择安装项。各章节也列出了直接进入安装向导的子命令。

## 部署 V2Ray（Trojan + TLS）

1. 准备证书对应的域名，并确认服务器已有 `dig` 和 `bc`。脚本可签发证书，也可使用 `/etc/v2ray/<域名>.pem` 和 `/etc/v2ray/<域名>.key` 中有效期充足的证书。
2. 菜单选择 **1 安装 V2Ray**，或运行 `sudo bash proxy_manage.sh v2ray-install`。确认安装条件后，输入域名、监听端口和 Trojan 密码。端口默认 `443`，密码留空时自动生成。向导会按内核条件询问是否启用 BBR，脚本如需重启会显示倒计时。
3. 客户端选择 **Trojan**，填写安装时的域名、端口和密码，使用 TCP 和 TLS，并将 SNI 设置为证书对应的域名。安装完成后终端会显示连接参数，也可用菜单 **17** 或 `sudo bash proxy_manage.sh v2ray-showConfig` 查看。

全新安装时，当前脚本可能在下载地址中漏掉 V2Ray 版本号。如果日志显示 `releases/download//`，可运行 `sudo env NEW_VER=vX.Y.Z bash proxy_manage.sh v2ray-install`，将 `vX.Y.Z` 替换为上游 V2Fly 的实际发布标签。

菜单 **18** 或 `v2ray-showLog` 查看日志。菜单 **25–26** 管理额外端口，**2** 更新 V2Ray。

## 部署 Shadowsocks

1. 菜单选择 **4 安装 Shadowsocks**，或运行 `sudo bash proxy_manage.sh ss-install`。当前安装脚本的架构映射覆盖 x86、x86_64、ARMv7 和部分 MIPS。
2. 设置密码、监听端口和加密方式。密码留空时自动生成，端口范围为 `1025–65535`，默认 `12345`，默认加密方式为 `aes-256-gcm`。服务在所选端口监听 TCP 和 UDP。
3. 客户端选择 **Shadowsocks**，填写可访问的服务器 IPv4 地址、端口、密码和对应的加密方式。菜单 **20** 或 `sudo bash proxy_manage.sh ss-info` 可查看配置。

菜单 **21** 或 `ss-log` 查看日志。菜单 **27–28** 管理额外端口。

## 部署 Hysteria 2

1. 准备解析到服务器的域名。可以复用已有的 V2Ray 域名与有效证书，也可由脚本自动签发证书。
2. 菜单选择 **6 安装 Hysteria 2**，或运行 `sudo bash proxy_manage.sh hy2-install`。输入域名、UDP 监听端口和连接密码。默认 `443/UDP` 可与同机 V2Ray 的 `443/TCP` 同时使用。密码留空时自动生成。需要 Salamander 时，在向导中启用并设置混淆密码。
3. 安装完成后，将终端显示的 `hysteria2://` 链接导入客户端。手动配置时使用相同的域名（SNI）、UDP 端口和连接密码，启用 Salamander 时还需填写相同的混淆密码。

菜单 **22** 或 `hy2-info` 查看配置，**23** 或 `hy2-log` 查看日志。菜单 **24** 或 `sudo bash proxy_manage.sh hy2-link` 可再次打印分享链接。

## 部署与导出 SOCKS5

`proxy_manage.sh` 通过独立的 `proxy-socks5.service` 提供 SOCKS5 代理。服务面向公网客户端开放 TCP 连接，使用用户名和密码认证，安装成功后开机自启。

1. 运行 `sudo bash proxy_manage.sh`，选择 **33 安装 SOCKS5**。也可以直接运行 `sudo bash proxy_manage.sh socks5-install`。
2. 按提示输入监听端口（默认 `1080`，可选 `1–65535`）、导出链接使用的公网 IP 或域名、用户名和密码。用户名默认为 `socks5`，密码留空会自动生成。若云平台配置了安全组，还需在安全组中放行该 TCP 端口。
3. 安装成功后，终端会显示 `socks5://用户名:密码@地址:端口#别名` 链接。也可以选择 **38 导出 SOCKS5 配置**，或运行 `sudo bash proxy_manage.sh socks5-export` 重新获取。

别名采用 `地址前缀-socks5-端口`，例如 `proxy-socks5-1080`。域名取第一段，IPv4 取第一段数字，IPv6 取完整地址。链接会对凭据和别名做 URI 百分号编码，IPv6 连接地址用方括号包裹。

菜单 **34–37** 依次用于卸载、启动、重启和停止 SOCKS5，对应 `socks5-uninstall`、`socks5-start`、`socks5-restart`、`socks5-stop`。菜单顶部显示服务状态，也可用 `sudo bash proxy_manage.sh socks5-status` 查看。

## 管理服务和 Clash 配置

CLI 子命令通过 `sudo bash proxy_manage.sh <子命令>` 执行。

| 代理 | 启动 / 重启 / 停止 | 卸载 |
| --- | --- | --- |
| V2Ray | `v2ray-start` / `v2ray-restart` / `v2ray-stop` | `v2ray-uninstall` |
| Shadowsocks | `ss-start` / `ss-restart` / `ss-stop` | `ss-uninstall` |
| Hysteria 2 | `hy2-start` / `hy2-restart` / `hy2-stop` | `hy2-uninstall` |

V2Ray 和 Shadowsocks 安装后会尝试将节点写入 Clash 配置。菜单 **32** 或 `update_clash_config` 可手动同步，菜单 **29–31** 可查看、切换和清理版本。配置文件缺失时，脚本会从同目录的 `clash_template.yml` 初始化，当前配置路径为 `/usr/share/nginx/clash/config.yml`。

可将该 YAML 作为本地文件导入。Nginx 托管成功后，脚本会打印 `http://地址/clash/config.yml`。地址优先取安装 V2Ray 时填写的域名，否则使用服务器公网 IP。IPv6 地址会加方括号，例如 `http://[2001:db8::10]/clash/config.yml`。从客户端访问这个地址时，需放行 `80/TCP`。已有部署可以通过菜单 **32** 或 `sudo bash proxy_manage.sh update_clash_config` 获取新地址。

从旧版本升级时，可在客户端切换到新订阅地址后停用旧版生成的 Nginx 订阅站点。

完整菜单编号、部署流程和文件位置见 [架构文档](ARCHITECTURE.md)。
