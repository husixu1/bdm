#!/bin/bash
# shellcheck disable=SC1091

if [[ -n $__DEFINED_INSTALL_SH ]]; then return; fi
declare __DEFINED_INSTALL_SH=1

source "$(dirname "${BASH_SOURCE[0]}")"/utils.sh
source "$(dirname "${BASH_SOURCE[0]}")"/db.sh

## Transaction functions #######################################################

# Before executing the `install*/purge/clean` commands, `transaction:start`
# should be called to properly clean the residue of last installlation.
#
# When all install Ations are done, `transaction:commit` should be executed to
# save the entries to $DB_DIR/<bootstrap-dir-name> file

# name of the dotfile for current transaction
declare transaction_dotfile_name
# database file for current transaction
declare transaction_db_file

# $1: dotfile directory
transaction:start() {
    transaction_dotfile_name="$(basename "$1")"
    transaction_db_file="$DB_DIR/${transaction_dotfile_name}.db"
    db:load /dev/null new_db
    if [[ -f $transaction_db_file ]]; then
        db:load "$transaction_db_file" old_db
    else
        db:load /dev/null old_db
    fi

    # log metadata
    if [[ -f "$1/bootstrap.sh" ]]; then
        local -A meta_record=(
            [id]='meta' [hash]="$(hash_file "$1/bootstrap.sh")"
            [bdmver]="$BDM_VERSION" [time]="$(date +%s)"
        )
        transaction:db_add_meta_record new_db meta_record
    fi

    # # Create a directory to store copies of installed files
    # mkdir -p "$DB_DIR/${transaction_dotfile_name}"
}

# commit current db
transaction:commit() {
    db:save "$transaction_db_file" new_db
}

## Private util functions ######################################################

transaction:__install_handle_external_changes() {
    log:warning "$tgt changed externally, skipping ..."
    record[id]=''
    transaction:db_add_record new_db record
    db:remove_record old_db "$old_id"
}

transaction:__error_src_not_exist() { log:error "$1 does not exist"; }
transaction:__error_install_once() { log:error "... --> $1 can only be installed once in a transaction."; }
transaction:__warn_missing() { log:warning "$1 missing, reinstalling ..."; }
transaction:__warn_already_installed() { log:warning "$1 --> $2 already installed, adding record ..."; }
transaction:__warn_not_managed() { log:error "$1 is not managed by bdm, please remove it manually"; }
transaction:__warn_modified_externally() { log:warning "$1 modified externally, skip removing ..."; }
transaction:__warn_not_installed() { log:warning "$1 --> $2 not installed, skip removing ..."; }
transaction:__warn_install_no_record() { log:warning "$1 --> $2 is installed but not recorded, uninstalling anyway..."; }
transaction:__warn_dst_not_exist() { log:warning "$1 does not exist, skip removing ..."; }

## Install/Uninstall functions #################################################

