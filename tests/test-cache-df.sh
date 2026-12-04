#!/bin/bash
# shellcheck disable=SC2317
# shellcheck disable=SC2012

source prelude.sh

setup_suite() {
    mkdir -p "$BDM_DOTFILE_ROOT/test"
    mkdir -p "$HOME/.config"
}

teardown_suite() {
    rm -rf "${BDM_DOTFILE_ROOT:?}"
}

setup() {
    # Test bdmrc file
    __test.update_bdmrc <<<""

    # Test bootstrap file
    mkdir -p "$BDM_DOTFILE_ROOT/test/test1"
    cat >|"$BDM_DOTFILE_ROOT/test/test1/bootstrap.sh" <<EOF
dotfile.tags(){
    T tag1
    T tag2
}

dotfile.deps(){
    D vim
    E check=nvim
}

dotfile.install(){
    C src=a tgt=e uid=111 gid=222 perm=333 bak=100 filter='head -n 1'
    C src=b tgt=f cond=false
    L src=c tgt=g
    L src=d tgt=h
}
EOF

    mkdir -p "$BDM_DOTFILE_ROOT/test/test2"
    cat >|"$BDM_DOTFILE_ROOT/test/test2/bootstrap.sh" <<EOF
dotfile.tags(){
    T tag1
    T tag3
}

dotfile.deps(){
    :
}

dotfile.install(){
    :
}
EOF
}

