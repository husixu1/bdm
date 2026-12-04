#!/bin/bash
# shellcheck disable=SC2317
# shellcheck disable=SC2012

source prelude.sh

setup_suite() {
    :
}
teardown_suite() {
    :
}

setup() {
    __test.update_bdmrc <<'EOF'
    CONF__test__var1=abc
    CONF__test__var2='$(cat)'
    CONF__test__cond1=true
    CONF__test__cond0=false
EOF
}

teardown() {
    __test.update_bdmrc <<<""
}

# shellcheck disable=SC2016 disable=SC2154
test_decrypt_vars_strip_prefix() {
    mkdir -p "$HOME/.config/bdm" && echo "password" >|"$HOME/.config/bdm/keyfile"

    __test.update_bdmrc <<'EOF'
    CONF__bdm__openssl_keyfile="$HOME/.config/bdm/keyfile"
    CONF__aa_bb_cc__var1=abc
    CONF__aa_bb_cc__var2=123
    CONF__aa_bb_cc__var3='$(cat)'
    PRIV__aa_bb_cc__var4='aT0xMDAwMDA=:U2FsdGVkX199WvCpkzcNQZYasY4TIjYkqHi++TYUCwU='
EOF
    bootstrap.decrypt_vars_strip_prefix "aa-bb.cc"
    assert_equals 0 $?

    local dvar_file="$BDM_RUNTIME_DIR/dvar/aa_bb_cc"
    assert "[[ -f '$dvar_file' ]]"

    ( # shellcheck source=/dev/null
        source "$dvar_file"
        assert_equals 'abc' "$var1"
        assert_equals '123' "$var2"
        assert_equals '$(cat)' "$var3"
        assert_equals 'secret' "$var4"
    )
    rm -f "$HOME/.config/bdm/keyfile"
} 1>&"$_OUT"

# The password is typed once per run, not once per dotfile
# shellcheck disable=SC2016 disable=SC2154
test_decrypt_vars_passwd_once() {
    # Both encrypted "secret" with password 'password'
    __test.update_bdmrc <<'EOF'
    PRIV__aa_bb_cc__var4='aT0xMDAwMDA=:U2FsdGVkX199WvCpkzcNQZYasY4TIjYkqHi++TYUCwU='
    PRIV__dd__var5='aT0xMDAwMDA=:U2FsdGVkX199WvCpkzcNQZYasY4TIjYkqHi++TYUCwU='
EOF
    __BDM_PASSWD=''
    bootstrap.remove_decrypt_vars "aa-bb.cc"
    bootstrap.remove_decrypt_vars "dd"

    # Only one password on stdin: the second dotfile must not ask again
    local stderr=''
    stderr="$({ bootstrap.decrypt_vars_strip_prefix "aa-bb.cc" &&
        bootstrap.decrypt_vars_strip_prefix "dd"; } <<<"password" 2>&1 >/dev/null)"
    assert_equals 0 $?

    ( # shellcheck source=/dev/null
        source "$BDM_RUNTIME_DIR/dvar/aa_bb_cc"
        source "$BDM_RUNTIME_DIR/dvar/dd"
        assert_equals 'secret' "$var4"
        assert_equals 'secret' "$var5"
    )
    bootstrap.remove_decrypt_vars "aa-bb.cc"
    bootstrap.remove_decrypt_vars "dd"
    __BDM_PASSWD=''
} 1>&"$_OUT"

