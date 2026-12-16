#!/bin/bash
# Old name, kept so existing one-liners keep working: fetches and runs the current
# multi-OS script, fix-plesk-upgrade.sh, passing any flags through.
U=https://raw.githubusercontent.com/amarkrishna-lw/plesk-c7-upgrade-fix/main/fix-plesk-upgrade.sh
curl -fsSL "$U" -o /root/fix-plesk-upgrade.sh && exec bash /root/fix-plesk-upgrade.sh "$@"
echo "!! could not download $U"; exit 1
