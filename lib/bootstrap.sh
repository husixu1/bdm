#!/bin/bash

# shellcheck source=utils.sh
# shellcheck source=distro.sh
# shellcheck source=transaction.sh

bootstrap.__check_install_instructions() {
    local line
    while read -r line; do
        [[ $line =~ ^[[:space:]]+(L|C|T)" " ]] || {
            log.error "Error parsing line '$line' in boostrap:install()"
            return 1
        }
    done <<<"$(typeset -fp bootstrap.install | tail -n +3 | head -n -1)"
}

# Installation wrapper
# shellcheck disable=SC2317
# $1: package root directory
bootstrap.__install() (
    local package_root="$1"
    # shellcheck disable=SC2030
    export LOG_INDENT=4

    # Override commands
    L() { ! "${3:-true}" || transaction.install_link "$package_root" "$1" "$2" "${5:-$(whoami)}" "${6:-$(whoami)}"; }
    C() { ! "${3:-true}" || transaction.install_copy "$package_root" "$1" "$2" "$5" "$6" "$4"; }
    T() { ! "${3:-true}" || transaction.install_template "$package_root" "$1" "$2" "$5" "$6" "$4"; }

    # Change to the dir containing bootstrap.sh so that relative paths
    # can be processed correctly.
    pushd "$package_root" >/dev/null 2>&1 || {
        log.error "Cannot cd into '$package_root'"
        return 1
    }
    {
        transaction.start "$package_root"

        # We cannot directly use the overriden the functions. We need to
        # 1. read the lines with typeset -fp,
        # 2. escape special characters such as `$` and `(`
        # 3. then pass them to bpt,
        # 4. then split with bash. Since the escape, we guarantee that there'll
        #     be no bash substitution /evaluation in the splitting process

        # install, fail fast
        # bootstrap.install
        local line='' failed=false
        while read -r line; do
            [[ $line =~ ^[[:space:]]+(L|C|T)" " ]] || {
                log.error "Error parsing line '$line' in boostrap:install()"
                return 1
            }

            # Escape $ and ` in $line to avoid replacement/subshell execution
            # see https://superuser.com/questions/1066455
            line="${line//'$'/\{\{quote:"\$"\}\'}"
            line="${line//'`'/\{\{quote:"\`"\}\'}"

            # Split string into array
            local -a arr=()
            local -a "arr=($(bpt.main ge <<<"$line"))"

            # Execute command
            "${arr[@]}" || { failed=true && break; }
        done <<<"$(typeset -fp bootstrap.install | tail -n +3 | head -n -1)"

        if $failed; then
            log.info "Rolling back ... "
            transaction.rollback "$package_root" || {
                log.error "Rollback failed, '$package_root' might be left in an unclean state"
                return 1
            }
        else
            # Purge old db and commit it installation is successful
            transaction.purge_leftovers "$package_root"
            transaction.commit "$package_root"
        fi
    }
    popd >/dev/null 2>&1 || {
        log.error "Cannot exit from '$package_root'"
        return 1
    }
    unset LOG_INDENT
)

# $1: package root directory
bootstrap.__uninstall() (
    local package_root="$1"
    # shellcheck disable=SC2031
    export LOG_INDENT=4

    pushd "$package_root" >/dev/null 2>&1 || {
        log.error "Cannot cd into '$package_root'"
        return 1
    }
    {
        transaction.start "$package_root"
        transaction.purge_leftovers "$package_root"
        transaction.commit "$package_root"
    }
    popd >/dev/null 2>&1 || {
        log.error "Cannot exit from '$package_root'"
        return 1
    }
    unset LOG_INDENT
)
