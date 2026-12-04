#!/bin/bash
# shellcheck disable=SC1091 disable=SC2178
# shellcheck source=bootstrap.sh
# shellcheck source=utils.sh
# shellcheck source=bpt.sh
# shellcheck source=db.sh

## Transaction functions #######################################################

# Before executing the `install*/purge/clean` commands, `transaction.start`
# should be called to properly clean the residue of last installation.
#
# When all install actions are done, `transaction.commit` should be executed to
# save the entries to $BDM_DB_DIR/<bootstrap-dir-name> file

# $1: function name
# $2: dotfile directory (also passed to $1)
# ${@:2} other function arguments
transaction.__prelude_wrapper() {
    local txn_name="${2:?'Dotfile directory cannot be empty'}" c_name=''
    txn_name="${txn_name%/}" && txn_name="${txn_name##*/}"
    utils.canonical_pkg_name "$txn_name" c_name
    local txn_db_file="$BDM_DB_DIR/$txn_name.db"
    # name of in-memory database for handling transaction
    local old_db="__BDM_TXN_${c_name}_old"
    local new_db="__BDM_TXN_${c_name}_new"
    unset c_name
    "$@"
}

# Wrap all functions prefixed by '__prelude.' with '__prelude_wrapper'
transaction.__wrap_functions() {
    local -a fn_cmd=()
    while read -ra fn_cmd; do
        local func_name="${fn_cmd[2]}"
        [[ ! $func_name =~ ^transaction.__prelude.[[:alpha:]].*$ ]] ||
            eval "transaction${func_name#transaction.__prelude}() {
                    transaction.__prelude_wrapper $func_name \"\$@\"; }"
    done < <(declare -F)
}

# $1: dotfile directory
transaction.__prelude.start() {
    declare -gA "$old_db=()" "$new_db=()"
    db.load /dev/null "$new_db"
    if [[ -f $txn_db_file ]]; then
        db.load "$txn_db_file" "$old_db"
    else
        db.load /dev/null "$old_db"
        # No old db means this is a new install.
        # We need to clean any remnants in the cache dir.
        rm -rf "${BDM_PERSIST_DIR:?}/${txn_name:?}"
        mkdir -p "$BDM_PERSIST_DIR/$txn_name"
    fi

    local record_def=''
    transaction.db_get_meta_record "$old_db" record_def
    local -A record="$record_def"

    # Location to temporarily store files to persist
    # In case of a rollback, the files in this directory will be discarded.
    local temp_persist_dir="$BDM_RUNTIME_DIR/persist/$txn_name"
    rm -rf "${temp_persist_dir:?}"
    mkdir -p "${temp_persist_dir:?}"

    # Location to temporarily store files to remove
    # In case of a rollback, the files in this directory will be restored.
    local temp_remove_dir="$BDM_RUNTIME_DIR/remove/$txn_name"
    rm -rf "${temp_remove_dir:?}"
    mkdir -p "${temp_remove_dir:?}"

    # Get old bootstrap file cache uuid (or generate a new one)
    local bootstrap_uuid="${record[bootstrap_cache]}"
    [[ ! -f "bootstrap.sh" || -n $bootstrap_uuid ]] ||
        bootstrap_uuid="$(transaction.add_cache "$txn_name" "bootstrap.sh")" || {
        transaction.__error_cache_failed "bootstrap.sh"
        return 1
    }

    # Get old vars file cache uuid (or generate a new one if not found)
    local vars_file_uuid="${record[vars_file_cache]}"
    [[ -n $vars_file_uuid ]] ||
        vars_file_uuid="$(transaction.get_new_uuid "$txn_name")"

    # Get hash of bootstrap.sh
    local bootstrap_hash=''
    [[ ! -f "bootstrap.sh" ]] || cache.hash_file "bootstrap.sh" bootstrap_hash

    # Directories created by bdm, see transaction.create_target_dir
    local dir='' dirs=''
    while IFS= read -r dir; do
        [[ -z "$dir" || ! -d "$dir" ]] || dirs+="$dir"$'\n'
    done <<<"${record[dirs]}"

    # Record metadata
    # shellcheck disable=SC2034
    local -A meta_record=(
        [id]='meta' [hash]="$bootstrap_hash"
        [bdmver]="$BDM_VERSION" [time]="$(date +%s)"
        [bootstrap_cache]="$bootstrap_uuid" [vars_file_cache]="$vars_file_uuid"
        [dirs]="$dirs"
    )
    transaction.db_add_meta_record "$new_db" meta_record
}

# Commit new_db and related persist files
# $1: dotfile directory
transaction.__prelude.commit() {
    # Clear old cache and associated persist files. We keep the old cache alive
    # before commit so that we can restore them in case any installation failed.
    local -a record_defs=()
    transaction.db_non_meta_records "$old_db" record_defs
    local record_def=''
    for record_def in "${record_defs[@]}"; do
        local -A record="$record_def"
        case "${record[del]}" in
        *'.rec.'*) db.remove_record "$old_db" "${record[id]}" ;;&
        *'.src.'*) transaction.remove_cache "$txn_name" "${record[src_cache]}" ;;&
        *'.tgt.'*) transaction.remove_cache "$txn_name" "${record[tgt_cache]}" ;;&
        esac
    done

    # If no records left in the new db, we remove the db and persist dir
    local -a record_defs=()
    transaction.db_non_meta_records "$new_db" record_defs
    [[ "${#record_defs[@]}" -ne 0 ]] || {
        rm -f -- "${txn_db_file:?}"
        rm -rf -- "${BDM_PERSIST_DIR:?}/${txn_name:?}"
        rm -rf -- "${BDM_RUNTIME_DIR:?}/persist/${txn_name:?}"
        rm -rf -- "${BDM_RUNTIME_DIR:?}/remove/${txn_name:?}"
        return 0
    }

    # Commit persist files
    local __shopt='' && utils.shopt_save __shopt nullglob dotglob failglob
    shopt -s nullglob dotglob && shopt -u failglob
    local -a files=("$BDM_RUNTIME_DIR/persist/$txn_name/"*)
    eval "$__shopt"
    [[ "${#files[@]}" -eq 0 ]] ||
        mv -t "$BDM_PERSIST_DIR/$txn_name" -- "${files[@]}" ||
        transaction.__error_cache_failed "${files[*]}"
    rm -rf -- "${BDM_RUNTIME_DIR:?}/persist/${txn_name:?}"
    rm -rf -- "${BDM_RUNTIME_DIR:?}/remove/${txn_name:?}"

    # Commit the encrypted vars cache (overwrites placeholder in persist files)
    local c_name=''
    utils.canonical_pkg_name "$txn_name" c_name
    local package_vars_file="$BDM_RUNTIME_DIR/vars/$c_name"
    [[ ! -f "$package_vars_file" ]] || {
        local record_def=''
        transaction.db_get_meta_record "$new_db" record_def
        local -A record="$record_def"
        cp -f -- "$package_vars_file" \
            "$BDM_PERSIST_DIR/$txn_name/${record[vars_file_cache]}" ||
            transaction.__error_cache_failed "$package_vars_file"
    }

    db.save "$txn_db_file" "$new_db"
}

