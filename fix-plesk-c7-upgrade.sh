#!/bin/bash
# Get yum working on a CentOS 7 Plesk server, then upgrade Plesk to the latest release.
#   bash fix-plesk-c7-upgrade.sh              fix repos, ask, upgrade
#   bash fix-plesk-c7-upgrade.sh --yes        don't ask (take the snapshot first!)
#   bash fix-plesk-c7-upgrade.sh --repos-only fix repos only, no upgrade
# Everything it changes is backed up or put back on exit (Ctrl+C included).
set -u
YES=0; ONLY=0
for a in "$@"; do case $a in -y|--yes) YES=1 ;; --repos-only) ONLY=1 ;; esac; done
D=${REPO_DIR:-/etc/yum.repos.d}
P=${PRIO_CONF:-/etc/yum/pluginconf.d/priorities.conf}
STAMP=$(date +%F-%H%M)
BK=/root/yum.repos.d.bak-$STAMP
OUT=/root/plesk-upgrade-$STAMP.log
DISABLED=""; PRIO_OFF=0
PY=$(command -v python || command -v python2 || command -v python3)

cleanup() {
  for r in $DISABLED; do
    yum-config-manager --enable "$r" >/dev/null 2>&1 && echo "== re-enabled repo $r (it was unreachable; left as it was before)"
  done
  if [ $PRIO_OFF = 1 ]; then sed -i 's/^enabled\s*=\s*0/enabled=1/' "$P"; echo "== priorities plugin re-enabled"; fi
}
trap cleanup EXIT

# Only for CentOS 7 / CloudLinux 7 / RHEL 7: the vault and EPEL paths below are 7-only,
# and on CentOS 8 they would point repos at the wrong release and break yum.
OSFILE=${OS_RELEASE:-/etc/os-release}
OSNAME=$( . "$OSFILE" 2>/dev/null; echo "${PRETTY_NAME:-unknown}" )
OSVER=$( . "$OSFILE" 2>/dev/null; echo "${VERSION_ID:-}" )
OSID=$( . "$OSFILE" 2>/dev/null; echo "${ID:-} ${ID_LIKE:-}" )
case "$OSVER" in 7|7.*) ;; *) OSVER=bad ;; esac
case "$OSID" in *rhel*|*centos*|*cloudlinux*) ;; *) OSVER=bad ;; esac
if [ "$OSVER" = bad ]; then
  echo "!! This script is only for CentOS 7 / CloudLinux 7 / RHEL 7. This server is: $OSNAME"
  echo "   Nothing was changed."; exit 1
fi

echo "== $(hostname): backing up $D to $BK"; cp -a "$D" "$BK"

# another yum/installer running? wait up to 5 min
for i in $(seq 60); do [ -e /var/run/yum.pid ] && kill -0 "$(cat /var/run/yum.pid 2>/dev/null)" 2>/dev/null || break
  [ $i = 1 ] && echo "== waiting for another yum process to finish..."; sleep 5; done
command -v yum-complete-transaction >/dev/null && yum-complete-transaction --cleanup-only -q >/dev/null 2>&1

