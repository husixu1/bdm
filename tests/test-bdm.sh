#!/bin/bash
# shellcheck disable=SC2034
# shellcheck disable=SC2317

source prelude.sh

setup_suite() {
    # playground directory
    tmp_dir="$(mktemp -d)"
    export tmp_dir

    OLD_PATH="$PATH"
    export PATH="$tmp_dir/bin:$PATH"

    # fake a some command to work around side effects
    fake_cmds=(pacman yay apt apt-get dnf zypper apk pkg yum)
    for cmd in "${fake_cmds[@]}"; do
        sudo tee "/usr/local/bin/$cmd" >/dev/null <<FAKECMDS
#!/bin/bash
echo "$cmd \$*" | sudo tee -a "$tmp_dir/dep-install-log"
for arg in "\$@"; do
    [[ ! \$arg =~ ^- ]] || continue
    sudo cp -f /usr/bin/true "$tmp_dir/bin/\$arg"
done
FAKECMDS
        sudo chmod +x "/usr/local/bin/$cmd"
    done
}

teardown_suite() {
    sudo rm -rf "${tmp_dir:?}"
    for cmd in "${fake_cmds[@]}"; do sudo rm -f "/usr/local/bin/$cmd"; done
    export PATH="$OLD_PATH"
}

setup() {
    # Create repo directory
    src_dir="$HOME/.config/bdm/test/test"
    mkdir -p "$src_dir"

    # basic config
    __test.update_bdmrc <<EOF
CONF__bdm__aur_helper_cmd='yay -S --noconfirm'
EOF

    tgt_dir="$tmp_dir/tgt"
    mkdir -p "$tgt_dir"
    mkdir -p "$tmp_dir/bin"
}

teardown() {
    unset -f sudo # some tests stub it
    # clean dirs
    sudo rm -rf "$HOME/.config/bdm"
    sudo rm -f "$tmp_dir/dep-install-log"
    sudo rm -rf "${tmp_dir:?}/bin"
    sudo rm -rf "${tgt_dir:?}"
    __test.clear_bdm_storage
}

###############################################################################

# shellcheck disable=SC2154
test_read_rc_file() {
    __test.update_bdmrc <<EOF
CONF__bdm__a=AA
CONF__bdm__b=BB
CONF__pkg__c=CC
CONF__pkg__d=DD
EOF

    # __read_rc_file should only export CONF__bdm__*
    assert_equals AA "$CONF__bdm__a"
    assert_equals BB "$CONF__bdm__b"
    assert_fail "[[ '$CONF__pkg__c' ]]"
    assert_fail "[[ '$CONF__pkg__d' ]]"
} 1>&"$_OUT"

test_new_dotfile() {
    local EDITOR=echo stdout=''
    stdout="$(bdm.main new test <<<$'1\n')"
    assert_equals 0 $?
    assert_matches ".*/test/test/bootstrap.sh.*" "$stdout"
    assert "[[ -f '$src_dir/bootstrap.sh' ]]"
    assert_no_diff ../templates/bootstrap.sh "$src_dir/bootstrap.sh"
} 1>&"$_OUT"

test_new_dotfile_short() {
    local EDITOR=echo stdout=''
    stdout="$(bdm.main new --short test <<<$'1\n')"
    assert_equals 0 $?
    assert_matches ".*/test/test/bootstrap.sh.*" "$stdout"
    assert "[[ -f '$src_dir/bootstrap.sh' ]]"
    assert_no_diff ../templates/bootstrap_short.sh "$src_dir/bootstrap.sh"
} 1>&"$_OUT"

test_new_dotfile_with_options() {
    local EDITOR=echo
    mkdir -p "$BDM_DOTFILE_ROOT/test2"
    bdm.main new --repo-name "test2" test
    assert "[[ -f '$BDM_DOTFILE_ROOT/test2/test/bootstrap.sh' ]]"
    assert_no_diff \
        ../templates/bootstrap.sh "$BDM_DOTFILE_ROOT/test2/test/bootstrap.sh"

    exec 3<> <(:)
    bdm.main new --repo-name "aaaaaaaa" test2 2>&3
    assert_not_equals 0 $?
    local stderr=''
    read -r -u3 -t1 stderr
    exec 3>&-
    assert_matches ".*invalid.*" "$stderr"
} 1>&"$_OUT"

test_install_invalid_dotfile_1() {
    cat >|"$src_dir/bootstrap.sh" <<<"#!/bin/bash"
    local stderr=''
    stderr="$(bdm.main install test <<<$'Y\n' 2>&1 >/dev/null)"
    assert_not_equals 0 $?
    assert_matches "dotfile.install.*not found" "$stderr"
} 1>&"$_OUT"

# installation of invalid dotfiles should fail
test_install_invalid_dotfile_2() {
    # create a false dotfile
    cat >|"$src_dir/bootstrap.sh" <<EOF
#!/bin/bash
dotfile.install() { :; }
false
EOF
    local stderr=''
    bdm.main install test <<<$'Y\n'
    stderr="$(bdm.main install test <<<$'Y\n' 2>&1 >/dev/null)"
    assert_not_equals 0 $?
    assert_matches ".*test: Failed to source.*" "$stderr"
} 1>&"$_OUT"

# installation of invalid dotfiles should fail
test_install_invalid_dotfile_3() {
    # create a false dotfile
    cat >|"$src_dir/bootstrap.sh" <<EOF
#!/bin/bash
dotfile.install() { false; }
EOF
    local stderr=''
    stderr="$(bdm.main install test <<<$'Y\n' 2>&1 >/dev/null)"
    assert_not_equals 0 $?
    assert_matches ".*Unknown command.*false.*" "$stderr"
} 1>&"$_OUT"

__init_test_dotfile() {
    # create dotfiles config
    mkdir -p "$src_dir"
    cat >|"$src_dir/bootstrap.sh" <<-EOF
#!/bin/bash

dotfile.deps() {
    E cowsay
    E ctags method=aur install=ctags
    F $tgt_dir/dep1 method=func install=installfile1
    E $tgt_dir/dep_exe1 method=func install=installexe1
    N dep_check1 method=func install=dep_func1
}

dotfile.tags() {
    T tag1
    T tag2
    T {{b}}
}

installfile1() {
    echo "install file 1" >| $tgt_dir/dep1
}

installexe1() {
    echo "install exe 1" >| $tgt_dir/dep_exe1
    chmod +x $tgt_dir/dep_exe1
}
dep_check1() {
    [[ -f $tgt_dir/func1-log &&
        \$(cat "$tgt_dir/func1-log") == "execute func 1" ]]
}
dep_func1() {
    echo "execute func 1" >| $tgt_dir/func1-log
}

dotfile.install() {
    # test link
    L src="file1" tgt="$tgt_dir/dir1/link1"
    # test copy
    C src="file2" tgt="$tgt_dir/dir1/copy2"
    # Test template
    T src="file3" tgt="$tgt_dir/dir1/rend3"
}
EOF

    echo "test file 1" >|"$src_dir/file1"
    echo "test file 2" >|"$src_dir/file2"
    echo "test file 3 {{a}}" >|"$src_dir/file3"
    __test.update_bdmrc <<EOF
CONF__bdm__aur_helper_cmd='yay -S --noconfirm'
CONF__test__a=100
CONF__test__b=tag3
EOF
} 1>/dev/null 2>&1

test_install_skip_deps() {
    __init_test_dotfile

    # install
    bdm.main install --skip-depends test <<<$'Y\n'
    assert_equals 0 $?

    # test dotfile installation
    assert "[[ -L '$tgt_dir/dir1/link1' ]]"
    assert "[[ '$src_dir/file1' -ef '$tgt_dir/dir1/link1' ]]"
    assert "[[ -f $tgt_dir/dir1/copy2 ]]"
    assert_no_diff "$src_dir/file2" "$tgt_dir/dir1/copy2"
    assert "[[ -f '$tgt_dir/dir1/rend3' ]]"
    assert_no_diff <(echo "test file 3 100") "$tgt_dir/dir1/rend3"

    # no dependencies should be installed
    assert_fail "[[ -f '$tmp_dir/dep-install-log' ]]"
} 1>&"$_OUT"

test_install_check_deps() {
    __init_test_dotfile

    # install
    exec 3<> <(:)
    bdm.main install --check-depends test <<<$'Y\n' 2>&3
    assert_not_equals 0 $?
    local stderr=''
    read -r -u3 -t1 stderr
    exec 3>&-

    # should complain about missing dependency
    assert_matches 'Dependency missing' "$stderr"
} 1>&"$_OUT"

# Missing dependencies are described in words, not as raw records
test_install_check_deps_message() {
    __init_test_dotfile
    local out=''
    out="$(bdm.main install -y -c test 2>&1 | sed 's/\x1b\[[0-9;]*m//g')"
    assert_matches ".*executable 'cowsay' \(install 'cowsay' with the system package manager\).*" "$out"
    assert_matches ".*executable 'ctags' \(install 'ctags' from the AUR\).*" "$out"
    assert_matches ".*file '$tgt_dir/dep1' \(installed by function 'installfile1'\).*" "$out"
    assert_not_matches ".*\[check\]=.*" "$out"
} 1>&"$_OUT"

# Dotfiles are installed (and listed) dependencies first, also with -s
test_install_order() {
    local repo="$HOME/.config/bdm/test" df='' inst='dotfile.install() { :; }'
    for df in za zb zc la lb; do mkdir -p "$repo/$df"; done
    # za -> zb -> zc (installed in reverse); la <-> lb (a loop); later zc
    # needs a missing dotfile
    cat >|"$repo/za/bootstrap.sh" <<<$'#!/bin/bash\ndotfile.deps() { D zb; }\n'"$inst"
    cat >|"$repo/zb/bootstrap.sh" <<<$'#!/bin/bash\ndotfile.deps() { D zc; }\n'"$inst"
    cat >|"$repo/zc/bootstrap.sh" <<<$'#!/bin/bash\n'"$inst"
    cat >|"$repo/la/bootstrap.sh" <<<$'#!/bin/bash\ndotfile.deps() { D lb; }\n'"$inst"
    cat >|"$repo/lb/bootstrap.sh" <<<$'#!/bin/bash\ndotfile.deps() { D la; }\n'"$inst"

    local out='' opt=''
    for opt in -s -c; do
        out="$(bdm.main install -y "$opt" za zc zb 2>&1)"
        assert_equals 0 $? "$opt"
        assert_matches '.*dotfiles to install: zc zb za.*' "$(tr '\n' ' ' <<<"$out")"
    done

    # A loop (only possible with -s): by name
    out="$(bdm.main install -y -s lb za la 2>&1)"
    assert_equals 0 $?
    assert_matches '.*dotfiles to install: la lb za.*' "$(tr '\n' ' ' <<<"$out")"
    cat >|"$repo/zc/bootstrap.sh" <<<$'#!/bin/bash\ndotfile.deps() { D nope; }\n'"$inst"
    out="$(bdm.main install -y -s zb zc 2>&1)"
    assert_equals 0 $?
    # A missing dependency (-s) is ignored: still dependencies first
    assert_matches '.*dotfiles to install: zc zb.*' "$(tr '\n' ' ' <<<"$out")"
} 1>&"$_OUT"

test_install_check_dotfile_deps() {
    local repo="$HOME/.config/bdm/test" df=''
    mkdir -p "$repo/test1" "$repo/test2" "$repo/test3" "$repo/test4"
    for df in test1 test2; do echo "$df" >|"$repo/$df/file"; done
    cat >|"$repo/test1/bootstrap.sh" <<EOF
#!/bin/bash
dotfile.deps() { D test2; }
dotfile.install() { C src=file tgt='$tgt_dir/file1'; }
EOF
    cat >|"$repo/test2/bootstrap.sh" <<EOF
#!/bin/bash
dotfile.install() { C src=file tgt='$tgt_dir/file2'; }
EOF
    # test4 installs no files: never recorded as installed, assumed met
    cat >|"$repo/test3/bootstrap.sh" <<<$'#!/bin/bash\ndotfile.deps() { D test4; }\ndotfile.install() { :; }'
    cat >|"$repo/test4/bootstrap.sh" <<<$'#!/bin/bash\ndotfile.install() { :; }'

    # Not installed dependency: refused, nothing installed
    local out=''
    out="$(bdm.main install -y -c test1 2>&1)"
    assert_not_equals 0 $?
    assert_matches '.*not installed:.*test1: test2.*' "$(tr '\n' ' ' <<<"$out")"
    assert "[[ ! -e '$tgt_dir/file1' ]]"

    # Installed along: dependencies first
    out="$(bdm.main install -y -c test1 test2 2>&1)"
    assert_equals 0 $?
    assert_matches '.*dotfiles to install: test2 test1.*' "$(tr '\n' ' ' <<<"$out")"
    assert "[[ -f '$tgt_dir/file1' && -f '$tgt_dir/file2' ]]"

    # Already installed
    bdm.main uninstall -y test1
    bdm.main install -y -c test1
    assert_equals 0 $?
    assert "[[ -f '$tgt_dir/file1' ]]"

    bdm.main install -y -c test3
    assert_equals 0 $?
} 1>&"$_OUT"

