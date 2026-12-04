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

    # Depth-first: dependencies in declared order, each listed once
    __create_df_with_deps test1 test2 test4
    local -a res=()
    deps.list_and_sort_dependencies res test1
    assert_equals 'test3 test2 test4 test1' "${res[*]}"
    __create_df_with_deps test4 test3
    deps.list_and_sort_dependencies res test1 test4
    assert_equals 'test3 test2 test4 test1' "${res[*]}"

    # A missing dependency fails, naming the chain
    __create_df_with_deps test3 nope
    local stderr=''
    stderr="$(deps.list_and_sort_dependencies res test1 2>&1)"
    assert_not_equals 0 $?
    assert_matches ".*chain: test1 -> test2 -> test3 -> nope, but.*" "$(tr -s '\n ' '  ' <<<"$stderr")"
} 1>&"$_OUT"

# Many paths to the same dependencies: each visited once (no blowup)
test_deps_many_paths() {
    local i=0 j=0
    __create_df_with_deps l0
    for ((i = 1; i <= 20; ++i)); do
        __create_df_with_deps "l$i" "l$((i - 1))" "l$((i - 1))"
        for ((j = 0; j < i - 1; ++j)); do
            sed -i "s/D l$((i - 1))$/D l$((i - 1))\n    D l$j/" "$root_dir/l$i/bootstrap.sh"
        done
    done
    local -a res=()
    deps.dependency_loop_detection l20
    assert_equals 0 $?
    deps.list_and_sort_dependencies res l20
    assert_equals 21 "${#res[@]}"
    assert_equals "l0 l1" "${res[*]:0:2}"
    assert_equals "l20" "${res[-1]}"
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
    # Fake an apt-get command (the CI image is Ubuntu)
    echo 'echo "apt-get: $@"' | sudo tee /usr/local/bin/apt-get
    sudo chmod +x /usr/local/bin/apt-get
    trap "sudo rm /usr/local/bin/apt-get; trap - RETURN" RETURN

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
    assert_matches ".*Func1.*Func2.*Func3.*apt-get: install --yes aaaabbbb.*" "$stdout"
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

test_distro_family() {
    local -A cases=(
        ['arch']=arch
        ['endeavouros arch']=arch
        ['cachyos arch']=arch
        ['manjaro arch']=arch
        ['manjaro-arm manjaro arch']=arch
        ['debian']=debian
        ['ubuntu debian']=debian
        ['linuxmint ubuntu debian']=debian
        ['pop ubuntu debian']=debian
        ['raspbian debian']=debian
        ['fedora']=fedora
        ['rhel fedora']=fedora
        ['centos rhel fedora']=fedora
        ['rocky rhel centos fedora']=fedora
        ['almalinux rhel centos fedora']=fedora
        ['opensuse-tumbleweed opensuse suse']=suse
        ['opensuse-leap suse opensuse']=suse
        ['sles']=suse
        ['alpine']=alpine
        ['Arch']=arch
        ['void']=linux
        ['gentoo']=linux
        ['nixos']=linux
        [' ']=linux
    )
    local ids='' family=''
    for ids in "${!cases[@]}"; do
        distro.__family "$ids" family
        assert_equals "${cases[$ids]}" "$family" "IDs '$ids'"
    done
} 1>&"$_OUT"

test_distro_detect() {
    local f="$HOME/os-release" distro=''
    printf '%s\n' 'NAME="EndeavourOS"' 'ID="endeavouros"' 'ID_LIKE="arch"' >|"$f"
    distro.distro "$f" distro
    assert_equals arch "$distro"

    printf '%s\n' 'NAME="Linux Mint"' 'ID=linuxmint' "ID_LIKE='ubuntu debian'" >|"$f"
    distro.distro "$f" distro
    assert_equals debian "$distro"

    printf '%s\n' 'ID="rocky"' 'ID_LIKE="rhel centos fedora"' >|"$f"
    distro.distro "$f" distro
    assert_equals fedora "$distro"

    printf '%s\n' 'ID=void' >|"$f"
    distro.distro "$f" distro
    assert_equals linux "$distro"
    rm -f "$f"
} 1>&"$_OUT"

# Each family uses its package manager (faked; sudo searches /usr/local/bin)
test_distro_install_system_package() {
    local -A pms=([arch]=pacman [debian]=apt-get [fedora]=dnf [suse]=zypper [alpine]=apk)
    local -A expected=(
        [arch]='pacman -S --noconfirm --needed p1 p2'
        [debian]='apt-get install --yes p1 p2'
        [fedora]='dnf install --assumeyes p1 p2'
        [suse]='zypper --non-interactive install p1 p2'
        [alpine]='apk add p1 p2'
    )
    local pm='' DISTRO='' out=''
    for pm in "${pms[@]}"; do
        printf '%s\n' '#!/bin/sh' "echo \"$pm \$*\"" | sudo tee "/usr/local/bin/$pm" >/dev/null
        sudo chmod +x "/usr/local/bin/$pm"
    done
    # shellcheck disable=SC2064
    trap "cd /usr/local/bin && sudo rm -f ${pms[*]}; cd - >/dev/null; trap - RETURN" RETURN

    for DISTRO in "${!pms[@]}"; do
        out="$(distro.install_system_package p1 p2 2>&1)"
        assert_equals 0 $? "$DISTRO"
        assert_equals "${expected[$DISTRO]}" "$out" "$DISTRO"
    done

    # Unknown systems fail with a hint, instead of claiming success
    for DISTRO in linux unsupported; do
        out="$(distro.install_system_package p1 2>&1)"
        assert_not_equals 0 $? "$DISTRO"
        assert_matches ".*not supported on this system \\($DISTRO\\).*p1.*" "$(tr -s '\n ' '  ' <<<"$out")"
    done
} 1>&"$_OUT"