echo "== CentOS repos -> vault.centos.org, EPEL -> archives.fedoraproject.org"
# Per [section]: comment out dead mirrorlist/metalink lines, then make sure the section has a
# working baseurl - rewrite a dead one in place, or build one from the mirrorlist's repo= value.
# Works whatever state the file is in (no baseurl line, already half-fixed, re-run).
PY=$(command -v python || command -v python2 || command -v python3)
FILES=$(grep -lE 'mirror(list)?\.centos\.org|mirrors\.fedoraproject\.org/.*repo=epel|download\.fedoraproject\.org/pub/epel/7' $D/*.repo 2>/dev/null)
[ -n "$FILES" ] && "$PY" - $FILES <<'PYEOF'
import re, sys
VAULT = 'http://vault.centos.org/7.9.2009/'
EPEL = 'https://archives.fedoraproject.org/pub/archive/epel/7/'
DEAD_LIST = re.compile(r'^\s*#?\s*(mirrorlist|metalink)\s*=.*(mirrorlist\.centos\.org|mirrors\.fedoraproject\.org/.*repo=epel)')
REWRITE = [(re.compile(r'https?://mirror\.centos\.org/(centos|\$contentdir)/(7|\$releasever)/'), VAULT),
           (re.compile(r'https?://download\.fedoraproject\.org/pub/epel/(7|\$releasever)/'), EPEL)]
def from_list(line):
    m = re.search(r'[?&]repo=([\w-]+)', line)
    if not m: return None
    r = m.group(1)
    if 'centos.org' in line: return VAULT + r + '/$basearch/'
    return {'epel-7': EPEL + '$basearch/', 'epel-debug-7': EPEL + '$basearch/debug/',
            'epel-source-7': EPEL + 'SRPMS/',
            'epel-testing-7': EPEL.replace('/7/', '/testing/7/') + '$basearch/'}.get(r)
for path in sys.argv[1:]:
    text = open(path).read()
    secs, cur = [], []
    for l in text.split('\n'):
        if re.match(r'\s*\[', l) and cur: secs.append(cur); cur = []
        cur.append(l)
    secs.append(cur)
    for s in secs:
        lists = [i for i, l in enumerate(s) if DEAD_LIST.match(l)]
        if not lists and not any(p.search(l) for l in s for p, _ in REWRITE): continue
        for i in lists:
            if not s[i].lstrip().startswith('#'): s[i] = '#' + s[i].lstrip()
        bases = [i for i, l in enumerate(s) if re.match(r'\s*baseurl\s*=', l)]
        ok = False
        for i in bases:
            new = s[i]
            for p, rep in REWRITE: new = p.sub(rep, new)
            s[i] = new
            if not any(p.search(new) for p, _ in REWRITE): ok = True
        if ok: continue
        for i in bases: s[i] = '#' + s[i].lstrip()
        url = None
        for i in lists:
            url = from_list(s[i])
            if url: s.insert(i + 1, 'baseurl=' + url); break
        if not url:
            for l in s:
                m = re.match(r'\s*#\s*baseurl\s*=\s*(\S+)', l)
                if m and any(p.search(m.group(1)) for p, _ in REWRITE):
                    new = m.group(1)
                    for p, rep in REWRITE: new = p.sub(rep, new)
                    s.insert(1, 'baseurl=' + new); url = new; break
        if not url: print('   !! %s %s: no baseurl could be worked out, fix by hand' % (path, s[0].strip()))
    new_text = '\n'.join('\n'.join(s) for s in secs)
    if new_text != text:
        open(path, 'w').write(new_text); print('   fixed ' + path)
PYEOF

echo "== Testing every enabled repo on its own"
yum clean all >/dev/null 2>&1
IDS=$("$PY" - $D/*.repo <<'PYEOF'
import re, sys
for p in sys.argv[1:]:
    sec, en = None, []
    for l in open(p):
        m = re.match(r'\s*\[([^\]]+)\]', l)
        if m: sec = m.group(1).strip(); en.append([sec, True]); continue
        m = re.match(r'\s*enabled\s*=\s*(\S+)', l)
        if sec and m: en[-1][1] = m.group(1).lower() in ('1', 'true', 'yes')
    for s, e in en:
        if e: print(s)
PYEOF
)
BAD=""
for r in $IDS; do
  if timeout 180 yum -q --disablerepo='*' --enablerepo="$r" makecache fast >/dev/null 2>&1; then echo "   ok   $r"
  else echo "   DEAD $r"; BAD="$BAD $r"; fi
done
for r in $BAD; do
  case $r in
    epel) echo "!! epel is unreachable and Plesk requires it - check network/DNS (curl -I https://archives.fedoraproject.org)"; exit 1 ;;
  esac
  if command -v yum-config-manager >/dev/null && yum-config-manager --disable "$r" >/dev/null 2>&1; then
    DISABLED="$DISABLED $r"; echo "   disabled $r for this run (switched back on at the end)"
  else
    echo "!! $r is unreachable and could not be disabled (yum-utils missing?). Disable it by hand: set enabled=0 for [$r] in $D"; exit 1
  fi
done

echo "== Rebuilding yum cache"
ERR=$(yum makecache 2>&1 | grep -iE 'error|could not|cannot find|failure' | sort -u)
if [ -n "$ERR" ]; then
  echo "!! yum still has repo errors - send this output to the team:"; echo "$ERR"; exit 1
fi
echo "   all repos OK"

[ $ONLY = 1 ] && { echo "Repos fixed (--repos-only); upgrade skipped."; exit 0; }
if [ $YES = 0 ]; then
  read -rp "Snapshot/backup taken? Run the Plesk upgrade now? [y/N] " a </dev/tty
  [ "$a" = y ] || { echo "Repos fixed; upgrade skipped."; exit 0; }
fi

if grep -qE '^enabled\s*=\s*1' "$P" 2>/dev/null; then
  sed -i 's/^enabled\s*=\s*1/enabled=0/' "$P"; PRIO_OFF=1
  echo "== priorities plugin disabled for this run"
fi

BEFORE=$(plesk version 2>/dev/null | sed -n 's/^ *Product version: *//p')
upgrade() { plesk installer --select-release-latest --upgrade-installed-components 2>&1 | tee -a "$OUT"; return "${PIPESTATUS[0]}"; }
echo "== Running Plesk upgrade (output also saved to $OUT)"
upgrade; RC=$?

# Known failure: old Plesk repos in a static plesk.repo keep the 17.x packages in the transaction
if [ $RC -ne 0 ] && grep -q 'transaction check vs depsolve' "$OUT" && [ -f "$D/plesk.repo" ]; then
  echo "== Known failure 'transaction check vs depsolve': moving $D/plesk.repo aside and retrying once"
  mv "$D/plesk.repo" "/root/plesk.repo.moved-$STAMP"; yum clean all >/dev/null 2>&1
  upgrade; RC=$?
  if [ $RC -ne 0 ] && [ ! -f "$D/plesk.repo" ]; then
    mv "/root/plesk.repo.moved-$STAMP" "$D/plesk.repo"; echo "   retry failed - plesk.repo put back"
  elif [ $RC -eq 0 ]; then
    echo "   retry worked - old file kept at /root/plesk.repo.moved-$STAMP"
  fi
fi

AFTER=$(plesk version 2>/dev/null | sed -n 's/^ *Product version: *//p')
echo "== Result on $(hostname)"
echo "   Plesk:    $BEFORE  ->  $AFTER"
echo "   postfix:  $(rpm -q postfix)"
echo "   services: $(for s in psa sw-cp-server sw-engine postfix; do printf '%s=%s ' $s "$(systemctl is-active $s)"; done)"
if [ $RC -ne 0 ]; then
  echo "!! Upgrade FAILED (exit $RC). Plesk is unchanged unless the version above moved."
  echo "   Send the team these lines plus $OUT:"
  grep -E 'ERROR|Error|requires|conflicts|needed by' "$OUT" | sort -u | tail -15
  exit $RC
fi
echo "== Upgrade OK"