# Undo all changes in new_db and restore files from old_db
# $1: dotfile directory
transaction.__prelude.rollback() {
    local -a record_defs=() ret=0
    transaction.db_non_meta_records "$new_db" record_defs

    # Remove newly installed targets
    local record_def=''
    local -A restored=() # Targets restored from the trash
    for record_def in "${record_defs[@]}"; do
        local -A record="$record_def"
        local tgt="${record[target]}" res='' why='' as_root=false

        # Targets in new_db are what we just installed, so safe to directly rm
        transaction.root_reason "$tgt" '' '' why
        transaction.remove_tgt_file "$tgt" || { res=Failed && ret=1; }
        log.wrn "Remove installed target '$tgt' ... ${res:-OK}${why:+$__BDM_ROOT_TAG}"

        # Restore old targets if possible
        [[ ! -e "$BDM_RUNTIME_DIR/remove/$txn_name/$tgt" ]] || {
            res='' why=''
            local parent='' && utils.dirname "$tgt" parent
            mkdir -p -- "$parent" || { res=Failed && ret=1; }
            [[ -n $res ]] ||
                mv -- "$BDM_RUNTIME_DIR/remove/$txn_name/$tgt" "$tgt" || {
                as_root=true
                utils.sudo mv -- "$BDM_RUNTIME_DIR/remove/$txn_name/$tgt" "$tgt"
            } || { res=Failed && ret=1; }
            [[ -n $res ]] || restored["$tgt"]=true
            ! "$as_root" || why=root
            log.wrn "Restore removed target '$tgt' ... ${res:-OK}${why:+$__BDM_ROOT_TAG}"
        }
    done

    local -a record_defs=()
    transaction.db_non_meta_records "$old_db" record_defs

    # Restore old targets
    for record_def in "${record_defs[@]}"; do
        local -A record="$record_def"

        # If an old target is not marked as remove in the installation,
        # it means that it is not touched. We skip these targets.
        [[ "${record[del]}" ]] || continue

        # Read old target location and cache name
        local tgt="${record[target]}"
        local tgt_cache="${record[tgt_cache]}" why='' as_root=false

        # Already restored from the trash above
        ! "${restored["$tgt"]:-false}" || continue

        # Trashed (e.g. forcibly removed): restore it as it was
        [[ ! -L "$BDM_RUNTIME_DIR/remove/$txn_name/$tgt" &&
            ! -e "$BDM_RUNTIME_DIR/remove/$txn_name/$tgt" ]] || {
            local res=''
            local trashed="$BDM_RUNTIME_DIR/remove/$txn_name/$tgt" parent=''
            utils.dirname "$tgt" parent
            { transaction.create_target_dir "${record[uid]}" "$parent" && {
                mv -- "$trashed" "$tgt" 2>/dev/null ||
                    { as_root=true && utils.sudo mv -- "$trashed" "$tgt"; }
            }; } || { res=Failed && ret=1; }
            ! "$as_root" || why=root
            log.wrn "Rollback old target '$tgt' ... ${res:-OK}${why:+$__BDM_ROOT_TAG}"
            continue
        }

        # Skip if no cache to restore
        [[ -e "$BDM_PERSIST_DIR/$txn_name/$tgt_cache" ]] || {
            log.wrn "Cache for '$tgt' missing. Skipping rollback ..."
            continue
        }

        # Restore old target from cache
        local res='' parent=''
        utils.dirname "$tgt" parent
        transaction.create_target_dir "${record[uid]}" "$parent"
        if [[ "${record[type]}" == link ]]; then
            transaction.make_link "${record[uid]}" \
                "${record[source]}" "$tgt" || { res=Failed && ret=1; }
        else
            transaction.make_copy "${record[uid]}" \
                "$BDM_PERSIST_DIR/$txn_name/$tgt_cache" "$tgt" ||
                { res=Failed && ret=1; }
            [[ -n $res ]] ||
                transaction.set_permission "$tgt" "${record[permission]}"
        fi
        [[ -n $res ]] ||
            transaction.set_ownership "$tgt" "${record[uid]}" "${record[gid]}"
        transaction.root_reason "$tgt" "${record[uid]}" "${record[gid]}" why
        log.wrn "Rollback old target '$tgt' ... ${res:-OK}${why:+$__BDM_ROOT_TAG}"
    done
    db.purge "$old_db"
    db.purge "$new_db"
    return "$ret"
}

## Private util functions ######################################################

transaction.__internal_error_dup_record() { log.err "Internal Error: Duplicate db record for '$1'."; }
transaction.__error_src_outside_dir() { log.err "'$1' is outside the dotfile's directory."; }
transaction.__error_src_not_exist() { log.err "'$1' does not exist."; }
transaction.__error_src_not_file() { log.err "'$1' is not a file."; }
transaction.__error_unrecognized_type() { log.err "'$1' is neither a file nor a directory."; }
transaction.__error_cache_failed() { log.err "Failed to cache '$1'."; }
transaction.__error_install_once() { log.err "... --> '$1' can only be installed once in a transaction."; }
transaction.__error_managed_by_others() { log.err "Target '$1' is already managed by ${*:2}"; }
transaction.__error_tgt_not_managed() { log.err "Target '$1' is not managed by bdm."; }
transaction.__error_remove_old_tgt() { log.err "Cannot remove old target '$1'."; }
transaction.__error_backup_old_tgt() { log.err "Cannot backup old target '$1'."; }
transaction.__error_not_dir() { log.err "'$1' is not a directory."; }
transaction.__error_create_dir() { log.err "Cannot create directory '$1'."; }
transaction.__error_create_temp_file() { log.err "Cannot create temporary file in '$1'."; }
transaction.__error_installation_failed() { log.err "Failed to install '$1' --> '$2'"; }
transaction.__error_render_template() { log.err "Failed to render template '$1'."; }
transaction.__error_fingerprint_template() { log.err "Failed to fingerprint template '$1'."; }
transaction.__error_set_owner() { log.err "Failed to set ownership of '$1' to '$2'."; }
transaction.__error_set_perm() { log.err "Failed to set permission of '$1' to '$2'."; }
transaction.__error_uid_not_found() { log.err "Cannot get uid of user '$1'."; }
transaction.__error_gid_not_found() { log.err "Cannot get gid of group '$1'."; }
transaction.__warn_missing() { log.wrn "'$1' missing, reinstalling ..."; }
transaction.__warn_already_installed() { log.wrn "'$1' --> '$2' already installed, adding record ..."; }
transaction.__warn_modified_externally() { log.wrn "Target '$1' modified externally."; }
transaction.__warn_not_recorded() { log.wrn "'$1' is not recorded, Removing anyway ..."; }

## Cache/utility functions #####################################################

# $1: file 1
# $2: file 2
# $3: (optional) filter
transaction.__filter_compare() {
    local filter="${3:-cat}" hash_1='' hash_2=''

    # Unreadable files are read as root ('sudo' loader for cache.hash_file)
    local loader='' run=''
    [[ -r "$1" ]] || loader=sudo run=utils.sudo
    [[ "$filter" != cat ]] || cache.hash_file "$1" hash_1 "$loader"
    [[ "$filter" == cat ]] ||
        hash_1="$(set -o pipefail && $run cat "$1" | utils.run_filter "$filter" | utils.hash_file -)" || {
        log.err "Filter '$filter' on '$1' failed, using 'cat' instead"
        cache.hash_file "$1" hash_1 "$loader"
    }

    loader='' run=''
    [[ -r "$2" ]] || loader=sudo run=utils.sudo
    [[ "$filter" != cat ]] || cache.hash_file "$2" hash_2 "$loader"
    [[ "$filter" == cat ]] ||
        hash_2="$(set -o pipefail && $run cat "$2" | utils.run_filter "$filter" | utils.hash_file -)" || {
        log.err "Filter '$filter' on '$2' failed, using 'cat' instead"
        cache.hash_file "$2" hash_2 "$loader"
    }

    [[ "$hash_1" == "$hash_2" ]]
}

# $1: dotfile name
# $2: orig file
# $3: cache uuid
# $4: (optional) filter command
transaction.check_cache() {
    # src and cache must exist
    [[ -e "$2" && -e "$BDM_PERSIST_DIR/$1/$3" ]] || return 1

    # src and cache must be of same type
    [[ (-f "$2" && -f "$BDM_PERSIST_DIR/$1/$3") ||
        (-d "$2" && -d "$BDM_PERSIST_DIR/$1/$3") ]] || return 1

    # test whether src and cache are the same
    if [[ -f "$2" ]]; then
        # Compare files
        transaction.__filter_compare "$2" "$BDM_PERSIST_DIR/$1/$3" "$4"
        return $?
    elif [[ -d "$2" ]]; then
        # Compare directories (the filter selects their entries)
        utils.compare_directories "$2" "$BDM_PERSIST_DIR/$1/$3" "$4" || return 1
    else
        # block/character devices are not supported
        return 1
    fi
}

# $1: dotfile name
transaction.get_new_uuid() {
    # Generate uuid
    local uuid
    while
        utils.gen_uuid uuid
        [[ -e "$BDM_PERSIST_DIR/$1/$uuid" ||
            -e "$BDM_RUNTIME_DIR/persist/$1/$uuid" ]]
    do :; done
    echo "$uuid"
}

# $1: dotfile name
# $2: file or directory to cache
# print: cache uuid
transaction.add_cache() {
    local uuid
    uuid="$(transaction.get_new_uuid "$1")"

    if [[ -f "$2" ]]; then
        cp "$2" "$BDM_RUNTIME_DIR/persist/$1/$uuid" || return $?
        echo "$uuid"
    elif [[ -d "$2" ]]; then
        cp -r "$2" "$BDM_RUNTIME_DIR/persist/$1/$uuid" || return $?
        echo "$uuid"
    else
        return 1
    fi
}

