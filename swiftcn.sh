#!/bin/bash
# OpenStack Swift Train for a new, isolated CentOS 7 x86_64 VM.
# bash /root/swiftcn.sh [install|repos|start|status|stop]
# All RPMs use CentOS Vault China mirrors with TLS and package signature checks.
# Does not change /etc/yum.repos.d, enable boot services or format a disk.
# Lab only. One local replica. Do not use bash -x or share env.sh.
# https://docs.openstack.org/swift/train/development_saio.html
# https://docs.openstack.org/python-swiftclient/train/cli/index.html
set +x
set -Eeuo pipefail
umask 022
export LC_ALL=C
export PATH=/usr/sbin:/usr/bin:/sbin:/bin
LAB=/root/swift-lab
CONF=/etc/swift
DISK=/srv/node/lab1
CACHE_CONF=/etc/sysconfig/memcached
YUMKEY=/etc/pki/rpm-gpg/RPM-GPG-KEY-CentOS-7
OWNER_FILE=$LAB/.swift-course-v1
READY=$LAB/.configured
ENVFILE=$LAB/env.sh
UNITS=(memcached openstack-swift-account openstack-swift-container openstack-swift-object openstack-swift-container-updater openstack-swift-object-updater openstack-swift-proxy)
STAGE=preflight
trap 'rc=$?; printf "\n[ERROR] %s, line %s (exit %s). See messages above.\n" "$STAGE" "$LINENO" "$rc" >&2; exit "$rc"' ERR

fail() { printf '[ERROR] %s\n' "$*" >&2; exit 1; }
phase() { STAGE=$1; printf '\n== %s ==\n' "$STAGE"; }
new_id() { tr -d '-' < /proc/sys/kernel/random/uuid; }

assert_host() {
    [[ $EUID == 0 ]] || fail 'Run as root in the new CentOS 7 VM.'
    [[ -r /etc/centos-release ]] && grep -Eq '^CentOS (Linux )?release 7([. ]|$)' /etc/centos-release ||
        fail 'Requires CentOS Linux 7.'
    [[ $(uname -m) == x86_64 ]] || fail 'Requires x86_64.'
    [[ -d /run/systemd/system ]] || fail 'Boot CentOS 7 normally with systemd.'
    cat /etc/centos-release
    uname -m
}

prepare_lab() {
    if [[ ! -f "$OWNER_FILE" ]]; then
        for path in "$LAB" "$CONF" "$DISK" "$CACHE_CONF"; do
            if [[ -e "$path" || -L "$path" ]]; then
                fail "Found $path. Use a clean VM to avoid changing an existing installation."
            fi
        done
        for pkg in openstack-swift-proxy openstack-swift-account openstack-swift-container openstack-swift-object memcached; do
            if rpm -q "$pkg" >/dev/null 2>&1; then fail "Found $pkg. Use a clean VM."; fi
        done
        if ss -lnt | awk 'NR>1 && $4 ~ /:(8080|6200|6201|6202|11211)$/ {found=1} END {exit (found ? 0 : 1)}'; then
            fail 'A required local port is in use (8080, 6200-6202, 11211).'
        fi
        install -d -m 0700 "$LAB"
        touch "$OWNER_FILE"
    fi
    [[ ! -L "$LAB" && -O "$LAB" && -f "$OWNER_FILE" ]] || fail 'Invalid lab directory.'
    install -d -m 0700 "$LAB/files" "$LAB/empty" "$LAB/original" "$LAB/build"
}

