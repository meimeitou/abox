#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"
echo 'ABox Windows ARM64 — 请在 Password 提示处输入 Mac 管理员密码并回车，输入时不会显示字符。'
if ! command -v vagrant >/dev/null; then
  pkg=/opt/homebrew/Caskroom/vagrant/2.4.9/vagrant.pkg
  /usr/sbin/spctl -a -vv -t install "$pkg"
  /usr/bin/sudo /usr/sbin/installer -pkg "$pkg" -target /
fi
if ! command -v VBoxManage >/dev/null; then
  pkg=/Volumes/VirtualBox/VirtualBox.pkg
  if [[ ! -f "$pkg" ]]; then
    hdiutil attach -readonly -nobrowse "$HOME"/Library/Caches/Homebrew/downloads/*VirtualBox-7.2.24-175303-macOSArm64.dmg
  fi
  /usr/sbin/spctl -a -vv -t install "$pkg"
  /usr/bin/sudo /usr/sbin/installer -pkg "$pkg" -target /
fi
vagrant --version
VBoxManage --version
echo "工具已安装，开始导入 Windows 并验证网络。"
./start.sh 2>&1 | tee -a "$HOME/Downloads/abox-arm-lab/setup.log"
