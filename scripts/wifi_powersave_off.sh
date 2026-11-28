#!/bin/bash
# Keep WiFi power saving OFF on the CardputerZero (safe to run repeatedly).
#
#   ./wifi_powersave_off.sh            show status (no changes, no sudo needed)
#   sudo ./wifi_powersave_off.sh --apply
#
# --apply does four things:
#   1. NetworkManager global default: wifi.powersave = 2 (disable)
#   2. Every saved WiFi connection: 802-11-wireless.powersave = 2
#   3. A NetworkManager dispatcher hook that runs "iw ... power_save off"
#      every time a wlan interface comes up (survives reconnects, launcher
#      WiFi toggles and reboots)
#   4. Turns power saving off right now on every wlan interface
# It never restarts NetworkManager or reconnects, so SSH stays up.

CONF=/etc/NetworkManager/conf.d/wifi-powersave-off.conf
HOOK=/etc/NetworkManager/dispatcher.d/99-wifi-powersave-off

wlan_ifaces() { ls /sys/class/net 2>/dev/null | grep '^wlan'; }

status() {
    echo "== driver power_save =="
    for i in $(wlan_ifaces); do
        printf '  %-6s %s\n' "$i" "$(iw dev "$i" get power_save 2>&1)"
    done
    echo "== NetworkManager global default =="
    if [ -f "$CONF" ]; then sed 's/^/  /' "$CONF"; else echo "  (missing: $CONF)"; fi
    echo "== dispatcher hook =="
    if [ -x "$HOOK" ]; then echo "  installed: $HOOK"; else echo "  (missing: $HOOK)"; fi
    echo "== saved WiFi connections (2 = disable, default = use global) =="
    nmcli -t -f NAME,TYPE connection show | awk -F: '$2 ~ /wireless/ {print $1}' |
    while IFS= read -r c; do
        printf '  %-28s %s\n' "$c" "$(nmcli -g 802-11-wireless.powersave connection show "$c")"
    done
}

apply() {
    if [ "$(id -u)" -ne 0 ]; then echo "Run with sudo for --apply."; exit 1; fi

    printf '[connection]\nwifi.powersave = 2\n' > "$CONF"
    echo "wrote $CONF"

    cat > "$HOOK" <<'EOF'
#!/bin/sh
# Installed by wifi_powersave_off.sh: force WiFi power saving off when a wlan comes up.
case "$1" in wlan*) ;; *) exit 0 ;; esac
case "$2" in up|connectivity-change|reapply) iw dev "$1" set power_save off 2>/dev/null ;; esac
exit 0
EOF
    chmod 755 "$HOOK"
    echo "installed $HOOK"

    nmcli -t -f NAME,TYPE connection show | awk -F: '$2 ~ /wireless/ {print $1}' |
    while IFS= read -r c; do
        nmcli connection modify "$c" 802-11-wireless.powersave 2 && echo "set powersave=disable: $c"
    done

    for i in $(wlan_ifaces); do
        iw dev "$i" set power_save off && echo "power_save off now: $i"
    done
    echo
    status
}

case "${1:-}" in
    --apply) apply ;;
    ""|--check) status ;;
    *) sed -n '2,15p' "$0"; exit 1 ;;
esac
