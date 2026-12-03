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
    local dotfile=''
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
        ! "${deps_set[$cur_dotfile]:-false}" || {
            local loop=''
            local depend=''
            for depend in "${deps_stack[@]}"; do
                [[ "$depend" != "$cur_dotfile" ]] ||
                    loop+="$(printf '%b' "\033[1m\033[31m")"
                loop+="$(printf '%b' "${depend}\033[0m -> ")"
            done
            loop+="$(printf '%b' "\033[1m\033[31m${cur_dotfile}\033[0m")"
            log.err "Dependency loop detected: $loop"
            unset loop
            return 1
        }

        # read all dependency of current dotfile
        utils.find_dotfile_dir "$cur_dotfile" || {
            local chain
            chain=$(printf "%s -> " "${deps_stack[@]}")
            chain+="$cur_dotfile"
            log.err "Dependency chain: $chain," \
                "but 'bootstrap.sh' script for '$cur_dotfile' does not exist."
            return 1
        }

        local -a depends=()
        deps.extract_dotfile_depends "$cur_dotfile" depends || return

        [[ ${#depends[@]} -eq 0 ]] || {
            exam_queue=("${depends[@]}" "${exam_queue[@]}")
            local i=''
            for ((i = 0; i < ${#depends[@]}; ++i)); do
                exam_queue_level=(
                    "$((cur_dotfile_level + 1))" "${exam_queue_level[@]}")
            done
            deps_stack+=("$cur_dotfile")
            deps_set["$cur_dotfile"]=true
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
    local i=''
    for ((i = 0; i < ${#exam_queue[@]}; ++i)); do
        local cur_dotfile="${exam_queue[$i]}"
        local -a depends=()
        deps.extract_dotfile_depends "$cur_dotfile" depends || return
        [[ ${#depends[@]} -eq 0 ]] || exam_queue+=("${depends[@]}")
    done

    __res_ref=()
    local -A unique_set=()
    for ((i = 1; i <= ${#exam_queue[@]}; ++i)); do
        "${unique_set[${exam_queue[-$i]}]:-false}" || {
            unique_set[${exam_queue[-$i]}]=true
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

# Find the dotfile dependencies (D) of the dotfiles to install that are not met
# $1: Result array name, stores '<dotfile>: <dependency>' for each unmet one
# ${@:2}: Dotfiles to install
deps.check_dotfile_depends() {
    local -n __unmet_ref="$1" && shift
    __unmet_ref=()
    local -A to_install=()
    local dotfile='' dep='' dep_dir=''
    for dotfile in "$@"; do to_install["$dotfile"]=true; done
    for dotfile in "$@"; do
        local -a depends=()
        deps.extract_dotfile_depends "$dotfile" depends || return 1
        for dep in "${depends[@]}"; do
            ! "${to_install["$dep"]:-false}" || continue
            local -a installed=() cmds=()
            cache.filter_valid_installed_dbs installed "$dep"
            [[ ${#installed[@]} -eq 0 ]] || continue
            ! utils.find_dotfile_dir "$dep" dep_dir ||
                cache.dotfile_install_cmds "$dep_dir" cmds
            [[ ${#cmds[@]} -gt 0 ]] || continue
            __unmet_ref+=("$dotfile: $dep")
        done
    done
}

# Describe a dependency for messages, e.g.
# "executable 'nvim' (install 'neovim' from the AUR)"
# $1: Dependency (dict definition, see cache.dotfile_deps)
# $2: Result string name
deps.__describe() {
    local -A __dep="$1"
    local -n __desc_ref="$2"
    case "${__dep[cmd]}" in
    E) __desc_ref="executable '${__dep[check]}'" ;;
    F) __desc_ref="file '${__dep[check]}'" ;;
    N) __desc_ref="check function '${__dep[check]}'" ;;
    V) __desc_ref="'${__dep[check]}'" ;;
    D) __desc_ref="dotfile '${__dep[check]}'" ;;
    *) __desc_ref="${__dep[cmd]} '${__dep[check]}'" ;;
    esac
    case "${__dep[method]}" in
    '') ;;
    func) __desc_ref+=" (installed by function '${__dep[install]}')" ;;
    sys) __desc_ref+=" (install '${__dep[install]}' with the system package manager)" ;;
    aur) __desc_ref+=" (install '${__dep[install]}' from the AUR)" ;;
    user) __desc_ref+=" (install '${__dep[install]}' with pkgsrc)" ;;
    *) __desc_ref+=" (install '${__dep[install]}' with ${__dep[method]})" ;;
    esac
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
    local bootstrap_path='' dotfile_dir=''
    __m_deps_ref=()
    utils.find_bootstrap_sh "$1" bootstrap_path || return
    dotfile_dir="${bootstrap_path%/*}"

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
        'N') # Item is a function, run the function in a clean environment
            local _ret=0
            { utils.clean_run "$dotfile_dir" "${dotfile_dir##*/}" || _ret="$?"; } < <(
                utils.clean_run_prelude "${dotfile_dir##*/}"
                echo "source ${bootstrap_path@Q} >/dev/null || exit 1"
                echo "typeset -fp ${dep[check]@Q} >/dev/null 2>&1 || {"
                echo "    log.err \"Function '${dep[check]}' not defined.\""
                echo "    exit 1"
                echo "}"
                echo "${dep[check]} || exit 42"
            )
            [[ $_ret -eq 0 || $_ret -eq 42 ]] || return 1
            [[ $_ret -ne 42 ]] || __m_deps_ref+=("$dep_def")
            ;;
        'E') # Test whether file is an executable or executable exists in $PATH
            [[ -f "${dep[check]}" && -x "${dep[check]}" ]] ||
                command -v "${dep[check]}" >/dev/null 2>&1 ||
                __m_deps_ref+=("$dep_def") ;;
        'D') : ;; # Dotfile dependency is already handled before checking.
        esac
    done

    local desc=''
    [[ ${#__m_deps_ref[@]} -eq 0 ]] || {
        log.wrn "$1: Dependency missing:"
        for dep_def in "${__m_deps_ref[@]}"; do
            deps.__describe "$dep_def" desc
            log.wrn "  $desc"
        done
    }

    local able_to_meet_dependency=true
    for dep_def in "${__m_deps_ref[@]}"; do
        # Check whether this dependency can be met
        local -A dep="$dep_def"
        [[ ${dep[method]} ]] || {
            deps.__describe "$dep_def" desc
            log.err "$1: Dependency $desc: installation method not specified."
            able_to_meet_dependency=false
        }
    done
    $able_to_meet_dependency
}

# Install missing dependencies
# $1: Dotfile dir path
# $2: Name of the array containing a list of missing deps (returned by check_depends)
# return: 0 for success, 1 for fail
deps.install_depends() {
    local bs_dir="$1"
    local dotfile="${bs_dir##*/}"
    local -n __missing_deps_ref="$2"

    local dep_def=''
    for dep_def in "${__missing_deps_ref[@]}"; do
        local cmd=''
        local -a install_cmd=()
        local -A dep="$dep_def"
        read -ra install_cmd <<<"${dep[install]}"
        local desc='' && deps.__describe "$dep_def" desc
        local errmsg="$dotfile: Failed to process dependency $desc. Aborting ..."

        case "${dep[method]}" in
        func) # Use clean run for function installation
            local bootstrap_path=''
            utils.find_bootstrap_sh "$dotfile" bootstrap_path ||
                { log.err "$dotfile: Unable to find bootstrap.sh for $dotfile" && return 1; }
            { utils.clean_run "$bs_dir" "${bs_dir##*/}" "$errmsg" || return; } < <(
                utils.clean_run_prelude "$dotfile"
                echo "source ${bootstrap_path@Q} >/dev/null 2>&1 || exit 1"
                echo "[[ \$(type -t '${install_cmd[0]}') == function ]] ||"
                echo "    { log.err ${dotfile@Q}\": Function '${install_cmd[0]}' not defined\" && exit 1; }"
                echo "${install_cmd[*]} || exit"
            )
            ;;
        sys) cmd="distro.install_system_package_$DISTRO" ;;&
        user) cmd="distro.install_userland_package_pkgsrc" ;;&
        aur) cmd="distro.install_aur_package" ;;&
        sys | user | aur) ( # Using native install method, no need for clean run
            { utils.find_bootstrap_sh "$dotfile" bootstrap_path &&
                source "$bootstrap_path" >/dev/null 2>&1; } || exit
            "$cmd" "${install_cmd[@]}" || exit
        ) || { log.err "$errmsg" && return 1; } ;;
        esac
    done
}
