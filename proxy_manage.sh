#!/bin/bash
# 管理 V2Ray、Shadowsocks、Hysteria 2、SOCKS5 服务和 Clash 配置

RED="\033[91m"      # Error message
GREEN="\033[92m"    # Success message
YELLOW="\033[93m"   # Warning message
BLUE="\033[94m"     # Info message
PLAIN='\033[0m'

# 伪装网站
SITES=(
    https://www.baidu.com
    https://www.taobao.com
    https://www.jd.com
    https://www.bilibili.com
    https://www.zhihu.com
    https://www.weibo.com
    https://www.qq.com
    https://www.163.com
    https://www.douyin.com
    https://www.toutiao.com
)

V2RAY_CONFIG_FILE="/etc/v2ray/config.json"
V2RAY_SERVICE_FILE="/etc/systemd/system/v2ray.service"
OS=$(hostnamectl | grep -i system | cut -d: -f2)

NGINX_CONF_PATH="/etc/nginx/conf.d/"
XTLS="false"

# 证书自动更新配置
LOG_FILE="/var/log/check_update_cert.log"
CHECK_SCRIPT_PATH="/root/check_update_cert.sh"
CERT_DIRS=("/etc/nginx/ssl" "/etc/v2ray/")
BACKUP_DIR="/root/ssl"
ACME_HOME="/root/.acme.sh"
RELOAD_CMD="(systemctl is-active --quiet nginx && systemctl restart nginx || true) && (systemctl is-active --quiet v2ray && systemctl restart v2ray || true) && (systemctl is-active --quiet hysteria-server && systemctl restart hysteria-server || true)"
EXP_DAYS=30

# clash配置
CLASH_CONFIG_PATH="/usr/share/nginx/clash/config.yml"
CLASH_NGINX_CONFIG="${NGINX_CONF_PATH}clash-subscription.conf"

# shadowsocks配置
SS_VERSION="v1.22.0"
SS_CONFIG_FILE="/etc/shadowsocks/config.json"
SS_SERVICE_FILE="/etc/systemd/system/shadowsocks-rust.service"

# hysteria2配置
HY2_BIN="/usr/bin/hysteria/hysteria"
HY2_CONFIG_FILE="/etc/hysteria/config.yaml"
HY2_SERVICE_FILE="/etc/systemd/system/hysteria-server.service"

# 独立 SOCKS5 服务配置
SOCKS5_SERVICE="proxy-socks5.service"
SOCKS5_SERVICE_FILE="/etc/systemd/system/$SOCKS5_SERVICE"
SOCKS5_USER="proxy-socks5"
SOCKS5_DIR="/etc/proxy-socks5"
SOCKS5_CONFIG_FILE="$SOCKS5_DIR/config.json"
SOCKS5_BIN="/usr/local/bin/proxy-socks5-v2ray"

# 彩色输出
colorEcho() {
    # shellcheck disable=SC2145
    echo -e "${1}${@:2}${PLAIN}"
}

# v4 v6 IP
check_v4_v6(){
  v6=$(curl -s6m8 api64.ipify.org -k)
  v4=$(curl -s4m8 api64.ipify.org -k)
}

# 检查环境
check_env(){
  # 检测IPv4/IPv6的WARP状态（on/plus表示已开启WARP）
  colorEcho $YELLOW "正在检查VPS的IP配置环境, 请稍等..." && sleep 1
  WgcfIPv4Status=$(curl -s4m8 https://www.cloudflare.com/cdn-cgi/trace -k | grep warp | cut -d= -f2)
  WgcfIPv6Status=$(curl -s6m8 https://www.cloudflare.com/cdn-cgi/trace -k | grep warp | cut -d= -f2)
  if [[ $WgcfIPv4Status =~ "on"|"plus" ]] || [[ $WgcfIPv6Status =~ "on"|"plus" ]]; then
    # 如果检测到WARP已开启，则临时关闭WARP服务
    wg-quick down wgcf >/dev/null 2>&1
    systemctl stop warp-go >/dev/null 2>&1
    # 获取真实IP地址
    check_v4_v6
    # 重新启用WARP服务
    wg-quick up wgcf >/dev/null 2>&1
    systemctl start warp-go >/dev/null 2>&1
  else
    # 没有WARP时直接获取IP
    check_v4_v6
    if [[ -z $v4 && -n $v6 ]]; then
        # 纯IPv6环境配置DNS64服务器
        colorEcho $GREEN "检测到为纯IPv6 VPS, 已自动添加DNS64解析服务器"
        echo -e "nameserver 2a01:4f8:c2c:123f::1" > /etc/resolv.conf
        # 使用IPv6地址
        IP=$v6
        # 设置IPv6状态标记
        ipv6Status="on"
    else
        # 使用IPv4地址
        IP=$v4
    fi
  fi
}

# 检查系统
check_system(){
  if [[ $(id -u) -ne "0" ]]; then
    colorEcho $RED "请以root身份执行该脚本"
    exit 1
  fi
  # 包管理器检测
  if ! res=$(which yum 2>/dev/null); then
    if ! res=$(which apt 2>/dev/null); then
      colorEcho $RED "不支持的Linux系统"
      colorEcho $GREEN "只支持的包管理器为apt或yum的Linux系统"
      exit 1
    fi
    # 设置APT相关命令
    PMT="apt"
    CMD_INSTALL="apt install -y "
    CMD_REMOVE="apt remove -y "
    CMD_UPGRADE="apt update -y && apt upgrade -y && apt autoremove -y"
  else
    # 设置YUM相关命令
    PMT="yum"
    CMD_INSTALL="yum install -y "
    CMD_REMOVE="yum remove -y "
    CMD_UPGRADE="yum update -y"
  fi
  # 系统服务管理器检测
  if ! res=$(which systemctl 2>/dev/null); then
    colorEcho $RED "系统版本过低，请升级到最新版本"
    exit 1
  fi
}

# 检查是否需要配置Nginx
config_need_nginx(){
  # wsSettings配置是否为空
  [[ -n $(grep wsSettings $V2RAY_CONFIG_FILE) ]] && echo "yes" || echo "no"
}

# 停止Nginx
stop_nginx(){
  # 检查systemd服务是否存在
  if systemctl list-unit-files | grep -q nginx.service; then
    systemctl stop nginx
  else
    # 如果服务不存在但进程存在，使用nginx命令停止
    if [[ -n $(ps -ef | grep -i nginx | grep -v grep) ]]; then
        nginx -s stop
    fi
  fi
}

# 启动Nginx
start_nginx() {
  local ret=0
  # 检查systemd服务是否存在
  if systemctl list-unit-files | grep -q nginx.service; then
    systemctl start nginx
    ret=$?
  else
    # 如果服务不存在但nginx可执行文件存在
    if which nginx &> /dev/null; then
      nginx
      ret=$?
    else
      colorEcho $RED "Nginx未安装，请先安装！"
      exit 1
    fi
  fi
  # 检查启动是否成功
  if [[ $ret -ne 0 ]]; then
    colorEcho $RED "Nginx启动失败，请检查配置！"
    exit 1
  fi
}

# v2ray状态检检测
v2ray_status(){
  if [[ ! -f /usr/bin/v2ray/v2ray ]]; then
      echo 0
      return
  fi
  if [[ ! -f $V2RAY_CONFIG_FILE ]]; then
      echo 1
      return
  fi
  port=$(jq -r '.inbounds[0].port' $V2RAY_CONFIG_FILE 2>/dev/null)
  if [[ -z $port || $port == "null" ]]; then
    echo 2
    return
  fi
  res=$(ss -nutlp | grep ":${port} " | grep -i v2ray)

  if [[ -z $res ]]; then
      echo 2
      return
  fi
  if [[ $(config_need_nginx) != "yes" ]]; then
      echo 3
  else
    res=$(ss -nutlp | grep -i nginx)
    if [[ -z $res ]]; then
        echo 4
    else
        echo 5
    fi
  fi
}

# v2ray状态结果
v2ray_status_result(){
  res=$(v2ray_status)
  case $res in
      1)
          echo -e ${GREEN}已安装${PLAIN} ${YELLOW}未配置${PLAIN}
          ;;
      2)
          echo -e ${GREEN}已安装${PLAIN} ${RED}未运行${PLAIN}
          ;;
      3)
          echo -e ${GREEN}已安装${PLAIN} ${GREEN}V2ray正在运行${PLAIN}
          ;;
      4)
          echo -e ${GREEN}已安装${PLAIN} ${GREEN}V2ray正在运行${PLAIN}, ${RED}Nginx未运行${PLAIN}
          ;;
      5)
          echo -e ${GREEN}已安装${PLAIN} ${GREEN}V2ray正在运行, Nginx正在运行${PLAIN}
          ;;
      *)
          echo -e ${RED}未安装${PLAIN}
          ;;
  esac
}

# v2ray启动
v2ray_start(){
  res=$(v2ray_status)
  if [[ $res -lt 2 ]]; then
    colorEcho $RED " V2ray未安装，请先安装！"
    return
  fi
  stop_nginx
  start_nginx
  systemctl restart v2ray
  sleep 2
  port=$(jq -r '.inbounds[0].port' $V2RAY_CONFIG_FILE 2>/dev/null)
  res=$(ss -nutlp | grep ":${port} " | grep -i v2ray)
  if [[ $res = "" ]]; then
    colorEcho $RED " v2ray启动失败，请检查日志或查看端口是否被占用！"
  else
    colorEcho $BLUE " v2ray启动成功"
  fi
}

# v2ray停止
v2ray_stop(){
  stop_nginx
  systemctl stop v2ray
  colorEcho $BLUE " V2ray停止成功"
}

# v2ray重启
v2ray_restart(){
  res=$(v2ray_status)
  if [[ $res -lt 2 ]]; then
    colorEcho $RED " V2ray未安装，请先安装！"
    return
  fi
  v2ray_stop
  v2ray_start
}

# v2ray更新
update(){
  res=$(v2ray_status)
  if [[ $res -lt 2 ]]; then
      colorEcho $RED " V2ray未安装，请先安装！"
      return
  fi

  get_version
  RETVAL=$?
  if [[ $RETVAL == 0 ]]; then
    colorEcho $BLUE " V2ray最新版 ${CUR_VER} 已经安装"
  elif [[ $RETVAL == 3 ]]; then
    exit 1
  else
    colorEcho $BLUE " 安装V2Ray ${NEW_VER} ，架构$(v2ray_arch_affix)"
    v2ray_stop
    install_v2ray_binary
    v2ray_start
    colorEcho $GREEN " 最新版V2ray安装成功！"
  fi
}

# v2ray卸载
v2ray_uninstall(){
  res=$(v2ray_status)
  if [[ $res -lt 2 ]]; then
      colorEcho $RED " V2ray未安装，请先安装！"
      return
  fi

  echo ""
  read -p " 确定卸载V2ray？[y/n]：" answer
  if [[ ${answer,,} = "y" ]]; then
    domain=$(grep Host $V2RAY_CONFIG_FILE | cut -d: -f2 | tr -d \",' ')
    if [[ $domain = "" ]]; then
      domain=$(grep serverName $V2RAY_CONFIG_FILE | cut -d: -f2 | tr -d \",' ')
    fi

    v2ray_stop
    systemctl disable v2ray
    rm -rf $V2RAY_SERVICE_FILE
    rm -rf /etc/v2ray
    rm -rf /usr/bin/v2ray

    systemctl disable nginx
    $CMD_REMOVE nginx
    if [[ $PMT = "apt" ]]; then
        $CMD_REMOVE nginx-common
    fi
    rm -rf /etc/nginx/nginx.conf
    if [[ -f /etc/nginx/nginx.conf.bak ]]; then
        mv /etc/nginx/nginx.conf.bak /etc/nginx/nginx.conf
    fi

    if [[ $domain != "" ]]; then
        rm -rf $NGINX_CONF_PATH${domain}.conf
    fi
    [[ -f ~/.acme.sh/acme.sh ]] && ~/.acme.sh/acme.sh --uninstall
    # 移除日志切割配置
    [[ -f /etc/logrotate.d/v2ray ]] && rm -f /etc/logrotate.d/v2ray
    # 移除证书检查定时任务和脚本
    crontab -l 2>/dev/null | grep -v "check_update_cert.sh" | crontab -
    [[ -f "$CHECK_SCRIPT_PATH" ]] && rm -f "$CHECK_SCRIPT_PATH"
    colorEcho $GREEN " V2ray卸载成功"
  fi
}

# v2ray版本号前加v或去除v
normalizeVersion(){
  if [ -n "$1" ]; then
    case $1 in
      v*)
        echo "$1"
        ;;
      *)
        echo "v$1"
        ;;
    esac
  else
    echo ""
  fi
}

# 获取V2ray版本
# 0: 已是最新版本. 1: 有新版本可用. 2: V2Ray未安装. 3: 检查版本失败.
get_version(){
  local VER=""
  # 判断是否已安装V2ray
  if [[ -f /usr/bin/v2ray/v2ray ]]; then
      if /usr/bin/v2ray/v2ray -version >/dev/null 2>&1; then
          # 旧版本获取方式（v4.x）
          VER=$(/usr/bin/v2ray/v2ray -version | awk 'NR==1 {print $2}')
      else
          # 新版本获取方式（v5.x）
          VER="$(/usr/bin/v2ray/v2ray version | awk 'NR==1 {print $2}')"
      fi
  fi

  # 未安装
  if [[ -z $VER ]]; then
    CUR_VER=""
    return 2
  fi

  # 标准化当前版本格式（添加v前缀）
  CUR_VER=$(normalizeVersion "$VER")

  # 通过Github API获取v2ray最新版本
  TAG_URL="https://api.github.com/repos/v2fly/v2ray-core/releases/latest"
  NEW_VER=$(normalizeVersion "$(curl -s "${TAG_URL}" --connect-timeout 10 | tr ',' '\n' | grep 'tag_name' | cut -d\" -f4)")

  # 获取最新版本失败
  if [[ -z $NEW_VER ]]; then
    colorEcho $RED " 检查V2ray版本信息失败，请检查网络"
    return 3
  fi

  if [[ $NEW_VER == "$CUR_VER" ]]; then
    return 0
  fi
  return 1
}

# 检查系统架构（v2ray 下载用）
v2ray_arch_affix(){
    case "$(uname -m)" in
        i686|i386)
            echo '32'
        ;;
        x86_64|amd64)
            echo '64'
        ;;
        *armv7*)
            echo 'arm32-v7a'
            ;;
        armv6*)
            echo 'arm32-v6a'
        ;;
        *armv8*|aarch64)
            echo 'arm64-v8a'
        ;;
        *mips64le*)
            echo 'mips64le'
        ;;
        *mips64*)
            echo 'mips64'
        ;;
        *mipsle*)
            echo 'mipsle'
        ;;
        *mips*)
            echo 'mips'
        ;;
        *s390x*)
            echo 's390x'
        ;;
        ppc64le)
            echo 'ppc64le'
        ;;
        ppc64)
            echo 'ppc64'
        ;;
        *)
            colorEcho $RED " 不支持的CPU架构！"
            exit 1
        ;;
    esac
    return 0
}

