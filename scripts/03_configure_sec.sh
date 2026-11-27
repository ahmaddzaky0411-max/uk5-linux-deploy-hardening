#!/usr/bin/env bash
# ==============================================================================
# 03_configure_sec.sh - CIS Level 1 Hardening, Firewalld, SELinux, Logrotate & FIM
# ==============================================================================
set -euo pipefail

APP_USER="${APP_USER:-webapp}"
APP_DIR="${APP_DIR:-/opt/webapp}"
LOG_DIR="${LOG_DIR:-/var/log/webapp}"

log_info() {
    printf '[INFO] [03_configure_sec] %s\n' "$1"
}

# ------------------------------------------------------------------------------
# 1. CIS Level 1: Disable legacy/insecure services
# ------------------------------------------------------------------------------
INSECURE_SERVICES=(
    "telnet.socket"
    "rsh.socket"
    "rexec.socket"
    "tftp.socket"
    "avahi-daemon.service"
    "avahi-daemon.socket"
)

log_info "Disabling legacy and insecure services..."
for svc in "${INSECURE_SERVICES[@]}"; do
    if systemctl list-unit-files "${svc}" >/dev/null 2>&1; then
        systemctl disable --now "${svc}" >/dev/null 2>&1 || true
        systemctl mask "${svc}" >/dev/null 2>&1 || true
        log_info "Disabled & masked ${svc}"
    fi
done

# ------------------------------------------------------------------------------
# 2. CIS Level 1: Critical file permissions
# ------------------------------------------------------------------------------
log_info "Enforcing permissions on critical system files..."
if [[ -f /etc/shadow ]]; then
    chown root:root /etc/shadow
    chmod 0600 /etc/shadow
fi

if [[ -f /etc/sudoers ]]; then
    chown root:root /etc/sudoers
    chmod 0440 /etc/sudoers
fi

# ------------------------------------------------------------------------------
# 3. CIS Level 1: Lock default non-login system accounts
# ------------------------------------------------------------------------------
DEFAULT_SYSTEM_ACCOUNTS=(
    "games"
    "lp"
    "uucp"
    "ftp"
    "news"
    "operator"
    "nobody"
)

log_info "Locking default system accounts..."
for acct in "${DEFAULT_SYSTEM_ACCOUNTS[@]}"; do
    if id -u "${acct}" >/dev/null 2>&1; then
        usermod -L "${acct}" >/dev/null 2>&1 || true
        usermod -s /sbin/nologin "${acct}" >/dev/null 2>&1 || true
    fi
done

# ------------------------------------------------------------------------------
# 4. Firewalld Configuration (zone public: allow http, https, ssh; block 3306, 8000)
# ------------------------------------------------------------------------------
log_info "Configuring firewalld (zone: public)..."
systemctl enable --now firewalld

firewall-cmd --set-default-zone=public >/dev/null 2>&1 || true

for allowed_svc in http https ssh; do
    firewall-cmd --permanent --zone=public --add-service="${allowed_svc}" >/dev/null
done

# Remove any accidental exposure of database or internal app ports
firewall-cmd --permanent --zone=public --remove-service=mysql >/dev/null 2>&1 || true
firewall-cmd --permanent --zone=public --remove-port=3306/tcp >/dev/null 2>&1 || true
firewall-cmd --permanent --zone=public --remove-port=8000/tcp >/dev/null 2>&1 || true

# Explicitly block ports 3306 and 8000 via rich rules
for blocked_port in 3306 8000; do
    RULE="rule family=\"ipv4\" port port=\"${blocked_port}\" protocol=\"tcp\" reject"
    if ! firewall-cmd --permanent --zone=public --query-rich-rule="${RULE}" >/dev/null 2>&1; then
        firewall-cmd --permanent --zone=public --add-rich-rule="${RULE}" >/dev/null
    fi
done

firewall-cmd --reload >/dev/null
log_info "Firewalld rules applied."

# ------------------------------------------------------------------------------
# 5. SELinux Enforcement (if available)
# ------------------------------------------------------------------------------
if command -v getenforce >/dev/null 2>&1; then
    SE_STATUS="$(getenforce || true)"
    if [[ "${SE_STATUS}" != "Disabled" ]]; then
        log_info "Enforcing SELinux mode..."
        setenforce 1 || true
        if command -v setsebool >/dev/null 2>&1; then
            setsebool -P httpd_can_network_connect 1 || true
        fi
    else
        log_info "SELinux is disabled in kernel/config; skipping setenforce."
    fi
else
    log_info "SELinux tools not present; skipping."
fi

# ------------------------------------------------------------------------------
# 6. Logrotate Configuration (30-day retention)
# ------------------------------------------------------------------------------
LOGROTATE_CONF="/etc/logrotate.d/webapp_stack"
log_info "Configuring 30-day logrotate policy at '${LOGROTATE_CONF}'..."
cat <<EOF > "${LOGROTATE_CONF}"
${LOG_DIR}/*.log /var/log/nginx/webapp_*.log {
    daily
    missingok
    rotate 30
    compress
    delaycompress
    notifempty
    create 0640 ${APP_USER} ${APP_USER}
    sharedscripts
    postrotate
        systemctl reload nginx >/dev/null 2>&1 || true
    endscript
}
EOF
chmod 0644 "${LOGROTATE_CONF}"

# ------------------------------------------------------------------------------
# 7. File Integrity Monitoring (FIM) with sha256sum & Hourly Cron
# ------------------------------------------------------------------------------
FIM_SCRIPT="/usr/local/sbin/webapp_fim.sh"
FIM_BASELINE="/var/lib/webapp_fim.sha256"
FIM_CRON="/etc/cron.d/webapp_fim"

log_info "Installing File Integrity Monitoring (FIM)..."
cat <<EOF > "${FIM_SCRIPT}"
#!/usr/bin/env bash
set -euo pipefail

BASELINE="${FIM_BASELINE}"
LOG_FILE="/var/log/webapp_fim.log"

if [[ ! -f "\${BASELINE}" ]]; then
    exit 0
fi

if ! sha256sum -c --quiet "\${BASELINE}" >> "\${LOG_FILE}" 2>&1; then
    logger -t webapp-fim "ALERT: File integrity check failed! Review \${LOG_FILE}"
fi
EOF
chmod 0750 "${FIM_SCRIPT}"

# Build/refresh baseline of critical files
FIM_TARGETS=(
    "/etc/passwd"
    "/etc/group"
    "/etc/shadow"
    "/etc/sudoers"
    "/etc/systemd/system/webapp.service"
    "${APP_DIR}/app.py"
)

for optional_file in /etc/nginx/conf.d/webapp.conf /etc/nginx/sites-available/webapp.conf /etc/ssh/sshd_config; do
    if [[ -f "${optional_file}" ]]; then
        FIM_TARGETS+=("${optional_file}")
    fi
done

: > "${FIM_BASELINE}"
for target in "${FIM_TARGETS[@]}"; do
    if [[ -f "${target}" ]]; then
        sha256sum "${target}" >> "${FIM_BASELINE}"
    fi
done
chmod 0600 "${FIM_BASELINE}"

cat <<EOF > "${FIM_CRON}"
# Hourly File Integrity Monitoring check for UK5 hardened stack
0 * * * * root ${FIM_SCRIPT}
EOF
chmod 0644 "${FIM_CRON}"

log_info "Security hardening, logrotate, and FIM setup complete."
