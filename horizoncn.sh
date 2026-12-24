#!/bin/bash
# Add real OpenStack Train Horizon + Keystone to the swiftcn.sh teaching VM.
# CentOS Linux 7.9 x86_64. Temporary HTTPS lab only. No boot changes.
# Run as root: bash horizoncn.sh [check|install|start|verify|status|stop|login]
# Forward TCP 8443 to the VM TCP 8443 only. Restrict the router source to the viewer.
# Two-hour test window. Access https://YOUR-HOST:8443/dashboard/
# The original AUTH_lab stays on loopback port 8080, separate from project web-lab.
# https://docs.openstack.org/horizon/train/install/install-rdo.html
# https://docs.openstack.org/keystone/train/install/keystone-install-rdo.html
# https://docs.openstack.org/swift/train/install/controller-install-ubuntu.html
# Do not use bash -x. Do not share the login output or root-only configuration.
set +x
set -Eeuo pipefail
export PATH=/usr/sbin:/usr/bin:/sbin:/bin LC_ALL=C
export no_proxy=localhost,127.0.0.1 NO_PROXY=localhost,127.0.0.1
umask 022
BASE=/root/swift-lab
LAB=/root/swift-horizon
YCFG=$BASE/yum.conf
CONF=/etc/httpd/conf/swiftcn.conf
PROXY=/etc/swift/horizon-proxy.conf
SQLCONF=/etc/my.cnf.d/zz-swiftcn.cnf
WEB=swiftcn-dashboard.service
SW=swiftcn-ksproxy.service
PHASE=preflight
CORE=(memcached openstack-swift-account openstack-swift-container openstack-swift-object openstack-swift-container-updater openstack-swift-object-updater openstack-swift-proxy)
PKGS=(mariadb-server mariadb python2-PyMySQL openstack-keystone python2-keystonemiddleware python2-keystoneclient openstack-dashboard httpd httpd-tools mod_wsgi mod_ssl openssl)
fail() { printf '\n[ERROR] %s\n' "$*" >&2; exit 1; }
phase() { PHASE=$1; printf '\n== %s ==\n' "$PHASE"; }
trap 'rc=$?; printf "\n[ERROR] %s, line %s, exit %s. Check the messages above. Keep passwords private.\n" "$PHASE" "$LINENO" "$rc" >&2; exit "$rc"' ERR
[[ $EUID = 0 ]] || fail 'Run from the root shell on the CentOS lab VM.'
[[ -f /etc/centos-release ]] && grep -q 'release 7\.9\.' /etc/centos-release && [[ $(uname -m) == x86_64 ]] || fail 'Needs CentOS Linux 7.9 x86_64.'
[[ -s $YCFG && -e $BASE/.configured && -s $BASE/env.sh && -s /etc/swift/object.ring.gz ]] || fail 'Install the original swiftcn.sh lab first.'
cd /
yumlab() { yum -c "$YCFG" --noplugins "$@"; }
owned() { [[ -d "$LAB" && ! -L "$LAB" && -O "$LAB" && -f $LAB/.swiftcn-horizon-v1 ]]; }
installed() { owned && [[ -f $LAB/.configured ]] || fail 'First run: bash /root/horizoncn.sh install'; }
preflight() {
    phase 'Check original lab, host and ports'
    cat /etc/centos-release
    df -h / /var
    free -m
    if ! owned; then
        local file pkg
        for file in "$LAB" "$SQLCONF" "$PROXY" "$CONF" /etc/systemd/system/"$WEB" /etc/systemd/system/"$SW" \
                    /etc/openstack-dashboard /etc/keystone /var/lib/mysql/mysql /var/www/swiftcn-static \
                    /etc/pki/tls/certs/swiftcn.crt /etc/pki/tls/private/swiftcn.key \
                    /etc/systemd/system/swiftcn-close.{service,timer}; do
            if [[ -e $file || -L $file ]]; then fail "Existing $file. Stopped to preserve it."; fi
        done
        for pkg in mariadb-server MariaDB-server mysql-community-server httpd openstack-keystone openstack-dashboard; do
            if rpm -q "$pkg" >/dev/null 2>&1; then fail "Existing package $pkg. Stopped before changing it."; fi
        done
        if ss -lnt | awk 'NR>1 && $4 ~ /:(8443|3306|5000|8081)$/ {busy=1} END {exit(busy ? 0 : 1)}'; then
            fail 'A required port is already in use (8443, 3306, 5000, 8081).'
        fi
    fi
    [[ -s /etc/swift/account.ring.gz && -s /etc/swift/container.ring.gz ]] || fail 'Missing original Swift rings.'
    phase 'Check China mirror packages'
    yumlab list openstack-keystone openstack-dashboard mariadb-server python2-keystonemiddleware mod_wsgi
}
check_original() {
    ( source "$BASE/env.sh"
      timeout 25 swift --retries 1 stat | grep 'Account:.*AUTH_lab'
    ) || fail 'Could not access AUTH_lab. Check the original swiftcn.sh services.'
}
start_original() {
    systemctl start "${CORE[@]}"
    sleep 2
    check_original
}
rng() { tr -d '-' </proc/sys/kernel/random/uuid; }
prepare() {
    if ! owned; then
        install -d -m 0700 "$LAB"
        touch "$LAB/.swiftcn-horizon-v1"
    fi
    install -d -m 0700 "$LAB/original"
    umask 077
    local f
    for f in admin student db mariadb-root service; do
        if [[ ! -s $LAB/$f.pass ]]; then
            [[ ! -e $LAB/.keys-ready ]] || fail 'A saved credential is missing. Restore the original lab settings.'
            rng > "$LAB/$f.pass"
        fi
        grep -Eq '^[a-f0-9]{32}$' "$LAB/$f.pass" || fail "Invalid $f credential file."
    done
    if [[ ! -s $LAB/django.key ]]; then
        [[ ! -e $LAB/.keys-ready ]] || fail 'Restore the original Django key.'
        printf '%s%s\n' "$(rng)" "$(rng)" > "$LAB/django.key"
    fi
    touch "$LAB/.keys-ready"
    umask 022
}
packages() {
    phase 'Install the RDO Train dashboard, identity service and MariaDB'
    yumlab -y install "${PKGS[@]}"
    rpm -q openstack-keystone openstack-dashboard mariadb-server python2-keystonemiddleware mod_wsgi
    test -x /usr/bin/keystone-manage
    test -x /usr/bin/swift-proxy-server
    test -s /usr/bin/keystone-wsgi-public
    /usr/bin/python -c 'import django, requests, pymysql, keystonemiddleware.auth_token'
    if ! /usr/bin/python -c 'import memcache' 2>/dev/null; then
        yumlab -y install python-memcached
    fi
}
database() {
    phase 'Configure a local socket-only MariaDB for Keystone'
    local mp dbp socket=/var/lib/mysql/mysql.sock
    mp=$(cat "$LAB/mariadb-root.pass")
    dbp=$(cat "$LAB/db.pass")
    umask 077
    cat > "$LAB/mariadb.cnf" <<CFG
[client]
user=root
password=$mp
protocol=socket
socket=$socket
CFG
    cat > "$LAB/db.cnf" <<'CFG'
[mysqld]
bind-address=127.0.0.1
skip-networking=1
socket=/var/lib/mysql/mysql.sock
default-storage-engine=innodb
character-set-server=utf8
collation-server=utf8_general_ci
max_connections=128
innodb_buffer_pool_size=128M
CFG
    umask 022
    install -m 0644 "$LAB/db.cnf" "$SQLCONF"
    restorecon "$SQLCONF"
    systemctl start mariadb
    local client=(mysql --defaults-file="$LAB/mariadb.cnf")
    for n in {1..15}; do [[ -S $socket ]] && break; sleep 1; done
    [[ -S $socket ]] || fail "MariaDB socket $socket is absent."
    if ! "${client[@]}" -e 'SELECT 1' >/dev/null 2>&1; then
        [[ ! -f $LAB/.db-ready ]] || fail 'Cannot open the original lab database.'
        mysql --no-defaults --protocol=socket --socket="$socket" -uroot <<SQL
SET PASSWORD FOR 'root'@'localhost'=PASSWORD('$mp');
SQL
    fi
    "${client[@]}" <<SQL
CREATE DATABASE IF NOT EXISTS swiftcn_keystone CHARACTER SET utf8 COLLATE utf8_general_ci;
GRANT ALL PRIVILEGES ON swiftcn_keystone.* TO 'swiftcn'@'localhost' IDENTIFIED BY '$dbp';
SQL
    touch "$LAB/.db-ready"
}
keystone() {
    phase 'Configure Identity v3, schema and Fernet keys'
    if [[ -f /etc/keystone/keystone.conf && ! -f $LAB/original/keystone.conf ]]; then
        cp -a /etc/keystone/keystone.conf "$LAB/original/"
    fi
    umask 077
    cat > "$LAB/keystone.conf" <<CFG
[DEFAULT]
debug = false
[database]
connection = mysql+pymysql://swiftcn:$(cat "$LAB/db.pass")@localhost/swiftcn_keystone?unix_socket=/var/lib/mysql/mysql.sock&charset=utf8
[token]
provider = fernet
[fernet_tokens]
key_repository = /etc/keystone/fernet-keys
[credential]
key_repository = /etc/keystone/credential-keys
CFG
    umask 022
    install -m 0640 -o root -g keystone "$LAB/keystone.conf" /etc/keystone/keystone.conf
    restorecon /etc/keystone/keystone.conf
    runuser -u keystone -- /usr/bin/keystone-manage db_sync
    if [[ ! -s /etc/keystone/fernet-keys/0 ]]; then
        keystone-manage fernet_setup --keystone-user keystone --keystone-group keystone
    fi
    if [[ ! -s /etc/keystone/credential-keys/0 ]]; then
        keystone-manage credential_setup --keystone-user keystone --keystone-group keystone
    fi
    restorecon -R /etc/keystone/fernet-keys /etc/keystone/credential-keys
    if [[ ! -f $LAB/.bootstrapped ]]; then
        OS_BOOTSTRAP_PASSWORD=$(cat "$LAB/admin.pass") keystone-manage bootstrap \
            --bootstrap-public-url http://127.0.0.1:5000/v3/ \
            --bootstrap-internal-url http://127.0.0.1:5000/v3/ \
            --bootstrap-admin-url http://127.0.0.1:5000/v3/ \
            --bootstrap-region-id RegionOne
        touch "$LAB/.bootstrapped"
    fi
}
swift_proxy() {
    phase 'Add a second loopback Swift proxy for project-scoped Keystone tokens'
    umask 077
    cat > "$LAB/proxy.conf" <<CFG
[DEFAULT]
user = swift
bind_ip = 127.0.0.1
bind_port = 8081
workers = 1
swift_dir = /etc/swift
log_name = swiftcn-keystone

[pipeline:main]
pipeline = catch_errors gatekeeper healthcheck proxy-logging cache listing_formats authtoken keystoneauth proxy-server

[app:proxy-server]
use = egg:swift#proxy
account_autocreate = true

[filter:catch_errors]
use = egg:swift#catch_errors
[filter:gatekeeper]
use = egg:swift#gatekeeper
[filter:healthcheck]
use = egg:swift#healthcheck
[filter:proxy-logging]
use = egg:swift#proxy_logging
[filter:cache]
use = egg:swift#memcache
memcache_servers = 127.0.0.1:11211
[filter:listing_formats]
use = egg:swift#listing_formats

[filter:authtoken]
paste.filter_factory = keystonemiddleware.auth_token:filter_factory
www_authenticate_uri = http://127.0.0.1:5000
auth_url = http://127.0.0.1:5000/v3
memcached_servers = 127.0.0.1:11211
auth_type = password
project_domain_id = default
user_domain_id = default
project_name = service
username = swift
password = $(cat "$LAB/service.pass")
delay_auth_decision = true

[filter:keystoneauth]
use = egg:swift#keystoneauth
operator_roles = admin,member
CFG
    umask 022
    install -m 0640 -o root -g swift "$LAB/proxy.conf" "$PROXY"
    restorecon "$PROXY"
    cat > /etc/systemd/system/"$SW" <<CFG
[Unit]
Description=Swift lab Keystone proxy on localhost 8081
After=network.target memcached.service $WEB
Requires=memcached.service
[Service]
Type=simple
User=swift
Group=swift
LimitNOFILE=16384
Environment=NO_PROXY=127.0.0.1,localhost
Environment=no_proxy=127.0.0.1,localhost
ExecStart=/usr/bin/swift-proxy-server $PROXY
Restart=on-failure
RestartSec=5s
CFG
}
choose_host() {
    local outside="${1:-}"
    IFACE=$(ip -4 route show default | awk 'NR==1{print $5}')
    [[ $IFACE =~ ^[A-Za-z0-9_.-]+$ ]] || fail 'No IPv4 default interface.'
    LAN=$(ip -o -4 addr show dev "$IFACE" scope global | awk 'NR==1{split($4,a,"/"); print a[1]}')
    [[ $LAN =~ ^[0-9.]+$ ]] || fail 'Cannot determine LAN IPv4.'
    if [[ -z $outside && -s $LAB/host ]]; then outside=$(cat "$LAB/host"); fi
    if [[ -z $outside && -t 0 ]]; then
        printf 'LAN IPv4: %s\n' "$LAN"
        read -r -p "Public IPv4 or domain only (no port, no https://, Enter for LAN only): " outside
    fi
    OUT=${outside:-$LAN}
    HOSTKIND=$(/usr/bin/python - "$OUT" <<'PYHOST'
import re, socket, sys
h=sys.argv[1]
if re.match(r'^[0-9.]+\Z', h):
    try:
        socket.inet_pton(socket.AF_INET, h)
    except socket.error:
        sys.exit("Invalid IPv4.")
    print("IP")
elif len(h)<=253 and '.' in h and all(re.match(r'^[a-zA-Z0-9](?:[a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?\Z', p) for p in h.split('.')):
    print("DNS")
else:
    sys.exit("Enter the actual IPv4 or DNS name without scheme, path or port.")
PYHOST
    ) || fail 'Invalid address. Check and retry.'
}
tls() {
    phase 'Prepare a temporary HTTPS entrance on port 8443'
    local cert=/etc/pki/tls/certs/swiftcn.crt key=/etc/pki/tls/private/swiftcn.key
    local names="IP:127.0.0.1,DNS:localhost,IP:$LAN"
    if [[ $OUT != "$LAN" && $OUT != 127.0.0.1 ]]; then names="$names,$HOSTKIND:$OUT"; fi
    umask 077
    cat > "$LAB/ssl.conf" <<CFG
[req]
prompt = no
distinguished_name = dn
x509_extensions = ext
[dn]
CN = Swift lab
[ext]
basicConstraints = critical,CA:FALSE
keyUsage = critical,digitalSignature,keyEncipherment
extendedKeyUsage = serverAuth
subjectAltName = $names
CFG
    if [[ ! -s $key || ! -s $cert || ! -s $LAB/names || $(cat "$LAB/names" 2>/dev/null || true) != "$names" ]] ||
       ! openssl x509 -in "$cert" -noout -checkend 10800 >/dev/null; then
        openssl req -new -x509 -newkey rsa:2048 -sha256 -nodes -days 7 \
            -config "$LAB/ssl.conf" -keyout "$LAB/tls.key" -out "$LAB/tls.crt" 2>"$LAB/tls.log" ||
            fail 'Certificate generation failed. Check the local tls.log.'
        install -o root -m 0600 "$LAB/tls.key" "$key"
        install -o root -m 0644 "$LAB/tls.crt" "$cert"
        printf '%s\n' "$names" > "$LAB/names"
    fi
    printf '%s\n' "$OUT" > "$LAB/host"
    printf '%s\n' "$LAN" > "$LAB/lan"
    umask 022
    restorecon "$cert" "$key"
}

