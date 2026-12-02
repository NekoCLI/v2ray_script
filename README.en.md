# v2ray_script

Deployment and management scripts for V2Ray, Shadowsocks, Hysteria 2, and SOCKS5 on Linux servers running systemd, with Clash subscription management.

## Deploy and export SOCKS5

`proxy_manage.sh` runs SOCKS5 as an independent `proxy-socks5.service`. It accepts TCP connections from public clients, requires username and password authentication, and starts at boot after installation.

1. Run `sudo bash proxy_manage.sh` and choose **33** to install SOCKS5, or run `sudo bash proxy_manage.sh socks5-install` directly.
2. Enter a listening port (`1080` by default, range `1–65535`), the public IP address or hostname for the exported link, and the credentials. The default username is `socks5`. Leave the password blank to generate one. If your cloud provider uses a security group, allow inbound TCP traffic on the chosen port.
3. After successful installation, the script prints a `socks5://username:password@host:port#alias` link. Choose **38** or run `sudo bash proxy_manage.sh socks5-export` to print it again.

The alias follows `host-prefix-socks5-port`, for example `proxy-socks5-1080`. The prefix is the first label of a hostname, the first octet of an IPv4 address, or the full IPv6 address. The script percent-encodes the credentials and alias and puts brackets around the IPv6 connection address.

Menu options **34–37** uninstall, start, restart, and stop the service. The corresponding commands are `socks5-uninstall`, `socks5-start`, `socks5-restart`, and `socks5-stop`. The menu shows the service status, which is also available through `sudo bash proxy_manage.sh socks5-status`.

See the [architecture reference](ARCHITECTURE.md#53-独立-socks5-部署与配置导出) for the deployment flow and paths.
