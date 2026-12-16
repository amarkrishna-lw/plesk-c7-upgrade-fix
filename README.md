# plesk-upgrade-fix

Gets the package manager working on a Plesk server, then upgrades Plesk to the latest release,
working around the errors that usually stop that upgrade. Works on every OS Plesk runs on.

## Run it (on the server, as root)

    curl -fsSL https://raw.githubusercontent.com/amarkrishna-lw/plesk-c7-upgrade-fix/main/fix-plesk-upgrade.sh -o /root/fix-plesk-upgrade.sh && bash /root/fix-plesk-upgrade.sh

| Flag | Does |
|---|---|
| *(none)* | fix repos, ask before upgrading |
| `--yes` | don't ask - take the snapshot first |
| `--repos-only` | fix repos only, no upgrade |

Download then run (as above) - don't pipe it into `bash`: the Plesk installer would read the rest of the script as input.
The old command (`fix-plesk-c7-upgrade.sh`) still works: it now fetches and runs this script.

## What it does per OS

| OS | Fixes |
|---|---|
| CentOS 7 / CloudLinux 7 / RHEL 7 | CentOS repos -> `vault.centos.org/7.9.2009`; EPEL 7 -> `archives.fedoraproject.org`; yum priorities plugin off for the upgrade run |
| CentOS 8 / CentOS Stream 8 | CentOS repos -> `vault.centos.org/8.5.2111` (or `8-stream`) |
| AlmaLinux / Rocky / RHEL / CloudLinux 8-9 | dead repos off for the run |
| Debian | EOL release (e.g. 10 buster) -> `archive.debian.org`; dead sources off for the run; interrupted dpkg finished |
| Ubuntu | EOL release -> `old-releases.ubuntu.com`; dead sources off for the run; interrupted dpkg finished |
| anything else | refuses, changes nothing |

EOL is detected live (is the release still on the main mirror?), not from a hard-coded list.

## Errors it handles

| Error | Cause | What the script does |
|---|---|---|
| `Could not resolve host: mirrorlist.centos.org` / `Cannot find a valid baseurl for repo` | CentOS 7/8 is EOL | vault URLs, built from the mirrorlist when the file has no baseurl |
| `Plesk installation requires 'epel'` | EPEL 7 moved to archive | EPEL 7 -> archive |
| `Unable to create yum cache for '...'` / apt `does not have a Release file` | dead mirror (OS or third-party) | tests every repo/source; dead ones are off for the run and switched back on at the end (Plesk's own repos are left to the installer) |
| `requires postfix >= ...` + `packages excluded due to repository priority protections` | EL7 yum priorities plugin hides Plesk's newer packages | priorities plugin off for the upgrade run only |
| `ERROR with transaction check vs depsolve` | stale old-version repos in `/etc/yum.repos.d/plesk.repo` *(seen on one server; fix not yet confirmed on a real server)* | moves `plesk.repo` aside and retries once; puts it back if the retry fails too |

It also waits for another running yum/dnf/apt, clears half-finished yum transactions, and finishes an interrupted dpkg run.

## Safety

- Repo/source files are backed up first: `/root/yum.repos.d.bak-<date>` or `/root/apt-sources.bak-<date>`.
- Disabled repos and the priorities plugin are restored on exit, including on failure or Ctrl+C.
- Full installer output is saved to `/root/plesk-upgrade-<date>.log`.
- On failure it says so, shows the key error lines, and exits non-zero.
- Take a snapshot first (on CentOS 7 the upgrade also moves postfix 2.10 -> 3.5).

Undo the repo changes: copy the backup back over `/etc/yum.repos.d` or `/etc/apt/sources.list*`.
On Debian archive releases the script also adds `/etc/apt/apt.conf.d/99plesk-fix-archive` (archive Release files are expired).

## Tested

Mock-tested (fake package managers) on CentOS 7, CentOS 8, AlmaLinux 9, Debian 10, Ubuntu 22.04 and an unsupported OS.
Run on real servers: CentOS 7 only so far.

## Several servers from a workstation

    git clone https://github.com/amarkrishna-lw/plesk-c7-upgrade-fix && cd plesk-c7-upgrade-fix
    ./plesk-fix root@server1 root@server2
