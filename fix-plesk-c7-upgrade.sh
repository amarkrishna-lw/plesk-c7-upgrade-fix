#!/bin/bash
# Fix CentOS 7 EOL repos + EPEL archive, then (optionally) run the Plesk upgrade
# with the yum priorities plugin turned off for that run only.
set -u
D=/etc/yum.repos.d
P=/etc/yum/pluginconf.d/priorities.conf
BK=/root/yum.repos.d.bak-$(date +%F-%H%M)

echo "== $(hostname): backing up $D to $BK"; cp -a "$D" "$BK"

echo "== CentOS repos -> vault.centos.org"
for f in $(grep -lE 'mirrorlist\.centos\.org|mirror\.centos\.org' $D/*.repo 2>/dev/null); do
  sed -i -e '/mirrorlist\.centos\.org/s|^mirrorlist=|#mirrorlist=|' \
         -e 's|^#\?baseurl=http://mirror\.centos\.org/centos/\(7\|\$releasever\)/|baseurl=http://vault.centos.org/7.9.2009/|' "$f"
  echo "   fixed $f"
done

echo "== EPEL -> archives.fedoraproject.org"
for f in $(grep -lE 'metalink\?repo=epel|download\.fedoraproject\.org/pub/epel/7' $D/*.repo 2>/dev/null); do
  sed -i -e '/metalink?repo=epel/s|^metalink=|#metalink=|' \
         -e 's|^#\?baseurl=http://download\.fedoraproject\.org/pub/epel/7/|baseurl=https://archives.fedoraproject.org/pub/archive/epel/7/|' "$f"
  echo "   fixed $f"
done

echo "== Rebuilding yum cache"
yum clean all >/dev/null
ERR=$(yum makecache 2>&1 | grep -iE 'error|could not|cannot find' | sort -u)
if [ -n "$ERR" ]; then
  echo "!! yum still has repo errors - fix these before upgrading:"; echo "$ERR"; exit 1
fi
echo "   all repos OK"

read -rp "Snapshot/backup taken? Run the Plesk upgrade now? [y/N] " a
[ "$a" = y ] || { echo "Repos fixed; upgrade skipped."; exit 0; }

if grep -qE '^enabled\s*=\s*1' "$P" 2>/dev/null; then
  sed -i 's/^enabled\s*=\s*1/enabled=0/' "$P"
  trap 'sed -i "s/^enabled\s*=\s*0/enabled=1/" "$P"; echo "== priorities plugin re-enabled"' EXIT
  echo "== priorities plugin disabled for this run"
fi

plesk installer --select-release-latest --upgrade-installed-components
echo "== Result"
plesk version | head -1; rpm -q postfix
systemctl is-active psa sw-cp-server sw-engine postfix
