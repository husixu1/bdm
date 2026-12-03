#!/bin/bash
# shellcheck source=bpt.sh
# shellcheck source=utils.sh
# shellcheck source=distro.sh

# Pre-rendered commands. Maps '<dotfile-name>\x1e<raw-command>' to its rendered result.
# Filled by bootstrap.prerender_cmds to batch template rendering.
declare -gA __BDM_RENDERED=()

# $1: Dotfile name
# $2: (optional) Name of a variable, set to 'true' if this call created the
# decrypted vars file (caller is responsible to remove it), 'false' otherwise.
# Generated file will be stored in "BDM_RUNTIME_DIR/dvar/<canonical-name>".
# We assume BDM_RC_RESULT does not change during a bdm invocation,
# thus repeated invocation is equivalent to the first invocation.
bootstrap.decrypt_vars_strip_prefix() {
    local df_name="$1" c_name='' __dvsp_created=false # Canonical df_name
    local -n __created_ref="${2:-__dvsp_created}"
    __created_ref=false
    utils.canonical_pkg_name "$df_name" c_name
    local vars_file="$BDM_RUNTIME_DIR/vars/$c_name"
    local dvar_file="$BDM_RUNTIME_DIR/dvar/$c_name"
    # If found, assume already decrypted
    [[ ! -f $dvar_file ]] || return 0
    mkdir -p "$BDM_RUNTIME_DIR/dvar/" || return 1
    { : >|"$dvar_file" && chmod 600 "$dvar_file"; } || {
        log.err "$df_name: Failed to create dvar file '$dvar_file' with perm=600."
        return 1
    }
    __created_ref=true
    # No vars file means there's no variable for this package
    [[ -f $vars_file ]] || { : >|"$vars_file" && return 0; }
    # Ask for the password out of the subshell below, so it is asked only once
    bootstrap.prefetch_passwd "$df_name" || {
        rm -f -- "$dvar_file"
        __created_ref=false
        return 1
    }
    ( # shellcheck source=/dev/null
        source "$vars_file" || exit
        for var in "${!CONF__@}"; do
            [[ $var =~ ^CONF__${c_name}__ ]] || continue
            dvar="${var#"CONF__${c_name}__"}"
            (declare "$dvar"="${!var}" && typeset -p "$dvar")
        done >>"$dvar_file"

        passwd='' iters='' dvar='' value=''
        for var in "${!PRIV__@}"; do
            [[ $var =~ ^PRIV__${c_name}__ ]] || continue
            [[ "$passwd" ]] || utils.get_encrypt_params passwd iters || exit
            dvar="${var#"PRIV__${c_name}__"}"
            value="$(utils.decrypt_file "$passwd" \
                <(printf '%s' "${!var}") /dev/stdout)" ||
                { log.err "$df_name: Failed to decrypt '$var'." && exit 1; }
            # In a subshell: $dvar may be named like the variables above
            (declare "$dvar"="$value" && typeset -p "$dvar")
        done >>"$dvar_file"
    ) || {
        rm -f -- "$dvar_file"
        __created_ref=false
        log.err "$df_name: Failed to parse vars for '$1'."
        return 1
    }
}