# 获取用户输入
get_input(){
  echo " V2ray一键脚本，运行之前请确认如下条件已经具备："
  colorEcho ${YELLOW} "  1. 一个伪装域名"
  colorEcho ${YELLOW} "  2. 伪装域名DNS解析指向当前服务器ip（${IP}）"
  colorEcho ${YELLOW} "  3. 如果/root目录下有 v2ray.pem 和 v2ray.key 证书密钥文件，无需理会条件2"

  echo ""
  read -p " 确认满足按y，按其他退出脚本：" answer
  if [[ ${answer,,} != "y" ]]; then
    exit 0
  fi

  # 伪装域名
  echo ""
  while true; do
      read -p " 请输入伪装域名：" domain
      domain=${domain,,}
      if [[ -z $domain ]]; then
          colorEcho $RED " 伪装域名不能为空，请重新输入！"
      elif [[ ! $domain =~ ^[a-z0-9][a-z0-9.-]*\.[a-z]{2,}$ ]]; then
          colorEcho $RED " 域名格式不合法（仅支持字母数字、点和连字符），请重新输入！"
      else
          break
      fi
  done
  DOMAIN=$domain
  colorEcho ${BLUE}  " 伪装域名(host)：${DOMAIN}"

  # 检测是否存在证书文件
  if [[ -f ~/v2ray.pem && -f ~/v2ray.key ]]; then
    colorEcho ${BLUE}  " 检测到自有证书，将使用其部署"
    CERT_FILE="/etc/v2ray/${DOMAIN}.pem"
    KEY_FILE="/etc/v2ray/${DOMAIN}.key"
  else
    # 解析域名
    response=$(curl -sm8 -A "Mozilla/5.0" https://ipget.net/?ip=${DOMAIN} 2>&1)
    if echo $response | grep -iq html; then
        # 解析IP
        resolve=$(echo $response | grep -oP '<title>\K[0-9]{1,3}(\.[0-9]{1,3}){3}')
        if [[ $resolve != $v4 ]] && [[ $resolve != $v6 ]]; then
            colorEcho ${RED}  " 域名未解析到当前服务器IP("${BLUE}"ipv4:"${RED}"${v4} / "${BLUE}"ipv6:"${RED}"${v6} )"
            exit 1
        else
            colorEcho ${BLUE}  " ${DOMAIN} 解析结果：${resolve}"
            # 证书路径
            KEY_FILE="/etc/v2ray/${DOMAIN}.key"
            CERT_FILE="/etc/v2ray/${DOMAIN}.pem"
        fi
    else
        http_code=$(echo $response | awk '{print $3}')
        if [[ $http_code -ne 200 ]]; then
            colorEcho ${RED}  " 域名解析失败，请添加域名解析记录或等待DNS同步，稍后再试。"
            exit 1
        fi
    fi
  fi

  # v2ray监听端口
  echo ""
  read -p " 请输入v2ray监听端口[强烈建议443，默认443]：" PORT
  [[ -z $PORT ]] && PORT=443
  colorEcho ${BLUE}  " v2ray端口：$PORT"

  # 输入密码
  echo ""
  while true; do
    read -p " 请设置Trojan密码(不输则随机生成): " PASSWORD
    [[ -z $PASSWORD ]] && gen_password
    if [[ $PASSWORD =~ ^[a-zA-Z0-9_-]{1,64}$ ]]; then
      break
    fi
    colorEcho $RED " 密码仅支持字母数字及-_（1-64位），请重新输入！"
  done
  colorEcho $BLUE " Trojan密码：$PASSWORD"

  # 伪装网站
  echo ""
  len=${#SITES[@]}
  ((len--))
  while true; do
    index=$(shuf -i0-${len} -n1)
    PROXY_URL=${SITES[$index]}
    host=$(echo ${PROXY_URL} | cut -d/ -f3)
    # 使用DNS解析获取IP（国内网站可能禁ping）
    ip=$(dig +short ${host} | head -n1)
    if [[ -n $ip ]]; then
        echo "$ip $host" >> /etc/hosts
        break
    fi
  done
  REMOTE_HOST=$(echo ${PROXY_URL} | cut -d/ -f3)
  colorEcho $BLUE " 伪装网站：$PROXY_URL"

  # 是否启用BBR
  # 检查内核版本是否支持BBR
  KERNEL_VER=$(uname -r | awk -F. '{printf "%d.%d", $1, $2}')
  MIN_VER="4.9"
  # BBR从4.9内核开始被引入
  if [ $(echo "$KERNEL_VER >= $MIN_VER" | bc -l) -eq 1 ]; then
      echo ""
      read -p " 是否启用BBR(默认启用)?[y/n]：" NEED_BBR
      [[ -z $NEED_BBR ]] && NEED_BBR=y
      [[ $NEED_BBR = "y" ]] && NEED_BBR=y
      colorEcho $BLUE " 启用BBR：$NEED_BBR"
  else
      colorEcho $RED " 内核版本过低，不支持BBR"
      NEED_BBR=n
  fi
}

# 生成随机密码(16位字母数字)
gen_password(){
  PASSWORD=$(cat /dev/urandom | tr -dc 'a-zA-Z0-9' | fold -w 16 | head -n 1)
}

# 安装Nginx
install_nginx(){
  echo ""
  colorEcho $BLUE " 安装nginx..."
  $CMD_INSTALL nginx
  if [[ $? -ne 0 ]]; then
    colorEcho $RED " nginx安装失败，请检查网络"
    exit 1
  fi
  # 自启动
  systemctl enable nginx
}

# 安装yq (YAML处理器)
install_yq(){
  if which yq &>/dev/null; then
    return
  fi
  colorEcho $BLUE " 安装yq..."
  local arch
  case "$(uname -m)" in
    x86_64|amd64) arch="amd64" ;;
    aarch64|arm64) arch="arm64" ;;
    i686|i386) arch="386" ;;
    *)
      colorEcho $RED " 不支持的系统架构: $(uname -m)"
      return 1
      ;;
  esac
  local yq_url="https://github.com/mikefarah/yq/releases/latest/download/yq_linux_${arch}"
  curl -sSL -o /usr/local/bin/yq "$yq_url"
  if [[ $? -ne 0 ]]; then
    colorEcho $RED " yq下载失败"
    return 1
  fi
  chmod +x /usr/local/bin/yq
  colorEcho $GREEN " yq安装成功"
}

# 安装V2ray二进制
install_v2ray_binary(){
  rm -rf /tmp/v2ray
  mkdir -p /tmp/v2ray
  DOWNLOAD_LINK="https://github.com/v2fly/v2ray-core/releases/download/${NEW_VER}/v2ray-linux-$(v2ray_arch_affix).zip"
  colorEcho $BLUE " 下载V2Ray: ${DOWNLOAD_LINK}"
  curl -sSL -H "Cache-Control: no-cache" -o /tmp/v2ray/v2ray.zip ${DOWNLOAD_LINK}
  if [ $? != 0 ]; then
    colorEcho $RED " 下载V2ray文件失败，请检查服务器网络设置"
    exit 1
  fi

  #（v5.x）版本读取配置文件启动命令
  v2ray_start_config="run -config"
  #（v4.x）版本读取配置文件启动命令
  #v2ray_start_config="-config"
  mkdir -p '/etc/v2ray' '/var/log/v2ray' && \
  unzip /tmp/v2ray/v2ray.zip -d /tmp/v2ray
  mkdir -p /usr/bin/v2ray
  cp /tmp/v2ray/v2ray /usr/bin/v2ray/; cp /tmp/v2ray/geo* /usr/bin/v2ray/;
  chmod +x '/usr/bin/v2ray/v2ray' || {
      colorEcho $RED " v2ray可执行文件安装失败"
      exit 1
  }

  cat >$V2RAY_SERVICE_FILE<<-EOF
[Unit]
Description=V2ray Service
Documentation=https://www.v2fly.org/
After=network.target nss-lookup.target

[Service]
# If the version of systemd is 240 or above, then uncommenting Type=exec and commenting out Type=simple
#Type=exec
Type=simple
# This service runs as root. You may consider to run it as another user for security concerns.
# By uncommenting User=nobody and commenting out User=root, the service will run as user nobody.
# More discussion at https://github.com/v2ray/v2ray-core/issues/1011
User=root
#User=nobody
NoNewPrivileges=true
ExecStart=/usr/bin/v2ray/v2ray $v2ray_start_config /etc/v2ray/config.json
Restart=on-failure

[Install]
WantedBy=multi-user.target
EOF
  # 重新加载使新服务配置生效
  systemctl daemon-reload
  systemctl enable v2ray.service
}

# 启用BBR
install_bbr(){
    if [[ $NEED_BBR != "y" ]]; then
        INSTALL_BBR=false
        return
    fi

    res=$(hostnamectl | grep -i openvz)
    if [[ $res != "" ]]; then
        colorEcho $BLUE " openvz机器，跳过安装"
        INSTALL_BBR=false
        return
    fi

    # 检查是否已经启用
    if sysctl net.ipv4.tcp_congestion_control | grep -q "bbr"; then
        colorEcho $BLUE " BBR模块已启用"
        INSTALL_BBR=false
        return
    fi

    # 启用BBR
    echo "net.core.default_qdisc=fq" >> /etc/sysctl.conf
    echo "net.ipv4.tcp_congestion_control=bbr" >> /etc/sysctl.conf
    sysctl -p
    # 持久化配置
    echo "tcp_bbr" >> /etc/modules-load.d/bbr.conf
    INSTALL_BBR=true

    # 验证
    if sysctl net.ipv4.tcp_congestion_control | grep -q "bbr"; then
        colorEcho $GREEN " BBR模块已启用"
        INSTALL_BBR=false
        return
    fi
}

# 使BBR模块生效,重启系统
bbr_reboot(){
  if [[ $INSTALL_BBR = "true" ]]; then
    echo
    echo " 为使BBR模块生效，系统将在10秒后重启"
    echo
    echo -e " 您可以按 ctrl + c 取消重启，稍后输入 ${RED}reboot${PLAIN} 重启系统"
    sleep 10
    reboot
  fi
}

# 防火墙放行端口
set_firewall(){
  res=$(which firewall-cmd 2>/dev/null)
  if [[ $? -eq 0 ]]; then
    systemctl status firewalld > /dev/null 2>&1
    if [[ $? -eq 0 ]]; then
      firewall-cmd --permanent --add-service=http
      firewall-cmd --permanent --add-service=https
      if [[ $PORT != "443" ]]; then
        firewall-cmd --permanent --add-port=${PORT}/tcp
        firewall-cmd --permanent --add-port=${PORT}/udp
      fi
      firewall-cmd --reload
    else
      iptables -C INPUT -p tcp --dport 80 -j ACCEPT 2>/dev/null || iptables -I INPUT -p tcp --dport 80 -j ACCEPT
      iptables -C INPUT -p tcp --dport 443 -j ACCEPT 2>/dev/null || iptables -I INPUT -p tcp --dport 443 -j ACCEPT
      if [[ $PORT != "443" ]]; then
        iptables -C INPUT -p tcp --dport ${PORT} -j ACCEPT 2>/dev/null || iptables -I INPUT -p tcp --dport ${PORT} -j ACCEPT
        iptables -C INPUT -p udp --dport ${PORT} -j ACCEPT 2>/dev/null || iptables -I INPUT -p udp --dport ${PORT} -j ACCEPT
      fi
    fi
  else
    res=$(which iptables 2>/dev/null)
    if [[ $? -eq 0 ]]; then
      iptables -C INPUT -p tcp --dport 80 -j ACCEPT 2>/dev/null || iptables -I INPUT -p tcp --dport 80 -j ACCEPT
      iptables -C INPUT -p tcp --dport 443 -j ACCEPT 2>/dev/null || iptables -I INPUT -p tcp --dport 443 -j ACCEPT
      if [[ $PORT != "443" ]]; then
        iptables -C INPUT -p tcp --dport ${PORT} -j ACCEPT 2>/dev/null || iptables -I INPUT -p tcp --dport ${PORT} -j ACCEPT
        iptables -C INPUT -p udp --dport ${PORT} -j ACCEPT 2>/dev/null || iptables -I INPUT -p udp --dport ${PORT} -j ACCEPT
      fi
    else
      res=$(which ufw 2>/dev/null)
      if [[ $? -eq 0 ]]; then
        res=$(ufw status | grep -i inactive)
        if [[ $res = "" ]]; then
          ufw allow http/tcp
          ufw allow https/tcp
          if [[ $PORT != "443" ]]; then
            ufw allow ${PORT}/tcp
            ufw allow ${PORT}/udp
          fi
        fi
      fi
    fi
  fi
}

# 检查证书有效期（返回剩余天数）
check_cert_expiry() {
  local cert_file=$1
  if [[ ! -f "$cert_file" ]]; then
    echo 0
    return
  fi
  local expiry_date=$(openssl x509 -enddate -noout -in "$cert_file" 2>/dev/null | cut -d= -f2)
  if [[ -z "$expiry_date" ]]; then
    echo 0
    return
  fi
  local expiry_timestamp=$(date -d "$expiry_date" +%s 2>/dev/null)
  local now_timestamp=$(date +%s)
  local days_left=$(( (expiry_timestamp - now_timestamp) / 86400 ))
  echo $days_left
}

# 检查所有证书的有效期状态
check_cert_status() {
  echo ""
  colorEcho $BLUE " 证书有效期检查"
  echo ""

  local found=0
  for DIR in "${CERT_DIRS[@]}"; do
    if [[ ! -d "$DIR" ]]; then
      continue
    fi
    for CERT_FILE in "$DIR"/*.pem; do
      if [[ ! -e "$CERT_FILE" ]]; then
        continue
      fi
      found=1
      local DOMAIN=$(basename "$CERT_FILE" .pem)
      local days_left=$(check_cert_expiry "$CERT_FILE")

      if [[ $days_left -le 0 ]]; then
        colorEcho $RED " $DOMAIN: 已过期"
      elif [[ $days_left -le $EXP_DAYS ]]; then
        colorEcho $YELLOW " $DOMAIN: 剩余 $days_left 天（即将过期）"
      else
        colorEcho $GREEN " $DOMAIN: 剩余 $days_left 天"
      fi
    done
  done

  if [[ $found -eq 0 ]]; then
    colorEcho $YELLOW " 未找到证书文件"
  fi
  echo ""
}

# 提示输入续期告警收件人，留空时仅记录续期结果
read_cert_alert_email() {
  local email domain_label='[A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?'
  while IFS= read -r -p " 请输入你自己的可收信邮箱，用于接收证书续期失败通知（留空仅记录日志）：" email; do
    if [[ -z $email || $email =~ ^[A-Za-z0-9_][A-Za-z0-9_.+%-]*@$domain_label(\.$domain_label)+$ ]]; then
      printf '%s' "$email"
      return 0
    fi
    colorEcho "$RED" " 邮箱格式无效，请输入你自己的邮箱地址或直接回车" >&2
  done
}

# 配置证书自动更新定时任务，首次生成检查脚本时保存告警收件人
setup_cert_cron() {
  # 确保备份目录存在
  mkdir -p "$BACKUP_DIR"

  # 如果定时检查脚本不存在，则创建
  if [[ ! -f "$CHECK_SCRIPT_PATH" ]]; then
    local admin_email
    admin_email=$(read_cert_alert_email)
    colorEcho $YELLOW " 创建证书检查脚本: $CHECK_SCRIPT_PATH"
    cat > "$CHECK_SCRIPT_PATH" <<CERT_EOF || return 1
#!/bin/bash
# 脚本作用：检查多个证书目录下所有 .pem 证书，快到期自动更新，
# 并将续期失败域名及剩余天数汇总发送单封邮件通知

# 依赖：acme.sh、openssl
# 定时任务：每 3 天执行一次

# ---------- 配置区域 ----------
CERT_DIRS=(${CERT_DIRS[*]})
BACKUP_DIR="$BACKUP_DIR"
ACME_HOME="$ACME_HOME"
RELOAD_CMD="$RELOAD_CMD"
EXP_DAYS=$EXP_DAYS
ADMIN_EMAIL="$admin_email"
# --------------------------------

# 确保备份目录存在
mkdir -p "\$BACKUP_DIR"

# 用于存储续期失败域名和剩余天数
FAILED_DOMAINS=()

# 遍历所有证书目录
for DIR in "\${CERT_DIRS[@]}"; do
    [ -d "\$DIR" ] || continue

    echo "[\`date '+%Y-%m-%d %H:%M:%S'\`] 开始检查目录：\$DIR"

    # 遍历目录下所有 .pem 文件
    for CERT_FILE in "\$DIR"/*.pem; do
        [ -e "\$CERT_FILE" ] || continue
        DOMAIN=\$(basename "\$CERT_FILE" .pem)

        # 获取剩余天数
        DAYS_LEFT=\$(openssl x509 -enddate -noout -in "\$CERT_FILE" | cut -d= -f2 | xargs -I{} date -d {} +%s)
        NOW=\$(date +%s)
        DAYS_LEFT=\$(( (DAYS_LEFT - NOW) / 86400 ))

        echo "[\`date '+%Y-%m-%d %H:%M:%S'\`] \$DOMAIN 剩余有效天数: \$DAYS_LEFT"

        if [ "\$DAYS_LEFT" -le "\$EXP_DAYS" ]; then
            echo "[\`date '+%Y-%m-%d %H:%M:%S'\`] \$DOMAIN 证书快到期，开始更新..."

            "\$ACME_HOME/acme.sh" --renew -d "\$DOMAIN" --home "\$ACME_HOME" --ecc --install-cert \
                --key-file "\$DIR/\$DOMAIN.key" \
                --fullchain-file "\$DIR/\$DOMAIN.pem" \
                --reloadcmd "cp -f \$DIR/\$DOMAIN.key \$BACKUP_DIR && cp -f \$DIR/\$DOMAIN.pem \$BACKUP_DIR && \$RELOAD_CMD"

            if [ \$? -ne 0 ]; then
                echo "[\`date '+%Y-%m-%d %H:%M:%S'\`] \$DOMAIN 续期失败"
                FAILED_DOMAINS+=("\$DOMAIN (剩余天数: \$DAYS_LEFT)")
            else
                echo "[\`date '+%Y-%m-%d %H:%M:%S'\`] \$DOMAIN 证书更新完成"
            fi
        else
            echo "[\`date '+%Y-%m-%d %H:%M:%S'\`] \$DOMAIN 证书仍有效，无需更新"
        fi
    done
done

# 配置了收件人时，汇总发送续期失败通知
if [ \${#FAILED_DOMAINS[@]} -gt 0 ] && [ -n "\$ADMIN_EMAIL" ]; then
    MAIL_SUBJECT="SSL 证书续期失败通知"
    MAIL_BODY="以下域名的 SSL 证书续期失败，请尽快处理：\n\n"
    for D in "\${FAILED_DOMAINS[@]}"; do
        MAIL_BODY+="\$D\n"
    done
    if printf 'Subject: %s\n\n%b\n' "\$MAIL_SUBJECT" "\$MAIL_BODY" | sendmail "\$ADMIN_EMAIL"; then
        echo "[\`date '+%Y-%m-%d %H:%M:%S'\`] 已将续期失败通知交给邮件服务"
    else
        echo "[\`date '+%Y-%m-%d %H:%M:%S'\`] 续期失败通知邮件发送失败"
    fi
fi
CERT_EOF
    chmod +x "$CHECK_SCRIPT_PATH" || return 1
    colorEcho $GREEN " 证书检查脚本创建完成"
  else
    colorEcho $GREEN " 证书检查脚本已存在: $CHECK_SCRIPT_PATH"
  fi

  # 检查并添加定时任务
  if crontab -l 2>/dev/null | grep -q "check_update_cert.sh"; then
    colorEcho $GREEN " 定时任务已配置"
    return
  fi

  (crontab -l 2>/dev/null; echo "0 3 */3 * * $CHECK_SCRIPT_PATH >> $LOG_FILE 2>&1") | crontab -
  colorEcho $GREEN " 已配置证书检查定时任务（每3天凌晨3点执行）"
}