test_install_install_deps() {
    __init_test_dotfile

    bdm.main install --install-depends test <<<$'Y\n'
    assert_equals 0 $?

    # test dotfile installation
    assert "[[ -d '$tgt_dir/dir1' ]]"
    assert "[[ -L '$tgt_dir/dir1/link1' ]]"
    assert "[[ '$tgt_dir/dir1/link1' -ef '$src_dir/file1' ]]"
    assert "[[ -f $tgt_dir/dir1/copy2 ]]"
    assert_no_diff "$tgt_dir/dir1/copy2" "$src_dir/file2"
    assert "[[ -f '$tgt_dir/dir1/rend3' ]]"
    assert_no_diff <(echo "test file 3 100") "$tgt_dir/dir1/rend3"

    # verify that system package manager command is executed correctly
    mapfile -t lines <"$tmp_dir/dep-install-log"
    assert_equals 2 "${#lines[@]}"
    assert_matches '.*cowsay.*' "${lines[0]}"
    assert_matches 'yay.*ctags.*' "${lines[1]}"

    # verify other dependencies
    assert "[[ -f $tgt_dir/dep1 ]]"
    assert "[[ '$(cat "$tgt_dir/dep1")' == 'install file 1' ]]"
    assert "[[ -x $tgt_dir/dep_exe1 ]]"
    assert "[[ '$(cat "$tgt_dir/dep_exe1")' == 'install exe 1' ]]"
    assert "[[ -f $tgt_dir/func1-log ]]"
    assert "[[ '$(cat "$tgt_dir/func1-log")' == 'execute func 1' ]]"
} 1>&"$_OUT" 2>&1

test_install_invalid_deps_1() {
    # create dotfiles with invalid dependency
    mkdir -p "$src_dir"
    cat >|"$src_dir/bootstrap.sh" <<EOF
#!/bin/bash
dotfile.deps() { X invalid_dep; }
dotfile.install() { L src="file1" tgt="$tgt_dir/link1"; }
EOF

    local stderr=''
    stderr="$(bdm.main install --install-depends test <<<$'Y\n' 2>&1 >/dev/null)"
    assert_not_equals 0 $?

    # Why it prints four times?
    # bootstrap.install() should not be executed
    assert_fail "[[ -e '$tgt_dir/link1' ]]"
    assert_matches ".*Unknown command 'X'.*" "$stderr"
} 1>&"$_OUT"

test_install_unsatisfiable_deps() {
    # create dotfiles with unsatisfiable dependency
    mkdir -p "$src_dir"
    cat >|"$src_dir/bootstrap.sh" <<EOF
#!/bin/bash
dotfile.deps() { N dep_check method=func install=dep_func; }
dotfile.install() { L src="file1" tgt="$tgt_dir/link1"; }
dep_check() { false; }
dep_func() { true; }
EOF
    : >|"$src_dir/file1"

    local stderr=''
    stderr="$(bdm.main install --install-depends test <<<$'Y\n' 2>&1 >/dev/null)"
    assert_not_equals 0 $?
    assert_fail "[[ -e '$tgt_dir/link1' ]]"
    assert_matches ".*Unable to meet the above.*" "$stderr"
    assert_matches ".*dep_check.*" "$stderr"
} 1>&"$_OUT"

test_install_with_tags() {
    __init_test_dotfile

    # install
    bdm.main install --skip-depends tag2 <<<$'Y\n'
    assert_equals 0 $?

    # test dotfile installation
    assert "[[ -d '$tgt_dir/dir1' ]]"
    assert "[[ -L '$tgt_dir/dir1/link1' ]]"
    assert "[[ '$tgt_dir/dir1/link1' -ef '$src_dir/file1' ]]"
    assert "[[ -f $tgt_dir/dir1/copy2 ]]"
    assert_no_diff "$tgt_dir/dir1/copy2" "$src_dir/file2"
    assert "[[ -f '$tgt_dir/dir1/rend3' ]]"
    assert_no_diff <(echo "test file 3 100") "$tgt_dir/dir1/rend3"
} 1>&"$_OUT"

test_post_install_func() {
    # create dotfiles config
    mkdir -p "$src_dir"
    cat >|"$src_dir/bootstrap.sh" <<-EOF
#!/bin/bash

dotfile.install() {
    C src="file1" tgt="$tgt_dir/dir1/copy1"
}

dotfile.post_install() {
    echo "post_install 1234"
}

dotfile.post_install_all() {
    echo "post_install_all 5678"
}
EOF
    echo "test file 1" >|"$src_dir/file1"

    # install
    local stdout=''
    stdout="$(bdm.main install test <<<$'Y\n')"
    assert_equals 0 $?

    # test dotfile installation
    assert "[[ -f $tgt_dir/dir1/copy1 ]]"
    assert_no_diff "$src_dir/file1" "$tgt_dir/dir1/copy1"
    assert_matches ".*post_install 1234.*post_install_all 5678.*" "$stdout"
} 1>&"$_OUT"

test_post_install_func_recursion_prevention() {
    # create dotfiles config
    mkdir -p "$src_dir"
    cat >|"$src_dir/bootstrap.sh" <<-EOF
#!/bin/bash
dotfile.install() { :; }
dotfile.post_install() { bdm.install test; }
EOF

    # Recursive call to bdm.install should be prevented
    local stderr=''
    stderr="$(bdm.main install test <<<$'Y\n' 2>&1 >/dev/null)"
    assert_not_equals 0 $?
    assert_matches ".*bdm\.install.*command not found.*" "$stderr"
} 1>&"$_OUT"

test_uninstall() {
    __init_test_dotfile

    bdm.main install --install-depends test <<<$'Y\n'
    assert_equals 0 $?

    # Test dotfile installation
    assert "[[ -d '$tgt_dir/dir1' ]]"
    assert "[[ -L '$tgt_dir/dir1/link1' ]]"
    assert "[[ '$tgt_dir/dir1/link1' -ef '$src_dir/file1' ]]"
    assert "[[ -f '$tgt_dir/dir1/copy2' ]]"
    assert_no_diff "$tgt_dir/dir1/copy2" "$src_dir/file2"
    assert "[[ -f '$tgt_dir/dir1/rend3' ]]"
    assert_no_diff <(echo "test file 3 100") "$tgt_dir/dir1/rend3"

    bdm.main uninstall -y test
    assert_equals 0 $?

    # Verify that files are removed
    assert_fail "[[ -L $tgt_dir/dir1/link1 ]]"
    assert_fail "[[ -f $tgt_dir/dir1/copy2 ]]"
    assert_fail "[[ -f $tgt_dir/dir1/rend3 ]]"
    assert_fail "[[ -d $tgt_dir/dir1 ]]"
} 1>&"$_OUT"

test_post_uninstall_func() {
    # create dotfiles config
    mkdir -p "$src_dir"
    cat >|"$src_dir/bootstrap.sh" <<-EOF
#!/bin/bash

dotfile.install() {
    C src="file1" tgt="$tgt_dir/dir1/copy1"
}

dotfile.post_uninstall() {
    echo "post_uninstall 1234"
}

dotfile.post_uninstall_all() {
    echo "post_uninstall_all 5678"
}
EOF
    echo "test file 1" >|"$src_dir/file1"

    bdm.main install test <<<$'Y\n'
    assert_equals 0 $?

    # test dotfile installation
    assert "[[ -f $tgt_dir/dir1/copy1 ]]"
    assert_no_diff "$src_dir/file1" "$tgt_dir/dir1/copy1"

    local stdout=""
    stdout="$(bdm.main uninstall -y test)"
    assert_equals 0 $?

    assert_fail "[[ -f $tgt_dir/dir1/copy1 ]]"
    assert_matches ".*post_uninstall 1234.*post_uninstall_all 5678.*" "$stdout"
} 1>&"$_OUT"

test_uninstall_without_src_dir() {
    __init_test_dotfile

    bdm.main install --install-depends test <<<$'Y\n'
    assert_equals 0 $?

    # Test dotfile installation
    assert "[[ -d '$tgt_dir/dir1' ]]"
    assert "[[ -L '$tgt_dir/dir1/link1' ]]"
    assert "[[ '$tgt_dir/dir1/link1' -ef '$src_dir/file1' ]]"
    assert "[[ -f '$tgt_dir/dir1/copy2' ]]"
    assert_no_diff "$tgt_dir/dir1/copy2" "$src_dir/file2"
    assert "[[ -f '$tgt_dir/dir1/rend3' ]]"
    assert_no_diff <(echo "test file 3 100") "$tgt_dir/dir1/rend3"

    sudo rm -rf "$src_dir"
    bdm.main uninstall -y test
    assert_equals 0 $?
    assert_fail "[[ -f '$BDM_DB_DIR/test.db' ]]"

    # Verify that files are removed
    assert_fail "[[ -L $tgt_dir/dir1/link1 ]]"
    assert_fail "[[ -f $tgt_dir/dir1/copy2 ]]"
    assert_fail "[[ -f $tgt_dir/dir1/rend3 ]]"
    assert_fail "[[ -d $tgt_dir/dir1 ]]"
} 1>&"$_OUT"

test_uninstall_modified_target() {
    __init_test_dotfile

    bdm.main install --install-depends test <<<$'Y\n'
    assert_equals 0 $?

    # A modified target is kept: uninstall fails and is rolled back, with a
    # hint on how to keep or discard the change
    echo "modified" >>"$tgt_dir/dir1/copy2"
    local out=''
    out="$(bdm.main uninstall -y test 2>&1)"
    assert_not_equals 0 $?
    assert "[[ -f '$BDM_DB_DIR/test.db' ]]"
    assert "[[ -f '$tgt_dir/dir1/copy2' ]]"
    assert "[[ -L '$tgt_dir/dir1/link1' ]]"
    assert "[[ -f '$tgt_dir/dir1/rend3' ]]"
    out="$(tr '\n' ' ' <<<"$out" | tr -s ' ')"
    assert_matches ".*Hint: '$tgt_dir/dir1/copy2' was modified.*bdm collect test.*bdm uninstall -f test.*" "$out"

    # Same when installing over it
    out="$(bdm.main install -y -s test 2>&1)"
    assert_not_equals 0 $?
    out="$(tr '\n' ' ' <<<"$out" | tr -s ' ')"
    assert_matches ".*Hint: '$tgt_dir/dir1/copy2' was modified.*bdm install -f test.*" "$out"
    assert_equals 1 "$(grep -o 'Hint:' <<<"$out" | wc -l)"
} 1>&"$_OUT"

test_install_force() {
    __init_test_dotfile
    # An existing file not managed by bdm
    mkdir -p "$tgt_dir/dir1"
    echo "unmanaged" >|"$tgt_dir/dir1/copy2"

    bdm.main install --install-depends test <<<$'Y\n'
    assert_not_equals 0 $?
    assert_equals "unmanaged" "$(cat "$tgt_dir/dir1/copy2")"

    # Forced install asks, defaulting to no
    local out=''
    out="$(bdm.main install -s -f test <<<$'\n' 2>&1)"
    assert_equals 0 $?
    assert_matches ".*Forced.*" "$out"
    assert_equals "unmanaged" "$(cat "$tgt_dir/dir1/copy2")"
    bdm.main install -s --force test <<<$'y\n'
    assert_equals 0 $?
    assert_no_diff "$src_dir/file2" "$tgt_dir/dir1/copy2"

    # A modified (managed) target
    echo "modified" >>"$tgt_dir/dir1/copy2"
    bdm.main install -s test <<<$'Y\n'
    assert_not_equals 0 $?
    assert_equals "modified" "$(tail -n1 "$tgt_dir/dir1/copy2")"
    bdm.main install -s -f -y test
    assert_equals 0 $?
    assert_no_diff "$src_dir/file2" "$tgt_dir/dir1/copy2"
} 1>&"$_OUT"

test_uninstall_force() {
    __init_test_dotfile
    bdm.main install --install-depends test <<<$'Y\n'
    assert_equals 0 $?
    echo "modified" >>"$tgt_dir/dir1/copy2"

    # Forced uninstall asks, defaulting to no
    bdm.main uninstall -f test <<<$'\n'
    assert_equals 0 $?
    assert "[[ -f '$BDM_DB_DIR/test.db' ]]"
    assert "[[ -f '$tgt_dir/dir1/copy2' ]]"

    bdm.main uninstall --force test <<<$'y\n'
    assert_equals 0 $?
    assert_fail "[[ -f '$BDM_DB_DIR/test.db' ]]"
    assert_fail "[[ -e '$tgt_dir/dir1/copy2' ]]"
    assert_fail "[[ -L '$tgt_dir/dir1/link1' ]]"
    assert_fail "[[ -e '$tgt_dir/dir1/rend3' ]]"
    assert_fail "[[ -d '$tgt_dir/dir1' ]]"
} 1>&"$_OUT"