# $1: dotfile name
# $2: cache uuid
transaction.remove_cache() {
    [[ ! -e "${BDM_PERSIST_DIR:?}/$1/$2" ]] || rm -rf "${BDM_PERSIST_DIR:?}/$1/$2"
}

# Decrypt '<src>.bdmenc' (if exists) to <src>. If <src> exists and differs:
# update it if it is unchanged since installation, otherwise fail.
# $1: dotfile name
# $2: src path
# $3: src cache uuid of the old record installing the same src ('' if none)
# shellcheck disable=SC2064
transaction.try_decrypt() {
    local txn_name="$1" src="$2" old_src_cache="$3"

    # If encrypted source does not exist, we assume the source is not encrypted
    [[ -f "$src.bdmenc" ]] || return 0
    log.inf "Decrypting '$src.bdmenc' ..."

    # If source doesn't exist, decrypt the encrypted source
    local dec_src="$src"

    # If source exist, decrypt and compare.
    [[ ! -f "$src" ]] || {
        dec_src="$BDM_RUNTIME_DIR/decrypt/$src"
        local dec_dir='' && utils.dirname "$dec_src" dec_dir
        mkdir -p -- "$dec_dir"
        trap "rm -f -- ${dec_src@Q}; trap - RETURN" RETURN
    }

    # Decrypt source file
    local pass='' iters=''
    { utils.get_encrypt_params pass iters &&
        utils.decrypt_file "$pass" "$src.bdmenc" "$dec_src" "$iters"; } || {
        log.err "Failed to decrypt '$src.bdmenc'."
        return 1
    }

    [[ "$dec_src" != "$src" ]] || return 0
    local hash_src='' hash_dec=''
    { cache.hash_file "$src" hash_src && cache.hash_file "$dec_src" hash_dec; } ||
        return 1
    [[ "$hash_src" != "$hash_dec" ]] || return 0

    # Only the encrypted source changed since installation: update the plain one
    [[ -z "$old_src_cache" ]] ||
        ! transaction.check_cache "$txn_name" "$src" "$old_src_cache" '' || {
        log.inf "'$src.bdmenc' changed, updating '$src' ..."
        cat -- "$dec_src" >|"$src" || {
            log.err "Failed to update '$src'."
            return 1
        }
        return 0
    }
    log.err "Decrypted '$src.bdmenc' does not match '$src', which changed."
    log.err "Encrypt it with \`bdm collect\`, or remove it to use '$src.bdmenc'."
    return 1
}

# $1: src path
transaction.check_src_path() {
    [[ "${1:0:1}" != / ]] || {
        transaction.__error_src_outside_dir "$1"
        return 1
    }
    [[ -e "$1" ]] || {
        transaction.__error_src_not_exist "$1"
        return 1
    }
}

# $1: dotfile name
# $2: tgt path
transaction.check_tgt_path() {
    local -a other_dbs=()
    ! cache.find_installed_dbs_by_tgts other_dbs "$2" ||
        [[ "${other_dbs[*]}" == "$1" ]] || {
        transaction.__error_managed_by_others "$2" "${other_dbs[@]}"
        return 1
    }
}

# $1: src
# $2: tgt
transaction.link_correctly_installed() {
    [[ -L "$2" && "$2" -ef "$1" ]]
}

# $1: src
# $2: tgt
# $3: (optional) filter
transaction.copy_correctly_installed() {
    [[ ! -L "$2" && ((-f "$1" && -f "$2") || (-d "$1" && -d "$2")) ]] && {
        [[ -d "$2" ]] || {
            transaction.__filter_compare "$2" "$1" "$3"
            return $?
        }
        utils.compare_directories "$1" "$2" "$3"
    }
}

# $1: target to check ownership
# $2: uid (must be numeric)
# $3: gid (must be numeric)
transaction.check_ownership() {
    [[ -e "$1" ]] || return 1
    [[ ! -L "$1" ]] || return 0
    [[ $(stat -c %u:%g "$1") == "$2:$3" ]]
}

# $1: target to set ownership
# $2: uid (must be numeric)
# $3: gid (must be numeric)
transaction.set_ownership() {
    transaction.check_ownership "$1" "$2" "$3" || {
        [[ -e "$1" ]] || return 1
        # chown can only be run by sudo regardless of the ownership
        utils.sudo chown "$2:$3" -- "$1" || {
            transaction.__error_set_owner "$1" "$2:$3"
            return 1
        }
    }
}

# $1: target to check permission
# $2: permission
transaction.check_permission() {
    [[ -e "$1" ]] || return 1
    [[ ! -L "$1" ]] || return 0
    [[ $(stat -c %a "$1") == "$2" ]]
}

# $1: target to set permission
# $2: permission
transaction.set_permission() {
    transaction.check_permission "$1" "$2" || {
        [[ -e "$1" ]] || return 1
        local cmd='chmod'
        [[ $(stat -c %u "$1") == "$EUID" ]] || cmd='utils.sudo chmod'
        $cmd "$2" -- "$1" || {
            transaction.__error_set_perm "$1" "$2"
            return 1
        }
    }
}

# Create a target's directory and its missing parents. In a transaction,
# the created ones are recorded in the new db's meta record (`dirs`).
# $1: uid
# $2: directory to creates
transaction.create_target_dir() {
    local uid="$1"
    local tgt_dir="$2"
    [[ -d "$tgt_dir" ]] || {
        [[ ! -e "$tgt_dir" ]] || {
            transaction.__error_not_dir "$tgt_dir"
            return 1
        }

        local -a new_dirs=()
        local dir="$tgt_dir"
        while [[ -n "$dir" && ! -e "$dir" && ! -L "$dir" ]]; do
            new_dirs+=("$dir") && dir="${dir%/*}"
        done

        local cmd='mkdir'
        [[ "$uid" == "$EUID" ]] || cmd='utils.sudo mkdir'
        $cmd -p -- "$tgt_dir" || {
            transaction.__error_create_dir "$tgt_dir"
            return 1
        }
        [[ -z "${new_db:-}" ]] || transaction.__add_created_dirs "${new_dirs[@]}"
    }
}

# Record directories as created by bdm, in the new db's meta record
# ${@}: Directories (absolute, normalized)
transaction.__add_created_dirs() {
    local meta_def='' dir='' def=''
    transaction.db_get_meta_record "$new_db" meta_def || return 0
    local -A meta="$meta_def"
    for dir in "$@"; do meta[dirs]+="$dir"$'\n'; done
    utils.dict_def meta def
    db.add_record "$new_db" meta "$def"
}

# Remove the parent directories of a removed target, upwards, as long as
# they are empty and were created by bdm (recorded in the old or new db)
# $1: Removed target (absolute, normalized)
transaction.__remove_created_parents() {
    local dir="${1%/*}" db='' meta_def='' line=''
    local -A bdm_dirs=()
    for db in "$old_db" "$new_db"; do
        meta_def=''
        transaction.db_get_meta_record "$db" meta_def || continue
        local -A meta="$meta_def"
        while IFS= read -r line; do
            [[ -z "$line" ]] || bdm_dirs["$line"]=true
        done <<<"${meta[dirs]}"
    done
    while [[ -n "$dir" ]] && "${bdm_dirs["$dir"]:-false}" &&
        [[ -d "$dir" && ! -L "$dir" ]]; do
        rmdir -- "$dir" 2>/dev/null || {
            [[ ! -w "${dir%/*}/" ]] && utils.sudo rmdir -- "$dir" 2>/dev/null
        } || break
        dir="${dir%/*}"
    done
}

# Make direct link from src to tgt
# $1: uid
# $2: src
# $3: tgt
transaction.make_link() {
    # We cannot directly link $src to $tgt, since $src is relative.
    case $1 in
    "$EUID") ln -s "$(realpath -ms "$2")" "$3" ;;
    *) utils.sudo ln -s "$(realpath -ms "$2")" "$3" ;;
    esac || {
        transaction.__error_installation_failed "$2" "$3"
        return 1
    }
}

