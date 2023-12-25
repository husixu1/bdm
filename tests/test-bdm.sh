#!/bin/bash
# shellcheck disable=SC2034
# shellcheck disable=SC2317

source ../bdm
set -eo pipefail

_OUT=1 # Debug
# exec {_OUT}<>/dev/null # No debug

setup_suite() {
    # playground directory
    tmp_dir="$(mktemp -d)"
    export tmp_dir

    # fake a some command to work around side effects
    mkdir -p "$tmp_dir/bin"
    cmds=(pacman yay apt pkg yum)
    for cmd in "${cmds[@]}"; do
        cat >|"$tmp_dir/bin/$cmd" <<FAKECMDS
#!/bin/bash
echo "SYS_PKG \$*" >> "$tmp_dir/dep-install-log"
FAKECMDS
        chmod +x "$tmp_dir/bin/$cmd"
    done
    export PATH="$tmp_dir/bin:$PATH"

    # Create repo directory
    src_dir="$HOME/.config/bdm/test/test"
    mkdir -p "$src_dir"

    # Reload some bdm repo directories
    bdm.__export_constants
} 1>/dev/null

teardown_suite() {
    sudo rm -rf "${src_dir:?}"
    sudo rm -rf "${tmp_dir:?}"
    export PATH="${PATH#"$tmp_dir/bin:"}"
}

setup() {
    # basic config
    mkdir -p "$HOME/.config"
    cat >|"$HOME/.config/bdmrc" <<BDMCONF
CONF__bdm__aur_helper_cmd='yay -S --noconfirm'
BDMCONF

    tgt_dir="$tmp_dir/tgt"
}

teardown() {
    # clean dirs
    sudo rm -f "$tmp_dir/dep-install-log"
    sudo rm -rf "${tgt_dir}"
    sudo rm -rf "${BDM_CACHE_DIR:?}"/{*,.[^.]*}
    sudo rm -rf "${BDM_DB_DIR}"/{*,.[^.]*}
    sudo rm -rf "${BDM_PERSIST_DIR}"/{*,.[^.]*}
}

###############################################################################

# shellcheck disable=SC2154
test_read_rc_file() {
    cat >|"$HOME/.config/bdmrc" <<BDMCONF
CONF__bdm__a=AA
CONF__bdm__b=BB
CONF__pkg__c=CC
CONF__pkg__d=DD
BDMCONF

    bdm.__read_rc_file

    # __read_rc_file should only export CONF__bdm__*
    assert_equals AA "$CONF__bdm__a"
    assert_equals BB "$CONF__bdm__b"
    assert_fail "[[ '$CONF__pkg__c' ]]"
    assert_fail "[[ '$CONF__pkg__d' ]]"
} 1>&"$_OUT"
