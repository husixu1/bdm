#!/bin/bash
if [[ -n $__DEFINED_UTILS_SH ]]; then return; fi
declare __DEFINED_UTILS_SH=1

# Dotfiles Related #############################################################
################################################################################


# $1: path to the file
# print: file hash
hash_file() {
    local md5
    read -r md5 _ <<<"$(md5sum "$1")"
    echo "${md5[0]}"
}

# $1: directory 1
# $2: directory 2
# return: 0 if they are the same, 1 otherwise
compare_directories() {
    local dir1 dir2 list1 list2
    dir1="$1"
    dir2="$2"

    shopt -s globstar
    # Test whether two directories have same files
    list1="$(cd "$dir1" && printf "%s\n" **/* | sort)"
    list2="$(cd "$dir2" && printf "%s\n" **/* | sort)"
    [[ "$list1" == "$list2" ]] || {
        shopt -u globstar
        return 1
    }

    for path1 in "$dir1"/**/*; do
        path2="$dir2/$(realpath -ms --relative-to="$dir1" "$path1")"
        # Test existence of path2, and also type(path1) == type(path2)
        [[ -f "path1" && -f "$path2" ]] ||
            [[ -d "$path1" && -d "$path2" ]] || {
            shopt -u globstar
            return 1
        }

        # Test path1 == path2
        if [[ -f "$path2" ]]; then
            [[ $(hash_file "$path1") == $(hash_file "$path2") ]] || {
                shopt -u globstar
                return 1
            }
        fi
    done
    shopt -u globstar
    return 0
}

gen_uuid() {
    if [[ -f /proc/sys/kernel/random/uuid ]]; then
        cat /proc/sys/kernel/random/uuid
    else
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
    fi
}

# find the directory of the dotfile
# $1: name of the dotfile
# print: absolute path to the dotfile dir
# return: 1 if not found
find_dotfile_dir() {
    for dir in "${dotfile_dirs[@]}"; do
        if [[ -d "$dir/$1" && -f "$dir/$1/bootstrap.sh" ]]; then
            echo "$dir/$1"
            return 0
        fi
    done
    return 1
}

# $1: name of the dotfile
# print: absolute path to the dotfile dir
# return: 1 if not found
find_bootstrap_sh() {
    dir=$(find_dotfile_dir "$1") || {
        log:error "Cannot find bootstrap.sh for $1"
        return 1
    }
    echo "$dir/bootstrap.sh"
}

require_and_hold_root_access() {
    # At least `sudo` is needed
    type sudo >/dev/null 2>&1 || {
        log:error "the 'sudo' program is needed for running this script"
        exit 1
    }

    # Require root privilege
    if sudo -v; then
        export ISROOT=true
    else
        log:warning "Require root failed."
        echo "All installation process will be done in user mode."
        echo -n "Those dotfiles that requires root are doomed to fail. Proceed? [y/N]: "
        read -r ans
        if [[ $ans != y ]]; then
            return 1
        fi
        export ISROOT=false
    fi

    # keep sudo credential cache up-to-date
    while true; do
        sleep 5
        sudo -n true
        kill -0 "$$" 2>/dev/null || exit
    done &
    pid=$!

    trap_add "kill -- $pid" SIGINT SIGTERM EXIT
}

# from https://stackoverflow.com/questions/3338030#answer-7287873
# $1: cmd
# ${@:2} signals to trap
trap_add() {
    trap_add_cmd=$1
    shift || log:error "${FUNCNAME[0]} usage error"
    for trap_add_name in "$@"; do
        trap -- "$( # shellcheck disable=SC2317
            # get existing trap command from output
            extract_trap_cmd() { printf '%s\n' "${3:-:}"; }
            # print existing trap command with newline
            eval "extract_trap_cmd $(trap -p "${trap_add_name}")"
            # print the new trap command
            printf '%s\n' "${trap_add_cmd}"
        )" "${trap_add_name}" || log:error "cannot add to trap ${trap_add_name}"
    done
}

# Logging ######################################################################
################################################################################
# $1: prefix
# ${@:1} messages
log:__print() {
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
log:error() {
    log:__print "[1m[91mERR:[0m" "$@" >&2
}

log:warning() {
    log:__print "[1m[93mWRN:[0m" "$@" >&2
}

log:info() {
    log:__print "[1m[92mINF:[0m" "$@" >&1
}
