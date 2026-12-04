#!/bin/bash
if [[ -n $__DEFINED_UTILS_SH ]]; then return; fi
declare __DEFINED_UTILS_SH=1

# Encryption password typed by the user, asked once per run. Subshells inherit
# it only if it is asked before they start. See bootstrap.prefetch_passwd.
declare -g __BDM_PASSWD=''

# When sudo last ran without asking (EPOCHSECONDS), to skip checking it again
# for a while. Subshells inherit it if sudo is authenticated before they start.
declare -g __BDM_SUDO_TIME=0

# Appended to the log line of an operation run (partly) as root, decided by
# the operation itself, e.g. `log.inf "... OK${why:+$__BDM_ROOT_TAG}"`
declare -g __BDM_ROOT_TAG=$' \033[94m[root]\033[0m'

# Root permission ##############################################################
################################################################################

# Make sure sudo runs without asking password. If will ask, print why first.
# $@: Reasons, one per line (what needs root permission)
utils.sudo_auth() {
    [[ $((EPOCHSECONDS - __BDM_SUDO_TIME)) -ge 60 ]] || return 0
    sudo -n true 2>/dev/null || {
        log.inf "Root permission needed to:" "$@" >&2
        sudo -v || { log.err "Failed to get root permission." && return 1; }
    }
    __BDM_SUDO_TIME="$EPOCHSECONDS"
}

