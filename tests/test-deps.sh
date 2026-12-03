#!/bin/bash
# shellcheck disable=SC2317
# shellcheck disable=SC2012

source prelude.sh

setup_suite() {
    # playground directory
    root_dir="$HOME/.config/bdm/repo"
}

teardown_suite() {
    :
}

setup() {
    mkdir -p "$root_dir"
    bdm.__init_directories
}

teardown() {
    rm -rf "$root_dir"
    __test.clear_bdm_storage
}

# $1: dotfile name
# ${2:@}: dep dotfiles
__create_df_with_deps() {
    mkdir -p "$root_dir/$1"
    local __dep_list=''
    for dep in "${@:2}"; do __dep_list+="D $dep"$'\n'; done
    __dep_list="${__dep_list:-:}"
    cat >|"$root_dir/$1/bootstrap.sh" <<EOF
dotfile.deps() {
    $__dep_list
}

dotfile.install(){ :; }
EOF
}

test_dependency_loop_1() {
    __create_df_with_deps test1 test2
    __create_df_with_deps test2 test1

    exec 3<> <(:)
    deps.dependency_loop_detection test1 2>&3
    assert_not_equals 0 $?
    read -r -t1 -u3 stderr
    exec 3>&-
    assert_matches 'loop detected.*test1.*test2.*test1' "$stderr"

    exec 3<> <(:)
    deps.dependency_loop_detection test2 2>&3
    assert_not_equals 0 $?
    read -r -t1 -u3 stderr
    exec 3>&-
    assert_matches 'loop detected.*test2.*test1.*test2' "$stderr"
} 1>&"$_OUT"

test_dependency_loop_2() {
    __create_df_with_deps test1 test2
    __create_df_with_deps test2 test3
    __create_df_with_deps test3 test1

    exec 3<> <(:)
    deps.dependency_loop_detection test1 2>&3
    assert_not_equals 0 $?
    read -r -t1 -u3 stderr
    exec 3>&-
    assert_matches 'loop detected.*test1.*test2.*test3.*test1' "$stderr"

    exec 3<> <(:)
    deps.dependency_loop_detection test2 2>&3
    assert_not_equals 0 $?
    read -r -t1 -u3 stderr
    exec 3>&-
    assert_matches 'loop detected.*test2.*test3.*test1.*test2' "$stderr"

    exec 3<> <(:)
    deps.dependency_loop_detection test3 2>&3
    assert_not_equals 0 $?
    read -r -t1 -u3 stderr
    exec 3>&-
    assert_matches 'loop detected.*test3.*test1.*test2.*test3' "$stderr"
} 1>&"$_OUT"

test_list_sort_depends() {
    __create_df_with_deps test1 test2
    __create_df_with_deps test2 test3
    __create_df_with_deps test3
    __create_df_with_deps test4

    local -a res=()
    deps.list_and_sort_dependencies res test1
    assert_equals 'test3 test2 test1' "${res[*]}"

    local -a res=()
    deps.list_and_sort_dependencies res test2
    assert_equals 'test3 test2' "${res[*]}"

    __create_df_with_deps test1 test2 test4
    local -a res=()
    deps.list_and_sort_dependencies res test1
    assert_equals 'test3 test4 test2 test1' "${res[*]}"
} 1>&"$_OUT"

test_extract_depends() {
    __create_df_with_deps test1 test2
    __create_df_with_deps test2 test3
    __create_df_with_deps test3
    __create_df_with_deps test4

    local -a res=()
    deps.list_and_sort_dependencies res test1
    assert_equals $'test1\ntest2\ntest3' "$(printf '%s\n' "${res[@]}" | sort)"

    local -a res=()
    deps.list_and_sort_dependencies res test2
    assert_equals $'test2\ntest3' "$(printf '%s\n' "${res[@]}" | sort)"

    __create_df_with_deps test1 test2 test4
    local -a res=()
    deps.list_and_sort_dependencies res test1
    assert_equals $'test1\ntest2\ntest3\ntest4' "$(printf '%s\n' "${res[@]}" | sort)"
} 1>&"$_OUT"

