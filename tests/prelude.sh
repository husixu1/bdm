#!/bin/bash
# Common code and utilities to load for each tests
# shellcheck disable=SC2317
# shellcheck disable=SC2012

source ../bdm

_OUT=1 # Debug
# exec {_OUT}<>/dev/null # No debug

__test.clear_bdm_storage() {
    sudo rm -rf "${BDM_CACHE_DIR:?}"/{*,.[^.]*}
    sudo rm -rf "${BDM_DB_DIR}"/{*,.[^.]*}
    sudo rm -rf "${BDM_PERSIST_DIR}"/{*,.[^.]*}
}

# Usage: __test.update_bdmrc <<EOF
# ... bdmrc file content ...
# EOF
__test.update_bdmrc() {
    bdm.__init_runtime
    mkdir -p "$HOME/.config/bdm"
    cat >|"$HOME/.config/bdm/bdmrc"
    bdm.__read_rc_file '' true
}

__test.setup() {
    mkdir -p "$HOME/.config/bdm"
    cat >|"$HOME/.config/bdm/bdmrc"
    bdm.__setup true
}

__test.setup <<<""