# R1: decrypted vars must be complete as soon as the function returns
# shellcheck disable=SC2154
test_decrypt_vars_complete_on_return() {
    mkdir -p "$HOME/.config/bdm" && echo "password" >|"$HOME/.config/bdm/keyfile"
    __test.update_bdmrc <<'EOF'
    CONF__bdm__openssl_keyfile="$HOME/.config/bdm/keyfile"
    PRIV__aa_bb_cc__var4='aT0xMDAwMDA=:U2FsdGVkX199WvCpkzcNQZYasY4TIjYkqHi++TYUCwU='
    PRIV__aa_bb_cc__passwd='aT0xMDAwMDA=:U2FsdGVkX199WvCpkzcNQZYasY4TIjYkqHi++TYUCwU='
EOF
    local i=0 dvar_file="$BDM_RUNTIME_DIR/dvar/aa_bb_cc"
    for ((i = 0; i < 10; ++i)); do
        bootstrap.remove_decrypt_vars "aa-bb.cc"
        bootstrap.decrypt_vars_strip_prefix "aa-bb.cc"
        assert_equals 0 $?
        ( # shellcheck source=/dev/null
            source "$dvar_file"
            assert_equals 'secret' "$var4"
            # A var named like a helper variable of the decryption loop
            assert_equals 'secret' "$passwd"
        )
    done
    bootstrap.remove_decrypt_vars "aa-bb.cc"
    rm -f "$HOME/.config/bdm/keyfile"
    unset CONF__bdm__openssl_keyfile
} 1>&"$_OUT"

test_collect_command_vars() {
    # Regular vars
    local -a res=()
    bootstrap.collect_cmd_vars test 'C src={{var1}} dst={{var2}}' res
    assert_equals 'var1 var2' "${res[*]}"

    # Non-existing vars
    local -a res=()
    bootstrap.collect_cmd_vars test 'C src={{var3}} dst={{var4}}' res
    assert_equals 'var3 var4' "${res[*]}"
} 1>&"$_OUT"

test_collect_command_vars_invalid() {
    local -a res=()
    local stderr=''
    exec 3<> <(:)
    # Invalid command vars
    bootstrap.collect_cmd_vars test 'X src={{var1 dst={{var2}}' res 2>&3
    assert_not_equals 0 $?
    for i in {1..11}; do read -r -t1 -u3 stderr; done
    exec 3>&-
    assert_matches '.*Error collecting vars.*' "$stderr"
} 1>&"$_OUT"

test_parse_install() {
    local -a res=()
    __process() { res=("$@"); }

    # Regular copy (abbreviated)
    bootstrap.parse_install test 'C abc def' __process
    assert_equals 0 $?
    assert_equals "C abc def $(id -u) $(id -g)  0 " "${res[*]}"

    # Regular copy
    bootstrap.parse_install test 'C src=abc tgt=def' __process
    assert_equals 0 $?
    assert_equals "C abc def $(id -u) $(id -g)  0 " "${res[*]}"

    # Random order
    bootstrap.parse_install test 'C tgt=def src=abc' __process
    assert_equals 0 $?
    assert_equals "C abc def $(id -u) $(id -g)  0 " "${res[*]}"

    # Link
    bootstrap.parse_install test 'L tgt=def src=abc' __process
    assert_equals 0 $?
    assert_equals "L abc def $(id -u) $(id -g)  0 " "${res[*]}"

    # Template
    bootstrap.parse_install test 'T tgt=def src=abc' __process
    assert_equals 0 $?
    assert_equals "T abc def $(id -u) $(id -g)  0 " "${res[*]}"

    # Args
    bootstrap.parse_install test 'C src=abc tgt=def uid=123 gid=123 perm=777 bak=2 filter=cat' __process
    assert_equals 0 $?
    assert_equals "C abc def 123 123 777 2 cat" "${res[*]}"

    # False condition
    local -a res=()
    bootstrap.parse_install test 'C src=abc tgt=def uid=123 gid=123 perm=555 bak=3 cond=false' __process
    assert_equals 0 $?
    assert_equals "" "${res[*]}"
} 1>&"$_OUT"

