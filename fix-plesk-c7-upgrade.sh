#!/bin/bash
# Fix CentOS 7 EOL repos + EPEL archive, then (optionally) run the Plesk upgrade
# with the yum priorities plugin turned off for that run only.
set -u
D=/etc/yum.repos.d
P=/etc/yum/pluginconf.d/priorities.conf
BK=/root/yum.repos.d.bak-$(date +%F-%H%M)

echo "== $(hostname): backing up $D to $BK"; cp -a "$D" "$BK"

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
