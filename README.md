# Void Linux on a ThinkPad T14 Gen 2 — system setup

Everything needed to rebuild this machine that a stow package **cannot** carry:
partitioning, `/etc`, services, kernel cmdline, PAM, root-owned installs.
User-level config lives in the other directories of this repo and is applied
with `stow` (section 5). Follow the sections in order; each block is meant to
be typed as-is unless it says "machine-specific".

**Target:** ThinkPad T14 Gen 2 (Intel i5-1145G7, 16 GB, 256 GB NVMe), Void Linux
x86_64 glibc, runit, dracut, GRUB/UEFI, btrfs + snapper, Sway, elogind, iwd,
PipeWire. Hostname `t14`, user `maro`, locale `en_US.UTF-8`, TZ `Europe/Bratislava`.

State reflected here was verified against the running system on 2026-12-03
(`/etc` diffed against the shipped package files, `/var/service`, `xbps-query -m`).

---

## 0. BIOS (F1 at the Lenovo splash)

- **Security → Secure Boot → Disabled** (Void has no signed shim).
- **Config → Power → Sleep State → Linux** — exposes S3 (`deep`). Without it only
  s2idle exists and the whole power model below degrades.
- **Config → Storage → SATA Controller → AHCI** if the NVMe is invisible.
- Boot the **glibc** live ISO (not musl — 1Password is a glibc binary):
  F12 → USB.

## 1. Install (live USB, manual chroot)

Log in as `root` / `voidlinux`. Wired is simplest; for Wi-Fi in the live env:
`wpa_supplicant -B -i wlan0 -c <(wpa_passphrase SSID pass) && dhcpcd wlan0`.

### 1.1 Disk — DESTRUCTIVE

| Partition | Size | Type | Use |
|---|---|---|---|
| `nvme0n1p1` | 512M | `ef00` EFI (FAT32) | `/boot/efi` |
| `nvme0n1p2` | 20G | `8200` swap | swap + hibernation target (≥ RAM) |
| `nvme0n1p3` | rest | `8300` btrfs | `/` with subvolumes |

A swap **partition** (not a swapfile) is deliberate: hibernation then needs only
`resume=UUID=…`, no `resume_offset`/nocow handling.

```sh
wipefs -a /dev/nvme0n1 && sgdisk -Z /dev/nvme0n1
sgdisk -n1:0:+512M -t1:ef00 -c1:EFI  /dev/nvme0n1
sgdisk -n2:0:+20G  -t2:8200 -c2:swap /dev/nvme0n1
sgdisk -n3:0:0     -t3:8300 -c3:void /dev/nvme0n1

mkfs.vfat -F32 /dev/nvme0n1p1
mkswap -L swap  /dev/nvme0n1p2
mkfs.btrfs -L void /dev/nvme0n1p3

mount /dev/nvme0n1p3 /mnt
for s in @ @home @snapshots @var_log @var_cache_xbps; do btrfs subvolume create /mnt/$s; done
umount /mnt

o=compress=zstd:3,noatime,ssd
mount -o subvol=@,$o /dev/nvme0n1p3 /mnt
mkdir -p /mnt/{home,.snapshots,var/log,var/cache/xbps,boot/efi}
mount -o subvol=@home,$o      /dev/nvme0n1p3 /mnt/home
mount -o subvol=@snapshots,$o /dev/nvme0n1p3 /mnt/.snapshots
mount -o subvol=@var_log,$o   /dev/nvme0n1p3 /mnt/var/log
mount -o subvol=@var_cache_xbps,$o /dev/nvme0n1p3 /mnt/var/cache/xbps
mount /dev/nvme0n1p1 /mnt/boot/efi
swapon /dev/nvme0n1p2
```

`@home` and `@var_log` are separate so an OS rollback never touches your files
or logs. `@var_cache_xbps` is separate so snapshots never hold old packages.

### 1.2 Base system

`intel-ucode` lives in the **nonfree** repo — pass both repos, or the install
fails on that one package.

```sh
mkdir -p /mnt/var/db/xbps/keys && cp /var/db/xbps/keys/* /mnt/var/db/xbps/keys/
XBPS_ARCH=x86_64 xbps-install -S -r /mnt \
  -R https://repo-default.voidlinux.org/current \
  -R https://repo-default.voidlinux.org/current/nonfree \
  base-system void-repo-nonfree btrfs-progs grub-x86_64-efi snapper \
  linux-firmware-intel intel-ucode

xgenfstab -U /mnt > /mnt/etc/fstab
grep -E 'btrfs|swap' /mnt/etc/fstab   # every btrfs line MUST have subvol=/@…; swap line present
xchroot /mnt /bin/bash
```

`xgenfstab` also adds `discard=async,space_cache=v2` and a `tmpfs /tmp` line;
keep them.

### 1.3 Inside the chroot

