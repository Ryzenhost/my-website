#!/usr/bin/env bash
# =============================================================
#  GODCLOUD PANEL - menu cài đặt
#  Chạy: sudo bash install.sh
# =============================================================

SRC_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
INSTALL_DIR="/var/www/godcloud"
CONF_DIR="/etc/godcloud"
CONF_FILE="$CONF_DIR/godcloud.conf"
NGINX_SITE="/etc/nginx/sites-available/godcloud.conf"
NGINX_LINK="/etc/nginx/sites-enabled/godcloud.conf"
QUEUE_SERVICE="/etc/systemd/system/godcloud-queue.service"
CRON_FILE="/etc/cron.d/godcloud"
DEFAULT_PORT=8080

C_GREEN='\033[1;32m'; C_YELLOW='\033[1;33m'; C_RED='\033[1;31m'
C_CYAN='\033[1;36m'; C_RESET='\033[0m'

info() { echo -e "${C_CYAN}[*]${C_RESET} $*"; }
ok()   { echo -e "${C_GREEN}[+]${C_RESET} $*"; }
warn() { echo -e "${C_YELLOW}[!]${C_RESET} $*"; }
err()  { echo -e "${C_RED}[x]${C_RESET} $*"; }

# ---------- tiện ích ----------

load_conf() {
    PANEL_PORT="$DEFAULT_PORT"
    [[ -f "$CONF_FILE" ]] && source "$CONF_FILE"
}

save_conf() {
    mkdir -p "$CONF_DIR"
    cat > "$CONF_FILE" <<EOF
PANEL_PORT="$PANEL_PORT"
INSTALL_DIR="$INSTALL_DIR"
EOF
}

env_get() {
    grep -m1 "^$1=" "$INSTALL_DIR/.env" 2>/dev/null | cut -d= -f2- | tr -d '"'
}

env_set() {
    local key="$1" value="$2" file="$INSTALL_DIR/.env"
    local esc
    esc=$(printf '%s' "$value" | sed -e 's/[\/&|]/\\&/g')
    if grep -q "^${key}=" "$file"; then
        sed -i "s|^${key}=.*|${key}=${esc}|" "$file"
    else
        echo "${key}=${value}" >> "$file"
    fi
}

php_fpm_sock() {
    ls /run/php/php*-fpm.sock 2>/dev/null | sort -V | tail -n1
}

banner() {
    clear
    echo -e "${C_CYAN}"
    cat <<'EOF'
   ██████╗  ██████╗ ██████╗      ██████╗██╗      ██████╗ ██╗   ██╗██████╗
  ██╔════╝ ██╔═══██╗██╔══██╗    ██╔════╝██║     ██╔═══██╗██║   ██║██╔══██╗
  ██║  ███╗██║   ██║██║  ██║    ██║     ██║     ██║   ██║██║   ██║██║  ██║
  ██║   ██║██║   ██║██║  ██║    ██║     ██║     ██║   ██║██║   ██║██║  ██║
  ╚██████╔╝╚██████╔╝██████╔╝    ╚██████╗███████╗╚██████╔╝╚██████╔╝██████╔╝
   ╚═════╝  ╚═════╝ ╚═════╝      ╚═════╝╚══════╝ ╚═════╝  ╚═════╝ ╚═════╝
                         GODCLOUD PANEL
EOF
    echo -e "${C_RESET}"
}

# ---------- 1. cài đặt panel ----------

install_packages() {
    export DEBIAN_FRONTEND=noninteractive
    apt-get update -y || return 1
    apt-get install -y nginx mariadb-server redis-server unzip curl git composer \
        php-fpm php-cli php-mysql php-redis php-curl php-gd php-mbstring \
        php-xml php-zip php-bcmath php-intl openssl cron || return 1
}