# shellcheck disable=SC2016
test_parse_install_with_vars() {
    local -a res=()
    __process() { res=("$@"); }

    # Regular copy (abbreviated)
    bootstrap.parse_install test 'C {{var1}} def' __process
    assert_equals 0 $?
    assert_equals "C abc def $(id -u) $(id -g)  0 " "${res[*]}"

    # Regular copy
    bootstrap.parse_install test 'C src={{var1}} tgt=def' __process
    assert_equals 0 $?
    assert_equals "C abc def $(id -u) $(id -g)  0 " "${res[*]}"

    # Regular copy with condition
    bootstrap.parse_install test 'C src={{var1}} tgt={{var1}} cond={{cond1}} filter={{var1}}' __process
    assert_equals 0 $?
    assert_equals "C abc abc $(id -u) $(id -g)  0 abc" "${res[*]}"

    # Regular copy with condition
    local -a res=()
    bootstrap.parse_install test 'C src={{var1}} tgt={{var1}} cond={{cond2}}' __process
    assert_equals 0 $?
    assert_equals "" "${res[*]}"

    # Non-vars
    bootstrap.parse_install test 'C src=${abc} tgt=$(def)' __process
    assert_equals 0 $?
    assert_equals 'C ${abc} $(def) '"$(id -u) $(id -g)  0 " "${res[*]}"

    # Non-vars with spaces
    bootstrap.parse_install test 'C src="${abc} def" tgt="$(def) ghi"' __process
    assert_equals 0 $?
    assert_equals 'C ${abc} def $(def) ghi '"$(id -u) $(id -g)  0 " "${res[*]}"

    # Escaped non-vars
    bootstrap.parse_install test 'C src="\${abc}" tgt=\$(def)' __process
    assert_equals 0 $?
    assert_equals 'C \${abc} \$(def) '"$(id -u) $(id -g)  0 " "${res[*]}"

    # Obscure vars
    bootstrap.parse_install test 'C src={{var1}} tgt={{var2}}' __process
    assert_equals 0 $?
    assert_equals 'C abc $(cat) '"$(id -u) $(id -g)  0 " "${res[*]}"

    # Obscure vars with quoted brackets
    bootstrap.parse_install test 'C src={{quote:"{{"}}var1 tgt={{var2}}' __process
    assert_equals 0 $?
    assert_equals 'C {{var1 $(cat) '"$(id -u) $(id -g)  0 " "${res[*]}"
} 1>&"$_OUT"

test_parse_install_invalid() {
    local stderr=''

    # Invalid command
    exec 3<> <(:)
    bootstrap.parse_install test 'X def abc ghi' __process 2>&3
    assert_not_equals 0 $?
    read -r -t1 -u3 stderr
    exec 3>&-
    assert_matches '.*Unknown command.*' "$stderr"

    # Invalid command
    exec 3<> <(:)
    bootstrap.parse_install test 'X tgt=def src=abc' __process 2>&3
    assert_not_equals 0 $?
    read -r -t1 -u3 stderr
    exec 3>&-
    assert_matches '.*Unknown command.*' "$stderr"

    # Missing src
    exec 3<> <(:)
    bootstrap.parse_install test 'C tgt=def' __process 2>&3
    assert_not_equals 0 $?
    read -r -t1 -u3 stderr
    read -r -t1 -u3 stderr
    exec 3>&-
    assert_matches '.*Source not specified.*' "$stderr"

    # Missing tgt
    exec 3<> <(:)
    bootstrap.parse_install test 'C src=abc' __process 2>&3
    assert_not_equals 0 $?
    read -r -t1 -u3 stderr
    read -r -t1 -u3 stderr
    exec 3>&-
    assert_matches '.*Target not specified.*' "$stderr"

    # Link doesn't supporrt permisuion
    exec 3<> <(:)
    bootstrap.parse_install test 'L tgt=def src=abc perm=777' __process 2>&3
    assert_not_equals 0 $?
    read -r -t1 -u3 stderr
    read -r -t1 -u3 stderr
    exec 3>&-
    assert_matches ".*Link doesn't accept.*" "$stderr"
} 1>&"$_OUT"

