#!/bin/bash

# shellcheck source=utils.sh
# shellcheck source=cache.sh
# shellcheck disable=SC2178

# Ask for confirmation
# $1: true to skip asking (--yes)
# $2: default answer, Y or N
bdm.__confirm() {
    ! "$1" || return 0
    local ans=''
    [[ "$2" == Y ]] || {
        read -r -p "Proceed? [y/N]: " ans
        [[ "$ans" == [yY] ]]
        return
    }
    read -r -p "Proceed? [Y/n]: " ans
    [[ "$ans" != [nN] ]]
}

# Decide Why installing a dotfile needs root permission
# $1: Dotfile name
# $2: Dotfile dir
# $3: Name of the result array, reasons are appended to it
# shellcheck disable=SC2034 disable=SC2064
bdm.__install_root_reasons() {
    local df_name="$1" df_dir="$2"
    local -n __reasons_ref="$3"
    local -a cmds=() defs=() paths=()
    cache.dotfile_install_cmds "$df_dir" cmds || return 1
    local -A db=() installed=() hashes=() # installed: target -> record def
    [[ ! -f "$BDM_DB_DIR/$df_name.db" ]] || {
        db.load "$BDM_DB_DIR/$df_name.db" db || return 1
        transaction.db_non_meta_records db defs
    }
    local def='' entry='' src='' tgt='' uid='' gid='' why=''
    for def in "${defs[@]}"; do
        local -A rec="$def"
        installed["${rec[target]}"]="$def"
        src="${rec[source]}" && [[ "$src" == /* ]] || src="$df_dir/$src"
        paths+=("${rec[target]}" "$src"
            "$BDM_PERSIST_DIR/$df_name/${rec[src_cache]}"
            "$BDM_PERSIST_DIR/$df_name/${rec[tgt_cache]}")
    done
    # Hash the files to compare at once, and don't stat them again
    cache.hash_files hashes "${paths[@]}"
    cache.assume_ro
    trap "cache.assume_rw; trap - RETURN" RETURN

    for entry in "${cmds[@]}"; do
        local -A cmd="$entry"
        src="${cmd[src]}" tgt="${cmd[tgt]}"
        [[ "$src" == /* ]] || src="$df_dir/$src"
        [[ "$tgt" == /* ]] || tgt="$df_dir/$tgt"
        utils.normalize_path "$tgt" tgt || continue
        def="${installed["$tgt"]:-}"
        unset "installed[$tgt]"
        # Unchanged installed targets are left as is. Unreadable ones are
        # assumed changed (reading them needs root too)
        [[ -z "$def" ]] || {
            local -A rec="$def"
            case "${cmd[cmd]}" in
            L) ! transaction.link_correctly_installed "$src" "$tgt" ;;
            *) ! { [[ -r "$tgt" && -r "$src" ]] &&
                transaction.check_cache \
                    "$df_name" "$tgt" "${rec[tgt_cache]}" "${cmd[filter]}" &&
                transaction.check_cache \
                    "$df_name" "$src" "${rec[src_cache]}" "${cmd[filter]}"; } ;;
            esac
        } || continue
        utils.resolve_uid "${cmd[uid]}" uid || uid="${cmd[uid]}"
        utils.resolve_gid "${cmd[gid]}" gid || gid="${cmd[gid]}"
        transaction.root_reason "$tgt" "$uid" "$gid" why
        [[ -z "$why" ]] || __reasons_ref+=("$df_name: $why")
    done

    # Installed targets to remove
    for tgt in "${!installed[@]}"; do
        transaction.root_reason "$tgt" '' '' why
        [[ -z "$why" ]] || __reasons_ref+=("$df_name: $why")
    done
}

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
        -f | --force) __options_ref['force']=true ;;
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

# Warn about the arguments that match no dotfile or tag
# $1: true to also accept names of installed dotfiles (whose source may be gone)
# ${@:2}: Dotfiles or tags, as given to cache.filter_valid_dotfiles
bdm.__warn_unmatched() {
    local installed_ok="$1" arg='' && shift
    local -a unmatched=()
    cache.unmatched_args unmatched "$@"
    for arg in "${unmatched[@]}"; do
        local -a installed=()
        ! "$installed_ok" || cache.filter_valid_installed_dbs installed "$arg"
        [[ ${#installed[@]} -eq 0 ]] || continue
        log.wrn "'$arg' matches no dotfile or tag, skipped."
    done
}

# Sort dotfiles so that their dotfile dependencies (D) come first, otherwise
# by name, keeping only the given ones. Missing dependencies are ignored.
# $1: Result array
# ${@:2}: Dotfiles
bdm.__sort_by_deps() {
    local -n __by_deps_ref="$1" && shift
    local -a __names=() __order=()
    local -A __state=() __requested=()
    local __df='' __loop=false
    mapfile -t __names < <(printf '%s\n' "$@" | sort)
    for __df in "${__names[@]}"; do
        __requested["$__df"]=true
        bdm.__sort_by_deps_visit "$__df"
    done
    ! "$__loop" || __order=("${__names[@]}")
    __by_deps_ref=()
    for __df in "${__order[@]}"; do
        ! "${__requested["$__df"]:-false}" || __by_deps_ref+=("$__df")
    done
}

# Visit a dotfile for bdm.__sort_by_deps (uses its __state, __order, __loop)
# $1: Dotfile
bdm.__sort_by_deps_visit() {
    local __df="$1" __dep=''
    case "${__state["$__df"]:-}" in
    done) return 0 ;;
    visiting) __loop=true && return 0 ;;
    esac
    __state["$__df"]='visiting'
    local -a __visit_deps=()
    deps.extract_dotfile_depends "$__df" __visit_deps || :
    for __dep in "${__visit_deps[@]}"; do bdm.__sort_by_deps_visit "$__dep"; done
    __state["$__df"]='done'
    __order+=("$__df")
}

# 'bdm.' namespace avoids function name overwrites
bdm.install() {
    local -A install_options=(
        [depends]="${CONF__bdm__depends:-check}"
        [yes]=false   # skip confirmation
        [force]=false # overwrite conflicting targets
    )
    local -a dotfiles=()
    bdm.__install_parse_options install_options dotfiles "$@" || return

    # Preparation install ######################################################
    # Filter a list of valid dotfiles
    bdm.__warn_unmatched false "${dotfiles[@]}"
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

        # check mode: dotfile dependencies must be installed or installing
        [[ ${install_options[depends]} != 'check' ]] || {
            local -a unmet=()
            deps.check_dotfile_depends unmet "${dotfiles[@]}" || return 1
            [[ ${#unmet[@]} -eq 0 ]] || {
                log.err "Dotfile dependencies not installed:" "${unmet[@]}"
                log.err "Install them too (-i installs them), or skip checking (-s)."
                return 1
            }
        }
    }
    # Dependencies first (already so with 'install')
    [[ ${install_options[depends]} == 'install' ]] ||
        bdm.__sort_by_deps dotfiles "${dotfiles[@]}"

    echo "dotfiles to install: ${dotfiles[*]}"
    local default=Y
    ! "${install_options[force]}" || {
        local msg="Forced: conflicting targets (modified, or not managed by bdm) "
        msg+="will be overwritten, unless they are installed with backups."
        log.wrn "$msg"
        default=N
    }
    bdm.__confirm "${install_options[yes]}" "$default" || return 0

    # Ask for root permission before installing anything, if needed
    local bootstrap_path='' bs_dir='' dotfile=''
    local -a root_reasons=()
    for dotfile in "${dotfiles[@]}"; do
        utils.find_dotfile_dir "$dotfile" bs_dir || continue
        bdm.__install_root_reasons "$dotfile" "$bs_dir" root_reasons || :
    done
    [[ ${#root_reasons[@]} -eq 0 ]] ||
        utils.sudo_auth "${root_reasons[@]}" || return 1

    # Dotfile installation #####################################################
    local -a bootstrap_paths=()
    for dotfile in "${dotfiles[@]}"; do
        log.inf "Installing $dotfile ..."
        utils.find_bootstrap_sh "$dotfile" bootstrap_path ||
            { log.err "Unable to find bootstrap.sh for $dotfile" && return 1; }
        bs_dir="${bootstrap_path%/*}"

        # 1. check for missing dependencies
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
            dotfile.__install "$bs_dir" "${install_options[force]}" || exit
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

# Why removing (or reading) the installed targets needs root permission
# $1: Name of the result array, reasons are appended to it
# $2: remove|read
# ${@:3}: Installed dotfiles
# shellcheck disable=SC2034
bdm.__installed_root_reasons() {
    local -n __reasons_ref="$1"
    local mode="$2" df_name='' def='' tgt='' why='' && shift 2
    for df_name in "$@"; do
        local -A db=()
        local -a defs=()
        db.load "$BDM_DB_DIR/$df_name.db" db || continue
        transaction.db_non_meta_records db defs
        for def in "${defs[@]}"; do
            local -A rec="$def"
            tgt="${rec[target]}" why=''
            [[ "$mode" != remove ]] || transaction.root_reason "$tgt" '' '' why
            # Unreadable, or in a directory that cannot be searched
            [[ "$mode" != read || -r "$tgt" ]] ||
                [[ ! -e "$tgt" && ! (-e "${tgt%/*}" && ! -x "${tgt%/*}") ]] ||
                why="read '$tgt'"
            [[ -z "$why" ]] || __reasons_ref+=("$df_name: $why")
        done
    done
}

# $1: Name of uninstall options dict
# $2: Name of dotfiles array
# ${@:3}: Options and dotfiles
bdm.__uninstall_parse_options() {
    local -n __options_ref="$1" __dotfiles_ref="$2" && shift 2
    while [[ $# -gt 0 ]]; do
        case $1 in
        -y | --yes) __options_ref['yes']=true ;;
        -f | --force) __options_ref['force']=true ;;
        -*) log.err "Option $1 unrecognized" && return 1 ;;
        *) __dotfiles_ref+=("$1") ;;
        esac
        shift
    done
}

bdm.uninstall() {
    local -A uninstall_options=([yes]=false [force]=false)
    local -a args=()
    bdm.__uninstall_parse_options uninstall_options args "$@" || return

    # Installed dotfiles to uninstall: by name or by tag (including phony ones)
    local -a dotfiles=() matched=()
    bdm.__warn_unmatched true "${args[@]}"
    cache.filter_valid_dotfiles matched "${args[@]}"
    cache.filter_valid_installed_dbs dotfiles "${args[@]}" "${matched[@]}"
    [[ "${#dotfiles[@]}" -gt 0 ]] || {
        log.wrn "No dotfile to uninstall..."
        return 0
    }

    # Tags (e.g. 'old') may match many dotfiles: always confirm. Forced
    # uninstall removes modified targets too, so it defaults to no.
    echo "dotfiles to uninstall: ${dotfiles[*]}"
    local default=Y
    ! "${uninstall_options[force]}" || {
        log.wrn "Forced: targets modified since installation will be removed too."
        default=N
    }
    bdm.__confirm "${uninstall_options[yes]}" "$default" || return 0

    # Ask for root permission before removing anything, if needed
    local -a root_reasons=()
    bdm.__installed_root_reasons root_reasons remove "${dotfiles[@]}"
    [[ ${#root_reasons[@]} -eq 0 ]] ||
        utils.sudo_auth "${root_reasons[@]}" || return 1

    local bootstrap_path='' bs_dir='' dotfile=''
    local -a bootstrap_paths=()
    for dotfile in "${dotfiles[@]}"; do
        log.inf "Uninstalling $dotfile ..."

        # uninstall dotfiles (also works if the source dir was deleted)
        dotfile.__uninstall "$dotfile" "${uninstall_options[force]}" || {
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

# $1: Name of list options directory
bdm.__prune_parse_options() {
    local -n __options_ref="$1" && shift
    while [[ $# -gt 0 ]]; do
        case $1 in
        -y | --yes) __options_ref['yes']=true ;;
        -*) log.err "Option $1 unrecognized" && return 1 ;;
        *) log.err "Unexpected argument '$1': prune takes no dotfiles." && return 1 ;;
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
    local -a dbs=("$BDM_DB_DIR"/*) persists=("$BDM_PERSIST_DIR"/*/)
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
        bdm.__confirm "${prune_options[yes]}" N || continue

        rm -rf -- "${BDM_PERSIST_DIR:?}/${db_name:?}"
        rm -f -- "${db:?}"
    done

    # Cached sources/targets left without a db (nothing installed): garbage,
    # a new installation starts without them anyway
    local persist='' name=''
    for persist in "${persists[@]}"; do
        persist="${persist%/}" name="${persist##*/}"
        [[ -d "$persist" && ! -e "$BDM_DB_DIR/$name.db" ]] || continue
        log.wrn "Pruning leftover cache of '$name' ..."
        bdm.__confirm "${prune_options[yes]}" N || continue
        rm -rf -- "${persist:?}"
    done
}

# $1: Name of the collect options dict
# $2: Name of the result array of arguments (dotfiles, tags or files)
# ${@:3}: collect options and arguments
# shellcheck disable=SC2178
bdm.__collect_parse_args() {
    local -n __options_ref="$1" __args_ref="$2" && shift 2
    __options_ref=([add]=false [name]='' [yes]=false [force]=false)

    while [[ $# -gt 0 ]]; do
        case "$1" in
        -a | --add) __options_ref[add]=true ;;
        -n | --name) shift && __options_ref[name]="$1" ;;
        -y | --yes) __options_ref[yes]=true ;;
        -f | --force) __options_ref[force]=true ;;
        -*) log.err "Option $1 unrecognized" && return 1 ;;
        *) __args_ref+=("$1") ;;
        esac
        shift
    done

    ! "${__options_ref[add]}" || [[ "${__options_ref[name]}" ]] || {
        log.err "--add needs the dotfile to add files to (-n <name>)."
        return 1
    }
    "${__options_ref[add]}" || [[ -z "${__options_ref[name]}" ]] || {
        log.err "-n/--name is only used with --add."
        return 1
    }
}