# Run a command as root (with sudo)
# $@: Command to run
utils.sudo() {
    utils.sudo_auth "$*" || return 1
    sudo "$@"
}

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
    # Fast path: without quotes, this is splitting on spaces (no globbing)
    [[ $string == *[\"\']* ]] || {
        local - IFS=' ' && set -o noglob
        # shellcheck disable=SC2206
        __res_ref=($string)
        return 0
    }
    local str='' q='' c='' i=0 # str: current string, q: quote char, c: current char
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
    [[ -z $q ]] || { log.err "Error parsing '$str'." && return 1; }
}

# $1: Dotfile name
# $2: Result variable name
# shellcheck disable=SC2178
utils.canonical_pkg_name() {
    local -n __res_ref="$2"
    __res_ref="${1//[^a-zA-Z0-9_]/_}"
}

# $1: path to the file
# print: file hash
utils.hash_file() {
    local md5
    read -r md5 _ <<<"$(md5sum "$1")"
    echo "${md5[0]}"
}

# Entries of a directory (hidden ones too) as paths relative to it, sorted.
# $1: Directory
# $2: Result array
# shellcheck disable=SC2064
utils.list_dir_entries() {
    local -n __entries_ref="$2"
    local __dir="${1%/}" __path=''
    local __shopt='' && utils.shopt_save __shopt globstar dotglob nullglob failglob
    trap "$__shopt trap - RETURN" RETURN
    shopt -s globstar dotglob nullglob && shopt -u failglob
    __entries_ref=()
    # ('dir/**' includes 'dir/')
    for __path in "$__dir"/**; do
        [[ "$__path" == "$__dir/" ]] || __entries_ref+=("${__path#"$__dir"/}")
    done
}

# Filter entries of a directory: it reads the entries (utils.list_dir_entries)
# one per line, prints the ones to keep. Lines that are not entries are ignored.
# $1: Directory
# $2: Filter command (empty or 'cat': keep all)
# $3: Result array
utils.filter_dir_entries() {
    local -n __kept_ref="$3"
    local -a __all=()
    utils.list_dir_entries "$1" __all
    [[ -n "$2" && "$2" != cat && ${#__all[@]} -gt 0 ]] ||
        { __kept_ref=("${__all[@]}") && return 0; }
    local __out='' __line='' __e=''
    __out="$(printf '%s\n' "${__all[@]}" | utils.run_filter "$2")" || {
        log.err "Filter '$2' on '$1' failed, using 'cat' instead"
        __kept_ref=("${__all[@]}") && return 0
    }
    local -A __keep=()
    while IFS= read -r __line; do __keep["_$__line"]=true; done <<<"$__out"
    __kept_ref=()
    for __e in "${__all[@]}"; do
        ! "${__keep["_$__e"]:-false}" || __kept_ref+=("$__e")
    done
}

# Build a view of a directory with only the entries kept by a filter for diff
# $1: Directory
# $2: Filter command
# $3: View directory to create (must not exist)
utils.filtered_dir_view() {
    local dir="${1%/}" view="$3" e='' a=''
    [[ "${dir:0:1}" == / ]] || dir="$PWD/$dir"
    local -a all=() kept=() drop=()
    local -A keep=() needed=()
    utils.list_dir_entries "$dir" all
    utils.filter_dir_entries "$dir" "$2" kept
    for e in "${kept[@]}"; do
        keep["_$e"]=true
        # Ancestors of a kept entry stay
        a="$e" && while [[ "$a" == */* ]]; do
            a="${a%/*}" && needed["_$a"]=true
        done
    done
    for e in "${all[@]}"; do
        "${keep["_$e"]:-false}" || "${needed["_$e"]:-false}" ||
            drop+=("$view/$e")
    done
    cp -rs -- "$dir" "$view" 2>/dev/null
    [[ -d "$view" ]] || { log.err "Failed to create '$view'." && return 1; }
    [[ ${#drop[@]} -eq 0 ]] || rm -rf -- "${drop[@]}"
}

# $1: directory 1
# $2: directory 2
# $3: Filter of their entries (utils.filter_dir_entries), may be empty
# return: 0 if they are the same, 1 otherwise
utils.compare_directories() {
    local dir1="${1%/}" dir2="${2%/}" path1='' path2='' rel='' i=0
    local -a list1=() list2=() files1=() files2=()
    utils.filter_dir_entries "$dir1" "${3:-}" list1
    utils.filter_dir_entries "$dir2" "${3:-}" list2

    # Same entries (both sorted), of the same types
    [[ ${#list1[@]} -eq ${#list2[@]} ]] || return 1
    for ((i = 0; i < ${#list1[@]}; ++i)); do
        rel="${list1[i]}"
        [[ "$rel" == "${list2[i]}" ]] || return 1
        path1="$dir1/$rel" path2="$dir2/$rel"
        [[ -f "$path1" && -f "$path2" ]] ||
            [[ -d "$path1" && -d "$path2" ]] || return 1
        [[ ! -f "$path2" ]] || files1+=("$path1") files2+=("$path2")
    done

    # Test path1 == path2 for files (hashed in batches)
    local -A hashes1=() hashes2=()
    local hash_1='' hash_2=''
    cache.hash_files hashes1 "${files1[@]}"
    cache.hash_files hashes2 "${files2[@]}"
    for ((i = 0; i < ${#files1[@]}; ++i)); do
        path1="${files1[i]}" path2="${files2[i]}"
        # (Keys of cache.hash_files are absolute paths)
        [[ "${path1:0:1}" == / ]] || path1="$PWD/$path1"
        [[ "${path2:0:1}" == / ]] || path2="$PWD/$path2"
        hash_1="${hashes1["$path1"]}" hash_2="${hashes2["$path2"]}"
        # Files omitted from the batch (e.g. unreadable) are hashed one by one
        [[ -v hashes1["$path1"] ]] || cache.hash_file "${files1[i]}" hash_1
        [[ -v hashes2["$path2"] ]] || cache.hash_file "${files2[i]}" hash_2
        [[ "$hash_1" == "$hash_2" ]] || return 1
    done
    return 0
}

# Make a `diff` command's automatic coloring (`--color`, `--color=auto`)
# unconditional (`--color=always`), for output that is buffered before it
# reaches the terminal. Other commands are kept as they are.
# $1: Name of the command string
utils.diff_color_always() {
    local -n __diff_ref="$1"
    local -a __words=()
    local __i=0
    read -ra __words <<<"$__diff_ref"
    [[ "${__words[0]##*/}" == diff ]] || return 0
    for ((__i = 1; __i < ${#__words[@]}; ++__i)); do
        [[ "${__words[__i]}" != --color && "${__words[__i]}" != --color=auto ]] ||
            __words[__i]=--color=always
    done
    __diff_ref="${__words[*]}"
}

# The parent directory of a path, like `dirname` but without forking
# (trailing slashes ignored; 'a' -> '.', '/a' and '/' -> '/')
# $1: Path
# $2: Result string name
utils.dirname() {
    local -n __dn_ref="$2"
    local __p="$1"
    while [[ "$__p" == */ ]]; do __p="${__p%/}"; done
    [[ -n "$__p" || -z "$1" ]] || { __dn_ref=/ && return 0; }
    [[ "$__p" == */* ]] || { __dn_ref=. && return 0; }
    __p="${__p%/*}"
    while [[ "$__p" == */ ]]; do __p="${__p%/}"; done
    __dn_ref="${__p:-/}"
}

# Generate a random uuid without forking
# $1: Result string name
utils.gen_uuid() {
    local -n __uuid_ref="$1"
    [[ ! -r /proc/sys/kernel/random/uuid ]] ||
        { read -r __uuid_ref </proc/sys/kernel/random/uuid && return 0; }
    local C='89ab' B=0 N=0 __uuid=''
    for ((N = 0; N < 16; ++N)); do
        B="$((RANDOM % 256))"
        case "$N" in
        6) printf -v __uuid '%s4%x' "$__uuid" "$((B % 16))" ;;
        8) printf -v __uuid '%s%c%x' "$__uuid" "${C:RANDOM%${#C}:1}" "$((B % 16))" ;;
        3 | 5 | 7 | 9) printf -v __uuid '%s%02x-' "$__uuid" "$B" ;;
        *) printf -v __uuid '%s%02x' "$__uuid" "$B" ;;
        esac
    done
    __uuid_ref="$__uuid"
}

declare -gA __BDM_UIDS=()

# Resolve user name or uid to a numeric uid, results are memoized.
# $1: User name or uid
# $2: Result variable name
# return: 1 if user not found
# shellcheck disable=SC2178 disable=SC2179
utils.resolve_uid() {
    local -n __res_ref="$2"
    [[ -v __BDM_UIDS["$1"] ]] || {
        local __uid=''
        __uid="$(id -u -- "$1" 2>/dev/null)" || return 1
        __BDM_UIDS["$1"]="$__uid"
    }
    __res_ref="${__BDM_UIDS["$1"]}"
}

declare -gA __BDM_GIDS=()

# Resolve group name or gid to a numeric gid, results are memoized.
# $1: Group name or gid
# $2: Result variable name
# return: 1 if group not found
# shellcheck disable=SC2178 disable=SC2179
utils.resolve_gid() {
    local -n __res_ref="$2"
    [[ -v __BDM_GIDS["$1"] ]] || {
        local __gid='' __entry=''
        # getent resolves both group names and numeric gids
        __entry="$(getent group -- "$1" 2>/dev/null)" || return 1
        __gid="${__entry#*:*:}" && __gid="${__gid%%:*}"
        [[ "$__gid" =~ ^[0-9]+$ ]] || return 1
        __BDM_GIDS["$1"]="$__gid"
    }
    __res_ref="${__BDM_GIDS["$1"]}"
}

# Get the definition of an array/dict as `([key]="val" ...)`, the same as the
# part after `name=` in `typeset -p name`, but without forking.
# $1: Array/dict name
# $2: Result string name
# shellcheck disable=SC2178
utils.dict_def() {
    local -n __dd_src="$1" __dd_res="$2"
    # shellcheck disable=SC2124
    __dd_res="${__dd_src[@]@A}"
    # A declared but never assigned array prints without `=...`
    [[ "$__dd_res" == *=* ]] || __dd_res='=()'
    __dd_res="${__dd_res#*=}"
}

# Lexically normalize a path without forking, like `realpath -ms` (collapse
# `//`, `.` and `..`, drop trailing `/`). Absolute paths stay absolute;
# relative paths stay relative to the current directory.
# $1: Path
# $2: Result string name
# Returns 1 (leaving the result untouched) if the result would depend on the
# current directory, i.e. a relative path escaping it with `..`, or for empty
# paths and paths containing newlines.
utils.normalize_path() {
    local __np_path="$1" __np_part=''
    local -a __np_parts=() __np_out=()
    [[ -n "$__np_path" && "$__np_path" != *$'\n'* ]] || return 1
    IFS=/ read -ra __np_parts <<<"$__np_path"
    for __np_part in "${__np_parts[@]}"; do
        case "$__np_part" in
        '' | .) ;;
        ..)
            [[ ${#__np_out[@]} -gt 0 ]] || {
                [[ "${__np_path:0:1}" == / ]] || return 1
                continue
            }
            unset '__np_out[-1]'
            ;;
        *) __np_out+=("$__np_part") ;;
        esac
    done
    local -n __np_res="$2"
    local IFS=/
    [[ "${__np_path:0:1}" != / ]] || { __np_res="/${__np_out[*]}" && return 0; }
    __np_res="${__np_out[*]}"
    __np_res="${__np_res:-.}"
}

# Get the body of a function, without the header and braces.
# $1: Function name
# $2: Result string name
# shellcheck disable=SC2178
utils.func_body() {
    local -n __res_ref="$2"
    __res_ref="$(declare -f "$1")" || return 1
    __res_ref="${__res_ref#*$'\n'}" # Remove 'name () '
    __res_ref="${__res_ref#*$'\n'}" # Remove '{ '
    __res_ref="${__res_ref%$'\n'*}" # Remove '}'
}

# Save shell options without forking (unlike `$(shopt -p ...)`).
# $1: Result string name, stores commands to restore the options, each ends with ';'
# ${@:2}: shopt option names
# shellcheck disable=SC2178 disable=SC2179
utils.shopt_save() {
    local -n __res_ref="$1" && shift
    __res_ref=''
    local __opt=''
    for __opt in "$@"; do
        shopt -q "$__opt" || { __res_ref+="shopt -u $__opt;" && continue; }
        __res_ref+="shopt -s $__opt;"
    done
}

# Repos found by the last utils.get_repo_names, and the root they are in
declare -g __BDM_REPOS_ROOT=''
declare -ga __BDM_REPOS=()

# Get Repos (dirs) in the dotfile root.
# $1: Result array
# shellcheck disable=SC2064 disable=SC2178
utils.get_repo_names() {
    local -n __res_ref="$1"
    __res_ref=()

    local __shopt='' && utils.shopt_save __shopt nullglob dotglob failglob
    trap "$__shopt trap - RETURN" RETURN
    shopt -s nullglob
    shopt -u failglob dotglob
    local -a dotfile_dirs=("$BDM_DOTFILE_ROOT"/*/)

    local dir=''
    for dir in "${dotfile_dirs[@]}"; do
        dir="${dir%/}"
        __res_ref+=("${dir##*/}")
    done
    __BDM_REPOS_ROOT="$BDM_DOTFILE_ROOT" && __BDM_REPOS=("${__res_ref[@]}")
}

# Find the directory of the dotfile
# $1: name of the dotfile
# $2: (optional) name of the result string
# return: 1 if not found, 0 otherwise
utils.find_dotfile_dir() {
    [[ "$__BDM_REPOS_ROOT" != "$BDM_DOTFILE_ROOT" ]] ||
        ! utils.__find_dotfile_dir_in "$1" "${2:-}" "${__BDM_REPOS[@]}" ||
        return 0
    local -a __repos=()
    utils.get_repo_names __repos
    utils.__find_dotfile_dir_in "$1" "${2:-}" "${__repos[@]}"
}

# $1: name of the dotfile
# $2: name of the result string, or empty
# ${@:3}: repos to look in, in order
utils.__find_dotfile_dir_in() {
    [[ -z $2 ]] || local -n __res_path="$2"
    local __repo=''
    for __repo in "${@:3}"; do
        [[ -f "$BDM_DOTFILE_ROOT/$__repo/$1/bootstrap.sh" ]] || continue
        [[ -z $2 ]] || __res_path="$BDM_DOTFILE_ROOT/$__repo/$1"
        return 0
    done
    return 1
}

# Warn about dotfiles that share a name across repos. The first one found wins.
# Also warn about different same canonical name (e.g. `a-b` vs `a.b`), and
# about names of phony tags (all, old, new), which hide such dotfiles.
# return: 1 if any conflict is found, 0 otherwise
utils.check_duplicate_dotfiles() {
    local -a repo_names=() bs_files=()
    utils.get_repo_names repo_names

    local __shopt='' && utils.shopt_save __shopt nullglob dotglob failglob
    shopt -s nullglob dotglob && shopt -u failglob
    local repo=''
    for repo in "${repo_names[@]}"; do
        bs_files+=("$BDM_DOTFILE_ROOT/$repo/"*/bootstrap.sh)
    done
    eval "$__shopt"

    local -A seen=() seen_c=()
    local bs='' dir='' df='' c_name='' ret=0
    for bs in "${bs_files[@]}"; do
        dir="${bs%/bootstrap.sh}" && df="${dir##*/}"
        [[ -z "${seen["$df"]}" ]] || {
            log.wrn "Duplicate dotfile '$df': " \
                "using '${seen["$df"]}', ignoring '$dir'."
            ret=1 && continue
        }
        seen["$df"]="$dir"
        [[ ! "$df" =~ ^(all|old|new)$ ]] || {
            log.wrn "Dotfile '$dir' can't be selected: '$df' is a phony tag, rename it."
            ret=1
        }
        utils.canonical_pkg_name "$df" c_name
        [[ -z "${seen_c["$c_name"]}" ]] || {
            log.wrn "Dotfiles '${seen_c["$c_name"]}' and '$dir' share the " \
                "variable prefix 'CONF__${c_name}__', rename one of them."
            ret=1 && continue
        }
        seen_c["$c_name"]="$dir"
    done
    return "$ret"
}

# find path to the bootstrap.sh of the dotfile
# $1: name of the dotfile
# $2: name of the result string
# return: 1 if not found
utils.find_bootstrap_sh() {
    local __bs_dir=''
    local -n __res_path="$2"
    utils.find_dotfile_dir "$1" __bs_dir || {
        log.err "Cannot find bootstrap.sh for $1"
        return 1
    }
    __res_path="$__bs_dir/bootstrap.sh"
}

# from https://stackoverflow.com/questions/3338030#answer-7287873
# $1: cmd
# ${@:2} signals to trap
utils.trap_add() {
    local trap_add_cmd="$1" trap_add_name=''
    shift || log.err "${FUNCNAME[0]} usage error"
    for trap_add_name in "$@"; do
        trap -- "$( # shellcheck disable=SC2317
            # get existing trap command from output
            extract_trap_cmd() { printf '%s\n' "${3:-:}"; }
            # print existing trap command with newline
            eval "extract_trap_cmd $(trap -p "${trap_add_name}")"
            # print the new trap command
            printf '%s\n' "${trap_add_cmd}"
        )" "${trap_add_name}" || log.err "cannot add to trap ${trap_add_name}"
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

# Read password securely and print it to stdout without '\n' (prompt on stderr)
# $1: Prompt string
# $2: Result variable name that stores the password
# shellcheck disable=SC2178 disable=SC2179
utils.askpass() {
    local prompt="$1" c=''
    local -n __res_ref="$2"
    while IFS='' read -p "$prompt" -r -s -n 1 c; do
        [[ $c != $'\0' ]] || break
        [[ $c != $'\x7f' ]] || {
            [[ "${#__res_ref}" -gt 0 ]] || { prompt=$'' && continue; }
            prompt=$'\b \b' && __res_ref="${__res_ref%?}" && continue
        }
        prompt='*'
        __res_ref+="$c"
    done
    printf %s $'\033[2K\r' >&2
}

# Get the parameters for encryption/decryption
# $1: Name of the variables that store the password
# $2: Name of the variables that store the iterations
utils.get_encrypt_params() {
    local -n __passwd_ref="$1" __iters_ref="$2"

    # Get encryption iterations
    __iters_ref="${CONF__bdm__openssl_iters:-100000}"

    # Get password
    __passwd_ref=''
    [[ -z "$CONF__bdm__openssl_keyfile" ]] || {
        [[ -f "$CONF__bdm__openssl_keyfile" ]] || {
            log.err "Keyfile '$CONF__bdm__openssl_keyfile' does not exist."
            return 1
        }
        __passwd_ref="$(cat "$CONF__bdm__openssl_keyfile")"
    }
    [[ -z "$__passwd_ref" ]] || return 0

    # Ask only once per run
    [[ -z "$__BDM_PASSWD" ]] || { __passwd_ref="$__BDM_PASSWD" && return 0; }
    utils.askpass "Encryption password: " "$1"
    __BDM_PASSWD="$__passwd_ref"
}

# Ask a password typed by the user again before encrypting data with it
# $1: Password
utils.confirm_passwd() {
    [[ -z "$CONF__bdm__openssl_keyfile" ]] || return 0
    local __again=''
    utils.askpass "Confirm encryption password: " __again
    [[ "$__again" == "$1" ]] || {
        log.err "Passwords do not match."
        __BDM_PASSWD=''
        return 1
    }
}

# Check a password against an existing encrypted file before re-encrypting it
# $1: Password
# $2: Encrypted file
utils.check_passwd() {
    utils.decrypt_file "$1" "$2" /dev/null 2>/dev/null || {
        log.err "Wrong password for '$2'."
        __BDM_PASSWD=''
        return 1
    }
}

# $1: Key
# $2: Input file
# $3: Output file name
# $4: Encrypt iters
# See https://security.stackexchange.com/questions/3959
utils.encrypt_file() {
    local key="$1" infile="$2" outfile="$3" iters="$4"
    command -v openssl >/dev/null || { log.err "openssl not found" && return 1; }
    [[ -e "$infile" ]] || { log.err "Input file '$infile' does not exist" && return 1; }
    { echo -n "i=$iters" | base64 -w0 && echo -n ':' &&
        openssl enc -aes-256-cbc -base64 -A -iter "$iters" -pbkdf2 \
            -pass file:<(builtin printf %s "$key") \
            -in "$infile"; } >"$outfile"
}

# $1: Key
# $2: Input file
# $3: Output file name
# Note: The out file will be overwritten if it exists,
# and will be deleted if decryption fails, regardless of its previous status.
utils.decrypt_file() {
    local key="$1" infile="$2" outfile="$3" params='' iters='' fd='' ret=0
    command -v openssl >/dev/null || { log.err "openssl not found" && return 1; }
    [[ -e "$infile" ]] || { log.err "Input file '$infile' does not exist" && return 1; }
    # Make a file descriptor to support both file and pipe, closed on return
    exec {fd}<"$infile" || { log.err "Cannot read '$infile'" && return 1; }
    # shellcheck disable=SC2064
    trap "exec $fd<&-; trap - RETURN" RETURN
    # Readonly necessary params ($fd is a pipe, we cannot read twice)
    IFS= read -r -d ':' params <&"$fd"
    { params="$(printf %s "$params" | base64 -d -w0 2>/dev/null)" &&
        [[ "$params" =~ ^i=([0-9]+)$ ]] && iters="${BASH_REMATCH[1]}"; } ||
        { log.err "Cannot read encryption parameters" && return 1; }
    [[ "$iters" -gt 0 ]] || { log.err "Invalid iters '$iters'" && return 1; }
    openssl enc -d -aes-256-cbc -base64 -A -iter "$iters" -pbkdf2 \
        -pass file:<(builtin printf %s "$key") \
        -out "$outfile" <&"$fd" || {
        ret=$?
        [[ ! -f "$outfile" ]] || rm -f -- "${outfile:?}"
        return "$ret"
    }
}

# Run command in a clean non-interactive-login shell
# $1: Working directory
# $2: (optional) package name, to import package-specific variables
# $3: (optional) Fail message
# input: command to run
# return: return code of the command
# See: https://unix.stackexchange.com/a/291910
# shellcheck disable=SC2064
utils.clean_run() {
    pushd "$1" >/dev/null || return 1
    local return_trap="popd >/dev/null || return 1"
    trap "$return_trap; trap - RETURN" RETURN
    [[ -z "$2" ]] || {
        local created=false
        bootstrap.decrypt_vars_strip_prefix "$2" created || return 1
        ! $created || {
            return_trap+="; bootstrap.remove_decrypt_vars ${2@Q} || return 1"
            trap "$return_trap; trap - RETURN" RETURN
        }
    }
    local __clean_run_res=0
    env -i HOME="$HOME" "/proc/$$/exe" - || __clean_run_res="$?"
    [[ $__clean_run_res -eq 0 || ! "$3" ]] || log.err "$3"
    return "$__clean_run_res"
}

# export parent environmetn variables for hooks (and preludes):
# ${@}: Variable names, or patterns (e.g. 'XDG_*')
utils.import_env() {
    local __pat='' __var=''
    for __pat in "$@"; do
        for __var in "${!__BDM_ENV[@]}"; do
            # shellcheck disable=SC2053 # a pattern
            [[ "$__var" == $__pat ]] || continue
            export "$__var=${__BDM_ENV["$__var"]}"
        done
    done
}

# Util functions exposed to post_(un)install(_all) and deps with method=func
# Print: code to be sourced in the clean_run environment
# $1: Package name. If provided, will import package-specific variables
utils.clean_run_prelude() {
    local pkg_name="$1" c_name=''
    utils.canonical_pkg_name "$pkg_name" c_name
    # Prevent recursive sourcing
    echo "export __BDM_SOURCE='-'"
    # Construct environment
    echo "[[ ! -f /etc/profile    ]] || source /etc/profile"
    echo "[[ ! -f ~/.bash_profile ]] || source ~/.bash_profile"
    echo "[[ ! -f ~/.bash_login   ]] || source ~/.bash_login"
    echo "[[ ! -f ~/.profile      ]] || source ~/.profile"
    echo "[[ ! -f ~/.bashrc       ]] || source ~/.bashrc"
    local var='' # Import bdm global variables
    for var in XCHOME DISTRO; do
        echo "export $var=${!var@Q}"
    done
    # The environment bdm runs in, not exported: preludes import what hooks
    # need with utils.import_env (see templates/init_prelude.sh)
    local -a env_vars=()
    mapfile -t env_vars < <(compgen -e)
    echo "declare -A __BDM_ENV=("
    for var in "${env_vars[@]}"; do
        [[ ! -v "$var" ]] || echo "    [${var@Q}]=${!var@Q}"
    done
    echo ")"
    typeset -fp utils.import_env
    # import package_specific variables
    [[ -z "$pkg_name" ]] || {
        echo "[[ ! -f ${BDM_RUNTIME_DIR@Q}/dvar/${c_name@Q} ]] ||"
        echo "    source ${BDM_RUNTIME_DIR@Q}/dvar/${c_name@Q}"
    }
    # Import the log functions
    typeset -fp log.__print log.err log.wrn log.inf
    # Import user-custom preludes
    local -a preludes=()
    local prelude=''
    utils.prelude_files preludes
    for prelude in "${preludes[@]}"; do
        echo "source ${prelude@Q} || { log.err 'Failed to load '${prelude@Q}; exit 1; }"
    done
}

# User preludes, sourced before hooks and filters
# $1: Result array
utils.prelude_files() {
    local -n __preludes_ref="$1"
    local __shopt='' __f='' && utils.shopt_save __shopt nullglob dotglob failglob
    shopt -s nullglob dotglob && shopt -u failglob
    local -a __files=("$BDM_DOTFILE_ROOT/.prelude/"*.sh)
    eval "$__shopt"
    __preludes_ref=()
    for __f in "${__files[@]}"; do [[ ! -f "$__f" ]] || __preludes_ref+=("$__f"); done
}

# Run an install command's filter with user's preludes loaded
# $1: Filter command
utils.run_filter() (
    local -a preludes=()
    local prelude=''
    utils.prelude_files preludes
    for prelude in "${preludes[@]}"; do
        # shellcheck source=/dev/null
        source "$prelude" >/dev/null </dev/null ||
            { log.err "Failed to load '$prelude'" && exit 1; }
    done
    eval "$1"
)

# Logging ######################################################################
################################################################################
# $1: prefix
# ${@:1} messages
log.__print() {
    local prefix="$1" && shift
    local indent=""
    [[ ! ${LOG_INDENT:-x} =~ ^[[:digit:]]+$ ]] ||
        printf -v indent '%*s' "$LOG_INDENT" ''

    # First line
    echo -n "${indent}${prefix} "
    echo "$1" && shift

    # Following lines
    indent+="    "
    local line=''
    for line in "$@"; do echo "${indent}${line}"; done
}

# env $INDENT: indent width
# $@: message, printed one per line
log.err() { log.__print "[1m[91mERR:[0m" "$@" >&2; }
log.wrn() { log.__print "[1m[93mWRN:[0m" "$@" >&2; }
log.inf() { log.__print "[1m[92mINF:[0m" "$@" >&1; }
