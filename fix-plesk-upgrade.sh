#!/bin/bash
# fix-plesk-upgrade.sh - get the package manager working on a Plesk server, then upgrade Plesk.
#
#   bash fix-plesk-upgrade.sh              fix repos, ask, upgrade
#   bash fix-plesk-upgrade.sh --yes        don't ask (take the snapshot first!)
#   bash fix-plesk-upgrade.sh --repos-only fix repos only, no upgrade
#
# OS handling:
#   CentOS 7 / CloudLinux 7 / RHEL 7  CentOS repos -> vault 7.9.2009, EPEL 7 -> archive, yum priorities off for the run
#   CentOS 8 / CentOS Stream 8        CentOS repos -> vault 8.5.2111 / 8-stream
#   Alma / Rocky / RHEL / CloudLinux 8-9 (and any other EL)   dead repos off for the run
#   Debian / Ubuntu                   EOL release -> archive.debian.org / old-releases.ubuntu.com,
#                                     dead sources off for the run, interrupted dpkg finished
# Everything it changes is backed up or put back on exit (Ctrl+C included).
set -u
YES=0; ONLY=0
for a in "$@"; do case $a in -y|--yes) YES=1 ;; --repos-only) ONLY=1 ;; esac; done
ROOT=${BACKUP_DIR:-/root}
STAMP=$(date +%F-%H%M)
OUT=$ROOT/plesk-upgrade-$STAMP.log
OSFILE=${OS_RELEASE:-/etc/os-release}
osval() { ( . "$OSFILE" 2>/dev/null; eval "echo \"\${$1:-}\"" ); }
OSID=$(osval ID); OSLIKE=$(osval ID_LIKE); VER=$(osval VERSION_ID); MAJOR=${VER%%.*}
OSNAME=$(osval PRETTY_NAME); [ -n "$OSNAME" ] || OSNAME="unknown ($OSFILE missing?)"
case " $OSID $OSLIKE " in
  *" debian "*|*" ubuntu "*) FAM=deb ;;
  *" rhel "*|*" centos "*|*" fedora "*|*" cloudlinux "*) FAM=rpm ;;
  *) FAM=none ;;
esac
PRIO_OFF=0; DISABLED=""; APT_MARK='#plesk-fix-off# '

cleanup() {
  [ $FAM = rpm ] && for r in $DISABLED; do repo_set "$r" 1; echo "== re-enabled repo $r (it was unreachable; left as it was before)"; done
  if [ $FAM = deb ] && [ -n "$DISABLED" ]; then
    for f in $APT_FILES; do sed -i "s|^$APT_MARK||" "$f"; done
    echo "== re-enabled the apt sources that were unreachable (left as they were before)"
  fi
  if [ $PRIO_OFF = 1 ]; then sed -i 's/^enabled\s*=\s*0/enabled=1/' "$P"; echo "== priorities plugin re-enabled"; fi
}
trap cleanup EXIT

echo "== $(hostname): $OSNAME"
[ $FAM = none ] && { echo "!! Unsupported OS (not EL / Debian / Ubuntu). Nothing was changed."; exit 1; }
command -v plesk >/dev/null || echo "   (note: no 'plesk' command found - is this a Plesk server?)"

######################################################################## RPM family
if [ $FAM = rpm ]; then
D=${REPO_DIR:-/etc/yum.repos.d}
P=${PRIO_CONF:-/etc/yum/pluginconf.d/priorities.conf}
PM=yum; [ "${MAJOR:-0}" -ge 8 ] 2>/dev/null && command -v dnf >/dev/null && PM=dnf
FAST=""; [ $PM = yum ] && FAST=fast
PY=""; for c in python python2 python3 /usr/libexec/platform-python; do command -v $c >/dev/null && { PY=$(command -v $c); break; }; done
[ -n "$PY" ] || { echo "!! No python found (needed to edit repo files). Nothing was changed."; exit 1; }

