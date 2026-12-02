#!/bin/bash
# shadowsocks安装脚本
# 该脚本基于shadowsocks-rust
# shadowsocks-rust是Shadowsocks的Rust实现版本，相比原版Python实现，它在性能和资源占用上有所优化。
# https://github.com/shadowsocks/shadowsocks-rust

RED="\033[91m"      # Error message
GREEN="\033[92m"    # Success message
YELLOW="\033[93m"   # Warning message
BLUE="\033[94m"     # Info message
PLAIN='\033[0m'

# clash配置
CLASH_CONFIG_PATH="/usr/share/nginx/clash/config.yml"
CLASH_NGINX_CONFIG="/etc/nginx/conf.d/clash-subscription.conf"

# 自定义输出
colorEcho() {
    # shellcheck disable=SC2145
    echo -e "${1}${@:2}${PLAIN}"
}

# v4 v6 IP
check_v4_v6(){
  v6=$(curl -s6m8 api64.ipify.org -k)
  v4=$(curl -s4m8 api64.ipify.org -k)
  if [[ $v4 = "" ]]; then
    colorEcho $RED " 检查到您的VPS不支持IPv4,请更换VPS"
    exit 1
  fi
  IP=$v4
}

colorEcho $YELLOW "正在检查VPS的IP配置环境, 请稍等..."
# 检查是否为IPv4,不支持IPv6
check_v4_v6