dashboard() {
    phase 'Configure the packaged OpenStack Horizon dashboard in Chinese'
    ROOT=/usr/share/openstack-dashboard
    local app=$ROOT/openstack_dashboard target static=/var/www/swiftcn-static
    if [[ ! -d $app ]]; then fail 'Expected the CentOS 7 RDO dashboard layout.'; fi
    target=$(readlink -f "$app/local/local_settings.py")
    case "$target" in
        /etc/openstack-dashboard/*|/usr/share/openstack-dashboard/openstack_dashboard/local/*) ;;
        *) fail 'Unexpected dashboard settings location.' ;;
    esac
    if [[ -s $target && ! -e $LAB/original/local_settings ]]; then
        cp -a "$target" "$LAB/original/local_settings"
    fi
    umask 077
    cat > "$LAB/local_settings" <<CFG
import os
from openstack_dashboard.settings import HORIZON_CONFIG
DEBUG = False
SECRET_KEY = '$(cat "$LAB/django.key")'
ALLOWED_HOSTS = ['127.0.0.1','localhost','$LAN','$OUT']
WEBROOT = '/dashboard/'
STATIC_ROOT = '$static'
STATIC_URL = WEBROOT + 'static/'
LOGIN_URL = WEBROOT + 'auth/login/'
LOGOUT_URL = WEBROOT + 'auth/logout/'
LOGIN_REDIRECT_URL = WEBROOT + 'project/containers/'
HORIZON_CONFIG['user_home'] = LOGIN_REDIRECT_URL
OPENSTACK_HOST = '127.0.0.1'
OPENSTACK_KEYSTONE_URL = 'http://127.0.0.1:5000/v3'
OPENSTACK_KEYSTONE_DEFAULT_DOMAIN = 'Default'
OPENSTACK_KEYSTONE_MULTIDOMAIN_SUPPORT = False
OPENSTACK_KEYSTONE_DEFAULT_ROLE = 'member'
OPENSTACK_API_VERSIONS = {'identity': 3, 'image': 2, 'volume': 3, 'compute': 2}
OPENSTACK_ENDPOINT_TYPE = 'publicURL'
CACHES = {'default': {'BACKEND':'django.core.cache.backends.memcached.MemcachedCache',
                      'LOCATION':'127.0.0.1:11211', 'KEY_PREFIX':'swiftcn_horizon'}}
SESSION_ENGINE = 'django.contrib.sessions.backends.cache'
SESSION_COOKIE_SECURE = True
SESSION_COOKIE_HTTPONLY = True
CSRF_COOKIE_SECURE = True
SESSION_TIMEOUT = 1800
LANGUAGE_CODE = 'zh-cn'
TIME_ZONE = 'Asia/Shanghai'
COMPRESS_ENABLED = True
COMPRESS_OFFLINE = True
if os.path.exists('/etc/openstack-dashboard/keystone_policy.json'):
    POLICY_FILES_PATH = '/etc/openstack-dashboard'
CFG
    umask 022
    install -m 0640 -o root -g apache "$LAB/local_settings" "$target"
    restorecon "$target"
    install -d -m 0755 -o apache -g apache "$static"
    # Use the distribution's WSGI application. Some RDO builds place it in wsgi/django.wsgi.
    WSGI=$app/wsgi.py
    if [[ ! -s $WSGI ]]; then WSGI=$app/wsgi/django.wsgi; fi
    if [[ ! -s $WSGI ]]; then
        WSGI=$ROOT/swiftcn.wsgi
        cat > "$WSGI" <<'PYWSGI'
import os,sys
sys.path.insert(0, '/usr/share/openstack-dashboard')
os.environ['DJANGO_SETTINGS_MODULE']='openstack_dashboard.settings'
from django.core.wsgi import get_wsgi_application
application=get_wsgi_application()
PYWSGI
    fi
    if [[ ! -f $LAB/.compiled || ! -d $static/dashboard ]]; then
        phase 'Build dashboard static resources (may take a few minutes)'
        (
            cd "$ROOT"
            export PYTHONPATH="$ROOT" DJANGO_SETTINGS_MODULE=openstack_dashboard.settings PYTHONIOENCODING=utf-8
            local jcmd=(runuser -u apache -- /usr/bin/python)
            if [[ -f manage.py ]]; then jcmd+=(manage.py); else jcmd+=(-m django); fi
            "${jcmd[@]}" collectstatic --noinput --verbosity 0
            "${jcmd[@]}" compress --force --verbosity 0
        )
        touch "$LAB/.compiled"
    fi
    restorecon -R "$static"
}

webserver() {
    phase 'Set up isolated Apache listeners for Horizon and Identity'
    cat > "$CONF" <<CFG
ServerRoot "/etc/httpd"
Include conf.modules.d/*.conf
ServerName 127.0.0.1
ServerTokens Prod
ServerSignature Off
TraceEnable Off
User apache
Group apache
PidFile /run/httpd/swiftcn.pid
ErrorLog /var/log/httpd/swiftcn-error.log
LogLevel warn
Timeout 120

KeepAlive On
KeepAliveTimeout 3
TypesConfig /etc/mime.types
WSGISocketPrefix /run/httpd/swiftcn
WSGIRestrictEmbedded On
Listen 127.0.0.1:5000
Listen 127.0.0.1:8443 https
Listen $LAN:8443 https
<Directory />
  AllowOverride None
  Require all denied
</Directory>
<VirtualHost 127.0.0.1:5000>
  ServerName 127.0.0.1
  WSGIDaemonProcess swiftcn-keystone processes=1 threads=6 user=keystone group=keystone
  WSGIProcessGroup swiftcn-keystone
  WSGIApplicationGroup %{GLOBAL}
  WSGIPassAuthorization On
  WSGIScriptAlias / /usr/bin/keystone-wsgi-public
  <Directory /usr/bin>
    <Files "keystone-wsgi-public">
      Require local
    </Files>
  </Directory>
</VirtualHost>
<VirtualHost *:8443>
  ServerName $OUT
  SSLEngine on
  SSLProtocol -all +TLSv1.2
  SSLCipherSuite ECDHE+AESGCM:ECDHE+AES:!aNULL:!MD5:!DSS:!3DES
  SSLCertificateFile /etc/pki/tls/certs/swiftcn.crt
  SSLCertificateKeyFile /etc/pki/tls/private/swiftcn.key
  WSGIDaemonProcess swiftcn-horizon processes=1 threads=6 user=apache group=apache python-path=/usr/share/openstack-dashboard
  WSGIProcessGroup swiftcn-horizon
  WSGIApplicationGroup %{GLOBAL}
  WSGIPassAuthorization Off
  RedirectMatch 302 ^/dashboard$ /dashboard/
  Alias /dashboard/static/ /var/www/swiftcn-static/
  WSGIScriptAlias /dashboard $WSGI
  <Directory /usr/share/openstack-dashboard>
    Options FollowSymLinks
    AllowOverride None
    Require all granted
  </Directory>
  <Directory /var/www/swiftcn-static>
    Options FollowSymLinks
    AllowOverride None
    Require all granted
  </Directory>
  LimitRequestBody 16777216
</VirtualHost>
CFG
    install -d -m 0755 /run/httpd
    restorecon "$CONF" /run/httpd
    /usr/sbin/httpd -t -f "$CONF"
    cat > /etc/systemd/system/"$WEB" <<CFG
[Unit]
Description=Local Keystone and HTTPS Horizon for the two-hour Swift exercise
After=network.target mariadb.service memcached.service
Requires=mariadb.service memcached.service
[Service]
Type=simple
Environment=LANG=en_US.UTF-8
Environment=NO_PROXY=127.0.0.1,localhost
Environment=no_proxy=127.0.0.1,localhost
ExecStartPre=/usr/bin/mkdir -p /run/httpd
ExecStart=/usr/sbin/httpd -DFOREGROUND -f $CONF
TimeoutStopSec=20s
CFG
    cat >/etc/systemd/system/swiftcn-close.service <<CFG
[Unit]
Description=End the Swift dashboard practice window
[Service]
Type=oneshot
ExecStart=/usr/bin/systemctl --no-block stop $WEB $SW
CFG
    cat >/etc/systemd/system/swiftcn-close.timer <<'CFG'
[Unit]
Description=Stop the temporary HTTPS dashboard after two hours
[Timer]
OnActiveSec=2h
AccuracySec=1s
Unit=swiftcn-close.service
CFG
    restorecon /etc/systemd/system/"$WEB" /etc/systemd/system/"$SW" /etc/systemd/system/swiftcn-close.{service,timer}
    systemctl daemon-reload
}

backend() {
    /usr/bin/python - "$LAB" "$1" <<'PYBACK'
from __future__ import print_function
import sys, os, json, time
import requests
base, task = sys.argv[1:]
ks='http://127.0.0.1:5000/v3'
def pwd(k):
    with open(os.path.join(base,k+'.pass')) as f:
        return f.read().strip()
http=requests.Session()
http.trust_env=False
def api(method,path,doc=None,token=None,valid=(200,201,204)):
    h={'Accept':'application/json','Content-Type':'application/json'}
    if token: h['X-Auth-Token']=token
    r=http.request(method,ks+path,headers=h,data=(json.dumps(doc) if doc is not None else None),
                   timeout=35,allow_redirects=False)
    if r.status_code not in valid:
        sys.exit('Keystone %s %s returned HTTP %d' % (method,path,r.status_code))
    return r
def login(name,project):
    u={'name':name, 'domain':{'id':'default'}, 'password':pwd(name)}
    info={'identity':{'methods':['password'],'password':{'user':u}},
          'scope':{'project':{'name':project,'domain':{'id':'default'}}}}
    r=api('POST','/auth/tokens',{'auth':info},valid=(201,))
    return r.headers['X-Subject-Token'],r.json()['token']

if task=='setup':
    admin,_=login('admin','admin')
    def all_items(k):
        return api('GET','/'+k,token=admin).json()[k]
    def one(k,match,extras):
        ns=k+'s'
        rows=[r for r in all_items(ns) if all(r.get(a)==b for a,b in match.items())]
        if len(rows)>1: sys.exit('Ambiguous Keystone '+k)
        if rows: return rows[0]
        payload=match.copy()
        payload.update(extras)
        return api('POST','/'+ns,{k:payload},admin).json()[k]
    def project(name):
        return one('project',{'name':name,'domain_id':'default'},{'enabled':True})['id']
    def assigned(name,key,project_id,role):
        user=one('user',{'name':name,'domain_id':'default'},
                 {'enabled':True,'password':pwd(key),'default_project_id':project_id})
        roles=[r for r in all_items('roles') if r['name']==role and not r.get('domain_id')]
        if len(roles)!=1: sys.exit('Missing role: '+role)
        api('PUT','/projects/%s/users/%s/roles/%s'%(project_id,user['id'],roles[0]['id']),token=admin)
    assigned('swift','service',project('service'),'admin')
    assigned('student','student',project('web-lab'),'member')
    service=one('service',{'type':'object-store','name':'swift'},{'enabled':True})
    url='http://127.0.0.1:8081/v1/AUTH_%(project_id)s'
    for face in ('internal','public','admin'):
        e=one('endpoint',{'service_id':service['id'],'interface':face,'region_id':'RegionOne'},
              {'enabled':True,'url':url})
        if e['url']!=url: sys.exit('Unexpected existing endpoint. Not replacing it.')
    print('[OK] Keystone project web-lab, student role and Swift endpoints configured.')

tok,data=login('student','web-lab')
account='AUTH_'+data['project']['id']
endpoint='http://127.0.0.1:8081/v1/'+account
urls=[e['url'].rstrip('/') for service in data['catalog'] if service['type']=='object-store'
      for e in service['endpoints'] if e['interface']=='public']
if endpoint not in urls: sys.exit('The student catalog does not contain the expected Swift URL.')
r=http.get(endpoint+'?format=json',headers={'X-Auth-Token':tok},timeout=40,allow_redirects=False)
if r.status_code not in (200,204): sys.exit('Swift account returned HTTP %d'%r.status_code)
if r.status_code==200 and not isinstance(r.json(),list): sys.exit('Invalid container listing.')
print('[OK] Keystone to Swift listing: '+account)
PYBACK
}
verify_ui() {
    /usr/bin/python - "$LAB" <<'PYUI'
from __future__ import print_function
import sys,os,re,json
import requests
from HTMLParser import HTMLParser
def secret(name):
    with open(os.path.join(sys.argv[1], name+'.pass')) as fp: return fp.read().strip()
origin='https://127.0.0.1:8443'
base=origin+'/dashboard/'
s=requests.Session()
s.trust_env=False
s.verify='/etc/pki/tls/certs/swiftcn.crt'
s.headers.update({'Accept-Language':'zh-CN,zh;q=0.9','Connection':'close'})
def get(url,status=200):
    r=s.get(url,allow_redirects=False,timeout=60)
    if r.status_code!=status: sys.exit('Horizon HTTP %s for %s (expected %s).'%(r.status_code,url,status))
    return r
class Form(HTMLParser):
    def __init__(self):
        HTMLParser.__init__(self)
        self.data={}
        self.css=[]
    def handle_starttag(self,tag,attrs):
        d=dict(attrs)
        if tag=='input' and d.get('type')=='hidden' and d.get('name'):
            self.data[d['name']]=d.get('value','')
        if tag=='link' and d.get('rel')=='stylesheet' and (d.get('href') or '').startswith('/dashboard/static/'):
            self.css.append(d['href'])
    handle_startendtag=handle_starttag
page=base+'auth/login/'
form=Form()
form.feed(get(page).text)
if not form.data.get('csrfmiddlewaretoken'): sys.exit('Horizon CSRF form was not found.')
if form.css: get(origin+form.css[0])
form.data.update({'username':'student','password':secret('student'),'region':'default',
                  'next':'/dashboard/project/containers/'})
r=s.post(page,data=form.data,headers={'Referer':page},allow_redirects=False,timeout=60)
if r.status_code not in (302,303): sys.exit('Horizon login returned HTTP %d.'%r.status_code)
get(base+'project/containers/')
s.headers.update({'X-Requested-With':'XMLHttpRequest','Accept':'application/json','Referer':base+'project/containers/'})
r=get(base+'api/swift/containers/')
txt=r.text
if txt.find('{')<0 or 'items' not in json.loads(txt[txt.find('{'):]):
    sys.exit('The Horizon Swift listing was not returned.')
print('[OK] Horizon login and container listing verified.')
PYUI
}
expiry() {
    systemctl restart swiftcn-close.timer
    systemctl is-active --quiet swiftcn-close.timer || fail 'Window timer did not start.'
}
wait_for() {
    local url=$1 unit=$2 n
    for n in {1..18}; do
        if curl --noproxy '*' -fsS --max-time 6 "$url" -o /dev/null 2>/dev/null; then return 0; fi
        systemctl is-active --quiet "$unit" || break
        sleep 2
    done
    systemctl --no-pager status "$unit" || true
    fail "Service unavailable at $url. Inspect /var/log/httpd/swiftcn-error.log and the service log."
}
open_port() {
    if systemctl is-active --quiet firewalld; then
        local z
        z=$(firewall-cmd --get-zone-of-interface="$IFACE" 2>/dev/null || true)
        if [[ -z "$z" || $z == "no zone" ]]; then z=$(firewall-cmd --get-default-zone); fi
        if ! firewall-cmd --zone="$z" --query-port=8443/tcp >/dev/null; then
            firewall-cmd --zone="$z" --add-port=8443/tcp --timeout=7200
            echo "$z" > "$LAB/firewall-zone"
        fi
    else
        echo 'Firewalld is inactive. Existing firewall rules are unchanged.'
    fi
}
close_port() {
    if [[ -s $LAB/firewall-zone ]] && systemctl is-active --quiet firewalld; then
        local z
        z=$(cat "$LAB/firewall-zone")
        if firewall-cmd --zone="$z" --query-port=8443/tcp >/dev/null; then
            firewall-cmd --zone="$z" --remove-port=8443/tcp
        fi
        rm -f -- "$LAB/firewall-zone"
    fi
}
show_info() {
    printf 'LAN: https://%s:8443/dashboard/\n' "$(cat "$LAB/lan")"
    if [[ $(cat "$LAB/host") != "$(cat "$LAB/lan")" ]]; then
        printf 'Router: https://%s:8443/dashboard/\n' "$(cat "$LAB/host")"
    fi
    openssl x509 -in /etc/pki/tls/certs/swiftcn.crt -noout -sha256 -fingerprint
    echo 'Login details (private): bash /root/horizoncn.sh login'
}
close_on_error() {
    if [[ $1 != 0 ]]; then
        echo 'Verification failed. Closing web access and keeping lab data.' >&2
        systemctl stop swiftcn-close.timer "$SW" "$WEB" >/dev/null 2>&1 || true
        close_port || true
    fi
}
launch() {
    local task=$1
    phase 'Start temporary HTTPS, Identity and Swift services'
    trap 'close_on_error $?' EXIT
    close_port
    expiry
    systemctl restart "$WEB"
    wait_for http://127.0.0.1:5000/v3/ "$WEB"
    systemctl restart "$SW"
    wait_for http://127.0.0.1:8081/healthcheck "$SW"
    phase 'Verify the new project and the actual Horizon login'
    backend "$task"
    verify_ui
    check_original
    touch "$LAB/.configured"
    open_port
    echo '[OK] Horizon is ready for this two-hour lab session.'
    show_info
    trap - EXIT
}
case "${1:-install}" in
    check)
        preflight
        check_original
        echo '[OK] Preflight completed.'
        ;;
    install|start)
        if [[ ${1:-install} == start ]]; then installed; fi
        if [[ -f $LAB/.configured ]]; then
            installed
            choose_host "${2:-}"
            if [[ $OUT == "$(cat "$LAB/host")" && $LAN == "$(cat "$LAB/lan")" && -f $LAB/.compiled && -s $CONF ]]; then
                start_original
                systemctl start mariadb
                tls
                launch verify
                exit 0
            fi
        fi
        preflight
        choose_host "${2:-}"
        prepare
        start_original
        packages
        database
        keystone
        if [[ -e $LAB/.configured ]]; then
            close_port
            systemctl stop swiftcn-close.timer "$SW" "$WEB"
            rm -f -- "$LAB/.configured"
        fi
        swift_proxy
        tls
        dashboard
        webserver
        launch setup
        ;;
    status)
        installed
        for u in "$WEB" "$SW" mariadb swiftcn-close.timer; do
            printf '%-30s ' "$u"; systemctl is-active "$u" || true
        done
        systemctl list-timers --no-pager swiftcn-close.timer || true
        show_info
        ;;
    verify)
        installed
        check_original
        backend verify
        verify_ui
        ;;
    login)
        installed
        [[ -t 1 ]] || fail 'View passwords in a private interactive terminal.'
        echo 'Private! Do not share this screen or copy the credentials into the report.'
        printf 'Horizon: student   password: %s\n' "$(cat "$LAB/student.pass")"
        echo 'Domain: Default    Project: web-lab'
        ;;
    stop)
        owned || fail 'No lab to stop.'
        close_port
        systemctl stop swiftcn-close.timer "$SW" "$WEB"
        echo 'Web access stopped. Also remove the router forwarding rule. Original Swift remains available.'
        ;;
    *) fail 'Usage: bash horizoncn.sh check|install [IP_OR_DOMAIN]|start [IP_OR_DOMAIN]|verify|login|status|stop' ;;
esac