# $1: source file
# $2: target location
# $3: uid
# $4: gid
transaction:install_link() {
    local src tgt uid gid perm old_records new_records
    src="$(realpath "$1")"
    tgt="$(realpath -ms "$2")"
    uid="$(id -u "$3")"
    gid="$(id -g "$4")"

    if ! [[ -e $src ]]; then
        transaction:__error_src_not_exist "$src"
        return 1
    fi

    # error if same target installed twice
    filter_tgt() {
        local -n rec="$1"
        [[ ${rec[target]} == "$tgt" ]]
    }
    new_records="$(transaction:db_filter_records new_db filter_tgt)"
    old_records="$(transaction:db_filter_records old_db filter_tgt)"
    if [[ -n "$new_records" ]]; then
        transaction:__error_install_once "$tgt"
        return 1
    fi

    local skip_install=false
    if [[ -n "$old_records" ]]; then
        # if old record with same source and target exists, try to update
        local remove_old_target=false
        mapfile -t record_cmds <<<"$old_records"
        for record_cmd in "${record_cmds[@]}"; do
            eval "$record_cmd"

            local old_id="${record[id]}"
            local old_type="${record[type]}"
            local old_uid="${record[uid]}"

            if [[ "$old_type" == "link" && -L "$tgt" && $tgt -ef $src ]]; then
                # if old target is still managed by bdm, skip processing
                skip_install=true
            elif [[ -L $tgt && $(realpath -ms "$tgt") == "$tgt" ]]; then
                if [[ "$old_uid" == "$(id -u root)" ]]; then
                    sudo unlink "$tgt"
                else
                    unlink "$tgt"
                fi
            elif [[ -L $tgt || -e $tgt ]]; then
                transaction:__install_handle_external_changes
                return 1
            else
                transaction:__warn_missing "$tgt"
            fi

            # Remove updated old record from old_db.
            # Anything remains in old_db will be removed before transaction ends
            db:remove_record old_db "$old_id"
        done
    else
        # if an old record is not fond, install this as a new record
        if [[ -L $tgt && $src -ef $tgt ]]; then
            # if source already installed correctly, simply update db
            transaction:__warn_already_installed "$src" "$tgt"
            skip_install=true
        elif [[ -L $tgt || -e $tgt ]]; then
            transaction:__warn_not_managed "$tgt"
            return 1
        fi
    fi

    # Install target and add record to db.
    if ! $skip_install; then
        if [[ "$uid" == "$(id -u root)" ]]; then
            sudo ln -s "$src" "$tgt"
        elif [[ "$uid" == "$(id -u)" ]]; then
            ln -s "$src" "$tgt"
        else
            # install as other user, also require root permission
            sudo ln -s "$src" "$tgt"
            sudo chown -h "$uid:$gid" "$tgt"
        fi
    fi

    local -A record=(
        [id]="" [type]="link" [source]="$src" [target]="$tgt"
        [uid]="$uid" [gid]="$gid" [hash]="$(hash_file "$tgt")"
        [permission]="" # permission of symlink is not used
    )
    transaction:db_add_record new_db record
    log:info "Link $src --> $tgt installed"
}

# $1: source file
# $2: target location
# $3: uid
# $4: gid
# $5: permission
transaction:install_file() {
    local src tgt uid gid perm old_records new_records
    src="$(realpath "$1")"
    tgt="$(realpath -ms "$2")"
    uid="$(id -u "$3")"
    gid="$(id -g "$4")"
    perm="$5"

    if ! [[ -e $src ]]; then
        transaction:__error_src_not_exist "$src"
        return 1
    fi

    # error if same target installed twice
    filter_tgt() {
        local -n rec="$1"
        [[ ${rec[target]} == "$tgt" ]]
    }
    new_records="$(transaction:db_filter_records new_db filter_tgt)"
    old_records="$(transaction:db_filter_records old_db filter_tgt)"
    if [[ -n "$new_records" ]]; then
        transaction:__error_install_once "$tgt"
        return 1
    fi

    local skip_install=false
    if [[ -n "$old_records" ]]; then
        # if old record with same source and target exists, try update directly
        local remove_old_target=false
        mapfile -t record_cmds <<<"$old_records"
        for record_cmd in "${record_cmds[@]}"; do
            eval "$record_cmd"

            local old_id="${record[id]}"
            local old_hash="${record[hash]}"
            local old_uid="${record[uid]}"
            local old_gid="${record[gid]}"
            local old_perm="${record[permission]}"

            if [[ -f "$tgt" &&
                "$(hash_file "$tgt")" == "$old_hash" &&
                "$(stat -c%u "$tgt")" == "$old_uid" &&
                "$(stat -c%g "$tgt")" == "$old_gid" &&
                "$(stat -c%a "$tgt")" == "$old_perm" ]]; then
                # If old target is not changed (still managed by bdm) ...
                if [[ "$(hash_file "$src")" == "$old_hash" &&
                "$uid" == "$old_uid" &&
                "$gid" == "$old_gid" &&
                "$perm" == "$old_perm" ]]; then
                    # If old target is equal to new target, skip processing
                    skip_install=true
                else
                    # Otherwise uninstall old target
                    if [[ "$old_uid" == "$(id -u root)" ]]; then
                        sudo rm "$tgt"
                    else
                        rm "$tgt"
                    fi
                fi
            elif [[ -L $tgt || -e $tgt ]]; then
                transaction:__install_handle_external_changes
                return 1
            else
                transaction:__warn_missing "$tgt"
            fi

            # Remove updated old record from old_db.
            # Anything remains in old_db will be removed before transaction ends
            db:remove_record old_db "$old_id"
        done
    else
        # if an old record is not fond, install this as a new record
        if [[ -f $tgt && "$(hash_file "$tgt")" == "$(hash_file "$src")" &&
        "$perm" == "$(stat -c%a "$tgt")" &&
        "$gid" == "$(stat -c%g "$tgt")" &&
        "$uid" == "$(stat -c%u "$tgt")" ]]; then
            # if source already installed correctly, simply update db
            transaction:__warn_already_installed "$src" "$tgt"
            skip_install=true
        elif [[ -L $tgt || -e $tgt ]]; then
            transaction:__warn_not_managed "$tgt"
            return 1
        fi
    fi

    # Install target and add record to db.
    if ! $skip_install; then
        if [[ "$uid" == "$(id -u)" ]]; then
            install -m "$perm" -o "$uid" -g "$gid" "$src" "$tgt"
        else
            sudo install -m "$perm" -o "$uid" -g "$gid" "$src" "$tgt"
        fi
    fi
    local -A record=(
        [id]="" [type]="file" [source]="$src" [target]="$tgt"
        [uid]="$uid" [gid]="$gid" [hash]="$(hash_file "$tgt")"
        [permission]="$perm"
    )
    transaction:db_add_record new_db record
    log:info "File $src --> $tgt installed"
}

