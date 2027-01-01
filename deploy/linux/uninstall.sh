#!/bin/sh
set -eu
unit="$HOME/.config/systemd/user/abox.service"
if [ ! -f "$unit" ] || ! grep -Fxq 'ExecStart=%h/.local/bin/abox run' "$unit"; then
    echo '未找到本安装包的用户服务' >&2
    exit 1
fi
systemctl --user disable --now abox.service
rm -f "$unit" "$HOME/.local/bin/abox"
helpers="$HOME/.local/share/abox/installer"
for item in install.sh uninstall.sh get.sh manage.sh abox.service previous; do
    rm -f "$helpers/$item"
done
rmdir "$helpers" 2>/dev/null || true
systemctl --user daemon-reload
echo '已卸载 ABox。配置、配对、传输队列和收件箱均已保留。'