# 自动化申请和安装 SSL/TLS 证书（Let's Encrypt）
get_cert() {
  mkdir -p /etc/v2ray

  # 检查证书是否已存在且有效
  if [[ -f "$CERT_FILE" && -f "$KEY_FILE" ]]; then
    local days_left=$(check_cert_expiry "$CERT_FILE")
    colorEcho $BLUE " 证书已存在，剩余有效期：$days_left 天"

    if [[ $days_left -gt $EXP_DAYS ]]; then
      colorEcho $GREEN " 证书有效期充足，跳过申请"
      return 0
    else
      colorEcho $YELLOW " 证书即将过期，开始更新..."
    fi
  fi

  # 证书不存在或需要更新，开始申请流程
  stop_nginx 2>/dev/null
  res=$(ss -ntlp | grep -E ':80 |:443 ')
  if [[  $res != "" ]]; then
    colorEcho ${RED}  " 其他进程占用了80或443端口，请先关闭再运行脚本"
    echo " 端口占用信息如下："
    echo ${res}
    exit 1
  fi

  # 安装依赖工具
  $CMD_INSTALL socat openssl
  if [[ $PMT = "yum" ]]; then
    $CMD_INSTALL cronie
    systemctl start crond
    systemctl enable crond
  else
    $CMD_INSTALL cron
    systemctl start cron
    systemctl enable cron
  fi
  # 安装acme.sh客户端
  # 设置默认邮箱和证书颁发机构（Let's Encrypt）
  # 启用自动升级
  curl -sL https://get.acme.sh | sh -s ${ADMIN_EMAIL:+email="$ADMIN_EMAIL"}
  # shellcheck disable=SC1090
  source ~/.bashrc
  ~/.acme.sh/acme.sh  --upgrade  --auto-upgrade
  ~/.acme.sh/acme.sh --set-default-ca --server letsencrypt

  local pre_hook="systemctl is-active --quiet nginx && systemctl stop nginx || true"
  local post_hook="systemctl list-unit-files | grep -q nginx.service && systemctl restart nginx || true"
  if [[ $ipv6Status = "on" ]]; then
    # 申请IPv6证书
    ~/.acme.sh/acme.sh   --issue -d $DOMAIN --keylength ec-256 --pre-hook "$pre_hook" --post-hook "$post_hook"  --standalone --listen-v6 --insecure
  else
    ~/.acme.sh/acme.sh   --issue -d $DOMAIN --keylength ec-256 --pre-hook "$pre_hook" --post-hook "$post_hook"  --standalone --insecure
  fi

  if [[ ! -f ~/.acme.sh/${DOMAIN}_ecc/ca.cer ]]; then
    colorEcho $RED " 证书申请失败"
    exit 1
  fi
  ~/.acme.sh/acme.sh  --install-cert -d $DOMAIN --ecc \
              --key-file       $KEY_FILE  \
              --fullchain-file $CERT_FILE \
              --reloadcmd     "$RELOAD_CMD"
  if [[ ! (-f $CERT_FILE && -f $KEY_FILE) ]]; then
      colorEcho $RED " 获取证书失败"
      exit 1
  fi
  colorEcho $GREEN " 证书申请成功"

  # 配置证书自动更新定时任务
  setup_cert_cron
}

