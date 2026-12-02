#!/bin/bash

# shellcheck source=utils.sh
# shellcheck source=cache.sh
# shellcheck disable=SC2178

# $1: Name of list options directory
# $2: Name of list dotfiles array
# ${@:3}: Options and dotfiles
bdm.__install_parse_options() {
    local -n __options_ref="$1" __dotfiles_ref="$2" && shift 2

    while [[ $# -gt 0 ]]; do
        case $1 in
        -d | --depends) shift && __options_ref['depends']="$1" ;;
        -s | --skip-depends) __options_ref['depends']='skip' ;;
        -c | --check-depends) __options_ref['depends']='check' ;;
        -i | --install-depends) __options_ref['depends']='install' ;;
        -y | --yes) __options_ref['yes']=true ;;
        -*)
            log.err "Option $1 unrecognized"
            return 1
            ;;
        *) __dotfiles_ref+=("$1") ;;
        esac
        shift
    done

    [[ ' skip check install ' == *" ${__options_ref[depends]} "* ]] || {
        log.err "-d | --depends must be followed by one of skip|check|install"
        return 1
    }
}

# 'bdm.' namesapce avoids function name overwrites
bdm.install() {
    local -A install_options=(
        [depends]="${CONF__bdm__depends:-check}"
        [yes]=false # skip confirmation
    )
    local -a dotfiles=()
    bdm.__install_parse_options install_options dotfiles "$@" || return

    # Preparation install ######################################################
    # Filter a list of valid dotfiles
    cache.filter_valid_dotfiles dotfiles "${dotfiles[@]}" || return
    [[ "${#dotfiles[@]}" -ne 0 ]] || {
        log.wrn "No dotfile to install..."
        return 0
    }

    # Parse dependency graph
    [[ ${install_options[depends]} == 'skip' ]] || {
        # Check for dependency loop, including makedepends
        deps.dependency_loop_detection "${dotfiles[@]}" || {
            log.err "Dependency checking failed"
            return 1
        }

        [[ ${install_options[depends]} != 'install' ]] || {
            # add all dependency to 'dotfiles' and correct their order
            local -a sorted_dotfiles=()
            deps.list_and_sort_dependencies sorted_dotfiles "${dotfiles[@]}" || {
                log.err "Failed to sort dependencies"
                return 1
            }
            dotfiles=("${sorted_dotfiles[@]}")
        }
    }

    echo "dotfiles to install: ${dotfiles[*]}"
    "${install_options[yes]}" || {
        local ans=''
        read -r -p "Proceed? [Y/n]: " ans
        [[ $ans != n ]] || return 0
    }

    # Dotfile installation #####################################################
    local bootstrap_path='' bs_dir='' dotfile=''
    local -a bootstrap_paths=()
    for dotfile in "${dotfiles[@]}"; do
        log.inf "Installing $dotfile ..."
        utils.find_bootstrap_sh "$dotfile" bootstrap_path ||
            { log.err "Unable to find bootstrap.sh for $dotfile" && return 1; }
        bs_dir="${bootstrap_path%/*}"

        # 1. check for misisng dependencies
        [[ ${install_options[depends]} == 'skip' ]] || {
            # 1. check if all dependencies in the 'check' array,
            # if dependency is not met, check if there's a entry in the
            # 'packages' array to install it
            local -a missing_deps=()
            local count_virtual=false
            [[ ${install_options[depends]} != 'install' ]] || count_virtual=true
            deps.check_depends "$dotfile" missing_deps "$count_virtual" || {
                log.err "Unable to meet dependency requirements, aborting... "
                return 1
            }
        }

        # 2. install missing dependencies
        [[ ${#missing_deps[@]} -eq 0 ]] || {
            [[ ${install_options[depends]} != 'check' ]] || {
                log.err "Dependency missing."
                return 1
            }
            # Try to install dependency
            [[ ${install_options[depends]} != 'install' ]] || {
                deps.install_depends "$bs_dir" missing_deps || return

                # Check again if all dependencies are met
                log.inf "Re-checking if all dependency requirements are met ..."
                deps.check_depends "$dotfile" missing_deps "$count_virtual"
                [[ ${#missing_deps[@]} -eq 0 ]] || {
                    log.err "Unable to meet the above dependencies after installing them."
                    log.err "Please check the your $dotfile/bootstrap.sh for errors."
                    return 1
                }
            }
        }

        # 3. install dotfiles. Ask for the password (if needed) before the
        # subshell, so that it is asked once per run, not once per dotfile.
        bootstrap.prefetch_passwd "$dotfile" "$bs_dir" || return 1
        bootstrap_paths+=("$bootstrap_path")
        ( # shellcheck disable=SC2154
            source "$bootstrap_path" >/dev/null || exit
            [[ $(type -t "dotfile.install") == "function" ]] || {
                log.err "In '$bootstrap_path': dotfile.install() not found"
                exit 1
            }
            dotfile.__install "$bs_dir" || exit
        ) || {
            log.wrn "Failed installing $dotfile"
            return 1
        }

        # 4. execute post-install function
        { utils.clean_run "$bs_dir" "${bs_dir##*/}" \
            "$dotfile: Failed to run post_install" || return; } < <(
                utils.clean_run_prelude "$dotfile"
                echo "source ${bootstrap_path@Q} || exit 1"
                echo "[[ \$(type -t 'dotfile.post_install') != function ]] ||"
                echo "    dotfile.post_install || exit"
            )
    done

    # Post-install-all functions
    for bootstrap_path in "${bootstrap_paths[@]}"; do
        bs_dir="${bootstrap_path%/*}" dotfile="${bs_dir##*/}"
        { utils.clean_run "$bs_dir" "$dotfile" \
            "$dotfile: Failed to run post_install_all" || return; } < <(
                utils.clean_run_prelude "$dotfile"
                echo "source ${bootstrap_path@Q} || exit 1"
                echo "[[ \$(type -t 'dotfile.post_install_all') != function ]] ||"
                echo "    dotfile.post_install_all || exit"
            )
    done
}

bdm.uninstall() {
    # Filter a list of valid dotfiles to uninstall
    local -a dotfiles=()
    cache.filter_valid_installed_dbs dotfiles "$@"
    [[ "${#dotfiles[@]}" -gt 0 ]] || {
        log.wrn "No dotfile to uninstall..."
        return 0
    }

    local bootstrap_path='' bs_dir='' dotfile=''
    local -a bootstrap_paths=()
    for dotfile in "${dotfiles[@]}"; do
        log.inf "Uninstalling $dotfile ..."

        # uninstall dotfiles (also works if the source dir was deleted)
        dotfile.__uninstall "$dotfile" || {
            log.wrn "Failed uninstalling $dotfile"
            return 1
        }

        # Source dir deleted: no hooks to run
        utils.find_dotfile_dir "$dotfile" bs_dir || {
            log.wrn "Source of $dotfile not found, skipped its hooks"
            continue
        }
        bootstrap_path="$bs_dir/bootstrap.sh"
        bootstrap_paths+=("$bootstrap_path")

        { utils.clean_run "$bs_dir" "${bs_dir##*/}" \
            "$dotfile: Failed to run post_uninstall" || return; } < <(
                utils.clean_run_prelude "$dotfile"
                echo "source ${bootstrap_path@Q} || exit 0"
                echo "[[ \$(type -t 'dotfile.post_uninstall') != function ]] ||"
                echo "    dotfile.post_uninstall || exit"
            )
    done

    # Post-uninstall-all functions
    for bootstrap_path in "${bootstrap_paths[@]}"; do
        bs_dir="${bootstrap_path%/*}" dotfile="${bs_dir##*/}"
        { utils.clean_run "$bs_dir" "$dotfile" \
            "$dotfile: Failed to run post_uninstall_all" || return; } < <(
                utils.clean_run_prelude "$dotfile"
                echo "source ${bootstrap_path@Q} || exit 0"
                echo "[[ \$(type -t 'dotfile.post_uninstall_all') != function ]] ||"
                echo "    dotfile.post_uninstall_all || exit"
            )
    done
}

bdm.update() {
    # Filter a list of valid dotfiles to uninstall
    local -a dotfiles=()
    cache.filter_valid_installed_dbs dotfiles "$@"

    [[ "${#dotfiles[@]}" -ne 0 ]] || {
        log.wrn "No dotfile to update ..."
        return 0
    }

    bdm.install --yes --skip-depends "${dotfiles[@]}"
}

# $1: Name of list options directory
bdm.__prune_parse_options() {
    local -n __options_ref="$1" && shift
    while [[ $# -gt 0 ]]; do
        case $1 in
        -y | --yes) __options_ref['yes']=true ;;
        -*) log.err "Option $1 unrecognized" && return 1 ;;
        esac
        shift
    done
}

# shellcheck disable=SC2034
bdm.prune() {
    local -A prune_options=(
        [yes]=false
    )
    bdm.__prune_parse_options prune_options "$@" || return

    # Iterate all cache, find all deleted and not installed dotfiles
    local __shopt='' && utils.shopt_save __shopt nullglob dotglob failglob
    shopt -s nullglob dotglob && shopt -u failglob
    local -a dbs=("$BDM_DB_DIR"/*)
    eval "$__shopt"

    local db=''
    for db in "${dbs[@]}"; do
        local db_name="${db##*/}"
        db_name="${db_name%.db}"

        # If nothing left in new_db, remove all cache and return
        local -A tmp_db=()
        db.load "$db" tmp_db
        local -a record_cmds=()
        transaction.db_non_meta_records tmp_db record_cmds

        # Check if dotfile exists or db has remaining entries
        { ! utils.find_dotfile_dir "$db_name" &&
            [[ "${#record_cmds[@]}" -eq 0 ]]; } || continue

        log.wrn "Pruning '$db_name' ..."
        # Interactive prune. --yes to skip confirmation
        "${prune_options[yes]}" || {
            local ans=''
            read -r -p "Proceed? [y/N]: " ans
            [[ $ans == y ]] || continue
        }

        rm -rf -- "${BDM_PERSIST_DIR:?}/${db_name:?}"
        rm -f -- "${db:?}"
    done
}
