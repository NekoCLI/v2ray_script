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
# 自定义输出
colorEcho() {
    echo -e "${1}${@:2}${PLAIN}"
}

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
SS_SERVICE_FILE="/etc/systemd/system/shadowsocks.service"

# 安装shadowsocks-rust
install(){
  rm -rf /tmp/shadowsocks-rust
  mkdir -p /tmp/shadowsocks-rust
  colorEcho $BLUE " 下载shadowsocks-rust： $SS_DOWNLOAD_LINK"
  curl -sSL -H "Cache-Control: no-cache" -o /tmp/shadowsocks-rust/shadowsocks.tar.xz $SS_DOWNLOAD_LINK
  if [[ $? -ne 0 ]]; then
    colorEcho $RED " 下载shadowsocks-rust失败，请检查服务器网络设置"
    exit 1
  fi
}

install