# Use a private config only for the yum command below. Do not replace /etc/yum.repos.d.
write_repoconf() {
    local name path key
    [[ -s "$YUMKEY" ]] || fail "Missing CentOS 7 signing key $YUMKEY."
    # CentOS Cloud SIG public verification key, https://www.centos.org/keys/RPM-GPG-KEY-CentOS-SIG-Cloud
    # Fingerprint 736A F511 6D9C 40E2 AF6B 074B F9B9 FEE7 7644 29E6
    cat > "$LAB/cloud.asc" <<'CLOUD_KEY'
-----BEGIN PGP PUBLIC KEY BLOCK-----
Version: GnuPG v2.0.22 (GNU/Linux)

mQENBFVWcCcBCACfm3eQ0526/I0/p7HpR0NjK7K307XHhnbcbZv1sDUjQABDaqh0
N4gnZcovf+3fj6pcdOmeOpGI0cKE7Fh68RbEIqyjB7l7+j1grjewR0oCFFZ38KGm
j+DWQrj1IJW7JU5fH/G0Cu66ix+dJPcuTB3PJTqXN3ce+4TuG09D+epgwfbHlqaT
pH2qHCu2uiGj/AaRSM/ZZzcInMaeleHSB+NChvaQ0W/m+kK5d/20d7sfkaTfI/pY
SrodCfVTYxfKAd0TLW03kimHs5/Rdz+iZWecVKv6aFxzaywbrOjmOsy2q0kEWIwX
MTZrq6cBRRuWyiXsI2zT2YHQ4UK44IxINiaJABEBAAG0WkNlbnRPUyBDbG91ZCBT
SUcgKGh0dHA6Ly93aWtpLmNlbnRvcy5vcmcvU3BlY2lhbEludGVyZXN0R3JvdXAv
Q2xvdWQpIDxzZWN1cml0eUBjZW50b3Mub3JnPokBOQQTAQoAIwIbAwcLCQgHAwIB
BhUIAgkKCwQWAgMBAh4BAheABQJiIGowAAoJEPm5/ud2RCnmcwIIAIXMMoVtdDyQ
9NeiPHkQoIUNuX2UTqTf0kXVly938E3xuMArwjqJTKFAo11nvsILhBPFGcTLQOpX
YqeE4S/NXICh5eufjI2M+Q6ZkOuQhB2sAi05+ljkJo0MC0sBq+CfyXGyVM8Dn7N7
56I4vC6pH7WIR8zCbVGHZ6CxIQrvzrVmeWCrlWTRf5LuLA9aqrYNiSRemx4D/H4Q
OS/P4M531x7EP2n1Wld48KI55OjPuhvQnWrTSp4NVJOt6SrWHpFTMdOysYLccpGO
252cLvPucx3cS0nRD83O52PU9FN3EDEhLktZNAzS4ILtJaibBD5P0q1IQjCmy3ru
jkAXUknmtsc=
=3UMh
-----END PGP PUBLIC KEY BLOCK-----
CLOUD_KEY
    cat > "$LAB/yum.conf" <<REPO
[main]
reposdir=$LAB/empty
cachedir=/var/cache/yum/swift-course
keepcache=0
plugins=0
gpgcheck=1
sslverify=1
exactarch=1
obsoletes=1
timeout=18
retries=4
REPO
    for name in os updates extras train; do
        path="$name/x86_64"
        key=$YUMKEY
        if [[ $name == train ]]; then
            path=cloud/x86_64/openstack-train
            key=$LAB/cloud.asc
        fi
        cat >> "$LAB/yum.conf" <<REPO

[course-$name]
name=CentOS 7.9.2009 $name archive for Swift lab
baseurl=https://mirrors.aliyun.com/centos-vault/7.9.2009/$path/
        https://mirrors.huaweicloud.com/centos-vault/7.9.2009/$path/
failovermethod=priority
enabled=1
gpgcheck=1
gpgkey=file://$key
REPO
    done
}

check_repositories() {
    phase 'Check Aliyun / Huawei Cloud archives for CentOS 7 and OpenStack Train'
    write_repoconf
    date -R
    yum -c "$LAB/yum.conf" --noplugins list openstack-swift-proxy python2-swiftclient ||
        fail 'Repository check failed. Check DNS, system time and mirror HTTPS connectivity. Keep TLS verification on.'
    echo '[OK] Repository metadata loaded.'
}

install_packages() {
    phase 'Install signed CentOS 7 and OpenStack Train RPMs'
    local packages=(openstack-swift-proxy openstack-swift-account openstack-swift-container
                    openstack-swift-object python2-swiftclient openstack-selinux memcached
                    attr diffutils curl)
    yum -c "$LAB/yum.conf" --noplugins -y install "${packages[@]}" ||
        fail "Yum failed. Check IPv4, DNS, date and HTTPS archive access. Rerun the installer after fixing the error."
    rpm -q "${packages[@]}"
    command -v swift >/dev/null || fail 'Swift client not installed.'
    command -v swift-ring-builder >/dev/null || fail 'Missing swift-ring-builder.'
    id swift >/dev/null
}

