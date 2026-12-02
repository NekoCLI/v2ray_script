# v2ray_script

面向使用 systemd 的 Linux 服务器，提供 V2Ray、Shadowsocks、Hysteria 2 和 SOCKS5 的部署与管理，以及 Clash 订阅配置管理。

## 部署与导出 SOCKS5

`proxy_manage.sh` 通过独立的 `proxy-socks5.service` 提供 SOCKS5 代理。服务面向公网客户端开放 TCP 连接，使用用户名和密码认证，安装成功后开机自启。

1. 运行 `sudo bash proxy_manage.sh`，选择 **33 安装 SOCKS5**。也可以直接运行 `sudo bash proxy_manage.sh socks5-install`。
2. 按提示输入监听端口（默认 `1080`，可选 `1–65535`）、导出链接使用的公网 IP 或域名、用户名和密码。用户名默认为 `socks5`，密码留空会自动生成。若云平台配置了安全组，还需在安全组中放行该 TCP 端口。
3. 安装成功后，终端会显示 `socks5://用户名:密码@地址:端口#别名` 链接。也可以选择 **38 导出 SOCKS5 配置**，或运行 `sudo bash proxy_manage.sh socks5-export` 重新获取。

别名采用 `地址前缀-socks5-端口`，例如 `proxy-socks5-1080`。域名取第一段，IPv4 取第一段数字，IPv6 取完整地址。链接会对凭据和别名做 URI 百分号编码，IPv6 连接地址用方括号包裹。

菜单 **34–37** 依次用于卸载、启动、重启和停止 SOCKS5，对应 `socks5-uninstall`、`socks5-start`、`socks5-restart`、`socks5-stop`。菜单顶部显示服务状态，也可用 `sudo bash proxy_manage.sh socks5-status` 查看。

部署流程与文件位置见 [架构文档](ARCHITECTURE.md#53-独立-socks5-部署与配置导出)。
