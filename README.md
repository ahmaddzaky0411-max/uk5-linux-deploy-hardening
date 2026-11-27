# Linux Automated Deployment & Security Hardening (UK5 Sistem Operasi)

Repositori ini menyediakan otomasi deployment dan *security hardening* multi-tier untuk server Linux (**RHEL/AlmaLinux/Rocky** serta **Debian/Ubuntu**) secara **idempoten**, modular, dan mengikuti standar **CIS Level 1**.

---

## Arsitektur Multi-Tier

```text
+-----------------------------------------------------------------------+
|                        INTERNET / CLIENT                              |
+-----------------------------------+-----------------------------------+
                                    | HTTP (80) / HTTPS (443) / SSH (22)
                                    v
+-----------------------------------------------------------------------+
|  FIREWALLD (Zone: public)                                             |
|  [ALLOW] http, https, ssh     |     [REJECT] 3306/tcp, 8000/tcp       |
+-----------------------------------+-----------------------------------+
                                    |
                                    v
+-----------------------------------------------------------------------+
|  TIER 1: REVERSE PROXY (Nginx :80)                                    |
|  - server_tokens off                                                  |
|  - Header: X-Real-IP, X-Forwarded-For, X-Forwarded-Proto              |
|  - proxy_intercept_errors on -> Custom 503 plain text (anti-leak)     |
+-----------------------------------+-----------------------------------+
                                    | http://127.0.0.1:${APP_PORT}
                                    v
+-----------------------------------------------------------------------+
|  TIER 2: APPLICATION (systemd: webapp.service)                        |
|  - User/Group: webapp (/sbin/nologin)                                 |
|  - Sandbox: ProtectSystem=strict, ProtectHome=true, PrivateTmp=true,  |
|             NoNewPrivileges=true, ReadWritePaths=/opt/webapp          |
|  - Resilience: Restart=always, RestartSec=2                           |
+-----------------------------------+-----------------------------------+
                                    | 127.0.0.1:3306
                                    v
+-----------------------------------------------------------------------+
|  TIER 3: DATABASE (MariaDB)                                           |
|  - bind-address = 127.0.0.1 & skip-name-resolve                       |
|  - Anonymous users & test DB dihapus, akses user terbatas @127.0.0.1  |
+-----------------------------------------------------------------------+
|  SECURITY & OBSERVABILITY LAYER                                       |
|  - CIS Level 1 (disable legacy sockets, /etc/shadow 0600, sudoers 0440|
|  - SELinux Enforcing + httpd_can_network_connect                      |
|  - Logrotate 30 hari (/etc/logrotate.d/webapp_stack)                  |
|  - File Integrity Monitoring (sha256sum + hourly cron)                |
+-----------------------------------------------------------------------+
```

---

## Struktur Direktori

```text
.
├── .env.example                  # Template variabel lingkungan
├── .gitignore                    # Mengabaikan .env, log, dan artefak sementara
├── README.md                     # Dokumentasi proyek
├── deploy.sh                     # Orkestrator utama (executable)
├── configs/
│   ├── database.cnf              # Konfigurasi hardening MariaDB
│   └── nginx.conf.template       # Template reverse proxy Nginx (envsubst)
├── scripts/
│   ├── 01_setup_users.sh         # Setup user/group webapp, direktori, & fallback app.py
│   ├── 02_install_deps.sh        # Instalasi paket & hardening SQL MariaDB
│   └── 03_configure_sec.sh       # CIS Level 1, firewalld, SELinux, logrotate, & FIM
├── systemd/
│   └── webapp.service            # Unit systemd dengan sandboxing ketat
└── tests/
    └── health_check.sh           # Smoke test & verifikasi keamanan otomatis
```

---

## Prasyarat

1. **Sistem Operasi**: RHEL / AlmaLinux / Rocky Linux (8/9) atau Debian / Ubuntu (20.04/22.04/24.04).
2. **Hak Akses**: Akses `root` atau `sudo`.
3. **Koneksi Internet**: Diperlukan saat instalasi paket awal (`nginx`, `mariadb-server`, `python3`, `firewalld`, `gettext`, `curl`).

---

## Pembagian Peran Tim

| Peran | Tanggung Jawab Utama |
| :--- | :--- |
| **Lead / Orchestration** | Merancang `deploy.sh`, error trapping (`ERR`/`INT`/`TERM`), deteksi distro `/etc/os-release`, dan manajemen `.env`. |
| **System & Service Engineer** | Mengelola `scripts/01_setup_users.sh`, `systemd/webapp.service` (sandboxing & auto-restart), dan `configs/nginx.conf.template`. |
| **Database & Dependency Engineer** | Mengelola `scripts/02_install_deps.sh` dan `configs/database.cnf` (binding localhost & SQL hardening). |
| **Security & QA Engineer** | Mengelola `scripts/03_configure_sec.sh` (CIS Level 1, `firewalld`, SELinux, `logrotate`, FIM) serta `tests/health_check.sh`. |

---

## Panduan Quick Start

### 1. Siapkan Konfigurasi Lingkungan

```bash
cp .env.example .env
nano .env   # Ubah DB_PASS dan DB_ROOT_PASS dengan kata sandi yang kuat
chmod +x deploy.sh scripts/*.sh tests/*.sh
```

### 2. Jalankan Deployment

```bash
sudo ./deploy.sh
```

### 3. Verifikasi Kesehatan & Keamanan (Smoke Test)

```bash
sudo ./tests/health_check.sh
```

---

## Pengujian Wajib (Verification)

### A. Uji Idempotensi

Jalankan `deploy.sh` dua kali berturut-turut untuk memastikan tidak ada error duplikasi user, database, aturan firewall, ataupun konfigurasi:

```bash
sudo ./deploy.sh && sudo ./deploy.sh
```

Kedua eksekusi harus selesai dengan `exit code 0` dan `tests/health_check.sh` tetap lulus.

### B. Uji Chaos Engineering (`kill -9`)

Simulasikan kegagalan mendadak pada proses aplikasi untuk memverifikasi ketahanan `systemd` (`Restart=always`, `RestartSec=2`) dan proteksi error Nginx (`503` statis tanpa stack trace):

```bash
# 1. Cari PID aplikasi Python
pgrep -af "/opt/webapp/app.py"

# 2. Matikan paksa proses aplikasi
sudo kill -9 $(pgrep -f "/opt/webapp/app.py")

# 3. (Opsional, langsung dalam < 2 detik) Cek respon Nginx -> harus 503 custom tanpa stack trace
curl -i http://127.0.0.1/

# 4. Tunggu ~3 detik, verifikasi systemd otomatis menghidupkan ulang proses dengan PID baru
sleep 3
systemctl status webapp.service --no-pager
sudo ./tests/health_check.sh
```
