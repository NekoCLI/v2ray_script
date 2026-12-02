# v2ray_script

Deployment and management scripts for V2Ray, Shadowsocks, Hysteria 2, and SOCKS5 on Linux servers running systemd, with Clash subscription management.

## Before you begin

Run the script as root on a Linux server with systemd, Bash 4.0 or newer, and either `apt` or `yum`. The server needs access to its package repositories and GitHub releases. If you use a cloud security group, allow inbound traffic on the ports and transports you choose.

| Proxy | Default port | Requirements |
| --- | --- | --- |
| V2Ray (Trojan over TLS) | `443/TCP` | A domain pointing to the server and a TLS certificate. The script can obtain the certificate. |
| Shadowsocks | `12345/TCP` and `12345/UDP` | A reachable IPv4 address and a cipher supported by the client. |
| Hysteria 2 | `443/UDP` | A domain pointing to the server and a TLS certificate. You can reuse the V2Ray certificate. |
| SOCKS5 | `1080/TCP` | A reachable IP address or hostname and a username and password. |

### 1. Set up DNS

V2Ray (Trojan over TLS) and Hysteria 2 require a domain whose DNS records you can manage. Shadowsocks and SOCKS5 can use the server's public IP address directly. The examples use `proxy.example.com`. Replace the example domain and addresses with your own.

