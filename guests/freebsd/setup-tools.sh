#!/bin/sh
# FreeBSD first-boot tool setup (run as root by nuageinit runcmd / /etc/rc.local).
# Usage: setup-tools.sh [user]
# Reads optional /root/devvm-env.sh (DEVVM_USER, DEVVM_PROFILE, DEVVM_DESKTOP,
# DEVVM_ALLOW_CONSOLE_PASS, DEVVM_RES_X, DEVVM_RES_Y, DEVVM_PASS).
# Writes /var/db/devvm-ready on success, /var/db/devvm-failed on failure; log: /var/log/devvm-setup.log.

ENV_FILE=/root/devvm-env.sh
if [ -r "$ENV_FILE" ]; then
  # shellcheck disable=SC1090
  . "$ENV_FILE"
fi

user="${DEVVM_USER:-${1:-dev}}"
profile="${DEVVM_PROFILE:-minimal}"
desktop="${DEVVM_DESKTOP:-0}"
allow_pass="${DEVVM_ALLOW_CONSOLE_PASS:-0}"
res_x="${DEVVM_RES_X:-2560}"
res_y="${DEVVM_RES_Y:-1440}"
[ -n "$res_x" ] || res_x=2560
[ -n "$res_y" ] || res_y=1440

exec >>/var/log/devvm-setup.log 2>&1

# Prevent concurrent pkg runs across nuageinit runcmd + /etc/rc.local reboot restarts.
LOCKDIR=/var/run/devvm-setup.lock
if ! mkdir "$LOCKDIR" 2>/dev/null; then
  oldpid="$(cat "$LOCKDIR/pid" 2>/dev/null || true)"
  if [ -n "$oldpid" ] && kill -0 "$oldpid" 2>/dev/null; then
    echo "[devvm] setup-tools already running (pid $oldpid), exiting duplicate"
    exit 0
  fi
  rm -rf "$LOCKDIR"
  mkdir "$LOCKDIR" || exit 0
fi
echo "$$" > "$LOCKDIR/pid"
trap 'rm -rf "$LOCKDIR"' EXIT

set -x
fail() {
  rm -f "$ENV_FILE"
  touch /var/db/devvm-failed
  exit 1
}

pkg_try() {
  for _p in "$@"; do
    pkg install -y "$_p" || echo "[devvm WARN] optional package unavailable: $_p"
  done
}

pkg_try_any() {
  for _p in "$@"; do
    if pkg install -y "$_p"; then
      return 0
    fi
  done
  echo "[devvm WARN] none of candidate packages installed: $*"
  return 0
}

export ASSUME_ALWAYS_YES=yes
# Network may lag behind nuageinit: retry pkg bootstrap/update.
n=0
until { pkg -N >/dev/null 2>&1 || pkg bootstrap -y; } && pkg update -f; do
  n=$((n + 1))
  [ "$n" -ge 20 ] && fail
  sleep 10
done

pkg install -y sudo || fail
mkdir -p /usr/local/etc/sudoers.d
echo "$user ALL=(ALL) NOPASSWD: ALL" > /usr/local/etc/sudoers.d/devvm
chmod 440 /usr/local/etc/sudoers.d/devvm

# Set local console password when requested without leaking DEVVM_PASS to logs.
if [ "$desktop" = 1 ] || [ "$allow_pass" = 1 ]; then
  if [ -n "${DEVVM_PASS:-}" ]; then
    set +x
    printf '%s\n' "$DEVVM_PASS" | pw usermod "$user" -h 0 || fail
    DEVVM_PASS=""
    rm -f "$ENV_FILE"
    set -x
  fi
fi
rm -f "$ENV_FILE"

