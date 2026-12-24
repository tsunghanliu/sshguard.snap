# Snap of sshguard

[![Snap Status](https://build.snapcraft.io/badge/tsunghanliu/sshguard.snap.svg)](https://build.snapcraft.io/user/tsunghanliu/sshguard.snap)

**This snap is NOT official.** That's why there is a postfix string `-robertliu` appended to the snap name.

[sshguard](https://www.sshguard.net/) protects hosts from brute-force attacks against SSH and other services. It aggregates system logs and blocks repeat offenders using a firewall backend.

This single `base: core26` snap supports **Ubuntu Core 16 through Ubuntu Core 26** (as well as classic Ubuntu) and supports **both `nftables` and `iptables`** (`iptables-nft` and `iptables-legacy`) firewall backends.

# Build

To build the snap, use *snapcraft*. Read the official [document](https://snapcraft.io/docs/build-snaps/) for details. This command produces `sshguard-robertliu_<ver>_<arch>.snap`.

```console
$ snapcraft pack
```

# Installation

## Install snapd

### Ubuntu Core

Please read the official [document](https://developer.ubuntu.com/core/get-started) and install Ubuntu Core onto your hardware.

### Ubuntu Desktop / Server

There are good tutorials for beginers on [Ubuntu tutorials](https://tutorials.ubuntu.com/). You can refer to the tutorials for both [desktop](https://tutorials.ubuntu.com/tutorial/tutorial-install-ubuntu-desktop#0) and [server](https://tutorials.ubuntu.com/tutorial/tutorial-install-ubuntu-server#0).

### Other Linux distributions

Please check the [installation guides](https://docs.snapcraft.io/core/install) on http://snapcraft.io and see how to enable the snappy environment on other Linux distributions.

## Install sshguard snap

Each snap has a revision (`<rev>`). A snap installed from the store always has a revision in number. But the revision of a local snap has a lead 'x'.

### Use Ubuntu store

There are four channels used to control or track different version/revision. Please refer to the [document](https://docs.snapcraft.io/reference/channels). The following command uses the stable channel which is the default value.

```console
$ sudo snap install sshguard-robertliu
```

### Use local snap

Upload the snap file to your target machine then install it.

```console
$ sudo snap install --dangerous sshguard-robertliu_<ver>_<arch>.snap
```

## Configure interfaces

On a fresh install, the `sshguard` service is disabled by default so it does not fail before the required interfaces are connected. Connecting both interfaces automatically enables and starts the service (disconnecting either interface cleanly stops and disables it):

```console
$ sudo snap connect sshguard-robertliu:firewall-control
$ sudo snap connect sshguard-robertliu:log-observe
```

## Configure firewall backend and debug logging

By default (`firewall-backend=auto`), the snap probes `nftables` interval sets and automatically falls back to `iptables-legacy` on kernels without `nftables` support. You can override the backend or enable verbose debug logging via `snap set`:

```console
# Firewall backend: auto (default), nftables, iptables, iptables-nft, iptables-legacy
$ sudo snap set sshguard-robertliu firewall-backend=nftables
$ sudo snap set sshguard-robertliu firewall-backend=iptables

# Enable or disable SSHGUARD_DEBUG
$ sudo snap set sshguard-robertliu debug=true
$ sudo snap set sshguard-robertliu debug=false
```

To inspect blocked addresses (the snap exports its bundled `nft` as `sshguard-robertliu.nft` for Ubuntu Core hosts without a host `nft` binary):

```console
# When using nftables (optional: sudo snap alias sshguard-robertliu.nft nft)
$ sudo sshguard-robertliu.nft list table ip sshguard
$ sudo sshguard-robertliu.nft list table ip6 sshguard

# When using iptables
$ sudo iptables -n -L sshguard
$ sudo ip6tables -n -L sshguard
```

## Configure sshguard

The configuration file is at `/var/snap/sshguard-robertliu/<rev>/sshguard.conf`.
Please check the [official document](https://www.sshguard.net/docs/) to understand the parameters.

### Monitor additional services

`sshguard` includes built-in parsers for many services beyond SSH (such as `sendmail`, `postfix`, `dovecot`, `exim`, `vsftpd`, `proftpd`, `openvpn`, `gitea`, `mysql`, `cockpit`, and Apache/Nginx HTTP logs).

- **Services logging to `systemd-journald`:** append `-t <identifier>` (or `-u <unit>` / `SYSLOG_FACILITY=...`) to `LOGREADER` in `/var/snap/sshguard-robertliu/current/sshguard.conf`:
  ```sh
  LOGREADER="$SNAP/bin/sshguard-logreader -t sshd -t sshd-session -t sendmail -t postfix -t dovecot"
  ```
- **Services logging to files under `/var/log/` (e.g., Apache, Nginx):** set `FILES` in `sshguard.conf` (can be used alone or together with `LOGREADER`; readable via the `log-observe` plug):
  ```sh
  FILES="/var/log/apache2/access.log /var/log/nginx/access.log"
  ```

After editing `sshguard.conf`, restart the service (`sudo snap restart sshguard-robertliu.sshguard`). Custom `LOGREADER` and `FILES` entries are preserved across snap refreshes. Note that `log-observe` only grants read access to `/run/log/journal/**` and `/var/log/**`, and `sshguard` applies global thresholds and IP blocks across all monitored services.

## Add whitelist IP addresses or domain names

The whitelist is placed at `/var/snap/sshguard-robertliu/<rev>/friends`.

```console
$ sudo vi /var/snap/sshguard-robertliu/<rev>/friends
# edit and save it
```

# Service logs

To get the logs of sshguard snap, please use the command
```console
$ sudo snap logs sshguard-robertliu.sshguard
```

# Backup, upgrade and restore

Configuration files and log files are store at `/var/snap/sshguard-robertliu/<rev>/`, To modify or backup your configurations, you can backup the whole directory, or just pick some of files.
```console
$ sudo cp /var/snap/sshguard-robertliu/<rev>/sshguard.conf $HOME
$ sudo cp /var/snap/sshguard-robertliu/<rev>/friends $HOME
```

Snapd will refresh snaps automatically by default. If you want to do it manually, use this command:
```console
$ sudo snap refresh sshguard-robertliu
```

To restore the settings, copy the file to `/var/snap/sshguard-robertliu/<rev>/`
```console
# restore configuration files
$ sudo cp $HOME/sshguard.conf /var/snap/sshguard-robertliu/<rev>/
$ sudo cp $HOME/friends /var/snap/sshguard-robertliu/<rev>/
# restart services
$ sudo snap restart sshguard-robertliu.sshguard
```

# Uninstall sshguard snap

To remove this snap

```console
$ sudo snap remove sshguard-robertliu
```

# Bug reports and feedback

Please use the [github issues page](https://github.com/tsunghanliu/sshguard.snap/issues) to report any problems and suggestions.

# Known issues

* N/A