write_config() {
    phase 'Configure localhost Swift and TempAuth'
    local secret prefix suffix obj port cfg f
    umask 077
    if [[ ! -f "$LAB/.original-saved" ]]; then
        if [[ -d "$CONF" ]]; then cp -a "$CONF" "$LAB/original/"; fi
        if [[ -f "$CACHE_CONF" ]]; then cp -a "$CACHE_CONF" "$LAB/original/"; fi
        touch "$LAB/.original-saved"
    fi
    if [[ ! -s "$LAB/ids" ]]; then
        printf '%s %s %s\n' "$(new_id)" "$(new_id)" "$(new_id)" > "$LAB/ids.new"
        mv "$LAB/ids.new" "$LAB/ids"
    fi
    read -r secret prefix suffix < "$LAB/ids"
    [[ $secret =~ ^[0-9a-f]{32}$ && $prefix =~ ^[0-9a-f]{32}$ && $suffix =~ ^[0-9a-f]{32}$ ]] ||
        fail 'Invalid saved lab settings. Do not replace them on an existing data directory.'
    install -d -o root -g swift -m 0750 "$CONF"
    install -d -o swift -g swift -m 0750 "$DISK" /var/cache/swift
    if command -v restorecon >/dev/null 2>&1; then restorecon "$DISK" /var/cache/swift; fi
    # install -d creates missing parent directories with 0755. Check that swift can use the storage.
    local probe
    probe=$(runuser -u swift -- mktemp "$DISK/.attr.XXXXXXXX")
    if ! runuser -u swift -- setfattr -n user.swift_probe -v ok "$probe"; then
        rm -f -- "$probe"
        fail 'The lab filesystem must support user extended attributes (use local XFS or ext4).'
    fi
    rm -f -- "$probe"
    cat > "$LAB/build/swift.conf" <<CFG
[swift-hash]
swift_hash_path_prefix = $prefix
swift_hash_path_suffix = $suffix

[storage-policy:0]
name = lab
policy_type = replication
default = yes
CFG
    cat > "$LAB/build/proxy-server.conf" <<CFG
[DEFAULT]
user = swift
bind_ip = 127.0.0.1
bind_port = 8080
workers = 1
swift_dir = /etc/swift

[pipeline:main]
pipeline = catch_errors gatekeeper healthcheck proxy-logging cache listing_formats tempauth proxy-server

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

[filter:tempauth]
use = egg:swift#tempauth
user_lab_student = $secret .admin
CFG
    for obj in account container object; do
        case "$obj" in
            account) port=6202 ;;
            container) port=6201 ;;
            object) port=6200 ;;
        esac
        cfg=$LAB/build/$obj-server.conf
        cat > "$cfg" <<CFG
[DEFAULT]
user = swift
bind_ip = 127.0.0.1
bind_port = $port
workers = 1
devices = /srv/node
swift_dir = /etc/swift
mount_check = false
disable_fallocate = true
recon_cache_path = /var/cache/swift

[pipeline:main]
pipeline = healthcheck $obj-server

[app:$obj-server]
use = egg:swift#$obj

[filter:healthcheck]
use = egg:swift#healthcheck
CFG
        if [[ $obj != account ]]; then
            cat >> "$cfg" <<CFG

[$obj-updater]
interval = 15
concurrency = 1
CFG
        fi
    done
    for f in swift.conf proxy-server.conf account-server.conf container-server.conf object-server.conf; do
        install -o root -g swift -m 0640 "$LAB/build/$f" "$CONF/$f"
    done
    cat > "$LAB/build/memcached" <<'CFG'
PORT="11211"
USER="memcached"
MAXCONN="256"
CACHESIZE="32"
OPTIONS="-l 127.0.0.1 -U 0"
CFG
    install -m 0644 "$LAB/build/memcached" "$CACHE_CONF"
    cat > "$ENVFILE" <<CFG