# 配置Nginx
config_nginx(){
  # 创建SSL目录
  if [[ ! -d /etc/nginx/ssl ]]; then
    mkdir -p /etc/nginx/ssl
  fi
  # 备份Nginx配置文件
  if [[ ! -f /etc/nginx/nginx.conf.bak ]]; then
      mv /etc/nginx/nginx.conf /etc/nginx/nginx.conf.bak
  fi
  res=$(id nginx 2>/dev/null)
  if [[ $? -ne 0 ]]; then
    user="www-data"
  else
    user="nginx"
  fi
  # 配置Nginx
  cat > /etc/nginx/nginx.conf <<EOF
user $user;
worker_processes auto;
error_log /var/log/nginx/error.log;
pid /run/nginx.pid;

# Load dynamic modules. See /usr/share/doc/nginx/README.dynamic.
include /usr/share/nginx/modules/*.conf;

events {
    worker_connections 1024;
}

http {
    log_format  main  '\$remote_addr - \$remote_user [\$time_local] "\$request" '
                      '\$status \$body_bytes_sent "\$http_referer" '
                      '"\$http_user_agent" "\$http_x_forwarded_for"';
    log_format json escape=json
    '{'
        '"time_local": "$time_iso8601",'
        '"remote_addr": "$remote_addr",'
        '"request": "$request",'
        '"status": "$status",'
        '"body_bytes_sent": "$body_bytes_sent",'
        '"request_time": "$request_time",'
        '"http_referer": "$http_referer",'
        '"http_user_agent": "$http_user_agent",'
        '"http_x_forwarded_for": "$http_x_forwarded_for",'
        '"host": "$host",'
        '"upstream_addr": "$upstream_addr",'
        '"upstream_status": "$upstream_status",'
        '"upstream_response_time": "$upstream_response_time"'
    '}';

    access_log  /var/log/nginx/access.log  json;
    server_tokens off;

    sendfile            on;
    tcp_nopush          on;
    tcp_nodelay         on;
    keepalive_timeout   65;
    types_hash_max_size 2048;
    gzip                on;

    include             /etc/nginx/mime.types;
    default_type        application/octet-stream;

    # Load modular configuration files from the /etc/nginx/conf.d directory.
    # See http://nginx.org/en/docs/ngx_core_module.html#include
    # for more information.
    include /etc/nginx/conf.d/*.conf;
}
EOF

  mkdir -p $NGINX_CONF_PATH
  # Trojan
  cat > $NGINX_CONF_PATH${DOMAIN}.conf <<EOF
server {
    listen 80;
    listen [::]:80;
    listen 81;

    server_name ${DOMAIN};
    access_log  /var/log/nginx/v2ray-access.log json;
    error_log /var/log/nginx/v2ray-error.log;

    root /usr/share/nginx/html;
    location / {
        proxy_http_version 1.1;
        proxy_set_header Host ${REMOTE_HOST};
        proxy_set_header X-Real-IP \$remote_addr;
        proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto \$scheme;

        proxy_ssl_server_name on;
        proxy_pass ${PROXY_URL};
        proxy_set_header Accept-Encoding '';

        sub_filter "${REMOTE_HOST}" "${DOMAIN}";
        sub_filter_once off;
        sub_filter_types text/css application/javascript;
    }
}
EOF
    #cp /etc/v2ray/${DOMAIN}.pem /etc/nginx/ssl/${DOMAIN}.pem
    #cp /etc/v2ray/${DOMAIN}.key /etc/nginx/ssl/${DOMAIN}.key
}

# 修改安全策略
set_selinux(){
    # enforcing: 强制模式（拦截违规操作并记录日志）
    # permissive: 宽容模式（仅记录违规操作不拦截）
    if [[ -s /etc/selinux/config ]] && grep 'SELINUX=enforcing' /etc/selinux/config; then
        sed -i 's/SELINUX=enforcing/SELINUX=permissive/g' /etc/selinux/config
        setenforce 0
    fi
}

# Trojan + XTLS (新版v2ray移除了XTLS)
# 可以安装 v4.32.1版本支持
trojanXTLSConfig(){
    cat > $V2RAY_CONFIG_FILE <<-EOF
{
  "log": {
    "access": "/var/log/v2ray/access.log",
    "error": "/var/log/v2ray/error.log"
  },
  "inbounds": [{
    "port": $PORT,
    "protocol": "trojan",
    "settings": {
      "clients": [
        {
          "password": "$PASSWORD",
          "flow": "$FLOW"
        }
      ],
      "fallbacks": [
          {
              "alpn": "http/1.1",
              "dest": 80
          },
          {
              "alpn": "h2",
              "dest": 81
          }
      ]
    },
    "streamSettings": {
        "network": "tcp",
        "security": "xtls",
        "xtlsSettings": {
            "serverName": "$DOMAIN",
            "alpn": ["http/1.1", "h2"],
            "certificates": [
                {
                    "certificateFile": "$CERT_FILE",
                    "keyFile": "$KEY_FILE"
                }
            ]
        }
    }
  }],
  "outbounds": [{
    "protocol": "freedom",
    "settings": {}
  },{
    "protocol": "blackhole",
    "settings": {},
    "tag": "blocked"
  }]
}
EOF
}

# Trojan + TLS
trojanConfig(){
    cat > $V2RAY_CONFIG_FILE <<-EOF
{
  "log": {
    "access": "/var/log/v2ray/access.log",
    "error": "/var/log/v2ray/error.log",
    "loglevel": "warning"
  },
  "inbounds": [{
    "port": $PORT,
    "protocol": "trojan",
    "settings": {
      "clients": [
        {
          "password": "$PASSWORD"
        }
      ],
      "fallbacks": [
        {
              "alpn": "http/1.1",
              "dest": 80
          },
          {
              "alpn": "h2",
              "dest": 81
          }
      ]
    },
    "streamSettings": {
        "network": "tcp",
        "security": "tls",
        "tlsSettings": {
            "serverName": "$DOMAIN",
            "alpn": ["http/1.1", "h2"],
            "certificates": [
                {
                    "certificateFile": "$CERT_FILE",
                    "keyFile": "$KEY_FILE"
                }
            ]
        }
    }
  }],
  "outbounds": [{
    "protocol": "freedom",
    "settings": {}
  },{
    "protocol": "blackhole",
    "settings": {},
    "tag": "blocked"
  }]
}
EOF
}

# 为单个端口开放防火墙
open_port_firewall(){
  local port=$1
  res=$(which firewall-cmd 2>/dev/null)
  if [[ $? -eq 0 ]]; then
    systemctl status firewalld > /dev/null 2>&1
    if [[ $? -eq 0 ]]; then
      firewall-cmd --permanent --add-port=${port}/tcp
      firewall-cmd --permanent --add-port=${port}/udp
      firewall-cmd --reload
    else
      iptables -I INPUT -p tcp --dport ${port} -j ACCEPT
      iptables -I INPUT -p udp --dport ${port} -j ACCEPT
    fi
  else
    res=$(which iptables 2>/dev/null)
    if [[ $? -eq 0 ]]; then
      iptables -I INPUT -p tcp --dport ${port} -j ACCEPT
      iptables -I INPUT -p udp --dport ${port} -j ACCEPT
    else
      res=$(which ufw 2>/dev/null)
      if [[ $? -eq 0 ]]; then
        if [[ -z $(ufw status | grep -i inactive) ]]; then
          ufw allow ${port}/tcp
          ufw allow ${port}/udp
        fi
      fi
    fi
  fi
}

# 关闭防火墙端口
close_port_firewall(){
  local port=$1
  res=$(which firewall-cmd 2>/dev/null)
  if [[ $? -eq 0 ]]; then
    systemctl status firewalld > /dev/null 2>&1
    if [[ $? -eq 0 ]]; then
      firewall-cmd --permanent --remove-port=${port}/tcp
      firewall-cmd --permanent --remove-port=${port}/udp
      firewall-cmd --reload
    else
      iptables -D INPUT -p tcp --dport ${port} -j ACCEPT 2>/dev/null
      iptables -D INPUT -p udp --dport ${port} -j ACCEPT 2>/dev/null
    fi
  else
    res=$(which iptables 2>/dev/null)
    if [[ $? -eq 0 ]]; then
      iptables -D INPUT -p tcp --dport ${port} -j ACCEPT 2>/dev/null
      iptables -D INPUT -p udp --dport ${port} -j ACCEPT 2>/dev/null
    else
      res=$(which ufw 2>/dev/null)
      if [[ $? -eq 0 ]]; then
        if [[ -z $(ufw status | grep -i inactive) ]]; then
          ufw delete allow ${port}/tcp
          ufw delete allow ${port}/udp
        fi
      fi
    fi
  fi
}

# 配置V2ray
config_v2ray(){
  mkdir -p /etc/v2ray
  if [[ $XTLS = "true" ]]; then
      trojanXTLSConfig
  else
      trojanConfig
  fi
  return 0
}

# 安装软件
install_pkg(){
    for pkg in "$@"; do
        if [[ $PMT = "yum" ]]; then
            # 精确匹配包名
            if ! yum list installed "$pkg" &>/dev/null; then
                if ! $CMD_INSTALL "$pkg"; then
                    colorEcho $RED " 安装 $pkg 失败！"
                    exit 1
                fi
            fi
        elif [[ $PMT = "apt" ]]; then
            # 使用dpkg-query精确查询
            if ! dpkg-query -W -f='${Status}' "$pkg" 2>/dev/null | grep -q "ok installed"; then
                if ! $CMD_INSTALL "$pkg"; then
                    colorEcho $RED " 安装 $pkg 失败！"
                    exit 1
                fi
            fi
        else
            colorEcho $RED " 不支持的包管理器"
            exit 1
        fi
    done
}

# 安装
v2ray_install(){
  get_input
  # 清除包管理器缓存
  $PMT clean all
  # 更新软件源
  $CMD_UPGRADE
  # 安装必要软件
  install_pkg wget vim unzip tar gcc openssl logrotate net-tools bind-utils jq
  # 安装DNS解析工具（dig命令）
  if [[ $PMT = "apt" ]]; then
    install_pkg libssl-dev g++
  fi
  res=$(which unzip 2>/dev/null)
  if [[ $? -ne 0 ]]; then
    colorEcho $RED " unzip安装失败，请检查网络"
    exit 1
  fi

  # 安装Nginx
  install_nginx
  # 防火墙放行端口
  set_firewall
  # 获取证书
  get_cert
  # 配置Nginx
  config_nginx

  colorEcho $BLUE " 安装V2ray..."
  get_version
  RETVAL=$?
  if [[ $RETVAL == 0 ]]; then
      colorEcho $BLUE " V2ray最新版 ${CUR_VER} 已经安装"
  elif [[ $RETVAL == 3 ]]; then
      exit 1
  else
      colorEcho $BLUE " 安装V2Ray ${NEW_VER} ，架构$(v2ray_arch_affix)"
      install_v2ray_binary
  fi

  # 配置V2ray
  config_v2ray

  # 修改安全策略
  set_selinux
  # 安装BBR
  install_bbr

  # 启动V2ray
  v2ray_start
  # 打印配置
  showConfig
  # 更新Clash配置
  update_clash_config
  # 日志切割
  set_logrotate

  # 重启系统
  bbr_reboot
}

# 日志切割配置(保留七天日志)
set_logrotate(){
  cat > /etc/logrotate.d/v2ray <<EOF
/var/log/v2ray/*.log
{
    nocompress
    daily
    rotate 7
    copytruncate
    create
    ifempty
    dateext
    missingok
    notifempty
    noolddir
}
EOF
  chmod 644 /etc/logrotate.d/v2ray
}

# 配置文件信息
get_config_file_info(){
  protocol="Trojan"
  network=$(jq -r '.inbounds[0].streamSettings.network' $V2RAY_CONFIG_FILE)
  security=$(jq -r '.inbounds[0].streamSettings.security' $V2RAY_CONFIG_FILE)
  domain=$(jq -r '.inbounds[0].streamSettings | (.xtlsSettings // .tlsSettings).serverName' $V2RAY_CONFIG_FILE)

  if [[ $security = "xtls" ]]; then
      encryption="none"
      flow=$(jq -r '.inbounds[0].settings.clients[0].flow // "none"' $V2RAY_CONFIG_FILE)
  fi
}

# 输出Trojan配置信息
output_trojan(){
    echo -e "   ${BLUE}IP/域名(address): ${PLAIN} ${RED}${domain}${PLAIN}"
    echo -e "   ${BLUE}传输协议(network)：${PLAIN} ${RED}${network}${PLAIN}"
    if [[ $security = "xtls" ]]; then
        echo -e "   ${BLUE}流控(flow)：${PLAIN}${RED}${flow}${PLAIN}"
        echo -e "   ${BLUE}加密(encryption)：${PLAIN} ${RED}${encryption}${PLAIN}"
        echo -e "   ${BLUE}底层安全传输(tls)：${PLAIN}${RED}XTLS${PLAIN}"
    else
        echo -e "   ${BLUE}底层安全传输(tls)：${PLAIN}${RED}TLS${PLAIN}"
    fi

    # 遍历所有端口和密码
    local count=$(jq '.inbounds | length' $V2RAY_CONFIG_FILE)
    local index=0
    while [[ $index -lt $count ]]; do
        local p=$(jq -r ".inbounds[$index].port" $V2RAY_CONFIG_FILE)
        local pw=$(jq -r ".inbounds[$index].settings.clients[0].password" $V2RAY_CONFIG_FILE)
        if [[ $count -eq 1 ]]; then
            echo -e "   ${BLUE}端口(port)：${PLAIN}${RED}${p}${PLAIN}"
            echo -e "   ${BLUE}密码(password)：${PLAIN}${RED}${pw}${PLAIN}"
        else
            echo -e "   ${BLUE}端口${index} (port)：${PLAIN}${RED}${p}${PLAIN}   ${BLUE}密码：${PLAIN}${RED}${pw}${PLAIN}"
        fi
        ((index++))
    done
}

# 展示v2ray配置
showConfig(){
  res=$(v2ray_status)
  if [[ $res -lt 2 ]]; then
    colorEcho $RED " V2ray未安装，请先安装！"
    return
  fi
  echo ""
  echo -n -e " ${BLUE}V2ray运行状态：${PLAIN}"
  v2ray_status_result
  echo -e " ${BLUE}V2ray配置文件: ${PLAIN} ${RED}${V2RAY_CONFIG_FILE}${PLAIN}"
  colorEcho $BLUE " V2ray配置信息："
  get_config_file_info

  echo -e "   ${BLUE}协议: ${PLAIN} ${RED}${protocol}${PLAIN}"
  output_trojan
}

# 查看日志
showLog(){
  res=$(v2ray_status)
  if [[ $res -lt 2 ]]; then
    colorEcho $RED " V2ray未安装，请先安装！"
    return
  fi
  journalctl -xen -u v2ray --no-pager
}

# 写入订阅托管位置，复用同域名的 V2Ray 站点并在重载失败时恢复配置
configure_clash_nginx() (
  local host=$1 target=$CLASH_NGINX_CONFIG site_config location ipv6_listen= work_dir
  local managed_comment='# 由代理管理脚本生成的 Clash 订阅站点'
  command -v nginx >/dev/null && [[ -d $NGINX_CONF_PATH ]] || return 1
  site_config="${NGINX_CONF_PATH}${host}.conf"
  location="    location /clash/ { alias ${CLASH_CONFIG_PATH%/*}/; }"
  if [[ -f $site_config ]] && grep -Fxq "    server_name $host;" "$site_config"; then
    target=$site_config
  elif [[ -f $target ]] && ! grep -Fxq "$managed_comment" "$target"; then
    return 1
  fi

  work_dir=$(mktemp -d "${NGINX_CONF_PATH}.clash-subscription.XXXXXXXX") || return 1
  # 退出时清理待写入文件和配置备份
  trap 'rm -f -- "$work_dir/config" "$work_dir/previous"; rmdir -- "$work_dir"' EXIT
  if [[ -f $target ]]; then
    cp -p -- "$target" "$work_dir/previous" || return 1
    cp -p -- "$target" "$work_dir/config" || return 1
  fi

  if [[ $target == "$site_config" ]]; then
    if ! grep -Eq '^[[:space:]]*location[[:space:]]+(\^~[[:space:]]+)?/clash/[[:space:]]*\{' "$target"; then
      awk -v server="    server_name $host;" -v location="$location" '
        { print }
        !inserted && $0 == server { print location; inserted = 1 }
      ' "$target" > "$work_dir/config" || return 1
    fi
  else
    if [[ $host == \[*\] ]] || { [[ -r /proc/net/if_inet6 ]] && IFS= read -r < /proc/net/if_inet6; }; then
      ipv6_listen="    listen [::]:80;"
    fi
    cat > "$work_dir/config" <<EOF || return 1
$managed_comment
server {
    listen 80;
$ipv6_listen
    server_name $host;
    root ${CLASH_CONFIG_PATH%/*};
    location / { index index.html; }
$location
}
EOF
  fi

  if cmp -s -- "$work_dir/config" "$target"; then
    systemctl is-active --quiet nginx
    return
  fi
  mv -f -- "$work_dir/config" "$target" || return 1
  if nginx -t && systemctl reload nginx; then
    return 0
  fi
  if [[ -f $work_dir/previous ]]; then
    mv -f -- "$work_dir/previous" "$target"
  else
    rm -f -- "$target"
  fi
  return 1
)

# 更新 Clash 节点并用已配置的域名或服务器 IP 发布订阅地址
update_clash_config(){
  local clash_dir=${CLASH_CONFIG_PATH%/*}
  # 若Clash配置文件不存在，则从同目录模板初始化
  if [[ ! -f $CLASH_CONFIG_PATH ]]; then
    local template_file
    template_file="$(dirname "$0")/clash_template.yml"
    if [[ ! -f $template_file ]]; then
      colorEcho $RED " Clash配置文件不存在，且找不到模板文件: $template_file，跳过Clash配置更新"
      return
    fi
    mkdir -p "$clash_dir"
    cp "$template_file" "$CLASH_CONFIG_PATH"
    colorEcho $YELLOW " Clash配置文件不存在，已从模板初始化: $CLASH_CONFIG_PATH"
  fi

  # 今天的版本化文件（存在则覆盖）
  local today_versioned="$clash_dir/config_$(date +%Y%m%d%H%M%S).yml"

  # 如果当前config.yml不是符号链接，先转换为版本化管理
  if [[ ! -L "$CLASH_CONFIG_PATH" ]]; then
    mv "$CLASH_CONFIG_PATH" "$today_versioned"
    ln -sf "$today_versioned" "$CLASH_CONFIG_PATH"
  else
    local base_file
    base_file=$(readlink -f "$CLASH_CONFIG_PATH")
    cp "$base_file" "$today_versioned"
  fi

  # 确保yq可用
  install_yq
  if [[ $? -ne 0 ]]; then
    colorEcho $RED " yq未安装，跳过Clash配置更新"
    return
  fi

  local added_count=0 domain= clash_host host_ip=${IP:-${v4:-${v6:-}}}

  # ---- V2Ray 部分：同步 Trojan inbound ----
  if [[ -f $V2RAY_CONFIG_FILE ]]; then
    domain=$(jq -r '.inbounds[0].streamSettings | (.tlsSettings // .xtlsSettings).serverName // empty' "$V2RAY_CONFIG_FILE" 2>/dev/null)
    if [[ -n $domain ]]; then
      # 生成名称前缀(sni第一部分)
      local sni_prefix
      sni_prefix=$(echo "$domain" | cut -d. -f1)

      # 遍历所有Trojan inbound
      local index=0
      while [[ $index -lt $(jq '.inbounds | length' $V2RAY_CONFIG_FILE) ]]; do
        local protocol
        protocol=$(jq -r ".inbounds[$index].protocol" $V2RAY_CONFIG_FILE)
        if [[ $protocol != "trojan" ]]; then
          ((index++))
          continue
        fi

        local port password sni name
        port=$(jq -r ".inbounds[$index].port" $V2RAY_CONFIG_FILE)
        password=$(jq -r ".inbounds[$index].settings.clients[0].password" $V2RAY_CONFIG_FILE)
        sni=$(jq -r ".inbounds[$index].streamSettings | (.tlsSettings // .xtlsSettings).serverName" $V2RAY_CONFIG_FILE)

        # 生成代理名称
        name="${sni_prefix}-trojan-${port}"

        # 检查代理是否已存在
        local existing
        existing=$(yq e ".proxies[] | select(.name == \"$name\") | .name" "$CLASH_CONFIG_PATH" 2>/dev/null)
        if [[ -n $existing ]]; then
          colorEcho $YELLOW " 代理 $name 已在Clash配置中存在，跳过"
          ((index++))
          continue
        fi

        # 将新代理写入临时YAML文件
        cat > /tmp/clash_proxy.yml <<EOF
- name: "$name"
  type: trojan
  server: $domain
  port: $port
  password: "$password"
  sni: $sni
  alpn:
    - h2
    - http/1.1
EOF

        # 追加代理条目
        yq e '.proxies += load("/tmp/clash_proxy.yml")' -i "$today_versioned"
        rm -f /tmp/clash_proxy.yml

        # 追加到各个代理组
        local group
        for group in "自动选择快速节点" "PROXY" "GlobalMedia" "HKMTMedia"; do
          GROUP_NAME="$group" PROXY_NAME="$name" \
          yq e '(.proxy-groups[] | select(.name == strenv(GROUP_NAME)).proxies) += [strenv(PROXY_NAME)]' -i "$today_versioned"
        done
        # 为代理组中的新代理名添加双引号(保持与已有配置一致的格式)
        sed -i "s/    - ${name}$/    - \"${name}\"/g" "$today_versioned"

        colorEcho $GREEN " 已将代理 $name 加入Clash配置"
        ((added_count++))
        ((index++))
      done
    fi
  fi

  # ---- Shadowsocks 部分：同步 ss 端口 ----
  if [[ -f $SS_CONFIG_FILE ]]; then
    local ss_index=0
    local ss_server_count
    ss_server_count=$(jq '.servers | length' $SS_CONFIG_FILE)
    while [[ $ss_index -lt $ss_server_count ]]; do
      local ss_port ss_password ss_method ss_name
      ss_port=$(jq -r ".servers[$ss_index].server_port" $SS_CONFIG_FILE)
      ss_password=$(jq -r ".servers[$ss_index].password" $SS_CONFIG_FILE)
      ss_method=$(jq -r ".servers[$ss_index].method" $SS_CONFIG_FILE)

      # 生成代理名称
      ss_name="ss-${ss_port}"

      # 检查代理是否已存在
      local existing
      existing=$(yq e ".proxies[] | select(.name == \"$ss_name\") | .name" "$CLASH_CONFIG_PATH" 2>/dev/null)
      if [[ -n $existing ]]; then
        colorEcho $YELLOW " 代理 $ss_name 已在Clash配置中存在，跳过"
        ((ss_index++))
        continue
      fi

      # 将新代理写入临时YAML文件
      cat > /tmp/clash_proxy.yml <<EOF
- name: "$ss_name"
  type: ss
  server: $host_ip
  port: $ss_port
  cipher: $ss_method
  password: "$ss_password"
EOF

      # 追加代理条目
      yq e '.proxies += load("/tmp/clash_proxy.yml")' -i "$today_versioned"
      rm -f /tmp/clash_proxy.yml

      # 追加到各个代理组
      local group
      for group in "自动选择快速节点" "PROXY" "GlobalMedia" "HKMTMedia"; do
        GROUP_NAME="$group" PROXY_NAME="$ss_name" \
        yq e '(.proxy-groups[] | select(.name == strenv(GROUP_NAME)).proxies) += [strenv(PROXY_NAME)]' -i "$today_versioned"
      done
      # 为代理组中的新代理名添加双引号(保持与已有配置一致的格式)
      sed -i "s/    - ${ss_name}$/    - \"${ss_name}\"/g" "$today_versioned"

      colorEcho $GREEN " 已将代理 $ss_name 加入Clash配置"
      ((added_count++))
      ((ss_index++))
    done
  fi

  # 更新符号链接指向今天的版本
  if [[ $added_count -gt 0 ]]; then
    if [[ ! -L "$CLASH_CONFIG_PATH" ]]; then
      rm -f "$CLASH_CONFIG_PATH"
    fi
    ln -sf "$today_versioned" "$CLASH_CONFIG_PATH"
    colorEcho $GREEN " Clash配置更新完成，共添加 $added_count 个代理"
  fi

  if ! clash_host=$(normalize_uri_host "$domain") && ! clash_host=$(normalize_uri_host "$host_ip"); then
    colorEcho $YELLOW " 未获取到 Clash 订阅域名或服务器 IP，配置文件：$CLASH_CONFIG_PATH"
  elif configure_clash_nginx "$clash_host"; then
    colorEcho $BLUE " Clash订阅地址: http://$clash_host/clash/config.yml"
  else
    colorEcho $YELLOW " Nginx 托管未就绪，Clash 配置文件：$CLASH_CONFIG_PATH"
  fi
}

# 查看版本文件（选项 13）
list_clash_versions(){
  if [[ ! -f $CLASH_CONFIG_PATH ]]; then
    colorEcho $RED " Clash配置文件不存在"
    return
  fi

  local clash_dir="/usr/share/nginx/clash"
  local current
  current=$(readlink -f "$CLASH_CONFIG_PATH" 2>/dev/null)

  echo ""
  colorEcho $BLUE " Clash版本文件列表："
  echo ""

  local files
  files=$(ls -t "$clash_dir"/config_*.yml 2>/dev/null)
  if [[ -z $files ]]; then
    colorEcho $YELLOW " 暂无版本文件"
    return
  fi

  local index=1
  local fname size mtime marker
  for f in $files; do
    fname=$(basename "$f")
    size=$(du -h "$f" | cut -f1)
    mtime=$(stat -c %y "$f" 2>/dev/null | cut -d. -f1)
    marker=""
    if [[ "$(readlink -f "$f")" == "$current" ]]; then
      marker=" <<< 当前"
      colorEcho $GREEN "  $index. $fname  $size  $mtime$marker"
    else
      echo "  $index. $fname  $size  $mtime"
    fi
    ((index++))
  done
  echo ""
}

# 切换当前版本（选项 14）
switch_clash_version(){
  if [[ ! -f $CLASH_CONFIG_PATH ]]; then
    colorEcho $RED " Clash配置文件不存在"
    return
  fi

  list_clash_versions

  local clash_dir="/usr/share/nginx/clash"
  local files
  files=($(ls -t "$clash_dir"/config_*.yml 2>/dev/null))
  if [[ ${#files[@]} -eq 0 ]]; then
    return
  fi

  read -p " 请选择版本序号 [1-${#files[@]}]：" choice
  if [[ -z $choice || ! $choice =~ ^[0-9]+$ || $choice -lt 1 || $choice -gt ${#files[@]} ]]; then
    colorEcho $RED " 无效的序号"
    return
  fi

  local target="${files[$((choice - 1))]}"
  ln -sf "$target" "$CLASH_CONFIG_PATH"
  systemctl reload nginx
  colorEcho $GREEN " 已切换到 $(basename "$target")"
}

# 清理旧版本（选项 15）
cleanup_clash_versions(){
  if [[ ! -f $CLASH_CONFIG_PATH ]]; then
    colorEcho $RED " Clash配置文件不存在"
    return
  fi

  local clash_dir="/usr/share/nginx/clash"
  local current
  current=$(readlink -f "$CLASH_CONFIG_PATH" 2>/dev/null)
  local now
  now=$(date +%s)
  local cutoff=$((now - 3 * 24 * 3600))

  local to_delete=()
  local to_keep=()
  local newest_file=""
  local newest_time=0

  local f fname mtime
  for f in "$clash_dir"/config_*.yml; do
    [[ -f "$f" ]] || continue
    fname=$(basename "$f")
    mtime=$(stat -c %Y "$f" 2>/dev/null)

    # 记录最新文件
    if [[ $mtime -gt $newest_time ]]; then
      newest_time=$mtime
      newest_file="$f"
    fi

    # 当前版本始终保留
    if [[ "$(readlink -f "$f")" == "$current" ]]; then
      to_keep+=("$fname")
    elif [[ $mtime -lt $cutoff ]]; then
      to_delete+=("$f")
    else
      to_keep+=("$fname")
    fi
  done

  # 保留最新文件（无论新旧），确保至少有一个可回滚的版本
  local new_delete=()
  for f in "${to_delete[@]}"; do
    if [[ "$f" == "$newest_file" ]]; then
      to_keep+=("$(basename "$f")")
    else
      new_delete+=("$f")
    fi
  done
  to_delete=("${new_delete[@]}")

  if [[ ${#to_delete[@]} -eq 0 ]]; then
    colorEcho $YELLOW " 没有可清理的旧版本文件"
    return
  fi

  echo ""
  colorEcho $YELLOW " 将删除以下旧版本文件（超过3天）："
  for f in "${to_delete[@]}"; do
    echo "  - $(basename "$f")"
  done
  echo ""

  echo -n " 待保留文件："
  for f in "${to_keep[@]}"; do
    echo -n " $f"
  done
  echo ""
  echo ""

  read -p " 确认删除以上文件？[y/N]：" confirm
  if [[ $confirm != "y" && $confirm != "Y" ]]; then
    colorEcho $BLUE " 已取消"
    return
  fi

  for f in "${to_delete[@]}"; do
    rm -f "$f"
  done
  colorEcho $GREEN " 清理完成"
}

# 新增端口（v2ray）
v2ray_add_port(){
  res=$(v2ray_status)
  if [[ $res -lt 2 ]]; then
    colorEcho $RED " V2ray未安装，请先安装！"
    return
  fi

  echo ""
  colorEcho $BLUE " 当前已配置端口："
  jq -r '.inbounds[] | "  \(.port) (协议: \(.protocol))"' $V2RAY_CONFIG_FILE
  echo ""

  # 获取已配置端口列表
  existing_ports=$(jq -r '.inbounds[].port' $V2RAY_CONFIG_FILE)

  # 输入新端口
  read -p " 请输入新端口号：" NEW_PORT
  if [[ -z $NEW_PORT ]]; then
    colorEcho $RED " 端口号不能为空"
    return
  fi

  # 校验端口是否为数字
  if [[ ! $NEW_PORT =~ ^[0-9]+$ ]]; then
    colorEcho $RED " 端口号必须为数字"
    return
  fi

  # 检查端口是否已在inbounds中
  for p in $existing_ports; do
    if [[ $p -eq $NEW_PORT ]]; then
      colorEcho $RED " 端口 $NEW_PORT 已配置，请使用其他端口"
      return
    fi
  done

  # 检查系统端口占用
  if ss -nutlp | grep -q ":${NEW_PORT} "; then
    colorEcho $RED " 端口 $NEW_PORT 已被系统其他进程占用"
    return
  fi

  # 输入密码
  echo ""
  while true; do
    read -p " 请设置密码(不输则随机生成): " NEW_PASSWORD
    [[ -z $NEW_PASSWORD ]] && NEW_PASSWORD=$(cat /dev/urandom | tr -dc 'a-zA-Z0-9' | fold -w 16 | head -n 1)
    if [[ $NEW_PASSWORD =~ ^[a-zA-Z0-9_-]{1,64}$ ]]; then
      break
    fi
    colorEcho $RED " 密码仅支持字母数字及-_（1-64位），请重新输入！"
  done
  colorEcho $BLUE " 新端口密码：$NEW_PASSWORD"

  # 复制第一个inbound作为模板，修改port和password
  NEW_INBOUND=$(jq --arg port "$NEW_PORT" --arg pwd "$NEW_PASSWORD" \
    '.inbounds[0] | .port = ($port | tonumber) | .settings.clients[0].password = $pwd' \
    $V2RAY_CONFIG_FILE)

  # 追加到inbounds数组
  jq --argjson new "$NEW_INBOUND" '.inbounds += [$new]' $V2RAY_CONFIG_FILE > ${V2RAY_CONFIG_FILE}.tmp \
    && mv ${V2RAY_CONFIG_FILE}.tmp $V2RAY_CONFIG_FILE

  if [[ $? -ne 0 ]]; then
    colorEcho $RED " 配置文件写入失败"
    return
  fi

  # 防火墙放行新端口
  open_port_firewall $NEW_PORT

  # 重启v2ray
  v2ray_restart
  colorEcho $GREEN " 端口 $NEW_PORT 添加成功"
  # 更新Clash配置
  update_clash_config
}

# 移除端口（v2ray）
v2ray_remove_port(){
  res=$(v2ray_status)
  if [[ $res -lt 2 ]]; then
    colorEcho $RED " V2ray未安装，请先安装！"
    return
  fi

  echo ""
  colorEcho $BLUE " 当前已配置端口："

  local count
  count=$(jq '.inbounds | length' $V2RAY_CONFIG_FILE)

  # 列出所有端口（带序号）
  local idx=0
  while [[ $idx -lt $count ]]; do
    local p proto
    p=$(jq -r ".inbounds[$idx].port" $V2RAY_CONFIG_FILE)
    proto=$(jq -r ".inbounds[$idx].protocol" $V2RAY_CONFIG_FILE)
    echo "  $((idx + 1)). $p (协议: $proto)"
    ((idx++))
  done
  echo ""

  # 仅剩一个端口时不允许移除
  if [[ $count -le 1 ]]; then
    colorEcho $RED " 仅剩一个端口，无法移除"
    return
  fi

  # 选择序号
  read -p " 请输入要移除的端口序号 [1-$count]：" choice
  if [[ -z $choice ]]; then
    colorEcho $RED " 序号不能为空"
    return
  fi
  if [[ ! $choice =~ ^[0-9]+$ ]]; then
    colorEcho $RED " 序号必须为数字"
    return
  fi
  if [[ $choice -lt 1 || $choice -gt $count ]]; then
    colorEcho $RED " 序号超出范围 1-$count"
    return
  fi

  local real_index=$((choice - 1))
  local remove_port
  remove_port=$(jq -r ".inbounds[$real_index].port" $V2RAY_CONFIG_FILE)

  # 二次确认
  echo ""
  read -p " 确认移除端口 $remove_port？[y/N]：" confirm
  if [[ ${confirm,,} != "y" ]]; then
    colorEcho $YELLOW " 已取消"
    return
  fi

  # 删除对应inbound
  jq "del(.inbounds[$real_index])" $V2RAY_CONFIG_FILE > ${V2RAY_CONFIG_FILE}.tmp \
    && mv ${V2RAY_CONFIG_FILE}.tmp $V2RAY_CONFIG_FILE

  if [[ $? -ne 0 ]]; then
    colorEcho $RED " 配置文件写入失败"
    return
  fi

  # 关闭防火墙端口
  close_port_firewall $remove_port

  # 重启v2ray
  v2ray_restart

  # 同步清理Clash配置中对应的代理条目
  if [[ -f $CLASH_CONFIG_PATH ]]; then
    install_yq
    if [[ $? -eq 0 ]]; then
      local domain
      domain=$(jq -r '.inbounds[0].streamSettings | (.tlsSettings // .xtlsSettings).serverName' $V2RAY_CONFIG_FILE)
      if [[ -n $domain && $domain != "null" ]]; then
        local sni_prefix
        sni_prefix=$(echo "$domain" | cut -d. -f1)
        local proxy_name="${sni_prefix}-trojan-${remove_port}"
        local proxy_name_no_suffix="${sni_prefix}-trojan"

        local today_versioned="/usr/share/nginx/clash/config_$(date +%Y%m%d%H%M%S).yml"
        local base_file
        if [[ -L "$CLASH_CONFIG_PATH" ]]; then
          base_file=$(readlink -f "$CLASH_CONFIG_PATH")
        else
          base_file="$CLASH_CONFIG_PATH"
        fi
        cp "$base_file" "$today_versioned"

        local actual_name=""
        local existing
        existing=$(yq e ".proxies[] | select(.name == \"$proxy_name\") | .name" "$today_versioned" 2>/dev/null)
        if [[ -n $existing ]]; then
          actual_name="$proxy_name"
        else
          existing=$(yq e ".proxies[] | select(.name == \"$proxy_name_no_suffix\") | .name" "$today_versioned" 2>/dev/null)
          if [[ -n $existing ]]; then
            actual_name="$proxy_name_no_suffix"
          fi
        fi

        if [[ -n $actual_name ]]; then
          yq e "del(.proxies[] | select(.name == \"$actual_name\"))" -i "$today_versioned"
          local group
          for group in "自动选择快速节点" "PROXY" "GlobalMedia" "HKMTMedia"; do
            GROUP_NAME="$group" PROXY_NAME="$actual_name" \
            yq e 'del(.proxy-groups[] | select(.name == strenv(GROUP_NAME)).proxies[] | select(. == strenv(PROXY_NAME)))' -i "$today_versioned"
          done
          ln -sf "$today_versioned" "$CLASH_CONFIG_PATH"
          systemctl reload nginx 2>/dev/null
          colorEcho $GREEN " 已同步清理Clash配置中的代理 $actual_name"
        fi
      fi
    fi
  fi

  colorEcho $GREEN " 端口 $remove_port 已移除"
}

# ============================================================
# Shadowsocks 功能
# ============================================================

# 检查系统架构（shadowsocks-rust 下载包后缀）
ss_arch_affix(){
    case "$(uname -m)" in
        i686|i386)
            echo 'i686-unknown-linux-musl.tar.xz'
        ;;
        x86_64|amd64)
            echo 'x86_64-unknown-linux-gnu.tar.xz'
        ;;
        *armv7*)
            echo 'armv7-unknown-linux-gnueabihf.tar.xz'
        ;;
        *mips64el*)
            echo 'mips64el-unknown-linux-gnuabi64.tar.xz'
        ;;
        *mipsel*)
            echo 'mipsel-unknown-linux-gnu.tar.xz'
        ;;
        *mips*)
            echo 'mips-unknown-linux-gnu.tar.xz'
        ;;
        *)
            colorEcho $RED " 不支持的CPU架构！"
            exit 1
        ;;
    esac
    return 0
}

# SS交互输入（密码/端口/加密方式）
ss_get_data(){
    read -p " 请设置密码(不输入则随机生成): " PASSWORD
    # shellcheck disable=SC2002
    [[ -z "$PASSWORD" ]] && PASSWORD=$(cat /dev/urandom | tr -dc 'a-zA-Z0-9' | fold -w 16 | head -n 1)
    echo ""
    colorEcho $BLUE " 密码： $PASSWORD"
    echo ""

    while true
    do
        read -p " 请设置SS的端口号[1025-65535]: " PORT
        [[ -z $PORT ]] && PORT="12345"
        if [[ "${PORT:0:1}" = "0" ]]; then
            echo -e " ${RED}端口不能以0开头${PLAIN}"
            exit 1
        fi
        # shellcheck disable=SC2003
        expr $PORT + 0 &>/dev/null
        if [[ $? -eq 0 ]]; then
            if [[ $PORT -ge 1025 ]] && [[ $PORT -le 65535 ]]; then
                echo ""
                colorEcho $BLUE " 端口号： $PORT"
                echo ""
                break
            else
                colorEcho $RED " 输入错误，端口号为1025-65535的数字"
            fi
        else
            colorEcho $RED " 输入错误，端口号为1025-65535的数字"
        fi
    done

    colorEcho $RED " 请选择加密方式: "
    echo "  1)aes-256-gcm"
    echo "  2)aes-192-gcm"
    echo "  3)aes-128-gcm"
    echo "  4)chacha20-ietf"
    echo "  5)chacha20-ietf-poly1305"
    echo "  6)xchacha20-ietf-poly1305"
    read -p " 请选择(默认aes-256-gcm): " answer
    if [[ -z $answer ]]; then
        METHOD="aes-256-gcm"
    else
        case $answer in
            1)
                METHOD="aes-256-gcm"
                ;;
            2)
                METHOD="aes-192-gcm"
                ;;
            3)
                METHOD="aes-128-gcm"
                ;;
            4)
                METHOD="chacha20-ietf"
                ;;
            5)
                METHOD="chacha20-ietf-poly1305"
                ;;
            6)
                METHOD="xchacha20-ietf-poly1305"
                ;;
            *)
                colorEcho $RED " 无效的选择，使用默认的aes-256-gcm"
                METHOD="aes-256-gcm"
                ;;
        esac
    fi
    echo ""
    colorEcho $BLUE "加密方式： $METHOD"
    echo ""
}

# 安装shadowsocks-rust
ss_install(){
  ss_get_data
  # 确保jq已安装
  install_pkg jq
  # 惰性计算下载链接（避免加载期依赖架构检测）
  local SS_DOWNLOAD_LINK
  SS_DOWNLOAD_LINK="https://github.com/shadowsocks/shadowsocks-rust/releases/download/${SS_VERSION}/shadowsocks-${SS_VERSION}.$(ss_arch_affix)"
  rm -rf /tmp/shadowsocks-rust
  mkdir -p /tmp/shadowsocks-rust
  colorEcho $BLUE " 下载shadowsocks-rust： $SS_DOWNLOAD_LINK"
  curl -sSL -H "Cache-Control: no-cache" -o /tmp/shadowsocks-rust/shadowsocks.tar.xz $SS_DOWNLOAD_LINK
  if [[ $? -ne 0 ]]; then
    colorEcho $RED " 下载shadowsocks-rust失败，请检查服务器网络设置"
    exit 1
  fi

  # 解压
  colorEcho $BLUE " 安装shadowsocks-rust"
  mkdir -p '/usr/bin/shadowsocks' '/etc/shadowsocks' && \
  tar xf /tmp/shadowsocks-rust/shadowsocks.tar.xz -C /usr/bin/shadowsocks
  chmod +x '/usr/bin/shadowsocks/ssserver' || {
      colorEcho $RED " ssserver可执行文件安装失败，请检查权限设置"
      exit 1
  }

  # 配置文件
  colorEcho $BLUE " 配置${SS_CONFIG_FILE}"
  cat > $SS_CONFIG_FILE <<EOF
{
	"servers": [
		{
			"server": "0.0.0.0",
			"server_port": ${PORT},
			"password": "${PASSWORD}",
			"method": "${METHOD}",
			"nameserver": "8.8.8.8",
			"mode": "tcp_and_udp",
			"timeout": 300,
			"fast_open": false
		}
	]
}
EOF

  # 配置服务文件
  colorEcho $BLUE " 配置${SS_SERVICE_FILE}"
  cat > $SS_SERVICE_FILE <<-EOF
[Unit]
Description=Shadowsocks-Rust Server
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
ExecStart=/usr/bin/shadowsocks/ssserver -c /etc/shadowsocks/config.json
StandardOutput=journal
StandardError=journal
SyslogIdentifier=ssserver
Restart=always
RestartSec=5s
StartLimitInterval=100
StartLimitBurst=10

[Install]
WantedBy=multi-user.target
EOF

    # 防火墙处理
    open_port_firewall $PORT
    # 启动服务
    colorEcho $BLUE " 启动Shadowsocks服务..."
    systemctl daemon-reload
    systemctl enable shadowsocks-rust
    systemctl restart shadowsocks-rust
    sleep 2
    res=$(ss -tulpn | grep -i ssserver)
    if [[ $res = "" ]]; then
          colorEcho $RED " 启动失败，请检查端口是否被占用！"
          exit 1
    else
          colorEcho $GREEN " 启动成功"
          update_clash_config
          ss_info
    fi
}

# 卸载（shadowsocks）
ss_uninstall(){
    echo ""
    read -p " 确定卸载吗？ (y/n) " answer
    [[ -z $answer ]] && answer="n"

    if [[ $answer == "y" ]] || [[ $answer == "Y" ]]; then
        systemctl stop shadowsocks-rust && systemctl disable shadowsocks-rust
        rm -rf $SS_SERVICE_FILE
        rm -rf /usr/bin/shadowsocks
        rm -rf /etc/shadowsocks
        colorEcho $GREEN " 卸载成功"
    fi
}

# 新增端口（shadowsocks）
ss_add_port(){
  res=$(ss_status)
  if [[ $res -lt 1 ]]; then
    colorEcho $RED " Shadowsocks未安装，请先安装！"
    return
  fi

  install_pkg jq

  echo ""
  colorEcho $BLUE " 当前已配置端口："
  jq -r '.servers[] | "  \(.server_port) (加密: \(.method))"' $SS_CONFIG_FILE
  echo ""

  # 获取已配置端口列表
  local existing_ports
  existing_ports=$(jq -r '.servers[].server_port' $SS_CONFIG_FILE)

  # 输入新端口
  read -p " 请输入新端口号：" NEW_PORT
  if [[ -z $NEW_PORT ]]; then
    colorEcho $RED " 端口号不能为空"
    return
  fi

  # 校验端口是否为数字
  if [[ ! $NEW_PORT =~ ^[0-9]+$ ]]; then
    colorEcho $RED " 端口号必须为数字"
    return
  fi

  # 检查端口是否已在servers中
  for p in $existing_ports; do
    if [[ $p -eq $NEW_PORT ]]; then
      colorEcho $RED " 端口 $NEW_PORT 已配置，请使用其他端口"
      return
    fi
  done

  # 检查系统端口占用
  if ss -nutlp | grep -q ":${NEW_PORT} "; then
    colorEcho $RED " 端口 $NEW_PORT 已被系统其他进程占用"
    return
  fi

  # 输入密码
  echo ""
  read -p " 请设置密码(不输则随机生成): " NEW_PASSWORD
  [[ -z $NEW_PASSWORD ]] && NEW_PASSWORD=$(cat /dev/urandom | tr -dc 'a-zA-Z0-9' | fold -w 16 | head -n 1)
  colorEcho $BLUE " 新端口密码：$NEW_PASSWORD"

  # 复制第一个server作为模板，修改server_port和password
  local NEW_SERVER
  NEW_SERVER=$(jq --arg port "$NEW_PORT" --arg pwd "$NEW_PASSWORD" \
    '.servers[0] | .server_port = ($port | tonumber) | .password = $pwd' \
    $SS_CONFIG_FILE)

  # 追加到servers数组
  jq --argjson new "$NEW_SERVER" '.servers += [$new]' $SS_CONFIG_FILE > ${SS_CONFIG_FILE}.tmp \
    && mv ${SS_CONFIG_FILE}.tmp $SS_CONFIG_FILE

  if [[ $? -ne 0 ]]; then
    colorEcho $RED " 配置文件写入失败"
    return
  fi

  # 防火墙放行新端口
  open_port_firewall $NEW_PORT

  # 重启shadowsocks
  ss_restart
  colorEcho $GREEN " 端口 $NEW_PORT 添加成功"
  # 更新Clash配置
  update_clash_config
}

# 移除端口（shadowsocks）
ss_remove_port(){
  res=$(ss_status)
  if [[ $res -lt 1 ]]; then
    colorEcho $RED " Shadowsocks未安装，请先安装！"
    return
  fi

  install_pkg jq

  echo ""
  colorEcho $BLUE " 当前已配置端口："

  local count
  count=$(jq '.servers | length' $SS_CONFIG_FILE)

  # 列出所有端口（带序号）
  local idx=0
  while [[ $idx -lt $count ]]; do
    local p method
    p=$(jq -r ".servers[$idx].server_port" $SS_CONFIG_FILE)
    method=$(jq -r ".servers[$idx].method" $SS_CONFIG_FILE)
    echo "  $((idx + 1)). $p (加密: $method)"
    ((idx++))
  done
  echo ""

  # 仅剩一个端口时不允许移除
  if [[ $count -le 1 ]]; then
    colorEcho $RED " 仅剩一个端口，无法移除"
    return
  fi

  # 选择序号
  read -p " 请输入要移除的端口序号 [1-$count]：" choice
  if [[ -z $choice ]]; then
    colorEcho $RED " 序号不能为空"
    return
  fi
  if [[ ! $choice =~ ^[0-9]+$ ]]; then
    colorEcho $RED " 序号必须为数字"
    return
  fi
  if [[ $choice -lt 1 || $choice -gt $count ]]; then
    colorEcho $RED " 序号超出范围 1-$count"
    return
  fi

  local real_index=$((choice - 1))
  local remove_port
  remove_port=$(jq -r ".servers[$real_index].server_port" $SS_CONFIG_FILE)

  # 二次确认
  echo ""
  read -p " 确认移除端口 $remove_port？[y/N]：" confirm
  if [[ ${confirm,,} != "y" ]]; then
    colorEcho $YELLOW " 已取消"
    return
  fi

  # 删除对应server
  jq "del(.servers[$real_index])" $SS_CONFIG_FILE > ${SS_CONFIG_FILE}.tmp \
    && mv ${SS_CONFIG_FILE}.tmp $SS_CONFIG_FILE

  if [[ $? -ne 0 ]]; then
    colorEcho $RED " 配置文件写入失败"
    return
  fi

  # 关闭防火墙端口
  close_port_firewall $remove_port

  # 重启shadowsocks
  ss_restart

  # 同步清理Clash配置中对应的代理条目
  if [[ -f $CLASH_CONFIG_PATH ]]; then
    install_yq
    if [[ $? -eq 0 ]]; then
      local proxy_name="ss-${remove_port}"
      local proxy_name_no_suffix="ss"

      local today_versioned="/usr/share/nginx/clash/config_$(date +%Y%m%d%H%M%S).yml"
      local base_file
      if [[ -L "$CLASH_CONFIG_PATH" ]]; then
        base_file=$(readlink -f "$CLASH_CONFIG_PATH")
      else
        base_file="$CLASH_CONFIG_PATH"
      fi
      cp "$base_file" "$today_versioned"

      local actual_name=""
      local existing
      existing=$(yq e ".proxies[] | select(.name == \"$proxy_name\") | .name" "$today_versioned" 2>/dev/null)
      if [[ -n $existing ]]; then
        actual_name="$proxy_name"
      else
        existing=$(yq e ".proxies[] | select(.name == \"$proxy_name_no_suffix\") | .name" "$today_versioned" 2>/dev/null)
        if [[ -n $existing ]]; then
          actual_name="$proxy_name_no_suffix"
        fi
      fi

      if [[ -n $actual_name ]]; then
        yq e "del(.proxies[] | select(.name == \"$actual_name\"))" -i "$today_versioned"
        local group
        for group in "自动选择快速节点" "PROXY" "GlobalMedia" "HKMTMedia"; do
          GROUP_NAME="$group" PROXY_NAME="$actual_name" \
          yq e 'del(.proxy-groups[] | select(.name == strenv(GROUP_NAME)).proxies[] | select(. == strenv(PROXY_NAME)))' -i "$today_versioned"
        done
        ln -sf "$today_versioned" "$CLASH_CONFIG_PATH"
        systemctl reload nginx 2>/dev/null
        colorEcho $GREEN " 已同步清理Clash配置中的代理 $actual_name"
      fi
    fi
  fi

  colorEcho $GREEN " 端口 $remove_port 已移除"
}

# ss状态检查
ss_status(){
  if [[ ! -f /usr/bin/shadowsocks/ssserver ]]; then
    echo 0
    return
  fi
  if [[  ! -f $SS_SERVICE_FILE ]]; then
    echo 0
    return
  fi
  res=$(ss -tulpn | grep -i ssserver)
  if [[ $res = "" ]]; then
    echo 1
  else
    echo 2
  fi
}

# ss状态结果
ss_status_result(){
  res=$(ss_status)
  case $res in
    0)
      colorEcho $RED " 未安装"
      ;;
    1)
      colorEcho $RED " 未启动"
      ;;
    2)
      colorEcho $GREEN " 已启动"
      ;;
    *)
      colorEcho $RED " 未知错误"
      ;;
  esac
}

# 查看配置（shadowsocks）
ss_info(){
    res=$(ss_status)
    if [[ $res -eq 0 ]]; then
        colorEcho $RED " 未安装"
        exit 1
    fi

    install_pkg jq
    status=$(ss_status_result)
    local count
    count=$(jq '.servers | length' $SS_CONFIG_FILE)

    echo ""
    echo -e "  ${BLUE}运行状态${PLAIN}：${status}"
    echo -e "  ${BLUE}配置文件：${PLAIN}${RED}$SS_CONFIG_FILE${PLAIN}"
    echo ""
    echo -e "  ${RED}配置信息 ${PLAIN}"
    echo -e "  ${BLUE}IP(address): ${PLAIN}${RED}${IP}${PLAIN}"
    echo ""

    local idx=0
    while [[ $idx -lt $count ]]; do
      local port password method
      port=$(jq -r ".servers[$idx].server_port" $SS_CONFIG_FILE)
      password=$(jq -r ".servers[$idx].password" $SS_CONFIG_FILE)
      method=$(jq -r ".servers[$idx].method" $SS_CONFIG_FILE)
      echo -e "  ${BLUE}端口(port): ${PLAIN}${RED}${port}${PLAIN}"
      echo -e "  ${BLUE}密码(password): ${PLAIN}${RED}${password}${PLAIN}"
      echo -e "  ${BLUE}加密方式(method): ${PLAIN}${RED}${method}${PLAIN}"
      if [[ $((idx + 1)) -lt $count ]]; then
        echo ""
      fi
      ((idx++))
    done
}

# 启动（shadowsocks）
ss_start(){
    res=$(ss_status)
    if [[ $res -eq 0 ]]; then
        colorEcho $RED " Shadowsocks未安装，请先安装！"
        return
    fi
    systemctl restart shadowsocks-rust
    res=$(ss -tulpn | grep -i ssserver)
    if [[ $res = "" ]]; then
          colorEcho $RED " 启动失败，请检查端口是否被占用！"
    else
          colorEcho $GREEN " 启动成功"
    fi
}

# 停止（shadowsocks）
ss_stop(){
    res=$(ss_status)
    if [[ $res -eq 0 ]]; then
        colorEcho $RED " Shadowsocks未安装，请先安装！"
        return
    fi
    systemctl stop shadowsocks-rust
    colorEcho $GREEN " 停止成功"
}

# 重启（shadowsocks）
ss_restart(){
    res=$(ss_status)
    if [[ $res -eq 0 ]]; then
        colorEcho $RED " Shadowsocks未安装，请先安装！"
        return
    fi
    ss_stop
    ss_start
}

# 查看日志（shadowsocks）
ss_log(){
    res=$(ss_status)
    if [[ $res -eq 0 ]]; then
        colorEcho $RED " Shadowsocks未安装，请先安装！"
        return
    fi
    journalctl -xen -u shadowsocks-rust --no-pager
}

# ============================================================
# Hysteria 2 功能
# ============================================================

# 检查系统架构（hysteria2 二进制后缀）
hy2_arch_affix(){
    case "$(uname -m)" in
        x86_64|amd64)
            echo 'amd64'
        ;;
        aarch64|arm64|*armv8*)
            echo 'arm64'
        ;;
        i686|i386)
            echo '386'
        ;;
        *armv7*)
            echo 'arm'
        ;;
        *mips64le*)
            echo 'mips64le'
        ;;
        *mips64*)
            echo 'mips64'
        ;;
        *mipsle*)
            echo 'mipsle'
        ;;
        *mips*)
            echo 'mips'
        ;;
        s390x)
            echo 's390x'
        ;;
        riscv64)
            echo 'riscv64'
        ;;
        *)
            colorEcho $RED " 不支持的CPU架构！"
            exit 1
        ;;
    esac
    return 0
}

# hysteria2状态检查
hy2_status(){
  if [[ ! -f $HY2_BIN ]]; then
    echo 0
    return
  fi
  if [[ ! -f $HY2_SERVICE_FILE ]]; then
    echo 0
    return
  fi
  res=$(ss -nulp | grep -i hysteria)
  if [[ -z $res ]]; then
    echo 1
  else
    echo 2
  fi
}

# hysteria2状态结果
hy2_status_result(){
  res=$(hy2_status)
  case $res in
    0)
      colorEcho $RED " 未安装"
      ;;
    1)
      colorEcho $RED " 未启动"
      ;;
    2)
      colorEcho $GREEN " 已启动"
      ;;
    *)
      colorEcho $RED " 未知错误"
      ;;
  esac
}

# Hysteria2交互输入（域名/证书/UDP端口/密码/可选混淆/伪装站点）
hy2_get_data(){
  echo ""
  echo " Hysteria2安装向导，请确认以下条件："
  colorEcho ${YELLOW} "  1. 一个已解析到当前服务器IP（${IP}）的域名（如已安装V2Ray可直接复用现有域名与证书）"
  colorEcho ${YELLOW} "  2. 如果/root目录下有 v2ray.pem 和 v2ray.key 证书密钥文件，无需理会DNS解析校验"
  echo ""

  # 尝试从现有V2Ray配置读取默认域名
  local default_domain=""
  if [[ -f $V2RAY_CONFIG_FILE ]] && which jq &>/dev/null; then
    default_domain=$(jq -r '.inbounds[0].streamSettings | (.tlsSettings // .xtlsSettings).serverName // ""' "$V2RAY_CONFIG_FILE" 2>/dev/null)
  fi

  while true; do
    if [[ -n $default_domain ]]; then
      read -p " 请输入域名(默认复用 ${default_domain})：" domain
      [[ -z $domain ]] && domain=$default_domain
    else
      read -p " 请输入域名：" domain
    fi
    domain=${domain,,}
    if [[ -z $domain ]]; then
      colorEcho $RED " 域名不能为空，请重新输入！"
    elif [[ ! $domain =~ ^[a-z0-9][a-z0-9.-]*\.[a-z]{2,}$ ]]; then
      colorEcho $RED " 域名格式不合法（仅支持字母数字、点和连字符），请重新输入！"
    else
      break
    fi
  done
  HY2_DOMAIN=$domain
  DOMAIN=$HY2_DOMAIN
  CERT_FILE="/etc/v2ray/${HY2_DOMAIN}.pem"
  KEY_FILE="/etc/v2ray/${HY2_DOMAIN}.key"
  colorEcho ${BLUE} " Hysteria2域名(SNI)：${HY2_DOMAIN}"

  # 检测证书复用或DNS解析
  if [[ -f $CERT_FILE && -f $KEY_FILE ]]; then
    local days_left
    days_left=$(check_cert_expiry "$CERT_FILE")
    if [[ $days_left -gt $EXP_DAYS ]]; then
      colorEcho ${GREEN} " 检测到现有有效证书（剩余 ${days_left} 天），将直接复用"
    else
      colorEcho ${YELLOW} " 现有证书即将过期，安装时将自动续期"
    fi
  elif [[ -f ~/v2ray.pem && -f ~/v2ray.key ]]; then
    colorEcho ${BLUE} " 检测到自有证书，将复制到 ${CERT_FILE}"
    mkdir -p /etc/v2ray
    cp -f ~/v2ray.pem "$CERT_FILE"
    cp -f ~/v2ray.key "$KEY_FILE"
  else
    response=$(curl -sm8 -A "Mozilla/5.0" https://ipget.net/?ip=${HY2_DOMAIN} 2>&1)
    if echo "$response" | grep -iq html; then
      resolve=$(echo "$response" | grep -oP '<title>\K[0-9]{1,3}(\.[0-9]{1,3}){3}')
      if [[ $resolve != "$v4" ]] && [[ $resolve != "$v6" ]]; then
        colorEcho ${RED} " 域名未解析到当前服务器IP("${BLUE}"ipv4:"${RED}"${v4} / "${BLUE}"ipv6:"${RED}"${v6} )"
        exit 1
      else
        colorEcho ${BLUE} " ${HY2_DOMAIN} 解析结果：${resolve}"
      fi
    else
      http_code=$(echo "$response" | awk '{print $3}')
      if [[ $http_code -ne 200 ]]; then
        colorEcho ${RED} " 域名解析失败，请添加域名解析记录或等待DNS同步，稍后再试。"
        exit 1
      fi
    fi
  fi

  # 监听UDP端口
  echo ""
  while true; do
    read -p " 请输入Hysteria2监听UDP端口[默认443，可与V2Ray TCP 443共用]：" HY2_PORT
    [[ -z $HY2_PORT ]] && HY2_PORT=443
    if [[ ! $HY2_PORT =~ ^[1-9][0-9]*$ ]] || [[ $HY2_PORT -lt 1 ]] || [[ $HY2_PORT -gt 65535 ]]; then
      colorEcho $RED " 输入错误，端口号必须为 1-65535 的有效数字"
      continue
    fi
    if ss -nulp | grep -q ":${HY2_PORT} "; then
      colorEcho $RED " UDP 端口 ${HY2_PORT} 已被其他进程占用，请更换端口"
      continue
    fi
    break
  done
  colorEcho ${BLUE} " Hysteria2 UDP端口：${HY2_PORT}"

  # 连接密码
  echo ""
  while true; do
    read -p " 请设置Hysteria2密码(不输则随机生成): " HY2_PASSWORD
    [[ -z $HY2_PASSWORD ]] && HY2_PASSWORD=$(cat /dev/urandom | tr -dc 'a-zA-Z0-9' | fold -w 16 | head -n 1)
    if [[ $HY2_PASSWORD =~ ^[a-zA-Z0-9_-]{1,64}$ ]]; then
      break
    fi
    colorEcho $RED " 密码仅支持字母数字及-_（1-64位），请重新输入！"
  done
  colorEcho ${BLUE} " Hysteria2密码：${HY2_PASSWORD}"

  # 可选 Salamander 混淆
  echo ""
  HY2_OBFS=""
  HY2_OBFS_PASSWORD=""
  read -p " 是否启用Salamander混淆(默认不启用)?[y/N]：" enable_obfs
  if [[ ${enable_obfs,,} == "y" ]]; then
    HY2_OBFS="salamander"
    while true; do
      read -p " 请设置混淆密码(不输则随机生成): " HY2_OBFS_PASSWORD
      [[ -z $HY2_OBFS_PASSWORD ]] && HY2_OBFS_PASSWORD=$(cat /dev/urandom | tr -dc 'a-zA-Z0-9' | fold -w 16 | head -n 1)
      if [[ $HY2_OBFS_PASSWORD =~ ^[a-zA-Z0-9_-]{1,64}$ ]]; then
        break
      fi
      colorEcho $RED " 混淆密码仅支持字母数字及-_（1-64位），请重新输入！"
    done
    colorEcho ${BLUE} " Salamander混淆密码：${HY2_OBFS_PASSWORD}"
  fi

  # 随机选择伪装站点
  local len=${#SITES[@]}
  ((len--))
  local index
  index=$(shuf -i0-${len} -n1)
  HY2_MASQ_URL=${SITES[$index]}
  colorEcho ${BLUE} " 伪装网站：${HY2_MASQ_URL}"
}

# 安装Hysteria2
hy2_install(){
  # 确保必要依赖已安装（证书过期检测依赖 openssl）
  install_pkg openssl
  hy2_get_data

  install_yq
  if [[ $? -ne 0 ]]; then
    colorEcho $RED " yq安装失败，无法继续"
    exit 1
  fi

  # 复用已有有效证书，否则通过acme.sh申请
  get_cert

  # 下载Hysteria2最新二进制
  local hy2_arch
  hy2_arch=$(hy2_arch_affix)
  local download_url="https://github.com/apernet/hysteria/releases/latest/download/hysteria-linux-${hy2_arch}"
  mkdir -p /usr/bin/hysteria /etc/hysteria
  colorEcho $BLUE " 下载Hysteria2：${download_url}"
  curl -sSL -H "Cache-Control: no-cache" -o "$HY2_BIN" "$download_url"
  if [[ $? -ne 0 ]] || [[ ! -s $HY2_BIN ]]; then
    colorEcho $RED " 下载Hysteria2失败，请检查服务器网络设置"
    rm -f "$HY2_BIN"
    exit 1
  fi
  chmod +x "$HY2_BIN"

  # 生成Hysteria2配置文件
  colorEcho $BLUE " 配置${HY2_CONFIG_FILE}"
  cat > "$HY2_CONFIG_FILE" <<EOF
# domain: ${HY2_DOMAIN}
listen: :${HY2_PORT}

tls:
  cert: ${CERT_FILE}
  key: ${KEY_FILE}

auth:
  type: password
  password: "${HY2_PASSWORD}"
EOF

  if [[ $HY2_OBFS == "salamander" ]]; then
    cat >> "$HY2_CONFIG_FILE" <<EOF

obfs:
  type: salamander
  salamander:
    password: "${HY2_OBFS_PASSWORD}"
EOF
  fi

  cat >> "$HY2_CONFIG_FILE" <<EOF

masquerade:
  type: proxy
  proxy:
    url: ${HY2_MASQ_URL}
    rewriteHost: true
EOF

  # 生成systemd服务文件
  colorEcho $BLUE " 配置${HY2_SERVICE_FILE}"
  cat > "$HY2_SERVICE_FILE" <<-EOF
[Unit]
Description=Hysteria 2 Server Service
Documentation=https://v2.hysteria.network/
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
User=root
ExecStart=${HY2_BIN} server -c ${HY2_CONFIG_FILE}
StandardOutput=journal
StandardError=journal
SyslogIdentifier=hysteria
Restart=on-failure
RestartSec=5s

[Install]
WantedBy=multi-user.target
EOF

  # 优化UDP内核缓冲区（避免QUIC缓冲区告警）
  local cur_rmem cur_wmem
  cur_rmem=$(sysctl -n net.core.rmem_max 2>/dev/null || echo 0)
  cur_wmem=$(sysctl -n net.core.wmem_max 2>/dev/null || echo 0)
  if [[ $cur_rmem -lt 16777216 ]]; then
    sysctl -w net.core.rmem_max=16777216 >/dev/null 2>&1
    grep -q '^net.core.rmem_max=' /etc/sysctl.conf 2>/dev/null || echo "net.core.rmem_max=16777216" >> /etc/sysctl.conf
  fi
  if [[ $cur_wmem -lt 16777216 ]]; then
    sysctl -w net.core.wmem_max=16777216 >/dev/null 2>&1
    grep -q '^net.core.wmem_max=' /etc/sysctl.conf 2>/dev/null || echo "net.core.wmem_max=16777216" >> /etc/sysctl.conf
  fi

  # 放行防火墙端口
  open_port_firewall "$HY2_PORT"

  # 启动服务
  colorEcho $BLUE " 启动Hysteria2服务..."
  systemctl daemon-reload
  systemctl enable hysteria-server
  systemctl restart hysteria-server
  sleep 2
  res=$(ss -nulp | grep -i hysteria)
  if [[ -z $res ]]; then
    colorEcho $RED " Hysteria2启动失败，请检查日志或确认UDP端口未被占用！"
    exit 1
  else
    colorEcho $GREEN " Hysteria2启动成功"
    hy2_info
  fi
}

# 卸载Hysteria2
hy2_uninstall(){
  res=$(hy2_status)
  if [[ $res -eq 0 ]]; then
    colorEcho $RED " Hysteria2未安装！"
    return
  fi

  echo ""
  read -p " 确定卸载Hysteria2吗？ (y/n) " answer
  [[ -z $answer ]] && answer="n"

  if [[ ${answer,,} == "y" ]]; then
    systemctl stop hysteria-server 2>/dev/null
    systemctl disable hysteria-server 2>/dev/null
    rm -f "$HY2_SERVICE_FILE"
    rm -rf /usr/bin/hysteria
    rm -rf /etc/hysteria
    systemctl daemon-reload
    colorEcho $GREEN " Hysteria2卸载成功（共享证书文件已保留）"
  fi
}

# 启动Hysteria2
hy2_start(){
  res=$(hy2_status)
  if [[ $res -eq 0 ]]; then
    colorEcho $RED " Hysteria2未安装，请先安装！"
    return
  fi
  systemctl restart hysteria-server
  sleep 1
  res=$(ss -nulp | grep -i hysteria)
  if [[ -z $res ]]; then
    colorEcho $RED " Hysteria2启动失败，请检查日志或查看UDP端口是否被占用！"
  else
    colorEcho $GREEN " Hysteria2启动成功"
  fi
}

# 停止Hysteria2
hy2_stop(){
  res=$(hy2_status)
  if [[ $res -eq 0 ]]; then
    colorEcho $RED " Hysteria2未安装，请先安装！"
    return
  fi
  systemctl stop hysteria-server
  colorEcho $GREEN " Hysteria2停止成功"
}

# 重启Hysteria2
hy2_restart(){
  res=$(hy2_status)
  if [[ $res -eq 0 ]]; then
    colorEcho $RED " Hysteria2未安装，请先安装！"
    return
  fi
  hy2_stop
  hy2_start
}

# 解析Hysteria2配置文件
hy2_parse_config(){
  install_yq
  if [[ $? -ne 0 ]]; then
    colorEcho $RED " yq未安装，无法解析Hysteria2配置文件"
    return 1
  fi

  local listen_val
  listen_val=$(yq e '.listen // ""' "$HY2_CONFIG_FILE" 2>/dev/null)
  HY2_CFG_PORT=${listen_val##*:}

  HY2_CFG_CERT=$(yq e '.tls.cert // ""' "$HY2_CONFIG_FILE" 2>/dev/null)
  HY2_CFG_AUTH_TYPE=$(yq e '.auth.type // "password"' "$HY2_CONFIG_FILE" 2>/dev/null)
  HY2_CFG_PASSWORD=$(yq e '.auth.password // ""' "$HY2_CONFIG_FILE" 2>/dev/null)
  HY2_CFG_OBFS_TYPE=$(yq e '.obfs.type // ""' "$HY2_CONFIG_FILE" 2>/dev/null)
  HY2_CFG_OBFS_PWD=$(yq e '.obfs.salamander.password // ""' "$HY2_CONFIG_FILE" 2>/dev/null)

  # 优先从顶部注释读取域名，其次从证书文件名提取，最后回退到服务器IP
  HY2_CFG_DOMAIN=$(grep -m1 '^# domain:' "$HY2_CONFIG_FILE" 2>/dev/null | sed 's/^# domain:[[:space:]]*//')
  if [[ -z $HY2_CFG_DOMAIN && -n $HY2_CFG_CERT ]]; then
    local cert_base
    cert_base=$(basename "$HY2_CFG_CERT")
    cert_base=${cert_base%.pem}
    cert_base=${cert_base%.crt}
    if [[ $cert_base =~ ^[a-zA-Z0-9][a-zA-Z0-9.-]*\.[a-zA-Z]{2,}$ ]]; then
      HY2_CFG_DOMAIN=$cert_base
    fi
  fi
  [[ -z $HY2_CFG_DOMAIN ]] && HY2_CFG_DOMAIN=$IP
  return 0
}

