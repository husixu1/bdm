#!/bin/bash
# shellcheck source=boostrap.sh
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
# shellcheck disable=SC2317 disable=SC2030
# $1: package root directory
dotfile.__install() (
    export LOG_INDENT=4
    local pkg_root="$1"
    local pkg_name
    pkg_name="$(basename "$1")"

    # Partially instantiate dotfile.__exec_cmd
    dotfile.__exec_cmd_wrap() { dotfile.__exec_cmd "$pkg_root" "$@"; }

    # Change to the dir containing bootstrap.sh to process relative paths
    pushd "$pkg_root" >/dev/null 2>&1 || return 1
    trap "popd >/dev/null || exit 1
        unset LOG_INDENT
        unset -f dotfile.__exec_cmd_wrap
        trap - RETURN" RETURN

    transaction.start "$pkg_name" || {
        log.err "Failed to start transaction '$pkg_name'"
        return 1
    }

    # Perform installation
    local line='' failed=false
    while read -r line; do
        bootstrap.parse_install "$pkg_name" "$line" dotfile.__exec_cmd_wrap || {
            failed=true
            break
        }
    done <<<"$(typeset -fp dotfile.install | tail -n +3 | head -n -1)"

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
        transaction.purge_leftovers "$pkg_name" || {
            log.err "Failed to cleanup leftovrs for '$pkg_name'"
            return 1
        }
    fi
)

# $1: package root directory
# shellcheck disable=SC2031
dotfile.__uninstall() (
    export LOG_INDENT=4
    local pkg_root="$1" pkg_name=''
    pkg_name="$(basename "$pkg_root")"

    # Change to pkg_root if possible
    [[ ! -d "$pkg_root" ]] ||
        ! pushd "$pkg_root" >/dev/null 2>&1 ||
        trap "popd >/dev/null || exit 1
            unset LOG_INDENT
            trap - RETURN" RETURN

    # Package_root might be missing, but that shouldn't affect unintsall
    transaction.start "$pkg_name"
    if transaction.uninstall "$pkg_name"; then
        transaction.commit "$pkg_name"
        transaction.purge_leftovers "$pkg_name"
    else
        transaction.rollback "$pkg_name"
    fi

    unset LOG_INDENT
)