# repo_set <id> <0|1>: set enabled= for one [section] in whichever .repo file holds it
repo_set() {
  for f in $(grep -lF "[$1]" "$D"/*.repo 2>/dev/null); do
    "$PY" - "$f" "$1" "$2" <<'PYEOF'
import re, sys
path, rid, val = sys.argv[1:4]
out, insec, done = [], False, False
for l in open(path).read().split('\n'):
    m = re.match(r'\s*\[([^\]]+)\]', l)
    if m:
        if insec and not done: out.append('enabled=' + val)
        insec, done = (m.group(1).strip() == rid), False
    elif insec and re.match(r'\s*enabled\s*=', l):
        l, done = 'enabled=' + val, True
    out.append(l)
if insec and not done: out.append('enabled=' + val)
open(path, 'w').write('\n'.join(out))
PYEOF
  done
}

BK=$ROOT/yum.repos.d.bak-$STAMP
echo "== Backing up $D to $BK"; cp -a "$D" "$BK"

for i in $(seq 60); do pgrep -x yum >/dev/null || pgrep -x dnf >/dev/null || break
  [ $i = 1 ] && echo "== waiting for another yum/dnf process to finish..."; sleep 5; done
[ $PM = yum ] && command -v yum-complete-transaction >/dev/null && yum-complete-transaction --cleanup-only -q >/dev/null 2>&1

# EOL CentOS -> vault (and EPEL 7 -> archive)
VAULT=""; SUFFIX=""; EPELFIX=0
if [ "$MAJOR" = 7 ]; then VAULT=http://vault.centos.org/7.9.2009/; SUFFIX='/$basearch/'; EPELFIX=1
elif [ "$OSID" = centos ] && [ "$MAJOR" = 8 ]; then
  SUFFIX='/$basearch/os/'
  case "$OSNAME" in *Stream*) VAULT=http://vault.centos.org/8-stream/ ;; *) VAULT=http://vault.centos.org/8.5.2111/ ;; esac
fi
if [ -n "$VAULT" ]; then
  echo "== EOL release: CentOS repos -> ${VAULT}$( [ $EPELFIX = 1 ] && echo ', EPEL 7 -> archive')"
  FILES=$(grep -lE 'mirror(list)?\.centos\.org|mirrors\.fedoraproject\.org/.*repo=epel|download\.fedoraproject\.org/pub/epel/7' "$D"/*.repo 2>/dev/null)
  # Per [section]: comment out dead mirrorlist/metalink lines, then make sure the section has a
  # working baseurl - rewrite a dead one in place, or build one from the mirrorlist's repo= value.
  [ -n "$FILES" ] && VAULT=$VAULT SUFFIX=$SUFFIX EPELFIX=$EPELFIX "$PY" - $FILES <<'PYEOF'
import os, re, sys
VAULT, SUFFIX, EPELFIX = os.environ['VAULT'], os.environ['SUFFIX'], os.environ['EPELFIX'] == '1'
EPEL = 'https://archives.fedoraproject.org/pub/archive/epel/7/'
dead = r'mirrorlist\.centos\.org' + (r'|mirrors\.fedoraproject\.org/.*repo=epel' if EPELFIX else '')
DEAD_LIST = re.compile(r'^\s*#?\s*(mirrorlist|metalink)\s*=.*(' + dead + ')')
REWRITE = [(re.compile(r'https?://mirror\.centos\.org/(centos|\$contentdir)/([0-9][\w.-]*|\$releasever|\$stream)/'), VAULT)]
if EPELFIX:
    REWRITE.append((re.compile(r'https?://download\.fedoraproject\.org/pub/epel/(7|\$releasever)/'), EPEL))
def from_list(line):
    m = re.search(r'[?&]repo=([\w-]+)', line)
    if not m: return None
    r = m.group(1)
    if 'centos.org' in line: return VAULT + r + SUFFIX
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
fi

echo "== Testing every enabled repo on its own"
$PM clean all >/dev/null 2>&1
IDS=$("$PY" - "$D"/*.repo <<'PYEOF'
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
# A repo with skip_if_unavailable=1 makes yum exit 0 even when it is dead, so check the output too.
DEADPAT='Errno|HTTP Error|[Ff]ailure:|Cannot find a valid baseurl|Cannot retrieve|Could not retrieve|Failed to download|Curl error|Status code: 4|Status code: 5'
for r in $IDS; do
  T_OUT=$(timeout 180 $PM -q --disablerepo='*' --enablerepo="$r" makecache $FAST 2>&1); T_RC=$?
  if [ $T_RC -eq 0 ] && ! printf '%s' "$T_OUT" | grep -qE "$DEADPAT"; then echo "   ok   $r"
  else
    echo "   DEAD $r"
    case $r in epel) echo "!! epel is unreachable and Plesk needs it - check network/DNS from this server"; exit 1 ;; esac
    repo_set "$r" 0; DISABLED="$DISABLED $r"; echo "        disabled for this run (switched back on at the end)"
  fi
done

echo "== Rebuilding $PM cache"
ERR=$($PM makecache 2>&1 | grep -iE 'error|could not|cannot find|failure' | sort -u)
[ -n "$ERR" ] && { echo "!! $PM still has repo errors - send this output to the team:"; echo "$ERR"; exit 1; }
echo "   all repos OK"
fi

######################################################################## Debian / Ubuntu
if [ $FAM = deb ]; then
A=${APT_DIR:-/etc/apt}
CODE=$(osval VERSION_CODENAME); [ -n "$CODE" ] || CODE=$(osval UBUNTU_CODENAME)
[ -n "$CODE" ] || CODE=$(osval VERSION | sed -n 's/.*(\([a-z]*\)).*/\1/p')
[ -n "$CODE" ] || { echo "!! Could not work out the release codename. Nothing was changed."; exit 1; }
APT_FILES=$(ls "$A"/sources.list "$A"/sources.list.d/*.list "$A"/sources.list.d/*.sources 2>/dev/null)
BK=$ROOT/apt-sources.bak-$STAMP
echo "== Backing up apt sources to $BK"; mkdir -p "$BK"; cp -a "$A"/sources.list* "$BK"/ 2>/dev/null

for i in $(seq 60); do pgrep -x apt-get >/dev/null || pgrep -x apt >/dev/null || pgrep -x dpkg >/dev/null || break
  [ $i = 1 ] && echo "== waiting for another apt/dpkg process to finish..."; sleep 5; done
if [ -n "$(dpkg --audit 2>/dev/null)" ]; then echo "== Finishing an interrupted dpkg run"; DEBIAN_FRONTEND=noninteractive dpkg --configure -a; fi

up() { curl -fsI --max-time 20 "$1" >/dev/null 2>&1; }
if [ "$OSID" = debian ] && ! up "http://deb.debian.org/debian/dists/$CODE/Release" && up "http://archive.debian.org/debian/dists/$CODE/Release"; then
  echo "== Debian $CODE is EOL: sources -> archive.debian.org"
  for f in $APT_FILES; do
    sed -i -E -e 's#https?://([a-z0-9.-]+\.)?debian\.org/debian-security#http://archive.debian.org/debian-security#g' \
              -e 's#https?://security\.debian\.org/?([[:space:]])#http://archive.debian.org/debian-security/\1#g' \
              -e 's#https?://([a-z0-9.-]+\.)?debian\.org/debian([/[:space:]])#http://archive.debian.org/debian\2#g' "$f"
  done
  echo 'Acquire::Check-Valid-Until "false";' > "$A/apt.conf.d/99plesk-fix-archive"
elif [ "$OSID" = ubuntu ] && ! up "http://archive.ubuntu.com/ubuntu/dists/$CODE/Release" && up "http://old-releases.ubuntu.com/ubuntu/dists/$CODE/Release"; then
  echo "== Ubuntu $CODE is EOL: sources -> old-releases.ubuntu.com"
  for f in $APT_FILES; do
    sed -i -E 's#https?://([a-z0-9.-]+\.)?(archive|security)\.ubuntu\.com/ubuntu#http://old-releases.ubuntu.com/ubuntu#g' "$f"
  done
fi

echo "== apt-get update"
UPD=$(apt-get update 2>&1)
BADS=$(printf '%s\n' "$UPD" | sed -n "s/^E: The repository '\([^ ']*\) \([^ ']*\).*/\1 \2/p" | sort -u)
while read -r uri suite; do
  [ -n "$uri" ] || continue
  case $uri in *plesk.com*) echo "   DEAD $uri $suite - Plesk's own repo, left for the installer to handle"; continue ;; esac
  echo "   DEAD $uri $suite - disabled for this run (switched back on at the end)"
  u=${uri%/}
  for f in $APT_FILES; do
    case $f in *.sources) grep -qF "$u" "$f" && { echo "!! $u is in deb822 file $f - disable it by hand (Enabled: no)"; exit 1; } ;; esac
    awk -v u="$u" -v s="$suite" -v m="$APT_MARK" '
      $0 !~ /^[ \t]*#/ && (index($0, u " ") || index($0, u "/ ")) && (index($0, " " s " ") || $0 ~ (" " s "[ \t]*$")) { print m $0; next }
      { print }' "$f" > "$f.plesk-fix.tmp" && cat "$f.plesk-fix.tmp" > "$f" && rm -f "$f.plesk-fix.tmp"
  done
  DISABLED="$DISABLED x"
done <<< "$BADS"
if [ -n "$DISABLED" ]; then UPD=$(apt-get update 2>&1); fi
ERR=$(printf '%s\n' "$UPD" | grep -E '^E:' | sort -u)
[ -n "$ERR" ] && { echo "!! apt still has errors - send this output to the team:"; echo "$ERR"; exit 1; }
echo "   all sources OK"
fi

######################################################################## Upgrade
[ $ONLY = 1 ] && { echo "Repos fixed (--repos-only); upgrade skipped."; exit 0; }
if [ $YES = 0 ]; then
  read -rp "Snapshot/backup taken? Run the Plesk upgrade now? [y/N] " a </dev/tty
  [ "$a" = y ] || { echo "Repos fixed; upgrade skipped."; exit 0; }
fi

if [ $FAM = rpm ] && [ "$MAJOR" = 7 ] && grep -qE '^enabled\s*=\s*1' "$P" 2>/dev/null; then
  sed -i 's/^enabled\s*=\s*1/enabled=0/' "$P"; PRIO_OFF=1
  echo "== yum priorities plugin disabled for this run"
fi

pver() { plesk version 2>/dev/null | sed -n 's/^ *Product version: *//p'; }
BEFORE=$(pver)
upgrade() { plesk installer --select-release-latest --upgrade-installed-components 2>&1 | tee -a "$OUT"; return "${PIPESTATUS[0]}"; }
echo "== Running Plesk upgrade (output also saved to $OUT)"
upgrade; RC=$?

# Known RPM failure: old Plesk repos in a static plesk.repo keep the old packages in the transaction
if [ $RC -ne 0 ] && [ $FAM = rpm ] && grep -q 'transaction check vs depsolve' "$OUT" && [ -f "$D/plesk.repo" ]; then
  echo "== Known failure 'transaction check vs depsolve': moving $D/plesk.repo aside and retrying once"
  mv "$D/plesk.repo" "$ROOT/plesk.repo.moved-$STAMP"; $PM clean all >/dev/null 2>&1
  upgrade; RC=$?
  if [ $RC -ne 0 ] && [ ! -f "$D/plesk.repo" ]; then
    mv "$ROOT/plesk.repo.moved-$STAMP" "$D/plesk.repo"; echo "   retry failed - plesk.repo put back"
  elif [ $RC -eq 0 ]; then
    echo "   retry worked - old file kept at $ROOT/plesk.repo.moved-$STAMP"
  fi
fi

echo "== Result on $(hostname)"
echo "   Plesk:    $BEFORE  ->  $(pver)"
echo "   services: $(for s in psa sw-cp-server sw-engine; do printf '%s=%s ' $s "$(systemctl is-active $s)"; done)"
if [ $RC -ne 0 ]; then
  echo "!! Upgrade FAILED (exit $RC). Plesk is unchanged unless the version above moved."
  echo "   Send the team these lines plus $OUT:"
  grep -E 'ERROR|Error|requires|conflicts|needed by|E: ' "$OUT" | sort -u | tail -15
  exit $RC
fi
echo "== Upgrade OK"
