#!/bin/bash
# 脚本作用：检查多个证书目录下所有 .pem 证书，快到期自动更新，
# 并将续期失败域名及剩余天数汇总发送单封邮件通知

# 依赖：acme.sh、openssl
# 定时任务：每 3 天执行一次
# crontab -e
# 0 3 * * * /root/v2ray_script/check_update_cert.sh >> /var/log/check_update_cert.log 2>&1

# ---------- 配置区域 ----------
CERT_DIRS=("/etc/nginx/ssl" "/etc/v2ray/")                          # 证书目录
BACKUP_DIR="/root/ssl"                                              # 备份目录
ACME_HOME="/root/.acme.sh"                                          # acme.sh 安装目录
RELOAD_CMD="systemctl restart nginx && systemctl restart v2ray"     # 更新证书后执行的命令
EXP_DAYS=30                                                         # 剩余天数阈值
ADMIN_EMAIL="${ADMIN_EMAIL:-}"                                                      # 部署到 cron 前填写你自己的可收信邮箱，留空仅记录日志
# --------------------------------

# 确保备份目录存在
mkdir -p "$BACKUP_DIR"

# 用于存储续期失败域名和剩余天数
FAILED_DOMAINS=()

# 遍历所有证书目录
for DIR in "${CERT_DIRS[@]}"; do
    [ -d "$DIR" ] || continue

    echo "[`date '+%Y-%m-%d %H:%M:%S'`] 开始检查目录：$DIR"

    # 遍历目录下所有 .pem 文件
    for CERT_FILE in "$DIR"/*.pem; do
        [ -e "$CERT_FILE" ] || continue
        DOMAIN=$(basename "$CERT_FILE" .pem)

        # 获取剩余天数
        DAYS_LEFT=$(openssl x509 -enddate -noout -in "$CERT_FILE" | cut -d= -f2 | xargs -I{} date -d {} +%s)
        NOW=$(date +%s)
        DAYS_LEFT=$(( (DAYS_LEFT - NOW) / 86400 ))

        echo "[`date '+%Y-%m-%d %H:%M:%S'`] $DOMAIN 剩余有效天数: $DAYS_LEFT"

        if [ "$DAYS_LEFT" -le "$EXP_DAYS" ]; then
            echo "[`date '+%Y-%m-%d %H:%M:%S'`] $DOMAIN 证书快到期，开始更新..."

            "$ACME_HOME/acme.sh" --renew -d "$DOMAIN" --home "$ACME_HOME" --install-cert \
                --key-file "$DIR/$DOMAIN.key" \
                --fullchain-file "$DIR/$DOMAIN.pem" \
                --reloadcmd "cp -f $DIR/$DOMAIN.key $BACKUP_DIR && cp -f $DIR/$DOMAIN.pem $BACKUP_DIR && $RELOAD_CMD"

            if [ $? -ne 0 ]; then
                echo "[`date '+%Y-%m-%d %H:%M:%S'`] $DOMAIN 续期失败"
                FAILED_DOMAINS+=("$DOMAIN (剩余天数: $DAYS_LEFT)")
            else
                echo "[`date '+%Y-%m-%d %H:%M:%S'`] $DOMAIN 证书更新完成"
            fi
        else
            echo "[`date '+%Y-%m-%d %H:%M:%S'`] $DOMAIN 证书仍有效，无需更新"
        fi
    done
done

# 配置了收件人时，汇总发送续期失败通知
if [ ${#FAILED_DOMAINS[@]} -gt 0 ] && [ -n "$ADMIN_EMAIL" ]; then
    MAIL_SUBJECT="SSL 证书续期失败通知"
    MAIL_BODY="以下域名的 SSL 证书续期失败，请尽快处理：\n\n"
    for D in "${FAILED_DOMAINS[@]}"; do
        MAIL_BODY+="$D\n"
    done
    if printf 'Subject: %s\n\n%b\n' "$MAIL_SUBJECT" "$MAIL_BODY" | sendmail "$ADMIN_EMAIL"; then
        echo "[`date '+%Y-%m-%d %H:%M:%S'`] 已将续期失败通知交给邮件服务"
    else
        echo "[`date '+%Y-%m-%d %H:%M:%S'`] 续期失败通知邮件发送失败"
    fi
fi
