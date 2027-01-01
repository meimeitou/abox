#!/bin/sh
# Install or upgrade the per-user service. Never migrate or delete an identity.
set -eu
umask 077
here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
binary="$here/abox"
setup=false
linger=false
for arg in "$@"; do
    case "$arg" in
        --setup) setup=true ;;
        --linger) linger=true ;;
        --help|-h) echo "usage: $0 [path/to/abox] [--setup] [--linger]"; exit 0 ;;
        -*) echo "unknown option: $arg" >&2; exit 2 ;;
        *) binary=$arg ;;
    esac
done
[ -x "$binary" ] || { echo "missing executable: $binary" >&2; exit 1; }
if [ "$binary" = "$here/abox" ] && [ -f "$here/SHA256SUMS" ]; then
    (cd "$here" && sha256sum -c SHA256SUMS)
fi
"$binary" --version
systemctl --user show-environment >/dev/null || {
    echo '需要可用的 systemd 用户会话，也可以改用 abox init 和 abox run' >&2
    exit 1
}
app="$HOME/.local/bin/abox"
unit="$HOME/.config/systemd/user/abox.service"
export ABOX_CONFIG="$HOME/.config/abox/client.toml"
mkdir -p "$HOME/.local/bin" "$HOME/.config/systemd/user" "$HOME/.config/abox"
stage=$(mktemp -d "$HOME/.local/bin/.abox.XXXXXXXX")
trap 'rm -rf "$stage"' EXIT
install -m755 "$binary" "$stage/abox"
if [ ! -f "$ABOX_CONFIG" ]; then
    name=$(hostname)
    if "$setup"; then
        printf '设备名称 [%s] › ' "$name"
        read -r answer
        name=${answer:-$name}
    fi
    "$stage/abox" init --name "$name"
fi
"$stage/abox" check
if [ -f "$app" ]; then cp -p "$app" "$stage/old"; fi
if [ -f "$unit" ]; then cp -p "$unit" "$stage/unit"; fi
active=false
enabled=false
if systemctl --user is-active --quiet abox.service; then active=true; fi
if systemctl --user is-enabled --quiet abox.service; then enabled=true; fi
rollback() {
    echo '安装后检查失败，正在恢复原程序和服务' >&2
    systemctl --user stop abox.service || true
    if ! "$enabled"; then systemctl --user disable abox.service || true; fi
    if [ -f "$stage/old" ]; then mv -f "$stage/old" "$app"; else rm -f "$app"; fi
    if [ -f "$stage/unit" ]; then cp -p "$stage/unit" "$unit"; else rm -f "$unit"; fi
    systemctl --user daemon-reload
    if "$active"; then systemctl --user restart abox.service; fi
    exit 1
}
mv -f "$stage/abox" "$app"
install -m644 "$here/abox.service" "$unit" || rollback
systemctl --user daemon-reload && systemctl --user enable abox.service && systemctl --user restart abox.service || rollback
for n in 1 2 3 4 5 6 7 8 9 10; do
    sleep 1
    if systemctl --user is-active --quiet abox.service && "$app" --json status 2>/dev/null | grep -Eq '"id":"[0-9a-f]{64}"'; then
        helpers="$HOME/.local/share/abox/installer"
        mkdir -p "$helpers"
        if [ -f "$stage/old" ] && ! cmp -s "$stage/old" "$app"; then
            install -m755 "$stage/old" "$helpers/previous.new"
            mv -f "$helpers/previous.new" "$helpers/previous"
        fi
        for item in install.sh uninstall.sh get.sh manage.sh abox.service; do
            if [ "$here" != "$helpers" ]; then
                install -m755 "$here/$item" "$helpers/$item.new"
                mv -f "$helpers/$item.new" "$helpers/$item"
            fi
        done
        if "$linger"; then loginctl enable-linger "$(id -un)"; fi
        echo "服务已启动。运行 $app 打开菜单。"
        if "$setup"; then "$app"; fi
        exit 0
    fi
done
journalctl --user -u abox.service -n 5 --no-pager || true
rollback
