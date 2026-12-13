#!/bin/sh
# SPDX-License-Identifier: MIT
set -eu
cd "$(dirname "$0")"
[ "$(id -u)" = 0 ] || { echo '需要管理员权限'; exit 1; }
protect=$(printf '%s' "${1:-}" | tr 'A-F' 'a-f')
printf '%s\n' "$protect" | grep -Eq '^([0-9a-f]{2}:){5}[0-9a-f]{2}$' || { echo '请提供需要保护的管理设备地址'; exit 1; }
for cmd in lua ucode nft ubus uci flock sha256sum; do command -v "$cmd" >/dev/null || { echo "缺少依赖：$cmd"; exit 1; }; done
lua -e 'require("luci.jsonc");require("nixio");require("ubus")'
ucode -e 'require("uci");require("fs");'
[ -d /sys/class/net/br-lan/brif ] || { echo '未找到受支持的局域网桥'; exit 1; }
sha256sum -c SHA256SUMS >/dev/null
# Verify code before replacing any files.
for file in $(find root -type f -name '*.lua') root/usr/libexec/f50dm root/usr/libexec/f50dm-rpc; do
    F50_SYNTAX="$file" lua -e 'assert(loadfile(os.getenv("F50_SYNTAX")))'
done
backup=/root/f50dm-backups/$(date +%Y%m%d-%H%M%S)-$$
mkdir -p "$backup"; chmod 700 "$backup"
cp manifest.txt "$backup/manifest.txt"
if [ -x /etc/init.d/f50dm ]; then /etc/init.d/f50dm stop; fi
: > "$backup/existing.txt"
while IFS= read -r file; do [ ! -f "/$file" ] || printf '%s\n' "$file" >> "$backup/existing.txt"; done < manifest.txt
for file in etc/config/f50dm etc/f50dm/totals.json etc/f50dm/totals.json.bak usr/share/f50dm/manifest.txt; do
    if [ -f "/$file" ] && ! grep -qxF "$file" "$backup/existing.txt"; then printf '%s\n' "$file" >> "$backup/existing.txt"; fi
done
if [ -s "$backup/existing.txt" ]; then
    tar -czf "$backup/files.tar.gz" -C / -T "$backup/existing.txt"
else
    dd if=/dev/zero bs=1024 count=1 2>/dev/null | gzip > "$backup/files.tar.gz"
fi
cp uninstall.sh rollback.sh "$backup/"
while IFS= read -r file; do
    if [ "$file" = etc/config/f50dm ] && [ -f "/$file" ]; then continue; fi
    mkdir -p "$(dirname "/$file")"
    cp -p "root/$file" "/$file"
done < manifest.txt
mkdir -p /usr/share/f50dm /etc/f50dm /tmp/f50dm
chmod 700 /etc/f50dm /tmp/f50dm
cp manifest.txt /usr/share/f50dm/manifest.txt
cp uninstall.sh rollback.sh /usr/share/f50dm/
uci -q del_list f50dm.main.protected_mac="$protect" || :
uci add_list f50dm.main.protected_mac="$protect"
uci commit f50dm
/etc/init.d/f50dm enable
/etc/init.d/f50dm start
/etc/init.d/rpcd reload
rm -f /tmp/luci-indexcache /tmp/luci-indexcache.*.json
echo "安装完成，备份：$backup"
echo '页面：/cgi-bin/luci/admin/network/f50devices'