# 终端打印 Hysteria2 分享链接（hysteria2://）
hy2_share_link(){
  res=$(hy2_status)
  if [[ $res -eq 0 ]] || [[ ! -f $HY2_CONFIG_FILE ]]; then
    colorEcho $RED " Hysteria2未安装或配置文件不存在，请先安装！"
    return
  fi

  hy2_parse_config || return

  if [[ -z $HY2_CFG_PORT ]]; then
    colorEcho $RED " 无法从 ${HY2_CONFIG_FILE} 解析监听端口"
    return
  fi

  local host_part="$HY2_CFG_DOMAIN"
  [[ $host_part == *:* ]] && host_part="[${host_part}]"
  local sni_prefix
  sni_prefix=$(echo "$HY2_CFG_DOMAIN" | cut -d. -f1)
  local query="sni=${HY2_CFG_DOMAIN}&insecure=0"
  if [[ $HY2_CFG_OBFS_TYPE == "salamander" && -n $HY2_CFG_OBFS_PWD ]]; then
    query="${query}&obfs=salamander&obfs-password=${HY2_CFG_OBFS_PWD}"
  fi

  echo ""
  colorEcho $BLUE " Hysteria2 分享链接："
  echo ""

  if [[ $HY2_CFG_AUTH_TYPE == "userpass" ]]; then
    local users user pwd node_name link
    users=$(yq e '.auth.userpass | keys | .[]' "$HY2_CONFIG_FILE" 2>/dev/null)
    if [[ -z $users ]]; then
      colorEcho $RED " 未在配置中找到 userpass 用户信息"
      return
    fi
    for user in $users; do
      pwd=$(USER_KEY="$user" yq e '.auth.userpass[strenv(USER_KEY)]' "$HY2_CONFIG_FILE" 2>/dev/null)
      node_name="${sni_prefix}-hy2-${HY2_CFG_PORT}-${user}"
      link="hysteria2://${user}:${pwd}@${host_part}:${HY2_CFG_PORT}/?${query}#${node_name}"
      colorEcho $GREEN "  ${link}"
    done
  else
    if [[ -z $HY2_CFG_PASSWORD ]]; then
      colorEcho $RED " 无法从 ${HY2_CONFIG_FILE} 解析连接密码"
      return
    fi
    local node_name="${sni_prefix}-hy2-${HY2_CFG_PORT}"
    local link="hysteria2://${HY2_CFG_PASSWORD}@${host_part}:${HY2_CFG_PORT}/?${query}#${node_name}"
    colorEcho $GREEN "  ${link}"
  fi
  echo ""
}