# $@: <cmd> [args...] --
# $@+2: target location
# $@+3: uid
# $@+4: gid
# $@+5: permission
transaction:install_template() {
    local -a cmd=()
    local src tgt uid gid perm old_records new_records
    while [[ "$1" != "--" ]]; do
        cmd+=("$1")
        shift
    done
    tgt="$(realpath -ms "$2")"
    uid="$(id -u "$3")"
    gid="$(id -g "$4")"
    perm="$5"

    # error if same target installed twice
    filter_tgt() {
        local -n rec="$1"
        [[ ${rec[target]} == "$tgt" ]]
    }
    new_records="$(transaction:db_filter_records new_db filter_tgt)"
    old_records="$(transaction:db_filter_records old_db filter_tgt)"
    if [[ -n "$new_records" ]]; then
        transaction:__error_install_once "$tgt"
        return 1
    fi

    local skip_install=false
    if [[ -n "$old_records" ]]; then
        # if old record with same source and target exists, try update directly
        local remove_old_target=false
        mapfile -t record_cmds <<<"$old_records"
        for record_cmd in "${record_cmds[@]}"; do
            eval "$record_cmd"

            local old_id="${record[id]}"
            local old_hash="${record[hash]}"
            local old_uid="${record[uid]}"
            local old_gid="${record[gid]}"
            local old_perm="${record[permission]}"

            if [[ -f "$tgt" &&
                "$(hash_file "$tgt")" == "$old_hash" &&
                "$(stat -c%u "$tgt")" == "$old_uid" &&
                "$(stat -c%g "$tgt")" == "$old_gid" &&
                "$(stat -c%a "$tgt")" == "$old_perm" ]]; then
                # Always uninstall old target since we cannot predict whether
                # the newly generated target is the same as the old one without
                # actually generating it.
                if [[ "$old_uid" == "$(id -u root)" ]]; then
                    sudo rm "$tgt"
                else
                    rm "$tgt"
                fi
            elif [[ -L $tgt || -e $tgt ]]; then
                transaction:__install_handle_external_changes
            else
                transaction:__warn_missing "$tgt"
            fi

            # Remove updated old record from old_db.
            # Anything remains in old_db will be removed before transaction ends
            db:remove_record old_db "$old_id"
        done
    else
        local tmp_file=""
        tmp_file="$(mktemp)"
        if ! ("${cmd[@]}" >"$tmp_file"); then
            log:error "Failed executing command: ${cmd[*]}"
            return 1
        fi

        # if an old record is not fond, install this as a new record
        if [[ -f $tgt &&
            "$(hash_file "$tgt")" == "$(hash_file "$tmp_file")" &&
            "$perm" == "$(stat -c%a "$tgt")" &&
            "$gid" == "$(stat -c%g "$tgt")" &&
            "$uid" == "$(stat -c%u "$tgt")" ]]; then
            # if source already installed correctly, simply update db
            transaction:__warn_already_installed "$src" "$tgt"
            skip_install=true
        elif [[ -L $tgt || -e $tgt ]]; then
            transaction:__warn_not_managed "$tgt"
            return 1
        fi
    fi

    # Install target and add record to db.
    if ! $skip_install; then
        if [[ -z $tmp_file ]]; then
            local tmp_file=""
            tmp_file="$(mktemp)"
            if ! ("${cmd[@]}" >|"$tmp_file"); then
                log:error "Failed executing command: ${cmd[*]}"
                return 1
            fi
        fi

        if [[ "$uid" == "$(id -u)" ]]; then
            install -m "$perm" -o "$uid" -g "$gid" "$tmp_file" "$tgt"
        else
            sudo install -m "$perm" -o "$uid" -g "$gid" "$tmp_file" "$tgt"
        fi
        rm "$tmp_file"
    fi
    local -A record=(
        [id]="" [type]="template" [source]="${cmd[*]}" [target]="$tgt"
        [uid]="$uid" [gid]="$gid" [hash]="$(hash_file "$tgt")"
        [permission]="$perm"
    )
    transaction:db_add_record new_db record
    log:info "Template target $tgt installed"
}

