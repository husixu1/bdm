#!/bin/bash
# shellcheck disable=SC1090
# shellcheck disable=SC2178
# shellcheck source=utils.sh
# shellcheck source=bootstrap.sh

if [[ -n $__DEFINED_CACHE_SH ]]; then return; fi
declare __DEFINED_CACHE_SH=1

# Dotfile Metadata Caches ######################################################
################################################################################

# Wrap all functions prefixed by '__prelude.' with '__prelude_wrapper'
cache.__wrap_functions() {
    local -a cmd=()
    while read -ra cmd; do
        local func_name="${cmd[2]}"
        [[ ! $func_name =~ ^cache.__prelude_db.[[:alpha:]].*$ ]] ||
            eval "cache${func_name#cache.__prelude_db}() {
                    cache.__prelude_wrapper_db $func_name \"\$@\"; }"
        [[ ! $func_name =~ ^cache.__prelude_df.[[:alpha:]].*$ ]] ||
            eval "cache${func_name#cache.__prelude_df}() {
                    cache.__prelude_wrapper_df $func_name \"\$@\"; }"
        [[ ! $func_name =~ ^cache.__prelude_fs.[[:alpha:]].*$ ]] ||
            eval "cache${func_name#cache.__prelude_fs}() {
                    cache.__prelude_wrapper_fs $func_name \"\$@\"; }"
    done < <(declare -F)
}

# $1: function name
# ${@:1} function args
cache.__prelude_wrapper_fs() {
    local __PFX='__bdm_cache'

    # Load cache only once (at the first call)
    typeset -p "${__PFX}_fs_loaded" &>/dev/null || {
        [[ ! -f "$BDM_CACHE_DIR/hashes.cache" ]] ||
            source "$BDM_CACHE_DIR/hashes.cache"
        declare -g "${__PFX}_fs_loaded=true"
        # Only save files once on exit since saving takes relatively long time
        utils.trap_add "cache.save_files" EXIT

        typeset -p "${__PFX}_f_stat" &>/dev/null || declare -gA "${__PFX}_f_stat=()"
        typeset -p "${__PFX}_f_hash" &>/dev/null || declare -gA "${__PFX}_f_hash=()"
        declare -g "${__PFX}_fs_ro=false"
    }

    # map file path to their ctime:size
    local -n c_f_stat="${__PFX}_f_stat"
    # map file path to their hashes
    local -n c_f_hash="${__PFX}_f_hash"
    "$@"
}

cache.__remove_file() {
    local file="$1"
    unset "c_f_stat[$file]"
    unset "c_f_hash[$file]"
}

cache.__prelude_fs.save_files() {
    : >|"$BDM_CACHE_DIR/hashes.cache"
    # Remove non-existing files
    for file in "${!c_f_stat[@]}"; do
        [[ -L "$file" || -e "$file" ]] || cache.__remove_file "$file"
    done
    # Save the cache
    local cmd=''
    for name in "${__PFX}_f_stat" "${__PFX}_f_hash"; do
        cmd="$(typeset -p "$name")"
        echo "declare -gA $name=${cmd#*"$name"=}" >>"$BDM_CACHE_DIR/hashes.cache"
    done
}

# $1: File path
# $2: Result string name
# $3: (optional) File loader, must be 'command' or 'sudo'. Empty means 'command'.
cache.__prelude_fs.hash_file() {
    [[ -e "$1" ]] || return 1
    local __path="$1" __stat=''
    [[ "${1:0:1}" == / ]] || __path="$PWD/$1"
    [[ -z "$3" || "$3" == "command" || "$3" == "sudo" ]] || {
        log.err "Internal Error: Invalid file loader: $3"
        return 1
    }

    local -n __assume_ro="${__PFX}_fs_ro"
    __stat="${c_f_stat["$__path"]}"
    { $__assume_ro && [[ "$__stat" ]]; } ||
        __stat="$(${3:-command} stat -Lc '%.9Z:%s' "$1")" || return 1
    [[ -v c_f_stat["$__path"] && "${c_f_stat["$__path"]}" == "$__stat" ]] || {
        c_f_stat["$__path"]="$__stat"
        c_f_hash["$__path"]="$(${3:-command} cat "$__path" | utils.hash_file -)"
    }
    local -n __res_ref="$2"
    __res_ref="${c_f_hash["$__path"]}"
}