# 查看Hysteria2配置
hy2_info(){
  res=$(hy2_status)
  if [[ $res -eq 0 ]] || [[ ! -f $HY2_CONFIG_FILE ]]; then
    colorEcho $RED " Hysteria2未安装，请先安装！"
    return
  fi

  hy2_parse_config || return

  local status
  status=$(hy2_status_result)

  echo ""
  echo -e "  ${BLUE}运行状态${PLAIN}：${status}"
  echo -e "  ${BLUE}配置文件：${PLAIN}${RED}${HY2_CONFIG_FILE}${PLAIN}"
  echo ""
  echo -e "  ${RED}配置信息${PLAIN}"
  echo -e "  ${BLUE}域名(SNI): ${PLAIN}${RED}${HY2_CFG_DOMAIN}${PLAIN}"
  echo -e "  ${BLUE}UDP端口(port): ${PLAIN}${RED}${HY2_CFG_PORT}${PLAIN}"
  if [[ $HY2_CFG_AUTH_TYPE == "password" ]]; then
    echo -e "  ${BLUE}密码(password): ${PLAIN}${RED}${HY2_CFG_PASSWORD}${PLAIN}"
  else
    echo -e "  ${BLUE}认证方式(auth): ${PLAIN}${RED}${HY2_CFG_AUTH_TYPE}${PLAIN}"
  fi
  if [[ $HY2_CFG_OBFS_TYPE == "salamander" && -n $HY2_CFG_OBFS_PWD ]]; then
    echo -e "  ${BLUE}混淆类型(obfs): ${PLAIN}${RED}${HY2_CFG_OBFS_TYPE}${PLAIN}"
    echo -e "  ${BLUE}混淆密码(obfs-password): ${PLAIN}${RED}${HY2_CFG_OBFS_PWD}${PLAIN}"
  fi

  hy2_share_link
}

