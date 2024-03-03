#!/bin/bash
if [[ -n $__DEFINED_UTILS_SH ]]; then return; fi
declare __DEFINED_UTILS_SH=1

# Dotfiles Related #############################################################
################################################################################

# Split args by spaces. Quoted args are not split. Quotes are consumed.
# From: https://stackoverflow.com/a/12823008
# $1: String to split
# $2: Result array name
# shellcheck disable=SC2015
utils.split_args() {
    local string="$1"
    local -n __res_ref="$2" && __res_ref=()
    local str='' q='' c='' # str: current string, q: quote char, c: current char
    for ((i = 0; i < ${#string}; ++i)); do
        c="${string:i:1}"
        case "$q" in
        '') case "$c" in
            "'" | '"') q="$c" && c='' ;;
            ' ') c='' && [[ -z "$str" ]] || { __res_ref+=("$str") && str=''; } ;;
            esac ;;
        *) case "$c" in
            \\) [[ ${string:i+1:1} != "$q" ]] || { ((++i)) && c="$q"; } ;;
            "$q") q='' && c='' ;;
            esac ;;
        esac
        str+="$c"
    done
    [[ -z $str ]] || __res_ref+=("$str")
    [[ -z $q ]] || { log.error "Error parsing '$str'." && return 1; }
}

utils.get_ctime_ms() {
    printf '%s' "$(date -d "$(stat -c %z "$1")" +%s.%09N)"
}

# $1: path to the file
# print: file hash
utils.hash_file() {
    local md5
    read -r md5 _ <<<"$(md5sum "$1")"
    echo "${md5[0]}"
}

# $1: directory 1
# $2: directory 2
# return: 0 if they are the same, 1 otherwise
utils.compare_directories() {
    local dir1 dir2 list1 list2
    dir1="$1"
    dir2="$2"

    # shellcheck disable=SC2064
    trap "$(shopt -p globstar); trap - RETURN" RETURN
    shopt -s globstar

    # Test whether two directories have same files
    list1="$(cd "$dir1" && printf "%s\n" ** | sort)"
    list2="$(cd "$dir2" && printf "%s\n" ** | sort)"
    [[ "$list1" == "$list2" ]] || return 1

    for path1 in "$dir1"/**; do
        path2="$dir2/$(realpath -ms --relative-to="$dir1" "$path1")"
        # Test existence of path2, and also type(path1) == type(path2)
        [[ -f "$path1" && -f "$path2" ]] ||
            [[ -d "$path1" && -d "$path2" ]] || return 1

        # Test path1 == path2
        [[ ! -f "$path2" ]] ||
            [[ $(utils.hash_file "$path1") == $(utils.hash_file "$path2") ]] || return 1
    done
    return 0
}

utils.gen_uuid() {
    [[ ! -f /proc/sys/kernel/random/uuid ]] || {
        cat /proc/sys/kernel/random/uuid
        return
    }
    C="89ab"
    for ((N = 0; N < 16; ++N)); do
        B="$((RANDOM % 256))"
        case "$N" in
        6) printf '4%x' "$((B % 16))" ;;
        8) printf '%c%x' "${C:$RANDOM%${#C}:1}" "$((B % 16))" ;;
        3 | 5 | 7 | 9)
            printf '%02x-' "$B"
            ;;
        *)
            printf '%02x' "$B"
            ;;
        esac
    done
    printf '\n'
}

# shellcheck disable=SC2064 disable=SC2178
utils.get_repo_names() {
    local -n __res_ref="$1"
    __res_ref=()

    trap "$(shopt -p nullglob dotglob failglob); trap - RETURN" RETURN
    shopt -s nullglob
    shopt -u failglob dotglob
    local -a dotfile_dirs=("$BDM_DOTFILE_ROOT"/*)

    local dir=''
    for dir in "${dotfile_dirs[@]}"; do
        [[ -d "$dir" ]] && __res_ref+=("$(basename "$dir")")
    done
}

# find the directory of the dotfile
# $1: name of the dotfile
# $2: (optional) name of the result string
# return: 1 if not found, 0 otherwise
utils.find_dotfile_dir() {
    [[ -z $2 ]] || local -n __res_path="$2"
    local -a repo_names=()
    utils.get_repo_names repo_names
    local repo_name=''
    for repo_name in "${repo_names[@]}"; do
        [[ -d "$BDM_DOTFILE_ROOT/$repo_name/$1" &&
            -f "$BDM_DOTFILE_ROOT/$repo_name/$1/bootstrap.sh" ]] || continue
        [[ -z $2 ]] || __res_path="$BDM_DOTFILE_ROOT/$repo_name/$1"
        return 0
    done
    return 1
}

# find path to the bootstrap.sh of the dotfile
# $1: name of the dotfile
# $2: name of the result string
# return: 1 if not found
utils.find_bootstrap_sh() {
    local __bs_dir=''
    local -n __res_path="$2"
    utils.find_dotfile_dir "$1" __bs_dir || {
        log.error "Cannot find bootstrap.sh for $1"
        return 1
    }
    __res_path="$__bs_dir/bootstrap.sh"
}

# from https://stackoverflow.com/questions/3338030#answer-7287873
# $1: cmd
# ${@:2} signals to trap
utils.trap_add() {
    trap_add_cmd=$1
    shift || log.error "${FUNCNAME[0]} usage error"
    for trap_add_name in "$@"; do
        trap -- "$( # shellcheck disable=SC2317
            # get existing trap command from output
            extract_trap_cmd() { printf '%s\n' "${3:-:}"; }
            # print existing trap command with newline
            eval "extract_trap_cmd $(trap -p "${trap_add_name}")"
            # print the new trap command
            printf '%s\n' "${trap_add_cmd}"
        )" "${trap_add_name}" || log.error "cannot add to trap ${trap_add_name}"
    done
}

# for debugging
utils.get_stack() {
    STACK=""
    local i message="${1:-""}"
    local stack_size=${#FUNCNAME[@]}
    # to avoid noise we start with 1 to skip the get_stack function
    for ((i = 1; i < stack_size; i++)); do
        local func="${FUNCNAME[$i]}"
        [[ "$func" ]] || func=MAIN
        local linen="${BASH_LINENO[$((i - 1))]}"
        local src="${BASH_SOURCE[$i]}"
        [[ "$src" ]] || src=non_file_source

        STACK+="   at: $func $src:$linen"$'\n'
    done
    echo -n "${message}${STACK}" >&2
}

# Logging ######################################################################
################################################################################
# $1: prefix
# ${@:1} messages
log.__print() {
    local prefix="$1"
    shift
    local indent=""
    if [[ ${LOG_INDENT:-x} =~ ^[[:digit:]]+$ ]]; then
        for _ in $(seq "$LOG_INDENT"); do
            indent+=" "
        done
    fi

    echo -n "${indent}${prefix} "
    echo "$1"
    shift
    indent+="    "

    for line in "$@"; do
        echo "${indent}${line}"
    done
}

# env $INDENT: indent width
# $@: message, printed one per line
log.error() {
    log.__print "[1m[91mERR:[0m" "$@" >&2
}

log.warning() {
    log.__print "[1m[93mWRN:[0m" "$@" >&2
}

log.info() {
    log.__print "[1m[92mINF:[0m" "$@" >&1
}
