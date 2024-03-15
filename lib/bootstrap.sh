#!/bin/bash
# shellcheck source=bpt.sh
# shellcheck source=utils.sh
# shellcheck source=distro.sh

# $1: Dotfile name
# Generated file will be stored in "BDM_RUNTIME_DIR/vars/$1".
# We assume BDM_RC_RESULT does not change during a bdm invokation,
# thus repeated invokation is equivalent to the first invokation.
bootstrap.generate_vars() {
    local df_name="$1"
    local c_name="${df_name//[^a-zA-Z0-9_]/_}" # Canonical df_name
    local vars_file="$BDM_RUNTIME_DIR/vars/$df_name"
    [[ ! -f $vars_file ]] || return 0
    mkdir -p "$(dirname "$vars_file")" || return 1
    : >"$vars_file" || return 1
    (
        # shellcheck source=/dev/null
        source "$BDM_RC_RESULT" || exit
        for var in "${!CONF__@}"; do
            [[ ! $var =~ ^CONF__${c_name}__ ]] || {
                cmd="$(declare -p "$var")"
                echo "${var#"CONF__${c_name}__"}=${cmd#*"$var"=}" >>"$vars_file"
            }
        done
    ) || {
        log.err "$df_name: Internal Error: Failed to parse vars file '$1'."
        return 1
    }
}

# $1: Dotfile name
# $2: Command
# $3: Result array name
# shellcheck disable=SC2317 disable=SC2031
bootstrap.__render_cmd() {
    local df_name="$1" cmd="$2" res_name="$3"

    # Stop pathname expansion
    local cur_opts=''
    cur_opts="$(set +o)"
    set +o noglob
    trap 'eval "$cur_opts"; trap - RETURN' RETURN

    # Generate required variables and render each argument
    bootstrap.generate_vars "$df_name" || return 1
    cmd="$( # shellcheck source=/dev/null
        source "$BDM_RUNTIME_DIR/vars/$df_name" &>/dev/null
        bpt.main generate-eval < <(printf %s "$cmd")
    )" || {
        log.err "$df_name: Error parsing command '$cmd' in '$df_name/bootstrap.sh'"
        return 1
    }

    # Remove trailing ';'
    cmd="${cmd%;}"
    utils.split_args "$cmd" "$res_name"
}

# $1: Dotfile name
# $2: Command
# $3: Result array name
# shellcheck disable=SC2317 disable=SC2031
bootstrap.collect_cmd_vars() {
    local df_name="$1" cmd="$2"
    local -n __res_ref="$3"
    __res_ref=()
    bootstrap.generate_vars "$df_name" || return 1
    local output=''
    output="$( # shellcheck source=/dev/null
        source "$BDM_RUNTIME_DIR/vars/$df_name" &>/dev/null
        bpt.main collect-vars < <(printf %s "$cmd")
        __ret=$? && echo / && exit "$__ret"
    )" || {
        log.err "$df_name: Error collecting vars from '$cmd' in '$df_name/bootstrap.sh'"
        return 1
    }
    mapfile -t __res_ref < <(printf %s "${output%/}")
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

    uid="${uid:-$(id -u)}"
    gid="${gid:-$(id -g)}"
    bak="${bak:-0}"
    cond="${cond:-true}"

    # Determine install condition
    # (anything except true|yes|<non-0 integer> is taken as true)
    [[ "${cond,,}" == true || "${cond,,}" == yes || "$cond" -ne 0 ]] || return 0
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

    # Determine install condition
    # (anything except true|yes|<non-0 integer> is taken as true)
    [[ "${cond,,}" == true || "${cond,,}" == yes || "$cond" -ne 0 ]] || return 0
    "$process_fn" "$cmd" "$check" "$method" "$install"
}