# Copy src to tgt
# $1: uid
# $2: src
# $3: tgt
transaction.make_copy() {
    case "$1" in
    "$EUID") cp -r "$2" "$3" ;;
    *) utils.sudo cp -r "$2" "$3" ;;
    esac || {
        transaction.__error_installation_failed "$2" "$3"
        return 1
    }
}

# $1: rendered_file
# $2: tgt
# $3: (optional) filter
transaction.template_correctly_installed() {
    # If this check fails (due to cache missing or whatever),
    # we then render the src and compare it with tgt
    [[ ! -L "$2" && -f "$1" && -f "$2" ]] &&
        transaction.__filter_compare "$1" "$2" "$3"
}

# $1: dotfile name
# $2: tgt (to remove)
# $3: old_type
# $4: old_src (for symlinks)
# $5: old_tgt_cache
# $6: (optional) filter command
transaction.__check_management_status() {
    local txn_name="$1" tgt="$2" old_type="$3" old_src="$4" old_tgt_cache="$5"
    local filter="$6"

    # Check if old target is modified externally
    # Note: newlines inside [[ ]] are only allowed after && and ||
    local link_src='' df_root=''
    { [[ -L "$tgt" && "$old_type" == link ]] &&
        link_src="$(realpath -m -- "$tgt")" && df_root="$(realpath -m -- "$BDM_DOTFILE_ROOT")" &&
        [[ "$link_src" == "$df_root/"*"/$txn_name/$old_src" ]]; } ||
        { [[ (-f "$tgt" && ("$old_type" == file || "$old_type" == template)) ||
            (-d "$tgt" && "$old_type" == dir) ]] &&
            transaction.check_cache "$txn_name" "$tgt" "$old_tgt_cache" "$filter"; } || {
        transaction.__warn_modified_externally "$tgt"
        return 1
    }
}

# Decide why installing, replacing or removing a target needs root permission,
# to ask for it before running a command. Builtin tests only (no forks).
# $1: Target (absolute path)
# $2: uid it is installed as ('' when removing it)
# $3: gid it is installed as ('' when removing it)
# $4: Name of the result string: the reason, '' if root is not needed
transaction.root_reason() {
    local __tgt="$1" __uid="$2" __gid="$3"
    local -n __why_ref="$4"
    __why_ref=''
    [[ -z "$__uid" || "$__uid" == "$EUID" ]] ||
        { __why_ref="install '$__tgt' as uid $__uid" && return 0; }
    [[ -z "$__gid" || "$__gid" == "${GROUPS[0]}" ]] ||
        { __why_ref="install '$__tgt' as gid $__gid" && return 0; }
    # An existing target is replaced/removed (see transaction.__sudo_for_entry)
    [[ -e "$__tgt" || -L "$__tgt" ]] || return 0
    [[ -L "$__tgt" || -O "$__tgt" ]] ||
        { __why_ref="modify '$__tgt' (not owned by you)" && return 0; }
    [[ -w "${__tgt%/*}/" ]] || __why_ref="modify '$__tgt' (in '${__tgt%/*}/')"
}

# Decide whether creating/moving/removing a directory entry needs root: it
# does when the entry is not owned by us (to preserve its ownership) or its
# parent directory is not writable (e.g. a user-owned file in /etc).
# $1: result var, set to 'utils.sudo' or ''
# $2: path (absolute)
transaction.__sudo_for_entry() {
    local -n __sudo_ref="$1"
    local __parent="${2%/*}"
    __sudo_ref=''
    [[ -w "${__parent:-/}" && "$(stat -c %u -- "$2")" == "$EUID" ]] ||
        __sudo_ref='utils.sudo'
}

# $1: tgt (to remove)
transaction.remove_tgt_file() {
    local tgt="$1" ret=0 sudo=''
    # Remove old target (still managed by bdm)
    transaction.__sudo_for_entry sudo "$tgt"
    if [[ -z "$sudo" ]]; then
        rm -rf "${tgt:?}" &>/dev/null || ret=$?
        [[ $ret -eq 0 || ! -d "$tgt" ]] ||
            { ret=0 && utils.sudo rm -rf "${tgt:?}"; } || ret=$?
    else
        utils.sudo rm -rf "${tgt:?}" || ret=$?
    fi
    [[ $ret -ne 0 ]] || transaction.__remove_created_parents "$tgt"
    return "$ret"
}

# $1: dotfile name
# $2: tgt (to remove)
transaction.trash_tgt_file() {
    local txn_name="$1" tgt="$2" trash_dir='' ret=0
    utils.dirname "$tgt" trash_dir
    trash_dir="${BDM_RUNTIME_DIR}/remove/${txn_name}/$trash_dir"
    mkdir -p "$trash_dir" || {
        transaction.__error_create_dir "$trash_dir"
        return 1
    }
    local sudo='' && transaction.__sudo_for_entry sudo "$tgt"
    if [[ -z "$sudo" ]]; then
        mv -t "$trash_dir/" -- "$tgt" &>/dev/null || ret=$?
        [[ $ret -eq 0 || ! -d "$tgt" ]] ||
            { ret=0 && utils.sudo mv -t "$trash_dir/" -- "$tgt"; } || ret=$?
        return "$ret"
    else
        utils.sudo mv -t "$trash_dir/" -- "$tgt" || ret=$?
        return "$ret"
    fi
}

# $0: discard function (shifted)
# $1: dotfile name
# $2: tgt (to remove)
# $3: old_type
# $4: old_src (for symlinks)
# $5: old_tgt_cache
# $6: (optional) filter command
transaction.__discard_managed_tgt_file() {
    local discard_fn="$1" && shift
    local tgt="$2"
    # If already removed externally, just return
    [[ -L "$tgt" || -e "$tgt" ]] || return 0
    transaction.__check_management_status "$@" || return 1
    "$discard_fn"
}

# $1: dotfile name
# $2: tgt (to remove)
# $3: old_type
# $4: old_src (for symlinks)
# $5: old_tgt_cache
# $6: (optional) filter command
# shellcheck disable=SC2317
transaction.remove_managed_tgt_file() {
    local tgt="$2" ret=0
    transaction.__discard() { transaction.remove_tgt_file "$tgt"; }
    transaction.__discard_managed_tgt_file transaction.__discard "$@" || ret=$?
    unset -f transaction.__discard
    return "$ret"
}

# $1: dotfile name
# $2: tgt (to remove)
# $3: old_type
# $4: old_src (for symlinks)
# $5: old_tgt_cache
# $6: (optional) filter command
# shellcheck disable=SC2317
transaction.trash_managed_tgt_file() {
    local txn_name="$1" tgt="$2" ret=0
    transaction.__discard() { transaction.trash_tgt_file "$txn_name" "$tgt"; }
    transaction.__discard_managed_tgt_file transaction.__discard "$@" || return $?
    unset -f transaction.__discard
    return "$ret"
}

# utility function for backing up the target
# $1: dotfile name
# $2: target to backup
# $3: total backup count to keep
transaction.backup_tgt_file() {
    local txn_name="$1" tgt="$2" count="$3"
    [[ "$count" -gt 0 ]] || {
        log.err "Backup count must be greater than 0"
        return 1
    }

    # Find backup slot, cleanup old backups if necessary
    local __shopt='' && utils.shopt_save __shopt nullglob dotglob failglob
    shopt -s nullglob dotglob && shopt -u failglob
    local -a old_bks=("$tgt.bdm_bak."*)
    eval "$__shopt"
    [[ "${#old_bks[@]}" -eq 0 ]] ||
        mapfile -t old_bks < <(printf '%s\n' "${old_bks[@]}" | sort -V)
    local slot="$((${#old_bks[@]} + 1))" i=''
    [[ "${#old_bks[@]}" -lt "$count" ]] || {
        local i=1 file='' sudo=''
        for file in "${old_bks[@]}"; do
            transaction.__sudo_for_entry sudo "$file"
            if [[ $i -le "$((${#old_bks[@]} - count + 1))" ]]; then
                $sudo rm -rf -- "${file:?}"
            else
                $sudo mv -- "$file" "$tgt.bdm_bak.$((count - ${#old_bks[@]} + i - 1))"
            fi
            ((++i))
        done
        slot="$count"
    }

    # Backup target (the backup is created next to the target, so the parent
    # directory must be writable too)
    local sudo=''
    transaction.__sudo_for_entry sudo "$tgt"
    $sudo cp -a -- "$tgt" "$tgt.bdm_bak.$slot" || {
        log.err "Backup $tgt --> .../${tgt##*/}.bdm_bak.$slot ... Failed"
        return 1
    }
    log.inf "Backup $tgt --> .../${tgt##*/}.bdm_bak.$slot ... OK${sudo:+$__BDM_ROOT_TAG}"
    transaction.trash_tgt_file "$txn_name" "$tgt"
}