# Root permission is asked once, before running the command, with the reasons,
# and operations run as root are tagged
test_sudo_reasons() {
    local root_dir="$tgt_dir/root_dir"
    command sudo mkdir -p "$root_dir" && command sudo chown 0:0 "$root_dir"
    echo "1" >|"$src_dir/file1"
    echo "2" >|"$src_dir/file2"
    cat >|"$src_dir/bootstrap.sh" <<EOF
#!/bin/bash
dotfile.install() {
    C src=file1 tgt='$root_dir/copy1' uid=0 gid=0
    C src=file2 tgt='$tgt_dir/copy2'
}
EOF
    # sudo is not authenticated: count how many times it asks
    sudo() {
        case "$1" in
        -n) return 1 ;;
        -v) echo "SUDO_ASKED" >&2 && return 0 ;;
        esac
        command sudo "$@"
    }
    local out=''

    __BDM_SUDO_TIME=0
    out="$(bdm.main install -y test 2>&1 | sed 's/\x1b\[[0-9;]*m//g')"
    assert_equals 1 "$(grep -c SUDO_ASKED <<<"$out")"
    assert_matches ".*Root permission needed to:.*test: install '$root_dir/copy1' as uid 0.*" \
        "$(tr '\n' ' ' <<<"$out")"
    assert_matches ".*Copy file1 --> $root_dir/copy1 \.\.\. OK \[root\].*" "$out"
    assert_matches ".*Copy file2 --> $tgt_dir/copy2 \.\.\. OK$" \
        "$(grep "copy2" <<<"$out")"
    assert_equals "0:0" "$(stat -c %u:%g "$root_dir/copy1")"

    # Nothing changes: not asked
    __BDM_SUDO_TIME=0
    out="$(bdm.main install -y test 2>&1)"
    assert_equals 0 "$(grep -c SUDO_ASKED <<<"$out")"

    # Uninstall
    __BDM_SUDO_TIME=0
    out="$(bdm.main uninstall -y test 2>&1 | sed 's/\x1b\[[0-9;]*m//g')"
    assert_equals 1 "$(grep -c SUDO_ASKED <<<"$out")"
    assert_matches ".*test: modify '$root_dir/copy1' \(not owned by you\).*" \
        "$(tr '\n' ' ' <<<"$out")"
    assert_matches ".*Remove $root_dir/copy1 \.\.\. OK \[root\].*" "$out"
    assert_fail "[[ -e '$root_dir/copy1' || -e '$tgt_dir/copy2' ]]"

    # No root needed: not asked
    sed -i '/copy1/d' "$src_dir/bootstrap.sh"
    __BDM_SUDO_TIME=0
    out="$(bdm.main install -y test 2>&1)"
    assert_equals 0 "$(grep -c SUDO_ASKED <<<"$out")"
    assert_not_matches ".*Root permission.*" "$out"
} 1>&"$_OUT"

# Only the listed dotfiles' unreadable targets need root to be listed
test_sudo_list_only_listed() {
    local root_dir="$tgt_dir/root_dir" src2="$HOME/.config/bdm/test/test2"
    command sudo mkdir -p "$root_dir" && command sudo chown 0:0 "$root_dir"
    mkdir -p "$src2"
    echo "1" >|"$src_dir/file1"
    echo "3" >|"$src2/file3"
    cat >|"$src_dir/bootstrap.sh" <<EOF
#!/bin/bash
dotfile.install() { C src=file1 tgt='$root_dir/copy1' uid=0 gid=0 perm=600; }
EOF
    cat >|"$src2/bootstrap.sh" <<EOF
#!/bin/bash
dotfile.install() { C src=file3 tgt='$tgt_dir/copy3'; }
EOF
    bdm.main install -y test test2
    assert_equals 0 $?
    assert_fail "[[ -r '$root_dir/copy1' ]]"
    # Cache the unreadable target's hash
    bdm.main list -f test >/dev/null 2>&1

    sudo() {
        case "$1" in
        -n) return 1 ;;
        -v) echo "SUDO_ASKED" >&2 && return 0 ;;
        esac
        command sudo "$@"
    }
    local out=''
    __BDM_SUDO_TIME=0
    out="$(bdm.main list -d test2 2>&1)"
    assert_equals 0 "$(grep -c SUDO_ASKED <<<"$out")"
    assert_matches ".*copy3.*" "$out"

    __BDM_SUDO_TIME=0
    out="$(bdm.main list -d test 2>&1)"
    assert_equals 1 "$(grep -c SUDO_ASKED <<<"$out")"
    assert_matches ".*test: read '$root_dir/copy1'.*" "$(tr '\n' ' ' <<<"$out")"
} 1>&"$_OUT"

test_install_phony_tags() {
    __init_test_dotfile
    local repo="$HOME/.config/bdm/test"
    mkdir -p "$repo/test2"
    cat >|"$repo/test2/bootstrap.sh" <<<$'#!/bin/bash\ndotfile.install() { :; }'

    bdm.main install --yes --install-depends test
    assert_equals 0 $?

    # Test dotfile installation
    assert "[[ -d '$tgt_dir/dir1' ]]"
    assert "[[ -L '$tgt_dir/dir1/link1' ]]"
    assert "[[ '$tgt_dir/dir1/link1' -ef '$src_dir/file1' ]]"
    assert "[[ -f '$tgt_dir/dir1/copy2' ]]"
    assert_no_diff "$tgt_dir/dir1/copy2" "$src_dir/file2"
    assert "[[ -f '$tgt_dir/dir1/rend3' ]]"
    assert_no_diff <(echo "test file 3 100") "$tgt_dir/dir1/rend3"

    # Update files
    echo "test file 1 updated" >|"$src_dir/file1"
    echo "test file 2 updated" >|"$src_dir/file2"
    echo "test file 3 updated" >|"$src_dir/file3"

    # old/new: installed or not, with or without 't:'
    local -a res=()
    cache.filter_valid_dotfiles res old
    assert_equals "test" "${res[*]}"
    cache.filter_valid_dotfiles res t:new
    assert_equals "test2" "${res[*]}"
    cache.filter_valid_dotfiles res t:old new
    assert_equals 2 "${#res[@]}"
    cache.filter_valid_installed_dbs res t:old
    assert_equals "test" "${res[*]}"
    cache.filter_valid_installed_dbs res new
    assert_equals 0 "${#res[@]}"
    assert_matches '.*test.*' "$(bdm.main list -nh old 2>&1)"
    assert_not_matches '.*test2.*' "$(bdm.main list -nh old 2>&1)"
    assert_equals 1 "$(bdm.main list -nh t:new 2>&1 | grep -c test2)"

    # Update everything installed
    bdm.main install -y -s t:old
    assert_equals 0 $?

    # Verify that files are updated
    assert "[[ -L '$tgt_dir/dir1/link1' ]]"
    assert "[[ '$tgt_dir/dir1/link1' -ef '$src_dir/file1' ]]"
    assert "[[ -f '$tgt_dir/dir1/copy2' ]]"
    assert_no_diff "$tgt_dir/dir1/copy2" "$src_dir/file2"
    assert "[[ -f '$tgt_dir/dir1/rend3' ]]"
    assert_no_diff <(echo "test file 3 updated") "$tgt_dir/dir1/rend3"
    # New dotfiles are not installed by it
    assert "[[ ! -e '$BDM_DB_DIR/test2.db' ]]"
} 1>&"$_OUT"

test_unmatched_args() {
    echo 1 >|"$src_dir/file1"
    cat >|"$src_dir/bootstrap.sh" <<EOF
#!/bin/bash
dotfile.tags() { T t-a; }
dotfile.install() { C src=file1 tgt='$tgt_dir/copy1'; }
EOF
    local out=''
    out="$(bdm.main install -y -s test t-a t:t-a old fooo t:bar 2>&1)"
    assert_equals 0 $?
    assert_equals 2 "$(grep -c 'matches no dotfile or tag' <<<"$out")"
    assert_matches ".*'fooo' matches no.*'t:bar' matches no.*" "$(tr '\n' ' ' <<<"$out")"
    assert "[[ -f '$tgt_dir/copy1' ]]"

    out="$(bdm.main list -nh test fooo 2>&1)"
    assert_matches ".*'fooo' matches no.*" "$(tr '\n' ' ' <<<"$out")"

    # An installed dotfile whose source is gone still matches (list, uninstall)
    mv "$src_dir" "$src_dir.bak"
    out="$(bdm.main list -nh test 2>&1)"
    assert_not_matches ".*matches no.*" "$out"
    out="$(bdm.main uninstall -y test 2>&1)"
    assert_not_matches ".*matches no.*" "$out"
    assert "[[ ! -e '$tgt_dir/copy1' ]]"
    mv "$src_dir.bak" "$src_dir"
} 1>&"$_OUT"

test_uninstall_confirm() {
    echo 1 >|"$src_dir/file1"
    cat >|"$src_dir/bootstrap.sh" <<EOF
#!/bin/bash
dotfile.install() { C src=file1 tgt='$tgt_dir/copy1'; }
EOF
    bdm.main install -y -s test

    # Lists what to uninstall, 'n' keeps everything
    local out=''
    out="$(bdm.main uninstall old <<<$'n\n' 2>&1)"
    assert_equals 0 $?
    assert_matches '.*dotfiles to uninstall: test.*' "$(tr '\n' ' ' <<<"$out")"
    assert "[[ -f '$tgt_dir/copy1' && -f '$BDM_DB_DIR/test.db' ]]"

    # Defaults to yes
    bdm.main uninstall old <<<$'\n'
    assert_equals 0 $?
    assert "[[ ! -e '$tgt_dir/copy1' && ! -e '$BDM_DB_DIR/test.db' ]]"
} 1>&"$_OUT"

test_uninstall_by_tag() {
    local repo="$HOME/.config/bdm/test"
    mkdir -p "$repo/test2"
    echo 1 >|"$src_dir/file1" && echo 2 >|"$repo/test2/file2"
    cat >|"$src_dir/bootstrap.sh" <<EOF
#!/bin/bash
dotfile.tags() { T t-a; T t-b; }
dotfile.install() { C src=file1 tgt='$tgt_dir/copy1'; }
EOF
    cat >|"$repo/test2/bootstrap.sh" <<EOF
#!/bin/bash
dotfile.tags() { T t-b; }
dotfile.install() { C src=file2 tgt='$tgt_dir/copy2'; }
EOF
    bdm.main install -y -s test test2
    assert "[[ -f '$tgt_dir/copy1' && -f '$tgt_dir/copy2' ]]"

    # By tag (also with a name of the same dotfile: once), only installed ones
    bdm.main uninstall -y t-a test
    assert_equals 0 $?
    assert "[[ ! -e '$tgt_dir/copy1' && -f '$tgt_dir/copy2' ]]"
    bdm.main uninstall -y t:t-b
    assert "[[ ! -e '$tgt_dir/copy2' ]]"

    # Phony tags
    bdm.main install -y -s t:t-b
    bdm.main uninstall -y new
    assert "[[ -f '$tgt_dir/copy1' && -f '$tgt_dir/copy2' ]]"
    bdm.main uninstall -y old
    assert "[[ ! -e '$tgt_dir/copy1' && ! -e '$tgt_dir/copy2' ]]"
} 1>&"$_OUT"

# Dotfiles and tags named like phony tags can't be selected: warned
test_phony_tag_names() {
    local other="$HOME/.config/bdm/test2"
    mkdir -p "$other/old"
    cat >|"$other/old/bootstrap.sh" <<<$'#!/bin/bash\ndotfile.install() { :; }'
    cat >|"$src_dir/bootstrap.sh" <<<$'#!/bin/bash\ndotfile.tags() { T x new; }'

    local stderr=''
    stderr="$(bdm.main list 2>&1 >/dev/null)"
    stderr="$(tr -s ' \n' '  ' <<<"$stderr")"
    assert_matches ".*Dotfile '$other/old' can't be selected: 'old' is a phony tag.*" "$stderr"
    assert_matches ".*test: Tag 'new' can't be selected.*" "$stderr"
    assert_not_matches ".*Tag 'x'.*" "$stderr"
    rm -rf "${other:?}"
} 1>&"$_OUT"

test_duplicate_dotfiles() {
    local other="$HOME/.config/bdm/test2"
    mkdir -p "$other/test" "$other/a-b" "$other/a.b"
    local df=''
    for df in "$src_dir" "$other/test"; do
        echo "${df##*/bdm/}" >|"$df/file"
        cat >|"$df/bootstrap.sh" <<-EOF
		#!/bin/bash
		dotfile.install() { C src=file tgt="$tgt_dir/file"; }
		EOF
    done
    for df in "$other/a-b" "$other/a.b"; do
        cat >|"$df/bootstrap.sh" <<<$'#!/bin/bash\ndotfile.install() { :; }'
    done

    # Warned at startup, whatever the command
    local stderr=''
    stderr="$(bdm.main list a-b 2>&1 >/dev/null)"
    # Messages may span multiple lines
    stderr="$(tr -s ' \n' '  ' <<<"$stderr")"
    assert_matches ".*Duplicate dotfile 'test': using '.*/test/test', ignoring '.*/test2/test'.*" "$stderr"
    assert_matches ".*/test2/a[-.]b' and '.*/test2/a[-.]b' share the variable prefix 'CONF__a_b__'.*" "$stderr"

    # The first one (in repo order) is used
    bdm.main install test <<<$'Y\n'
    assert_equals 0 $?
    assert_equals "test/test" "$(cat "$tgt_dir/file")"

    # No warning without duplicates
    rm -rf "${other:?}"
    stderr="$(bdm.main list test 2>&1 >/dev/null)"
    assert_equals "" "$stderr"
} 1>&"$_OUT"