test_parse_install_invalid_vars() {
    local stderr=''

    # Invalid variables
    exec 3<> <(:)
    bootstrap.parse_install test 'C src={{abc tgt=def perm=777' __process 2>&3
    assert_not_equals 0 $?
    for i in {1..11}; do read -r -t1 -u3 stderr; done
    exec 3>&-
    assert_matches ".*Error parsing command.*" "$stderr"
} 1>&"$_OUT"

test_parse_tags() {
    local -a res=()
    __process() { res=("$@"); }

    # Regular tag
    bootstrap.parse_tag test 'T tag1' __process
    assert_equals 0 $?
    assert_equals "T tag1" "${res[*]}"

    # Regular tags
    bootstrap.parse_tag test 'T a    b  c' __process
    assert_equals 0 $?
    assert_equals "T a b c" "${res[*]}"

    # Regular tags with spaces
    bootstrap.parse_tag test 'T "a    b  c"' __process
    assert_equals 0 $?
    assert_equals "T a    b  c" "${res[*]}"

    # Regular tag with vars
    bootstrap.parse_tag test 'T {{var1}}' __process
    assert_equals 0 $?
    assert_equals "T abc" "${res[*]}"
} 1>&"$_OUT"

test_parse_tags_invalid() {
    local stderr=''
    exec 3<> <(:)
    # Invalid command
    bootstrap.parse_tag test 'X tag' __process 2>&3
    assert_not_equals 0 $?
    read -r -t1 -u3 stderr
    exec 3>&-
    assert_matches '.*Unknown command.*' "$stderr"
}

test_parse_deps() {
    local -a res=()
    __process() { res=("$@"); }

    # Regular dep
    bootstrap.parse_dep test 'D dep1' __process
    assert_equals 0 $?
    assert_equals "D dep1  " "${res[*]}"

    # Regular dep with named args
    bootstrap.parse_dep test 'D check=dep1' __process
    assert_equals 0 $?
    assert_equals "D dep1  " "${res[*]}"

    # Executables
    bootstrap.parse_dep test 'E dep1' __process
    assert_equals 0 $?
    assert_equals "E dep1 sys dep1" "${res[*]}"

    # Executables with named args
    bootstrap.parse_dep test 'E check=dep1' __process
    assert_equals 0 $?
    assert_equals "E dep1 sys dep1" "${res[*]}"

    # Files
    bootstrap.parse_dep test 'F dep1' __process
    assert_equals 0 $?
    assert_equals "F dep1 sys dep1" "${res[*]}"

    # Files with named args
    bootstrap.parse_dep test 'F check=dep1' __process
    assert_equals 0 $?
    assert_equals "F dep1 sys dep1" "${res[*]}"

    # Files with named args 2
    bootstrap.parse_dep test 'F check=dep1 method=aur' __process
    assert_equals 0 $?
    assert_equals "F dep1 aur dep1" "${res[*]}"

    # Files with named args 3
    bootstrap.parse_dep test 'F check=dep1 method=aur install=abc' __process
    assert_equals 0 $?
    assert_equals "F dep1 aur abc" "${res[*]}"

    # False condition
    local -a res=()
    bootstrap.parse_dep test 'N dep1 cond=false' __process
    assert_equals 0 $?
    assert_equals "" "${res[*]}"
} 1>&"$_OUT"

test_parse_deps_invalid() {
    local stderr=''

    # Invalid command
    exec 3<> <(:)
    bootstrap.parse_dep test 'X abc' __process 2>&3
    assert_not_equals 0 $?
    read -r -t1 -u3 stderr
    exec 3>&-
    assert_matches '.*Unknown command.*' "$stderr"

    # Unrecognized argument
    exec 3<> <(:)
    bootstrap.parse_dep test 'E abc asdf=abc' __process 2>&3
    assert_not_equals 0 $?
    read -r -t1 -u3 stderr
    read -r -t1 -u3 stderr
    exec 3>&-
    assert_matches '.*Unrecognized argument.*' "$stderr"

    # Empty args
    exec 3<> <(:)
    bootstrap.parse_dep test 'E' __process 2>&3
    assert_not_equals 0 $?
    read -r -t1 -u3 stderr
    read -r -t1 -u3 stderr
    exec 3>&-
    assert_matches '.*cannot be empty.*' "$stderr"

    # Unrecognized method (pkgsrc's 'user' was dropped)
    stderr="$(bootstrap.parse_dep test 'E abc method=user' __process 2>&1)"
    assert_not_equals 0 $?
    assert_matches ".*Unrecognized method 'user'.*" "$stderr"
} 1>&"$_OUT"

