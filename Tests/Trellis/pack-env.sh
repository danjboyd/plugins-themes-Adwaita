# pack-check --env-hook for the Adwaita theme. Sourced with the appearance
# ($1: light|dark|hc-light|hc-dark). Adwaita reads GNOME's settings, so write
# a private GSettings keyfile. ACCENT (default blue) and SCALE (default 1.0)
# may be set in the environment.
_a=${1:-light}; _x="$PACK_CHECK_OUT/xdg/$_a-${ACCENT:-blue}-${SCALE:-1.0}"
mkdir -p "$_x/glib-2.0/settings"
_scheme=default; _hc=false
case "$_a" in *dark*) _scheme=prefer-dark;; esac
case "$_a" in hc-*) _hc=true;; esac
printf "[org/gnome/desktop/interface]\ncolor-scheme='%s'\naccent-color='%s'\nfont-name='Cantarell 11'\ntext-scaling-factor=%s\n\n[org/gnome/desktop/a11y/interface]\nhigh-contrast=%s\n" \
  "$_scheme" "${ACCENT:-blue}" "${SCALE:-1.0}" "$_hc" > "$_x/glib-2.0/settings/keyfile"
export GSETTINGS_BACKEND=keyfile XDG_CONFIG_HOME="$_x" DBUS_SESSION_BUS_ADDRESS="unix:path=$_x/nobus"
unset WAYLAND_DISPLAY