test_list_diff_cmd() {
    mkdir -p "$src_dir/dir"
    echo "1" >|"$src_dir/file1"
    echo "a" >|"$src_dir/dir/a"
    cat >|"$src_dir/bootstrap.sh" <<EOF
#!/bin/bash
dotfile.install() {
    C src=file1 tgt='$tgt_dir/copy1'
    C src=dir tgt='$tgt_dir/dir'
}
EOF
    bdm.main install -y test
    assert_equals 0 $?
    echo "2" >|"$tgt_dir/copy1"
    echo "b" >|"$tgt_dir/dir/a"

    # Default: plain diff (directories: diff -qr)
    local out=''
    out="$(bdm.main list -d test 2>&1)"
    assert_matches ".*> 2.*" "$out"
    assert_matches ".*Files .*/a and .*/a differ.*" "$out"

    # Set in bdmrc, also for directories
    __test.update_bdmrc <<EOF
CONF__bdm__diff_cmd='diff --color=always'
EOF
    out="$(bdm.main list -d test 2>&1)"
    assert_matches $'.*\033\\[[0-9;]*m> 2.*' "$out"
    assert_matches ".*Files .*/a and .*/a differ.*" "$out"

    # Overridden on the command line
    out="$(bdm.main list -d -dc 'diff -u' test 2>&1)"
    assert_matches ".*@@.*" "$out"
    assert_not_matches $'.*\033\\[[0-9;]*m> 2.*' "$out"

    # A missing diff command: warned once (only with -d), files still listed
    out="$(bdm.main list -d -dc 'nodiff -u' test 2>&1)"
    assert_equals 1 "$(grep -c "'nodiff' not found" <<<"$out")"
    assert_matches ".*copy1.*" "$out"
    out="$(bdm.main list -f -dc nodiff test 2>&1)"
    assert_not_matches ".*not found.*" "$out"
    unset CONF__bdm__diff_cmd

    # Output is buffered: on a terminal, diff's auto color becomes always
    local c=''
    for c in "diff --color" "diff -u --color=auto" "/bin/diff --color"; do
        utils.diff_color_always c
        assert_matches ".*--color=always.*" "$c"
    done
    for c in "diff --color=never" "delta --color" "diff -u"; do
        local orig="$c"
        utils.diff_color_always c
        assert_equals "$orig" "$c"
    done
} 1>&"$_OUT"

# filter= of a directory selects its entries, e.g. to ignore generated files
test_list_dir_filter() {
    mkdir -p "$src_dir/data/plug"
    echo "a" >|"$src_dir/data/plug/a.py"
    cat >|"$src_dir/bootstrap.sh" <<EOF
#!/bin/bash
dotfile.install() {
    L src=data tgt='$tgt_dir/data' filter='grep -v __pycache__'
    C src=data tgt='$tgt_dir/copy' filter='grep -v __pycache__'
}
EOF
    bdm.main install -y test
    assert_equals 0 $?
    local out='' strip='s/\x1b\[[0-9;]*m//g'

    # Generated files: ignored
    mkdir -p "$src_dir/data/plug/__pycache__" "$tgt_dir/copy/plug/__pycache__"
    echo x >|"$src_dir/data/plug/__pycache__/a.pyc"
    echo x >|"$tgt_dir/copy/plug/__pycache__/a.pyc"
    out="$(bdm.main list -nh -d test 2>&1 | sed "$strip")"
    assert_matches ".*\[✓✓\] L: data.*\[✓✓\] C: data.*" "$(tr '\n' ' ' <<<"$out")"
    assert_not_matches ".*Diff.*" "$out"

    # Other changes (hidden files too): listed, diffed without ignored ones
    echo h >|"$tgt_dir/copy/.hidden"
    out="$(bdm.main list -nh -f test 2>&1 | sed "$strip")"
    assert_matches ".*\[✓\*\] C: data.*" "$(tr '\n' ' ' <<<"$out")"
    rm -f -- "$tgt_dir/copy/.hidden"
    echo "b" >|"$src_dir/data/plug/a.py"
    out="$(bdm.main list -nh -d test 2>&1 | sed "$strip")"
    assert_matches ".*\[\*✓\] C: data.*" "$(tr '\n' ' ' <<<"$out")"
    assert_matches ".*Files cached/plug/a.py and new/plug/a.py differ.*" "$out"
    assert_not_matches ".*pycache.*" "$out"
    assert "[[ -z \"\$(find '$BDM_RUNTIME_DIR' -maxdepth 1 -name 'diff.*')\" ]]"
} 1>&"$_OUT"

test_list_group() {
    local repo="$HOME/.config/bdm/test"
    mkdir -p "$repo/test2" "$repo/test3"
    cat >|"$src_dir/bootstrap.sh" <<<$'#!/bin/bash\ndotfile.tags() { T t-b; T t-a; }\ndotfile.install() { :; }'
    echo "2" >|"$repo/test2/file2"
    cat >|"$repo/test2/bootstrap.sh" <<EOF
#!/bin/bash
dotfile.tags() { T t-b; }
dotfile.install() { C src=file2 tgt='$tgt_dir/copy2'; }
EOF
    cat >|"$repo/test3/bootstrap.sh" <<<$'#!/bin/bash\ndotfile.install() { :; }'
    bdm.main install -y test2
    assert_equals 0 $?

    # Tags sorted, untagged last, dotfiles listed under each of their tags
    local out='' expected=''
    out="$(bdm.main list -g -nh test test2 test3 2>&1 | sed 's/\x1b\[[0-9;]*m//g')"
    assert_equals 0 $?
    expected="$(grep -v '^  \[' <<<"$out")"
    assert_equals $'t-a:\nt-b:\n(no tags):' "$expected"
    assert_equals $'t-a:\n  [!!] test' "$(sed -n '1,2p' <<<"$out")"
    assert_matches $'t-b:\n  \[✓✓\] test2 *\n  \[!!\] test\n' "$(sed -n '3,5p' <<<"$out")"$'\n'
    assert_equals $'(no tags):\n  [!!] test3' "$(sed -n '6,7p' <<<"$out")"

    # Not grouped: each listed once
    out="$(bdm.main list test test2 test3 2>&1)"
    assert_equals 3 "$(grep -c '\]' <<<"$out")"

    # Not grouped: tags (if any) after the names, unless listed with -m
    out="$(bdm.main list -nh test test2 test3 2>&1 | sed 's/\x1b\[[0-9;]*m//g')"
    assert_matches '^\[!!\] test \(t-a, t-b\)$' "$(grep ' test ' <<<"$out")"
    assert_matches '^\[✓✓\] test2 \(t-b\) *$' "$(grep ' test2 ' <<<"$out")"
    assert_matches '^\[!!\] test3$' "$(grep ' test3' <<<"$out")"
    out="$(bdm.main list -nh -m test 2>&1)"
    assert_not_matches '.*\(t-b.*' "$out"
} 1>&"$_OUT"

test_list_legends() {
    echo "1" >|"$src_dir/file1"
    cat >|"$src_dir/bootstrap.sh" <<EOF
#!/bin/bash
dotfile.install() { C src=file1 tgt='$tgt_dir/copy1'; }
EOF
    bdm.main install -y test
    local out=''

    # Dotfile symbols explained before the list, file symbols after it
    out="$(bdm.main list -f test 2>&1 | sed 's/\x1b\[[0-9;]*m//g')"
    assert_matches '^ ┌── Dotfile ' "$(sed -n '1p' <<<"$out")"
    assert_matches '^ │┌─ Installation ' "$(sed -n '2p' <<<"$out")"
    assert_matches '^\[✓✓\] test.*' "$(sed -n '3p' <<<"$out")"
    assert_matches '^   │└─ Target ' "$(sed -n '5p' <<<"$out")"
    assert_matches '^   └── Source ' "$(sed -n '6p' <<<"$out")"
    assert_equals 6 "$(wc -l <<<"$out")"

    # No file symbols without files, none at all with -nh
    out="$(bdm.main list test 2>&1)"
    assert_equals 3 "$(wc -l <<<"$out")"
    out="$(bdm.main list -f -nh test 2>&1)"
    assert_equals 2 "$(wc -l <<<"$out")"
    out="$(bdm.main list --no-headers test 2>&1)"
    assert_equals 1 "$(wc -l <<<"$out")"

    # Grouped: aligned with the indented dotfiles
    out="$(bdm.main list -g test 2>&1 | sed 's/\x1b\[[0-9;]*m//g')"
    assert_matches '^   ┌── Dotfile ' "$(sed -n '1p' <<<"$out")"

    # The file symbols go right after the last listed file, before dotfiles
    # (listed later) that have no file
    local other="${src_dir%/*}/zzz"
    mkdir -p "$other"
    printf '%s\n' '#!/bin/bash' 'dotfile.tags() { T t1; }' >|"$other/bootstrap.sh"
    out="$(bdm.main list -m -f test zzz 2>&1 | sed 's/\x1b\[[0-9;]*m//g')"
    assert_equals "[✓✓] test
  [✓✓] C: file1 --> $tgt_dir/copy1
   │└─ Target (✓:unchanged, *:changed, ?:missing, ✗:to be removed)
   └── Source (✓:unchanged, *:changed, ?:missing, !:new)
[!!] zzz
  tags:
    t1" "$(sed -n '3,$p' <<<"$out" | sed 's/ *$//')"

    # Also when grouped (zzz's group comes after test's)
    printf '%s\n' '#!/bin/bash' 'dotfile.tags() { T a; }' \
        "dotfile.install() { C src=file1 tgt='$tgt_dir/copy1'; }" >|"$src_dir/bootstrap.sh"
    out="$(bdm.main list -g -f -nh test zzz 2>&1)"
    assert_equals 5 "$(wc -l <<<"$out")"
    out="$(bdm.main list -g -f test zzz 2>&1 | sed 's/\x1b\[[0-9;]*m//g')"
    assert_matches '^     └── Source ' "$(sed -n '7p' <<<"$out")"
    assert_matches '^t1:' "$(sed -n '8p' <<<"$out")"

    # No file listed at all: no file symbols
    out="$(bdm.main list -f zzz 2>&1 | sed 's/\x1b\[[0-9;]*m//g')"
    assert_not_matches '.*Source.*' "$out"
    rm -rf "$other"
} 1>&"$_OUT"

test_stale_lock() {
    local dead='' alive='' out=''
    sleep 0 &
    dead=$! && wait "$dead"
    sleep 30 &
    alive=$!

    # Held by a running bdm: refused
    echo "$alive" >|"$BDM_RUNTIME_LOCK"
    out="$( (bdm.__init_runtime) 2>&1)"
    assert_not_equals 0 $?
    assert_matches ".*PID=$alive.*is running.*" "$(tr '\n' ' ' <<<"$out")"
    assert_equals "$alive" "$(<"$BDM_RUNTIME_LOCK")"
    kill "$alive" && wait "$alive" 2>/dev/null

    # Left by a bdm that is gone: taken over
    echo "$dead" >|"$BDM_RUNTIME_LOCK"
    out="$(bdm.__init_runtime 2>&1 && echo "lock=$(<"$BDM_RUNTIME_LOCK")")"
    assert_equals 0 $?
    assert_matches ".*no longer running.*lock=$$.*" "$(tr '\n' ' ' <<<"$out")"
    echo "$$" >|"$BDM_RUNTIME_LOCK"
} 1>&"$_OUT"

test_rc_files_order() {
    # The user's files override the system's, later ones the earlier ones
    sudo tee /etc/bdmrc >/dev/null <<<$'CONF__t__a=etc\nCONF__t__b=etc\nCONF__t__c=etc'
    cat >|"$HOME/.bdmrc" <<<$'CONF__t__a=home'
    __test.update_bdmrc <<<$'CONF__t__a=xc\nCONF__t__b=xc'
    bdm.__read_rc_file '' true
    local ret=$?
    sudo rm -f /etc/bdmrc
    rm -f "$HOME/.bdmrc"
    assert_equals 0 "$ret"
    # shellcheck source=/dev/null
    assert_equals "home xc etc" "$(source "$BDM_RUNTIME_DIR/vars/t" &&
        echo "$CONF__t__a $CONF__t__b $CONF__t__c")"
} 1>&"$_OUT"

test_list_nothing() {
    # list dotfiles
    output="$(bdm.main list tag2 2>&1)"
    assert_equals 0 $?

    # No dotfile at all: nothing listed, only a warning about the tag
    assert_equals "WRN: 'tag2' matches no dotfile or tag, skipped." \
        "$(sed 's/\x1b\[[0-9;]*m//g' <<<"$output")"
} 1>&"$_OUT"

test_list_installed_file() {
    __init_test_dotfile

    # install dotfile
    bdm.main install --install-depends test <<<$'Y\n'
    assert_equals 0 $?

    # list dotfiles
    output="$(bdm.main list tag2)"
    assert_equals 0 $?

    # if nothing is installed, should output nothing
    assert_matches '.*test.*' "$output"

    # Dbs of dotfiles not asked for are not loaded
    # (the db cache reads a changed db once)
    echo 'echo LOADED >&2' >|"$BDM_DB_DIR/other.db"
    bdm.main list test >/dev/null 2>&1
    output="$(bdm.main list test 2>&1)"
    assert_equals 0 $?
    assert_not_matches '.*LOADED.*' "$output"
    rm -f -- "$BDM_DB_DIR/other.db"
} 1>&"$_OUT" 2>&1

# Repos are memoized, but one added later is still found, a removed one not
test_find_dotfile_dir_repos() {
    local r="$BDM_DOTFILE_ROOT" dir=''
    mkdir -p "$r/repo_a/x" "$r/repo_b/y" && touch "$r/repo_a/x/bootstrap.sh"
    utils.find_dotfile_dir x dir
    assert_equals "$r/repo_a/x" "$dir"
    touch "$r/repo_b/y/bootstrap.sh"
    utils.find_dotfile_dir y dir
    assert_equals "$r/repo_b/y" "$dir"
    mkdir -p "$r/repo_c/z" && touch "$r/repo_c/z/bootstrap.sh"
    utils.find_dotfile_dir z dir
    assert_equals "$r/repo_c/z" "$dir"
    rm -rf -- "${r:?}/repo_a"
    utils.find_dotfile_dir x dir
    assert_not_equals 0 $?
    utils.find_dotfile_dir y
    assert_equals 0 $?
} 1>&"$_OUT"

# utils.dirname behaves like dirname
test_utils_dirname() {
    local p='' r=''
    for p in "" a a/ a/b a/b/ /a /a/ / // /a/b /a//b "a b/c d" ../x . a//b//; do
        utils.dirname "$p" r
        assert_equals "$(dirname -- "$p")" "$r" "dirname of '$p'"
    done
} 1>&"$_OUT"

