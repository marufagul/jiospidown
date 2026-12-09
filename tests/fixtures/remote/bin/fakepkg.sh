# shared by the fake apk and opkg: which packages are "in the feed", and installing them
# (copies the fakes next to this file into $FAKE_ROOT, which is empty in the end-to-end test).
# Sourced, not run.
HERE=${HERE:-$(dirname "$0")}
F="$FAKE_ROOT/var/fake"; DB="$FAKE_ROOT/usr/lib/fakepkg"; mkdir -p "$F" "$DB"
mode() { cat "$F/pm" 2>/dev/null || echo feed; }
ours() { case "$1" in tailscale|cloudflared|kmod-tun) return 0 ;; esac; return 1; }
infeed() { [ "$(mode)" = offline ] && return 1; [ "$1" = cloudflared ] && [ "$(mode)" = nocf ] && return 1; ours "$1"; }
installed() { [ -f "$DB/$1" ]; }
cp_x() { mkdir -p "$(dirname "$2")"; cp "$1" "$2"; chmod 755 "$2"; }
do_install() {
  case "$1" in
  tailscale)
    cp_x "$HERE/tailscale" "$FAKE_ROOT/usr/sbin/tailscale"; cp_x "$HERE/tailscaled" "$FAKE_ROOT/usr/sbin/tailscaled"
    cp_x "$HERE/../init/tailscale" "$FAKE_ROOT/etc/init.d/tailscale"; mkdir -p "$FAKE_ROOT/etc/tailscale"
    touch "$DB/kmod-tun" ;;
  cloudflared)
    cp_x "$HERE/cloudflared" "$FAKE_ROOT/usr/bin/cloudflared"; cp_x "$HERE/../init/cloudflared" "$FAKE_ROOT/etc/init.d/cloudflared"
    "$FAKE_ROOT/etc/init.d/cloudflared" enable ;;
  *) return 1 ;;
  esac
  touch "$DB/$1"
}
do_remove() {
  case "$1" in
  tailscale)
    "$FAKE_ROOT/etc/init.d/tailscale" stop >/dev/null 2>&1
    rm -f "$FAKE_ROOT/usr/sbin/tailscale" "$FAKE_ROOT/usr/sbin/tailscaled" "$FAKE_ROOT/etc/init.d/tailscale" "$DB/tailscale" ;;
  cloudflared)
    rm -f "$FAKE_ROOT/usr/bin/cloudflared" "$FAKE_ROOT/etc/init.d/cloudflared" "$DB/cloudflared" ;;
  esac
}