install_node() {
    if command -v node >/dev/null 2>&1 && \
       [[ "$(node -v | sed 's/^v//; s/\..*//')" -ge 18 ]]; then
        return 0
    fi
    info "Cài Node.js 20..."
    curl -fsSL https://deb.nodesource.com/setup_20.x | bash - || return 1
    apt-get install -y nodejs || return 1
}

install_panel() {
    load_conf

    read -rp "Nhập port web [mặc định ${DEFAULT_PORT}]: " input
    PANEL_PORT="${input:-$DEFAULT_PORT}"
    if ! [[ "$PANEL_PORT" =~ ^[0-9]+$ ]] || (( PANEL_PORT < 1 || PANEL_PORT > 65535 )); then
        err "Port không hợp lệ: $PANEL_PORT"
        return
    fi

    info "Cài các gói hệ thống (nginx, PHP, MariaDB, Redis)..."
    install_packages || { err "Cài gói thất bại."; return; }
    install_node     || { err "Cài Node.js thất bại."; return; }

    info "Copy panel vào $INSTALL_DIR..."
    mkdir -p "$INSTALL_DIR"
    if [[ "$SRC_DIR" != "$INSTALL_DIR" ]]; then
        cp -a "$SRC_DIR/." "$INSTALL_DIR/" || { err "Copy file thất bại."; return; }
    fi
    cd "$INSTALL_DIR" || return

    info "Cài thư viện PHP (composer)..."
    composer install --no-dev --optimize-autoloader --no-interaction || {
        err "composer install thất bại."; return; }

    info "Build giao diện (npm)..."
    npm ci --no-audit --no-fund && npm run production || {
        err "Build giao diện thất bại."; return; }

    [[ -f .env ]] || cp .env.example .env
    env_set APP_NAME '"GodCloud Panel"'
    env_set APP_ENV production
    env_set APP_DEBUG false
    env_set APP_URL "http://localhost:${PANEL_PORT}"

    if ! grep -q '^APP_KEY=base64:' .env; then
        php artisan key:generate --force || { err "Tạo APP_KEY thất bại."; return; }
    fi

    info "Tạo database MariaDB..."
    systemctl enable --now mariadb redis-server >/dev/null 2>&1
    local db_name db_user db_pass
    db_name="$(env_get DB_DATABASE)"; db_name="${db_name:-dashboard}"
    db_user="$(env_get DB_USERNAME)"; db_user="${db_user:-godcloud}"
    db_pass="$(env_get DB_PASSWORD)"
    [[ -z "$db_pass" ]] && db_pass="$(openssl rand -hex 16)"

    mysql -e "CREATE DATABASE IF NOT EXISTS \`${db_name}\` CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;
              CREATE USER IF NOT EXISTS '${db_user}'@'localhost' IDENTIFIED BY '${db_pass}';
              ALTER USER '${db_user}'@'localhost' IDENTIFIED BY '${db_pass}';
              GRANT ALL PRIVILEGES ON \`${db_name}\`.* TO '${db_user}'@'localhost';
              FLUSH PRIVILEGES;" || { err "Tạo database thất bại."; return; }

    env_set DB_CONNECTION mysql
    env_set DB_HOST 127.0.0.1
    env_set DB_PORT 3306
    env_set DB_DATABASE "$db_name"
    env_set DB_USERNAME "$db_user"
    env_set DB_PASSWORD "$db_pass"
    env_set REDIS_HOST 127.0.0.1
    env_set MEMCACHED_HOST 127.0.0.1

    info "Chạy migrate + seed..."
    php artisan migrate --seed --force || { err "Migrate thất bại."; return; }
    php artisan storage:link >/dev/null 2>&1
    php artisan config:clear >/dev/null 2>&1

    info "Phân quyền..."
    chown -R www-data:www-data "$INSTALL_DIR"
    chmod -R 775 storage bootstrap/cache

    local sock
    sock="$(php_fpm_sock)"
    if [[ -z "$sock" ]]; then
        err "Không tìm thấy socket php-fpm (/run/php/php*-fpm.sock)."
        return
    fi

    info "Cấu hình nginx trên port ${PANEL_PORT}..."
    cat > "$NGINX_SITE" <<EOF
server {
    listen ${PANEL_PORT};
    server_name _;
    root ${INSTALL_DIR}/public;
    index index.php;
    client_max_body_size 100M;

    location / {
        try_files \$uri \$uri/ /index.php?\$query_string;
    }

    location ~ \.php\$ {
        include snippets/fastcgi-php.conf;
        fastcgi_pass unix:${sock};
    }

    location ~ /\.(?!well-known).* {
        deny all;
    }
}
EOF
    ln -sf "$NGINX_SITE" "$NGINX_LINK"
    nginx -t >/dev/null 2>&1 || { err "Cấu hình nginx lỗi. Chạy 'nginx -t' để xem."; return; }
    systemctl enable --now nginx >/dev/null 2>&1
    systemctl reload nginx

    info "Tạo service queue worker và cron..."
    cat > "$QUEUE_SERVICE" <<EOF
[Unit]
Description=GodCloud Panel queue worker
After=network.target mariadb.service redis-server.service

[Service]
User=www-data
Group=www-data
Restart=always
RestartSec=3
WorkingDirectory=${INSTALL_DIR}
ExecStart=/usr/bin/php ${INSTALL_DIR}/artisan queue:work --sleep=3 --tries=3

[Install]
WantedBy=multi-user.target
EOF
    echo "* * * * * www-data php ${INSTALL_DIR}/artisan schedule:run >> /dev/null 2>&1" > "$CRON_FILE"
    systemctl daemon-reload
    systemctl enable --now godcloud-queue >/dev/null 2>&1

    save_conf
    echo
    ok "Cài đặt panel xong!"
    ok "Mở: http://localhost:${PANEL_PORT}  (hoặc http://IP_VPS:${PANEL_PORT})"
    warn "Lần đầu, panel sẽ chuyển tới /installer để hoàn tất cấu hình (Pterodactyl, SMTP...)."
    warn "Nếu muốn tạo admin bằng dòng lệnh: chọn 2 trong menu."
}

# ---------- 2. tạo admin ----------

create_admin() {
    load_conf
    if [[ ! -f "$INSTALL_DIR/artisan" ]]; then
        err "Chưa cài panel. Chọn 1 trước."
        return
    fi
    cd "$INSTALL_DIR" || return
    php artisan panel:create-admin
}

# ---------- 3. cloudflare tunnel ----------

install_cloudflared() {
    command -v cloudflared >/dev/null 2>&1 && return 0
    local arch
    arch="$(dpkg --print-architecture)"
    info "Tải cloudflared (${arch})..."
    curl -fsSL -o /tmp/cloudflared.deb \
        "https://github.com/cloudflare/cloudflared/releases/latest/download/cloudflared-linux-${arch}.deb" \
        || return 1
    dpkg -i /tmp/cloudflared.deb >/dev/null 2>&1 || apt-get install -f -y >/dev/null || return 1
    rm -f /tmp/cloudflared.deb
}

setup_tunnel() {
    load_conf
    install_cloudflared || { err "Cài cloudflared thất bại."; return; }

    echo
    echo "Làm theo các bước sau trên Cloudflare Zero Trust:"
    echo "  1. Networks → Tunnels → Create a tunnel → chọn Cloudflared"
    echo "  2. Đặt tên tunnel, bấm Next"
    echo "  3. Chọn hệ điều hành: Debian"
    echo "  4. Copy phần token (sau lệnh --token), dán vào đây"
    echo "  5. Tab Public Hostname → Add: Service = HTTP, URL = localhost:${PANEL_PORT}"
    echo
    echo "Gõ q rồi Enter để quay lại menu."
    echo

    local token
    while true; do
        read -rp "Dán token Cloudflare: " token
        token="$(echo "$token" | tr -d '[:space:]')"
        case "$token" in
            q|Q) return ;;
            "")  warn "Chưa có token. Hãy dán token rồi Enter (hoặc q để thoát)."; continue ;;
            eyJ*) break ;;
            *)   warn "Token không hợp lệ (thường bắt đầu bằng eyJ). Dán lại."; continue ;;
        esac
    done

    info "Cài cloudflared như một service..."
    cloudflared service uninstall >/dev/null 2>&1 || true
    if cloudflared service install "$token"; then
        systemctl enable --now cloudflared >/dev/null 2>&1
        ok "Tunnel đã chạy. Kiểm tra trạng thái trên Cloudflare dashboard."
        ok "Public Hostname trỏ về: http://localhost:${PANEL_PORT}"
    else
        err "Cài service cloudflared thất bại. Kiểm tra lại token."
    fi
}

# ---------- 4. gỡ cài đặt ----------

uninstall_panel() {
    load_conf
    echo
    warn "Thao tác này sẽ dừng và gỡ service, cấu hình nginx, cron của panel."
    read -rp "Gõ YES để xác nhận: " confirm
    [[ "$confirm" == "YES" ]] || { info "Đã hủy."; return; }

    systemctl disable --now godcloud-queue >/dev/null 2>&1
    rm -f "$QUEUE_SERVICE" "$CRON_FILE" "$NGINX_LINK" "$NGINX_SITE"
    systemctl daemon-reload
    nginx -t >/dev/null 2>&1 && systemctl reload nginx >/dev/null 2>&1

    if [[ -d "$INSTALL_DIR" ]]; then
        read -rp "Xóa thư mục $INSTALL_DIR (gồm file và .env)? (y/N): " a
        if [[ "$a" =~ ^[yY]$ ]]; then
            rm -rf "$INSTALL_DIR"
            ok "Đã xóa $INSTALL_DIR"
        fi
    fi

    local db_name db_user
    db_name="$(env_get DB_DATABASE)"; db_user="$(env_get DB_USERNAME)"
    if [[ -n "$db_name" ]]; then
        read -rp "Xóa database '$db_name' và user '$db_user'? (y/N): " b
        if [[ "$b" =~ ^[yY]$ ]]; then
            mysql -e "DROP DATABASE IF EXISTS \`${db_name}\`; DROP USER IF EXISTS '${db_user}'@'localhost'; FLUSH PRIVILEGES;" \
                && ok "Đã xóa database."
        fi
    fi

    rm -rf "$CONF_DIR"
    ok "Gỡ panel xong."
    warn "Cloudflared và các gói hệ thống (nginx, php, mariadb) không bị gỡ."
    warn "Muốn gỡ tunnel: sudo cloudflared service uninstall"
}

# ---------- menu chính ----------

main_menu() {
    while true; do
        banner
        echo "  1) Cài đặt panel (web, mặc định port ${DEFAULT_PORT})"
        echo "  2) Tạo tài khoản admin"
        echo "  3) Cloudflare Tunnel (dán token)"
        echo "  4) Gỡ cài đặt panel"
        echo "  0) Thoát"
        echo
        read -rp "Chọn [0-4]: " choice
        echo
        case "$choice" in
            1) install_panel ;;
            2) create_admin ;;
            3) setup_tunnel ;;
            4) uninstall_panel ;;
            0) echo "Tạm biệt!"; exit 0 ;;
            *) warn "Lựa chọn không hợp lệ." ;;
        esac
        echo
        read -rp "Nhấn Enter để về menu..." _
    done
}

# ---------- main ----------

if [[ $EUID -ne 0 ]]; then
    err "Cần chạy bằng quyền root: sudo bash install.sh"
    exit 1
fi

if [[ ! -f /etc/debian_version ]]; then
    warn "Script được viết cho Debian/Ubuntu. Hệ điều hành khác có thể lỗi."
fi

main_menu