test_log_indent() {
    local out=''
    out="$(LOG_INDENT=3 log.inf one two 2>&1 | sed 's/\x1b\[[0-9;]*m//g')"
    assert_equals $'   INF: one\n       two' "$out"
    out="$(LOG_INDENT=x log.inf one 2>&1 | sed 's/\x1b\[[0-9;]*m//g')"
    assert_equals 'INF: one' "$out"
} 1>&"$_OUT"

test_list_files_new_files() {
    __init_test_dotfile

    # list dotfiles
    output="$(bdm.main list --files test)"
    assert_equals 0 $?

    # if nothing is installed, should output nothing
    assert_matches '.*test.*' "$output"
    assert_matches 'L.*file1.*link1' "$output"
    assert_matches 'C.*file2.*copy2' "$output"
    assert_matches 'T.*file3.*rend3' "$output"
} 1>&"$_OUT"

test_list_files_common_files() {
    __init_test_dotfile

    # install dotfile
    bdm.main install --install-depends test <<<$'Y\n'
    assert_equals 0 $?

    # list dotfiles
    output="$(bdm.main list --files test)"
    assert_equals 0 $?

    # if nothing is installed, should output nothing
    assert_matches '.*test.*' "$output"
    assert_matches '.*file1.*' "$output"
    assert_matches '.*file2.*' "$output"
    assert_matches '.*file3.*' "$output"
} 1>&"$_OUT" 2>&1

test_list_files_removed_files() {
    __init_test_dotfile

    # install dotfile
    bdm.main install --install-depends test <<<$'Y\n'
    assert_equals 0 $?

    # remove dotfile
    bdm.main uninstall test <<<$'Y\n'
    assert_equals 0 $?

    # list dotfiles
    output="$(bdm.main list --files test)"
    assert_equals 0 $?

    # if nothing is installed, should output nothing
    assert_matches '.*test.*' "$output"
    assert_matches '.*dir1.*' "$output"
    assert_matches '.*link1.*' "$output"
    assert_matches '.*copy2.*' "$output"
} 1>&"$_OUT" 2>&1

test_list_files_removed_source() {
    __init_test_dotfile

    # install dotfile
    bdm.main install --install-depends test <<<$'Y\n'
    assert_equals 0 $?

    # remove source
    sudo rm -rf "$src_dir"

    # list dotfiles
    output="$(bdm.main list --files test)"
    assert_equals 0 $?

    # if nothing is installed, should output nothing
    assert_matches '.*test.*' "$output"
    assert_matches '.*dir1.*' "$output"
    assert_matches '.*link1.*' "$output"
    assert_matches '.*copy2.*' "$output"
} 1>&"$_OUT" 2>&1

test_list_meta() {
    __init_test_dotfile

    # list dotfiles
    output="$(bdm.main list --meta test)"
    assert_equals 0 $?

    # if nothing is installed, should output nothing
    assert_matches '.*test.*' "$output"
    assert_matches 'tags:.*tag1.*tag2.*' "$output"
    assert_matches '.*cowsay.*' "$output"
    assert_matches '.*dep_check1.*' "$output"

    # Meta only: files need -f
    assert_not_matches '.*link1.*' "$output"
    output="$(bdm.main list --meta -f test)"
    assert_matches '.*link1.*' "$output"
    assert_matches '.*dep_func1.*' "$output"
    assert_matches 'vars:.*a.*b.*' "$output"
} 1>&"$_OUT" 2>&1

test_list_meta_installed() {
    __init_test_dotfile

    # install dotfile
    bdm.main install --install-depends test <<<$'Y\n'
    assert_equals 0 $?

    # list dotfiles
    output="$(bdm.main list --meta test)"
    assert_equals 0 $?

    # if nothing is installed, should output nothing
    assert_matches '.*test.*' "$output"
    assert_matches 'tags:.*tag1.*tag2.*' "$output"
    assert_matches '.*cowsay.*' "$output"
    assert_matches '.*dep_check1.*' "$output"
    assert_matches '.*dep_func1.*' "$output"
    assert_matches 'vars:.*a.*b.*' "$output"
} 1>&"$_OUT" 2>&1

test_list_meta_changed_vars() {
    __test.update_bdmrc <<EOF
CONF__test__a=a
CONF__test__b=b
EOF
    cat >|"$src_dir/bootstrap.sh" <<EOF
#!/bin/bash
dotfile.tags() {
    T {{HOME}} # native variable
    T {{a}}
    T {{b}}
}
dotfile.install() {
    L file1 "$tgt_dir"/link1
}
EOF
    # Install the file
    : >|"$src_dir/file1"
    bdm.main install --install-depends test <<<$'Y\n'
    assert_equals 0 $?

    # list meta
    local stdout=''
    stdout="$(bdm.main list --meta test)"
    assert_equals 0 $?
    assert_matches 'vars.*a.*b.*' "$stdout"

    # change variable (changed)
    __test.update_bdmrc <<EOF
CONF__test__a=a
CONF__test__b=cc
EOF

    # list meta
    local stdout=''
    stdout="$(bdm.main list --meta test)"
    assert_equals 0 $?
    assert_matches 'vars.*a.*b:.*cc.*was:.*b' "$stdout"

    # remove variable (missing)
    __test.update_bdmrc <<EOF
CONF__test__a=a
EOF
    # list meta
    local stdout=''
    stdout="$(bdm.main list --meta test)"
    assert_equals 0 $?
    assert_matches 'vars.*a.*b:.*Missing' "$stdout"
} 1>&"$_OUT"

test_list_dep_tree() {
    mkdir -p "$HOME/.config/bdm/test/test"{1,2,3}
    cat >|"$HOME/.config/bdm/test/test1/bootstrap.sh" <<EOF
#!/bin/bash
dotfile.deps() {
    D test2
    D test3
}
dotfile.install() { :; }
EOF
    cat >|"$HOME/.config/bdm/test/test2/bootstrap.sh" <<EOF
#!/bin/bash
dotfile.deps() {
    D test3
}
dotfile.install() { :; }
EOF
    cat >|"$HOME/.config/bdm/test/test3/bootstrap.sh" <<EOF
#!/bin/bash
dotfile.install() { :; }
EOF

    # list dotfiles
    output="$(bdm.main list --tree test1)"
    assert_equals 0 $?
    assert_matches 'tree:.*test1.*test2.*test3.*test3.*' "$output"
} 1>&"$_OUT"

test_init() {
    local root="$HOME/.config/bdm" machine_id='' out=''
    [[ ! -r /etc/machine-id ]] || machine_id="$(</etc/machine-id)"
    local profile="$root/.profile/bdmrc-$HOSTNAME${machine_id:+-$machine_id}"
    # An empty dotfile root (no repository, no bdmrc)
    rm -f "$root/bdmrc"
    rm -rf "${src_dir%/*}"

    # Other commands need a bdmrc: they point to init
    out="$( (bdm.main list) 2>&1)"
    assert_not_equals 0 $?
    assert_matches ".*Run \`bdm init\` to create one.*" "$out"

    out="$(bdm.main init 2>&1 | sed 's/\x1b\[[0-9;]*m//g')"
    assert_equals 0 $?
    assert "[[ -f '$root/bdmrc' && -f '$profile' ]]"
    assert "[[ -f '$root/.prelude/default.sh' ]]"
    assert "[[ -f '$root/dotfiles/example/bootstrap.sh' && -f '$root/dotfiles/example/hello.conf' ]]"
    assert_matches ".*Hello from $HOSTNAME!.*" "$(cat "$profile")"
    assert_equals 5 "$(grep -c "Created '" <<<"$out")"

    # Run again: nothing is overwritten
    echo "# mine" >>"$root/bdmrc"
    out="$(bdm.main init 2>&1 | sed 's/\x1b\[[0-9;]*m//g')"
    assert_equals 0 $?
    assert_equals 5 "$(grep -c "Kept '" <<<"$out")"
    assert_equals "# mine" "$(tail -n 1 "$root/bdmrc")"
    bdm.main init extra >/dev/null 2>&1
    assert_not_equals 0 $?

    # The example installs, with the greeting from the profile
    out="$(bdm.main install -y -s example 2>&1)"
    assert_equals 0 $?
    assert_equals "greeting=Hello from $HOSTNAME!" "$(tail -n 1 "$HOME/.config/bdm-example/hello.conf")"
    assert_matches ".*Installed: Hello from $HOSTNAME!.*" "$(tr '\n' ' ' <<<"$out")"

    # Its filter (a function from .prelude/) ignores changed comments
    local conf="$HOME/.config/bdm-example/hello.conf"
    sed -i 's/^# .*/# changed/' "$conf"
    out="$(bdm.main list -nh -f example 2>&1 | sed 's/\x1b\[[0-9;]*m//g')"
    assert_matches ".*\[✓✓\] T: hello.conf.*" "$(tr '\n' ' ' <<<"$out")"
    assert_not_matches ".*Filter.*failed.*" "$out"
    echo "color=never" >>"$conf"
    out="$(bdm.main list -nh -f example 2>&1 | sed 's/\x1b\[[0-9;]*m//g')"
    assert_matches ".*\[✓\*\] T: hello.conf.*" "$(tr '\n' ' ' <<<"$out")"
    bdm.main uninstall -y -f example >/dev/null
    assert "[[ ! -e '$HOME/.config/bdm-example' ]]"
} 1>&"$_OUT"

# Hooks run in a clean environment: the session's variables are imported by
# the prelude (from `bdm init`), not passed directly
test_hook_env() {
    cat >|"$src_dir/bootstrap.sh" <<EOF
#!/bin/bash
dotfile.install() { :; }
dotfile.post_install() {
    echo "display=\$DISPLAY xdg=\$XDG_TEST_DIR lang=\$LC_TEST" >|'$tgt_dir/env'
}
EOF
    local -x DISPLAY=':99' XDG_TEST_DIR='/x y' LC_TEST="it's"
    bdm.main install -y -s test >/dev/null 2>&1
    assert_equals "display= xdg= lang=" "$(cat "$tgt_dir/env")"

    mkdir -p "$HOME/.config/bdm/.prelude"
    cat "$BDM_LIBDIR/templates/init_prelude" >|"$HOME/.config/bdm/.prelude/env.sh"
    echo "utils.import_env 'LC_*'" >>"$HOME/.config/bdm/.prelude/env.sh"
    bdm.main install -y -s test >/dev/null 2>&1
    assert_equals "display=:99 xdg=/x y lang=it's" "$(cat "$tgt_dir/env")"
    rm -rf "$HOME/.config/bdm/.prelude"
} 1>&"$_OUT"

test_help() {
    local out=''
    out="$(bdm.main --help | sed 's/\x1b\[[0-9;]*m//g')"
    assert_equals 0 $?
    assert_matches ".*CMD1 = install \| uninstall \| list \| collect.*" "$out"
    assert_matches ".* new \[OPTIONS\] <name>.*" "$out"
    assert_matches ".* prune \[OPTIONS\]~.*" "$(tr '\n' '~' <<<"$out")"
    assert_matches ".*Copyright \(c\) 2021 Hu Sixu.*" "$out"
    # Fits in 80 columns
    assert_equals "" "$(awk 'length > 80' <<<"$out")"
} 1>&"$_OUT"

test_info() {
    __init_test_dotfile

    bdm.main install --install-depends test <<<$'Y\n'
    assert_equals 0 $?

    local stdout=''
    stdout="$(bdm.main info "$tgt_dir/dir1/link1")"
    assert_equals 0 $?
    assert_matches 'link1.*is owned by.*test.*' "$stdout"

    # Every file is reported, also after one that is not owned; fails if any
    # is not owned. Relative paths are shown absolute.
    stdout="$(cd "$tgt_dir" && bdm.main info nope dir1/./link1 /nope2)"
    assert_not_equals 0 $?
    stdout="$(sed 's/\x1b\[[0-9;]*m//g' <<<"$stdout")"
    assert_matches ".*'$tgt_dir/nope' is not owned.*" "$(tr '\n' ' ' <<<"$stdout")"
    assert_matches ".*'$tgt_dir/dir1/link1' is owned by 'test'.*" "$(tr '\n' ' ' <<<"$stdout")"
    assert_matches ".*'/nope2' is not owned.*" "$(tr '\n' ' ' <<<"$stdout")"

    # Details: status line (as list -f), and where the file comes from
    echo "changed" >>"$tgt_dir/dir1/copy2"
    stdout="$(bdm.main info "$tgt_dir/dir1/link1" "$tgt_dir/dir1/copy2" \
        "$tgt_dir/dir1/rend3" | sed 's/\x1b\[[0-9;]*m//g')"
    assert_equals "INF: File '$tgt_dir/dir1/link1' is owned by 'test'
    [✓✓] L: file1 --> $tgt_dir/dir1/link1
    Link to $src_dir/file1
INF: File '$tgt_dir/dir1/copy2' is owned by 'test'
    [✓*] C: file2 --> $tgt_dir/dir1/copy2
    Copy of $src_dir/file2
INF: File '$tgt_dir/dir1/rend3' is owned by 'test'
    [✓✓] T: file3 --> $tgt_dir/dir1/rend3
    Rendered from $src_dir/file3" "$stdout"

    # A file inside an installed dir; a target no longer in bootstrap.sh
    mkdir -p "$src_dir/d" && echo x >|"$src_dir/d/x"
    sed -i "/^dotfile.install/,/^}/ s|^}|    C src=d tgt='$tgt_dir/d'\n}|" "$src_dir/bootstrap.sh"
    bdm.main install -y -s -f test >/dev/null 2>&1 # (copy2 was changed)
    assert_equals 0 $?
    sed -i '/src="file2"/d' "$src_dir/bootstrap.sh"
    stdout="$(bdm.main info "$tgt_dir/d/x" "$tgt_dir/dir1/copy2" | sed 's/\x1b\[[0-9;]*m//g')"
    assert_equals "INF: File '$tgt_dir/d/x' is owned by 'test' (inside '$tgt_dir/d')
    [✓✓] C: d --> $tgt_dir/d
    Copy of $src_dir/d/x
INF: File '$tgt_dir/dir1/copy2' is owned by 'test'
    [?✗] F: file2 --> $tgt_dir/dir1/copy2 (no longer in bootstrap.sh, removed at the next install)
    Copy of $src_dir/file2" "$stdout"
} 1>&"$_OUT"

