#!/bin/sh
# SPDX-License-Identifier: MIT
set -eu
[ "$(id -u)" = 0 ] || exit 1
backup=${1:-}
case "$backup" in /root/f50dm-backups/*) : ;; *) echo '请提供 /root/f50dm-backups 下的备份目录'; exit 1 ;; esac
[ -f "$backup/files.tar.gz" ] && [ -f "$backup/existing.txt" ] || { echo '备份不完整'; exit 1; }
if [ -x /etc/init.d/f50dm ]; then /etc/init.d/f50dm stop; /etc/init.d/f50dm disable; fi
if [ -x /usr/libexec/f50dm ]; then /usr/libexec/f50dm release; fi
if [ -f /usr/share/f50dm/uninstall.sh ]; then sh /usr/share/f50dm/uninstall.sh; fi
# Remove only plugin config/data that did not exist at the selected backup.
for file in etc/config/f50dm etc/f50dm/totals.json etc/f50dm/totals.json.bak; do
    if ! grep -qxF "$file" "$backup/existing.txt"; then rm -f "/$file"; fi
done
tar -xzf "$backup/files.tar.gz" -C /
if [ -x /etc/init.d/f50dm ]; then /etc/init.d/f50dm enable; /etc/init.d/f50dm start; fi
/etc/init.d/rpcd reload
echo '已恢复选定备份中的插件文件与数据。'
