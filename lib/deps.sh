#!/bin/bash
# shellcheck disable=SC1090
# shellcheck disable=SC1091
# shellcheck source=utils.sh
# shellcheck source=cache.sh

# Dependency Management ########################################################
################################################################################

# $@: dotfiles to install
dependency_loop_detection() {
    local -a exam_queue
    local -a exam_queue_level
    for dotfile in "$@"; do
        exam_queue+=("$dotfile")
        exam_queue_level+=("1")
    done

    # non-recursive DFS to find all dependency loops
    local -A deps_set
    local -a deps_stack # deps_stack[-1] is stack top
    while [[ ${#exam_queue[@]} -ne 0 ]]; do
        local cur_dotfile="${exam_queue[0]}"
        local cur_dotfile_level="${exam_queue_level[0]}"
        exam_queue=("${exam_queue[@]:1}")
        exam_queue_level=("${exam_queue_level[@]:1}")

        # set depends stack to correct level
        while [[ ${#deps_stack[@]} -ne $((cur_dotfile_level - 1)) ]]; do
            unset "deps_set[${deps_stack[-1]}]"
            deps_stack=("${deps_stack[@]::${#deps_stack[@]}-1}")
        done

        # check for dependency loop
        if [[ -n ${deps_set[$cur_dotfile]} ]]; then
            local loop
            for depend in "${deps_stack[@]}"; do
                if [[ "$depend" == "$cur_dotfile" ]]; then
                    loop+="[1m[31m${depend}[0m -> "
                else
                    loop+="$depend -> "
                fi
            done
            loop+="[1m[31m$cur_dotfile[0m"
            log.error "Dependency loop detected: $loop"
            unset loop
            return 1
        fi

        # read all dependency of current dotfile
        if ! find_dotfile_dir "$cur_dotfile"; then
            local chain
            chain=$(printf "%s -> " "${deps_stack[@]}")
            chain+="$cur_dotfile"
            log.error "Dependency chain: $chain," \
                "but 'bootstrap.sh' script for '$cur_dotfile' does not exist."
            return 1
        fi

        local -a depends=()
        extract_dotfile_depends "$cur_dotfile" depends

        if [[ ${#depends[@]} -ne 0 ]]; then
            exam_queue=("${depends[@]}" "${exam_queue[@]}")
            for ((i = 0; i < ${#depends[@]}; ++i)); do
                exam_queue_level=("$((cur_dotfile_level + 1))" "${exam_queue_level[@]}")
            done
            deps_stack+=("$cur_dotfile")
            deps_set["$cur_dotfile"]=1
        fi
    done
    return 0
}

# $1: Result array name
# $@: All dotfiles to install
list_and_sort_dependencies() {
    local -a __res_ref="$1" && shift
    local -a exam_queue=("$@")

    # Use BFS to get the topological order.
    # Yeah I know this function can be merged with dependency_loop_detection,
    # but for the sake of simplicity and readability I'll just use BFS here.
    for ((i = 0; i < ${#exam_queue[@]}; ++i)); do
        local cur_dotfile="${exam_queue[$i]}"
        local -a depends=()
        extract_dotfile_depends "$cur_dotfile" depends
        if [[ ${#depends[@]} -ne 0 ]]; then
            exam_queue+=("${depends[@]}")
        fi
    done

    __res_ref=()
    local -A unique_set=()
    for ((i = 1; i <= ${#exam_queue[@]}; ++i)); do
        if [[ -z ${unique_set[${exam_queue[-$i]}]} ]]; then
            unique_set[${exam_queue[-$i]}]=1
            __res_ref+=("${exam_queue[-$i]}")
        fi
    done
}

# Extract dotfile (D) dependencies from dotfiles' bootstrap file
# $1: Name of the dotfile
# $2: Name of result array
extract_dotfile_depends() {
    # avoid variable contamination of parent shell
    local -a deps=()
    local dotfile_dir=''
    find_dotfile_dir "$1" dotfile_dir || return
    cache.dotfile_deps "$dotfile_dir" deps
    if [[ "${#deps[@]}" -eq 0 ]]; then return 0; fi

    local -n __res_ref="$2"
    for dep_cmd in "${deps[@]}"; do
        local dep=() && eval "$dep_cmd"
        [[ "${dep[cmd]}" != "D" ]] || __res_ref+=("${dep[check]}")
    done
}

# $1: Dotfile dir name
# $2: Result array name
# ${install_options[depends]} affects the behavior of this function
# Result array will contain a list of missing dep commands
# return: 0 for success, 1 for fail
check_depends() {
    unset tags
    local -a deps=()
    local dotfile_dir=''
    find_dotfile_dir "$1" dotfile_dir || return
    cache.dotfile_deps "$dotfile_dir" deps
    if [[ -z ${deps[*]} ]]; then return 0; fi

    # these variables are defined in subshell and
    # does not interfere with the variables outside
    declare -a missing_deps=()

    # Check dependency files before installing
    for dep_cmd in "${deps[@]}"; do
        local -a dep=() && eval "$dep_cmd"
        case "${dep[cmd]}" in
        # Test if file exists
        'F') [[ -e ${deps[check]} ]] || missing_deps+=("$dep_cmd") ;;
        # Item is virtual, skip checking, but list as install
        'V') [[ ${install_options[depends]} == 'install' ]] || missing_deps+=("$dep_cmd") ;;
        # Use a function to decide if item exists
        'N') (
            { find_bootstrap_sh "$1" bootstrap_path &&
                source "$bootstrap_path" >/dev/null; } || exit
            ${dep[check]} || exit
        ) || missing_deps+=("$dep_cmd") ;;
        # Test if executable exists in $PATH
        'E') command -v "$dep_name" >/dev/null 2>&1 || missing_deps+=("$dep_cmd") ;;
        # Dotfile dependency is already handled before checking.
        'D') : ;;
        *)
            log.error "$dotfile: unrecognized dependency type '${dep[cmd]}'"
            return 1
            ;;
        esac
    done

    if [[ ${#missing_deps[@]} -gt 0 ]]; then
        log.warning "$dotfile: Dependency missing: ${missing_deps[*]}" >&2
    fi

    local -n __res_ref=()
    local able_to_meet_dependency=true
    for dep_cmd in "${missing_deps[@]}"; do

        # pass to outer shell
        __res_ref+=("$dep_cmd")

        # check if this dependency can be met
        local -a dep=() && eval "$dep_cmd"
        [[ ${dep[method]} ]] || {
            log.error "$dotfile: Dependency '$dep_cmd': installation method not specified."
            able_to_meet_dependency=false
        }
    done
    $able_to_meet_dependency
}

# Install missing dependencies
# $1: Dotfile dir name
# $2: Name of the array containing a list of missing deps (returned by check_depends)
# return: 0 for success, 1 for fail
install_depends() {
    local dotfile=$1
    local -n __missing_deps_ref="$2"

    for dep_cmd in "${__missing_deps_ref[@]}"; do
        local -a dep=() && eval "$dep_cmd"
        case "${dep[method]}" in
        'function')
            install_pkg_command="${dep[install]}"
            ;;
        'system')
            # package should be installed through package manager.
            install_pkg_command="install_system_package_$DISTRO ${dep[install]}"
            ;;
        'user')
            install_pkg_command="install_userland_package_pkgsrc ${dep[install]}"
            ;;
        'aur')
            install_pkg_command="install_aur_package ${dep[install]}"
            ;;
        esac

        # Errexit in subshell will be shadowed by outer ||
        # See https://stackoverflow.com/questions/29532904
        (
            [[ ${dep[method]} != function ]] ||
                { find_bootstrap_sh "$dotfile" bootstrap_path &&
                    source "$bootstrap_path" >/dev/null 2>&1; } || exit
            $install_pkg_command || exit
        ) || {
            log.error "$dotfile: Failed to process dependency $dep_cmd. Aborting ..."
            return 1
        }
    done
}