test_edit() {
    export EDITOR=echo

    # For non-managed file, edit that file directly
    : >|"$tgt_dir/normal-file"
    local stdout=''
    stdout=$(bdm.main edit "$tgt_dir/normal-file")
    assert_equals 0 $?
    assert_equals "$tgt_dir/normal-file" "$stdout"

    __init_test_dotfile

    # For dotfile name, edit bootstrap.sh
    stdout=$(bdm.main edit test)
    assert_equals 0 $?
    assert_equals "$src_dir/bootstrap.sh" "$stdout"

    # For managed file, edit source file
    bdm.main install --install-depends test <<<$'Y\n'

    stdout=$(bdm.main edit "$tgt_dir/dir1/link1")
    assert_equals 0 $?
    assert_equals "$src_dir/file1" "$stdout"

    stdout=$(bdm.main edit "$tgt_dir/dir1/copy2")
    assert_equals 0 $?
    assert_equals "$src_dir/file2" "$stdout"

    # Templates are compared with the target by default, others with -d.
    # $DIFF and $EDITOR may have arguments.
    local src="$src_dir/file3" tgt="$tgt_dir/dir1/rend3"
    stdout=$(DIFF='echo diff' bdm.main edit "$tgt")
    assert_equals 0 $?
    assert_equals "diff $src $tgt" "$stdout"
    src="$src_dir/file2" tgt="$tgt_dir/dir1/copy2"
    stdout=$(DIFF='echo diff' bdm.main edit -d -f "$tgt")
    assert_equals 0 $?
    assert_equals "diff $src $tgt" "$stdout"
    stdout=$(EDITOR='echo edit' bdm.main edit "$tgt")
    assert_equals "edit $src" "$stdout"

    # -dc overrides $DIFF and implies -d
    local flag=''
    for flag in -dc --diff-command; do
        stdout=$(DIFF='echo diff' bdm.main edit "$flag" 'echo mine' "$tgt")
        assert_equals 0 $?
        assert_equals "mine $src $tgt" "$stdout"
    done

    # 1 means that the files differ, others are errors
    bdm.main edit -dc false "$tgt"
    assert_equals 0 $?
    bdm.main edit -dc 'ls --invalid-option' "$tgt" 2>/dev/null
    assert_not_equals 0 $?

    # Edit the source only, if the tool is not found, for links (same file),
    # or if the target is removed
    stdout=$(bdm.main edit -dc nodiff "$tgt" 2>/dev/null)
    assert_equals 0 $?
    assert_equals "$src" "$stdout"
    stdout=$(bdm.main edit -dc 'echo diff' "$tgt_dir/dir1/link1")
    assert_equals "$src_dir/file1" "$stdout"
    rm "$tgt_dir/dir1/rend3"
    stdout=$(bdm.main edit -dc 'echo diff' "$tgt_dir/dir1/rend3")
    assert_equals "$src_dir/file3" "$stdout"

    # Say why the diff tool is not used, only if asked for
    local arg=''
    for arg in "$tgt_dir/normal-file" "$tgt_dir/dir1/link1" "$tgt_dir/dir1/rend3" test; do
        stdout=$(bdm.main edit -dc 'echo diff' "$arg" 2>&1)
        assert_matches ".*Not using the diff tool.*" "$stdout" "$arg"
    done
    stdout=$(bdm.main edit "$tgt_dir/dir1/link1" 2>&1)
    assert_equals "$src_dir/file1" "$stdout"

    # Invalid arguments
    stdout=$(bdm.main edit -n test)
    assert_equals "$src_dir/bootstrap.sh" "$stdout"
    local args=''
    for args in '-n nonexist' '-n test -f file' '--unknown test' 'a b' ''; do
        # shellcheck disable=SC2086
        stdout=$(bdm.main edit $args 2>/dev/null)
        assert_not_equals 0 $? "$args"
        assert_equals "" "$stdout" "$args"
    done
} 1>&"$_OUT"

test_collect_add() {
    __init_test_dotfile

    : >|"$tgt_dir/new-file"
    export EDITOR=echo

    local stdout=''
    stdout=$(bdm.main collect -a -n test "$tgt_dir/new-file")
    assert_equals 0 $?
    assert "[[ -f '$src_dir/new-file' ]]"
    assert "grep -q 'new-file' '$src_dir/bootstrap.sh'"
    assert_matches ".*$src_dir/bootstrap.sh.*" "$stdout"

    # An existing source file is not overwritten
    echo "changed" >|"$tgt_dir/new-file"
    bdm.main collect -a -n test "$tgt_dir/new-file" >/dev/null 2>&1
    assert_not_equals 0 $?
    assert_equals "" "$(cat "$src_dir/new-file")"

    # The dotfile must exist; -n is required with --add
    bdm.main collect -a -n nonexist "$tgt_dir/new-file" >/dev/null 2>&1
    assert_not_equals 0 $?
    assert_fail "[[ -d '${src_dir%/*}/nonexist' ]]"
    bdm.main collect -a "$tgt_dir/new-file" >/dev/null 2>&1
    assert_not_equals 0 $?

    # Nothing is added if any file can't be: missing, or a name clash
    : >|"$tgt_dir/f2"
    bdm.main collect -a -n test "$tgt_dir/f2" "$tgt_dir/missing" >/dev/null 2>&1
    assert_not_equals 0 $?
    mkdir -p "$tgt_dir/sub" && : >|"$tgt_dir/sub/f2"
    bdm.main collect -a -n test "$tgt_dir/f2" "$tgt_dir/sub/f2" >/dev/null 2>&1
    assert_not_equals 0 $?
    assert "[[ ! -e '$src_dir/f2' ]]"
    assert_fail "grep -q 'f2' '$src_dir/bootstrap.sh'"

    # A link is added by its own path (not resolved), with its content
    echo "linked" >|"$tgt_dir/real"
    ln -s "$tgt_dir/real" "$tgt_dir/rc"
    bdm.main collect -a -n test "$tgt_dir/./rc" >/dev/null
    assert_equals 0 $?
    assert "[[ -f '$src_dir/rc' && ! -L '$src_dir/rc' ]]"
    assert_equals "linked" "$(cat "$src_dir/rc")"
    assert "grep -qF \"tgt='$tgt_dir/rc'\" '$src_dir/bootstrap.sh'"
} 1>&"$_OUT"

# Added files' commands go to the end of dotfile.install(), with targets
# under $HOME written as {{HOME}}
test_collect_add_position() {
    export EDITOR=true
    mkdir -p "$HOME/.addtest"
    echo a >|"$HOME/.addtest/a" && echo b >|"$tgt_dir/b" && echo c >|"$tgt_dir/c"
    cat >|"$src_dir/bootstrap.sh" <<'EOF'
#!/bin/bash
dotfile.install() {
    : # L - Link
}

dotfile.post_install() { :; }
EOF
    bdm.main collect -a -n test "$HOME/.addtest/a" "$tgt_dir/b" >/dev/null
    assert_equals 0 $?
    bdm.main collect -a -n test "$tgt_dir/c" >/dev/null
    assert_equals 0 $?
    assert_equals "#!/bin/bash
dotfile.install() {
    : # L - Link
    # C src='a' tgt='{{HOME}}/.addtest/a'
    # C src='b' tgt='$tgt_dir/b'
    # C src='c' tgt='$tgt_dir/c'
}

dotfile.post_install() { :; }" "$(cat "$src_dir/bootstrap.sh")"

    # Uncommented, they install ({{HOME}} is rendered)
    sed -i 's/# C /C /' "$src_dir/bootstrap.sh"
    rm "$HOME/.addtest/a"
    bdm.main install -y -s test >/dev/null
    assert_equals 0 $?
    assert_equals a "$(cat "$HOME/.addtest/a")"
    bdm.main uninstall -y -f test >/dev/null
    rm -rf "$HOME/.addtest" "$src_dir/a" "$src_dir/b" "$src_dir/c"
    echo b >|"$tgt_dir/b" # (removed as a target; its dir stays: not bdm's)

    # No dotfile.install(): a new one is appended
    printf '%s\n' '#!/bin/bash' >|"$src_dir/bootstrap.sh"
    bdm.main collect -a -n test "$tgt_dir/b" >/dev/null
    assert_equals 0 $?
    assert_equals "#!/bin/bash

dotfile.install() {
    # C src='b' tgt='$tgt_dir/b'
}" "$(cat "$src_dir/bootstrap.sh")"
    rm -f "$src_dir/b"

    # A one-line dotfile.install(): added above it, with a warning
    printf '%s\n' '#!/bin/bash' 'dotfile.install() { :; }' >|"$src_dir/bootstrap.sh"
    local out=''
    out="$(bdm.main collect -a -n test "$tgt_dir/b" 2>&1)"
    assert_equals 0 $?
    assert_matches ".*not a multi-line function.*" "$out"
    assert_equals "#!/bin/bash
# C src='b' tgt='$tgt_dir/b'
dotfile.install() { :; }" "$(cat "$src_dir/bootstrap.sh")"
} 1>&"$_OUT"

# A changed copy is collected back to its source; templates are not
test_collect() {
    __init_test_dotfile
    bdm.main install --install-depends test <<<$'Y\n'
    assert_equals 0 $?

    # Nothing changed
    local out=''
    out="$(bdm.main collect -y test 2>&1)"
    assert_equals 0 $?
    assert_matches ".*Nothing to collect.*" "$out"

    echo "changed 2" >|"$tgt_dir/dir1/copy2"
    echo "changed 3" >|"$tgt_dir/dir1/rend3"
    echo "changed 1" >|"$src_dir/file1" # through the link

    # Declining (or not answering) the confirmation changes nothing
    bdm.main collect test <<<$'n\n' >/dev/null 2>&1
    assert_equals "test file 2" "$(cat "$src_dir/file2")"
    bdm.main collect test <<<$'\n' >/dev/null 2>&1
    assert_equals "test file 2" "$(cat "$src_dir/file2")"
    bdm.main collect test </dev/null >/dev/null 2>&1
    assert_equals "test file 2" "$(cat "$src_dir/file2")"

    # Nothing given: nothing is collected
    out="$(bdm.main collect -y 2>&1)"
    assert_equals 0 $?
    assert_matches ".*Nothing specified.*" "$out"
    assert_equals "test file 2" "$(cat "$src_dir/file2")"

    out="$(bdm.main collect test 2>&1 <<<$'y\n')"
    assert_equals 0 $?
    assert_equals "changed 2" "$(cat "$src_dir/file2")"
    assert_equals "test file 3 {{a}}" "$(cat "$src_dir/file3")"
    assert_matches ".*rend3.*template.*" "$out"
    assert_equals "changed 1" "$(cat "$src_dir/file1")"

    # Collected as if installed: nothing more to collect, update is a no-op
    out="$(bdm.main collect -y test 2>&1)"
    assert_matches ".*Nothing to collect.*" "$out"
    assert_not_matches ".*copy2.*" "$out"
    out="$(bdm.main list -f test 2>&1)"
    assert_matches ".*copy2.*" "$out"
    assert_not_matches $'.*\\*[^\n]*copy2.*' "$out"
} 1>&"$_OUT"

# Targets whose source also changed are not collected
test_collect_conflict() {
    __init_test_dotfile
    bdm.main install --install-depends test <<<$'Y\n'

    echo "changed tgt" >|"$tgt_dir/dir1/copy2"
    echo "changed src" >|"$src_dir/file2"
    local out=''
    out="$(bdm.main collect -y test 2>&1)"
    assert_equals 0 $?
    assert_matches ".*both.*copy2.*changed.*" "$out"
    assert_equals "changed src" "$(cat "$src_dir/file2")"
    assert_equals "changed tgt" "$(cat "$tgt_dir/dir1/copy2")"

    # A missing target is skipped
    rm -f "$tgt_dir/dir1/rend3"
    out="$(bdm.main collect -y test 2>&1)"
    assert_matches ".*rend3.*missing.*" "$out"
} 1>&"$_OUT"

test_collect_force() {
    __init_test_dotfile
    bdm.main install --install-depends test <<<$'Y\n'

    echo "changed tgt" >|"$tgt_dir/dir1/copy2"
    echo "changed src" >|"$src_dir/file2"
    local out=''
    # Forced ones are marked, and still need a confirmation
    out="$(bdm.main collect -f test <<<$'\n' 2>&1)"
    assert_equals 0 $?
    assert_matches ".*copy2.*file2.*forced.*" "$out"
    assert_equals "changed src" "$(cat "$src_dir/file2")"

    bdm.main collect -f -y test
    assert_equals 0 $?
    assert_equals "changed tgt" "$(cat "$src_dir/file2")"
    # In sync afterwards: nothing to collect, and installing changes nothing
    out="$(bdm.main collect -y test 2>&1)"
    assert_matches ".*Nothing to collect.*" "$out"
    bdm.main install -s -y test
    assert_equals 0 $?
    assert_equals "changed tgt" "$(cat "$tgt_dir/dir1/copy2")"
} 1>&"$_OUT"