# Ask for the encryption password in the current shell if dotfile $1 needs it,
# so that it is asked once per run. No-op with a keyfile or already asked.
# $1: Dotfile name
# $2: (optional) Dotfile directory, to also check for encrypted sources
bootstrap.prefetch_passwd() {
    [[ -z "$CONF__bdm__openssl_keyfile" && -z "$__BDM_PASSWD" ]] || return 0
    # shellcheck disable=SC2034 # iters: only filled by get_encrypt_params
    local c_name='' vars='' passwd='' iters=''
    utils.canonical_pkg_name "$1" c_name
    local vars_file="$BDM_RUNTIME_DIR/vars/$c_name"
    [[ ! -f "$vars_file" ]] || IFS= read -r -d '' vars <"$vars_file"
    [[ "$vars" == *"PRIV__${c_name}__"* ]] || {
        [[ -n "$2" ]] || return 0
        local __shopt='' && utils.shopt_save __shopt globstar nullglob dotglob
        shopt -s globstar nullglob dotglob
        local -a encs=("$2"/**/*.bdmenc)
        eval "$__shopt"
        [[ ${#encs[@]} -gt 0 ]] || return 0
    }
    utils.get_encrypt_params passwd iters
}

# $1: Dotfile name
bootstrap.remove_decrypt_vars() {
    local df_name="$1" c_name=''
    utils.canonical_pkg_name "$df_name" c_name
    rm -f -- "${BDM_RUNTIME_DIR:?}/dvar/$c_name" || return 1
}

# Write a document to a private file for bpt to read. `bpt.main` reads a file
# argument directly, but copies stdin with mktemp + cat (2 forks per call).
# The file is reused by later calls from the same process.
# $1: Document
# $2: Result string name (path of the file)
bootstrap.__bpt_infile() {
    local -n __infile_ref="$2"
    __infile_ref="$BDM_RUNTIME_DIR/bpt/in.$BASHPID"
    [[ -d "$BDM_RUNTIME_DIR/bpt" ]] || mkdir --mode 700 "$BDM_RUNTIME_DIR/bpt" || return 1
    printf '%s' "$1" >|"$__infile_ref"
}

# Render multiple commands of a dotfile with a single bpt invocation,
# and cache results in __BDM_RENDERED, for later bootstrap.__render_cmd
# $1: Dotfile name
# ${@:2}: Commands
bootstrap.prerender_cmds() {
    local df_name="$1" c_name='' cmd='' doc='' output='' created=false
    shift && local -a cmds=("$@")
    [[ ${#cmds[@]} -gt 0 ]] || return 0

    # Use the ASCII record separator to separate commands
    local -r RS=$'\x1e'
    for cmd in "${cmds[@]}"; do
        [[ "$cmd" != *"$RS"* ]] || return 0
        doc+="$cmd$RS"
    done

    utils.canonical_pkg_name "$df_name" c_name
    bootstrap.decrypt_vars_strip_prefix "$df_name" created || return 0
    # shellcheck disable=SC2064
    ! $created || trap "bootstrap.remove_decrypt_vars ${df_name@Q}; trap - RETURN" RETURN
    # Ignore errors. Render failure here will be redone individually later.
    local infile=''
    bootstrap.__bpt_infile "$doc" infile || return 0
    output="$( # shellcheck source=/dev/null
        source "$BDM_RUNTIME_DIR/dvar/$c_name" &>/dev/null
        bpt.main generate-eval "$infile" 2>/dev/null
        __ret=$? && echo / && exit "$__ret"
    )" || return 0
    output="${output%/}"

    local -a results=()
    IFS="$RS" read -r -d '' -a results < <(printf '%s\0' "$output")
    # Only trust the result if the number of commands matches
    [[ ${#results[@]} -eq ${#cmds[@]} && "$output" == *"$RS" ]] || return 0
    local i=0
    for ((i = 0; i < ${#cmds[@]}; ++i)); do
        # Mimic the newline-stripping behavior of command substitution
        cmd="${results[i]}"
        while [[ "$cmd" == *$'\n' ]]; do cmd="${cmd%$'\n'}"; done
        __BDM_RENDERED["$df_name$RS${cmds[i]}"]="$cmd"
    done
}

# $1: Dotfile name
# $2: Command
# $3: Result array name
# shellcheck disable=SC2064
bootstrap.__render_cmd() {
    local df_name="$1" cmd="$2" res_name="$3" c_name='' created=false

    # Render with bpt if not pre-rendered
    local key="$df_name"$'\x1e'"$cmd" rendered=''
    [[ -v __BDM_RENDERED["$key"] ]] || {
        # Generate required variables and render the command
        utils.canonical_pkg_name "$df_name" c_name
        bootstrap.decrypt_vars_strip_prefix "$df_name" created || return 1
        ! $created || trap "bootstrap.remove_decrypt_vars ${df_name@Q}; trap - RETURN" RETURN
        local infile=''
        bootstrap.__bpt_infile "$cmd" infile || return 1
        rendered="$( # shellcheck source=/dev/null
            source "$BDM_RUNTIME_DIR/dvar/$c_name" &>/dev/null
            bpt.main generate-eval "$infile"
        )" || {
            log.err "$df_name: Error parsing command '$cmd' in '$df_name/bootstrap.sh'"
            return 1
        }
        __BDM_RENDERED["$key"]="$rendered"
    }
    cmd="${__BDM_RENDERED["$key"]}"

    # Remove trailing ';'
    cmd="${cmd%;}"
    utils.split_args "$cmd" "$res_name"
}

# $1: Dotfile name
# $2: Command (or any template text)
# $3: Result array name
# shellcheck disable=SC2064
bootstrap.collect_cmd_vars() {
    local df_name="$1" cmd="$2" c_name='' created=false
    local -n __res_ref="$3"
    __res_ref=()
    utils.canonical_pkg_name "$df_name" c_name
    bootstrap.decrypt_vars_strip_prefix "$df_name" created || return 1
    ! $created || trap "bootstrap.remove_decrypt_vars ${df_name@Q}; trap - RETURN" RETURN
    local output='' infile=''
    bootstrap.__bpt_infile "$cmd" infile || return 1
    output="$( # shellcheck source=/dev/null
        source "$BDM_RUNTIME_DIR/dvar/$c_name" &>/dev/null
        bpt.main collect-vars "$infile"
        __ret=$? && echo / && exit "$__ret"
    )" || {
        log.err "$df_name: Error collecting vars from '$cmd' in '$df_name/bootstrap.sh'"
        return 1
    }
    mapfile -t __res_ref < <(printf %s "${output%/}")
}

# Whether a command's condition (`cond=`) holds: true or yes (case insensitive),
# or an integer other than 0 (compared as a string). Anything else (false, no,
# 0, empty, other words) skips the command.
# $1: Condition
bootstrap.__cond_true() {
    [[ "${1,,}" == true || "${1,,}" == yes || ("$1" =~ ^-?[0-9]+$ && "$1" != 0) ]]
}

# $1: Dotfile name
# $2: Command. i.e. (L|C|T) src=... dst=... ...
# $3: Process function name. Args will be passed as :
#   <fn> "$cmd" "$src" "$tgt" "$uid" "$gid" "$perm" "$bak" "$filter"
bootstrap.parse_install() {
    local df_name="$1" full_cmd="$2" process_fn="$3"
    [[ ! $full_cmd =~ ^:\;?$ ]] || return 0

    # Render command and check validity
    local -a cmd_args=()
    bootstrap.__render_cmd "$df_name" "$full_cmd" cmd_args || return 1
    local cmd="${cmd_args[0]}" src='' tgt=''
    local uid='' gid='' perm='' bak='' cond='' filter=''
    [[ $cmd =~ ^(L|C|T)$ ]] || {
        log.err "$df_name: Unknown command '$cmd' in '$full_cmd' in dotfile.install()"
        return 1
    }

    local arg=''
    for arg in "${cmd_args[@]:1}"; do
        case "$arg" in
        'src='*) src="${arg#src=}" ;;
        'tgt='*) tgt="${arg#tgt=}" ;;
        'uid='*) uid="${arg#uid=}" ;;
        'gid='*) gid="${arg#gid=}" ;;
        'perm='*) perm="${arg#perm=}" ;;
        'bak='*) bak="${arg#bak=}" ;;
        'filter='*) filter="${arg#filter=}" ;;
        'cond='*) cond="${arg#cond=}" && cond="${cond:-false}" ;;
        *)
            [[ "$src" ]] || { src="$arg" && continue; }
            [[ "$tgt" ]] || { tgt="$arg" && continue; }
            log.err "$df_name: In: \`$full_cmd\`:"
            log.err "$df_name: Unrecognized argument: '$arg'."
            return 1
            ;;
        esac
    done

    [[ -n "$src" ]] || {
        log.err "$df_name: In: \`$full_cmd\`:"
        log.err "$df_name: Source not specified."
        return 1
    }
    [[ -n "$tgt" ]] || {
        log.err "$df_name: In: \`$full_cmd\`:"
        log.err "$df_name: Target not specified."
        return 1
    }
    [[ "$cmd" != L || -z "$perm" ]] || {
        log.err "$df_name: In: \`$full_cmd\`:"
        log.err "$df_name: Link doesn't accept permission."
        return 1
    }

    uid="${uid:-$EUID}"
    gid="${gid:-${GROUPS[0]}}" # Primary gid (bash builtin, no `id -g` fork)
    bak="${bak:-0}"
    cond="${cond:-true}"

    bootstrap.__cond_true "$cond" || return 0
    "$process_fn" "$cmd" "$src" "$tgt" "$uid" "$gid" "$perm" "$bak" "$filter"
}