# Add files to an existing dotfile: copy them into its source dir, and add
# a (commented out) copy command for each of them to its bootstrap.sh.
# $1: Dotfile name
# ${@:2}: Files to add
bdm.__collect_add() {
    local df_name="$1" df_dir='' && shift
    utils.find_dotfile_dir "$df_name" df_dir || {
        log.err "Dotfile '$df_name' not found, create it with \`bdm new\` first."
        return 1
    }
    [[ $# -gt 0 ]] || { log.err "No file to add." && return 1; }

    # Check all files before copying any of them
    local file='' src_name='' file_path=''
    local -a cmds=()
    local -A names=()
    for file in "$@"; do
        [[ -e "$file" ]] || { log.err "'$file' does not exist." && return 1; }
        src_name="${file%/}" && src_name="${src_name##*/}"
        [[ ! -e "$df_dir/$src_name" && ! -L "$df_dir/$src_name" ]] || {
            log.err "'$df_dir/$src_name' already exists, not overwriting it."
            return 1
        }
        [[ -z "${names["$src_name"]}" ]] || {
            log.err "'${names["$src_name"]}' and '$file' have the same name."
            return 1
        }
        names["$src_name"]="$file"
    done

    # Copy them. A link (e.g. '~/.vimrc' -> elsewhere) is added by its own
    # path, with the content it points to.
    local -a copied=()
    for file in "$@"; do
        src_name="${file%/}" && src_name="${src_name##*/}"
        log.inf "Adding '$file' to '$df_dir/$src_name'"
        cp -rH -- "$file" "$df_dir/$src_name" || {
            log.err "Failed to copy '$file' to '$df_dir/$src_name'."
            rm -rf -- "${df_dir:?}/${src_name:?}" "${copied[@]}"
            return 1
        }
        copied+=("$df_dir/$src_name")
        file_path="${file%/}" && [[ "$file_path" == /* ]] ||
            file_path="$PWD/$file_path"
        utils.normalize_path "$file_path" file_path
        [[ "$file_path" != "$HOME"/* ]] ||
            file_path="{{HOME}}/${file_path#"$HOME"/}"
        cmds+=("    # C src=${src_name@Q} tgt=${file_path@Q}")
    done

    bdm.__insert_install_cmds "$df_dir/bootstrap.sh" "${cmds[@]}" || return
    bdm.__edit_file "$df_dir/bootstrap.sh"
}

# Insert lines at the end of dotfile.install() (before its closing `}`, the
# first one at the start of a line), or
# append a new dotfile.install() if there is none. A one-line function gets
# them above it, with a warning.
# $1: bootstrap.sh
# ${@:2}: Lines to insert
bdm.__insert_install_cmds() {
    local bs="$1" && shift
    local -a lines=() out=()
    mapfile -t lines <"$bs" || { log.err "Cannot read '$bs'." && return 1; }
    local i=0 start=-1 end=-1
    for ((i = 0; i < ${#lines[@]}; ++i)); do
        ((start < 0)) || [[ ! "${lines[i]}" =~ ^\}[[:space:]]*$ ]] ||
            { end=$i && break; }
        ((start >= 0)) || [[ ! "${lines[i]}" =~ ^[[:space:]]*(function[[:space:]]+)?dotfile\.install[[:space:]]*\( ]] ||
            start=$i
    done

    ((start >= 0)) || {
        out=("${lines[@]}" '' 'dotfile.install() {' "$@" '}')
        printf '%s\n' "${out[@]}" >|"$bs"
        return
    }
    { ((end >= 0)) && [[ "${lines[start]}" != *\}* ]]; } || {
        log.wrn "dotfile.install() is not a multi-line function: the" \
            "commands are added above it, move them into it."
        local -a cmds=("${@#    }")
        out=("${lines[@]:0:start}" "${cmds[@]}" "${lines[@]:start}")
        printf '%s\n' "${out[@]}" >|"$bs"
        return
    }
    out=("${lines[@]:0:end}" "$@" "${lines[@]:end}")
    printf '%s\n' "${out[@]}" >|"$bs"
}

# Whether the source of a copied file or dir is unchanged since installation.
# An encrypted source (`<src>.bdmenc`) without its plaintext is decrypted to
# compare it.
# $1: Dotfile name
# $2: Source path
# $3: Source cache uuid
# $4: Filter
bdm.__collect_src_unchanged() {
    local df_name="$1" src="$2" uuid="$3" filter="$4"
    [[ ! -e "$src" ]] || {
        transaction.check_cache "$df_name" "$src" "$uuid" "$filter"
        return
    }
    [[ -f "$src.bdmenc" ]] || return 1

    local dec="$BDM_RUNTIME_DIR/collect.$BASHPID" ret=0
    bdm.__collect_decrypt "$src" "$dec" || return 1
    transaction.check_cache "$df_name" "$dec" "$uuid" "$filter" || ret=1
    rm -f -- "$dec"
    return "$ret"
}

# Decrypt '<src>.bdmenc' to a private file
# $1: Source path
# $2: Output file
bdm.__collect_decrypt() {
    local passwd='' iters=''
    { : >|"$2" && chmod 600 "$2"; } || return 1
    { utils.get_encrypt_params passwd iters &&
        utils.decrypt_file "$passwd" "$1.bdmenc" "$2"; } || {
        log.err "Failed to decrypt '$1.bdmenc'."
        rm -f -- "$2"
        return 1
    }
}

# Whether the plain text of an encrypted source is out of sync with its
# '<src>.bdmenc', and which one changed since installation.
# $1: Dotfile name
# $2: Source path
# $3: Source cache uuid
# $4: Name of the result string. Set to  '' if not encrypted, no plain text or
#     in sync, 'plain' if plain text changed, 'enc' if encrypted one changed
bdm.__collect_enc_state() {
    local df_name="$1" src="$2" uuid="$3"
    local -n __state_ref="$4"
    __state_ref=''
    [[ -f "$src.bdmenc" && -f "$src" ]] || return 0

    local dec="$BDM_RUNTIME_DIR/collect.$BASHPID" hash_src='' hash_dec=''
    bdm.__collect_decrypt "$src" "$dec" || return 1
    # shellcheck disable=SC2064
    trap "rm -f -- ${dec@Q}; trap - RETURN" RETURN
    cache.hash_file "$src" hash_src && cache.hash_file "$dec" hash_dec || return 1
    [[ "$hash_src" != "$hash_dec" ]] || return 0

    local plain=true enc=true
    transaction.check_cache "$df_name" "$src" "$uuid" '' || plain=false
    transaction.check_cache "$df_name" "$dec" "$uuid" '' || enc=false
    __state_ref=both
    ! "$enc" || __state_ref=plain
    ! "$plain" || __state_ref=enc
}

# Find the installed targets of a dotfile that can be collected, i.e. copies
# whose target changed while their source did not, and encrypted sources whose
# plain text changed, etc. Warns about the others that changed that cannot be
# collected (templates, replaced links, conflicts).
# $1: Dotfile name
# $2: Dotfile dir
# $3: Result array name, stores the records (dict definitions) to collect.
# $4: true to also collect targets whose source changed too (or is missing)
# $5: (optional) Only consider the this (absolute) path or its parent directory.
# shellcheck disable=SC2178
bdm.__collect_plan() {
    local df_name="$1" df_dir="$2" force="$4" only="${5:-}"
    local -n __plan_ref="$3"
    # shellcheck disable=SC2034 # db: read by transaction.db_non_meta_records
    local -A db=()
    db.load "$BDM_DB_DIR/$df_name.db" db || return 1
    local -a defs=()
    transaction.db_non_meta_records db defs

    local def='' src='' tgt=''
    for def in "${defs[@]}"; do
        local -A rec="$def"
        tgt="${rec[target]}" src="${rec[source]}"
        [[ -z "$only" || "$only" == "$tgt" || "$only" == "$tgt"/* ]] || continue
        [[ "$src" == /* ]] || src="$df_dir/$src"
        [[ -e "$tgt" || -L "$tgt" ]] ||
            { log.wrn "$df_name: '$tgt' is missing, skipped." && continue; }

        case "${rec[type]}" in
        link) # Edits through a link already go to the source
            transaction.link_correctly_installed "$src" "$tgt" || {
                log.wrn "$df_name: '$tgt' is no longer a link to '$src', skipped."
                continue
            }
            ;;
        template)
            transaction.check_cache \
                "$df_name" "$tgt" "${rec[tgt_cache]}" "${rec[filter]}" ||
                log.wrn "$df_name: '$tgt' changed, but it is rendered from a" \
                    "template, which cannot be collected. Edit '$src' instead."
            ;;
        file | dir)
            # Target unchanged: the source might still need to be encrypted
            transaction.check_cache \
                "$df_name" "$tgt" "${rec[tgt_cache]}" "${rec[filter]}" &&
                bdm.__collect_plan_enc "$df_name" "$src" "$def" "$force" "$3" &&
                continue
            bdm.__collect_src_unchanged \
                "$df_name" "$src" "${rec[src_cache]}" "${rec[filter]}" || {
                # Both changed: nothing to do if they are the same again
                [[ ! -e "$src" ]] ||
                    ! transaction.copy_correctly_installed \
                        "$src" "$tgt" "${rec[filter]}" ||
                    continue
                "$force" || {
                    local msg="$df_name: both '$tgt' and its source '$src'"
                    msg+=" changed (or the source is missing), skipped."
                    log.wrn "$msg"
                    continue
                }
                rec[forced]=true
                utils.dict_def rec def
            }
            __plan_ref+=("$def")
            continue
            ;;
        esac
        bdm.__collect_plan_enc "$df_name" "$src" "$def" "$force" "$3"
    done
}

# Plan encrypting the source of a record if its plain text changed
# $1: Dotfile name
# $2: Source path (absolute)
# $3: Record (dict definition)
# $4: true to also plan it if '<src>.bdmenc' changed too
# $5: Name of the plan array to append the record to
bdm.__collect_plan_enc() {
    local df_name="$1" src="$2" force="$4"
    local -A rec="$3"
    local -n __enc_plan_ref="$5"
    local enc_state=''
    bdm.__collect_enc_state "$df_name" "$src" "${rec[src_cache]}" enc_state ||
        { log.wrn "$df_name: cannot check '$src.bdmenc', skipped." && return 0; }
    case "$enc_state" in
    plain) ;;
    both)
        "$force" || {
            log.wrn "$df_name: both '$src' and '$src.bdmenc' changed, skipped."
            return 0
        }
        rec[forced]=true
        ;;
    *) return 0 ;; # In sync, or install updates the plain text
    esac
    rec[collect]=encrypt
    local __enc_def=''
    utils.dict_def rec __enc_def
    __enc_plan_ref+=("$__enc_def")
}

# Copy a changed target back to its source, re-encrypt the source if it is
# encrypted, and update the persisted cache, as if it had been installed.
# $1: Dotfile name
# $2: Dotfile dir
# $3: Record (dict definition)
bdm.__collect_one() {
    local df_name="$1" df_dir="$2"
    local -A rec="$3"
    local tgt="${rec[target]}" src="${rec[source]}" uuid="${rec[src_cache]}"
    [[ "$src" == /* ]] || src="$df_dir/$src"
    local cache="$BDM_PERSIST_DIR/$df_name/$uuid" sudo=''

    # Encrypt a source whose plain text changed
    [[ "${rec[collect]}" != encrypt ]] || {
        local passwd='' iters=''
        { utils.get_encrypt_params passwd iters &&
            utils.check_passwd "$passwd" "$src.bdmenc" &&
            utils.encrypt_file "$passwd" "$src" "$src.bdmenc.tmp" "$iters" &&
            mv -f -- "$src.bdmenc.tmp" "$src.bdmenc"; } || {
            log.err "Failed to encrypt '$src' to '$src.bdmenc'."
            rm -f -- "$src.bdmenc.tmp"
            return 1
        }
        # A link's target is its source: it is now in sync, as if installed
        [[ "${rec[type]}" != link ]] || cp -f -- "$src" "$cache" || {
            log.err "Failed to update the cache of '$src'."
            return 1
        }
        log.inf "Encrypt $src --> $src.bdmenc ... OK"
        return 0
    }

    [[ -r "$tgt" ]] || sudo=utils.sudo

    # Directories: replace the source dir with a copy of the target
    [[ "${rec[type]}" != dir ]] || {
        local tmp="$BDM_RUNTIME_DIR/collect.$BASHPID"
        rm -rf -- "$tmp"
        $sudo cp -rT -- "$tgt" "$tmp" ||
            { log.err "Failed to copy '$tgt'." && return 1; }
        [[ -z "$sudo" ]] ||
            utils.sudo chown -R "$EUID:${GROUPS[0]}" -- "$tmp" || return 1
        { rm -rf -- "$src" && cp -rT -- "$tmp" "$src" &&
            rm -rf -- "$cache" && cp -rT -- "$tmp" "$cache"; } || {
            log.err "Failed to update '$src'."
            rm -rf -- "$tmp"
            return 1
        }
        rm -rf -- "$tmp"
        log.inf "Collect $tgt --> $src ... OK${sudo:+$__BDM_ROOT_TAG}"
        return 0
    }

    # Files. Write the source in place (keeps its mode and owner)
    local tmp="$BDM_RUNTIME_DIR/collect.$BASHPID"
    { : >|"$tmp" && chmod 600 "$tmp" && $sudo cat -- "$tgt" >|"$tmp"; } || {
        log.err "Failed to read '$tgt'."
        rm -f -- "$tmp"
        return 1
    }
    [[ ! -f "$src.bdmenc" ]] || {
        local passwd='' iters=''
        { utils.get_encrypt_params passwd iters &&
            utils.check_passwd "$passwd" "$src.bdmenc" &&
            utils.encrypt_file "$passwd" "$tmp" "$src.bdmenc.tmp" "$iters" &&
            mv -f -- "$src.bdmenc.tmp" "$src.bdmenc"; } || {
            log.err "Failed to encrypt '$tgt' to '$src.bdmenc'."
            rm -f -- "$src.bdmenc.tmp" "$tmp"
            return 1
        }
    }
    # An encrypted source's plaintext is only updated if it exists
    local ret=0
    [[ -f "$src.bdmenc" && ! -e "$src" ]] || cat -- "$tmp" >|"$src" || ret=1
    [[ $ret -ne 0 ]] || cp -f -- "$tmp" "$cache" || ret=1
    [[ $ret -eq 0 ]] || log.err "Failed to update '$src'."
    rm -f -- "$tmp"
    [[ $ret -eq 0 ]] || return "$ret"
    local enc=''
    [[ ! -f "$src.bdmenc" ]] || enc=" (re-encrypted)"
    log.inf "Collect $tgt --> $src$enc ... OK${sudo:+$__BDM_ROOT_TAG}"
}

# Collect changes made to installed targets back into their sources (the
# reverse of install). Targets whose source also changed are skipped, and
# templates cannot be collected. With --add, add files to a dotfile instead.
bdm.collect() {
    local -A collect_options=()
    local -a args=()
    bdm.__collect_parse_args collect_options args "$@" || return
    ! "${collect_options[add]}" || {
        bdm.__collect_add "${collect_options[name]}" "${args[@]}"
        return
    }
    [[ ${#args[@]} -gt 0 ]] ||
        { log.wrn "Nothing specified, nothing to collect." && return 0; }

    # Each argument is a dotfile name, a tag (including phony ones, 'all' must
    # be explicit), or an installed file/dir (collected alone, in the dotfile
    # owning it). Names win over files of the same name.
    local -a dotfiles=() onlys=()
    local arg='' path='' dotfile=''
    for arg in "${args[@]}"; do
        local -a matched=() installed=()
        [[ "$arg" == */* ]] || cache.filter_valid_dotfiles matched "$arg"
        [[ ${#matched[@]} -eq 0 ]] || {
            cache.filter_valid_installed_dbs installed "${matched[@]}"
            [[ ${#installed[@]} -gt 0 ]] ||
                log.wrn "'$arg': no installed dotfile, skipped."
            for dotfile in "${installed[@]}"; do
                dotfiles+=("$dotfile") onlys+=('')
            done
            continue
        }
        path="$(realpath -ms -- "$arg")"
        cache.find_installed_dbs_by_tgts installed "$path" || {
            log.wrn "'$arg' is neither a dotfile nor installed by one, skipped."
            continue
        }
        [[ ${#installed[@]} -eq 1 ]] || {
            log.wrn "Multiple dotfiles own '$path' (${installed[*]}), skipped."
            continue
        }
        dotfiles+=("${installed[0]}") onlys+=("$path")
    done
    [[ ${#dotfiles[@]} -gt 0 ]] ||
        { log.wrn "No installed dotfile to collect." && return 0; }

    # Ask for root permission before reading targets, if needed
    local -a root_reasons=() unique_dfs=()
    local -A df_seen=()
    for dotfile in "${dotfiles[@]}"; do
        ! "${df_seen["$dotfile"]:-false}" || continue
        df_seen["$dotfile"]=true && unique_dfs+=("$dotfile")
    done
    bdm.__installed_root_reasons root_reasons read "${unique_dfs[@]}"
    [[ ${#root_reasons[@]} -eq 0 ]] ||
        utils.sudo_auth "${root_reasons[@]}" || return 1

    # Find what to collect (each record once)
    local df_dir='' def='' i=0
    local -a plan=() plan_dfs=() plan_dirs=()
    local -A planned=()
    for ((i = 0; i < ${#dotfiles[@]}; ++i)); do
        dotfile="${dotfiles[i]}"
        utils.find_dotfile_dir "$dotfile" df_dir ||
            { log.wrn "Source of $dotfile not found, skipped." && continue; }
        local -a df_plan=()
        bdm.__collect_plan "$dotfile" "$df_dir" df_plan \
            "${collect_options[force]}" "${onlys[i]:-}" || return 1
        for def in "${df_plan[@]}"; do
            local -A rec="$def"
            ! "${planned["$dotfile/${rec[id]}"]:-false}" || continue
            planned["$dotfile/${rec[id]}"]=true
            plan+=("$def") plan_dfs+=("$dotfile") plan_dirs+=("$df_dir")
        done
    done
    [[ ${#plan[@]} -gt 0 ]] || { log.inf "Nothing to collect." && return 0; }

    local src='' forced=false entry=''
    log.inf "To collect (from --> to):"
    for ((i = 0; i < ${#plan[@]}; ++i)); do
        local -A rec="${plan[i]}"
        src="${rec[source]}"
        [[ "$src" == /* ]] || src="${plan_dirs[i]}/$src"
        entry="${plan_dfs[i]}: ${rec[target]} --> $src"
        [[ "${rec[collect]}" != encrypt ]] ||
            entry="${plan_dfs[i]}: $src --> $src.bdmenc"
        ! "${rec[forced]:-false}" || {
            log.wrn "  $entry (both changed, forced)"
            forced=true && continue
        }
        log.inf "  $entry"
    done
    ! "$forced" ||
        log.wrn "Forced: changes to the destinations marked above will be lost."
    # Sources are overwritten: proceed only if explicitly confirmed
    bdm.__confirm "${collect_options[yes]}" N ||
        { log.inf "Nothing collected." && return 0; }

    for ((i = 0; i < ${#plan[@]}; ++i)); do
        bdm.__collect_one \
            "${plan_dfs[i]}" "${plan_dirs[i]}" "${plan[i]}" || return 1
    done
}