# Installed files are collected alone (in the dotfile owning them); a dotfile
# name wins over a file of the same name, paths with a '/' are always files
test_collect_files() {
    mkdir -p "$src_dir/dir"
    echo "1" >|"$src_dir/file1"
    echo "2" >|"$src_dir/file2"
    echo "a" >|"$src_dir/dir/a"
    cat >|"$src_dir/bootstrap.sh" <<EOF
#!/bin/bash
dotfile.install() {
    C file1 '$tgt_dir'/copy1
    C file2 '$tgt_dir'/copy2
    C dir '$tgt_dir'/dir
    C file1 '$tgt_dir'/test
}
EOF
    bdm.main install test <<<$'Y\n'
    assert_equals 0 $?
    echo "new 1" >|"$tgt_dir/copy1"
    echo "new 2" >|"$tgt_dir/copy2"
    echo "new a" >|"$tgt_dir/dir/a"

    # Only copy1 (a relative path)
    (cd "$tgt_dir" && bdm.main collect -y copy1)
    assert_equals 0 $?
    assert_equals "new 1" "$(cat "$src_dir/file1")"
    assert_equals "2" "$(cat "$src_dir/file2")"
    assert_equals "a" "$(cat "$src_dir/dir/a")"

    # A file inside an installed dir collects that dir
    bdm.main collect -y "$tgt_dir/dir/a"
    assert_equals 0 $?
    assert_equals "new a" "$(cat "$src_dir/dir/a")"
    assert_equals "2" "$(cat "$src_dir/file2")"

    # In $tgt_dir, `test` is the dotfile (all of it), `./test` the file
    echo "new t" >|"$tgt_dir/test"
    local out=''
    out="$(cd "$tgt_dir" && bdm.main collect test <<<$'n\n' 2>&1)"
    assert_matches ".*copy2.*" "$out"
    out="$(cd "$tgt_dir" && bdm.main collect ./test <<<$'n\n' 2>&1)"
    assert_not_matches ".*copy2.*" "$out"
    assert_matches ".*$tgt_dir/test.*" "$out"

    # Anything else is skipped
    out="$(bdm.main collect -y "$tgt_dir/unmanaged" no-such-name 2>&1)"
    assert_equals 0 $?
    assert_matches ".*unmanaged.*neither.*no-such-name.*neither.*" "$out"
    assert_equals "2" "$(cat "$src_dir/file2")"
} 1>&"$_OUT"

# Directories are copied back as a whole
test_collect_dir() {
    mkdir -p "$src_dir/dir"
    echo "a" >|"$src_dir/dir/a"
    cat >|"$src_dir/bootstrap.sh" <<EOF
#!/bin/bash
dotfile.install() { C dir '$tgt_dir'/dir; }
EOF
    bdm.main install test <<<$'Y\n'
    assert_equals 0 $?

    echo "b" >|"$tgt_dir/dir/b"
    rm -f "$tgt_dir/dir/a"
    bdm.main collect -y test
    assert_equals 0 $?
    assert "[[ -f '$src_dir/dir/b' ]]"
    assert_fail "[[ -e '$src_dir/dir/a' ]]"
    assert_matches ".*Nothing to collect.*" "$(bdm.main collect -y test 2>&1)"
} 1>&"$_OUT"

# An encrypted source is re-encrypted
test_collect_encrypted() {
    __test.update_bdmrc <<EOF
CONF__bdm__openssl_keyfile="$tgt_dir/keyfile"
CONF__bdm__openssl_iters=1000
EOF
    echo "some password" >|"$tgt_dir/keyfile"
    echo "secret 1" >|"$src_dir/file1"
    echo "secret 2" >|"$src_dir/file2"
    bdm.encrypt "$src_dir/file1" "$src_dir/file2"
    rm -f "$src_dir/file1" "$src_dir/file2"
    cat >|"$src_dir/bootstrap.sh" <<EOF
#!/bin/bash
dotfile.install() {
    C file1 '$tgt_dir'/copy1
    C file2 '$tgt_dir'/copy2
}
EOF
    bdm.main install test <<<$'Y\n'
    assert_equals 0 $?

    # file1 keeps its decrypted plaintext, file2's is removed
    rm -f "$src_dir/file2"
    echo "new secret 1" >|"$tgt_dir/copy1"
    echo "new secret 2" >|"$tgt_dir/copy2"
    bdm.main collect -y test
    assert_equals 0 $?

    local dec=''
    dec="$(bdm.decrypt <<<"$(cat "$src_dir/file1.bdmenc")"$'\x04' 2>/dev/null)"
    assert_equals "new secret 1" "$dec"
    assert_equals "new secret 1" "$(cat "$src_dir/file1")"
    dec="$(bdm.decrypt <<<"$(cat "$src_dir/file2.bdmenc")"$'\x04' 2>/dev/null)"
    assert_equals "new secret 2" "$dec"
    assert_fail "[[ -e '$src_dir/file2' ]]"
    unset CONF__bdm__openssl_keyfile CONF__bdm__openssl_iters
} 1>&"$_OUT"

# Encrypted sources edited through links (plain text changed, '.bdmenc' not)
test_collect_encrypted_wrong_passwd() {
    __test.update_bdmrc <<EOF
CONF__bdm__openssl_keyfile="$tgt_dir/keyfile"
CONF__bdm__openssl_iters=1000
EOF
    echo "some password" >|"$tgt_dir/keyfile"
    echo "secret 1" >|"$src_dir/file1"
    bdm.encrypt "$src_dir/file1"
    cat >|"$src_dir/bootstrap.sh" <<EOF
#!/bin/bash
dotfile.install() { C file1 '$tgt_dir'/copy1; }
EOF
    bdm.main install -y test
    cp "$src_dir/file1.bdmenc" "$tgt_dir/enc.orig"

    # Not re-encrypted with a wrong password (the plaintext needs no
    # decryption to plan, so the password is checked before encrypting)
    echo "wrong password" >|"$tgt_dir/keyfile"
    echo "new secret 1" >|"$tgt_dir/copy1"
    local stderr=''
    stderr="$(bdm.main collect -y test 2>&1 >/dev/null)"
    assert_not_equals 0 $?
    assert_matches ".*Wrong password for '$src_dir/file1.bdmenc'.*" "$(tr '\n' ' ' <<<"$stderr")"
    assert_no_diff "$tgt_dir/enc.orig" "$src_dir/file1.bdmenc"
    assert_equals "secret 1" "$(cat "$src_dir/file1")"
    unset CONF__bdm__openssl_keyfile CONF__bdm__openssl_iters
} 1>&"$_OUT"

test_collect_encrypted_link() {
    __test.update_bdmrc <<EOF
CONF__bdm__openssl_keyfile="$tgt_dir/keyfile"
CONF__bdm__openssl_iters=1000
EOF
    echo "some password" >|"$tgt_dir/keyfile"
    echo "secret 1" >|"$src_dir/file1"
    echo "secret 2" >|"$src_dir/file2"
    bdm.encrypt "$src_dir/file1" "$src_dir/file2"
    rm -f "$src_dir/file1" "$src_dir/file2"
    cat >|"$src_dir/bootstrap.sh" <<EOF
#!/bin/bash
dotfile.install() {
    L file1 '$tgt_dir'/link1
    L file2 '$tgt_dir'/link2
}
EOF
    bdm.main install -y test
    assert_equals 0 $?
    __reencrypt() { # $1: file name, $2: new content of its '.bdmenc'
        mkdir -p "$tgt_dir/enc" && echo "$2" >|"$tgt_dir/enc/$1"
        bdm.encrypt "$tgt_dir/enc/$1" && mv -f "$tgt_dir/enc/$1.bdmenc" "$src_dir/"
    }
    __decrypted() { bdm.decrypt <<<"$(cat "$src_dir/$1.bdmenc")"$'\x04' 2>/dev/null; }

    # Edited through the link: install refuses, list and collect tell
    echo "edited 1" >|"$tgt_dir/link1"
    local out=''
    out="$(bdm.main install -y test 2>&1)"
    assert_not_equals 0 $?
    assert_matches ".*file1.*changed.*bdm collect.*" "$out"
    out="$(bdm.main list -f test 2>&1)"
    assert_matches ".*ENC:.*file1.bdmenc.*outdated.*" "$out"
    out="$(bdm.main collect test <<<$'y\n' 2>&1)"
    assert_equals 0 $?
    assert_matches ".*file1 --> .*file1.bdmenc.*" "$out"
    assert_equals "edited 1" "$(__decrypted file1)"
    out="$(bdm.main list -f test 2>&1)"
    assert_not_matches ".*ENC:.*" "$out"
    bdm.main install -y test
    assert_equals 0 $?
    assert_equals "edited 1" "$(cat "$tgt_dir/link1")"

    # Only the '.bdmenc' changed (e.g. pulled): nothing to collect, install
    # updates the plain text
    __reencrypt file2 "pulled 2"
    out="$(bdm.main collect -y test 2>&1)"
    assert_matches ".*Nothing to collect.*" "$out"
    bdm.main install -y test
    assert_equals 0 $?
    assert_equals "pulled 2" "$(cat "$tgt_dir/link2")"

    # Both changed: skipped unless forced
    echo "edited 2" >|"$tgt_dir/link2"
    __reencrypt file2 "pulled 2 again"
    out="$(bdm.main collect -y test 2>&1)"
    assert_matches ".*both.*file2.*file2.bdmenc.*changed.*" "$out"
    assert_equals "pulled 2 again" "$(__decrypted file2)"
    bdm.main collect -f -y test
    assert_equals 0 $?
    assert_equals "edited 2" "$(__decrypted file2)"
    bdm.main install -y test
    assert_equals 0 $?

    unset -f __reencrypt __decrypted
    unset CONF__bdm__openssl_keyfile CONF__bdm__openssl_iters
} 1>&"$_OUT"

test_prune() {
    __init_test_dotfile

    bdm.main install --install-depends test <<<$'Y\n'
    assert "[[ -f '$BDM_DB_DIR/test.db' ]]"
    assert "[[ -d '$BDM_PERSIST_DIR/test' ]]"

    # Regular prune should result in no-op
    bdm.main prune --yes
    assert_equals 0 $?
    assert "[[ -f '$BDM_DB_DIR/test.db' ]]"
    assert "[[ -d '$BDM_PERSIST_DIR/test' ]]"

    # Uninstall
    bdm.main uninstall test <<<$'Y\n'
    assert_fail "[[ -f '$BDM_DB_DIR/test.db' ]]"
    assert_fail "[[ -d '$BDM_PERSIST_DIR/test' ]]"

    # Manually delete source directory, add fake cache
    sudo rm -rf "$src_dir"
    mkdir -p "$BDM_PERSIST_DIR/test"
    : >|"$BDM_PERSIST_DIR/test/aaa"

    # Prune removes the cache left without a db, and stale db temp files
    : >|"$BDM_DB_DIR/test.db.tmp.123"
    local out=''
    out="$(bdm.main prune --yes 2>&1)"
    assert_equals 0 $?
    assert_fail "[[ -f '$BDM_DB_DIR/test.db' ]]"
    assert_fail "[[ -e '$BDM_PERSIST_DIR/test' ]]"
    assert_fail "[[ -e '$BDM_DB_DIR/test.db.tmp.123' ]]"
    assert_not_matches ".*tmp.*" "$out"
} 1>&"$_OUT"

test_prune_args() {
    # A db with no records left, of a dotfile that no longer exists
    echo '__db_ref=([meta]="([id]=meta)")' >|"$BDM_DB_DIR/gone.db"

    bdm.main prune gone 2>/dev/null
    assert_not_equals 0 $?
    bdm.main prune -x 2>/dev/null
    assert_not_equals 0 $?
    assert "[[ -f '$BDM_DB_DIR/gone.db' ]]"

    # Asks for each one, 'Y' accepted too
    bdm.main prune <<<$'n\n' >/dev/null
    assert "[[ -f '$BDM_DB_DIR/gone.db' ]]"
    bdm.main prune <<<$'Y\n' >/dev/null
    assert "[[ ! -e '$BDM_DB_DIR/gone.db' ]]"

    # Cache of an installed dotfile is kept, one without a db is asked for
    echo 1 >|"$src_dir/file1"
    cat >|"$src_dir/bootstrap.sh" <<EOF
#!/bin/bash
dotfile.install() { C src=file1 tgt='$tgt_dir/copy1'; }
EOF
    bdm.main install -y -s test
    mkdir -p "$BDM_PERSIST_DIR/other" && : >|"$BDM_PERSIST_DIR/other/x"
    bdm.main prune <<<$'n\n' >/dev/null
    assert "[[ -f '$BDM_PERSIST_DIR/other/x' ]]"
    bdm.main prune <<<$'y\n' >/dev/null
    assert "[[ ! -e '$BDM_PERSIST_DIR/other' && -d '$BDM_PERSIST_DIR/test' ]]"
    assert "[[ -f '$BDM_DB_DIR/test.db' ]]"
} 1>&"$_OUT"

test_list_unknown_option() {
    # Fails, without exiting the shell it runs in
    local out=''
    out="$(
        bdm.main list -x 2>&1
        echo "still here: $?"
    )"
    assert_matches '.*Option -x unrecognized.*still here: 1.*' "$(tr '\n' ' ' <<<"$out")"
} 1>&"$_OUT"

