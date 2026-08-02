#!𝐌𝐘!#_𝐌𝐈𝐑𝐙𝐗:
#!/bin/bash

set -e

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
CYAN='\033[0;36m'
NC='\033[0m'

print_info()  { echo -e "\( {GREEN}[INFO] \){NC} $1"; }
print_warn()  { echo -e "\( {YELLOW}[WARNING] \){NC} $1"; }
print_error() { echo -e "\( {RED}[ERROR] \){NC} $1"; }
print_step()  { echo -e "\( {CYAN}[STEP] \){NC} $1"; }

if [[ $EUID -ne 0 ]]; then
   print_error "Harus dijalankan sebagai root!"
   exit 1
fi

# ============ GANTI DATA INI ============
FQDN="panel.domain.com"
EMAIL="email@mirz.admin.id"
ADMIN_USER="admin"
ADMIN_PASS="admin321"
FIRST_NAME="Admin"
LAST_NAME="Panel"
LOC_SHORT="id1"
NODE_NAME="Node-Mirz"
NODE_MEMORY="8192"
NODE_DISK="100000"
# ========================================

LOC_LONG="Support terus @Mirzzxx_stecu"
NODE_DESC="Support terus @Mirzzxx_stecu"
DB_PASS=$(openssl rand -base64 18 | tr -d '/+=')

print_info "Mulai install Pterodactyl..."
print_info "Deskripsi: Support terus @Mirzzxx_stecu"

print_step "1. Update & install dependencies"
apt update && apt upgrade -y
apt install -y software-properties-common curl apt-transport-https ca-certificates gnupg lsb-release jq

print_step "2. Install PHP 8.3 + MariaDB + Nginx + Redis"
add-apt-repository -y ppa:ondrej/php || true
apt update
apt install -y php8.3 php8.3-{common,cli,gd,mysql,mbstring,bcmath,xml,fpm,curl,zip} \
               mariadb-server nginx tar unzip git redis-server certbot python3-certbot-nginx

print_step "3. Install Composer"
curl -sS https://getcomposer.org/installer | php -- --install-dir=/usr/local/bin --filename=composer

print_step "4. Setup Database"
mysql -e "CREATE USER IF NOT EXISTS 'pterodactyl'@'127.0.0.1' IDENTIFIED BY '${DB_PASS}';"
mysql -e "CREATE DATABASE IF NOT EXISTS panel;"
mysql -e "GRANT ALL PRIVILEGES ON panel.* TO 'pterodactyl'@'127.0.0.1' WITH GRANT OPTION;"
mysql -e "FLUSH PRIVILEGES;"