```sh
echo t14 > /etc/hostname
# /etc/rc.conf:                 KEYMAP="us"  TIMEZONE="Europe/Bratislava"  HARDWARECLOCK="UTC"
# /etc/default/libc-locales:    uncomment  en_US.UTF-8 UTF-8
xbps-reconfigure -f glibc-locales
ln -sf /usr/share/zoneinfo/Europe/Bratislava /etc/localtime

passwd
useradd -m -G wheel,audio,video,input,storage -s /bin/bash maro
passwd maro
echo '%wheel ALL=(ALL:ALL) ALL' > /etc/sudoers.d/wheel && chmod 440 /etc/sudoers.d/wheel

mount -t efivarfs none /sys/firmware/efi/efivars 2>/dev/null || true
grub-install --target=x86_64-efi --efi-directory=/boot/efi --bootloader-id=Void
grub-mkconfig -o /boot/grub/grub.cfg      # cmdline args are added in §6, after first boot

# snapper wants to create its own .snapshots subvolume; hand it ours
umount /.snapshots && rmdir /.snapshots
snapper -c root create-config /            # writes SNAPPER_CONFIGS="root" to /etc/conf.d/snapper
btrfs subvolume delete /.snapshots
mkdir /.snapshots && chmod 750 /.snapshots && mount /.snapshots
snapper --no-dbus -c root set-config \
  TIMELINE_LIMIT_HOURLY=3-6 TIMELINE_LIMIT_DAILY=3-7 TIMELINE_LIMIT_WEEKLY=0-2 \
  TIMELINE_LIMIT_MONTHLY=0-1 TIMELINE_LIMIT_YEARLY=0 NUMBER_LIMIT=2-10

xbps-reconfigure -fa
exit
umount -R /mnt && swapoff /dev/nvme0n1p2 && reboot
```

If the firmware forgets the "Void" boot entry, re-run `grub-install` with
`--removable`. If it panics with `VFS: Unable to mount root fs`, a `subvol=` is
missing from fstab.

## 2. First boot: network, update, packages

Log in as `maro` on the TTY. The wired port needs `dhcpcd` (iwd is Wi-Fi only):

```sh
sudo ln -s /etc/sv/dhcpcd /var/service/
sudo xbps-install -Su xbps && sudo xbps-install -Su
```

Then the rest, in two parts; with §1.2 they are the complete `xbps-query -m`
set. First what a working system needs:

```sh
sudo xbps-install -S \
  linux-mainline mesa-dri intel-video-accel \
  dbus elogind polkit xfce-polkit gnome-keyring libsecret \
  sway swaylock swayidle fprintd foot fuzzel mako libnotify batsignal i3status-rust brightnessctl \
  nerd-fonts noto-fonts-emoji gsettings-desktop-schemas \
  grim slurp cliphist fzf xdg-desktop-portal xdg-desktop-portal-wlr xdg-desktop-portal-termfilechooser xdg-utils \
  lf chafa poppler-utils \
  pipewire wireplumber wiremix bluez bluetui libspa-bluetooth lsp-plugins-lv2 \
  iwd impala openresolv wireguard-tools \
  udisks2 ntfs-3g exfatprogs \
  cups cups-filters cups-browsed avahi nss-mdns brother-brlaser \
  snapper-rollback grub-btrfs cronie chrony socklog-void tlp fwupd earlyoom \
  firefox git stow jq curl uv xtools
```

| Package | Needed for |
|---|---|
| `linux-mainline` | the kernel actually booted; `base-system`'s `linux` meta stays on 6.18 as fallback |
| `elogind` | seat, session, lid/power/idle/sleep. No seatd, no turnstile, no acpid |
| `gnome-keyring` `libsecret` | 1Password's 2FA token surviving a lock |
| `lf` | file dialogs (the termfilechooser portal opens lf) |
| `wiremix` `bluetui` `impala` | the bar's audio, Bluetooth and Wi-Fi blocks open them on click |
| `libspa-bluetooth` | BT headphones (else `br-connection-unknown`) |
| `lsp-plugins-lv2` | speaker tuning filter chain (§17) |
| `nss-mdns` | `.local` names resolving (printer) |
| `ntfs-3g` | udisks2 mounting NTFS sticks |
| `cronie` | snapper timeline snapshots (`/etc/cron.hourly/snapper`) |
| `socklog-void` | any syslog at all; Void ships no logger |
| `libnotify` | `notify-send`, which batsignal and tt's agent notifications use to reach mako |
| `fprintd` | fingerprint unlock in swaylock (§6) |
| `gsettings-desktop-schemas` | the dark preference below; without it `gsettings` has nothing to set |

Then the stack, a line each for the shell and tmux, files, git, the editor,
containers and this repo's tests:

```sh
sudo xbps-install -S \
  tmux ncurses-term lsof starship bash-completion zoxide eza bat \
  unzip unrar \
  git-lfs github-cli lazygit delta \
  neovim gcc fd ripgrep mise \
  podman podman-compose podman-tui aardvark-dns catatonit \
  bats bats-support bats-assert
```