test_encrypt() {
    __test.update_bdmrc <<EOF
CONF__bdm__openssl_keyfile="$tgt_dir/keyfile"
CONF__bdm__openssl_iters=1000
EOF
    echo "some password" >|"$tgt_dir/keyfile"
    echo "Plaintext" >|"$tgt_dir/file1"
    bdm.encrypt "$tgt_dir/file1"
    assert "[[ -f '$tgt_dir/file1.bdmenc' ]]"

    export PASSWD="'some password"
    utils.decrypt_file "some password" "$tgt_dir/file1.bdmenc" "$tgt_dir/dec1"
    assert_no_diff "$tgt_dir/dec1" "$tgt_dir/file1"
} 1>&"$_OUT"

test_encrypt_confirm_passwd() {
    __test.update_bdmrc <<<'CONF__bdm__openssl_iters=1000'
    unset CONF__bdm__openssl_keyfile
    __BDM_PASSWD=''
    echo "Plaintext" >|"$tgt_dir/file1"

    # Typed password asked twice: mismatch refused, nothing encrypted
    bdm.encrypt "$tgt_dir/file1" <<<$'pass\npsas' 2>/dev/null
    assert_not_equals 0 $?
    assert "[[ ! -e '$tgt_dir/file1.bdmenc' ]]"

    bdm.encrypt "$tgt_dir/file1" <<<$'pass\npass' >/dev/null
    assert_equals 0 $?
    utils.decrypt_file pass "$tgt_dir/file1.bdmenc" "$tgt_dir/dec1"
    assert_no_diff "$tgt_dir/dec1" "$tgt_dir/file1"
    __BDM_PASSWD=''
    unset CONF__bdm__openssl_iters
} 1>&"$_OUT"

test_encrypt_decrypt() {
    __test.update_bdmrc <<EOF
CONF__bdm__openssl_keyfile="$tgt_dir/keyfile"
CONF__bdm__openssl_iters=1000
EOF
    echo "some password" >|"$tgt_dir/keyfile"
    echo "Plaintext" >|"$tgt_dir/file1"
    bdm.encrypt "$tgt_dir/file1"
    assert "[[ -f '$tgt_dir/file1.bdmenc' ]]"

    cp "$tgt_dir/file1.bdmenc" "$tgt_dir/file2.bdmenc"
    bdm.decrypt "$tgt_dir/file2.bdmenc"
    assert "[[ -f '$tgt_dir/file2' ]]"

    assert_no_diff "$tgt_dir/file1" "$tgt_dir/file2"

    # Decryption should work even if iters changed
    __test.update_bdmrc <<EOF
CONF__bdm__openssl_keyfile="$tgt_dir/keyfile"
CONF__bdm__openssl_iters=1000000
EOF
    cp "$tgt_dir/file1.bdmenc" "$tgt_dir/file3.bdmenc"
    bdm.decrypt "$tgt_dir/file3.bdmenc"
    assert "[[ -f '$tgt_dir/file3' ]]"
    assert_no_diff "$tgt_dir/file1" "$tgt_dir/file3"
} 1>&"$_OUT"

# A file that fails doesn't stop the others, and is reported in the status;
# a failed encryption keeps the existing .bdmenc
test_encrypt_decrypt_failures() {
    __test.update_bdmrc <<EOF
CONF__bdm__openssl_keyfile="$tgt_dir/keyfile"
CONF__bdm__openssl_iters=1000
EOF
    echo "some password" >|"$tgt_dir/keyfile"
    echo "one" >|"$tgt_dir/file1"
    echo "two" >|"$tgt_dir/file2"
    bdm.encrypt "$tgt_dir/file1"
    assert_equals 0 $?
    local old=''
    old="$(cat "$tgt_dir/file1.bdmenc")"

    # file1 unreadable: fails, file2 still encrypted
    chmod 000 "$tgt_dir/file1"
    bdm.encrypt "$tgt_dir/file1" "$tgt_dir/file2" <<<y 2>/dev/null
    assert_not_equals 0 $?
    chmod 644 "$tgt_dir/file1"
    assert_equals "$old" "$(cat "$tgt_dir/file1.bdmenc")"
    assert "[[ ! -e '$tgt_dir/file1.bdmenc.tmp' && -f '$tgt_dir/file2.bdmenc' ]]"

    # A corrupt .bdmenc fails, the other one is still decrypted
    echo "garbage" >|"$tgt_dir/bad.bdmenc"
    rm -f "$tgt_dir/file2"
    bdm.decrypt "$tgt_dir/bad.bdmenc" "$tgt_dir/file2.bdmenc" 2>/dev/null
    assert_not_equals 0 $?
    assert "[[ ! -e '$tgt_dir/bad' ]]"
    assert_equals "two" "$(cat "$tgt_dir/file2")"
} 1>&"$_OUT"

# Encrypt/decrypt stdin (no files): output is printed before returning
test_encrypt_decrypt_stdin() {
    __test.update_bdmrc <<EOF
CONF__bdm__openssl_keyfile="$tgt_dir/keyfile"
CONF__bdm__openssl_iters=1000
EOF
    echo "some password" >|"$tgt_dir/keyfile"

    local enc='' dec=''
    enc="$(bdm.encrypt 2>/dev/null < <(printf 'multi\nline secret\x04'))"
    assert_equals 0 $?
    assert_matches '^aT0xMDAw:.+$' "$enc"

    dec="$(bdm.decrypt 2>/dev/null < <(printf '%s\x04' "$enc"))"
    assert_equals 0 $?
    assert_equals $'multi\nline secret' "$dec"
    unset CONF__bdm__openssl_keyfile CONF__bdm__openssl_iters
} 1>&"$_OUT"

test_install_uninstall_decrypt() {
    __test.update_bdmrc <<EOF
CONF__bdm__openssl_keyfile="$src_dir/keyfile"
CONF__bdm__openssl_iters=1000
EOF
    echo "some password" >|"$src_dir/keyfile"
    echo "Plaintext" >|"$src_dir/file1"
    bdm.encrypt "$src_dir/file1"
    assert "[[ -f '$src_dir/file1.bdmenc' ]]"

    # Remove plaintext file
    rm -f "$src_dir/file1"
    assert_fail "[[ -f '$src_dir/file1' ]]"

    cat >|"$src_dir/bootstrap.sh" <<EOF
#!/bin/bash
dotfile.install() {
    L file1 '$tgt_dir'/link1
}
EOF

    # File correctly installed
    bdm.main install --install-depends test <<<$'Y\n'
    assert "[[ -L '$tgt_dir/link1' ]]"
    assert "[[ '$tgt_dir/link1' -ef '$src_dir/file1' ]]"

    # File correctly uninstalled, decrypted source also uninstalled
    bdm.main uninstall test <<<$'Y\n'
    assert_fail "[[ -f '$tgt_dir/link1' ]]"
    assert_fail "[[ -f '$src_dir/file1' ]]"

    # Install again
    bdm.main install --install-depends test <<<$'Y\n'
    assert "[[ -L '$tgt_dir/link1' ]]"
    assert "[[ '$tgt_dir/link1' -ef '$src_dir/file1' ]]"

    # change file1 content
    echo "meow meow" >|"$src_dir/file1"

    # File correctly uninstalled, decrypted source kept since changed
    bdm.main uninstall test <<<$'Y\n'
    assert_fail "[[ -f '$tgt_dir/link1' ]]"
    assert "[[ -f '$src_dir/file1' ]]"
    assert_no_diff <(echo "meow meow") "$src_dir/file1"
} 1>&"$_OUT"

test_decrypt_vars() {
    echo "some password" >|"$src_dir/keyfile"
    cat >|"$src_dir/file1" <<EOF
Secret: {{meow}}
EOF

    __test.update_bdmrc <<EOF
CONF__bdm__openssl_keyfile="$src_dir/keyfile"
# Encrypted "I'm a cat!" with key 'some password' with default iters
PRIV__test__meow='aT0xMDAwMDA=:U2FsdGVkX19EjE/BLknllvoLHLkqQXNaHcPua4sMoTU='
EOF

    cat >|"$src_dir/bootstrap.sh" <<EOF
#!/bin/bash
dotfile.install() { T file1 '$tgt_dir'/rend1; }
dotfile.post_install() { echo "\$meow"; }
EOF

    stdout="$(bdm.main install test <<<$'Y\n')"

    assert "[[ -f '$tgt_dir/rend1' ]]"
    assert_no_diff <(echo "Secret: I'm a cat!") "$tgt_dir/rend1"
    assert_matches ".*I'm a cat!.*" "$stdout"
} 1>&"$_OUT"

# A template whose source only exists encrypted: its vars are collected from
# the decrypted source when parsing the dotfile
test_install_encrypted_template() {
    local use_keyfile=''
    for use_keyfile in true false; do
        __test.update_bdmrc <<EOF
CONF__bdm__openssl_keyfile="$src_dir/keyfile"
CONF__bdm__openssl_iters=1000
EOF
        echo "some password" >|"$src_dir/keyfile"
        echo "Hello {{name}}" >|"$src_dir/file1"
        bdm.encrypt "$src_dir/file1"
        rm -f "$src_dir/file1"
        "$use_keyfile" || {
            rm -f "$src_dir/keyfile"
            unset CONF__bdm__openssl_keyfile CONF__bdm__openssl_iters
        }

        local rc="CONF__test__name=world"
        ! "$use_keyfile" ||
            rc+=$'\n'"CONF__bdm__openssl_keyfile=\"$src_dir/keyfile\""
        __test.update_bdmrc <<<"$rc"
        # A different target each round: bootstrap.sh changes, so the
        # dotfile is parsed again
        cat >|"$src_dir/bootstrap.sh" <<EOF
#!/bin/bash
dotfile.install() { T file1 '$tgt_dir'/rend_$use_keyfile; }
EOF

        # Without keyfile: asked once when parsing (before the confirmation)
        __BDM_PASSWD=''
        local stderr=''
        stderr="$(bdm.main install test 2>&1 >/dev/null <<<$'some password\nY\n')"
        assert_equals 0 $? "$stderr"
        assert_no_diff <(echo "Hello world") "$tgt_dir/rend_$use_keyfile"

        # Vars of the encrypted template are known (bdm.main cleaned the
        # runtime dir on return, re-create it to query the cache)
        __test.update_bdmrc <<<"$rc"
        local -a df_vars=()
        cache.dotfile_vars "$src_dir" df_vars
        assert_equals "name" "${df_vars[*]}"

        bdm.main uninstall -y test >/dev/null 2>&1
        rm -f "$src_dir/file1" "$src_dir/file1.bdmenc" "$src_dir/keyfile"
        unset CONF__bdm__openssl_keyfile CONF__bdm__openssl_iters
        __BDM_PASSWD=''
    done
} 1>&"$_OUT"

# Without a keyfile, the password is asked once per run, even though each
# dotfile is installed (and its vars and sources decrypted) in a subshell.
test_decrypt_passwd_once() {
    local src_dir2="${src_dir%/*}/test2"
    mkdir -p "$src_dir2"

    # Encrypt sources with a keyfile, then remove the keyfile from the config
    __test.update_bdmrc <<EOF
CONF__bdm__openssl_keyfile="$src_dir/keyfile"
CONF__bdm__openssl_iters=1000
EOF
    echo "some password" >|"$src_dir/keyfile"
    echo "Plaintext" >|"$src_dir/file1"
    echo "Plaintext 2" >|"$src_dir2/file1"
    bdm.encrypt "$src_dir/file1" "$src_dir2/file1"
    rm -f "$src_dir/file1" "$src_dir2/file1" "$src_dir/keyfile"
    unset CONF__bdm__openssl_keyfile CONF__bdm__openssl_iters
    echo "Secret: {{meow}}" >|"$src_dir/file2"

    __test.update_bdmrc <<EOF
# Encrypted "I'm a cat!" with key 'some password' with default iters
PRIV__test__meow='aT0xMDAwMDA=:U2FsdGVkX19EjE/BLknllvoLHLkqQXNaHcPua4sMoTU='
EOF
    cat >|"$src_dir/bootstrap.sh" <<EOF
#!/bin/bash
dotfile.install() {
    C file1 '$tgt_dir'/copy1
    T file2 '$tgt_dir'/rend2
}
EOF
    cat >|"$src_dir2/bootstrap.sh" <<EOF
#!/bin/bash
dotfile.install() { C file1 '$tgt_dir'/copy2; }
EOF

    # Asked when loading the dotfile cache (before the confirmation), then
    # reused when installing. Only one password on stdin.
    __BDM_PASSWD=''
    local stderr=''
    stderr="$(bdm.main install test test2 2>&1 >/dev/null <<<$'some password\nY\n')"
    assert_equals 0 $? "$stderr"
    assert_no_diff <(echo "Plaintext") "$tgt_dir/copy1"
    assert_no_diff <(echo "Plaintext 2") "$tgt_dir/copy2"
    assert_no_diff <(echo "Secret: I'm a cat!") "$tgt_dir/rend2"

    # Cache already loaded: asked by bdm.install before the first dotfile's
    # subshell, and reused by the second one
    __BDM_PASSWD=''
    rm -f "$src_dir/file1" "$src_dir2/file1"
    stderr="$(bdm.main install test test2 2>&1 >/dev/null <<<$'Y\nsome password\n')"
    assert_equals 0 $? "$stderr"
    assert_no_diff <(echo "Plaintext") "$tgt_dir/copy1"
    assert_no_diff <(echo "Plaintext 2") "$tgt_dir/copy2"
    __BDM_PASSWD=''
} 1>&"$_OUT"