# $1: target location
# $2: uid
# $3: gid
# $4: permission
transaction:install_directory() {
    local tgt old_records new_records
    tgt="$(realpath -ms "$1")"
    uid="$(id -u "$2")"
    gid="$(id -g "$3")"
    perm="$4"

    filter_tgt() {
        local -n rec="$1"
        [[ ${rec[target]} == "$tgt" && ${rec[type]} == "dir" ]]
    }
    new_records="$(transaction:db_filter_records new_db filter_tgt)"
    old_records="$(transaction:db_filter_records old_db filter_tgt)"
    if [[ -n "$new_records" ]]; then
        transaction:__error_install_once "$tgt"
        return 1
    fi

    if [[ -n "$old_records" ]]; then
        mapfile -t record_cmds <<<"$old_records"

        local remove_old_target=false
        for record_cmd in "${record_cmds[@]}"; do
            eval "$record_cmd"
            local old_id="${record[id]}"
            local old_tgt="${record[target]}"
            local old_uid="${record[uid]}"

            if [[ -d $old_tgt ]]; then
                log:info "removing old target $old_tgt"
                remove_old_target=true
                if [[ "$uid" == "$(id -u)" ]]; then
                    local remove_asroot=false
                else
                    local remove_asroot=true
                fi
            else
                transaction:__warn_missing "$old_tgt"
            fi
            # remove from old database
            db:remove_record old_db "$old_id"
        done

        if $remove_old_target; then
            # remove old target
            if $remove_asroot; then
                sudo rmdir --ignore-fail-on-non-empty -p "$old_tgt"
            else
                rmdir --ignore-fail-on-non-empty -p "$old_tgt"
            fi
        fi
    fi

    if [[ "$uid" == "$(id -u)" ]]; then
        install -m "$perm" -o "$uid" -g "$gid" -d "$tgt"
    else
        sudo install -m "$perm" -o "$uid" -g "$gid" -d "$tgt"
    fi
    local -A record=(
        [id]="" [type]="dir" [source]="" [target]="$tgt" [hash]=""
        [uid]="$uid" [gid]="$gid" [permission]="$perm"
    )
    transaction:db_add_record new_db record
    log:info "${tgt/%\//}/ created"
}