# 查看Hysteria2日志
hy2_log(){
  res=$(hy2_status)
  if [[ $res -eq 0 ]]; then
    colorEcho $RED " Hysteria2未安装，请先安装！"
    return
  fi
  journalctl -xen -u hysteria-server --no-pager
}

# 检查 SOCKS5 端口是否为 1 到 65535 的十进制整数
socks5_valid_port(){
  [[ $1 =~ ^[1-9][0-9]{0,4}$ ]] && (( $1 <= 65535 ))
}

# 校验域名或 IP，并为 URL 中的 IPv6 字面地址补上方括号
normalize_uri_host(){
  local host=$1 label='[a-zA-Z0-9]([a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?' hextet='[0-9a-fA-F]{1,4}'
  if [[ $host == \[*\] ]]; then
    host=${host:1:${#host}-2}
    [[ $host == *:* ]] || return 1
  fi
  if [[ $host == *:* ]]; then
    if [[ ! $host =~ ^($hextet:){7}$hextet$ ]]; then
      [[ $host =~ ^($hextet(:$hextet){0,6})?::($hextet(:$hextet){0,6})?$ ]] || return 1
      local groups=${host/#::/:} separators
      groups=${groups/%::/:}
      separators=${groups//[^:]/}
      (( ${#separators} <= 7 )) || return 1
    fi
    printf '[%s]\n' "$host"
  elif [[ ${#host} -le 253 && $host =~ ^$label(\.$label)*\.?$ ]]; then
    printf '%s\n' "$host"
  else
    return 1
  fi
}

# 检查认证字段是否符合 SOCKS5 的长度要求
socks5_valid_credential(){
  local LC_ALL=C
  [[ ${#1} -ge 1 && ${#1} -le 255 && ! $1 =~ [[:cntrl:]] ]]
}

# 锁定独立服务，避免并行操作修改同一套文件和防火墙规则
socks5_lock(){
  if ! { exec 9>/run/proxy-socks5.lock && flock -n 9; }; then
    colorEcho "$RED" " 无法锁定 SOCKS5 服务，请稍后重试" >&2
    return 1
  fi
}

# 从 V2Fly 下载同架构内核并校验发布包的 SHA-256 摘要
socks5_download(){
  local target=$1 arch url expected actual
  arch=$(v2ray_arch_affix) || return 1
  case $arch in
    arm32-v6a) arch=arm32-v6 ;;
    mips) arch=mips32 ;;
    mipsle) arch=mips32le ;;
  esac
  url="https://github.com/v2fly/v2ray-core/releases/latest/download/v2ray-linux-${arch}.zip"
  curl -fLsS --connect-timeout 10 --max-time 180 -o "$target/v2ray.zip" "$url" &&
    curl -fLsS --connect-timeout 10 --max-time 30 -o "$target/v2ray.dgst" "$url.dgst" || return 1
  expected=$(awk -F '=[[:space:]]*' '/256(\([^)]*\))?[[:space:]]*=/ {sub(/\r$/, "", $2); print $2; exit}' "$target/v2ray.dgst")
  actual=$(sha256sum "$target/v2ray.zip") || return 1
  [[ $expected =~ ^[[:xdigit:]]{64}$ && ${expected,,} == "${actual%% *}" ]] || return 1
  unzip -p "$target/v2ray.zip" v2ray > "$target/v2ray"
}

# 开放或移除 SOCKS5 添加的 TCP 防火墙规则
socks5_firewall(){
  local operation=$1 port=$2 listen=${3:-} tool mode zone marker rules
  local -a args
  if [[ $operation == open ]]; then
    if command -v firewall-cmd >/dev/null && firewall-cmd --state >/dev/null 2>&1; then
      zone=$(firewall-cmd --get-default-zone) || return 1
      for mode in runtime permanent; do
        args=(--zone="$zone")
        [[ $mode == permanent ]] && args+=(--permanent)
        if firewall-cmd "${args[@]}" --query-port="$port/tcp" >/dev/null; then
          continue
        else
          [[ $? -eq 1 ]] || return 1
          printf '%s\n' "$zone" > "$SOCKS5_DIR/firewall-$mode" &&
            firewall-cmd "${args[@]}" --add-port="$port/tcp" || return 1
        fi
      done
    elif command -v ufw >/dev/null && LC_ALL=C ufw status | grep -q '^Status: active$'; then
      rules=$(LC_ALL=C ufw show added) || return 1
      if ! grep -Eq "^ufw allow (in )?$port/tcp([[:space:]]+comment[[:space:]]|$)" <<< "$rules"; then
        ufw allow "$port/tcp" && touch "$SOCKS5_DIR/firewall-ufw" || return 1
      fi
    else
      for tool in iptables ip6tables; do
        [[ $tool == ip6tables && $listen != :: ]] && continue
        command -v "$tool" >/dev/null || continue
        args=(INPUT -p tcp --dport "$port" -m comment --comment proxy-manage-socks5 -j ACCEPT)
        touch "$SOCKS5_DIR/firewall-$tool" || return 1
        "$tool" -w -C "${args[@]}" 2>/dev/null || "$tool" -w -I "${args[@]}" || return 1
      done
    fi
    return 0
  fi

  for mode in runtime permanent; do
    marker="$SOCKS5_DIR/firewall-$mode"
    [[ -f $marker ]] || continue
    IFS= read -r zone < "$marker" || return 1
    tool=firewall-cmd
    args=(--zone="$zone")
    if firewall-cmd --state >/dev/null 2>&1; then
      [[ $mode == permanent ]] && args+=(--permanent)
    elif [[ $mode == permanent ]]; then
      tool=firewall-offline-cmd
    else
      rm -f -- "$marker" || return 1
      continue
    fi
    if "$tool" "${args[@]}" --query-port="$port/tcp" >/dev/null; then
      "$tool" "${args[@]}" --remove-port="$port/tcp" || return 1
    elif [[ $? -ne 1 ]]; then
      return 1
    fi
    rm -f -- "$marker" || return 1
  done
  if [[ -f $SOCKS5_DIR/firewall-ufw ]]; then
    ufw --force delete allow "$port/tcp" && rm -f -- "$SOCKS5_DIR/firewall-ufw" || return 1
  fi
  for tool in iptables ip6tables; do
    marker="$SOCKS5_DIR/firewall-$tool"
    [[ -f $marker ]] || continue
    args=(INPUT -p tcp --dport "$port" -m comment --comment proxy-manage-socks5 -j ACCEPT)
    if "$tool" -w -C "${args[@]}" 2>/dev/null; then
      "$tool" -w -D "${args[@]}" || return 1
    fi
    rm -f -- "$marker" || return 1
  done
}

# 等待 SOCKS5 服务的进程绑定指定 TCP 端口
socks5_wait_listening(){
  local port=$1 attempt pid sockets
  for attempt in {1..20}; do
    pid=$(systemctl show --property=MainPID "$SOCKS5_SERVICE") || return 1
    sockets=$(ss -ltnp "sport = :$port") || return 1
    if [[ $pid != MainPID=0 && $sockets == *"pid=${pid#MainPID=},"* ]] &&
        systemctl is-active --quiet "$SOCKS5_SERVICE"; then
      return 0
    fi
    sleep 0.25
  done
  colorEcho "$RED" " SOCKS5 未监听 TCP $port，请查看 journalctl -u $SOCKS5_SERVICE" >&2
  return 1
}

# 清理 SOCKS5 服务、专用账号和安装文件，供卸载与安装回滚共用
socks5_remove(){
  local port=$1
  if [[ -f $SOCKS5_SERVICE_FILE ]]; then
    systemctl stop "$SOCKS5_SERVICE" && systemctl disable "$SOCKS5_SERVICE" || return 1
  fi
  if [[ -n $port ]] && ! socks5_firewall close "$port"; then
    colorEcho "$RED" " 无法移除 SOCKS5 防火墙规则，恢复防火墙服务后可重试卸载" >&2
    return 1
  fi
  if [[ -f $SOCKS5_SERVICE_FILE ]]; then
    rm -f -- "$SOCKS5_SERVICE_FILE" && systemctl daemon-reload || return 1
  fi
  if [[ -f $SOCKS5_DIR/account ]] && id "$SOCKS5_USER" >/dev/null 2>&1; then
    userdel "$SOCKS5_USER" || return 1
  fi
  rm -f -- "$SOCKS5_BIN" "$SOCKS5_CONFIG_FILE" "$SOCKS5_DIR/export-host" "$SOCKS5_DIR/account" &&
    rmdir -- "$SOCKS5_DIR"
}

# 交互式安装独立的 SOCKS5 服务，开启开机自启并打印分享链接
socks5_install() (
  socks5_lock || exit 1
  if [[ -e $SOCKS5_DIR || -L $SOCKS5_DIR || -e $SOCKS5_BIN || -L $SOCKS5_BIN ]] ||
      [[ -e $SOCKS5_SERVICE_FILE || -L $SOCKS5_SERVICE_FILE ]] ||
      systemctl cat "$SOCKS5_SERVICE" >/dev/null 2>&1 || id "$SOCKS5_USER" >/dev/null 2>&1; then
    colorEcho "$RED" " SOCKS5 服务或专用安装路径已存在，请检查安装状态" >&2
    exit 1
  fi

  local port host default_host listen="0.0.0.0" username password sockets work_dir capabilities=
  IFS= read -r -p " 监听端口 [1080]：" port || exit 1
  port=${port:-1080}
  if ! socks5_valid_port "$port"; then
    colorEcho "$RED" " 端口必须为 1 到 65535 的十进制整数" >&2
    exit 1
  fi
  if ! command -v ss >/dev/null; then
    if [[ $PMT == apt ]]; then install_pkg iproute2; else install_pkg iproute; fi
  fi
  sockets=$(ss -ltn "sport = :$port") || exit 1
  if [[ $sockets == *$'\n'* ]]; then
    colorEcho "$RED" " TCP $port 已被占用" >&2
    exit 1
  fi

  default_host=${IP:-}
  if ! normalize_uri_host "$default_host" >/dev/null; then
    default_host=$(curl -4fsS --max-time 5 https://api64.ipify.org) ||
      default_host=$(curl -6fsS --max-time 5 https://api64.ipify.org) || default_host=
  fi
  IFS= read -r -p " 导出链接使用的公网 IP 或域名${default_host:+ [$default_host]}：" host || exit 1
  host=$(normalize_uri_host "${host:-$default_host}") || {
    colorEcho "$RED" " 请输入有效的公网 IP 或域名，地址中无需带端口" >&2
    exit 1
  }
  if [[ -r /proc/net/if_inet6 ]] && IFS= read -r < /proc/net/if_inet6; then
    listen="::"
  elif [[ $host == \[*\] ]]; then
    colorEcho "$RED" " 本机 IPv6 未启用，请使用 IPv4 地址或域名" >&2
    exit 1
  fi

  IFS= read -r -p " SOCKS5 用户名 [socks5]：" username || exit 1
  username=${username:-socks5}
  IFS= read -rs -p " SOCKS5 密码 [留空自动生成]：" password || exit 1
  printf '\n'
  if [[ -z $password ]]; then
    local PASSWORD
    gen_password
    password=$PASSWORD
  fi
  if ! socks5_valid_credential "$username" || ! socks5_valid_credential "$password"; then
    colorEcho "$RED" " 用户名和密码须为 1 到 255 字节的文本" >&2
    exit 1
  fi

  install_pkg jq unzip
  work_dir=$(mktemp -d) || exit 1
  local reserved=0 status
  # 退出时清除下载文件，并回滚已创建的服务资源
  trap 'status=$?; rm -rf -- "$work_dir"; if (( status != 0 && reserved )); then socks5_remove "$port"; fi; exit "$status"' EXIT
  # 将中断和终止信号转换为退出状态，以触发安装回滚
  trap 'exit 130' INT
  trap 'exit 143' TERM
  if ! socks5_download "$work_dir"; then
    colorEcho "$RED" " 下载或校验 SOCKS5 内核失败" >&2
    exit 1
  fi
  mkdir -m 0750 -- "$SOCKS5_DIR" || exit 1
  reserved=1
  useradd --system --user-group --no-create-home --shell /sbin/nologin "$SOCKS5_USER" || exit 1
  touch "$SOCKS5_DIR/account" || { userdel "$SOCKS5_USER"; exit 1; }
  chgrp "$SOCKS5_USER" "$SOCKS5_DIR" &&
    install -m 0755 -- "$work_dir/v2ray" "$SOCKS5_BIN" || exit 1

  umask 077
  printf '%s\n' "$host" > "$SOCKS5_DIR/export-host" || exit 1
  printf '%s\n%s' "$username" "$password" | jq -Rs --arg listen "$listen" --argjson port "$port" '
    split("\n") as $credentials |
    {log: {loglevel: "warning"},
     inbounds: [{listen: $listen, port: $port, protocol: "socks",
                 settings: {auth: "password", udp: false,
                            accounts: [{user: $credentials[0], pass: $credentials[1]}]}}],
     outbounds: [{protocol: "freedom"}]}' > "$SOCKS5_CONFIG_FILE" || exit 1
  chgrp "$SOCKS5_USER" "$SOCKS5_CONFIG_FILE" && chmod 0640 "$SOCKS5_CONFIG_FILE" &&
    "$SOCKS5_BIN" test -format json -c "$SOCKS5_CONFIG_FILE" || exit 1

  if (( port < 1024 )); then
    capabilities=$'CapabilityBoundingSet=CAP_NET_BIND_SERVICE\nAmbientCapabilities=CAP_NET_BIND_SERVICE'
  fi
  cat > "$SOCKS5_SERVICE_FILE" <<EOF || exit 1
[Unit]
Description=SOCKS5 Proxy Server
After=network.target nss-lookup.target

[Service]
Type=simple
User=$SOCKS5_USER
NoNewPrivileges=true
PrivateTmp=true
ProtectSystem=full
ProtectHome=true
$capabilities
ExecStart=$SOCKS5_BIN run -format json -c $SOCKS5_CONFIG_FILE
Restart=on-failure

[Install]
WantedBy=multi-user.target
EOF
  chmod 0644 "$SOCKS5_SERVICE_FILE" && systemctl daemon-reload &&
    systemctl enable "$SOCKS5_SERVICE" && systemctl start "$SOCKS5_SERVICE" && socks5_wait_listening "$port" &&
    socks5_firewall open "$port" "$listen" || exit 1
  # 服务已就绪，安装回滚到此结束
  reserved=0
  colorEcho "$GREEN" " SOCKS5 已启动，监听 TCP $port"
  colorEcho "$BLUE" " SOCKS5 分享链接："
  socks5_export || colorEcho "$YELLOW" " 导出失败，请使用菜单 38 或 socks5-export 重试" >&2
)

# 显示 SOCKS5 的安装和运行状态
socks5_status(){
  if [[ ! -f $SOCKS5_SERVICE_FILE || ! -r $SOCKS5_CONFIG_FILE || ! -x $SOCKS5_BIN ]]; then
    colorEcho "$YELLOW" "未安装或安装不完整"
  elif systemctl is-active --quiet "$SOCKS5_SERVICE"; then
    colorEcho "$GREEN" "运行中"
  else
    colorEcho "$YELLOW" "未运行"
  fi
}

# 启动、停止或重启独立服务，并在启动后检查监听端口
socks5_control() (
  local operation=$1 port
  socks5_lock || exit 1
  if [[ ! -f $SOCKS5_SERVICE_FILE || ! -r $SOCKS5_CONFIG_FILE || ! -x $SOCKS5_BIN ]]; then
    colorEcho "$RED" " SOCKS5 未完整安装" >&2
    exit 1
  fi
  if [[ $operation == stop ]]; then
    systemctl stop "$SOCKS5_SERVICE"
  else
    port=$(jq -er '.inbounds[0].port' "$SOCKS5_CONFIG_FILE") && socks5_valid_port "$port" &&
      systemctl "$operation" "$SOCKS5_SERVICE" && socks5_wait_listening "$port"
  fi
)

# 卸载独立的 SOCKS5 服务
socks5_uninstall() (
  local port=
  socks5_lock || exit 1
  if [[ ! -d $SOCKS5_DIR ]]; then
    colorEcho "$YELLOW" " SOCKS5 未安装"
    exit 0
  fi
  if [[ -f $SOCKS5_CONFIG_FILE ]]; then
    port=$(jq -er '.inbounds[0].port' "$SOCKS5_CONFIG_FILE") && socks5_valid_port "$port" || exit 1
  fi
  socks5_remove "$port" && colorEcho "$GREEN" " SOCKS5 已卸载"
)

# 读取保存的配置并输出带节点别名的 SOCKS5 链接
socks5_export(){
  local host
  if [[ ! -r $SOCKS5_CONFIG_FILE || ! -r $SOCKS5_DIR/export-host ]]; then
    colorEcho "$RED" " SOCKS5 未安装或缺少导出配置" >&2
    return 1
  fi
  if ! IFS= read -r host < "$SOCKS5_DIR/export-host" || ! host=$(normalize_uri_host "$host"); then
    colorEcho "$RED" " SOCKS5 导出地址无效" >&2
    return 1
  fi
  jq -er --arg host "$host" '
    .inbounds[0] as $inbound | $inbound.settings.accounts[0] as $account |
    if ($inbound.protocol == "socks" and $inbound.settings.auth == "password" and
        ($inbound.port | type == "number" and . >= 1 and . <= 65535 and . == floor) and
        ($account.user | type == "string" and length > 0) and
        ($account.pass | type == "string" and length > 0)) then
      ($host | ltrimstr("[") | rtrimstr("]") | split(".")[0]) as $host_prefix |
      "\($host_prefix)-socks5-\($inbound.port)" as $alias |
      "socks5://\($account.user | @uri):\($account.pass | @uri)@\($host):\($inbound.port)#\($alias | @uri)"
    else error("SOCKS5 配置缺少有效的端口或认证字段") end' "$SOCKS5_CONFIG_FILE"
}

# 检查更新
check_update(){
    get_version
    RETVAL=$?
    if [[ $RETVAL == 1 ]]; then
      colorEcho $BLUE " 有新版本可用：${NEW_VER}"
    fi
}

# 显示代理服务管理菜单并执行用户选择
menu(){
    clear
    get_version
    colorEcho $BLUE "=================================================="
    colorEcho $BLUE "                  代理服务管理                    "
    colorEcho $BLUE "       BBR加速 | V2Ray版本：${CUR_VER}            "
    colorEcho $BLUE "=================================================="

    # 状态信息
    echo -n " V2ray状态："
    v2ray_status_result
    echo -n " Shadowsocks状态："
    ss_status_result
    echo -n " Hysteria2状态："
    hy2_status_result
    echo -n " SOCKS5状态："
    socks5_status

    # V2Ray 安装管理
    echo ""
    colorEcho $YELLOW " —— V2Ray 安装管理 ——"
    colorEcho $GREEN "   1. 安装V2Ray          2. 更新V2ray"
    colorEcho $GREEN "   3. 卸载V2ray"

    # Shadowsocks 安装管理
    echo ""
    colorEcho $YELLOW " —— Shadowsocks 安装管理 ——"
    colorEcho $GREEN "   4. 安装Shadowsocks    5. 卸载Shadowsocks"

    # Hysteria2 安装管理
    echo ""
    colorEcho $YELLOW " —— Hysteria2 安装管理 ——"
    colorEcho $GREEN "   6. 安装Hysteria2      7. 卸载Hysteria2"

    # V2Ray 服务控制
    echo ""
    colorEcho $YELLOW " —— V2Ray 服务控制 ——"
    colorEcho $GREEN "   8. 启动V2ray          9. 重启V2ray"
    colorEcho $GREEN "  10. 停止V2ray"

    # Shadowsocks 服务控制
    echo ""
    colorEcho $YELLOW " —— Shadowsocks 服务控制 ——"
    colorEcho $GREEN "  11. 启动Shadowsocks   12. 重启Shadowsocks"
    colorEcho $GREEN "  13. 停止Shadowsocks"

    # Hysteria2 服务控制
    echo ""
    colorEcho $YELLOW " —— Hysteria2 服务控制 ——"
    colorEcho $GREEN "  14. 启动Hysteria2     15. 重启Hysteria2"
    colorEcho $GREEN "  16. 停止Hysteria2"

    # V2Ray 配置管理
    echo ""
    colorEcho $YELLOW " —— V2Ray 配置管理 ——"
    colorEcho $GREEN "  17. 查看配置          18. 查看日志"
    colorEcho $GREEN "  19. 检查证书状态"

    # Shadowsocks 配置管理
    echo ""
    colorEcho $YELLOW " —— Shadowsocks 配置管理 ——"
    colorEcho $GREEN "  20. 查看配置          21. 查看日志"

    # Hysteria2 配置管理
    echo ""
    colorEcho $YELLOW " —— Hysteria2 配置管理 ——"
    colorEcho $GREEN "  22. 查看配置          23. 查看日志"
    colorEcho $GREEN "  24. 打印Hysteria2分享链接"

    # 端口管理
    echo ""
    colorEcho $YELLOW " —— 端口管理 ——"
    colorEcho $GREEN "  25. 新增V2ray端口     26. 移除V2ray端口"
    colorEcho $GREEN "  27. 新增SS端口        28. 移除SS端口"

    # Clash管理
    echo ""
    colorEcho $YELLOW " —— Clash管理 ——"
    colorEcho $GREEN "  29. 查看版本文件      30. 切换版本"
    colorEcho $GREEN "  31. 清理旧版本        32. 更新Clash配置"

    # SOCKS5 服务管理与配置导出
    echo ""
    colorEcho $YELLOW " —— SOCKS5 管理 ——"
    colorEcho $GREEN "  33. 安装SOCKS5        34. 卸载SOCKS5"
    colorEcho $GREEN "  35. 启动SOCKS5        36. 重启SOCKS5"
    colorEcho $GREEN "  37. 停止SOCKS5        38. 导出SOCKS5配置"

    # 退出
    echo ""
    colorEcho $BLUE "=================================================="
    colorEcho $GREEN "   0. 退出"
    echo ""

  read -p " 请选择操作 [0-38]：" answer
  case $answer in
    0)
      exit 0
      ;;
    1)
      v2ray_install
      ;;
    2)
      update
      ;;
    3)
      v2ray_uninstall
      ;;
    4)
      ss_install
      ;;
    5)
      ss_uninstall
      ;;
    6)
      hy2_install
      ;;
    7)
      hy2_uninstall
      ;;
    8)
      v2ray_start
      ;;
    9)
      v2ray_restart
      ;;
    10)
      v2ray_stop
      ;;
    11)
      ss_start
      ;;
    12)
      ss_restart
      ;;
    13)
      ss_stop
      ;;
    14)
      hy2_start
      ;;
    15)
      hy2_restart
      ;;
    16)
      hy2_stop
      ;;
    17)
      showConfig
      ;;
    18)
      showLog
      ;;
    19)
      check_cert_status
      ;;
    20)
      ss_info
      ;;
    21)
      ss_log
      ;;
    22)
      hy2_info
      ;;
    23)
      hy2_log
      ;;
    24)
      hy2_share_link
      ;;
    25)
      v2ray_add_port
      ;;
    26)
      v2ray_remove_port
      ;;
    27)
      ss_add_port
      ;;
    28)
      ss_remove_port
      ;;
    29)
      list_clash_versions
      ;;
    30)
      switch_clash_version
      ;;
    31)
      cleanup_clash_versions
      ;;
    32)
      update_clash_config
      ;;
    33)
      socks5_install
      ;;
    34)
      socks5_uninstall
      ;;
    35)
      socks5_control start
      ;;
    36)
      socks5_control restart
      ;;
    37)
      socks5_control stop
      ;;
    38)
      socks5_export
      ;;
    *)
      colorEcho $RED " 请输入正确的数字[0-38]"
      exit 1
      ;;
  esac
}