# $0: discard function (shifted)
# $1: dotfile name
# $2: tgt (to remove)
# $3: conflict policy (-N: force, +N: keep N backups)
transaction.__discard_or_backup_tgt_file() {
    local discard_fn="$1" && shift
    local txn_name="$1" tgt="$2" conflict="$3"
    if [[ $conflict -lt 0 ]]; then
        "$discard_fn" || {
            transaction.__error_remove_old_tgt "$tgt"
            return 1
        }
    elif [[ $conflict -gt 0 ]]; then
        transaction.backup_tgt_file "$txn_name" "$tgt" "$conflict" || {
            transaction.__error_backup_old_tgt "$tgt"
            return 1
        }
    else
        log.err "Internal Error: Wrong conflict policy."
        exit 1
    fi
}

# $1: dotfile name
# $2: tgt (to remove)
# $3: conflict policy (-N: force, +N: keep N backups)
# shellcheck disable=SC2317
transaction.remove_or_backup_tgt_file() {
    local txn_name="$1" tgt="$2" ret=0
    transaction.__discard() { transaction.remove_tgt_file "$tgt"; }
    transaction.__discard_or_backup_tgt_file transaction.__discard "$@" || ret=$?
    unset -f transaction.__discard
    return "$ret"
}

# $1: dotfile name
# $2: tgt (to remove)
# $3: conflict policy (-N: force, +N: keep N backups)
# shellcheck disable=SC2317
transaction.trash_or_backup_tgt_file() {
    local txn_name="$1" tgt="$2" ret=0
    transaction.__discard() { transaction.trash_tgt_file "$txn_name" "$tgt"; }
    transaction.__discard_or_backup_tgt_file transaction.__discard "$@" || ret=$?
    unset -f transaction.__discard
    return "$ret"
}

# Tell how to deal with a target modified since installation, if that is why
# it could not be removed (and not e.g. a permission problem)
# $1: Command to discard the changes with (e.g. 'bdm uninstall -f <name>')
# ${@:2}: Arguments of transaction.__check_management_status
transaction.__hint_modified() {
    local cmd="$1" && shift
    ! transaction.__check_management_status "$@" 2>/dev/null || return 0
    log.inf "Hint: '$2' was modified since installation. Save the changes" \
        "into the dotfile with \`bdm collect $1\`, or discard them with \`$cmd\`."
}

# Deal with old target file given conflict policy
# $1: dotfile name
# $2: tgt (to remove)
# $3: old_type
# $4: old_src (for symlinks)
# $5: old_tgt_cache
# $6: conflict policy (-N: force, 0: fail, +N: keep N backups)
# $7: (optional) filter
transaction.remove_or_backup_managed_tgt_file() {
    local txn_name="$1" tgt="$2" old_type="$3" old_src="$4" old_tgt_cache="$5"
    local conflict="${6:-0}" filter="$7"
    [[ $conflict -eq 0 ]] || {
        # Already removed externally
        [[ -L "$tgt" || -e "$tgt" ]] || return 0
        # Trashed (not removed), so that a rollback restores it as it was,
        # even if it was modified
        transaction.trash_or_backup_tgt_file "$txn_name" "$tgt" "$conflict"
        return $?
    }
    transaction.remove_managed_tgt_file "$txn_name" "$tgt" \
        "$old_type" "$old_src" "$old_tgt_cache" "$filter" || {
        transaction.__error_remove_old_tgt "$tgt"
        transaction.__hint_modified "bdm install -f $txn_name" "$txn_name" \
            "$tgt" "$old_type" "$old_src" "$old_tgt_cache" "$filter"
        return 1
    }
}

# $1: dotfile name
# $2: src
# $3: output file
transaction.render_template() {
    local c_name=''
    utils.canonical_pkg_name "$1" c_name
    local dvars_file="${BDM_RUNTIME_DIR}/dvar/$c_name"
    (source "$dvars_file" && bpt.main generate-eval "$2" >|"$3")
}

# $1: dotfile name
# $2: src
# $3: name of the result string
transaction.fingerprint_template() {
    local c_name='' fingerprint=''
    utils.canonical_pkg_name "$1" c_name
    local dvars_file="${BDM_RUNTIME_DIR}/dvar/$c_name"
    fingerprint="$(source "$dvars_file" && bpt.main fingerprint "$2")" || return
    local -n __res_ref="$3"
    __res_ref="$fingerprint"
}

## Install/Uninstall functions #################################################