print_step "5. Download & Install Panel"
mkdir -p /var/www/pterodactyl
cd /var/www/pterodactyl
curl -Lo panel.tar.gz https://github.com/pterodactyl/panel/releases/latest/download/panel.tar.gz
tar -xzvf panel.tar.gz
chmod -R 755 storage/* bootstrap/cache/

cp .env.example .env
COMPOSER_ALLOW_SUPERUSER=1 composer install --no-dev --optimize-autoloader --no-interaction
php artisan key:generate --force

php artisan p:environment:setup \
    --author="${EMAIL}" \
    --url="https://${FQDN}" \
    --timezone="Asia/Jakarta" \
    --cache="redis" \
    --session="redis" \
    --queue="redis" \
    --redis-host="127.0.0.1" \
    --redis-pass="" \
    --redis-port="6379" \
    --settings-ui=true \
    --telemetry=false

php artisan p:environment:database \
    --host="127.0.0.1" \
    --port="3306" \
    --database="panel" \
    --username="pterodactyl" \
    --password="${DB_PASS}"

print_step "6. Migrate + Hapus semua Nest & Egg"
php artisan migrate --seed --force

php artisan tinker --execute="
\Pterodactyl\Models\Egg::query()->forceDelete();
\Pterodactyl\Models\Nest::query()->forceDelete();
echo 'Semua Nest dan Egg dihapus';
" || true

print_step "7. Buat Admin User"
php artisan p:user:make \
    --email="${EMAIL}" \
    --username="${ADMIN_USER}" \
    --name-first="${FIRST_NAME}" \
    --name-last="${LAST_NAME}" \
    --password="${ADMIN_PASS}" \
    --admin=1

chown -R www-data:www-data /var/www/pterodactyl
chmod -R 755 storage bootstrap/cache

print_step "8. Setup Nginx + SSL"
cat > /etc/nginx/sites-available/pterodactyl.conf << EOF
server {
    listen 80;
    server_name ${FQDN};
    return 301 https://\$server_name\$request_uri;
}

server {
    listen 443 ssl http2;
    server_name ${FQDN};

    root /var/www/pterodactyl/public;
    index index.php;

    access_log /var/log/nginx/pterodactyl.app-access.log;
    error_log  /var/log/nginx/pterodactyl.app-error.log error;

    client_max_body_size 100m;
    client_body_timeout 120s;
    sendfile off;

    location / {
        try_files \$uri \$uri/ /index.php?\$query_string;
    }

location \~ \.php\$ {
        fastcgi_split_path_info ^(.+\.php)(/.+)\$;
        fastcgi_pass unix:/run/php/php8.3-fpm.sock;
        fastcgi_index index.php;
        include fastcgi_params;
        fastcgi_param PHP_VALUE "upload_max_filesize = 100M \n post_max_size=100M";
        fastcgi_param SCRIPT_FILENAME \$document_root\$fastcgi_script_name;
        fastcgi_param HTTP_PROXY "";
        fastcgi_intercept_errors off;
        fastcgi_buffer_size 16k;
        fastcgi_buffers 4 16k;
        fastcgi_connect_timeout 300;
        fastcgi_send_timeout 300;
        fastcgi_read_timeout 300;
    }

    location \~ /\.ht {
        deny all;
    }
}
EOF

ln -sf /etc/nginx/sites-available/pterodactyl.conf /etc/nginx/sites-enabled/
rm -f /etc/nginx/sites-enabled/default
certbot --nginx -d ${FQDN} --non-interactive --agree-tos -m ${EMAIL} || true

print_step "9. Setup Queue & Cron"
cat > /etc/systemd/system/pteroq.service << EOF
[Unit]
Description=Pterodactyl Queue Worker
After=redis-server.service

[Service]
User=www-data
Group=www-data
Restart=always
ExecStart=/usr/bin/php /var/www/pterodactyl/artisan queue:work --queue=high,standard,low --sleep=3 --tries=3
StartLimitInterval=180
StartLimitBurst=30
RestartSec=5s

[Install]
WantedBy=multi-user.target
EOF

systemctl daemon-reload
systemctl enable --now pteroq.service redis-server
(crontab -l 2>/dev/null; echo "* * * * * php /var/www/pterodactyl/artisan schedule:run >> /dev/null 2>&1") | crontab -
systemctl restart nginx php8.3-fpm

print_step "10. Buat Location"
cd /var/www/pterodactyl
php artisan p:location:make --short="\( {LOC_SHORT}" --long=" \){LOC_LONG}"

LOCATION_ID=\( (php artisan tinker --execute="echo \Pterodactyl\Models\Location::where('short', ' \){LOC_SHORT}')->first()->id;" 2>/dev/null || echo "1")

print_step "11. Buat Node"
php artisan p:node:make \
    --name="${NODE_NAME}" \
    --description="${NODE_DESC}" \
    --locationId="${LOCATION_ID}" \
    --fqdn="${FQDN}" \
    --public=1 \
    --scheme=https \
    --proxy=0 \
    --maintenance=0 \
    --maxMemory="${NODE_MEMORY}" \
    --overallocateMemory=0 \
    --maxDisk="${NODE_DISK}" \
    --overallocateDisk=0 \
    --uploadSize=100 \
    --daemonListeningPort=8080 \
    --daemonSFTPPort=2022 \
    --daemonBase=/var/lib/pterodactyl/volumes \
    --no-interaction 2>/dev/null || true

print_step "12. Install Docker + Wings"
curl -sSL https://get.docker.com/ | CHANNEL=stable bash
systemctl enable --now docker

mkdir -p /etc/pterodactyl
curl -L -o /usr/local/bin/wings "https://github.com/pterodactyl/wings/releases/latest/download/wings_linux_\( ([[ " \)(uname -m)" == "x86_64" ]] && echo "amd64" || echo "arm64")"
chmod +x /usr/local/bin/wings

cat > /etc/systemd/system/wings.service << EOF
[Unit]
Description=Pterodactyl Wings Daemon
After=docker.service
Requires=docker.service
PartOf=docker.service

[Service]
User=root
WorkingDirectory=/etc/pterodactyl
LimitNOFILE=4096
PIDFile=/var/run/wings/daemon.pid
ExecStart=/usr/local/bin/wings
Restart=on-failure
StartLimitInterval=180
StartLimitBurst=30
RestartSec=5s

[Install]
WantedBy=multi-user.target
EOF

systemctl daemon-reload
systemctl enable wings

print_info "INSTALL SELESAI!"
echo "Panel  : https://${FQDN}"
echo "User   : ${ADMIN_USER}"
echo "Pass   : ${ADMIN_PASS}"
echo "DB Pass: ${DB_PASS}"
echo "Support terus @Mirzzxx_stecu"