# 主流程
action=${1:-menu}
case $action in
  socks5-*) check_system ;;
  *) check_env; check_system ;;
esac
case $action in
  menu)
    menu
  ;;
  # V2Ray 子命令
  v2ray-install) v2ray_install ;;
  v2ray-update) update ;;
  v2ray-uninstall) v2ray_uninstall ;;
  v2ray-start) v2ray_start ;;
  v2ray-restart) v2ray_restart ;;
  v2ray-stop) v2ray_stop ;;
  v2ray-showConfig) showConfig ;;
  v2ray-showLog) showLog ;;
  v2ray-check_cert_status) check_cert_status ;;
  v2ray-add_port) v2ray_add_port ;;
  v2ray-remove_port) v2ray_remove_port ;;
  # Shadowsocks 子命令
  ss-install) ss_install ;;
  ss-uninstall) ss_uninstall ;;
  ss-start) ss_start ;;
  ss-restart) ss_restart ;;
  ss-stop) ss_stop ;;
  ss-info) ss_info ;;
  ss-log) ss_log ;;
  ss-add_port) ss_add_port ;;
  ss-remove_port) ss_remove_port ;;
  # Hysteria2 子命令
  hy2-install) hy2_install ;;
  hy2-uninstall) hy2_uninstall ;;
  hy2-start) hy2_start ;;
  hy2-restart) hy2_restart ;;
  hy2-stop) hy2_stop ;;
  hy2-info) hy2_info ;;
  hy2-log) hy2_log ;;
  hy2-link) hy2_share_link ;;
  # 独立 SOCKS5 子命令
  socks5-install) socks5_install ;;
  socks5-uninstall) socks5_uninstall ;;
  socks5-start|socks5-restart|socks5-stop) socks5_control "${action#socks5-}" ;;
  socks5-status) socks5_status ;;
  socks5-export) socks5_export ;;
  # 共享 Clash 子命令
  update_clash_config|list_clash_versions|switch_clash_version|cleanup_clash_versions)
    $action
  ;;
  *)
    colorEcho $RED " 参数错误"
    colorEcho $BLUE " 用法: $(basename $0) [menu|v2ray-install|v2ray-update|v2ray-uninstall|v2ray-start|v2ray-restart|v2ray-stop|v2ray-showConfig|v2ray-showLog|v2ray-check_cert_status|v2ray-add_port|v2ray-remove_port|ss-install|ss-uninstall|ss-start|ss-restart|ss-stop|ss-info|ss-log|ss-add_port|ss-remove_port|hy2-install|hy2-uninstall|hy2-start|hy2-restart|hy2-stop|hy2-info|hy2-log|hy2-link|update_clash_config|list_clash_versions|switch_clash_version|cleanup_clash_versions]"
    colorEcho $BLUE " SOCKS5: $(basename "$0") [socks5-install|socks5-uninstall|socks5-start|socks5-restart|socks5-stop|socks5-status|socks5-export]"
  ;;
esac