teardown() {
    rm -rf "${BDM_DOTFILE_ROOT:?}/test"/*
    rm -rf "${BDM_RUNTIME_DIR:?}/vars"/*
}

test_find_df_by_tags() {
    local -a res=()
    cache.find_dotfiles_by_tags res 'tag2'
    assert_equals 1 "${#res[@]}"
    assert_equals 'test1' "${res[0]}"

    local -a res=()
    cache.find_dotfiles_by_tags res 'tag1'
    assert_equals 2 "${#res[@]}"
    assert_equals $'test1\ntest2' "$(printf '%s\n' "${res[@]}" | sort)"

    local -a res=()
    cache.find_dotfiles_by_tags res 'tag3'
    assert_equals 1 "${#res[@]}"
    assert_equals 'test2' "${res[0]}"
} 1>&"$_OUT"

test_find_df_by_tags_update_df() {
    local -a res=()
    cache.find_dotfiles_by_tags res 'tag3'
    assert_equals 1 "${#res[@]}"
    assert_equals 'test2' "${res[0]}"

    # Add a dotfile
    mkdir -p "$BDM_DOTFILE_ROOT/test/test3"
    cat >|"$BDM_DOTFILE_ROOT/test/test3/bootstrap.sh" <<EOF
dotfile.tags(){
   T tag3
}
EOF

    # The added dotfile should be loaded
    local -a res=()
    cache.find_dotfiles_by_tags res 'tag3'
    assert_equals 2 "${#res[@]}"
    assert_equals $'test2\ntest3' "$(printf '%s\n' "${res[@]}" | sort)"
} 1>&"$_OUT"

test_find_df_by_tags_update_bootstrap() {
    local -a res=()
    cache.find_dotfiles_by_tags res 'tag1'
    assert_equals 2 "${#res[@]}"
    assert_equals $'test1\ntest2' "$(printf '%s\n' "${res[@]}" | sort)"

    # Update bootstrap of test2
    cat >|"$BDM_DOTFILE_ROOT/test/test2/bootstrap.sh" <<EOF
dotfile.tags(){
    T tag2
    T tag3
}

dotfile.deps(){
    :
}

dotfile.install(){
    :
}
EOF

    # Test again
    local -a res=()
    cache.find_dotfiles_by_tags res 'tag1'
    assert_equals 1 "${#res[@]}"
    assert_equals 'test1' "$(printf '%s\n' "${res[@]}" | sort)"
} 1>&"$_OUT"

# Dotfile names that are suffixes of each other must not interfere
test_find_df_by_tags_name_suffix() {
    mkdir -p "$BDM_DOTFILE_ROOT/test/vim" "$BDM_DOTFILE_ROOT/test/nvim"
    printf 'dotfile.tags(){\n    T editor\n}\n' \
        >|"$BDM_DOTFILE_ROOT/test/nvim/bootstrap.sh"
    printf 'dotfile.tags(){\n    T editor\n}\n' \
        >|"$BDM_DOTFILE_ROOT/test/vim/bootstrap.sh"

    local -a res=()
    cache.find_dotfiles_by_tags res 'editor'
    assert_equals $'nvim\nvim' "$(printf '%s\n' "${res[@]}" | sort)"

    # Removing 'vim' from the tag must not affect 'nvim'
    printf 'dotfile.tags(){\n    T other\n}\n' \
        >|"$BDM_DOTFILE_ROOT/test/vim/bootstrap.sh"
    local -a res=()
    cache.find_dotfiles_by_tags res 'editor'
    assert_equals 'nvim' "$(printf '%s\n' "${res[@]}" | sort)"
} 1>&"$_OUT"

test_get_all_dotfiles() {
    # Test get all dotfiles
    local -a res=()
    cache.get_all_dotfiles res
    assert_equals 2 "${#res[@]}"
    assert_equals $'test1\ntest2' "$(printf '%s\n' "${res[@]}" | sort)"
} 1>&"$_OUT"

test_get_all_dotfiles_broken() {
    # A broken bootstrap.sh (sorted first) doesn't hide the others
    mkdir -p "$BDM_DOTFILE_ROOT/test/test0"
    echo 'dotfile.tags() { T tag0' >|"$BDM_DOTFILE_ROOT/test/test0/bootstrap.sh"
    local -a res=()
    local stderr=''
    stderr="$(cache.get_all_dotfiles res 2>&1 >/dev/null)"
    cache.get_all_dotfiles res 2>/dev/null
    assert_equals $'test1\ntest2' "$(printf '%s\n' "${res[@]}" | sort)"
    assert_matches '.*test0: skipped.*' "$(tr '\n' ' ' <<<"$stderr")"
    cache.find_dotfiles_by_tags res tag3 2>/dev/null
    assert_equals "test2" "${res[*]}"
} 1>&"$_OUT"

test_filter_valid_dotfiles() {
    # Add a dotfile
    mkdir -p "$BDM_DOTFILE_ROOT/test/test3"
    cat >|"$BDM_DOTFILE_ROOT/test/test3/bootstrap.sh" <<EOF
dotfile.tags(){
   T tag3
}
EOF

    # Find by name
    local -a res=()
    cache.filter_valid_dotfiles res test2
    assert_equals 1 "${#res[@]}"
    assert_equals 'test2' "$(printf '%s\n' "${res[@]}" | sort)"

    # Find by tag
    local -a res=()
    cache.filter_valid_dotfiles res tag3
    assert_equals 2 "${#res[@]}"
    assert_equals $'test2\ntest3' "$(printf '%s\n' "${res[@]}" | sort)"

    # Find by name and tag
    local -a res=()
    cache.filter_valid_dotfiles res test1 tag1
    assert_equals 2 "${#res[@]}"
    assert_equals $'test1\ntest2' "$(printf '%s\n' "${res[@]}" | sort)"

    # Find by 'all'
    local -a res=()
    cache.filter_valid_dotfiles res all
    assert_equals 3 "${#res[@]}"
    assert_equals $'test1\ntest2\ntest3' "$(printf '%s\n' "${res[@]}" | sort)"

    # Find by 't:all'
    local -a res=()
    cache.filter_valid_dotfiles res t:all
    assert_equals 3 "${#res[@]}"
    assert_equals $'test1\ntest2\ntest3' "$(printf '%s\n' "${res[@]}" | sort)"
} 1>&"$_OUT"

test_dotfile_hash() {
    local hash=''
    cache.dotfile_hash "$BDM_DOTFILE_ROOT/test/test1" hash
    assert_equals "$(utils.hash_file "$BDM_DOTFILE_ROOT/test/test1/bootstrap.sh")$(utils.hash_file /dev/null)" "$hash"
} 1>&"$_OUT"

test_dotfile_tags() {
    # Test1 tags
    local -a res=()
    cache.dotfile_tags "$BDM_DOTFILE_ROOT/test/test1" res
    assert_equals $'tag1\ntag2' "$(printf '%s\n' "${res[@]}" | sort)"

    # Test2 tags
    local -a res=()
    cache.dotfile_tags "$BDM_DOTFILE_ROOT/test/test2" res
    assert_equals $'tag1\ntag3' "$(printf '%s\n' "${res[@]}" | sort)"
} 1>&"$_OUT"

test_dotfile_invalid_tags() {

    mkdir -p "$BDM_DOTFILE_ROOT/test/test3"
    cat >|"$BDM_DOTFILE_ROOT/test/test3/bootstrap.sh" <<EOF
dotfile.tags(){
    T tag3
    T {{var1
}
dotfile.deps(){
    :
}
dotfile.install(){
    :
}
EOF

    local -a res=()
    exec 3<> <(:)
    cache.dotfile_tags "$BDM_DOTFILE_ROOT/test/test3" res 2>&3
    assert_not_equals 0 $?
    for _ in {1..6}; do read -r -t1 -u3 stderr; done
    exec 3>&-
    assert_matches '.*Error parsing command.*' "$stderr"
} 1>&"$_OUT"

# shellcheck disable=SC2031
test_dotfile_deps() {
    # Test1 deps
    local -a res=()
    cache.dotfile_deps "$BDM_DOTFILE_ROOT/test/test1" res
    assert_equals 2 "${#res[@]}"

    local -A dep="${res[0]}"
    assert_equals 'D' "${dep[cmd]}"
    assert_equals 'vim' "${dep[check]}"

    local -A dep="${res[1]}"
    assert_equals 'E' "${dep[cmd]}"
    assert_equals 'nvim' "${dep[check]}"
    assert_equals 'sys' "${dep[method]}"
    assert_equals 'nvim' "${dep[install]}"
} 1>&"$_OUT"

test_dotfile_invalid_deps() {
    mkdir -p "$BDM_DOTFILE_ROOT/test/test3"
    cat >|"$BDM_DOTFILE_ROOT/test/test3/bootstrap.sh" <<EOF
dotfile.deps(){
    X xxx
}
EOF

    # test invalid deps
    local -a res=()
    exec 3<> <(:)
    cache.dotfile_deps "$BDM_DOTFILE_ROOT/test/test3" res 2>&3
    assert_not_equals 0 $?
    read -r -t1 -u3 stderr
    exec 3>&-
    assert_matches '.*Unknown command.*' "$stderr"

    mkdir -p "$BDM_DOTFILE_ROOT/test/test3"
    cat >|"$BDM_DOTFILE_ROOT/test/test3/bootstrap.sh" <<EOF
dotfile.deps(){
    D {{invalid
}
EOF

    # test invalid deps
    local -a res=()
    exec 3<> <(:)
    cache.dotfile_deps "$BDM_DOTFILE_ROOT/test/test3" res 2>&3
    assert_not_equals 0 $?
    for _ in {1..6}; do read -r -t1 -u3 stderr; done
    exec 3>&-
    assert_matches '.*Error parsing command.*' "$stderr"
} 1>&"$_OUT"

test_dotfile_install_cmds() {
    local -a res=()
    cache.dotfile_install_cmds "$BDM_DOTFILE_ROOT/test/test1" res
    assert_equals 3 "${#res[@]}"

    local -A cmd="${res[0]}"
    assert_equals 'C' "${cmd[cmd]}"
    assert_equals 'a' "${cmd[src]}"
    assert_equals 'e' "${cmd[tgt]}"
    assert_equals '111' "${cmd[uid]}"
    assert_equals '222' "${cmd[gid]}"
    assert_equals '333' "${cmd[perm]}"
    assert_equals '100' "${cmd[bak]}"
    assert_equals 'head -n 1' "${cmd[filter]}"
} 1>&"$_OUT"

test_dotfile_invalid_install_cmds() {
    mkdir -p "$BDM_DOTFILE_ROOT/test/test3"
    cat >|"$BDM_DOTFILE_ROOT/test/test3/bootstrap.sh" <<EOF
dotfile.install(){
    C src=def tgt={{var5}}
    T src=abc tgt=def uid={{var3 gid={{var2}}
}
EOF

    # Test dotfile vars
    local -a res=()
    exec 3<> <(:)
    cache.dotfile_install_cmds "$BDM_DOTFILE_ROOT/test/test3" res 2>&3
    assert_not_equals 0 $?
    for _ in {1..2}; do read -r -t1 -u3 stderr; done
    exec 3>&-
    assert_matches '.*Target not specified.*' "$stderr"
} 1>&"$_OUT"

test_dotfile_vars() {
    # Add a dotfile
    cat >|"$HOME/.config/bdmrc" <<EOF
    CONF__test3__var1=abc
    CONF__test3__var2=def
    CONF__test3__var3=jkl
    CONF__test3__var4=mno
    CONF__test3__var5=pqr
    CONF__test3__var6=stu
EOF
    bdm.__read_rc_file '' true

    mkdir -p "$BDM_DOTFILE_ROOT/test/test3"
    cat >|"$BDM_DOTFILE_ROOT/test/test3/bootstrap.sh" <<EOF
dotfile.tags(){
    T tag3
    T {{var1}} {{var3}}
    T {{var2}} cond=false
    T {{var4}}
}
dotfile.deps(){
    D vim
    E check=nvim install={{var4}}
    V {{var4}}
    N {{var5}}
}
dotfile.install(){
    C src=def tgt={{var5}}
    T src=abc tgt=def uid={{var3}} gid={{var2}}
}
EOF
    cat >|"$BDM_DOTFILE_ROOT/test/test3/abc" <<EOF
# some random template
some{{var99}}random{{var6}}string{{var3}}and a cat.
EOF

    # Test dotfile vars
    local -a res=()
    cache.dotfile_vars "$BDM_DOTFILE_ROOT/test/test3" res
    assert_equals $'var1\nvar2\nvar3\nvar4\nvar5\nvar6\nvar99' "$(printf '%s\n' "${res[@]}" | sort)"
} 1>&"$_OUT"

test_dotfile_invalid_vars() {
    # Add a dotfile
    bdm.__read_rc_file '' true
    cat >|"$HOME/.config/bdmrc" <<EOF
    CONF__test3__var2=999
    CONF__test3__var3=asd
    CONF__test3__var5=fgh
EOF
    bdm.__read_rc_file '' true

    mkdir -p "$BDM_DOTFILE_ROOT/test/test3"
    cat >|"$BDM_DOTFILE_ROOT/test/test3/bootstrap.sh" <<EOF
dotfile.install(){
    C src=def tgt={{var5}}
    T src=abc tgt=def uid={{var3}} gid={{var2}}
}
EOF

    cat >|"$BDM_DOTFILE_ROOT/test/test3/abc" <<EOF
# some random template
some {{errors
EOF

    # Test dotfile vars
    local -a res=()
    exec 3<> <(:)
    cache.dotfile_vars "$BDM_DOTFILE_ROOT/test/test3" res 2>&3
    assert_not_equals 0 $?
    for _ in {1..6}; do read -r -t1 -u3 stderr; done
    exec 3>&-
    assert_matches '.*Error collecting vars.*' "$stderr"
} 1>&"$_OUT"