test_check_depends() {
    mkdir -p "$root_dir/test1"
    touch "$root_dir/test1/file1"
    touch "$root_dir/test1/exe1"
    chmod +x "$root_dir/test1/exe1"

    cat >|"$root_dir/test1/bootstrap.sh" <<EOF
dotfile.deps() {
    F file1
    V virtual1
    N function1
    E exe1
    D test # Dotfile dependency should be ignored
}

function1(){ echo "Function called"; }
dotfile.install(){ :; }
EOF

    # Regular call with nothing missing
    local -a res=()
    deps.check_depends test1 res
    assert_equals 0 $?
    assert_equals 0 "${#res[@]}"

    # Make sure function is called
    output=$(deps.check_depends test1 res)
    assert_matches ".*Function called.*" "$output"

    # Make exe1 missing
    chmod -x "$root_dir/test1/exe1"
    local -a res=()
    deps.check_depends test1 res
    assert_equals 0 $?
    assert_equals 1 "${#res[@]}"

    # Make exe1 a directory
    rm "$root_dir/test1/exe1"
    mkdir "$root_dir/test1/exe1"
    local -a res=()
    deps.check_depends test1 res
    assert_equals 0 $?
    assert_equals 1 "${#res[@]}"

    # Make file1 missing
    rm "$root_dir/test1/file1"
    local -a res=()
    deps.check_depends test1 res
    assert_equals 0 $?
    assert_equals 2 "${#res[@]}"

    # Redefine function
    cat >|"$root_dir/test1/bootstrap.sh" <<EOF
dotfile.deps() {
    F file1
    V virtual1
    N function1
    E exe1
    D test
}

function1(){ false; }
dotfile.install(){ :; }
EOF
    local -a res=()
    deps.check_depends test1 res
    assert_equals 0 $?
    assert_equals 3 "${#res[@]}"

    # Count virtual
    local -a res=()
    deps.check_depends test1 res true
    assert_equals 0 $?
    assert_equals 4 "${#res[@]}"
} 1>&"$_OUT" 2>&1

test_check_invalid_depends() {
    mkdir -p "$root_dir/test1"
    cat >|"$root_dir/test1/bootstrap.sh" <<EOF
dotfile.deps() {
    F file1
    V virtual1 install=true
    N function1
    E exe1
    D test
    CC aaa
}
EOF
    local -a res=()
    local stderr=''
    stderr="$(deps.check_depends test1 res 2>&1 >/dev/null)"
    assert_not_equals 0 $?
    # This should fail at parsing time
    assert_matches ".*Unknown command 'CC'.*" "$stderr"
} 1>&"$_OUT"

test_install_depends() {
    # Fake an apt command
    echo 'echo "apt: $@"' | sudo tee /usr/local/bin/apt
    sudo chmod +x /usr/local/bin/apt
    trap "sudo rm /usr/local/bin/apt; trap - RETURN" RETURN

    mkdir -p "$root_dir/test1"
    cat >|"$root_dir/test1/bootstrap.sh" <<EOF
dotfile.deps() {
    F file1 method=func install=func1
    V virtual1 method=func install=func2
    N check1 method=func install=func3
    E aaaabbbb
}
check1(){ false; }
func1(){ echo "Func1"; }
func2(){ echo "Func2"; }
func3(){ echo "Func3"; }
EOF
    local -a res=()
    local stderr=''
    deps.check_depends test1 res true
    local stdout=''
    stdout="$(deps.install_depends "$root_dir/test1" res)"
    assert_equals 0 $?
    # functions should be called by order
    assert_matches ".*Func1.*Func2.*Func3.*apt:.*aaaabbbb.*" "$stdout"
} 1>&"$_OUT" 2>&1

test_install_invalid_depends_undefined_func() {
    mkdir -p "$root_dir/test1"
    cat >|"$root_dir/test1/bootstrap.sh" <<EOF
dotfile.deps() {
    F file1 method=func install=func1
    V virtual1 method=func install=func2
    N check1 method=func install=func3
    E vim
}
check1(){ false; }
func1(){ echo "Func1"; }
func3(){ echo "Func3"; }
EOF
    local -a res=()
    local stderr=''
    deps.check_depends test1 res true
    local stdout=''
    stdout="$(deps.install_depends "$root_dir/test1" res 2>&1 >/dev/null)"
    assert_not_equals 0 $?
    # functions should be called by order
    assert_matches ".*Function 'func2' not defined.*" "$stdout"
} 1>&"$_OUT" 2>&1

test_install_invalid_depends_func_failure() {
    mkdir -p "$root_dir/test1"
    cat >|"$root_dir/test1/bootstrap.sh" <<EOF
dotfile.deps() {
    F file1 method=func install=func1
    V virtual1 method=func install=func2
    N check1 method=func install=func3
}
check1(){ false; }
func1(){ false; }
func3(){ echo "Func3"; }
EOF
    local -a res=()
    local stderr=''
    deps.check_depends test1 res true
    local stdout=''
    stdout="$(deps.install_depends "$root_dir/test1" res 2>&1 >/dev/null)"
    assert_not_equals 0 $?
    # functions should be called by order
    assert_matches ".*Failed to process dependency.*" "$stdout"
} 1>&"$_OUT" 2>&1