1. Find the server's **public IPv4 address** in your cloud console. If the server also has a publicly reachable IPv6 address, note it as well.
2. Open the DNS record editor for `example.com` at the provider that hosts your DNS. Add a record for the `proxy` subdomain. If the form asks for a fully qualified name, enter `proxy.example.com`. You can leave the TTL at its default.

   | Type | Name or host | Example value | When to add it |
   | --- | --- | --- | --- |
   | `A` | `proxy` | `203.0.113.10` | The server's public IPv4 address |
   | `AAAA` | `proxy` | `2001:db8::10` | Optional, when the server has a reachable public IPv6 address |

   If you host DNS with Cloudflare, set the subdomain's proxy status to **DNS only** (gray cloud) so queries return the server's address. [Cloudflare proxy status documentation](https://developers.cloudflare.com/dns/proxy-status/)

3. Save the records and check them from your computer or server. If `dig` is available, run the following commands.

   ```bash
   dig +short proxy.example.com A
   dig +short proxy.example.com AAAA
   ```

   On Windows, you can also run `nslookup -type=A proxy.example.com` and `nslookup -type=AAAA proxy.example.com`. Compare the results with the server's public addresses. An empty `AAAA` result is expected for an IPv4-only server. If the result is empty or shows the old address, check the record name and value and retry after the DNS cache refreshes.
4. Enter the hostname, such as `proxy.example.com`, in the V2Ray or Hysteria 2 installer. Use the same hostname in the client's SNI (server name) field. The script's automatic DNS check extracts IPv4 addresses from its lookup response, so follow the `A` record example for a fresh deployment of either service.

### 2. Allow inbound traffic and prepare the certificate

- In your cloud security group or inbound rules, allow the port and transport for the selected proxy. If you choose a custom port, use that value in your rules. Also check any host firewall on the server.
- For automatic issuance of a V2Ray or Hysteria 2 certificate, allow public inbound `80/TCP` for the Let’s Encrypt HTTP-01 challenge. The script temporarily stops Nginx and checks whether another process is using `80/TCP` or `443/TCP`. Keep `80/TCP` reachable if the script handles renewals. [Let’s Encrypt HTTP-01 documentation](https://letsencrypt.org/docs/challenge-types/#http-01-challenge)
- If you add an `AAAA` record, verify that it points to this server and that `80/TCP` is reachable over IPv6. Let’s Encrypt tries IPv6 first when validating a domain with both address types. [Let’s Encrypt IPv6 validation documentation](https://letsencrypt.org/docs/ipv6-support/)
- If you already have a valid certificate, check that it covers the hostname. V2Ray and Hysteria 2 can share `/etc/v2ray/<domain>.pem` (full certificate chain) and `/etc/v2ray/<domain>.key` (private key). The script will attempt issuance again when the certificate has 30 days or less remaining.
- When the installer first schedules certificate renewal, enter an email address you can access to receive renewal failure alerts. Leave it blank to continue renewing and logging to `/var/log/check_update_cert.log`. Email alerts require working `sendmail` on the server. To change the recipient for an existing scheduled job, edit `ADMIN_EMAIL` in `/root/check_update_cert.sh`.

### 3. Sign in to the server and run the script

Sign in with the account and access method provided by your cloud console. If `git` is installed, run these commands on the server. You can also upload the repository, open the directory containing `proxy_manage.sh` and `clash_template.yml`, and run the last line.

```bash
git clone https://gitee.com/neko_gitee/v2ray_script.git
cd v2ray_script
sudo bash proxy_manage.sh
```

Choose the installation option in the relevant proxy section below. Each section also shows the command that opens its installer directly.

## Deploy V2Ray (Trojan over TLS)

1. Prepare the domain and make sure `dig` and `bc` are available on the server. The script can obtain a TLS certificate or use a certificate with sufficient time remaining at `/etc/v2ray/<domain>.pem` and its key at `/etc/v2ray/<domain>.key`.
2. Choose **1** in the menu or run `sudo bash proxy_manage.sh v2ray-install`. Confirm the prerequisites, then enter the domain, listening port, and Trojan password. The default port is `443`. Leave the password blank to generate one. The wizard offers BBR on supported kernels and displays a countdown if a reboot is needed.
3. In your client, select **Trojan** and enter the domain, port, and password from the installer. Use TCP with TLS and set the SNI to the certificate's domain. The installer displays the connection details. To see them again, choose **17** or run `sudo bash proxy_manage.sh v2ray-showConfig`.

On a fresh install, the current script can omit the V2Ray version from the download URL. If the log shows `releases/download//`, run `sudo env NEW_VER=vX.Y.Z bash proxy_manage.sh v2ray-install`, replacing `vX.Y.Z` with an actual upstream V2Fly release tag.

Use menu option **18** or `v2ray-showLog` for logs, **25–26** to manage additional ports, and **2** to update V2Ray.

## Deploy Shadowsocks

1. Choose **4** in the menu or run `sudo bash proxy_manage.sh ss-install`. The installer's architecture mapping covers x86, x86_64, ARMv7, and some MIPS variants.
2. Set the password, listening port, and cipher. Leave the password blank to generate one. The port range is `1025–65535`, with `12345` as the default. The default cipher is `aes-256-gcm`. The service uses TCP and UDP on the chosen port.
3. In your client, select **Shadowsocks** and enter the reachable server IPv4 address, port, password, and matching cipher. Choose **20** or run `sudo bash proxy_manage.sh ss-info` to view these settings.

Use menu option **21** or `ss-log` for logs and **27–28** to manage additional ports.

## Deploy Hysteria 2

1. Prepare a domain that resolves to the server. You can reuse the V2Ray domain and valid certificate or let the script obtain a certificate.
2. Choose **6** in the menu or run `sudo bash proxy_manage.sh hy2-install`. Enter the domain, UDP listening port, and connection password. The default `443/UDP` can be used on the same server as V2Ray on `443/TCP`. Leave the password blank to generate one. If you enable Salamander in the wizard, set its password as well.
3. Import the `hysteria2://` link printed after installation. For manual setup, use the same domain (SNI), UDP port, and connection password. If you enabled Salamander, enter the matching Salamander password in the client.

Choose **22** or use `hy2-info` to view settings. Choose **23** or use `hy2-log` for logs. To print the share link again, choose **24** or run `sudo bash proxy_manage.sh hy2-link`.

## Deploy and export SOCKS5

`proxy_manage.sh` runs SOCKS5 as an independent `proxy-socks5.service`. It accepts TCP connections from public clients, requires username and password authentication, and starts at boot after installation.

1. Run `sudo bash proxy_manage.sh` and choose **33** to install SOCKS5, or run `sudo bash proxy_manage.sh socks5-install` directly.
2. Enter a listening port (`1080` by default, range `1–65535`), the public IP address or hostname for the exported link, and the credentials. The default username is `socks5`. Leave the password blank to generate one. If your cloud provider uses a security group, allow inbound TCP traffic on the chosen port.
3. After successful installation, the script prints a `socks5://username:password@host:port#alias` link. Choose **38** or run `sudo bash proxy_manage.sh socks5-export` to print it again.

The alias follows `host-prefix-socks5-port`, for example `proxy-socks5-1080`. The prefix is the first label of a hostname, the first octet of an IPv4 address, or the full IPv6 address. The script percent-encodes the credentials and alias and puts brackets around the IPv6 connection address.

Menu options **34–37** uninstall, start, restart, and stop the service. The corresponding commands are `socks5-uninstall`, `socks5-start`, `socks5-restart`, and `socks5-stop`. The menu shows the service status, which is also available through `sudo bash proxy_manage.sh socks5-status`.

## Manage services and the Clash configuration

Run CLI subcommands with `sudo bash proxy_manage.sh <subcommand>`.

| Proxy | Start / restart / stop | Uninstall |
| --- | --- | --- |
| V2Ray | `v2ray-start` / `v2ray-restart` / `v2ray-stop` | `v2ray-uninstall` |
| Shadowsocks | `ss-start` / `ss-restart` / `ss-stop` | `ss-uninstall` |
| Hysteria 2 | `hy2-start` / `hy2-restart` / `hy2-stop` | `hy2-uninstall` |

The V2Ray and Shadowsocks installers attempt to add their nodes to the Clash configuration. To sync manually, choose **32** or use `update_clash_config`. Options **29–31** list, switch, and clean up configuration versions. If the current configuration is missing, the script initializes it from `clash_template.yml` in the same directory as the script. The active configuration is `/usr/share/nginx/clash/config.yml`.

You can import this YAML as a local file. Once Nginx hosting is ready, the script prints `http://host/clash/config.yml`. It uses the domain entered during V2Ray setup or falls back to the server's public IP address. IPv6 addresses use brackets, as in `http://[2001:db8::10]/clash/config.yml`. Allow `80/TCP` for clients that use this URL. On an existing installation, choose **32** or run `sudo bash proxy_manage.sh update_clash_config` to get the new URL.

When upgrading, you can disable the old Nginx subscription site after switching your clients to the new URL.

See the [architecture reference](ARCHITECTURE.md) for the full menu mapping, deployment flows, and file paths.
