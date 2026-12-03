#!/bin/bash
# shellcheck disable=SC2034

# Settings of @HOSTNAME@ only, overriding bdmrc. By `bdm init` on @DATE@.
# (@DISTRO@, machine-id @MACHINE_ID@)
# CONF__<dotfile>__<name> is {{<name>}} in that dotfile ('-', '.' become '_');
# PRIV__<dotfile>__<name> ones are stored encrypted.

# Used by the example dotfile
CONF__example__greeting="Hello from @HOSTNAME@!"