# $1: source file/directory (relative paths will be translated to realpath)
# $2: target location
# $3: optional, set to "asroot" if remove symlink as root
# $4: optional, set to "skiprec" to skip removing db record
# return: 0|1: caller should return this value, 2: caller should continue
transaction:remove_link() {
    local src tgt old_records new_records
    src="$(realpath "$1")"
    tgt="$(realpath -ms "$2")"
    if ! [[ -e $src ]]; then
        transaction:__error_src_not_exist "$src"
        return 1
    fi

    local require_root="false"
    if [[ $3 == "asroot" ]]; then
        require_root="true"
    fi

    __remove_target() {
        # Remove target symlink
        if $require_root; then
            sudo unlink "$tgt"
        else
            unlink "$tgt"
        fi
        log:info "$src --> $tgt removed"
    }

    filter() {
        local -n rec="$1"
        [[ ${rec[source]} == "$src" && ${rec[target]} == "$tgt" ]]
    }
    old_records="$(transaction:db_filter_records old_db filter)"
    new_records="$(transaction:db_filter_records new_db filter)"
    if [[ -n "$old_records" || -n "$new_records" ]]; then
        local -a old_record_cmds=() new_record_cmds=()
        local -a old_records_to_remove=() new_records_to_remove=()
        local remove_cur_target=false

        mapfile -t old_record_cmds <<<"$old_records"
        mapfile -t new_record_cmds <<<"$new_records"

        local record_type="old"
        for record_cmd in "${old_record_cmds[@]}" "--" "${new_record_cmds[@]}"; do
            if [[ -z $record_cmd ]]; then continue; fi
            if [[ "$record_cmd" == "--" ]]; then
                record_type="new"
                continue
            fi

            local -A record=()
            eval "$record_cmd"
            local old_tgt="${record["target"]}"
            local old_hash="${record["hash"]}"
            if [[ -L $old_tgt && $old_tgt -ef $src ]]; then
                remove_cur_target=true
            elif [[ -L $old_tgt || -e $old_tgt ]]; then
                transaction:__warn_modified_externally "$old_tgt"
            else
                transaction:__warn_not_installed "$src" "$old_tgt"
            fi

            if [[ "$record_type" == old ]]; then
                old_records_to_remove+=("${record[id]}")
            elif [[ "$record_type" == new ]]; then
                new_records_to_remove+=("${record[id]}")
            fi
        done

        # same target are only removed once
        if $remove_cur_target; then
            log:info "removing $src --> $old_tgt ..."
            __remove_target
        fi

        if [[ $4 != "skiprec" ]]; then
            for id in "${old_records_to_remove[@]}"; do
                db:remove_record old_db "$id"
            done
            for id in "${new_records_to_remove[@]}"; do
                db:remove_record new_db "$id"
            done
        fi
    else
        if [[ -L $tgt && $src -ef $tgt ]]; then
            transaction:__warn_install_no_record "$src" "$tgt"
            __remove_target
        elif [[ -L $tgt || -e $tgt ]]; then
            transaction:__warn_not_managed "$tgt"
        else
            transaction:__warn_dst_not_exist "$tgt"
        fi
    fi

}

