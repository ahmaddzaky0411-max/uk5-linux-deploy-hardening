#!/usr/bin/env bash
# ==============================================================================
# 02_install_deps.sh - Non-interactive package installation & MariaDB hardening
# ==============================================================================
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"

DB_NAME="${DB_NAME:-webapp_db}"
DB_USER="${DB_USER:-webapp_user}"
DB_PASS="${DB_PASS:?DB_PASS must be set in .env}"
DB_ROOT_PASS="${DB_ROOT_PASS:?DB_ROOT_PASS must be set in .env}"

log_info() {
    printf '[INFO] [02_install_deps] %s\n' "$1"
}

detect_os_family() {
    if [[ -n "${OS_FAMILY:-}" ]]; then
        printf '%s' "${OS_FAMILY}"
        return 0
    fi
    if [[ ! -r /etc/os-release ]]; then
        printf 'Cannot read /etc/os-release\n' >&2
        return 1
    fi
    # shellcheck source=/dev/null
    source /etc/os-release
    case "${ID:-}" in
        ubuntu|debian)
            printf 'debian'
            ;;
        rhel|almalinux|rocky|centos|ol)
            printf 'rhel'
            ;;
        *)
            if [[ "${ID_LIKE:-}" == *"debian"* ]]; then
                printf 'debian'
            elif [[ "${ID_LIKE:-}" == *"rhel"* ]] || [[ "${ID_LIKE:-}" == *"fedora"* ]]; then
                printf 'rhel'
            else
                printf 'Unsupported distribution: %s\n' "${ID:-unknown}" >&2
                return 1
            fi
            ;;
    esac
}

FAMILY="$(detect_os_family)"
log_info "Detected OS family: ${FAMILY}"

# 1. Install required packages non-interactively
if [[ "${FAMILY}" == "debian" ]]; then
    export DEBIAN_FRONTEND=noninteractive
    log_info "Updating apt cache and installing packages..."
    apt-get update -y
    apt-get install -y \
        nginx \
        mariadb-server \
        python3 \
        gettext-base \
        firewalld \
        curl \
        logrotate
    MARIADB_CNF_DEST="/etc/mysql/mariadb.conf.d/99-hardening.cnf"
elif [[ "${FAMILY}" == "rhel" ]]; then
    log_info "Installing packages via dnf..."
    dnf install -y \
        nginx \
        mariadb-server \
        python3 \
        gettext \
        firewalld \
        curl \
        logrotate
    MARIADB_CNF_DEST="/etc/my.cnf.d/99-hardening.cnf"
fi

# 2. Deploy MariaDB hardening config
MARIADB_CNF_SRC="${PROJECT_ROOT}/configs/database.cnf"
mkdir -p "$(dirname "${MARIADB_CNF_DEST}")"
if ! cmp -s "${MARIADB_CNF_SRC}" "${MARIADB_CNF_DEST}" 2>/dev/null; then
    log_info "Deploying MariaDB hardening configuration to '${MARIADB_CNF_DEST}'..."
    install -m 0644 -o root -g root "${MARIADB_CNF_SRC}" "${MARIADB_CNF_DEST}"
    MARIADB_NEEDS_RESTART=1
else
    log_info "MariaDB hardening configuration is already up to date."
    MARIADB_NEEDS_RESTART=0
fi

# 3. Enable and start MariaDB
systemctl enable --now mariadb
if [[ "${MARIADB_NEEDS_RESTART}" -eq 1 ]]; then
    log_info "Restarting MariaDB to apply configuration..."
    systemctl restart mariadb
fi

# 4. Automated MariaDB SQL Hardening (Idempotent)
MYSQL_BIN="mariadb"
if ! command -v "${MYSQL_BIN}" >/dev/null 2>&1; then
    MYSQL_BIN="mysql"
fi

run_mysql_root() {
    if "${MYSQL_BIN}" -u root -e "SELECT 1;" >/dev/null 2>&1; then
        "${MYSQL_BIN}" -u root "$@"
    else
        MYSQL_PWD="${DB_ROOT_PASS}" "${MYSQL_BIN}" -u root "$@"
    fi
}

log_info "Applying automated MariaDB SQL hardening..."
CURRENT_HOST="$(hostname)"

run_mysql_root <<SQL
-- Remove anonymous users safely across MariaDB versions
DROP USER IF EXISTS ''@'localhost';
DROP USER IF EXISTS ''@'127.0.0.1';
DROP USER IF EXISTS ''@'${CURRENT_HOST}';

-- Remove test database and privileges
DROP DATABASE IF EXISTS test;
DELETE FROM mysql.db WHERE Db='test' OR Db='test\\_%';

-- Ensure root cannot login remotely without localhost
DELETE FROM mysql.user WHERE User='root' AND Host NOT IN ('localhost', '127.0.0.1', '::1');

-- Create application database and localhost-only user idempotently
CREATE DATABASE IF NOT EXISTS \`${DB_NAME}\` CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;
CREATE USER IF NOT EXISTS '${DB_USER}'@'127.0.0.1' IDENTIFIED BY '${DB_PASS}';
ALTER USER '${DB_USER}'@'127.0.0.1' IDENTIFIED BY '${DB_PASS}';
GRANT ALL PRIVILEGES ON \`${DB_NAME}\`.* TO '${DB_USER}'@'127.0.0.1';

FLUSH PRIVILEGES;
SQL

log_info "Dependency installation and MariaDB hardening complete."
