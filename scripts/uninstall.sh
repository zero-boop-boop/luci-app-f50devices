#!/bin/sh
# SPDX-License-Identifier: MIT
set -eu
[ "$(id -u)" = 0 ] || exit 1
[ -f /usr/share/f50dm/manifest.txt ] || { echo '未找到安装记录'; exit 1; }
cp /usr/share/f50dm/manifest.txt /tmp/f50dm-uninstall-manifest.txt
if [ -x /etc/init.d/f50dm ]; then /etc/init.d/f50dm stop; /etc/init.d/f50dm disable; fi
/usr/libexec/f50dm release
while IFS= read -r file; do
    case "$file" in
        etc/config/f50dm) : ;;
        usr/lib/lua/f50dm.lua|usr/libexec/f50dm|usr/libexec/f50dm-rpc|usr/libexec/f50dm-uci|usr/libexec/rpcd/luci.f50devices|etc/init.d/f50dm|usr/share/rpcd/acl.d/luci-app-f50devices.json|usr/share/luci/menu.d/luci-app-f50devices.json|lib/upgrade/keep.d/f50dm|www/luci-static/resources/view/f50devices/index.js|www/luci-static/resources/view/f50devices/style.css) rm -f "/$file" ;;
        *) echo "拒绝删除未识别路径：$file"; exit 1 ;;
    esac
done < /tmp/f50dm-uninstall-manifest.txt
rm -f /usr/share/f50dm/manifest.txt /usr/share/f50dm/uninstall.sh /usr/share/f50dm/rollback.sh
rm -f /tmp/f50dm/state.json /tmp/f50dm/status.json /tmp/f50dm/transaction.nft /tmp/f50dm/nft.out /tmp/f50dm/enforce.out
if [ "${1:-}" = --purge ]; then
    rm -f /etc/config/f50dm /etc/f50dm/totals.json /etc/f50dm/totals.json.bak
fi
/etc/init.d/rpcd reload
rm -f /tmp/luci-indexcache /tmp/luci-indexcache.*.json
echo '插件已卸载；默认保留备注、封禁配置和累计数据。'
