#!/bin/bash
# v2ray安装脚本

RED="\033[31m"      # Error message
GREEN="\033[32m"    # Success message
YELLOW="\033[33m"   # Warning message
BLUE="\033[36m"     # Info message
PLAIN='\033[0m'

# 自定义输出
colorEcho() {
    echo -e "${1}${@:2}${PLAIN}"
}

# 代理的小说网站
SITES=(
	https://www.qidian.com
	https://www.jjwxc.net
	https://fanqienovel.com
	https://www.zongheng.com
	https://read.douban.com
	https://www.wattpad.com
	https://www.royalroad.com
	https://www.gutenberg.org
)

V2RAY_CONFIG_FILE="/etc/v2ray/config.json"
V2RAY_SERVICE_FILE="/etc/systemd/system/v2ray.service"
OS=$(hostnamectl | grep -i system | cut -d: -f2)

# v4 v6 IP
check_v4_v6(){
  v6=$(curl -s6m8 api64.ipify.org -k)
  v4=$(curl -s4m8 api64.ipify.org -k)
}