| Package | Needed for |
|---|---|
| `ncurses-term` | the `tmux-256color` terminfo; without it tmux commands run inside tmux fail (`tt`'s popups come up empty) |
| `lsof` | `tt archive` finding what still runs in a worktree |
| `gcc` | nvim-treesitter compiling its parsers |
| `aardvark-dns` | containers in a `podman compose` network reaching each other by name |
| `catatonit` | `podman run --init`; podman's default `init_path` |

Containers run under rootless Podman, not Docker: membership in the `docker`
group is root-equivalent. Podman has no daemon and no runit service; sway
starts its API socket (§5).

## 3. Services

```sh
for s in socklog-unix nanoklogd dbus elogind polkitd iwd chronyd bluetoothd \
         avahi-daemon cupsd cups-browsed snapperd cronie grub-btrfs; do
  sudo ln -s /etc/sv/$s /var/service/
done
```

`udisks2` (§11) and `fprintd` (§6) are D-Bus activated and deliberately never
appear here.
There is no `snapper-timeline`/`snapper-cleanup` runit service on Void —
cron does that. `ls /var/service` once §14–§15 and §18 are done:

```text
agetty-tty1..6 avahi-daemon bluetoothd chronyd cronie cups-browsed cupsd dbus dhcpcd
earlyoom elogind grub-btrfs ip6tables iptables iwd nanoklogd polkitd snapperd socklog-unix
tlp udevd
```

## 4. Groups

```sh
sudo usermod -aG lpadmin maro      # manage CUPS queues without sudo
sudo usermod -aG socklog maro      # read /var/log/socklog without sudo
```

Final: `wheel audio video input storage lpadmin socklog`. Re-login for group
changes to apply (`svlogtail` and backlight keys need them).

Rootless Podman needs subordinate IDs. `useradd` (§1.3) writes them; if
`grep maro /etc/subuid /etc/subgid` prints nothing:

```sh
sudo usermod --add-subuids 100000-165535 --add-subgids 100000-165535 maro
```

Rootless containers publish ports from 80 up, so a reverse proxy can take `:80`
(**`/etc/sysctl.d/50-podman.conf`**):

```sh
echo net.ipv4.ip_unprivileged_port_start=80 | sudo tee /etc/sysctl.d/50-podman.conf
sudo sysctl --system
```

## 5. Dotfiles (stow)

```sh
git clone https://github.com/marovargovcik/dotfiles ~/dotfiles
rm ~/.bash_profile ~/.bashrc                        # /etc/skel copies block the symlinks
mkdir -p ~/.ssh ~/.local/bin ~/.local/lib ~/.local/share ~/.local/state ~/.config/gh ~/.config/containers ~/.claude ~/.codex ~/.sbt/1.0
cd ~/dotfiles && stow */
```

**Create the real directories first** — stow symlinks any missing directory
whole, and your private keys, binaries, the `gh` token, Podman's connection
list, Claude Code's and Codex's sessions and credentials and sbt's caches would
then live inside the repo. `chmod 700 ~/.ssh` after creating it.

What the packages provide, so you know what *not* to write by hand:

| Package | Provides |
|---|---|
| `bash` | `.bash_profile` starts sway on tty1 inside `dbus-run-session ssh-agent` — the session bus and SSH agent everything else relies on |
| `sway` | starts the session daemons, including the Podman API socket at `$XDG_RUNTIME_DIR/podman/podman.sock`; §6 relies on its swayidle line, §8 on its keyring line |
| `containers` | short image names like `postgres` resolve to Docker Hub |
| `bin` | bar and menu scripts in `~/.local/bin`; power actions use `loginctl`, no sudo |
| `fuzzel` | launcher lists only `~/.config/fuzzel/applications`, which is not in git |
| `ssh` | `~/.ssh/config` only — never a key |
| `gh` | `config.yml` only; `hosts.yml` holds the token and stays out |
| `tmux` | tmux config and `tt`, a session per repo and a window per task in its own worktree (`tt` with no arguments lists its commands) |
| `xdg` | lowercase `~/downloads` and other user folders; file dialogs that open lf instead of a GTK window |
| `claude` | `~/.claude/CLAUDE.md` only, Claude Code's global instructions (tt tasks) |
| `codex` | `~/.codex/AGENTS.md`, the same instructions for Codex, and `hooks.json`, tt's agent state |
| the rest | app configs; comments in the files say why |

Add an app to the launcher:

```sh
mkdir -p ~/.config/fuzzel/applications
ln -s /usr/share/applications/<app>.desktop ~/.config/fuzzel/applications/
```

Log out and back in so the new `.bash_profile` applies, then finish the
user-level tooling:

```sh
mise install                                    # tools in mise/.config/mise/config.toml
git lfs install
gh auth login                                   # git uses its token
uv tool install basedpyright                    # Python language server for nvim

# This repo's lint tools and pre-commit hook (mise.toml, lefthook.yml).
cd ~/dotfiles && mise trust && mise install && lefthook install && cd

# Apps and websites that ask get "dark".
gsettings set org.gnome.desktop.interface color-scheme prefer-dark

# Firefox keeps its own file dialog unless told to ask the portal:
# about:config → widget.use-xdg-desktop-portal.file-picker = 1

# Claude Code preferences, merged into ~/.claude/settings.json. Not a stow
# package: Claude Code also writes machine-specific state to that file.
f=~/.claude/settings.json; mkdir -p ~/.claude; [ -s "$f" ] || echo '{}' > "$f"
jq '. + {theme: "dark", editorMode: "vim", disableAgentView: true}' "$f" > "$f.new" && mv "$f.new" "$f"

# tt's agent state (what tt send, tt ui, the status line, its notifications
# and caffeine-agents read): Claude Code's hooks tag the tmux pane they run in
jq 'reduce (["SessionStart", null, "start"], ["UserPromptSubmit", null, "working"],
        ["PostToolUse", null, "working"], ["PermissionRequest", null, "blocked"],
        ["PreToolUse", "AskUserQuestion", "blocked"], ["Notification", "elicitation_dialog", "blocked"],
        ["Stop", null, "done"], ["SessionEnd", null, "clear"]) as [$e, $m, $s] (.;
    .hooks[$e] = ((.hooks[$e] // []) | map(select(.hooks[0].command | startswith("tt state") | not)))
        + [{hooks: [{type: "command", command: "tt state \($s)", timeout: 5}]} + if $m then {matcher: $m} else {} end])' \
    "$f" > "$f.new" && mv "$f.new" "$f"

# Firefox MCP server for every project. It drives its own persistent profile,
# never the everyday one, so its logins survive between runs; the slim preset
# leaves out script evaluation.
claude mcp remove -s user firefox 2>/dev/null; claude mcp add -s user firefox -- npx -y @mozilla/firefox-mcp@latest --tool-preset slim --profile-path ~/.firefox-mcp/profile

# Codex: the first one asks to trust tt's hooks, and each repo (its worktrees
# follow); trust both.
codex login
# Each Codex in its own process, not a shared background server: hooks then
# run in the agent's pane and can tag it.
codex features disable daemon_auto_start

# A repo's CLAUDE.md reaches Codex as AGENTS.md, in the repo:
ln -s CLAUDE.md AGENTS.md
```

**What installs what:** xbps, unless one of these applies:

- mise — language runtimes, so projects can pin a version, and dev tools xbps
  lacks or ships too old. A project's runtimes and tools go in its own
  `mise.toml`; the global config holds only the editor and the agents.
- uv — Python versions and Python tools.
- a language's own installer for its tools — coursier (Scala), raco (Racket).
- a vendor installer — last resort, as for 1Password (§9).

**Scala:** mise handles Java versions, coursier (`cs`) installs the Scala tools.

```sh
curl -fL https://github.com/coursier/coursier/releases/latest/download/cs-x86_64-pc-linux.gz | gzip -d > /tmp/cs
chmod +x /tmp/cs && /tmp/cs install cs && rm /tmp/cs
cs install sbt scalafix scalafmt
```

Then run `:MetalsInstall` in nvim.

## 6. Sleep and hibernate

elogind decides when (lid, idle); swayidle locks the screen with swaylock and
reports idle to elogind (`idlehint`, in the sway config); the power menu runs
`loginctl suspend-then-hibernate`. The power key only locks: elogind sends the
session a lock signal and swayidle runs swaylock on it. Inhibit: `elogind-inhibit --what=idle:sleep --why=… cmd`.

Settings go in drop-ins, so package updates never touch them.

**`/etc/elogind/logind.conf.d/power.conf`**:

```ini
[Login]
HandleLidSwitch=suspend-then-hibernate
HandleLidSwitchExternalPower=suspend-then-hibernate
HandlePowerKey=lock
HandleSuspendKey=suspend-then-hibernate
IdleAction=suspend-then-hibernate
IdleActionSec=5min
```

**`/etc/elogind/sleep.conf.d/hibernate.conf`**:

```ini
[Sleep]
SuspendState=mem
HibernateDelaySec=8h
```

Apply with a reboot — `sv restart elogind` inside Sway recreates `seat0` and
drops you to a TTY. (`swaymsg reload` does not re-run `exec` lines either;
re-login after editing the swayidle line.)

**Kernel cmdline** — machine-specific UUID:

```sh
sudo blkid -s UUID -o value /dev/nvme0n1p2
```

`/etc/default/grub` (shipped value is `loglevel=4`):

```text
GRUB_CMDLINE_LINUX_DEFAULT="loglevel=3 mem_sleep_default=deep resume=UUID=<swap-uuid>"
```

**`/etc/dracut.conf.d/resume.conf`** (without it `resume=` is ignored):

```text
add_dracutmodules+=" resume "
```

```sh
sudo grub-mkconfig -o /boot/grub/grub.cfg
sudo dracut --force --regenerate-all
sudo reboot
```

Verify in this order:

```sh
cat /sys/power/mem_sleep                    # s2idle [deep]
grep -o 'resume=UUID=[^ ]*' /proc/cmdline   # only after a reboot — grub-mkconfig alone
                                            # does not change the running cmdline
sudo lsinitrd | grep -i resume              # resume module present in the initramfs
sudo sh -c 'echo disk > /sys/power/state'   # raw hibernate → power on → session back?
loginctl suspend-then-hibernate             # the real thing
```

Lid close goes straight to suspend; the power key locks, and the idle action
suspends 10 minutes after the last input. History:
`/var/log/socklog/{kernel,secure}/`.

**Wake from Bluetooth.** Keyboard and mouse wake the laptop, lid closed too.
The kernel ships the adapter's wakeup off.
**`/etc/udev/rules.d/99-bt-wakeup.rules`** (adapter only: wakeup on the `usb3`
root hub wakes on any plug event, and the dock's billboard device drops off on
every suspend):

```sh
sudo install -m 0644 -o root -g root /dev/stdin /etc/udev/rules.d/99-bt-wakeup.rules <<'END'
ACTION=="add", SUBSYSTEM=="usb", ATTR{idVendor}=="8087", ATTR{idProduct}=="0026", ATTR{power/wakeup}="enabled"
END
sudo udevadm control --reload
sudo udevadm trigger --action=add --attr-match=idVendor=8087 --attr-match=idProduct=0026
```

```sh
cat /sys/bus/usb/devices/3-10/power/wakeup                 # enabled
bluetoothctl info <mac> | grep WakeAllowed                 # yes (bluez default for HID)
```

**Fingerprint unlock.** At the lock screen press Enter on an empty prompt,
then touch the reader; a typed password still works. Enroll once:

```sh
fprintd-enroll                              # right index finger by default
fprintd-list maro
```

**`/etc/pam.d/swaylock`** (replaces the shipped `auth include login`) and the
helper it calls:

```sh
sudo install -m 0755 -o root -g root /dev/stdin /usr/local/bin/pam-authtok-empty <<'END'
#!/bin/sh
# pam_exec helper: succeed only when the password on stdin is empty.
[ -z "$(tr -d '\000')" ]
END
sudo install -m 0644 -o root -g root /dev/stdin /etc/pam.d/swaylock <<'END'
auth  [success=2 default=ignore]  pam_unix.so          try_first_pass nullok nodelay
auth  [success=ok default=die]    pam_exec.so          quiet expose_authtok /usr/local/bin/pam-authtok-empty
auth  required                    pam_fprintd.so       timeout=10
auth  optional                    pam_gnome_keyring.so
END
```

A right password skips the reader. A wrong one fails at once; only an empty
one goes on to the reader, which would otherwise hold every wrong password
for its 10 seconds.

## 7. Networking: iwd (Wi-Fi) + dhcpcd (wired) + resolvconf

**`/etc/iwd/main.conf`** (file does not exist by default):

```ini
[General]
EnableNetworkConfiguration=true

[Network]
NameResolvingService=resolvconf
```

**`/etc/sv/dhcpcd/conf`** — the runit service's options, so dhcpcd never
touches the Wi-Fi link iwd manages (`-Z` is `denyinterfaces`):

```sh
OPTS="-M -q -Z wlp0s20f3"
```

**`/etc/resolvconf.conf`** (shipped file is all comments; append). Cloudflare is
*prepended*; the router's DHCP DNS stays as fallback:

```sh
resolv_conf=/etc/resolv.conf
name_servers="1.1.1.1 1.0.0.1"
```

```sh
sudo sv restart iwd
sudo dhcpcd -n enp0s31f6     # rebind, so dhcpcd re-runs its hooks and stops writing resolv.conf itself
sudo resolvconf -u
head -1 /etc/resolv.conf     # want "# Generated by resolvconf", NOT "# Generated by dhcpcd"
```

Connect Wi-Fi with `iwctl` or `impala` (bar click).

## 8. PAM: gnome-keyring auto-unlock

Two lines in **`/etc/pam.d/system-login`** (package-managed — re-check after
any update touching `pam-base`). Result vs shipped file:

```diff
 auth       include    system-auth
+auth       optional   pam_gnome_keyring.so
 …
 session    required   pam_env.so
+-session   optional   pam_gnome_keyring.so auto_start
```

Leave `pam_elogind.so` alone: it creates `XDG_RUNTIME_DIR` and registers the
session. Keyring daemon (sway exec) + session bus (`dbus-run-session`) + this
PAM entry are all three required, or 1Password's 2FA silently resets on lock.

## 9. 1Password (tarball → /opt)

```sh
curl -sSO https://downloads.1password.com/linux/tar/stable/x86_64/1password-latest.tar.gz
sudo tar -xf 1password-latest.tar.gz
sudo mkdir -p /opt/1Password && sudo mv 1password-*/* /opt/1Password
sudo /opt/1Password/after-install.sh        # polkit policy, onepassword groups, setuid sandbox, /usr/bin/1password
sudo cp /opt/1Password/resources/1password.desktop /usr/share/applications/   # xdg-desktop-menu fails on Void, do it by hand
ls -l /usr/bin/1password                    # symlink → /opt/1Password/1password
rm -rf 1password-* 1password-latest.tar.gz
```

Run `after-install.sh` **after** the user exists — it bakes the list of human
users into the polkit policy. `/etc/1password/` is left at its shipped defaults.

## 10. Printing: Brother DCP-1610W

CUPS + avahi + `nss-mdns` discover it. `cups-browsed` then auto-creates a queue
with a generic IPP Everywhere PPD that "prints" nothing. Replace it with brlaser
(as `maro`, thanks to `lpadmin` group):

```sh
lpinfo -m | grep -i 1610                     # → drv:///brlaser.drv/br1610.ppd
lpadmin -p Brother_DCP-1610W_series -E \
  -m 'drv:///brlaser.drv/br1610.ppd' \
  -v 'dnssd://Brother%20DCP-1610W%20series._pdl-datastream._tcp.local/?uuid=e3248000-80ce-11db-8000-202b20b93381'
lpoptions -p Brother_DCP-1610W_series | grep -o "printer-make-and-model='[^']*'"
# → 'Brother DCP-1610W series, using Owl-Maintain/brlaser v6.2.8'
```

`cupsd.conf`, `cups-files.conf` and `cups-browsed.conf` are untouched defaults.
`printers.conf` and `subscriptions.conf` are written by cupsd once the queue
exists, so they show as MODIFIED in the §19 drift check. Web UI:
`http://localhost:631`.

## 11. Removable media: udisks2 + fuzzel

Plug a stick in, a block appears in the bar; click it and fuzzel offers
mount / open / unlock / eject. Nothing auto-mounts; mounts land in
`/run/media/maro/<label>`. The scripts are `usb-status` and `usb-menu` (§5).

`udisks2` (installed in §2) is D-Bus activated, no runit service.

```sh
udisksctl status                       # lists the internal NVMe once it answers
```

No sudoers fragment: udisks2's own polkit rules let the active local session
mount and eject removable drives.

**`/etc/udev/rules.d/99-usb-bar.rules`** — repaints the bar on plug/unplug:

```sh
sudo mkdir -p /etc/udev/rules.d
sudo install -m 0644 -o root -g root /dev/stdin /etc/udev/rules.d/99-usb-bar.rules <<'END'
ACTION=="add|remove", SUBSYSTEM=="block", ENV{ID_BUS}=="usb", RUN+="/usr/bin/pkill -RTMIN+8 -x i3status-rs"
END
sudo udevadm control --reload
```

Signal **8** is USB; the bar config lists the numbers in use — pick a free one
for any new rule.

Verify:

```sh
udevadm monitor --property --subsystem-match=block   # plug a stick: ID_BUS=usb
usb-status                                           # {"text":""} when idle
```

## 12. Btrfs: snapshots, rollback, scrub

- `snapper -c root` covers `/` (`@`) only. `/etc/snapper/configs/root` is the
  create-config default plus the limits set in §1.3. They are ranges because
  `FREE_LIMIT` (keep 20% free) only applies to ranges.
- Timeline + cleanup run from `/etc/cron.hourly/snapper` → needs `cronie`.
- `grub-btrfs` (service) watches `/.snapshots`; snapshots appear as a GRUB
  submenu. `/etc/default/grub-btrfs/config` is default.
- **`/etc/snapper-rollback.conf`** — set the device:

```ini
[root]
subvol_main = @
subvol_snapshots = @snapshots
mountpoint = /btrfsroot
dev = /dev/nvme0n1p3
```

Usage:

```sh
sudo snapper -c root create --description "pre-upgrade"
sudo snapper -c root list
sudo snapper-rollback <N> && sudo reboot          # or boot the snapshot from GRUB first
```

**`/etc/cron.monthly/btrfs-scrub`** — monthly checksum scrub:

```sh
sudo install -m 0755 -o root -g root /dev/stdin /etc/cron.monthly/btrfs-scrub <<'END'
#!/bin/sh
btrfs scrub start -B -c 3 / 2>&1 | logger -t btrfs-scrub
END
sudo /etc/cron.monthly/btrfs-scrub && grep btrfs-scrub /var/log/socklog/cron/current | tail -3   # "no errors found"
```

## 13. Secrets and WireGuard

Nothing secret is in this repo; 1Password is the store. After signing in:

- SSH keys → `~/.ssh/github`, `~/.ssh/id_rsa` (0600). The agent is the
  `ssh-agent` wrapping sway; keys load on first use.
- WireGuard → `~/.config/wireguard/*.conf` (0600). `wg-quick` takes full paths,
  so `/etc/wireguard` is unused.

Sudo fragment so `wg-menu` works without a prompt (the bar block itself needs
no root — it reads the link type) — **`/etc/sudoers.d/wg`**:

```sh
sudo install -m 0440 -o root -g root /dev/stdin /etc/sudoers.d/wg <<'END'
maro ALL=(ALL) NOPASSWD: /usr/bin/wg-quick, /usr/bin/wg
END
sudo visudo -c
```

Besides it there is only `/etc/sudoers.d/wheel` (§1.3).

## 14. Firewall: iptables

`iptables` comes with `base-system`. Inbound default-drop; loopback, replies,
ICMP and mDNS (`5353`, printer discovery) allowed. dhcpcd and WireGuard are
unaffected. Write the rules **before** enabling the services — the service
loops on a missing file.

```sh
sudo install -m 0644 -o root -g root /dev/stdin /etc/iptables/iptables.rules <<'END'
*filter
:INPUT DROP [0:0]
:FORWARD DROP [0:0]
:OUTPUT ACCEPT [0:0]
-A INPUT -i lo -j ACCEPT
-A INPUT -m state --state RELATED,ESTABLISHED -j ACCEPT
-A INPUT -p icmp -j ACCEPT
-A INPUT -p udp --dport 5353 -j ACCEPT
-A INPUT -p tcp -j REJECT --reject-with tcp-reset
-A INPUT -p udp -j REJECT --reject-with icmp-port-unreachable
-A INPUT -j REJECT --reject-with icmp-proto-unreachable
COMMIT
END
sudo install -m 0644 -o root -g root /dev/stdin /etc/iptables/ip6tables.rules <<'END'
*filter
:INPUT DROP [0:0]
:FORWARD DROP [0:0]
:OUTPUT ACCEPT [0:0]
-A INPUT -i lo -j ACCEPT
-A INPUT -m state --state RELATED,ESTABLISHED -j ACCEPT
-A INPUT -p ipv6-icmp -j ACCEPT
-A INPUT -p udp --dport 5353 -j ACCEPT
-A INPUT -p tcp -j REJECT --reject-with tcp-reset
-A INPUT -p udp -j REJECT --reject-with icmp6-port-unreachable
-A INPUT -j REJECT --reject-with icmp6-adm-prohibited
COMMIT
END
sudo ln -s /etc/sv/iptables /etc/sv/ip6tables /var/service/
sudo iptables -L INPUT -n --line-numbers      # 7 rules, policy DROP
```

## 15. Power: tlp

Installed in §2. Defaults untouched; overrides go in `/etc/tlp.d/`.

```sh
sudo ln -s /etc/sv/tlp /var/service/
sudo tlp-stat -s                              # TLP status: enabled; Mode: battery when unplugged
```

## 16. Firmware updates: fwupd

Installed in §2. D-Bus activated, no runit service.

```sh
fwupdmgr refresh --force && fwupdmgr get-updates
```

`fwupdmgr update` when one is listed; it reboots into the flash.

## 17. Speakers: Dolby tuning

Windows applies Lenovo's Dolby tuning to the speakers; Linux plays them raw and
tinny. `pipewire.conf.d/30-speaker-dolby.{conf,irs}` (stowed in §5) restores it
as a filter chain on the Speaker sink only. Needs `lsp-plugins-lv2` (§2).
Keep **Speaker** as the output, not "Dolby-Balanced (speaker filter)".

To regenerate (new machine type or driver update), with
[speaker-tuning-to-easyeffects](https://github.com/antoinecellerier/speaker-tuning-to-easyeffects):

```sh
sudo xbps-install -S innoextract lilv
git clone --depth 1 https://github.com/antoinecellerier/speaker-tuning-to-easyeffects /tmp/st
cd /tmp/st && uv venv && uv pip install numpy scipy
.venv/bin/python tools/fetch_driver/get_lenovo_dax_xml.py        # 20W1 → n35a612w.exe
.venv/bin/python dolby_to_pipewire.py --no-activate --output-dir out
D=~/dotfiles/pipewire/.config/pipewire/pipewire.conf.d
cp out/Dolby_Balanced.irs $D/30-speaker-dolby.irs
sed "s#/tmp/st/out/Dolby_Balanced.irs#$HOME/.config/pipewire/pipewire.conf.d/30-speaker-dolby.irs#" \
  out/Dolby_Balanced.conf > $D/30-speaker-dolby.conf
pkill wireplumber; pkill pipewire; swaymsg exec pipewire
.venv/bin/python dolby_to_pipewire.py --doctor                   # 0 FAIL
cd && rm -rf /tmp/st && sudo xbps-remove -R innoextract lilv
```

## 18. Out of memory: earlyoom

With RAM and swap both full the kernel thrashes swap instead of killing
anything, and the machine freezes. earlyoom kills first (under 10% RAM and 10%
swap free): JVMs before anything else, never sway, foot or the tmux server, and
each kill pops a notification.

```sh
sudo install -m 0644 -o root -g root /dev/stdin /etc/sv/earlyoom/conf <<'END'
# ./run expands OPTS unquoted: no spaces, quotes or globs in the regexes.
OPTS="--prefer ^java$ --avoid ^(sway|foot|tmux:.server)$ -N /etc/sv/earlyoom/notify"
END
sudo install -m 0755 -o root -g root /dev/stdin /etc/sv/earlyoom/notify <<'END'
#!/bin/sh
# Runs as root after each kill. mako listens on the session bus, whose address
# only the session's processes have.
pid=$(pgrep -xo mako) || exit 0
bus=$(tr '\0' '\n' </proc/"$pid"/environ | sed -n 's/^DBUS_SESSION_BUS_ADDRESS=//p')
exec setpriv --reuid="$(stat -c %u /proc/"$pid")" --regid="$(stat -c %g /proc/"$pid")" --init-groups \
  env DBUS_SESSION_BUS_ADDRESS="$bus" \
  notify-send -u critical -a earlyoom "Out of memory" "Killed $EARLYOOM_NAME (pid $EARLYOOM_PID)"
END
sudo ln -s /etc/sv/earlyoom /var/service/
sudo env EARLYOOM_NAME=test EARLYOOM_PID=0 /etc/sv/earlyoom/notify   # a notification pops up
grep earlyoom /var/log/socklog/daemon/current | tail -3              # "earlyoom v1.9.0", thresholds
```

## 19. Audit on a rebuilt machine

```sh
cat /sys/power/mem_sleep                          # s2idle [deep]
grep -oE 'mem_sleep_default=\S+|resume=\S+' /proc/cmdline
ls /var/service | tr '\n' ' '                     # matches the list in §3
loginctl                                          # one session on seat0/tty1
pgrep -a swayidle                                 # must contain 'idlehint'
grep -c . /var/log/socklog/kernel/current         # socklog reachable as maro (group)
groups                                            # … lpadmin
head -1 /etc/resolv.conf                          # Generated by resolvconf
ps -eo comm | grep -E 'polkitd|gnome-keyring|xfce-polkit|wireplumber'
udisksctl status                                  # udisks2 answering on the bus
lpstat -p; lpoptions -p Brother_DCP-1610W_series | grep -o 'brlaser[^ ]*'
sudo -n wg show interfaces && echo sudoers-ok
sudo visudo -c
sudo iptables -L INPUT -n | head -1               # Chain INPUT (policy DROP)
sudo tlp-stat -s | grep -E 'TLP status|Mode'
fwupdmgr get-devices >/dev/null && echo fwupd-ok
swaymsg -t get_inputs | jq -r '.[] | select(.type=="touchpad") | .name'   # SynPS/2 Synaptics TouchPad
ls /etc/cron.monthly/btrfs-scrub
pgrep -a earlyoom                                 # … --prefer ^java$ …
wpctl status | grep -A3 Filters                  # Dolby_Balanced_smart_filter
fc-match -v sans | grep -E 'hintstyle|rgba'       # hintstyle: 3, rgba: 1
podman info --format '{{.Host.Security.Rootless}}'   # true
ls $XDG_RUNTIME_DIR/podman/podman.sock
```

Config drift check. `sysdrift` (bin package, runs itself under sudo) prints
every edit to a package's file in `/etc` as a diff, then each file under
`/etc`, `/usr/local` and `/opt` that no package owns, in full. Everything it
prints should be in the key files below, apart from what the install writes
(`fstab`, the account files, the agetty services). Anything else is
undocumented drift, or belongs in `~/.config/sysdrift/ignore` (not in git): a
regex per line for what this machine keeps out of the repo. `sudo xbps-pkgdb -a` (silent when clean) checks the
packages' other files.

```sh
sysdrift | less
```

## 20. Maintenance

```sh
sudo snapper -c root create --description "pre-update"
sudo xbps-install -Su
sysdrift merge               # updates XBPS left beside a file you edited (.new-*)
sudo xbps-remove -o          # orphans
sudo xbps-remove -O          # old packages in the cache
sudo vkpurge list            # stale kernel files; vkpurge rm all
sudo grub-mkconfig -o /boot/grub/grub.cfg   # after kernel changes
fwupdmgr refresh && fwupdmgr get-updates    # firmware; fwupdmgr update to apply
mise upgrade                 # user tools; Claude Code does not update itself
cs update
uv tool upgrade --all
```

Snapshot before kernel upgrades; boot the previous snapshot from GRUB if a new
kernel misbehaves.

A D-Bus-activated package (polkit, udisks2, fwupd) installed while dbus is
running is invisible to the bus until it reloads:

```sh
sudo dbus-send --system --type=method_call --dest=org.freedesktop.DBus \
  --print-reply /org/freedesktop/DBus org.freedesktop.DBus.ReloadConfig
sudo sv restart polkitd      # only for polkit
```

## Key files

| File | Owner of the truth |
|---|---|
| `/etc/fstab` | §1.2 (`xgenfstab`; subvol on every btrfs line) |
| `/etc/hostname` `/etc/rc.conf` `/etc/default/libc-locales` `/etc/localtime` `/etc/sudoers.d/wheel` | §1.3 |
| `/etc/conf.d/snapper` `/etc/snapper/configs/root` | `snapper create-config` + `set-config` (§1.3) |
| `/etc/runit/runsvdir/default/*` (`/var/service`) | §2–3, §14–15, §18 |
| `/etc/sysctl.d/50-podman.conf` | §4 |
| `/etc/elogind/logind.conf.d/power.conf` `/etc/elogind/sleep.conf.d/hibernate.conf` `/etc/pam.d/swaylock` `/usr/local/bin/pam-authtok-empty` | §6 |
| `/etc/default/grub` `/etc/dracut.conf.d/resume.conf` | §6 (UUID machine-specific) |
| `/etc/iwd/main.conf` `/etc/sv/dhcpcd/conf` `/etc/resolvconf.conf` | §7 |
| `/etc/pam.d/system-login` | §8 |
| `/opt/1Password` `/usr/bin/1password` `/usr/share/applications/1password.desktop` `/etc/1password/` | §9 |
| `/etc/cups/ppd/Brother_DCP-1610W_series.ppd` | generated by `lpadmin` (§10) |
| `/etc/udev/rules.d/99-bt-wakeup.rules` | §6 |
| `/etc/udev/rules.d/99-usb-bar.rules` | §11 |
| `/etc/snapper-rollback.conf` `/etc/default/grub-btrfs/config` `/etc/cron.monthly/btrfs-scrub` | §12 |
| `/etc/sudoers.d/wg` | §13 |
| `/etc/iptables/{iptables,ip6tables}.rules` | §14 |
| `/etc/tlp.conf` (shipped) `/etc/tlp.d/` | §15 |
| `/etc/sv/earlyoom/conf` `/etc/sv/earlyoom/notify` | §18 |
| `/var/log/socklog/*` `/etc/sv/{socklog-unix,nanoklogd}` | `socklog-void`, untouched defaults (§2–3) |
| everything else under `~` | stow packages in this repo |
