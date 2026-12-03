#!/bin/bash
# shellcheck disable=SC1090 disable=SC1091
# shellcheck source=utils.sh source=cache.sh
# This file deals with the dependencies specified in bootstrap.sh, including
# inter-dotfile dependency loop detection, regular (package, file) dependency
# checking and installation.

# Dependency Management ########################################################
################################################################################

# DFS Walk the of dotfile dependencies, visiting each dotfile once
# $1: Result array: the dotfiles and all their dependencies in DFS order
# $2: true to skip missing dependencies, false to fail on them
# ${@:3}: Dotfiles
# return: 1 on a dependency loop or a missing dotfile (with an error)
deps.walk_dotfile_depends() {
    local -n __walk_ref="$1"
    local __missing_ok="$2" __df='' && shift 2
    local -A __state=() # dotfile -> visiting|done
    local -a __stack=() # dotfiles being visited (the current chain)
    __walk_ref=()
    for __df in "$@"; do deps.__walk_visit "$__df" || return 1; done
}

# Visit a dotfile for deps.walk_dotfile_depends (uses its locals)
# $1: Dotfile
deps.__walk_visit() {
    local __df="$1" __dep='' __chain='' __d=''
    local -r R=$'\033[1m\033[31m' N=$'\033[0m'
    case "${__state["$__df"]:-}" in
    'done') return 0 ;;
    'visiting')
        for __d in "${__stack[@]}"; do
            [[ "$__d" != "$__df" ]] || __d="$R$__d"
            __chain+="$__d$N -> "
        done
        log.err "Dependency loop detected: $__chain$R$__df$N"
        return 1
        ;;
    esac
    utils.find_dotfile_dir "$__df" || {
        ! "$__missing_ok" || return 0
        for __d in "${__stack[@]}"; do __chain+="$__d -> "; done
        log.err "Dependency chain: $__chain$__df," \
            "but 'bootstrap.sh' script for '$__df' does not exist."
        return 1
    }
    __state["$__df"]='visiting' && __stack+=("$__df")
    local -a __deps=()
    deps.extract_dotfile_depends "$__df" __deps || return 1
    for __dep in "${__deps[@]}"; do
        deps.__walk_visit "$__dep" || return 1
    done
    unset '__stack[-1]'
    __state["$__df"]='done' && __walk_ref+=("$__df")
}

# Check that the dotfiles have no dependency loop (and no missing dependency)
# ${@}: Dotfiles
deps.dependency_loop_detection() {
    local -a __order=()
    deps.walk_dotfile_depends __order false "$@"
}

# $1: Result array name: the dotfiles and all their dependencies, sorted
#   (dependencies first)
# ${@:2}: All dotfiles to install
deps.list_and_sort_dependencies() {
    deps.walk_dotfile_depends "$1" false "${@:2}"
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
            [[ -e "${dep[check]}" ]] || __m_deps_ref+=("$dep_def")
            ;;
        'V') # Item is virtual, skip checking, but list as install
            ! "$count_virtual" || __m_deps_ref+=("$dep_def")
            ;;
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
                __m_deps_ref+=("$dep_def")
            ;;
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
        sys) cmd="distro.install_system_package" ;;&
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
