#!/usr/bin/env bash
# ==============================================================================
# health_check.sh - Automated Smoke & Security Verification Test
# Returns exit 0 if all checks pass, exit 1 if any check fails.
# ==============================================================================
set -euo pipefail

FAILED=0

pass() {
    printf '[PASS] %s\n' "$1"
}

fail() {
    printf '[FAIL] %s\n' "$1" >&2
    FAILED=1
}

# 1. Check HTTP 200 from Nginx reverse proxy on localhost
HTTP_CODE="$(curl -s -o /dev/null -w '%{http_code}' http://127.0.0.1/ || printf '000')"
if [[ "${HTTP_CODE}" == "200" ]]; then
    pass "HTTP endpoint http://127.0.0.1/ returned 200 OK"
else
    fail "HTTP endpoint http://127.0.0.1/ returned ${HTTP_CODE} (expected 200)"
fi

# 2. Check webapp.service active status
if systemctl is-active --quiet webapp.service; then
    pass "systemd unit webapp.service is active"
else
    fail "systemd unit webapp.service is NOT active"
fi

# 3. Check MariaDB ping
PING_BIN="mariadb-admin"
if ! command -v "${PING_BIN}" >/dev/null 2>&1; then
    PING_BIN="mysqladmin"
fi

if "${PING_BIN}" ping --silent >/dev/null 2>&1; then
    pass "MariaDB is alive and responding to ping"
else
    fail "MariaDB ping failed"
fi

# 4. Ensure port 3306 is NOT listening on 0.0.0.0 or ::
if ss -tuln | grep -qE '(0\.0\.0\.0|\*|\[::\]):3306\b'; then
    fail "Port 3306 is exposed on all interfaces (0.0.0.0 or ::)"
else
    pass "Port 3306 is not exposed on public interfaces"
fi

# 5. Check Swap usage (< 500 MB)
SWAP_USED_MB="$(free -m | awk '/^Swap:/ {print $3}')"
if [[ -z "${SWAP_USED_MB}" ]]; then
    SWAP_USED_MB=0
fi

if [[ "${SWAP_USED_MB}" -lt 500 ]]; then
    pass "Swap usage is ${SWAP_USED_MB} MB (< 500 MB threshold)"
else
    fail "Swap usage is ${SWAP_USED_MB} MB (>= 500 MB threshold)"
fi

if [[ "${FAILED}" -ne 0 ]]; then
    printf '\n[RESULT] One or more health checks FAILED.\n' >&2
    exit 1
fi

printf '\n[RESULT] All health checks PASSED.\n'
exit 0