test_cond_values() {
    local cond=''
    for cond in true TRUE yes Yes 1 -1 42 00; do
        bootstrap.__cond_true "$cond" || fail "'$cond' should be true"
    done
    # Words are not evaluated as arithmetic (e.g. a variable's value)
    local nonzero=1
    for cond in false no NO 0 '' maybe nonzero 'nonzero+1' 'a[$(echo x >&2)]'; do
        ! bootstrap.__cond_true "$cond" 2>&1 || fail "'$cond' should be false"
    done
    assert_equals "" "$(bootstrap.__cond_true 'a[$(echo x)]' 2>&1)"
} 1>&"$_OUT"

# shellcheck disable=SC2016
test_prerender_cmds() {
    local -a cmds=(
        'T {{var1}}'
        'C src={{var1}} tgt="{{var2}}"'
        'L src=a tgt=b'
        'C src=a tgt=b cond={{cond0}}'
        'T {{ if {{cond1}} == "true": "yes" }}'
        'T {{ if {{cond0}} == "true": "yes" }}'
    )
    local -A expected=()
    local cmd=''
    __BDM_RENDERED=()
    for cmd in "${cmds[@]}"; do
        local -a args=()
        bootstrap.__render_cmd test "$cmd" args
        expected["$cmd"]="${args[*]@Q}"
    done

    # Batch rendering must produce the same results as one-by-one rendering
    bootstrap.prerender_cmds test "${cmds[@]}"
    assert_equals 0 $?
    assert "[[ -v __BDM_RENDERED[\$'test\\x1eL src=a tgt=b'] ]]"
    for cmd in "${cmds[@]}"; do
        local -a args=()
        bootstrap.__render_cmd test "$cmd" args
        assert_equals "${expected["$cmd"]}" "${args[*]@Q}"
    done
    __BDM_RENDERED=()

    # Invalid commands are not pre-rendered, but rendering does not fail
    bootstrap.prerender_cmds test 'T {{var1}}' 'T {{var1'
    assert_equals 0 $?
    assert "[[ ! -v __BDM_RENDERED[\$'test\\x1eT {{var1'] ]]"
    __BDM_RENDERED=()
} 1>&"$_OUT"

test_decrypt_vars_created_flag() {
    local created=''
    bootstrap.remove_decrypt_vars "aa-bb.cc"
    bootstrap.decrypt_vars_strip_prefix "aa-bb.cc" created
    assert_equals true "$created"
    bootstrap.decrypt_vars_strip_prefix "aa-bb.cc" created
    assert_equals false "$created"
    # Removal must use the canonical name
    bootstrap.remove_decrypt_vars "aa-bb.cc"
    assert "[[ ! -f '$BDM_RUNTIME_DIR/dvar/aa_bb_cc' ]]"
} 1>&"$_OUT"

test_resolve_uid_gid() {
    local res=''
    utils.resolve_uid root res
    assert_equals 0 "$res"
    utils.resolve_uid 0 res
    assert_equals 0 "$res"
    utils.resolve_gid root res
    assert_equals 0 "$res"
    utils.resolve_gid 0 res
    assert_equals 0 "$res"
    utils.resolve_gid "$(id -gn)" res
    assert_equals "$(id -g)" "$res"
    utils.resolve_gid '__no_such_group__' res
    assert_not_equals 0 $?
} 1>&"$_OUT"
