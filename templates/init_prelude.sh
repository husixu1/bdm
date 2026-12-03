#!/bin/bash
# .prelude/*.sh are sourced before hooks (post_install etc.) and filters
# (`filter=` of install commands): put shared functions here.

# Hooks run in a clean environment: import what they need from bdm's
utils.import_env 'XDG_*' 'LC_*' LANG \
    DISPLAY WAYLAND_DISPLAY XAUTHORITY \
    SSH_AUTH_SOCK GPG_TTY TERM COLORTERM \
    DBUS_SESSION_BUS_ADDRESS

# Drop comment lines (a filter, used by the example dotfile)
example.strip_comments() { sed '/^[[:space:]]*#/d'; }
