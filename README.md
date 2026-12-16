# plesk-c7-upgrade-fix

Fixes the repo errors that stop a Plesk upgrade on CentOS 7, then optionally runs the upgrade.

| Installer error | Cause | Fix the script applies |
|---|---|---|
| `Could not resolve host: mirrorlist.centos.org` / `Cannot find a valid baseurl` | CentOS 7 is EOL | point repos at `vault.centos.org/7.9.2009` |
| `Plesk installation requires 'epel'` | EPEL 7 moved to archive | point EPEL at `archives.fedoraproject.org/pub/archive/epel/7` |
| `requires postfix >= ...` + `packages excluded due to repository priority protections` | yum priorities plugin hides Plesk's newer packages | disable priorities for the upgrade run only, re-enable after (even on failure / Ctrl+C) |

## Use

On the server, as root (one line, no clone needed):

    curl -fsSL https://raw.githubusercontent.com/amarkrishna-lw/plesk-c7-upgrade-fix/main/fix-plesk-c7-upgrade.sh -o /root/fix-plesk-c7-upgrade.sh && bash /root/fix-plesk-c7-upgrade.sh

From a workstation (copies the script over and runs it, one host at a time):

    ./plesk-fix root@server1 [root@server2 ...]

(`git clone https://github.com/amarkrishna-lw/plesk-c7-upgrade-fix` first to get `plesk-fix`.)

The script backs up `/etc/yum.repos.d` to `/root/yum.repos.d.bak-<date>`, stops if any repo still fails,
and asks before running `plesk installer --select-release-latest --upgrade-installed-components`.
Take a snapshot first: the upgrade also moves postfix 2.10 -> 3.5.

Undo the repo changes: copy the backup folder back over `/etc/yum.repos.d`.