# Refresh all file's hash that is already in fs cache.
# $1: File loader, must be 'command' or 'sudo'.
cache.__prelude_fs.refresh_all_files_hash() {
    [[ "$1" == "command" || "$1" == "sudo" ]] || {
        log.err "Internal Error: Invalid file loader: $__sudo"
        return 1
    }

    # Filter out existing files
    local -a __paths=() __path=''
    for __path in "${!c_f_stat[@]}"; do
        [[ -e "$__path" ]] || continue
        __paths+=("$__path")
    done
    [[ ${#__paths[@]} -gt 0 ]] || return 0

    # Batch stat existing files
    local -a __stats=()
    mapfile -t __stats < <(${1:-command} stat -Lc '%.9Z:%s' "${__paths[@]}")

    # Update cache
    for i in $(seq ${#__paths[@]}); do
        local __stat="${__stats[$((i - 1))]}"
        local __path="${__paths[$((i - 1))]}"
        [[ "${c_f_stat["$__path"]}" == "$__stat" ]] || {
            c_f_stat["$__path"]="$__stat"
            c_f_hash["$__path"]="$(${1:-command} cat "$__path" | utils.hash_file -)"
        }
    done
}

# For read-only routines, we can call cache.assume_ro at the beginning of the
# function. When we assume read-only, cache.hash_file will not call $(stat),
# which can save a lot of overhead when called repeatedly. This function should
# be combined with cache.refresh_files_hash to bash preload hashes into memory.
# At the end of the routine, we must call cache.assume_rw to unset the assumption.
cache.assume_ro() {
    local __PFX='__bdm_cache'
    declare -g "${__PFX}_fs_ro=true"
}

# Unset the assume_ro bit
cache.assume_rw() {
    local __PFX='__bdm_cache'
    declare -g "${__PFX}_fs_ro=false"
}

# $1: function name
# ${@:1} function args
cache.__prelude_wrapper_db() {
    local __PFX='__bdm_cache'

    # Load cache only once (at the first call)
    typeset -p "${__PFX}_db_loaded" &>/dev/null || {
        [[ ! -f "$BDM_CACHE_DIR/db.cache" ]] ||
            source "$BDM_CACHE_DIR/db.cache"
        declare -g "${__PFX}_db_loaded=true"

        typeset -p "${__PFX}_uuid_d" &>/dev/null || declare -gA "${__PFX}_uuid_d=()"
        typeset -p "${__PFX}_d_uuid" &>/dev/null || declare -gA "${__PFX}_d_uuid=()"
        typeset -p "${__PFX}_uuid_t" &>/dev/null || declare -gA "${__PFX}_uuid_t=()"
        typeset -p "${__PFX}_t_uuid" &>/dev/null || declare -gA "${__PFX}_t_uuid=()"
        typeset -p "${__PFX}_db_c" &>/dev/null || declare -gA "${__PFX}_db_c=()"
        typeset -p "${__PFX}_db_h" &>/dev/null || declare -gA "${__PFX}_db_h=()"
        typeset -p "${__PFX}_db_t" &>/dev/null || declare -gA "${__PFX}_db_t=()"
        typeset -p "${__PFX}_t_db" &>/dev/null || declare -gA "${__PFX}_t_db=()"
    }

    # map adhoc uuids to dbs (basename without .db suffx)
    local -n c_uuid_db="${__PFX}_uuid_d"
    # map dbs to adhoc uuids
    local -n c_db_uuid="${__PFX}_d_uuid"
    # map adhoc uuid to tgt file paths
    local -n c_uuid_tgts="${__PFX}_uuid_t"
    # map tgt file paths to adhoc uuids
    local -n c_tgts_uuid="${__PFX}_t_uuid"
    # Map db to their ctimes
    local -n c_db_ctime="${__PFX}_db_c"
    # Map db to their hashes
    local -n c_db_hashs="${__PFX}_db_h"
    # Map db name to '<tgt-uuid-1>\n<tgt-uuid-2>\n...'
    local -n c_db_tgts="${__PFX}_db_t"
    # Map target files to '<db-uuid-1>\n<db-uuid-2>\n...'
    local -n c_tgts_db="${__PFX}_t_db"
    "$@"
}

# Remove db from cache
# $1: db name (must exist in cache)
cache.__remove_db() {
    local db="$1"

    unset "c_db_ctime[$db]"
    unset "c_db_hashs[$db]"
    local db_uuid="${c_db_uuid["$db"]}"
    unset "c_db_uuid[$db]"
    unset "c_uuid_db[$db_uuid]"

    local -a tgt_uuids=()
    mapfile -t tgt_uuids < <(printf %s "${c_db_tgts["$db"]}")

    local tgt_uuid='' tgt=''
    for tgt_uuid in "${tgt_uuids[@]}"; do
        tgt="${c_uuid_tgts["$tgt_uuid"]}"
        c_tgts_db["$tgt"]="${c_tgts_db["$tgt"]/"$db_uuid"$'\n'/}"
        [[ -n ${c_tgts_db["$tgt"]} ]] || {
            unset "c_tgts_uuid[$tgt]"
            unset "c_uuid_tgts[$tgt_uuid]"
        }
    done
    unset "c_db_tgts[$db]"
}

# Incremental update of db to match the dbs' state in the $BDM_DB_DIR.
# I must be drunk when writing this function.
cache.__load_dbs() {
    pushd "$BDM_DB_DIR" >/dev/null || exit 1
    local db_unchanged=true
    # shellcheck disable=SC2064
    trap "$(shopt -p nullglob dotglob failglob)"'
        popd >/dev/null || exit 1
        $db_unchanged || cache.__save_dbs
        trap - RETURN' RETURN

    shopt -s nullglob dotglob
    shopt -u failglob
    local -a db_files=(*.db)
    [[ "${#db_files[@]}" -gt 0 ]] || {
        # If there's no dbs, simply unset everything and return
        c_db_uuid=() c_uuid_db=() c_tgts_uuid=() c_uuid_tgts=()
        c_db_ctime=() c_db_hashs=() c_db_tgts=() c_tgts_db=()
        db_unchanged=false
        return 0
    }

    # Delete removed dbs
    local -a del_dbs=() add_dbs=()
    mapfile -t del_dbs < <(comm -23 \
        <([[ "${#c_db_ctime[@]}" -eq 0 ]] ||
            printf '%s.db\n' "${!c_db_ctime[@]}" | sort -u) \
        <([[ "${#db_files[@]}" -eq 0 ]] ||
            printf '%s\n' "${db_files[@]}" | sort -u))
    for db_file in "${del_dbs[@]}"; do
        [[ -n "$db_file" ]] || continue
        db_unchanged=false
        local db="${db_file%.db}"
        cache.__remove_db "$db"
    done

    # Load changed and added dbs
    local old_ctimes='' db='' new_ctimes='' db_file=''
    for db in "${!c_db_ctime[@]}"; do
        old_ctimes+="${c_db_ctime["$db"]} $db.db"$'\n'
    done
    for db_file in "${db_files[@]}"; do
        new_ctimes+="$(stat -Lc '%.9Z' "$db_file") $db_file"$'\n'
    done
    mapfile -t add_dbs < <(comm -13 \
        <(sort <<<"$old_ctimes") <(sort <<<"$new_ctimes"))
    local db_file=''
    for line in "${add_dbs[@]}"; do
        [[ -n "$line" ]] || continue
        db_unchanged=false
        read -r ctime db_file <<<"$line"
        local db="${db_file%.db}"

        # Get db hash
        local db_hash=''
        cache.hash_file "$db_file" db_hash

        # Test if db content changed/added. If content not changed,
        # no update other than ctime is needed
        [[ -z "${c_db_ctime[$db]}" ]] || {
            [[ ${c_db_hashs[$db]} != "$db_hash" ]] || {
                c_db_ctime["$db"]="$ctime"
                continue
            }
            cache.__remove_db "$db"
        }

        # udpate everything
        local db_uuid=''
        while
            db_uuid="$(utils.gen_uuid)"
            [[ -n ${c_uuid_db["$db_uuid"]} ]]
        do :; done
        c_uuid_db["$db_uuid"]="$db"
        c_db_uuid["$db"]="$db_uuid"

        c_db_hashs["$db"]="$db_hash"
        c_db_tgts["$db"]=''
        c_db_ctime["$db"]="$ctime"

        # shellcheck disable=SC2034
        local -A tmp_db=()
        db.load "$db_file" tmp_db
        local -a record_defs=()
        transaction.db_non_meta_records tmp_db record_defs
        local record_def=''
        for record_def in "${record_defs[@]}"; do
            local -A record="$record_def"
            local tgt="${record[target]}"

            # Update tgt-related cache
            local tgt_uuid="${c_tgts_uuid["$tgt"]}"
            [[ -n "$tgt_uuid" ]] || {
                while
                    tgt_uuid="$(utils.gen_uuid)"
                    [[ -n ${c_uuid_tgts["$tgt_uuid"]} ]]
                do :; done
            }
            c_uuid_tgts["$tgt_uuid"]="$tgt"
            c_tgts_uuid["$tgt"]="$tgt_uuid"
            c_db_tgts["$db"]+="$tgt_uuid"$'\n'
            [[ "${c_tgts_db["$tgt"]}" == *"$db_uuid"$'\n'* ]] ||
                c_tgts_db["$tgt"]+="$db_uuid"$'\n'
        done
    done
}

cache.__save_dbs() {
    local __PFX='__bdm_cache'
    : >|"$BDM_CACHE_DIR/db.cache"
    local cmd=''
    for name in \
        "${__PFX}_uuid_d" "${__PFX}_d_uuid" \
        "${__PFX}_uuid_t" "${__PFX}_t_uuid" \
        "${__PFX}_db_c" "${__PFX}_db_h" \
        "${__PFX}_db_t" "${__PFX}_t_db"; do
        cmd="$(typeset -p "$name")"
        echo "declare -gA $name=${cmd#*"$name"=}" >>"$BDM_CACHE_DIR/db.cache"
    done
}

# $1: result array name
# ${@:1}: target files
cache.__prelude_db.find_installed_dbs_by_tgts() {
    # Since we don't know which dotfiles will own these target files,
    # we need a full cache update.
    cache.__load_dbs
    local -n __res_ref="$1" && shift

    __res_ref=()
    while read -r uuid; do
        [[ -z "$uuid" ]] || __res_ref+=("${c_uuid_db["$uuid"]}")
    done < <(
        # Print unique results
        for file in "$@"; do
            while [[ $file != / && $file != . ]]; do
                [[ -z "${c_tgts_db["$file"]}" ]] || printf %s "${c_tgts_db["$file"]}"
                file="$(dirname "$file")"
            done
        done | sort -u
    )

    [[ "${#__res_ref[@]}" -gt 0 ]]
}

# Filter out invalid installed dbs
# $1: result array name
# ${@:1}: db names, or 'all' to specify all installed dbs
cache.__prelude_db.filter_valid_installed_dbs() {
    cache.__load_dbs
    local -n __res_ref="$1" && shift
    __res_ref=()
    local db=''
    for db in "$@"; do
        [[ "$db" != "all" ]] || {
            __res_ref=()
            local dbb=''
            for dbb in "${!c_db_uuid[@]}"; do
                [[ "${c_db_tgts["$dbb"]}" ]] || continue
                __res_ref+=("$dbb")
            done
            return
        }
        # If no file installed, then it's not valid
        [[ "${c_db_uuid["$db"]}" && "${c_db_tgts["$db"]}" ]] || continue
        __res_ref+=("$db")
    done
}

# shellcheck disable=SC2034
cache.__prelude_wrapper_df() {
    local __PFX='__bdm_cache'

    # Load cache only once (at the first call)
    typeset -p "${__PFX}_df_loaded" &>/dev/null || {
        [[ ! -f "$BDM_CACHE_DIR/dotfiles.cache" ]] ||
            source "$BDM_CACHE_DIR/dotfiles.cache"
        declare -g "${__PFX}_df_loaded=true"
    }

    # Whether bdmrc has changed since last cache persist
    declare -g "${__PFX}_br_c=true"
    local -n c_bdmrc_changed="${__PFX}_br_c"

    # We assume that the contnet of "$BDM_RC_RESULT" doesn't change
    # during a single invocation of bdm.
    ! "$c_bdmrc_changed" || {
        typeset -p "${__PFX}_br_h" &>/dev/null || declare -g "${__PFX}_br_h=''"
        local new_hash=''
        local -n c_bdmrc_hash="${__PFX}_br_h"
        cache.hash_file "$BDM_RC_RESULT" new_hash
        [[ $new_hash != "$c_bdmrc_hash" ]] || declare -g "${__PFX}_br_c=false"
        declare -g "${__PFX}_br_h=$new_hash"

        # local cache_file="${BDM_CACHE_DIR}/dotfiles.cache"
        typeset -p "${__PFX}_df_c" &>/dev/null || declare -gA "${__PFX}_df_c=()"
        typeset -p "${__PFX}_df_h" &>/dev/null || declare -gA "${__PFX}_df_h=()"
        typeset -p "${__PFX}_df_t" &>/dev/null || declare -gA "${__PFX}_df_t=()"
        typeset -p "${__PFX}_t_df" &>/dev/null || declare -gA "${__PFX}_t_df=()"
        typeset -p "${__PFX}_df_d" &>/dev/null || declare -gA "${__PFX}_df_d=()"
        typeset -p "${__PFX}_df_v" &>/dev/null || declare -gA "${__PFX}_df_v=()"
        typeset -p "${__PFX}_df_C" &>/dev/null || declare -gA "${__PFX}_df_C=()"
    }

    # Map dotfile name to ctimes
    local -n c_df_ctime="${__PFX}_df_c"
    # Map dotfile name to hashes
    local -n c_df_hashs="${__PFX}_df_h"
    # Map dotfile name to '<tag-1>\n<tag-2>\n...'
    local -n c_df_tags="${__PFX}_df_t"
    # Map tags to '<dotfile-name-1>\n<dotfile-name-2>\n...'
    local -n c_tags_df="${__PFX}_t_df"
    # Map dotfile name to a list of base64 of
    # '([cmd]=X [check]=xxx [method]=xxx [install]=xxx)', one per line
    local -n c_df_deps="${__PFX}_df_d"
    # Map dotfile name to '<var-1>\n<var-2>\n...'
    local -n c_df_vars="${__PFX}_df_v"
    # Map dotfile name to a list of base64 of
    # '([src]=X [tgt]=X [uid]=X [gid]=X [perm]=X [bak]=X [filter]=X)'
    local -n c_df_cmds="${__PFX}_df_C"
    "$@"
}

# $1: List to add to
# $2: Dotfile name
# $3: Record to add
cache.__df_add_base64_record() {
    local -n __list_ref="$1"
    local rec=''
    rec="$(base64 -w0 < <(printf %s "$3"))"
    while read -r line; do
        [[ "$line" != "$rec" ]] || return 0
    done < <(printf %s "${__list_ref["$2"]}")
    __list_ref["$2"]+="$rec"$'\n'
}

# $1: List to get from
# $2: Dotfile name
# $3: Result (array) name
cache.__df_get_baes64_records() {
    local -n __list_ref="$1"
    local -n __res_ref="$3"
    __res_ref=()
    while read -r line; do
        __res_ref+=("$(base64 -d < <(printf %s "$line"))")
    done < <(printf %s "${__list_ref["$2"]}")
}

# $1: dotfile name
cache.__remove_df() {
    local df_name="$1"

    # Overwrite existing values
    unset "c_df_ctime[$df_name]"
    unset "c_df_hashs[$df_name]"

    # Update tags and deps
    local tags=()
    mapfile -t tags < <(printf %s "${c_df_tags["$df_name"]}")
    local tag='' list=''
    for tag in "${tags[@]}"; do
        list=$'\n'"${c_tags_df["$tag"]}"
        list="${list/$'\n'"$df_name"$'\n'/$'\n'}"
        c_tags_df["$tag"]="${list#$'\n'}"
        [[ -n "${c_tags_df["$tag"]}" ]] || unset "c_tags_df[$tag]"
    done
    unset "c_df_tags[$df_name]"
    unset "c_df_deps[$df_name]"
    unset "c_df_vars[$df_name]"
}

# $1: Path to the the dotfile's directory
# shellcheck disable=SC2064
cache.__load_df() {
    # We don't allow same dotfile name in two different repos.
    local df_dir="$1" c_name='' vars_file='' new_hash_bs='' new_hash_vars=''
    local df_name="${df_dir##*/}" bootstrap_path="$df_dir/bootstrap.sh"
    utils.canonical_pkg_name "$df_name" c_name

    cache.hash_file "$bootstrap_path" new_hash_bs
    vars_file="$BDM_RUNTIME_DIR/vars/$c_name"
    [[ -f "$vars_file" ]] || vars_file=/dev/null
    # Directly hash since the cache will always miss for vars file
    new_hash_vars="$(utils.hash_file "$vars_file")"

    local bootstrap_changed=true
    [[ "${new_hash_bs}${new_hash_vars}" != "${c_df_hashs["$df_name"]}" ]] ||
        bootstrap_changed=false

    # Dotfile is unchanged if neither bdmrc result and bootstrap is changed.
    $bootstrap_changed || return 0

    # Overwrite existing values
    cache.__remove_df "$df_name"
    c_df_ctime["$df_name"]="$(stat -Lc '%.9Z' "$bootstrap_path")"
    c_df_hashs["$df_name"]="${new_hash_bs}${new_hash_vars}"

    # Get new tags, deps and vars
    local meta_cmd=''
    bootstrap.decrypt_vars_strip_prefix "$df_name"
    trap "bootstrap.remove_decrypt_vars ${df_name@Q}; trap - RETURN" RETURN

    # shellcheck disable=SC2317
    meta_cmd="$( # {{{
        # Read the bootstrap file # shellcheck disable=SC2317
        source "$bootstrap_path" >/dev/null || exit

        # Defined after source to prevent unintentional var contamination
        declare -a tags=() deps=() vars=() install_cmds=() cmd_vars=()
        declare line=''

        # Parse tags and vars in tag commands
        cache.__read_tags() { shift && [[ -z "$*" ]] || tags+=("$@"); }
        declare -a tags_vars=()
        ! typeset -Fp dotfile.tags &>/dev/null ||
            while read -r line; do
                bootstrap.parse_tag "$df_name" "$line" cache.__read_tags || exit
                bootstrap.collect_cmd_vars "$df_name" "$line" cmd_vars || exit
                tags_vars+=("${cmd_vars[@]}")
            done <<<"$(typeset -fp dotfile.tags | tail -n +3 | head -n -1)"

        # Parse deps and vars in dep commands
        cache.__read_deps() {
            local -A dep=()
            dep[cmd]="$1" dep[check]="$2" dep[method]="$3" dep[install]="$4"
            local dep_cmd=''
            dep_cmd="$(typeset -p dep)"
            deps+=("${dep_cmd#*dep=}")
        }
        declare -a deps_vars=()
        ! typeset -Fp dotfile.deps &>/dev/null ||
            while read -r line; do
                bootstrap.parse_dep "$df_name" "$line" cache.__read_deps || exit
                bootstrap.collect_cmd_vars "$df_name" "$line" cmd_vars || exit
                deps_vars+=("${cmd_vars[@]}")
            done <<<"$(typeset -fp dotfile.deps | tail -n +3 | head -n -1)"

        # Record cmd and parse vars in install commands and template files
        cache.__read_install_cmds() {
            local -A install=(
                [cmd]="$1" [src]="$2" [tgt]="$3" [uid]="$4" [gid]="$5"
                [perm]="$6" [bak]="$7" [filter]="$8")

            # Record install command
            local install_cmd=''
            install_cmd="$(typeset -p install)"
            install_cmds+=("${install_cmd#*install=}")

            # Read template variables
            [[ "${install[cmd]}" == T ]] || return 0
            local -a tpl_vars=()
            pushd "$df_dir" &>/dev/null || exit
            local output=''
            output="$( # shellcheck source=/dev/null
                source "$BDM_RUNTIME_DIR/dvar/$c_name" &>/dev/null
                bpt.main collect-vars <"$df_dir/${install[src]}"
                __ret=$? && echo / && exit "$__ret"
            )" || {
                log.err "Error collecting vars from '$df_dir/${install[src]}'"
                exit 1
            }
            mapfile -t tpl_vars < <(printf %s "${output%/}")
            popd &>/dev/null || exit 1
            template_vars+=("${tpl_vars[@]}")
        }
        declare -a install_vars=() template_vars=()
        ! typeset -Fp dotfile.install &>/dev/null ||
            while read -r line; do
                bootstrap.parse_install "$df_name" "$line" cache.__read_install_cmds || exit
                bootstrap.collect_cmd_vars "$df_name" "$line" cmd_vars || exit
                install_vars+=("${cmd_vars[@]}")
            done <<<"$(typeset -fp dotfile.install | tail -n +3 | head -n -1)"

        # Deduplicate tags
        declare -A dedup_tags=()
        for tag in "${tags[@]}"; do dedup_tags["$tag"]=1; done
        tags=("${!dedup_tags[@]}")

        # Deduplicate vars
        declare -A dedup_vars=()
        for var in "${tags_vars[@]}" "${deps_vars[@]}" \
            "${install_vars[@]}" "${template_vars[@]}"; do
            dedup_vars["$var"]=1
        done
        vars=("${!dedup_vars[@]}")

        # Remove export attribute from tag/dep/var, then print them
        export -n tags deps vars install_cmds
        typeset -p tags deps vars install_cmds
    )" || return 1 # }}}

    local -a tags=() deps=() vars=() install_cmds=()
    eval "$meta_cmd"

    local OIFS="$IFS" IFS=$'\n'
    c_df_tags["$df_name"]="${tags[*]}"
    c_df_vars["$df_name"]="${vars[*]}"
    IFS="$OIFS"

    # shellcheck disable=SC2034
    c_df_deps["$df_name"]=''
    for dep in "${deps[@]}"; do
        cache.__df_add_base64_record c_df_deps "$df_name" "$dep"
    done

    # shellcheck disable=SC2034
    c_df_cmds["$df_name"]=''
    for cmd in "${install_cmds[@]}"; do
        cache.__df_add_base64_record c_df_cmds "$df_name" "$cmd"
    done

    # Add tags -> df map
    for tag in "${tags[@]}"; do
        [[ $'\n'${c_tags_df["$tag"]} == *$'\n'${df_name}$'\n'* ]] ||
            c_tags_df["$tag"]+="$df_name"$'\n'
    done

    cache.__save_df
}

cache.__save_df() {
    local __PFX='__bdm_cache'
    : >|"$BDM_CACHE_DIR/dotfiles.cache"
    local cmd=''
    for name in \
        "${__PFX}_df_c" "${__PFX}_df_h" \
        "${__PFX}_df_t" "${__PFX}_t_df" \
        "${__PFX}_df_d" "${__PFX}_df_v" \
        "${__PFX}_df_C"; do
        cmd="$(typeset -p "$name")"
        echo "declare -gA $name=${cmd#*"$name"=}" >>"$BDM_CACHE_DIR/dotfiles.cache"
    done
    name="${__PFX}_br_h"
    cmd="$(typeset -p "$name")"
    echo "declare -g $name=${cmd#*"$name"=}" >>"$BDM_CACHE_DIR/dotfiles.cache"
}

cache.__load_all_dfs() {
    # shellcheck disable=SC2064
    trap "$(shopt -p nullglob dotglob failglob); trap - RETURN" RETURN
    shopt -s nullglob dotglob
    shopt -u failglob

    local -a dotfiles=() repo_names=()
    utils.get_repo_names repo_names
    for repo in "${repo_names[@]}"; do
        dotfiles+=("$BDM_DOTFILE_ROOT/$repo/"*/bootstrap.sh)
    done
    local -A dotfiles_set=()
    local dotfile=''
    for dotfile in "${dotfiles[@]}"; do
        dotfile="${dotfile%/bootstrap.sh}"
        dotfile="${dotfile##*/}"
        dotfiles_set["$dotfile"]=1
    done

    # Remove deleted dotfiles cache
    for dotfile in "${!c_df_ctime[@]}"; do
        [[ "${dotfiles_set["$dotfile"]}" ]] || cache.__remove_df "$dotfile"
    done

    # Load changed dotfile cache
    for dotfile in "${dotfiles[@]}"; do
        [[ ! -f "$dotfile" ]] ||
            cache.__load_df "${dotfile%/bootstrap.sh}" || return 1
    done
}

# $1: Result array
cache.__prelude_df.get_all_dotfiles() {
    cache.__load_all_dfs
    local -n __res_ref="$1"
    __res_ref=("${!c_df_ctime[@]}")
}

# $1: Result array
# ${@:2}: Tags
cache.__prelude_df.find_dotfiles_by_tags() {
    cache.__load_all_dfs
    local -n __res_ref="$1" && shift
    local -A unique_dotfiles=()
    for tag in "$@"; do
        local -a dotfiles=()
        mapfile -t dotfiles < <(printf %s "${c_tags_df["$tag"]}")
        for dotfile in "${dotfiles[@]}"; do unique_dotfiles[$dotfile]=1; done
    done
    __res_ref=("${!unique_dotfiles[@]}")
}

# $1: Result array
# ${@:2}: list of dotfiles or tags. 'all' or 't:all' to specify all dotfiles.
cache.__prelude_df.filter_valid_dotfiles() {
    local -n __res_ref="$1" && shift
    local -a items=("$@")
    local all_df_loaded=false
    [[ $# -eq 1 && ($1 == "all" || $1 == "t:all") ]] && {
        cache.__load_all_dfs
        items=("${!c_df_ctime[@]}") all_df_loaded=true
    }

    # filter out invalid dotfiles and tags
    local -A valid_dotfiles=()
    local -a filter_tags=()
    for item in "${items[@]}"; do
        [[ ! "$item" =~ ^t: ]] || {
            filter_tags+=("${item#t:}")
            continue
        }
        ! utils.find_dotfile_dir "$item" || {
            valid_dotfiles["$item"]=1
            continue
        }
        filter_tags+=("$item")
    done

    local -a extra_dotfiles=()
    [[ "${#filter_tags[@]}" -eq 0 ]] || {
        "$all_df_loaded" || cache.__load_all_dfs
        cache.find_dotfiles_by_tags extra_dotfiles "${filter_tags[@]}"
    }
    for dotfile in "${extra_dotfiles[@]}"; do valid_dotfiles["$dotfile"]=1; done
    __res_ref=("${!valid_dotfiles[@]}")
}

# $1: Path to the dotfile directory
# $2: result string name
cache.__prelude_df.dotfile_hash() {
    cache.__load_df "$1" || return 1
    local -n __str_ref="$2"
    __str_ref="${c_df_hashs["$(basename "$1")"]}"
}

# $1: Path to the dotfile directory
# $2: result array name
cache.__prelude_df.dotfile_tags() {
    cache.__load_df "$1" || return 1
    local df_name='' && df_name="$(basename "$1")"
    local -n __res_ref="$2" && __res_ref=()
    mapfile -t __res_ref < <(printf %s "${c_df_tags["$df_name"]}")
}

# $1: Path to the dotfile directory
# $2: result array name
# Result a list, each item is a dict definition named 'dep' ready to be evaluated,
# e.g. '([cmd]=X [check]=xxx [method]=xxx [install]=xxx)'
cache.__prelude_df.dotfile_deps() {
    cache.__load_df "$1" || return 1
    local df_name='' && df_name="$(basename "$1")"
    cache.__df_get_baes64_records c_df_deps "$df_name" "$2"
}

# $1: Path to the dotfile directory
# $2: result array name
# Result a list, each item is a dict definition named 'cmd' ready to be evaluated,
# e.g. '([src]=X [tgt]=X [uid]=X [gid]=X [perm]=X [bak]=X [filter]=X)'
# All values are rendered. 'cond' is not stored since it is used and discarded/
cache.__prelude_df.dotfile_install_cmds() {
    cache.__load_df "$1" || return 1
    local df_name=''
    df_name="$(basename "$1")"
    cache.__df_get_baes64_records c_df_cmds "$df_name" "$2"
}

# $1: Path to the dotfile directory
# $2: result array name
cache.__prelude_df.dotfile_vars() {
    cache.__load_df "$1" || return 1
    local df_name=''
    df_name="$(basename "$1")"
    local -n __res_ref="$2"
    __res_ref=()
    mapfile -t __res_ref < <(printf %s "${c_df_vars["$df_name"]}" | sort)
}

cache.__wrap_functions