# $1: source file/directory (relative paths will be translated to realpath)
# $2: target location
# $3: optional, set to "asroot" if install symlink as root
# $4: optional, set to "skiprec" to skip removing db record
# return: 0|1: caller should return this value, 2: caller should continue
transaction:remove_file() {
    local src tgt old_records new_records
    src="$(realpath "$1")"
    tgt="$(realpath -ms "$2")"
    if ! [[ -e $src ]]; then
        transaction:__error_src_not_exist "$src"
        return 1
    fi

    local require_root="false"
    if [[ $3 == "asroot" ]]; then
        require_root="true"
    fi

    __remove_target() {
        # Remove target
        if $require_root; then
            sudo rm "$tgt"
        else
            rm "$tgt"
        fi
        log:info "$src --> $tgt removed"
    }

    filter() {
        local -n rec="$1"
        [[ ${rec[source]} == "$src" && ${rec[target]} == "$tgt" ]]
    }
    old_records="$(transaction:db_filter_records old_db filter)"
    new_records="$(transaction:db_filter_records new_db filter)"
    if [[ -n "$old_records" || -n "$new_records" ]]; then
        local -a old_record_cmds=() new_record_cmds=()
        local -a old_records_to_remove=() new_records_to_remove=()
        local remove_cur_target=false

        mapfile -t old_record_cmds <<<"$old_records"
        mapfile -t new_record_cmds <<<"$new_records"

        local record_type="old"
        for record_cmd in "${old_record_cmds[@]}" "--" "${new_record_cmds[@]}"; do
            if [[ -z $record_cmd ]]; then continue; fi
            if [[ "$record_cmd" == "--" ]]; then
                record_type="new"
                continue
            fi

            local -A record=()
            eval "$record_cmd"
            local old_tgt="${record["target"]}"
            local old_hash="${record["hash"]}"
            if [[ -f $old_tgt && "$(hash_file "$old_tgt")" == "$old_hash" ]]; then
                remove_cur_target=true
            elif [[ -L $old_tgt || -e $old_tgt ]]; then
                transaction:__warn_modified_externally "$old_tgt"
            else
                transaction:__warn_not_installed "$src" "$old_tgt"
            fi

            if [[ "$record_type" == old ]]; then
                old_records_to_remove+=("${record[id]}")
            elif [[ "$record_type" == new ]]; then
                new_records_to_remove+=("${record[id]}")
            fi
        done

        # same target are only removed once
        if $remove_cur_target; then
            log:info "removing $src --> $old_tgt ..."
            __remove_target
        fi

        if [[ $5 != "skiprec" ]]; then
            for id in "${old_records_to_remove[@]}"; do
                db:remove_record old_db "$id"
            done
            for id in "${new_records_to_remove[@]}"; do
                db:remove_record new_db "$id"
            done
        fi
    else
        if [[ -f $tgt && "$(hash_file "$tgt")" == "$(hash_file "$src")" ]]; then
            transaction:__warn_install_no_record "$src" "$tgt"
            __remove_target
        elif [[ -L $tgt || -e $tgt ]]; then
            transaction:__warn_not_managed "$tgt"
        else
            transaction:__warn_dst_not_exist "$tgt"
        fi
    fi
}

# $1: target location
# $2: optional, set to "asroot" if root premission required
transaction:remove_directory() {
    local tgt old_records new_records
    tgt="$(realpath -ms "$1")"
    filter() {
        local -n rec="$1"
        [[ ${rec[target]} == "$tgt" && ${rec[type]} == "dir" ]]
    }
    old_records="$(transaction:db_filter_records old_db filter)"
    new_records="$(transaction:db_filter_records new_db filter)"

    local do_rmdir=true
    if [[ -n "$old_records" || -n "$new_records" ]]; then
        local -a old_record_cmds=() new_record_cmds=()
        local -a old_records_to_remove=() new_records_to_remove=()

        mapfile -t old_record_cmds <<<"$old_records"
        mapfile -t new_record_cmds <<<"$new_records"

        local record_type="old"
        for record_cmd in "${old_record_cmds[@]}" "--" "${new_record_cmds[@]}"; do
            if [[ -z $record_cmd ]]; then continue; fi
            if [[ "$record_cmd" == "--" ]]; then
                record_type="new"
                continue
            fi

            eval "$record_cmd"
            local old_tgt="${record["target"]}"

            if [[ ! -d $old_tgt ]]; then
                log:warning "$old_tgt missing, removing record ..."
                do_rmdir=false
            fi

            if [[ "$record_type" == old ]]; then
                old_records_to_remove+=("${record[id]}")
            elif [[ "$record_type" == new ]]; then
                new_records_to_remove+=("${record[id]}")
            fi
        done

        for id in "${old_records_to_remove[@]}"; do
            db:remove_record old_db "$id"
        done
        for id in "${new_records_to_remove[@]}"; do
            db:remove_record new_db "$id"
        done
    else
        if [[ -d "$tgt" ]]; then
            transaction:__warn_install_no_record "$src" "$tgt"
        else
            transaction:__warn_dst_not_exist "$tgt"
            do_rmdir=false
        fi
    fi

    if $do_rmdir; then
        if [[ "$2" == "asroot" ]]; then
            sudo rmdir --ignore-fail-on-non-empty -p "$tgt"
        else
            rmdir --ignore-fail-on-non-empty -p "$tgt"
        fi
    fi
    log:info "${1/%\//}/ removed"
}

