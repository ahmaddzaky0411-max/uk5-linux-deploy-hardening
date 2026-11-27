#!/usr/bin/env bash
# ==============================================================================
# 01_setup_users.sh - Idempotent user, directory, and fallback app setup
# ==============================================================================
set -euo pipefail

APP_USER="${APP_USER:-webapp}"
APP_DIR="${APP_DIR:-/opt/webapp}"
LOG_DIR="${LOG_DIR:-/var/log/webapp}"
APP_PORT="${APP_PORT:-8000}"

log_info() {
    printf '[INFO] [01_setup_users] %s\n' "$1"
}

# 1. Create application group idempotently
if ! getent group "${APP_USER}" >/dev/null 2>&1; then
    log_info "Creating system group '${APP_USER}'..."
    groupadd --system "${APP_USER}"
else
    log_info "Group '${APP_USER}' already exists."
fi

# 2. Create application system user with /sbin/nologin idempotently
if ! id -u "${APP_USER}" >/dev/null 2>&1; then
    log_info "Creating system user '${APP_USER}' with /sbin/nologin..."
    useradd --system \
        --gid "${APP_USER}" \
        --no-create-home \
        --home-dir "${APP_DIR}" \
        --shell /sbin/nologin \
        "${APP_USER}"
else
    log_info "User '${APP_USER}' already exists."
fi

# 3. Create application and log directories with strict ownership & permissions
for dir in "${APP_DIR}" "${LOG_DIR}"; do
    if [[ ! -d "${dir}" ]]; then
        log_info "Creating directory '${dir}'..."
        mkdir -p "${dir}"
    fi
    chown "${APP_USER}:${APP_USER}" "${dir}"
    chmod 0750 "${dir}"
done

# 4. Deploy lightweight Python HTTP fallback app if main app is not present
APP_FILE="${APP_DIR}/app.py"
if [[ ! -f "${APP_FILE}" ]]; then
    log_info "Deploying fallback Python HTTP application to '${APP_FILE}'..."
    cat <<'EOF' > "${APP_FILE}"
#!/usr/bin/env python3
"""Lightweight fallback HTTP application for UK5 deployment."""

import json
import os
import signal
import sys
from http.server import BaseHTTPRequestHandler, HTTPServer


class HealthHandler(BaseHTTPRequestHandler):
    """Minimal HTTP request handler."""

    def do_GET(self) -> None:
        payload = json.dumps(
            {
                "status": "ok",
                "service": "uk5-hardened-webapp",
                "port": int(os.environ.get("APP_PORT", "8000")),
            }
        ).encode("utf-8")
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(payload)))
        self.end_headers()
        self.wfile.write(payload)

    def log_message(self, format: str, *args: object) -> None:
        sys.stdout.write(
            "%s - - [%s] %s\n"
            % (self.address_string(), self.log_date_time_string(), format % args)
        )
        sys.stdout.flush()


def handle_sigterm(signum: int, frame: object) -> None:
    sys.exit(0)


def main() -> None:
    signal.signal(signal.SIGTERM, handle_sigterm)
    port = int(os.environ.get("APP_PORT", "8000"))
    server = HTTPServer(("127.0.0.1", port), HealthHandler)
    print(f"Listening on 127.0.0.1:{port}", flush=True)
    server.serve_forever()


if __name__ == "__main__":
    main()
EOF
    chown "${APP_USER}:${APP_USER}" "${APP_FILE}"
    chmod 0750 "${APP_FILE}"
else
    log_info "Application file '${APP_FILE}' already exists; skipping fallback creation."
    chown "${APP_USER}:${APP_USER}" "${APP_FILE}"
fi

log_info "User and directory setup complete."