# Load with source from a root Bash terminal. Never include this file in screenshots.
export ST_AUTH_VERSION=1.0
export ST_AUTH=http://127.0.0.1:8080/auth/v1.0
export ST_USER=lab:student
export ST_KEY=$secret
export NO_PROXY="127.0.0.1,localhost\${NO_PROXY:+,\$NO_PROXY}"
export no_proxy="127.0.0.1,localhost\${no_proxy:+,\$no_proxy}"
CFG
    chmod 0600 "$ENVFILE"
    umask 022
}

make_rings() {
    phase 'Build one-replica account, container and object rings'
    local tmp obj port rc
    tmp=$(mktemp -d "$LAB/rings.XXXXXXXX")
    (
        cd "$tmp"
        for obj in account container object; do
            case "$obj" in
                account) port=6202 ;;
                container) port=6201 ;;
                object) port=6200 ;;
            esac
            swift-ring-builder "$obj.builder" create 8 1 1
            swift-ring-builder "$obj.builder" add "r1z1-127.0.0.1:$port/lab1" 100
            rc=0
            swift-ring-builder "$obj.builder" rebalance || rc=$?
            [[ $rc -le 1 && -s "$obj.ring.gz" ]] || fail "Ring rebalance failed for $obj."
            swift-ring-builder "$obj.builder" validate
            install -o root -g swift -m 0640 "$obj.ring.gz" "$obj.builder" "$CONF/"
        done
    )
    if command -v restorecon >/dev/null 2>&1; then
        restorecon -R "$CONF" "$DISK" /var/cache/swift "$CACHE_CONF"
    fi
    systemctl daemon-reload
    touch "$READY"
}

require_lab() {
    [[ -f $OWNER_FILE && -f $READY && -r $ENVFILE ]] || fail 'Run bash /root/swiftcn.sh install first.'
}
check_swift() {
    local count
    # shellcheck disable=SC1090
    source "$ENVFILE"
    for count in {1..15}; do
        if curl --noproxy '*' -fsS --max-time 2 http://127.0.0.1:8080/healthcheck >/dev/null 2>&1 &&
            timeout 8 swift --retries 0 stat > "$LAB/check.txt" 2> "$LAB/check.err" &&
            grep -q 'AUTH_lab' "$LAB/check.txt"; then
            cat "$LAB/check.txt"
            printf '\n[OK] Swift is ready. Run the following in your current Bash terminal:\n'
            printf 'source %s\ncd %s/files\nswift stat\n' "$ENVFILE" "$LAB"
            return 0
        fi
        sleep 1
    done
    systemctl --no-pager --full is-active "${UNITS[@]}" || true
    if [[ -s $LAB/check.err ]]; then tail -n 6 "$LAB/check.err" >&2; fi
    fail 'No authenticated account response. Run bash /root/swiftcn.sh status and inspect the service logs.'
}

start_lab() {
    require_lab
    phase 'Start Swift on 127.0.0.1'
    local unit
    for unit in "${UNITS[@]}"; do
        systemctl start "$unit" || {
            systemctl --no-pager --full status "$unit" || true
            fail "Could not start $unit. Inspect journalctl -u $unit -n 30 --no-pager."
        }
    done
    phase 'Verify authentication and account access'
    check_swift
}

assert_host
case "${1:-install}" in
    install)
        if [[ ! -f $READY ]]; then
            prepare_lab
            check_repositories
            install_packages
            write_config
            make_rings
        fi
        start_lab
        ;;
    repos) prepare_lab; check_repositories ;;
    start) start_lab ;;
    status)
        require_lab
        for unit in "${UNITS[@]}"; do
            printf '%-40s ' "$unit"
            systemctl is-active "$unit" || true
        done
        ss -lnt | awk 'NR==1 || $4 ~ /:(8080|6200|6201|6202|11211)$/'
        ;;
    stop)
        require_lab
        systemctl stop "${UNITS[@]}"
        printf 'Lab stopped. Data retained in %s.\n' "$DISK"
        ;;
    *) fail 'Usage: bash /root/swiftcn.sh [install|repos|start|status|stop]' ;;
esac