# $1: Dotfile name
# $2: Command. i.e. T ...
# $3: Process function name. Args will be passed as :
#   <fn> "$cmd" "$tag1" "$tag2" ...
bootstrap.parse_tag() {
    local df_name="$1" full_cmd="$2" process_fn="$3"
    [[ ! $full_cmd =~ ^:\;?$ ]] || return 0

    # Render command and check validity
    local -a cmd_args=()
    bootstrap.__render_cmd "$df_name" "$full_cmd" cmd_args || return 1
    local cmd="${cmd_args[0]}"
    [[ $cmd == T ]] || {
        log.err "$df_name: Unknown command '$cmd' in '$full_cmd' in dotfile.tags()"
        return 1
    }
    local tag=''
    for tag in "${cmd_args[@]:1}"; do
        [[ ! "$tag" =~ ^(all|old|new)$ ]] ||
            log.wrn "$df_name: Tag '$tag' can't be selected (a phony tag), rename it."
    done

    "$process_fn" "${cmd_args[@]}"
}

# $1: Dotfile name
# $2: Command. i.e. (D|E|F|N|V) check=... ...
# $3: Process function name. Args will be passed as :
#   <fn> "$cmd" "$check" "$method" "$install"
bootstrap.parse_dep() {
    local df_name="$1" full_cmd="$2" process_fn="$3"
    [[ ! $full_cmd =~ ^:\;?$ ]] || return 0

    # Render command and check validity
    local -a cmd_args=()
    bootstrap.__render_cmd "$df_name" "$full_cmd" cmd_args || return 1
    local cmd="${cmd_args[0]}" check='' method='' install='' cond=''
    [[ $cmd =~ ^(D|E|F|N|V)$ ]] || {
        log.err "$df_name: Unknown command '$cmd' in '$full_cmd' in dotfile.deps()"
        return 1
    }

    local arg=''
    for arg in "${cmd_args[@]:1}"; do
        case "$arg" in
        'check='*) check="${arg#check=}" ;;
        'method='*) method="${arg#method=}" ;;
        'install='*) install="${arg#install=}" ;;
        'cond='*) cond="${arg#cond=}" && cond="${cond:-false}" ;;
        *)
            [[ -z "$check" ]] || {
                log.err "$df_name: In: \`$full_cmd\`:"
                log.err "$df_name: Unrecognized argument: '$arg'."
                return 1
            }
            check="$arg"
            ;;
        esac
    done

    [[ $check ]] || {
        log.err "In: \`$full_cmd\`:"
        log.err "$df_name: Arg 'check' cannot be empty."
        return 1
    }
    [[ $cmd != D ]] || {
        method=''
        install=''
    }
    [[ $cmd == D ]] || {
        method="${method:-sys}"
        install=${install:-"$check"}
        [[ "$method" =~ ^(sys|aur|user|func)$ ]] || {
            log.err "$df_name: Unrecognized method '$method' in ${cmd_args[*]}."
            return 1
        }
    }
    cond="${cond:-true}"

    bootstrap.__cond_true "$cond" || return 0
    "$process_fn" "$cmd" "$check" "$method" "$install"
}