# remove all records left in old_db and also remove associated targets.
transaction:purge_leftovers() {
    local record_cmds
    mapfile -t record_cmds <<<"$(transaction:db_non_meta_records old_db)"
    if [[ -z ${record_cmds[*]} ]]; then return 0; fi

    local -a directories_to_purge=()
    for record_cmd in "${record_cmds[@]}"; do
        eval "$record_cmd"
        local source="${record[source]}"
        local target="${record[target]}"
        local type="${record[type]}"
        local hash="${record[hash]}"
        local uid="${record[uid]}"

        if [[ $type == "dir" ]]; then
            directories_to_purge+=("$target")
        else
            if [[ "$uid" == "$(id -u)" ]]; then
                identity="asuser"
            else
                identity="asroot"
            fi

            if [[ "$type" == "link" ]]; then
                transaction:remove_link "$source" "$target" "$identity" "skiprec"
            else
                transaction:remove_file "$source" "$target" "$identity" "skiprec"
            fi
        fi
    done

    # purge directory at last so that they can be emptied first
    for target in "${directories_to_purge[@]}"; do
        if [[ "$uid" == "$(id -u)" ]]; then
            rmdir --ignore-fail-on-non-empty -p "$target"
        else
            sudo rmdir --ignore-fail-on-non-empty -p "$target"
        fi
        log:info "${target/%\//}/ removed"
    done

    db:purge old_db
}