if [ "$profile" = full ]; then
  # Core developer toolchain (canonical package names on FreeBSD 15.x)
  pkg install -y \
    sudo git gmake cmake ninja pkgconf llvm gcc gdb \
    rust python3 bash zsh tmux neovim vim \
    curl wget ripgrep fzf jq tree htop rsync unzip zstd \
    sqlite3 qemu ncurses doas ca_root_nss || fail

  # Version-varying language/runtime packages (ensure Go + Node + npm are installed)
  pkg_try_any go go124 go123 go122
  pkg_try_any node node22 node20
  pkg_try_any npm npm-node22 npm-node20

  # Extended CLI/dev utilities (best-effort so quarterly repo variations never abort)
  pkg_try_any fd-find fd
  pkg_try_any py312-pip py311-pip
  pkg_try \
    autoconf automake libtool ccache git-lfs gh tig meson bison flex nasm \
    lua54 ruby perl5 uv fish starship bat eza btop lsof gnupg \
    p7zip socat gawk gsed coreutils diffutils patch rust-analyzer rustup-init

  # Group memberships and developer shell ergonomics
  pw groupmod wheel -m "$user" || true
  pw groupmod video -m "$user" || true
  pw groupmod operator -m "$user" || true
  if [ -x /usr/local/bin/bash ]; then
    chsh -s /usr/local/bin/bash "$user" || true
  fi
  home_dir="$(pw usershow "$user" | cut -d: -f9)"
  [ -n "$home_dir" ] || home_dir="/home/$user"
  mkdir -p "$home_dir"
  if [ -x /usr/local/bin/rustup-init ] && [ ! -x "$home_dir/.cargo/bin/rustup" ]; then
    env HOME="$home_dir" su -m "$user" -c '/usr/local/bin/rustup-init -y --default-toolchain stable --profile default --no-modify-path' \
      || echo "[devvm WARN] rustup-init failed (non-fatal)"
  fi
  mkdir -p /usr/local/etc/profile.d
  cat > /usr/local/etc/profile.d/devvm.sh <<'PROF'
export PATH="$HOME/.local/bin:$HOME/.cargo/bin:/usr/local/bin:/usr/local/sbin:$PATH"
export EDITOR=nvim
PROF
  chmod 644 /usr/local/etc/profile.d/devvm.sh
  cat > "$home_dir/.tmux.conf" <<'TMUX'
set -g mouse on
set -g history-limit 50000
set -g default-terminal "screen-256color"
TMUX
  cat > "$home_dir/.bashrc" <<'BASHRC'
export PATH="$HOME/.local/bin:$HOME/.cargo/bin:/usr/local/bin:$PATH"
export EDITOR=nvim
alias ll='ls -alF'
alias gs='git status -sb'
[ -n "${PS1:-}" ] && PS1='\[\e[32m\]\u@\h\[\e[0m\]:\[\e[34m\]\w\[\e[0m\]\$ '
BASHRC
  cat > "$home_dir/.bash_profile" <<'BPROF'
[ -f "$HOME/.profile" ] && . "$HOME/.profile"
[ -f "$HOME/.bashrc" ] && . "$HOME/.bashrc"
BPROF
  if [ -f "$home_dir/.profile" ] && ! grep -q '\.cargo/bin' "$home_dir/.profile"; then
    printf '\nexport PATH="$HOME/.local/bin:$HOME/.cargo/bin:/usr/local/bin:$PATH"\n' >> "$home_dir/.profile"
  fi
  cat > "$home_dir/.zshrc" <<'ZSHRC'
export PATH="$HOME/.local/bin:$HOME/.cargo/bin:/usr/local/bin:$PATH"
export EDITOR=nvim
alias ll='ls -alF'
alias gs='git status -sb'
ZSHRC
  su -m "$user" -c '/usr/local/bin/git config --global init.defaultBranch main' || true
  chown -R "$user:$user" "$home_dir"
else
  # Minimal profile (original behavior)
  pkg install -y git rust qemu ncurses curl || fail
fi

# Keep SSH key-based regardless of console password
if [ -f /etc/ssh/sshd_config ]; then
  if ! grep -q '^PasswordAuthentication no' /etc/ssh/sshd_config; then
    printf '\nPasswordAuthentication no\nKbdInteractiveAuthentication no\n' >> /etc/ssh/sshd_config
  fi
  service sshd reload >/dev/null 2>&1 || true
fi

if [ "$desktop" = 1 ]; then
  pkg install -y xorg xfce lightdm lightdm-gtk-greeter dbus xrandr xrdb xclip dejavu || fail
  pkg_try xf86-video-scfb seatd noto-basic font-fira-code \
    firefox xfce4-terminal mousepad thunar-archive-plugin alacritty xsel

  sysrc dbus_enable=YES moused_enable=YES lightdm_enable=YES hald_enable=NO
  if [ -x /usr/local/sbin/seatd ]; then
    sysrc seatd_enable=YES
  fi

  # Configure UEFI GOP framebuffer resolution for scfb Xorg driver
  touch /boot/loader.conf
  if grep -q '^efi_max_resolution=' /boot/loader.conf; then
    sed -i '' "s|^efi_max_resolution=.*|efi_max_resolution=\"${res_x}x${res_y}\"|" /boot/loader.conf
  else
    printf 'efi_max_resolution="%sx%s"\n' "$res_x" "$res_y" >> /boot/loader.conf
  fi
  if ! grep -q '^hw\.vga\.textmode=' /boot/loader.conf; then
    printf 'hw.vga.textmode=0\n' >> /boot/loader.conf
  fi

  rm -f /usr/local/etc/X11/xorg.conf.d/spiceqxl.xorg.conf
  mkdir -p /usr/local/etc/X11/xorg.conf.d
  cat > /usr/local/etc/X11/xorg.conf.d/10-display.conf <<'XORG'
