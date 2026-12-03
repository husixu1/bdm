#!/bin/bash
# shellcheck source=bootstrap.sh
# shellcheck source=transaction.sh

dotfile.__exec_cmd() {
    local pkg_root="$1" cmd="$2" src="$3" tgt="$4"
    local uid="$5" gid="$6" perm="$7" bak="$8" filter="$9"
    case "$cmd" in
    L) transaction.install_link "$pkg_root" "$src" "$tgt" "$uid" "$gid" "$bak" "$filter" ;;
    C) transaction.install_copy "$pkg_root" "$src" "$tgt" "$uid" "$gid" "$perm" "$bak" "$filter" ;;
    T) transaction.install_template "$pkg_root" "$src" "$tgt" "$uid" "$gid" "$perm" "$bak" "$filter" ;;
    esac
}

# Installation wrapper
# shellcheck disable=SC2329 disable=SC2030 disable=SC2064
# $1: package root directory
# $2: (optional) forced install, set to true to force overwrite target
dotfile.__install() (
    export LOG_INDENT=4
    local pkg_root="${1%/}" force="${2:-false}"
    local pkg_name="${pkg_root##*/}"

    # Partially instantiate dotfile.__exec_cmd.
    # args: cmd src tgt uid gid perm bak filter.
    # bak set to 0 (fail on conflict) becomes -1 when forced.
    dotfile.__exec_cmd_wrap() {
        local -a __args=("$@")
        ! "$force" || [[ "${__args[6]}" -ne 0 ]] || __args[6]=-1
        dotfile.__exec_cmd "$pkg_root" "${__args[@]}"
    }

    # Change to the dir containing bootstrap.sh to process relative paths
    pushd "$pkg_root" >/dev/null 2>&1 || return 1
    local return_trap="popd >/dev/null || exit 1
        unset LOG_INDENT
        unset -f dotfile.__exec_cmd_wrap"
    trap "$return_trap; trap - RETURN" RETURN

    # Decrypt variables once for all commands
    local created=false
    bootstrap.decrypt_vars_strip_prefix "$pkg_name" created || return 1
    ! $created || {
        return_trap+=$'\n'"bootstrap.remove_decrypt_vars ${pkg_name@Q}"
        trap "$return_trap; trap - RETURN" RETURN
    }

    transaction.start "$pkg_name" || {
        log.err "Failed to start transaction '$pkg_name'"
        return 1
    }

    # Perform installation
    local line='' body='' failed=false
    local -a lines=()
    utils.func_body dotfile.install body
    while read -r line; do lines+=("$line"); done <<<"$body"
    bootstrap.prerender_cmds "$pkg_name" "${lines[@]}"
    for line in "${lines[@]}"; do
        bootstrap.parse_install "$pkg_name" "$line" dotfile.__exec_cmd_wrap || {
            failed=true
            break
        }
    done

    # Rollback or commit, depending on installation result
    if $failed; then
        log.inf "Rolling back ... "
        transaction.rollback "$pkg_name" ||
            log.err "Rollback failed, '$pkg_name' might be left in an unclean state"
        return 1
    else
        transaction.commit "$pkg_name" || {
            log.err "Failed to commit transaction '$pkg_name'"
            return 1
        }
        # Purge old db and if installation is successful
        transaction.purge_leftovers "$pkg_name" "$force" || {
            log.err "Failed to cleanup leftovers for '$pkg_name'"
            return 1
        }
    fi
)

# $1: dotfile name. The source dir may be deleted, and uninstall will still work.
# $2: (optional) true to also remove targets modified externally
# shellcheck disable=SC2031
dotfile.__uninstall() (
    export LOG_INDENT=4
    local pkg_name="$1" force="${2:-false}" pkg_root=''

    # Change to pkg_root if it still exists
    ! utils.find_dotfile_dir "$pkg_name" pkg_root ||
        ! pushd "$pkg_root" >/dev/null 2>&1 ||
        trap "popd >/dev/null || exit 1
            unset LOG_INDENT
            trap - RETURN" RETURN

    # Package_root might be missing, but that shouldn't affect uninstall
    transaction.start "$pkg_name" || return 1
    transaction.uninstall "$pkg_name" "$force" || {
        transaction.rollback "$pkg_name"
        return 1
    }
    transaction.commit "$pkg_name" || return 1
    transaction.purge_leftovers "$pkg_name" "$force"
)