# 检查系统架构
archAffix(){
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

# shadowsocks版本
# 避免shadowsocks编译时的GLIBC版本比当前系统的GLIBC更高,固定一个版本号；需要新版本的可以修改版本号
SS_VERSION="v1.22.0"
SS_DOWNLOAD_LINK="https://github.com/shadowsocks/shadowsocks-rust/releases/download/$SS_VERSION/shadowsocks-$SS_VERSION.$(archAffix)"

SS_CONFIG_FILE="/etc/shadowsocks/config.json"
SS_SERVICE_FILE="/etc/systemd/system/shadowsocks-rust.service"
OS=$(hostnamectl | grep -i system | cut -d: -f2)

# 系统检查
check_system(){
  colorEcho $BLUE " 当前系统：$OS"
  if [[ $(id -u) -ne "0" ]]; then
      colorEcho $RED "请以root身份执行该脚本"
      exit 1
  fi
  # 系统服务管理器检测
  if ! res=$(which systemctl 2>/dev/null); then
      colorEcho $RED "系统版本过低，请升级到最新版本"
      exit 1
  fi
}

# 防火墙处理
setFirewall(){
    systemctl status firewalld > /dev/null 2>&1
    if [[ $? -eq 0 ]]; then
        firewall-cmd --permanent --add-port=${PORT}/tcp
        firewall-cmd --permanent --add-port=${PORT}/udp
        firewall-cmd --reload
    else
        iptables -C INPUT -p tcp --dport ${PORT} -j ACCEPT 2>/dev/null || iptables -I INPUT -p tcp --dport ${PORT} -j ACCEPT
        iptables -C INPUT -p udp --dport ${PORT} -j ACCEPT 2>/dev/null || iptables -I INPUT -p udp --dport ${PORT} -j ACCEPT
    fi
}

# 开放防火墙端口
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

# 获取用户输入
getData(){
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
install(){
  getData
  # 确保jq已安装
  install_jq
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
    setFirewall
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
          info
    fi
}

# 卸载
uninstall(){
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

# 安装jq
install_jq(){
  if which jq &>/dev/null; then
    return
  fi
  colorEcho $BLUE " 安装jq..."
  if which apt &>/dev/null; then
    apt install -y jq
  elif which yum &>/dev/null; then
    yum install -y jq
  else
    colorEcho $RED " 无法检测包管理器，请手动安装jq"
    return 1
  fi
  if [[ $? -ne 0 ]]; then
    colorEcho $RED " jq安装失败"
    return 1
  fi
  colorEcho $GREEN " jq安装成功"
}

# 安装yq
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

# 新增端口
add_port(){
  res=$(ss_status)
  if [[ $res -lt 1 ]]; then
    colorEcho $RED " Shadowsocks未安装，请先安装！"
    return
  fi

  install_jq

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
  restart
  colorEcho $GREEN " 端口 $NEW_PORT 添加成功"
  # 更新Clash配置
  update_clash_config
}

# 移除端口
remove_port(){
  res=$(ss_status)
  if [[ $res -lt 1 ]]; then
    colorEcho $RED " Shadowsocks未安装，请先安装！"
    return
  fi

  install_jq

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
  restart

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

# 使用本机 IPv4 配置订阅托管，重载失败时恢复先前配置
configure_clash_nginx() (
  local host=$1 work_dir
  local managed_comment='# 由代理管理脚本生成的 Clash 订阅站点'
  [[ $host =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]] && command -v nginx >/dev/null || return 1
  if [[ -f $CLASH_NGINX_CONFIG ]] && ! grep -Fxq "$managed_comment" "$CLASH_NGINX_CONFIG"; then
    return 1
  fi
  work_dir=$(mktemp -d "${CLASH_NGINX_CONFIG}.XXXXXXXX") || return 1
  # 退出时清理待写入文件和配置备份
  trap 'rm -f -- "$work_dir/config" "$work_dir/previous"; rmdir -- "$work_dir"' EXIT
  cat > "$work_dir/config" <<EOF || return 1
$managed_comment
server {
    listen 80;
    server_name $host;
    root ${CLASH_CONFIG_PATH%/*};
    location / { index index.html; }
    location /clash/ { alias ${CLASH_CONFIG_PATH%/*}/; }
}
EOF
  if cmp -s -- "$work_dir/config" "$CLASH_NGINX_CONFIG"; then
    systemctl is-active --quiet nginx
    return
  fi
  if [[ -f $CLASH_NGINX_CONFIG ]]; then
    cp -p -- "$CLASH_NGINX_CONFIG" "$work_dir/previous" || return 1
  fi
  mv -f -- "$work_dir/config" "$CLASH_NGINX_CONFIG" || return 1
  if nginx -t && systemctl reload nginx; then
    return 0
  fi
  if [[ -f $work_dir/previous ]]; then
    mv -f -- "$work_dir/previous" "$CLASH_NGINX_CONFIG"
  else
    rm -f -- "$CLASH_NGINX_CONFIG"
  fi
  return 1
)

# 更新 Clash 节点并用本机 IPv4 发布订阅地址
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

  # 确保jq可用
  install_jq
  if [[ $? -ne 0 ]]; then
    colorEcho $RED " jq未安装，跳过Clash配置更新"
    return
  fi

  # 遍历所有SS server
  local index=0
  local added_count=0
  local server_count
  server_count=$(jq '.servers | length' $SS_CONFIG_FILE)

  while [[ $index -lt $server_count ]]; do
    local port password method
    port=$(jq -r ".servers[$index].server_port" $SS_CONFIG_FILE)
    password=$(jq -r ".servers[$index].password" $SS_CONFIG_FILE)
    method=$(jq -r ".servers[$index].method" $SS_CONFIG_FILE)

    # 生成代理名称
    local name="ss-${port}"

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
  type: ss
  server: $IP
  port: $port
  cipher: $method
  password: "$password"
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

  # 更新符号链接指向今天的版本
  if [[ $added_count -gt 0 ]]; then
    if [[ ! -L "$CLASH_CONFIG_PATH" ]]; then
      rm -f "$CLASH_CONFIG_PATH"
    fi
    ln -sf "$today_versioned" "$CLASH_CONFIG_PATH"
    colorEcho $GREEN " Clash配置更新完成，共添加 $added_count 个代理"
  fi

  if configure_clash_nginx "$IP"; then
    colorEcho $BLUE " Clash订阅地址: http://$IP/clash/config.yml"
  else
    colorEcho $YELLOW " Nginx 托管未就绪，Clash 配置文件：$CLASH_CONFIG_PATH"
  fi
}

# 查看Clash版本文件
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

# 切换Clash版本
switch_clash_version(){
  if [[ ! -f $CLASH_CONFIG_PATH ]]; then
    colorEcho $RED " Clash配置文件不存在"
    return
  fi

  list_clash_versions

  local clash_dir="/usr/share/nginx/clash"
  local files
  # shellcheck disable=SC2207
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
  systemctl reload nginx 2>/dev/null
  colorEcho $GREEN " 已切换到 $(basename "$target")"
}

# 清理Clash旧版本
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

# 查看信息
info(){
    res=$(ss_status)
    if [[ $res -eq 0 ]]; then
        colorEcho $RED " 未安装"
        exit 1
    fi

    install_jq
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

# 启动
start(){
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

# 停止
stop(){
    res=$(ss_status)
    if [[ $res -eq 0 ]]; then
        colorEcho $RED " Shadowsocks未安装，请先安装！"
        return
    fi
    systemctl stop shadowsocks-rust
    colorEcho $GREEN " 停止成功"
}

# 重启
restart(){
    res=$(ss_status)
    if [[ $res -eq 0 ]]; then
        colorEcho $RED " Shadowsocks未安装，请先安装！"
        return
    fi
    stop
    start
}

# 查看日志
log(){
    res=$(ss_status)
    if [[ $res -eq 0 ]]; then
        colorEcho $RED " Shadowsocks未安装，请先安装！"
        return
    fi
    # -x: 显示日志条目的额外解释信息
    # -e: 跳转到日志的末尾
    # -n: 显示最新的日志条目（默认显示10条）
    # -u: 指定 unit 名称（即服务名称）
    # --no-pager: 不启用分页显示
    journalctl -xen -u shadowsocks-rust --no-pager
}

# 菜单
menu(){
    clear
    colorEcho $BLUE "=================================================="
    colorEcho $BLUE "             Shadowsocks一键安装                  "
    colorEcho $BLUE "           脚本基于shadowsocks-rust               "
    colorEcho $BLUE "=================================================="
    colorEcho $BLUE " —— 安装管理 ——                                   "
    colorEcho $GREEN "   1. 安装             2. 卸载                    "
    colorEcho $BLUE " —— 服务控制 ——                                   "
    colorEcho $GREEN "   3. 启动             4. 停止           5. 重启  "
    colorEcho $BLUE " —— 配置管理 ——                                   "
    colorEcho $GREEN "   6. 查看配置         7. 查看日志                "
    colorEcho $BLUE " —— 端口管理 ——                                   "
    colorEcho $GREEN "   8. 新增端口         9. 移除端口                "
    colorEcho $BLUE " —— Clash管理 ——                                 "
    colorEcho $GREEN "  10. 查看版本文件    11. 切换版本                "
    colorEcho $GREEN "  12. 清理旧版本      13. 更新Clash配置           "
    colorEcho $BLUE "=================================================="
    colorEcho $GREEN "   0. 退出                                        "
    colorEcho $BLUE "=================================================="
    echo -n " 当前状态："
    ss_status_result
    echo ""

    read -p " 请选择操作[0-13]: " answer
    case $answer in
        1)
          install
          ;;
        2)
          uninstall
          ;;
        3)
          start
          ;;
        4)
          stop
          ;;
        5)
          restart
          ;;
        6)
          info
          ;;
        7)
          log
          ;;
        8)
          add_port
          ;;
        9)
          remove_port
          ;;
        10)
          list_clash_versions
          ;;
        11)
          switch_clash_version
          ;;
        12)
          cleanup_clash_versions
          ;;
        13)
          update_clash_config
          ;;
        0)
          exit 0
          ;;
        *)
          colorEcho $RED " 请输入正确的数字[0-13]"
          exit 1
          ;;
    esac
}

# 主流程
check_system
action=$1
[[ -z $1 ]] && action=menu
case "$action" in
    menu|install|uninstall|info|start|stop|restart|log|add_port|remove_port|update_clash_config|list_clash_versions|switch_clash_version|cleanup_clash_versions)
        $action
        ;;
    *)
        colorEcho $RED " 参数错误！"
        colorEcho $BLUE " 用法：$(basename $0) [menu|install|uninstall|info|start|stop|restart|log|add_port|remove_port|update_clash_config|list_clash_versions|switch_clash_version|cleanup_clash_versions]"
        ;;
esac