Section "Device"
    Identifier "Card0"
    Driver "scfb"
EndSection

Section "Screen"
    Identifier "Screen0"
    Device "Card0"
    DefaultDepth 24
EndSection
XORG

  cat > /usr/local/bin/devvm-set-resolution <<RES
#!/bin/sh
TARGET="${res_x}x${res_y}"
command -v xrandr >/dev/null 2>&1 || exit 0
out="\$(xrandr --query 2>/dev/null | awk '/ connected/{print \$1; exit}')"
[ -n "\$out" ] || exit 0
if xrandr --query 2>/dev/null | grep -q " \${TARGET} "; then
  xrandr --output "\$out" --mode "\$TARGET" && exit 0
fi
if command -v cvt >/dev/null 2>&1; then
  line="\$(cvt ${res_x} ${res_y} 60 2>/dev/null | awk '/^Modeline /{sub(/^Modeline /, ""); print}')"
  if [ -n "\$line" ]; then
    mname="\$(printf '%s\n' "\$line" | awk '{print \$1}' | tr -d '"')"
    # shellcheck disable=SC2086
    xrandr --newmode \$line 2>/dev/null || true
    xrandr --addmode "\$out" "\$mname" 2>/dev/null || true
    xrandr --output "\$out" --mode "\$mname" 2>/dev/null && exit 0
  fi
fi
for fallback in 1920x1200 1920x1080 1280x1024; do
  xrandr --output "\$out" --mode "\$fallback" 2>/dev/null && exit 0
done
exit 0
RES
  chmod 755 /usr/local/bin/devvm-set-resolution

  mkdir -p /usr/local/etc/lightdm/lightdm.conf.d
  cat > /usr/local/etc/lightdm/lightdm.conf.d/10-devvm.conf <<'LDM'
[Seat:*]
user-session=xfce
display-setup-script=/usr/local/bin/devvm-set-resolution
LDM
  if [ -f /usr/local/etc/lightdm/lightdm.conf ]; then
    if ! grep -q '^display-setup-script=/usr/local/bin/devvm-set-resolution' /usr/local/etc/lightdm/lightdm.conf; then
      printf '\n[Seat:*]\nuser-session=xfce\ndisplay-setup-script=/usr/local/bin/devvm-set-resolution\n' >> /usr/local/etc/lightdm/lightdm.conf
    fi
  fi

  mkdir -p /usr/local/etc/xdg/autostart
  cat > /usr/local/etc/xdg/autostart/devvm-resolution.desktop <<'AUTO'
[Desktop Entry]
Type=Application
Name=DevVM Display Resolution
Exec=/usr/local/bin/devvm-set-resolution
OnlyShowIn=XFCE;
X-GNOME-Autostart-enabled=true
AUTO

  home_dir="$(pw usershow "$user" | cut -d: -f9)"
  [ -n "$home_dir" ] || home_dir="/home/$user"
  cat > "$home_dir/.xinitrc" <<'XINIT'
#!/bin/sh
/usr/local/bin/devvm-set-resolution >/dev/null 2>&1 || true
exec startxfce4
XINIT
  chmod 755 "$home_dir/.xinitrc"
  chown "$user:$user" "$home_dir/.xinitrc"

  service dbus start || true
  [ -x /usr/local/sbin/seatd ] && { service seatd start || true; }
  touch /var/db/devvm-ready
  if ! dmesg | grep -q "VT(efifb): resolution ${res_x}x${res_y}"; then
    # Reboot once so UEFI GOP /boot/loader.conf efi_max_resolution takes effect for LightDM/scfb.
    (sleep 2; shutdown -r now) </dev/null >/dev/null 2>&1 &
  else
    service lightdm start || true
  fi
else
  touch /var/db/devvm-ready
fi
