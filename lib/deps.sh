#!/bin/bash
# shellcheck disable=SC1090 disable=SC1091
# shellcheck source=utils.sh source=cache.sh
# This file deals with the dependencies specified in bootstrap.sh, including
# inter-dotfile dependency loop detection, regular (package, file) dependency
# checking and installation.

# Dependency Management ########################################################
################################################################################

# $@: dotfiles to install
# Return: 1 if loop detected, 0 otherwise.
deps.dependency_loop_detection() {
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
        [[ -z ${deps_set[$cur_dotfile]} ]] || {
            local loop=''
            for depend in "${deps_stack[@]}"; do
                [[ "$depend" != "$cur_dotfile" ]] ||
                    loop+="$(printf '%b' "\033[1m\033[31m")"
                loop+="$(printf '%b' "${depend}\033[0m -> ")"
            done
            loop+="$(printf '%b' "\033[1m\033[31m${cur_dotfile}\033[0m")"
            log.error "Dependency loop detected: $loop"
            unset loop
            return 1
        }

        # read all dependency of current dotfile
        utils.find_dotfile_dir "$cur_dotfile" || {
            local chain
            chain=$(printf "%s -> " "${deps_stack[@]}")
            chain+="$cur_dotfile"
            log.error "Dependency chain: $chain," \
                "but 'bootstrap.sh' script for '$cur_dotfile' does not exist."
            return 1
        }

        local -a depends=()
        deps.extract_dotfile_depends "$cur_dotfile" depends || return

        [[ ${#depends[@]} -eq 0 ]] || {
            exam_queue=("${depends[@]}" "${exam_queue[@]}")
            for ((i = 0; i < ${#depends[@]}; ++i)); do
                exam_queue_level=(
                    "$((cur_dotfile_level + 1))" "${exam_queue_level[@]}")
            done
            deps_stack+=("$cur_dotfile")
            deps_set["$cur_dotfile"]=1
        }
    done
    return 0
}

# $1: Result array name
# $@: All dotfiles to install
deps.list_and_sort_dependencies() {
    local -n __res_ref="$1" && shift
    local -a exam_queue=("$@")

    # Use BFS to get the topological order.
    # Yeah I know this function can be merged with dependency_loop_detection,
    # but for the sake of simplicity and readability I'll just use BFS here.
    for ((i = 0; i < ${#exam_queue[@]}; ++i)); do
        local cur_dotfile="${exam_queue[$i]}"
        local -a depends=()
        deps.extract_dotfile_depends "$cur_dotfile" depends || return
        [[ ${#depends[@]} -eq 0 ]] || exam_queue+=("${depends[@]}")
    done

    __res_ref=()
    local -A unique_set=()
    for ((i = 1; i <= ${#exam_queue[@]}; ++i)); do
        [[ ${unique_set[${exam_queue[-$i]}]} ]] || {
            unique_set[${exam_queue[-$i]}]=1
            __res_ref+=("${exam_queue[-$i]}")
        }
    done
}

# Extract dotfile (D) dependencies from dotfiles' bootstrap file
# $1: Name of the dotfile
# $2: Name of result array
# shellcheck disable=SC2178
deps.extract_dotfile_depends() {
    # avoid variable contamination of parent shell
    local -a deps=()
    local dotfile_dir=''
    utils.find_dotfile_dir "$1" dotfile_dir || return
    cache.dotfile_deps "$dotfile_dir" deps || return
    [[ "${#deps[@]}" -ne 0 ]] || return 0

    local -n __res_ref="$2"
    local dep_def=''
    for dep_def in "${deps[@]}"; do
        local -A dep="$dep_def"
        [[ "${dep[cmd]}" != "D" ]] || __res_ref+=("${dep[check]}")
    done
}

# Check whether all dependencies is satisfied. The checking is executed inside
# the dotfile directory so that relative paths are correctly handled.
# $1: Dotfile dir name
# $2: Result array name. Stores a list of missing depends
# $3: true to count virtual dependencies as missing
# ${install_options[depends]} affects the behavior of this function
# return: 0 if all dependency requirements can be met later, 1 otherwise
deps.check_depends() {
    local -n __m_deps_ref="$2"
    local count_virtual="${3:-false}"
    local -a deps=()
    local dotfile_dir=''
    utils.find_dotfile_dir "$1" dotfile_dir || return
    cache.dotfile_deps "$dotfile_dir" deps || return
    [[ ${deps[*]} ]] || return 0
    pushd "$dotfile_dir" >/dev/null || return 1
    trap 'popd >/dev/null || return 1; trap - RETURN' RETURN

    # Check dependency files before installing
    local dep_def=''
    for dep_def in "${deps[@]}"; do
        local -A dep="$dep_def"
        case "${dep[cmd]}" in
        'F') # Test whether file exists
            [[ -e "${dep[check]}" ]] || __m_deps_ref+=("$dep_def") ;;
        'V') # Item is virtual, skip checking, but list as install
            ! "$count_virtual" || __m_deps_ref+=("$dep_def") ;;
        'N') ( # shellcheck disable=SC2030
            declare bootstrap_path=''
            { utils.find_bootstrap_sh "$1" bootstrap_path &&
                source "$bootstrap_path" >/dev/null; } || exit
            typeset -fp "${dep[check]}" >/dev/null 2>&1 || {
                log.error "Function '${dep[check]}' not defined."
                exit 1
            }
            ${dep[check]} || exit
        ) || __m_deps_ref+=("$dep_def") ;;
        'E') # Test whether file is an executable or executable exists in $PATH
            [[ -f "${dep[check]}" && -x "${dep[check]}" ]] ||
                command -v "${dep[check]}" >/dev/null 2>&1 ||
                __m_deps_ref+=("$dep_def") ;;
        'D') : ;; # Dotfile dependency is already handled before checking.
        esac
    done

    [[ ${#__m_deps_ref[@]} -eq 0 ]] || {
        log.warning "$dotfile: Dependency missing:"
        for dep_def in "${__m_deps_ref[@]}"; do log.warning "  $dep_def"; done
    }

    local able_to_meet_dependency=true
    for dep_def in "${__m_deps_ref[@]}"; do
        # Check whether this dependency can be met
        local -A dep="$dep_def"
        [[ ${dep[method]} ]] || {
            log.error "$dotfile: Dependency '$dep_def': installation method not specified."
            able_to_meet_dependency=false
        }
    done
    $able_to_meet_dependency
}

# Install missing dependencies
# $1: Dotfile dir name
# $2: Name of the array containing a list of missing deps (returned by check_depends)
# return: 0 for success, 1 for fail
deps.install_depends() {
    local dotfile=$1
    local -n __missing_deps_ref="$2"

    local dep_def=''
    for dep_def in "${__missing_deps_ref[@]}"; do
        local cmd=''
        local -a install_cmd=()
        local -A dep="$dep_def"
        read -ra install_cmd <<<"${dep[install]}"
        case "${dep[method]}" in
        func) ;;
        sys) cmd="distro.install_system_package_$DISTRO" ;;
        user) cmd="distro.install_userland_package_pkgsrc" ;;
        aur) cmd="distro.install_aur_package" ;;
        esac
        [[ -z "$cmd" ]] || install_cmd=("$cmd" "${install_cmd[@]}")

        # Errexit in subshell will be shadowed by outer ||
        # See https://stackoverflow.com/questions/29532904
        ( # shellcheck disable=SC2031
            [[ ${dep[method]} != func ]] ||
                { utils.find_bootstrap_sh "$dotfile" bootstrap_path &&
                    source "$bootstrap_path" >/dev/null 2>&1; } || exit
            # Check function existence
            typeset -fp "${install_cmd[0]}" >/dev/null 2>&1 ||
                { log.error "$dotfile: Function '${install_cmd[0]}' not defined" &&
                    exit 1; }
            # Execute function to install dependency
            "${install_cmd[@]}" || exit
        ) || {
            log.error "$dotfile: Failed to process dependency $dep_def. Aborting ..."
            return 1
        }
    done
}
