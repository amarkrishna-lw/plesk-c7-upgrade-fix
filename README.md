# plesk-c7-upgrade-fix

Gets yum working on a CentOS 7 Plesk server, then upgrades Plesk to the latest release,
working around the errors that usually stop that upgrade.

**CentOS 7 / CloudLinux 7 / RHEL 7 only.** On anything else (CentOS 8, AlmaLinux, Rocky,
Ubuntu, Debian) it stops before changing anything: its repo fixes are specific to release 7.

## Run it (on the server, as root)

    curl -fsSL https://raw.githubusercontent.com/amarkrishna-lw/plesk-c7-upgrade-fix/main/fix-plesk-c7-upgrade.sh -o /root/fix-plesk-c7-upgrade.sh && bash /root/fix-plesk-c7-upgrade.sh

| Flag | Does |
|---|---|
| *(none)* | fix repos, ask before upgrading |
| `--yes` | don't ask - take the snapshot first |
| `--repos-only` | fix repos only, no upgrade |

Download then run (as above) - don't pipe it into `bash`: the Plesk installer would read the rest of the script as input.

## What it handles

| Error | Cause | What the script does |
|---|---|---|
| `Could not resolve host: mirrorlist.centos.org` / `Cannot find a valid baseurl for repo` | CentOS 7 is EOL | points each CentOS repo at `vault.centos.org/7.9.2009`, building the URL from the mirrorlist when the file has no baseurl |
| `Plesk installation requires 'epel'` | EPEL 7 moved to archive | points EPEL at `archives.fedoraproject.org/pub/archive/epel/7` |
| Any other repo that no longer answers (`Unable to create yum cache for '...'`) | dead third-party mirror | tests every enabled repo on its own; dead ones are disabled for the run and switched back on at the end |
| `requires postfix >= ...` + `packages excluded due to repository priority protections` | yum priorities plugin hides Plesk's newer packages | priorities plugin off for the upgrade run only |
| `ERROR with transaction check vs depsolve` (17.8 packages conflict with 18.0) | stale old-version repos in `/etc/yum.repos.d/plesk.repo` *(seen on one server; fix not yet confirmed on a real server)* | moves `plesk.repo` aside and retries once; puts it back if the retry fails too |

It also waits for another running yum, and clears half-finished yum transactions.

## Safety

- `/etc/yum.repos.d` is backed up to `/root/yum.repos.d.bak-<date>` before anything changes.
- Priorities plugin and disabled repos are restored on exit, including on failure or Ctrl+C.
- Full installer output is saved to `/root/plesk-upgrade-<date>.log`.
- If it fails, it says so, shows the key error lines, and exits non-zero. Plesk stays on the old version when yum stops before installing.
- Take a snapshot first: the upgrade also moves postfix 2.10 -> 3.5.

Undo the repo changes: copy the backup folder back over `/etc/yum.repos.d`.

## Several servers from a workstation

    git clone https://github.com/amarkrishna-lw/plesk-c7-upgrade-fix && cd plesk-c7-upgrade-fix
    ./plesk-fix root@server1 root@server2