# Backup file/link/directory if it's not installed by bdm.
# If $1 (source file) is not provided, will only check databases, otherwise will
# also check if the target file matches the source file if database check fails.
# $1: source file (optional)
# $2: target location
transaction:backup_if_not_installed() {
    if [[ $# -eq 1 ]]; then
        tgt="$(realpath -ms "$1")"
    else
        src="$(realpath "$1")"
        tgt="$(realpath -ms "$2")"
    fi

    # if target does not exist, nothing needs to be done
    if [[ ! -e "$tgt" && ! -L "$tgt" ]]; then
        return 0
    fi

    # utility function for backing up the target
    backup_target() {
        target="$1"
        target_uid="$(stat -c %u "$target")"
        if [[ "$target_uid" == "$(id -u root)" ]]; then
            sudo mv "$target" "${target}.bdm_bak_$(date +%s)"
        else
            mv "$target" "${target}.bdm_bak_$(date +%s)"
        fi
    }

    # check if the target is recorded as installed in database
    filter() {
        local -n rec="$1"
        [[ ${rec[target]} == "$tgt" ]]
    }
    old_records="$(transaction:db_filter_records old_db filter)"
    new_records="$(transaction:db_filter_records new_db filter)"
    if [[ -n "${old_records}" ]]; then
        # As each target can only be installed once, we can safely assume
        # that there is only one record if target is found in old_db
        mapfile -t record_cmds <<<"$old_records"
        eval "${record_cmds[0]}"

        local old_id="${record[id]}"
        local old_src="${record[source]}"
        local old_hash="${record[hash]}"
        local old_uid="${record[uid]}"

        if [[ ("$old_hash" == "symlink" && "$tgt" -ef "$old_src") || (
            "$old_hash" == "directory" && -d "$tgt") || (
            "$old_hash" != "symlink" && "$old_hash" != "directory" &&
            -f "$tgt" && "$(hash_file "$tgt")" == "$old_hash") ]]; then
            # if correctly installed, do nothing.
            return 0
        else
            # if modified externally, backup and remove record from old_db
            backup_target "$tgt"
            db:remove_record old_db "$old_id"
            return 0
        fi
    elif [[ -n "${new_records}" ]]; then
        # If the tgt is just installed within the same transaction, do nothing
        return 0
    fi

    # if not present in database, but src provided, check against src
    if [[ -n "$src" ]]; then
        if [[ (-L "$tgt" && "$tgt" -ef "$src") || (-f "$tgt" &&
            $(hash_file "$tgt") == "$(hash_file "$src")") ]]; then
            return 0
        fi
    fi

    # if all check failed, just back it up
    backup_target "$tgt"
}

## Install-DB I/O functions ####################################################

readonly -A __meta_entries=(
    ["id"]=1     # id of the meta record (default to 'meta')
    ["hash"]=1   # hash of the bootstrap.sh file
    ["bdmver"]=1 # version of bdm used
    ["time"]=1   # install time (seconds since epoch)
)

# add the meta record to db
# $1: db name
# $2: associated array name
# if the `id` entry is empty, will use 'meta' instead.
transaction:db_add_meta_record() {
    local record_cmd
    record_cmd="$(declare -p "$2")"
    eval "${record_cmd/ $2=/ record=}"

    for key in "${!record[@]}"; do
        if [[ -z "${__meta_entries["$key"]}" ]]; then
            log:error "$key must exist in record"
            return 1
        fi
    done

    if [[ ${record[id]} != meta ]]; then
        log:error "id of the meta record must be 'meta'"
        return 1
    fi
    db:add_record "$1" "${record[id]}" "$(typeset -p record)"
}

# Records are store in a plain text file, with each record entry per row
# the first line of that file is the maximum record id

readonly -A __install_entries=(
    ["id"]=1         # a unique id to identify this record
    ["type"]=1       # type of the installation (dir|link|file|template)
    ["source"]=1     # absolute resolved source path
    ["target"]=1     # absolut resolved destination path
    ["hash"]=1       # file hash
    ["uid"]=1        # user id of the target file
    ["gid"]=1        # group id of the target file
    ["permission"]=1 # file permissions (e.g. 755)
)

# find install records with a filter (excluding the meta record)
# $1: db name
# $2: a filter function that accepts name of the associated array and returns 0/1
# print: list of records, separated by '\n'
transaction:db_filter_records() {
    while read -r record_cmd; do
        if [[ -z $record_cmd ]]; then continue; fi
        unset record
        eval "$record_cmd"
        if [[ "${record[id]}" == meta ]]; then continue; fi
        if "$2" record; then echo "$record_cmd"; fi
    done <<<"$(db:all_values "$1")"
}

# find install records with a filter (excluding the meta record)
# $1: db name
# print: list of non-meta records, separated by '\n'
transaction:db_non_meta_records() {
    transaction:db_filter_records "$1" true
}

# add one record to db
# $1: db name
# $2: associated array name
# if the `id` entry is empty, will generated a unique id instead.
transaction:db_add_record() {
    local record_cmd
    record_cmd="$(declare -p "$2")"
    eval "${record_cmd/ $2=/ record=}"

    for key in "${!record[@]}"; do
        if [[ -z "${__install_entries["$key"]}" ]]; then
            log:error "$key must exist in record"
            return 1
        fi
    done

    if [[ -z "${record[id]}" ]]; then
        local max_id
        max_id=$(db:all_keys "$1" | sort -n | tail -n 1)
        max_id=${max_id:-0}
        record[id]="$((max_id + 1))"
    fi

    db:add_record "$1" "${record[id]}" "$(typeset -p record)"
}