# $1: dotfile directory
# $2: source file
# $3: target location
# $4: uid
# $5: gid
# $6 (optional): conflict policy
# shellcheck disable=SC2034
transaction.__prelude.install_link() {
    local src tgt uid gid perm uuid conflict filter
    src="$(realpath --relative-base=. "$2")"
    tgt="$(realpath -ms "$3")"
    utils.resolve_uid "$4" uid ||
        { transaction.__error_uid_not_found "$4" && return 1; }
    utils.resolve_gid "$5" gid ||
        { transaction.__error_gid_not_found "$5" && return 1; }
    conflict="$6"
    filter="$7"

    # error if same target installed twice
    # shellcheck disable=SC2317
    transaction.filter_tgt() {
        local -n rec="$1"
        [[ ${rec[target]} == "$tgt" ]]
    }
    local -a new_defs=() old_defs=()
    transaction.db_filter_records "$new_db" transaction.filter_tgt new_defs
    transaction.db_filter_records "$old_db" transaction.filter_tgt old_defs
    unset -f transaction.filter_tgt
    [[ "${#new_defs[@]}" -eq 0 ]] || {
        transaction.__error_install_once "$tgt"
        return 1
    }

    # Decrypt source. The cache in the old record tells which side changed.
    local installed_src_cache=''
    [[ ${#old_defs[@]} -ne 1 ]] || {
        local -A record="${old_defs[0]}"
        [[ "${record[source]}" != "$src" ]] ||
            installed_src_cache="${record[src_cache]}"
    }
    transaction.try_decrypt "$txn_name" "$src" "$installed_src_cache" || return
    transaction.check_src_path "$src" || return

    transaction.check_tgt_path "$txn_name" "$tgt" || return 1

    # Deal with existing (old) record and files
    [[ "${#old_defs[@]}" -eq 0 ]] || {
        [[ "${#old_defs[@]}" -eq 1 ]] ||
            transaction.__internal_error_dup_record "$tgt"

        local -A record="${old_defs[*]}"
        local old_id="${record[id]}"
        local old_src="${record[source]}"
        local old_type="${record[type]}"
        local old_src_cache="${record[src_cache]}"
        local old_tgt_cache="${record[tgt_cache]}"

        # If old record is correctly installed, simply move the records
        ! transaction.link_correctly_installed "$src" "$tgt" || {
            local delete=''
            # If src != cache, update cache
            uuid="$old_src_cache"
            transaction.check_cache "$txn_name" "$src" "$old_src_cache" "$filter" || {
                uuid="$(transaction.add_cache "$txn_name" "$src")" || {
                    transaction.__error_cache_failed "$src"
                    return 1
                }
                delete+='.src.'
            }

            # If tgt != cache, delete old tgt cache
            # No need to add new one since src cache == tgt cache
            transaction.check_cache "$txn_name" "$tgt" "$old_tgt_cache" "$filter" || delete+='.tgt.'

            # Update new record, reuse old record data. We cannot directly
            # modify old record since it can be a record of different type.
            local -A new_record=(
                [id]='' [type]="link" [source]="$src" [target]="$tgt"
                [uid]="${record[uid]}" [gid]="${record[gid]}"
                [src_cache]="$uuid" [tgt_cache]="$uuid" [permission]=""
                [filter]="$filter"
            )

            transaction.db_add_record "$new_db" new_record
            transaction.db_mark_record "$old_db" "$old_id" ".rec.$delete"
            return 0
        }

        # Cleanup old record remnants (remove both the link and cache)
        transaction.remove_or_backup_managed_tgt_file "$txn_name" "$tgt" \
            "$old_type" "$old_src" "$old_tgt_cache" "$conflict" "$filter" ||
            return $?
        transaction.db_mark_record "$old_db" "$old_id" '.rec..src..tgt.'
    }

    # Test whether correctly installed. If not, make it uninstalled.
    [[ ! -e "$tgt" ]] || transaction.link_correctly_installed "$src" "$tgt" || {
        [[ "$conflict" -ne 0 ]] || {
            transaction.__error_tgt_not_managed "$tgt"
            return 1
        }
        transaction.trash_or_backup_tgt_file "$txn_name" "$tgt" "$conflict" || return 1
    }

    # Here, tgt is guaranteed to be either correctly installed or uninstalled
    [[ -e "$tgt" ]] || {
        # Install link
        local parent='' && utils.dirname "$tgt" parent
        transaction.create_target_dir "$uid" "$parent" || return 1
        transaction.make_link "$uid" "$src" "$tgt" || return 1
    }

    # Set target ownership
    transaction.set_ownership "$tgt" "$uid" "$gid" || return 1

    # Add to cache / update cache
    uuid="$(transaction.add_cache "$txn_name" "$src")" || {
        transaction.__error_cache_failed "$src"
        return 1
    }

    # add new record
    local -A record=(
        [id]="" [type]="link" [source]="$src" [target]="$tgt"
        [uid]="$uid" [gid]="$gid"
        [src_cache]="$uuid" [tgt_cache]="$uuid" [permission]=""
        [filter]="$filter"
    )
    transaction.db_add_record "$new_db" record
    local why='' && transaction.root_reason "$tgt" "$uid" "$gid" why
    log.inf "Link $src --> $tgt ... OK${why:+$__BDM_ROOT_TAG}"
}

# $1: dotfile directory
# $2: source file
# $3: target location
# $4: uid
# $5: gid
# $6: permission
# $7 (optional): conflict policy
# $8 (optional): filter
# shellcheck disable=SC2034
transaction.__prelude.install_copy() {
    local src tgt uid gid perm uuid src_type conflict filter
    src="$(realpath --relative-base=. "$2")"
    tgt="$(realpath -ms "$3")"
    utils.resolve_uid "$4" uid ||
        { transaction.__error_uid_not_found "$4" && return 1; }
    utils.resolve_gid "$5" gid ||
        { transaction.__error_gid_not_found "$5" && return 1; }
    perm="$6"
    conflict="$7"
    filter="$8"

    # error if same target installed twice
    # shellcheck disable=SC2317
    transaction.filter_tgt() {
        local -n rec="$1"
        [[ ${rec[target]} == "$tgt" ]]
    }

    local -a new_defs=() old_defs=()
    transaction.db_filter_records "$new_db" transaction.filter_tgt new_defs
    transaction.db_filter_records "$old_db" transaction.filter_tgt old_defs
    unset -f transaction.filter_tgt
    [[ "${#new_defs[@]}" -eq 0 ]] || {
        transaction.__error_install_once "$tgt"
        return 1
    }

    # Decrypt source. The cache in the old record tells which side changed.
    local installed_src_cache=''
    [[ ${#old_defs[@]} -ne 1 ]] || {
        local -A record="${old_defs[0]}"
        [[ "${record[source]}" != "$src" ]] ||
            installed_src_cache="${record[src_cache]}"
    }
    transaction.try_decrypt "$txn_name" "$src" "$installed_src_cache" || return
    transaction.check_src_path "$src" || return
    # Decide type and default permission
    if [[ -f "$src" ]]; then
        src_type='file'
        perm="${perm:-${CONF__bdm__file_copy_default_perm:-644}}"
    elif [[ -d "$src" ]]; then
        src_type='dir'
        perm="${perm:-${CONF__bdm__dir_copy_default_perm:-755}}"
    else
        transaction.__error_unrecognized_type "$src"
        return 1
    fi

    transaction.check_tgt_path "$txn_name" "$tgt" || return 1

    # Deal with existing (old) record and files
    [[ "${#old_defs[@]}" -eq 0 ]] || {
        [[ "${#old_defs[@]}" -eq 1 ]] ||
            transaction.__internal_error_dup_record "$tgt"

        local -A record="${old_defs[*]}"
        local old_id="${record[id]}"
        local old_type="${record[type]}"
        local old_src="${record[source]}"
        local old_src_cache="${record[src_cache]}"
        local old_tgt_cache="${record[tgt_cache]}"

        # If old record is correctly installed, simply move the records
        # if transaction.check_link "$src" "$old_src_cache" "$tgt"; then
        ! transaction.copy_correctly_installed "$src" "$tgt" "$filter" || {
            # If src != cache, update cache
            uuid="$old_src_cache"
            local delete=''
            transaction.check_cache "$txn_name" "$src" "$old_src_cache" "$filter" || {
                uuid="$(transaction.add_cache "$txn_name" "$src")" || {
                    transaction.__error_cache_failed "$src"
                    return 1
                }
                delete+='.src.'
            }

            # If tgt != cache, delete old tgt cache
            # No need to add new one since src cache == tgt cache
            transaction.check_cache "$txn_name" "$tgt" "$old_tgt_cache" "$filter" || delete+='.tgt.'

            # Update tgt ownership and permission
            transaction.set_ownership "$tgt" "$uid" "$gid" || return 1
            transaction.set_permission "$tgt" "$perm" || return 1

            # Update new record
            local -A new_record=(
                [id]='' [type]="$src_type" [source]="$src" [target]="$tgt"
                [uid]="$uid" [gid]="$gid"
                [src_cache]="$uuid" [tgt_cache]="$uuid"
                [permission]="$perm" [filter]="$filter"
            )
            transaction.db_add_record "$new_db" new_record
            # Remove only the record later, don't touch the cache
            transaction.db_mark_record "$old_db" "$old_id" ".rec.$delete"
            return 0
        }

        # Cleanup old record remnants (remove both the link and cache)
        transaction.remove_or_backup_managed_tgt_file "$txn_name" "$tgt" \
            "$old_type" "$old_src" "$old_tgt_cache" "$conflict" "$filter" ||
            return $?
        transaction.db_mark_record "$old_db" "$old_id" '.rec..src..tgt.'
    }

    # Test whether correctly installed. If not, make it uninstalled.
    [[ ! -e "$tgt" ]] || transaction.copy_correctly_installed "$src" "$tgt" "$filter" || {
        [[ "$conflict" -ne 0 ]] || {
            transaction.__error_tgt_not_managed "$tgt"
            return 1
        }
        transaction.trash_or_backup_tgt_file "$txn_name" "$tgt" "$conflict" || return 1
    }

    # Here, tgt is guaranteed to be either correctly installed or uninstalled
    [[ -e "$tgt" ]] || {
        # Install copy
        local parent='' && utils.dirname "$tgt" parent
        transaction.create_target_dir "$uid" "$parent" || return 1
        transaction.make_copy "$uid" "$src" "$tgt" || return 1
    }

    # Set target ownership and permission
    transaction.set_ownership "$tgt" "$uid" "$gid" || return 1
    transaction.set_permission "$tgt" "$perm" || return 1

    # Add to cache / update cache
    uuid="$(transaction.add_cache "$txn_name" "$src")" || {
        transaction.__error_cache_failed "$src"
        return 1
    }

    # add new record
    local -A record=(
        [id]="" [type]="$src_type" [source]="$src" [target]="$tgt"
        [uid]="$uid" [gid]="$gid"
        [src_cache]="$uuid" [tgt_cache]="$uuid" [permission]="$perm"
        [filter]="$filter"
    )
    transaction.db_add_record "$new_db" record
    local why='' && transaction.root_reason "$tgt" "$uid" "$gid" why
    log.inf "Copy $src --> $tgt ... OK${why:+$__BDM_ROOT_TAG}"
}

# $1: dotfile directory
# $2: source file
# $3: target location
# $4: uid
# $5: gid
# $6: permission
# $7: (optional) conflict policy
# $7: (optional) filter
# shellcheck disable=SC2064
transaction.__prelude.install_template() {
    local src tgt uid gid perm conflict filter
    src="$(realpath --relative-base=. "$2")"
    tgt="$(realpath -ms "$3")"
    utils.resolve_uid "$4" uid ||
        { transaction.__error_uid_not_found "$4" && return 1; }
    utils.resolve_gid "$5" gid ||
        { transaction.__error_gid_not_found "$5" && return 1; }
    perm="$6"
    conflict="$7"
    filter="$8"

    # error if same target installed twice
    # shellcheck disable=SC2317
    transaction.filter_tgt() {
        local -n rec="$1"
        [[ ${rec[target]} == "$tgt" ]]
    }
    local -a new_defs=() old_defs=()
    transaction.db_filter_records "$new_db" transaction.filter_tgt new_defs
    transaction.db_filter_records "$old_db" transaction.filter_tgt old_defs
    unset -f transaction.filter_tgt
    [[ "${#new_defs[@]}" -eq 0 ]] || {
        transaction.__error_install_once "$tgt"
        return 1
    }

    # Decrypt source. The cache of the same source in the old record (if any)
    # tells which side changed.
    local installed_src_cache=''
    [[ ${#old_defs[@]} -ne 1 ]] || {
        local -A record="${old_defs[0]}"
        [[ "${record[source]}" != "$src" ]] ||
            installed_src_cache="${record[src_cache]}"
    }
    transaction.try_decrypt "$txn_name" "$src" "$installed_src_cache" || return
    transaction.check_src_path "$src" || return
    # Src must be a file
    [[ -f "$src" ]] || {
        transaction.__error_src_not_file "$src"
        return 1
    }
    perm="${perm:-${CONF__bdm__file_copy_default_perm:-644}}"

    transaction.check_tgt_path "$txn_name" "$tgt" || return 1

    # Deal with existing (old) record and files
    [[ "${#old_defs[@]}" -eq 0 ]] || {
        [[ "${#old_defs[@]}" -eq 1 ]] ||
            transaction.__internal_error_dup_record "$tgt"
        local -A record="${old_defs[*]}"
        local old_id="${record[id]}"
        local old_type="${record[type]}"
        local old_src="${record[source]}"
        local old_src_cache="${record[src_cache]}"
        local old_tgt_cache="${record[tgt_cache]}"
    }

    # The goal of this block is to get a valid $rendered_file (for the new src)
    # for comparison, and try to avoid rendering/fingerprinting (since it's an expensive operation)
    local fingerprint='' return_trap=':' created=false
    bootstrap.decrypt_vars_strip_prefix "$txn_name" created || return 1
    ! $created || return_trap="bootstrap.remove_decrypt_vars ${txn_name@Q}"
    trap "$return_trap; trap - RETURN" RETURN # Auto cleanup decrypted vars
    transaction.fingerprint_template "$txn_name" "$src" fingerprint || {
        transaction.__error_fingerprint_template "$src"
        return 1
    }
    local rendered_file="$old_tgt_cache"
    [[ -n "$old_tgt_cache" && -f "$old_tgt_cache" && "$fingerprint" == "${record[fingerprint]}" ]] || {
        rendered_file="$(mktemp -p "$BDM_RUNTIME_DIR")" || {
            transaction.__error_create_temp_file "$BDM_RUNTIME_DIR"
            return 1
        }
        transaction.render_template "$txn_name" "$src" "$rendered_file" || {
            transaction.__error_render_template "$src"
            return 1
        }
        return_trap+="; rm -f ${rendered_file@Q}"
        trap "$return_trap; trap - RETURN" RETURN # Auto cleanup temporary file
    }

    # Deal with existing (old) record and files - part 2
    [[ "${#old_defs[@]}" -eq 0 ]] || {
        # If old record is correctly installed, simply move the records
        # Check whether dst is already correctly installed
        ! transaction.template_correctly_installed "$rendered_file" "$tgt" "$filter" || {
            local src_uuid="$old_src_cache" tgt_uuid="$old_tgt_cache" delete=''
            # If src != cache, update cache
            transaction.check_cache "$txn_name" "$src" "$old_src_cache" "$filter" || {
                src_uuid="$(transaction.add_cache "$txn_name" "$src")" || {
                    transaction.__error_cache_failed "$src"
                    return 1
                }
                record[src_cache]="$src_uuid"
                delete+='.src.'
            }

            # If tgt != cache, update cache
            transaction.check_cache "$txn_name" "$tgt" "$old_tgt_cache" "$filter" || {
                tgt_uuid="$(transaction.add_cache "$txn_name" "$tgt")" || {
                    transaction.__error_cache_failed "$tgt"
                    return 1
                }
                record[tgt_cache]="$tgt_uuid"
                delete+='.tgt.'
            }

            # Update tgt permission
            transaction.set_ownership "$tgt" "$uid" "$gid" || return 1
            transaction.set_permission "$tgt" "$perm" || return 1

            # Update new record
            local -A record=(
                [id]="" [type]="template" [source]="$src" [target]="$tgt"
                [uid]="$uid" [gid]="$gid"
                [src_cache]="$src_uuid" [tgt_cache]="$tgt_uuid"
                [permission]="$perm" [filter]="$filter"
                [fingerprint]="$fingerprint"
            )
            transaction.db_add_record "$new_db" record
            transaction.db_mark_record "$old_db" "$old_id" ".rec.$delete"
            return 0
        }

        # Cleanup old record remnants (remove both the link and cache)
        transaction.remove_or_backup_managed_tgt_file "$txn_name" "$tgt" \
            "$old_type" "$old_src" "$old_tgt_cache" "$conflict" "$filter" ||
            return $?
        transaction.db_mark_record "$old_db" "$old_id" '.rec..src..tgt.'
    }

    # Test whether correctly installed. If not, make it uninstalled.
    [[ ! -e "$tgt" ]] ||
        transaction.template_correctly_installed "$rendered_file" "$tgt" "$filter" || {
        [[ "$conflict" -ne 0 ]] || {
            transaction.__error_tgt_not_managed "$tgt"
            return 1
        }
        transaction.trash_or_backup_tgt_file "$txn_name" "$tgt" "$conflict" || return 1
    }

    # Here, tgt is guaranteed to be either correctly installed or uninstalled
    [[ -e "$tgt" ]] || {
        # Install template
        local parent='' && utils.dirname "$tgt" parent
        transaction.create_target_dir "$uid" "$parent" || return 1
        transaction.make_copy "$uid" "$rendered_file" "$tgt" || return 1
    }

    # Set target ownership and permission
    transaction.set_ownership "$tgt" "$uid" "$gid" || return 1
    transaction.set_permission "$tgt" "$perm" || return 1

    # Add to cache / update cache
    local src_uuid tgt_uuid
    src_uuid="$(transaction.add_cache "$txn_name" "$src")" || {
        transaction.__error_cache_failed "$src"
        return 1
    }
    tgt_uuid="$(transaction.add_cache "$txn_name" "$tgt")" || {
        transaction.__error_cache_failed "$tgt"
        return 1
    }

    # add new record
    local -A record=(
        [id]="" [type]="template" [source]="$src" [target]="$tgt"
        [uid]="$uid" [gid]="$gid"
        [src_cache]="$src_uuid" [tgt_cache]="$tgt_uuid"
        [permission]="$perm" [filter]="$filter"
        [fingerprint]="$fingerprint"
    )
    transaction.db_add_record "$new_db" record
    local why='' && transaction.root_reason "$tgt" "$uid" "$gid" why
    log.inf "Tmpl $src --> $tgt ... OK${why:+$__BDM_ROOT_TAG}"
}

# $1: dotfile directory
# $2: (optional) true to also remove targets modified externally
transaction.__prelude.uninstall() {
    local force="${2:-false}"
    local -a record_defs=()
    transaction.db_non_meta_records "$old_db" record_defs
    [[ "${#record_defs[@]}" -gt 0 ]] || return 0

    local record_def=''
    for record_def in "${record_defs[@]}"; do
        local -A record="$record_def"
        local src="${record[source]}" tgt="${record[target]}"
        local src_cache="${record[src_cache]}" tgt_cache="${record[tgt_cache]}"
        local type="${record[type]}" filter="${record[filter]}"

        # Remove decrypted source if correctly managed and not changed.
        # This assume that all.bdmenc file is created by encrypting the src.
        [[ "$PWD" != "$BDM_DOTFILE_ROOT/"*"/$txn_name" ]] ||
            [[ ! -f "$src.bdmenc" ]] ||
            ! transaction.check_cache "$txn_name" "$src" "$src_cache" "$filter" || {
            log.inf "Removing '$src' since '$src.bdmenc' exist ..."
            rm -f -- "${src:?}" # No need to sudo since it's in the source dir
        }

        # Remove target. Forcibly removed ones are trashed (restorable)
        local why='' && transaction.root_reason "$tgt" '' '' why
        "$force" || transaction.remove_managed_tgt_file "$txn_name" \
            "$tgt" "$type" "$src" "$tgt_cache" "$filter" || {
            log.inf "Remove $tgt ... Failed"
            transaction.__hint_modified "bdm uninstall -f $txn_name" \
                "$txn_name" "$tgt" "$type" "$src" "$tgt_cache" "$filter"
            return 1
        }
        ! "$force" || {
            transaction.remove_or_backup_managed_tgt_file "$txn_name" \
                "$tgt" "$type" "$src" "$tgt_cache" -1 "$filter" ||
                { log.inf "Remove $tgt ... Failed" && return 1; }
            # Like transaction.remove_tgt_file (rollback recreates it)
            transaction.__remove_created_parents "$tgt"
        }
        log.inf "Remove $tgt ... OK${why:+$__BDM_ROOT_TAG}"

        # Mark old record to be removed later
        transaction.db_mark_record "$old_db" "${record[id]}" '.rec..src..tgt.'
    done
}

# Remove all records left in old_db and also remove associated targets.
# Targets modified externally are kept (and no longer managed), unless forced.
# $1: dotfile directory
# $2: (optional) true to also remove targets modified externally
transaction.__prelude.purge_leftovers() {
    local force="${2:-false}"
    local -a record_defs=()
    transaction.db_non_meta_records "$old_db" record_defs
    [[ "${#record_defs[@]}" -gt 0 ]] || return 0

    local record_def=''
    for record_def in "${record_defs[@]}"; do
        local -A record="$record_def"
        # We use old filter on old target file here, since new filter is not
        # available in this context
        # transaction.__remove_old_target "${record[target]}" "${record[filter]}"

        local tgt filter="${record[filter]}"
        tgt="$(realpath -ms "${record[target]}")"

        # If old record is a (link to) dir and matches any prefix in new_db,
        # we should not remove it, since newly installed files can reside in
        # subdirectories of old dirs (to remove).
        [[ ! -d "$tgt" ]] || {
            # shellcheck disable=SC2317
            transaction.__filter_tgt() {
                local -n rec="$1"
                [[ ${rec[target]} == "$tgt" || ${rec[target]} == "$tgt"/* ]]
            }
            local -a new_defs=()
            transaction.db_filter_records "$new_db" transaction.__filter_tgt new_defs
            unset -f transaction.__filter_tgt
            [[ "${#new_defs[@]}" -eq 0 ]] || continue
        }

        local res='' why='' && transaction.root_reason "$tgt" '' '' why
        "$force" || transaction.remove_managed_tgt_file "$txn_name" \
            "${record[target]}" "${record[type]}" \
            "${record[source]}" "${record[tgt_cache]}" "$filter" || res=Kept
        ! "$force" || [[ ! -L "${record[target]}" && ! -e "${record[target]}" ]] ||
            transaction.remove_tgt_file "${record[target]}" || res=Failed
        log.inf "Remove $tgt ... ${res:-OK}${why:+$__BDM_ROOT_TAG}"
        db.remove_record "$old_db" "${record[id]}"
        transaction.remove_cache "$txn_name" "${record[src_cache]}"
        transaction.remove_cache "$txn_name" "${record[tgt_cache]}"
    done
    db.purge "$old_db"
}

## Install-DB I/O functions ####################################################

# add the meta record to db
# $1: db name
# $2: dict name (key `id` must have value `meta`)
transaction.db_add_meta_record() {
    local -a __meta_entries=(
        id              # id of the meta record (default to 'meta')
        hash            # hash of the bootstrap.sh file
        bdmver          # version of bdm used
        time            # install time (seconds since epoch)
        bootstrap_cache # cache file for bootstrap.sh
        vars_file_cache # cache file for variables
        dirs            # directories created by bdm for targets (one per line)
    )
    local -n __record_ref="$2"

    # Sanity check
    local __key=''
    for __key in "${__meta_entries[@]}"; do
        [[ -v __record_ref["$__key"] ]] || {
            log.err "$__key must exist in meta record"
            return 1
        }
    done
    [[ ${__record_ref[id]} == meta ]] || {
        log.err "id of the meta record must be 'meta'"
        return 1
    }

    # Add to db
    local record_cmd=''
    utils.dict_def "$2" record_cmd
    db.add_record "$1" "${__record_ref[id]}" "$record_cmd"
}

# $1: db name
# $2: name of result string (format: `([key]=val ...)`)
transaction.db_get_meta_record() {
    local -n __db_ref="$1"
    local -n __res_ref="$2"
    [[ "${#__db_ref[@]}" -ge 0 ]] || return
    local __rec_def=''
    for __rec_def in "${__db_ref[@]}"; do
        [[ -n $__rec_def ]] || continue
        local -A __rec="$__rec_def"
        [[ "${__rec[id]}" == meta ]] || continue
        __res_ref="$__rec_def"
        return 0
    done
    return 1
}

# Find install records with a filter (excluding the meta record)
# $1: db name
# $2: A filter function that accepts name of the associated array and returns 0/1
# $3: Name of the result array (will be emptied if non-empty, sorted by id)
#     Each entry in the result array will have the format of `([key]=val ...)`
transaction.db_filter_records() {
    local -n __db_ref="$1"
    local -n __res_ref="$3"
    __res_ref=()
    # Sort the keys by id without forking: indexed arrays iterate in index
    # order. Non-numeric keys (e.g. meta) go first, like `sort -n` does.
    local -a __ids=() __others=()
    local id=''
    for id in "${!__db_ref[@]}"; do
        [[ ! "$id" =~ ^(0|[1-9][0-9]{0,17})$ ]] || { __ids[id]="$id" && continue; }
        __others+=("$id")
    done
    for id in "${__others[@]}" "${__ids[@]}"; do
        local record_def="${__db_ref[$id]}"
        [[ "$record_def" ]] || continue
        local -A record="$record_def"
        [[ "${record[id]}" != meta ]] || continue
        ! "$2" record || __res_ref+=("$record_def")
    done
}

# Find install records with a filter (excluding the meta record)
# $1: db name
# $2: name of the result array (will be emptied if non-empty)
transaction.db_non_meta_records() {
    transaction.db_filter_records "$1" true "$2"
}

# Add one record to db
# $1: db name
# $2: associated array name
# If the `id` entry is empty, will generated a unique id instead.
# Records are store in a plain text file, with each record entry per row
# the first line of that file is the maximum record id.
transaction.db_add_record() {
    local -a __install_entries=(
        id         # a unique id to identify this record
        type       # type of the installation (dir|link|file|template)
        source     # source path (relative to dotfiles dir, absolute for link)
        src_cache  # source file/dir cache
        target     # absolute resolved destination path
        tgt_cache  # rendered template cache. "" if source == target
        uid        # user id of the target file
        gid        # group id of the target file
        permission # file permissions (e.g. 755)
        filter     # filter used when installing this entry
    )
    local -n __db_ref="$1"
    [[ "${__db_ref@a}" == A ]] || {
        log.err "Internal Error: '$1'must be an associated array"
        return 1
    }

    local -n __record_ref="$2"
    [[ "${__record_ref@a}" == A ]] || {
        log.err "Internal Error: '$2'must be an associated array"
        return 1
    }

    local record_cmd=''
    utils.dict_def "$2" record_cmd
    local -A "$2_copy=$record_cmd"

    local -n __record_ref="$2_copy"
    local __key=''
    for __key in "${__install_entries[@]}"; do
        [[ -v __record_ref["$__key"] ]] || {
            log.err "$__key must exist in record"
            return 1
        }
    done

    [[ "${__record_ref[id]}" ]] || {
        local max_id=''
        max_id="$(printf '%s\n' "${!__db_ref[@]}" | sort -n | tail -n 1)"
        max_id="${max_id:-0}"
        __record_ref[id]="$((max_id + 1))"
    }

    utils.dict_def "$2_copy" record_cmd
    db.add_record "$1" "${__record_ref[id]}" "$record_cmd"
}

# Mark record for removal later
# $1: db name
# $2: key
# $3: mark command. e.g. `mark=1`
transaction.db_mark_record() {
    local -n __db_ref="$1"
    local record_def="${__db_ref["$2"]}"
    local -A record="$record_def"
    record[del]="$3"
    utils.dict_def record record_def
    db.add_record "$1" "$2" "$record_def"
}

transaction.__wrap_functions
