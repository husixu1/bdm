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
    local __PFX='__BDM_CACHE'

    # Load cache only once (at the first call)
    [[ -v ${__PFX}_fs_loaded ]] || {
        [[ ! -f "$BDM_CACHE_DIR/hashes.cache" ]] ||
            source "$BDM_CACHE_DIR/hashes.cache"
        declare -g "${__PFX}_fs_loaded=true"
        # Only save files once on exit since saving takes relatively long time
        utils.trap_add "cache.save_files" EXIT

        typeset -p "${__PFX}_f_stat" &>/dev/null || declare -gA "${__PFX}_f_stat=()"
        typeset -p "${__PFX}_f_hash" &>/dev/null || declare -gA "${__PFX}_f_hash=()"
        declare -g "${__PFX}_fs_ro=false" "${__PFX}_fs_dirty=false"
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
    declare -g "${__PFX}_fs_dirty=true"
}

cache.__prelude_fs.save_files() {
    # Remove non-existing files
    local file=''
    for file in "${!c_f_stat[@]}"; do
        [[ -L "$file" || -e "$file" ]] || cache.__remove_file "$file"
    done
    # Save the cache only if changed, atomically
    local -n __fs_dirty="${__PFX}_fs_dirty"
    $__fs_dirty || return 0
    local dict='' name='' tmp="$BDM_CACHE_DIR/hashes.cache.$$"
    for name in "${__PFX}_f_stat" "${__PFX}_f_hash"; do
        utils.dict_def "$name" dict
        echo "declare -gA $name=$dict"
    done >|"$tmp" && mv -f -- "$tmp" "$BDM_CACHE_DIR/hashes.cache" &&
        __fs_dirty=false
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
    # Empty files need no stat/hashing (e.g. vars files of unconfigured dotfiles)
    [[ -s "$1" ]] || { cache.__empty_hash "$2" && return 0; }

    local -n __assume_ro="${__PFX}_fs_ro"
    __stat="${c_f_stat["$__path"]}"
    local __run=command
    [[ "$3" != sudo ]] || __run=utils.sudo
    { $__assume_ro && [[ "$__stat" ]]; } ||
        __stat="$($__run stat -Lc '%.9Z:%s' "$1")" || return 1
    [[ -v c_f_stat["$__path"] && "${c_f_stat["$__path"]}" == "$__stat" ]] || {
        c_f_stat["$__path"]="$__stat"
        c_f_hash["$__path"]="$($__run cat "$__path" | utils.hash_file -)"
        declare -g "${__PFX}_fs_dirty=true"
    }
    local -n __res_ref="$2"
    __res_ref="${c_f_hash["$__path"]}"
}

# Hash of empty content, computed once on first use
declare -g __BDM_EMPTY_HASH=''

# $1: Result string name, stores the hash of empty content
cache.__empty_hash() {
    local -n __res_ref="$1"
    [[ -n "$__BDM_EMPTY_HASH" ]] ||
        __BDM_EMPTY_HASH="$(utils.hash_file /dev/null)" || return 1
    __res_ref="$__BDM_EMPTY_HASH"
}

# Hash multiple files at once, with minimal process creation.
# $1: Result dict name, maps file path to its hash. Non-existing files are omitted.
# ${@:2}: File paths. Relative paths are resolved against $PWD, and the result
#        is keyed by absolute paths. Unreadable files and non-files are omitted.
cache.__prelude_fs.hash_files() {
    local -n __res_ref="$1" && shift
    local -a paths=() stats=() miss=() miss_stats=() md5s=()
    local path='' fstat='' hash='' i=0
    local -n __assume_ro="${__PFX}_fs_ro"
    # Only readable regular files can be batch hashed; keys are absolute
    # paths, same as cache.__prelude_fs.hash_file
    for path in "$@"; do
        [[ -f "$path" && -r "$path" ]] || continue
        [[ "${path:0:1}" == / ]] || path="$PWD/$path"
        # Empty files need no stat/hashing
        [[ -s "$path" ]] || { cache.__empty_hash hash && __res_ref["$path"]="$hash" && continue; }
        # Assumed read-only: cached hashes are up to date
        { $__assume_ro && [[ "${c_f_stat["$path"]}" && "${c_f_hash["$path"]}" ]]; } ||
            { paths+=("$path") && continue; }
        __res_ref["$path"]="${c_f_hash["$path"]}"
    done
    [[ ${#paths[@]} -gt 0 ]] || return 0

    mapfile -t stats < <(stat -Lc '%.9Z:%s' -- "${paths[@]}" 2>/dev/null)
    # Fallback to one-by-one hashing if anything went wrong
    [[ ${#stats[@]} -eq ${#paths[@]} ]] || {
        for path in "${paths[@]}"; do
            cache.__prelude_fs.hash_file "$path" hash && __res_ref["$path"]="$hash"
        done
        return 0
    }

    for ((i = 0; i < ${#paths[@]}; ++i)); do
        path="${paths[i]}" fstat="${stats[i]}"
        # Cache hit
        [[ -z "$fstat" || "${c_f_stat["$path"]}" != "$fstat" ||
            -z "${c_f_hash["$path"]}" ]] || {
            __res_ref["$path"]="${c_f_hash["$path"]}"
            continue
        }
        # Cache miss
        miss+=("$path") miss_stats+=("$fstat")
    done
    [[ ${#miss[@]} -gt 0 ]] || return 0

    # md5sum prints one line per file in order. Lines are prefixed with '\'
    # if the file name contains special characters.
    mapfile -t md5s < <(md5sum -- "${miss[@]}" 2>/dev/null)
    [[ ${#md5s[@]} -eq ${#miss[@]} ]] || return 1
    for ((i = 0; i < ${#miss[@]}; ++i)); do
        hash="${md5s[i]#\\}" && hash="${hash:0:32}"
        c_f_stat["${miss[i]}"]="${miss_stats[i]}"
        c_f_hash["${miss[i]}"]="$hash"
        __res_ref["${miss[i]}"]="$hash"
    done
    declare -g "${__PFX}_fs_dirty=true"
}

# Refresh the hashes of all readable files in the fs cache. Unreadable ones are
# forgotten from memory, so that they are hashed again only if they are used.
cache.__prelude_fs.refresh_all_files_hash() {
    local -a paths=()
    local path=''
    for path in "${!c_f_stat[@]}"; do
        [[ -e "$path" ]] || continue
        [[ -r "$path" ]] || {
            unset "c_f_stat[$path]" "c_f_hash[$path]" && continue
        }
        paths+=("$path")
    done
    cache.__prelude_fs.__refresh_files_hash command "${paths[@]}"
}

# $1: File loader ('command' or 'sudo')
# ${@:2}: Existing files to refresh
cache.__prelude_fs.__refresh_files_hash() {
    local loader="$1" && shift
    [[ "$loader" != sudo ]] || loader=utils.sudo
    local -a paths=("$@") stats=() changed=() md5s=()
    local path='' hash='' i=0
    [[ ${#paths[@]} -gt 0 ]] || return 0

    # Batch stat existing files, then batch hash changed ones
    mapfile -t stats < <($loader stat -Lc '%.9Z:%s' -- "${paths[@]}")
    [[ ${#stats[@]} -eq ${#paths[@]} ]] || return 1
    for ((i = 0; i < ${#paths[@]}; ++i)); do
        [[ "${c_f_stat["${paths[i]}"]}" != "${stats[i]}" ]] || continue
        c_f_stat["${paths[i]}"]="${stats[i]}"
        changed+=("${paths[i]}")
    done
    [[ ${#changed[@]} -gt 0 ]] || return 0
    declare -g "${__PFX}_fs_dirty=true"

    mapfile -t md5s < <($loader md5sum -- "${changed[@]}" 2>/dev/null)
    [[ ${#md5s[@]} -eq ${#changed[@]} ]] || {
        # Fallback to one-by-one hashing (e.g. some are directories)
        for path in "${changed[@]}"; do
            c_f_hash["$path"]="$($loader cat "$path" | utils.hash_file -)"
        done
        return 0
    }
    for ((i = 0; i < ${#changed[@]}; ++i)); do
        hash="${md5s[i]#\\}" && c_f_hash["${changed[i]}"]="${hash:0:32}"
    done
}

# For read-only routines, we can call cache.assume_ro at the beginning of the
# function. When we assume read-only, cache.hash_file will not call $(stat),
# which can save a lot of overhead when called repeatedly. This function should
# be combined with cache.refresh_all_files_hash to preload hashes into memory.
# At the end of the routine, we must call cache.assume_rw to unset the assumption.
cache.assume_ro() {
    local __PFX='__BDM_CACHE'
    declare -g "${__PFX}_fs_ro=true"
    declare -gA "${__PFX}_df_fresh=()"
}

# Unset the assume_ro bit
cache.assume_rw() {
    local __PFX='__BDM_CACHE'
    declare -g "${__PFX}_fs_ro=false"
    declare -gA "${__PFX}_df_fresh=()"
}

# $1: function name
# ${@:1} function args
cache.__prelude_wrapper_db() {
    local __PFX='__BDM_CACHE'

    # Load cache only once (at the first call)
    [[ -v ${__PFX}_db_loaded ]] || {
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

    # map adhoc uuids to dbs (basename without .db suffix)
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

    local tgt_uuid='' tgt=''
    while IFS='' read -r tgt_uuid; do
        [[ -n "$tgt_uuid" ]] || continue
        tgt="${c_uuid_tgts["$tgt_uuid"]}"
        c_tgts_db["$tgt"]="${c_tgts_db["$tgt"]/"$db_uuid"$'\n'/}"
        [[ -n ${c_tgts_db["$tgt"]} ]] || {
            unset "c_tgts_uuid[$tgt]"
            unset "c_uuid_tgts[$tgt_uuid]"
        }
    done <<<"${c_db_tgts["$db"]}"
    unset "c_db_tgts[$db]"
}

# Incremental update of db to match the dbs' state in the $BDM_DB_DIR.
# I must be drunk when writing this function.
cache.__load_dbs() {
    pushd "$BDM_DB_DIR" >/dev/null || exit 1
    local db_unchanged=true __shopt=''
    utils.shopt_save __shopt nullglob dotglob failglob
    # shellcheck disable=SC2064
    trap "$__shopt"'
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

    # Current ctimes of all dbs, in one batch
    local -a ctimes=() changed=()
    local -A cur_ctimes=() db_hashes=()
    local db='' db_file='' i=0
    mapfile -t ctimes < <(stat -Lc '%.9Z' -- "${db_files[@]}")
    [[ ${#ctimes[@]} -eq ${#db_files[@]} ]] || {
        log.err "Failed to stat dbs in $BDM_DB_DIR"
        return 1
    }
    for ((i = 0; i < ${#db_files[@]}; ++i)); do
        cur_ctimes["${db_files[i]%.db}"]="${ctimes[i]}"
    done

    # Delete removed dbs
    for db in "${!c_db_ctime[@]}"; do
        [[ ! -v cur_ctimes["$db"] ]] || continue
        db_unchanged=false
        cache.__remove_db "$db"
    done

    # Load changed and added dbs
    for db in "${!cur_ctimes[@]}"; do
        [[ "${c_db_ctime["$db"]}" == "${cur_ctimes["$db"]}" ]] ||
            changed+=("$PWD/$db.db")
    done
    [[ ${#changed[@]} -gt 0 ]] || return 0
    db_unchanged=false
    cache.hash_files db_hashes "${changed[@]}"
    for db_file in "${changed[@]}"; do
        db="${db_file##*/}" && db="${db%.db}"
        local ctime="${cur_ctimes["$db"]}"

        # Get db hash
        local db_hash="${db_hashes["$db_file"]}"
        [[ -n "$db_hash" ]] || cache.hash_file "$db_file" db_hash

        # Test if db content changed/added. If content not changed,
        # no update other than ctime is needed
        [[ -z "${c_db_ctime[$db]}" ]] || {
            [[ ${c_db_hashs[$db]} != "$db_hash" ]] || {
                c_db_ctime["$db"]="$ctime"
                continue
            }
            cache.__remove_db "$db"
        }

        # update everything
        local db_uuid=''
        while
            utils.gen_uuid db_uuid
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
                    utils.gen_uuid tgt_uuid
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
    local __PFX='__BDM_CACHE'
    local dict='' name='' tmp="$BDM_CACHE_DIR/db.cache.$$"
    for name in \
        "${__PFX}_uuid_d" "${__PFX}_d_uuid" \
        "${__PFX}_uuid_t" "${__PFX}_t_uuid" \
        "${__PFX}_db_c" "${__PFX}_db_h" \
        "${__PFX}_db_t" "${__PFX}_t_db"; do
        utils.dict_def "$name" dict
        echo "declare -gA $name=$dict"
    done >|"$tmp" && mv -f -- "$tmp" "$BDM_CACHE_DIR/db.cache"
}

# $1: result array name
# ${@:1}: target files
cache.__prelude_db.find_installed_dbs_by_tgts() {
    # Since we don't know which dotfiles will own these target files,
    # we need a full cache update.
    cache.__load_dbs
    local -n __res_ref="$1" && shift

    __res_ref=()
    local __uuid=''
    while read -r __uuid; do
        [[ -z "$__uuid" ]] || __res_ref+=("${c_uuid_db["$__uuid"]}")
    done < <(
        # Print unique results
        for file in "$@"; do
            while [[ $file != / && $file != . ]]; do
                [[ -z "${c_tgts_db["$file"]}" ]] || printf %s "${c_tgts_db["$file"]}"
                utils.dirname "$file" file
            done
        done | sort -u
    )

    [[ "${#__res_ref[@]}" -gt 0 ]]
}

# Filter out invalid installed dbs
# $1: result array name
# ${@:1}: db names. Phony tags (with or without 't:'): 'all' or 'old' for all
#   installed dbs, 'new' (not installed dotfiles) matches none.
cache.__prelude_db.filter_valid_installed_dbs() {
    cache.__load_dbs
    local -n __res_ref="$1" && shift
    __res_ref=()
    local db=''
    local -A __seen=()
    for db in "$@"; do
        [[ "$db" != new && "$db" != t:new ]] || continue
        [[ ! "$db" =~ ^(t:)?(all|old)$ ]] || {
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
        ! "${__seen["$db"]:-false}" || continue
        __seen["$db"]=true && __res_ref+=("$db")
    done
}

# Dotfile cache file, versioned by bdm's major version: a cache format change
# needs a major version bump, so that caches of older formats are discarded.
declare -g __BDM_DF_CACHE_NAME="dotfiles.v${BDM_VERSION%%.*}.cache"

# shellcheck disable=SC2034
cache.__prelude_wrapper_df() {
    local __PFX='__BDM_CACHE'

    # Load cache only once (at the first call)
    [[ -v ${__PFX}_df_loaded ]] || {
        [[ ! -f "$BDM_CACHE_DIR/$__BDM_DF_CACHE_NAME" ]] ||
            source "$BDM_CACHE_DIR/$__BDM_DF_CACHE_NAME"
        # Remove caches of other formats
        local __old=''
        for __old in "$BDM_CACHE_DIR"/dotfiles.cache "$BDM_CACHE_DIR"/dotfiles.v*.cache; do
            [[ "$__old" == "$BDM_CACHE_DIR/$__BDM_DF_CACHE_NAME" || ! -f "$__old" ]] ||
                rm -f -- "$__old"
        done
        declare -g "${__PFX}_df_loaded=true"
        declare -g "${__PFX}_df_dirty=false"
        # Only save once on exit since saving takes relatively long time
        utils.trap_add "cache.__save_df" EXIT

        typeset -p "${__PFX}_df_c" &>/dev/null || declare -gA "${__PFX}_df_c=()"
        typeset -p "${__PFX}_df_h" &>/dev/null || declare -gA "${__PFX}_df_h=()"
        typeset -p "${__PFX}_df_t" &>/dev/null || declare -gA "${__PFX}_df_t=()"
        typeset -p "${__PFX}_t_df" &>/dev/null || declare -gA "${__PFX}_t_df=()"
        typeset -p "${__PFX}_df_d" &>/dev/null || declare -gA "${__PFX}_df_d=()"
        typeset -p "${__PFX}_df_v" &>/dev/null || declare -gA "${__PFX}_df_v=()"
        typeset -p "${__PFX}_df_C" &>/dev/null || declare -gA "${__PFX}_df_C=()"
    }

    # Map dotfile name to the time it was cached
    local -n c_df_ctime="${__PFX}_df_c"
    # Map dotfile name to hashes
    local -n c_df_hashs="${__PFX}_df_h"
    # Map dotfile name to '<tag-1>\n<tag-2>\n...'
    local -n c_df_tags="${__PFX}_df_t"
    # Map tags to '<dotfile-name-1>\n<dotfile-name-2>\n...'
    local -n c_tags_df="${__PFX}_t_df"
    # Map dotfile name to a list of shell-quoted (${x@Q})
    # '([cmd]=X [check]=xxx [method]=xxx [install]=xxx)', one per line
    local -n c_df_deps="${__PFX}_df_d"
    # Map dotfile name to sorted '<var-1>\n<var-2>\n...'
    local -n c_df_vars="${__PFX}_df_v"
    # Map dotfile name to a list of shell-quoted (${x@Q})
    # '([src]=X [tgt]=X [uid]=X [gid]=X [perm]=X [bak]=X [filter]=X)', one per line
    local -n c_df_cmds="${__PFX}_df_C"
    # Whether the cache is modified and needs to be saved
    local -n c_df_dirty="${__PFX}_df_dirty"
    "$@"
}

# $1: List to get from
# $2: Dotfile name
# $3: Result (array) name
cache.__df_get_records() {
    local -n __list_ref="$1"
    local -n __res_ref="$3"
    # Records are generated by ${x@Q}, thus safe to eval
    eval "__res_ref=(${__list_ref["$2"]})"
}

# $1: newline-separated list
# $2: Result (array) name
cache.__split_lines() {
    local -n __res_ref="$2"
    __res_ref=()
    local __line=''
    while IFS= read -r __line; do
        [[ -z "$__line" ]] || __res_ref+=("$__line")
    done <<<"$1"
}

# $1: dotfile name
cache.__remove_df() {
    local df_name="$1"
    c_df_dirty=true

    # Overwrite existing values
    unset "c_df_ctime[$df_name]"
    unset "c_df_hashs[$df_name]"

    # Update tags and deps
    local -a tags=()
    cache.__split_lines "${c_df_tags["$df_name"]}" tags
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
    unset "c_df_cmds[$df_name]"
}

# $1: Path to the the dotfile's directory
# $2: (optional) Precomputed hash of the bootstrap.sh
# $3: (optional) Precomputed hash of the vars file
# shellcheck disable=SC2064
cache.__load_df() {
    local df_dir="${1%/}" new_hash='' meta_cmd='' created=false
    local df_name="${df_dir##*/}"
    # While files are assumed read-only, a dotfile checked once stays valid
    # (${__PFX}_df_fresh: dotfiles checked up-to-date while files are assumed
    # read-only. Cleared by cache.assume_ro / cache.assume_rw.)
    local -n __df_ro="${__PFX}_fs_ro" __df_fresh="${__PFX}_df_fresh"
    [[ ${__df_ro:-} != true ]] || ! "${__df_fresh["$df_name"]:-false}" || return 0
    cache.__df_outdated "$df_dir" "$2" "$3" new_hash || {
        [[ ${__df_ro:-} != true ]] || __df_fresh["$df_name"]=true
        return 0
    }

    bootstrap.decrypt_vars_strip_prefix "$df_name" created || return 1
    ! $created || trap "bootstrap.remove_decrypt_vars ${df_name@Q}; trap - RETURN" RETURN
    cache.__df_parse_meta_ask "$df_dir" meta_cmd || {
        cache.__remove_df "$df_name"
        return 1
    }
    cache.__df_store_meta "$df_name" "$new_hash" "$meta_cmd" || return 1
    [[ ${__df_ro:-} != true ]] || __df_fresh["$df_name"]=true
}

# Check whether a dotfile's cache is outdated.
# $1: Path to the the dotfile's directory
# $2: (optional) Precomputed hash of the bootstrap.sh
# $3: (optional) Precomputed hash of the vars file
# $4: Result string name, stores the new hash of the dotfile
# return: 0 if outdated (needs (re)loading), 1 otherwise
cache.__df_outdated() {
    local df_dir="${1%/}" c_name='' new_hash_bs="$2" new_hash_vars="$3"
    local df_name="${df_dir##*/}"
    local -n __hash_ref="$4"
    utils.canonical_pkg_name "$df_name" c_name

    [[ "$new_hash_bs" ]] || cache.hash_file "$df_dir/bootstrap.sh" new_hash_bs
    [[ "$new_hash_vars" ]] || {
        local vars_file="$BDM_RUNTIME_DIR/vars/$c_name"
        [[ -f "$vars_file" ]] || cache.__empty_hash new_hash_vars
        [[ ! -f "$vars_file" ]] || cache.hash_file "$vars_file" new_hash_vars
    }
    __hash_ref="${new_hash_bs}${new_hash_vars}"

    # Dotfile is unchanged if neither bdmrc result and bootstrap is changed.
    [[ "$__hash_ref" != "${c_df_hashs["$df_name"]}" ]]
}

# Exit status of cache.__df_parse_meta when it needs the encryption password
declare -g __BDM_NEED_PASSWD=75

# Run cache.__df_parse_meta. If it needs the encryption password, ask for it
# in the current shell (so it's asked once per run) and parse again.
# $1: Path to the the dotfile's directory
# $2: Result string name, stores the metadata
cache.__df_parse_meta_ask() {
    local -n __meta_ref="$2"
    local __ret=0 __passwd='' __iters=''
    __meta_ref="$(cache.__df_parse_meta "$1")" || __ret=$?
    [[ $__ret -eq "$__BDM_NEED_PASSWD" ]] || return "$__ret"
    utils.get_encrypt_params __passwd __iters || return 1
    __meta_ref="$(cache.__df_parse_meta "$1")"
}

# Parse a dotfile's bootstrap.sh and print the metadata (tags, deps, vars and
# install commands) as shell code to be evaluated. Always runs in a subshell.
# The dotfile's variables must already be decrypted.
# $1: Path to the the dotfile's directory
# shellcheck disable=SC2329 disable=SC2317
cache.__df_parse_meta() (
    local df_dir="${1%/}" c_name=''
    local df_name="${df_dir##*/}" bootstrap_path="$df_dir/bootstrap.sh"
    utils.canonical_pkg_name "$df_name" c_name

    # Read the bootstrap file # shellcheck disable=SC2317
    source "$bootstrap_path" >/dev/null || {
        log.err "$df_name: Failed to source '$bootstrap_path'"
        exit 1
    }

    # Defined after source to prevent unintentional var contamination
    declare -a tags=() deps=() vars=() install_cmds=()
    declare -a tag_lines=() dep_lines=() install_lines=() template_files=()
    declare line='' bodies='' body=''

    # Read all command lines
    ! declare -F dotfile.tags &>/dev/null || {
        utils.func_body dotfile.tags body
        bodies+="$body"$'\n'
        while read -r line; do tag_lines+=("$line"); done <<<"$body"
    }
    ! declare -F dotfile.deps &>/dev/null || {
        utils.func_body dotfile.deps body
        bodies+="$body"$'\n'
        while read -r line; do dep_lines+=("$line"); done <<<"$body"
    }
    ! declare -F dotfile.install &>/dev/null || {
        utils.func_body dotfile.install body
        bodies+="$body"$'\n'
        while read -r line; do install_lines+=("$line"); done <<<"$body"
    }

    # Render all commands at once to save bpt invocations
    bootstrap.prerender_cmds "$df_name" \
        "${tag_lines[@]}" "${dep_lines[@]}" "${install_lines[@]}"

    # Parse tags
    cache.__read_tags() { shift && [[ -z "$*" ]] || tags+=("$@"); }
    for line in "${tag_lines[@]}"; do
        bootstrap.parse_tag "$df_name" "$line" cache.__read_tags || exit
    done

    # Parse deps
    # shellcheck disable=SC2034
    cache.__read_deps() {
        local -A dep=()
        dep[cmd]="$1" dep[check]="$2" dep[method]="$3" dep[install]="$4"
        local dep_cmd=''
        utils.dict_def dep dep_cmd
        deps+=("$dep_cmd")
    }
    for line in "${dep_lines[@]}"; do
        bootstrap.parse_dep "$df_name" "$line" cache.__read_deps || exit
    done

    # Record install commands and template files
    cache.__read_install_cmds() {
        local -A install=(
            [cmd]="$1" [src]="$2" [tgt]="$3" [uid]="$4" [gid]="$5"
            [perm]="$6" [bak]="$7" [filter]="$8")

        # Record install command
        local install_cmd=''
        utils.dict_def install install_cmd
        install_cmds+=("$install_cmd")

        # Record template files to read variables from
        [[ "${install[cmd]}" != T ]] || template_files+=("${install[src]}")
    }
    for line in "${install_lines[@]}"; do
        bootstrap.parse_install "$df_name" "$line" cache.__read_install_cmds || exit
    done

    # Templates whose source only exists encrypted (`<src>.bdmenc`, decrypted
    # at install) are decrypted in memory to collect their vars. This may run
    # in a background job, which must not ask for the password: if it's not
    # available yet, exit with __BDM_NEED_PASSWD so that the caller asks
    # for it and parses again (see cache.__df_parse_meta_ask).
    declare -A decrypted=()
    # shellcheck disable=SC2034 # iters: decrypt_file reads them from the file
    declare file='' passwd='' iters=''
    for file in "${template_files[@]}"; do
        [[ ! -f "$df_dir/$file" && -f "$df_dir/$file.bdmenc" &&
            ! -v decrypted["$file"] ]] || continue
        [[ -n "$CONF__bdm__openssl_keyfile" || -n "$__BDM_PASSWD" ]] ||
            exit "$__BDM_NEED_PASSWD"
        [[ -n "$passwd" ]] || utils.get_encrypt_params passwd iters || exit 1
        decrypted["$file"]="$(
            utils.decrypt_file "$passwd" "$df_dir/$file.bdmenc" /dev/stdout &&
                echo /
        )" || {
            log.err "$df_name: Failed to decrypt '$df_dir/$file.bdmenc'"
            exit 1
        }
        decrypted["$file"]="${decrypted["$file"]%/}"
    done

    # Collect vars from commands and templates.
    # $1: Template file, or empty to collect from the commands
    cache.__collect_vars() {
        local -a tpl_vars=()
        [[ -n "$1" ]] || {
            bootstrap.collect_cmd_vars "$df_name" "$bodies" tpl_vars || exit
            vars+=("${tpl_vars[@]}")
            return
        }
        local tpl_file="$df_dir/$1"
        [[ ! -v decrypted["$1"] ]] || {
            bootstrap.__bpt_infile "${decrypted["$1"]}" tpl_file || exit 1
        }
        pushd "$df_dir" &>/dev/null || exit
        local output=''
        output="$( # shellcheck source=/dev/null
            source "$BDM_RUNTIME_DIR/dvar/$c_name" &>/dev/null
            bpt.main collect-vars "$tpl_file"
            __ret=$? && echo / && exit "$__ret"
        )" || {
            log.err "Error collecting vars from '$df_dir/$1'"
            [[ ! -v decrypted["$1"] ]] || log.err "(decrypted from '$df_dir/$1.bdmenc')"
            exit 1
        }
        mapfile -t tpl_vars < <(printf %s "${output%/}")
        popd &>/dev/null || exit 1
        vars+=("${tpl_vars[@]}")
    }
    # Fast path: collect all vars at once.
    declare all_found=true output='' doc="$bodies"$'\n' content='' infile=''
    for file in "${template_files[@]}"; do
        [[ -v decrypted["$file"] ]] || {
            [[ -f "$df_dir/$file" && -r "$df_dir/$file" ]] || { all_found=false && break; }
            IFS='' read -r -d '' content <"$df_dir/$file"
        }
        [[ ! -v decrypted["$file"] ]] || content="${decrypted["$file"]}"
        # Like `awk 1`: terminate the last line with a newline
        [[ -z "$content" || "$content" == *$'\n' ]] || content+=$'\n'
        doc+="$content"
    done
    # Fall back to the slow path if either check or collection fails
    # shellcheck disable=SC2015
    "$all_found" && bootstrap.__bpt_infile "$doc" infile && output="$(
        cd "$df_dir" || exit
        # shellcheck source=/dev/null
        source "$BDM_RUNTIME_DIR/dvar/$c_name" &>/dev/null
        bpt.main collect-vars "$infile" 2>/dev/null
        __ret=$? && echo / && exit "$__ret"
    )" || {
        # Slow path: collect one by one to get precise error messages
        cache.__collect_vars ''
        for file in "${template_files[@]}"; do cache.__collect_vars "$file"; done
        output=''
    }
    output="${output%/}" && output="${output%$'\n'}"
    [[ -z "$output" ]] || mapfile -t vars <<<"$output"

    # Deduplicate tags
    declare -A dedup_tags=()
    for tag in "${tags[@]}"; do dedup_tags["$tag"]=true; done
    tags=("${!dedup_tags[@]}")

    # Deduplicate and sort vars
    declare -A dedup_vars=()
    for var in "${vars[@]}"; do [[ -z "$var" ]] || dedup_vars["$var"]=true; done
    vars=()
    [[ ${#dedup_vars[@]} -eq 0 ]] ||
        mapfile -t vars < <(printf '%s\n' "${!dedup_vars[@]}" | sort)

    # Remove export attribute from tag/dep/var, then print them
    export -n tags deps vars install_cmds
    typeset -p tags deps vars install_cmds
)

# Store the parsed metadata of a dotfile into cache
# $1: Dotfile name
# $2: New hash of the dotfile
# $3: Metadata printed by cache.__df_parse_meta
# shellcheck disable=SC2034
cache.__df_store_meta() {
    local df_name="$1"
    cache.__remove_df "$df_name"

    local -a tags=() deps=() vars=() install_cmds=()
    eval "$3"

    c_df_ctime["$df_name"]="$EPOCHREALTIME"
    c_df_hashs["$df_name"]="$2"
    local OIFS="$IFS" IFS=$'\n'
    c_df_tags["$df_name"]="${tags[*]}${tags[*]:+$'\n'}"
    c_df_vars["$df_name"]="${vars[*]}${vars[*]:+$'\n'}"
    IFS="$OIFS"

    # Store deduplicated records, keeping their order
    local rec='' && local -A seen=()
    c_df_deps["$df_name"]=''
    for rec in "${deps[@]}"; do
        ! "${seen["$rec"]:-false}" || continue
        seen["$rec"]=true && c_df_deps["$df_name"]+="${rec@Q}"$'\n'
    done
    seen=() && c_df_cmds["$df_name"]=''
    for rec in "${install_cmds[@]}"; do
        ! "${seen["$rec"]:-false}" || continue
        seen["$rec"]=true && c_df_cmds["$df_name"]+="${rec@Q}"$'\n'
    done

    # Add tags -> df map
    local tag=''
    for tag in "${tags[@]}"; do
        [[ $'\n'${c_tags_df["$tag"]} == *$'\n'${df_name}$'\n'* ]] ||
            c_tags_df["$tag"]+="$df_name"$'\n'
    done

    c_df_dirty=true
}

# Save the dotfile cache if it is modified (atomically).
cache.__save_df() {
    local __PFX='__BDM_CACHE'
    local -n __dirty="${__PFX}_df_dirty"
    "${__dirty:-false}" || return 0
    local cmd='' tmp_file="$BDM_CACHE_DIR/$__BDM_DF_CACHE_NAME.$$"
    cmd="$(typeset -p \
        "${__PFX}_df_c" "${__PFX}_df_h" \
        "${__PFX}_df_t" "${__PFX}_t_df" \
        "${__PFX}_df_d" "${__PFX}_df_v" \
        "${__PFX}_df_C")" || return 1
    # Make the declarations global, since they are sourced inside a function
    cmd="${cmd//$'\n'"declare -A "/$'\n'"declare -gA "}"
    { printf '%s\n' "declare -gA ${cmd#"declare -A "}" >|"$tmp_file" &&
        mv -f -- "$tmp_file" "$BDM_CACHE_DIR/$__BDM_DF_CACHE_NAME"; } || {
        rm -f -- "$tmp_file"
        return 1
    }
    __dirty=false
}

cache.__load_all_dfs() {
    local __shopt='' && utils.shopt_save __shopt nullglob dotglob failglob
    # shellcheck disable=SC2064
    trap "$__shopt trap - RETURN" RETURN
    shopt -s nullglob dotglob
    shopt -u failglob

    local -a dotfiles=() repo_names=()
    utils.get_repo_names repo_names
    local repo=''
    for repo in "${repo_names[@]}"; do
        dotfiles+=("$BDM_DOTFILE_ROOT/$repo/"*/bootstrap.sh)
    done
    # Duplicated names (warned at startup): keep the first one, the same as
    # utils.find_dotfile_dir
    local -A dotfiles_set=()
    local -a unique_dotfiles=()
    local dotfile='' df_name=''
    for dotfile in "${dotfiles[@]}"; do
        df_name="${dotfile%/bootstrap.sh}"
        df_name="${df_name##*/}"
        ! "${dotfiles_set["$df_name"]:-false}" || continue
        dotfiles_set["$df_name"]=true
        unique_dotfiles+=("$dotfile")
    done
    dotfiles=("${unique_dotfiles[@]}")

    # Remove deleted dotfiles cache
    for dotfile in "${!c_df_ctime[@]}"; do
        "${dotfiles_set["$dotfile"]:-false}" || cache.__remove_df "$dotfile"
    done

    # Hash all bootstrap and vars files at once
    local -a files=()
    local c_name=''
    for dotfile in "${dotfiles[@]}"; do
        [[ -f "$dotfile" ]] || continue
        files+=("$dotfile")
        df_name="${dotfile%/bootstrap.sh}" && df_name="${df_name##*/}"
        utils.canonical_pkg_name "$df_name" c_name
        [[ ! -f "$BDM_RUNTIME_DIR/vars/$c_name" ]] ||
            files+=("$BDM_RUNTIME_DIR/vars/$c_name")
    done
    local -A hashes=()
    cache.hash_files hashes "${files[@]}"

    # Find outdated dotfiles
    local vars_hash='' new_hash='' empty_hash=''
    local -a outdated=() outdated_hashes=()
    cache.__empty_hash empty_hash || return 1
    for dotfile in "${dotfiles[@]}"; do
        [[ -f "$dotfile" ]] || continue
        df_name="${dotfile%/bootstrap.sh}" && df_name="${df_name##*/}"
        utils.canonical_pkg_name "$df_name" c_name
        vars_hash="$empty_hash"
        [[ ! -f "$BDM_RUNTIME_DIR/vars/$c_name" ]] ||
            vars_hash="${hashes["$BDM_RUNTIME_DIR/vars/$c_name"]}"
        cache.__df_outdated "${dotfile%/bootstrap.sh}" \
            "${hashes["$dotfile"]}" "$vars_hash" new_hash || continue
        outdated+=("${dotfile%/bootstrap.sh}") outdated_hashes+=("$new_hash")
    done
    [[ ${#outdated[@]} -gt 0 ]] || return 0
    cache.__load_dfs_parallel outdated outdated_hashes
}

# Parse multiple dotfiles in parallel, then store the results in order.
# Results (and error messages) are processed in the given order.
# Dotfiles that fail to parse are skipped with a warning.
# return: 1 if any dotfile failed to parse
# $1: Name of the array of dotfile directories
# $2: Name of the array of the dotfiles' new hashes
# shellcheck disable=SC2064
cache.__load_dfs_parallel() {
    local -n __dirs_ref="$1" __hashes_ref="$2"
    local -i i=0 running=0 max_jobs="${CONF__bdm__max_jobs:-0}"
    [[ $max_jobs -gt 0 ]] || max_jobs="$(nproc 2>/dev/null || echo 4)"

    # Decrypt variables sequentially, since it might prompt for password
    local created=false df_dir='' df_name='' tmp_dir=''
    tmp_dir="$(mktemp -d -p "$BDM_RUNTIME_DIR")" || return 1
    local return_trap="rm -rf -- ${tmp_dir@Q}"
    trap "$return_trap; trap - RETURN" RETURN
    for df_dir in "${__dirs_ref[@]}"; do
        df_name="${df_dir##*/}"
        bootstrap.decrypt_vars_strip_prefix "$df_name" created || return 1
        ! $created || {
            return_trap+="; bootstrap.remove_decrypt_vars ${df_name@Q}"
            trap "$return_trap; trap - RETURN" RETURN
        }
    done

    # Parse in parallel
    local -a pids=()
    for ((i = 0; i < ${#__dirs_ref[@]}; ++i)); do
        while [[ $running -ge $max_jobs ]]; do
            wait -n 2>/dev/null
            running=$((running - 1))
        done
        {
            cache.__df_parse_meta "${__dirs_ref[i]}" >"$tmp_dir/$i.out" 2>"$tmp_dir/$i.err"
            echo "$?" >"$tmp_dir/$i.ret"
        } &
        pids+=("$!") && running=$((running + 1))
    done
    wait "${pids[@]}" 2>/dev/null

    # Store results in order
    local ret='' err='' meta_cmd='' failed=false
    for ((i = 0; i < ${#__dirs_ref[@]}; ++i)); do
        df_name="${__dirs_ref[i]##*/}"
        ret="$(<"$tmp_dir/$i.ret")" || ret=1
        err="$(<"$tmp_dir/$i.err")" || err=''
        [[ -z "$err" ]] || printf '%s\n' "$err" >&2
        # Needs the password: ask for it here and parse again
        [[ "$ret" -ne "$__BDM_NEED_PASSWD" ]] || {
            cache.__df_parse_meta_ask "${__dirs_ref[i]}" meta_cmd &&
                printf '%s' "$meta_cmd" >|"$tmp_dir/$i.out" && ret=0
        }
        [[ "$ret" -eq 0 ]] || {
            log.wrn "$df_name: skipped, failed to parse '${__dirs_ref[i]}/bootstrap.sh'."
            cache.__remove_df "$df_name"
            failed=true && continue
        }
        cache.__df_store_meta "$df_name" "${__hashes_ref[i]}" "$(<"$tmp_dir/$i.out")"
    done
    ! "$failed"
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
    local -A __unique=()
    local -a __dotfiles=()
    local __tag='' __dotfile=''
    for __tag in "$@"; do
        cache.__split_lines "${c_tags_df["$__tag"]}" __dotfiles
        for __dotfile in "${__dotfiles[@]}"; do __unique[$__dotfile]=true; done
    done
    __res_ref=("${!__unique[@]}")
}

# $1: Result array
# ${@:2}: list of dotfiles or tags ('t:<tag>' if a dotfile has the same name).
#   Phony tags: all (all dotfiles), old (installed), and new (not installed).
cache.__prelude_df.filter_valid_dotfiles() {
    local -n __res_ref="$1" && shift

    # filter out invalid dotfiles and tags
    local -A valid_dotfiles=() phony=()
    local -a filter_tags=()
    local __item=''
    for __item in "$@"; do
        case "${__item#t:}" in
        all | old | new) phony["${__item#t:}"]=true && continue ;;
        esac
        [[ ! "$__item" =~ ^t: ]] || {
            filter_tags+=("${__item#t:}")
            continue
        }
        ! utils.find_dotfile_dir "$__item" || {
            valid_dotfiles["$__item"]=true
            continue
        }
        filter_tags+=("$__item")
    done
    [[ ${#phony[@]} -eq 0 && ${#filter_tags[@]} -eq 0 ]] || cache.__load_all_dfs

    # Phony tags, by whether the dotfiles are installed
    [[ ${#phony[@]} -eq 0 ]] || {
        local -a __installed=()
        local -A __is_old=()
        local __state=''
        [[ ! -v phony[old] && ! -v phony[new] ]] ||
            cache.filter_valid_installed_dbs __installed old
        for __item in "${__installed[@]}"; do __is_old["$__item"]=true; done
        for __item in "${!c_df_ctime[@]}"; do
            __state=new && ! "${__is_old["$__item"]:-false}" || __state=old
            "${phony[all]:-false}" || "${phony[$__state]:-false}" || continue
            valid_dotfiles["$__item"]=true
        done
    }

    local -a extra_dotfiles=()
    [[ "${#filter_tags[@]}" -eq 0 ]] ||
        cache.find_dotfiles_by_tags extra_dotfiles "${filter_tags[@]}"
    local __dotfile=''
    for __dotfile in "${extra_dotfiles[@]}"; do valid_dotfiles["$__dotfile"]=true; done
    __res_ref=("${!valid_dotfiles[@]}")
}

# Find the arguments (as given to cache.filter_valid_dotfiles) that match
# no dotfile: neither a phony tag, a dotfile name nor a tag with dotfiles.
# $1: Result array
# ${@:2}: list of dotfiles or tags
cache.__prelude_df.unmatched_args() {
    local -n __res_ref="$1" && shift
    __res_ref=()
    local __item='' __loaded=false
    for __item in "$@"; do
        [[ ! "${__item#t:}" =~ ^(all|old|new)$ ]] || continue
        [[ "$__item" == t:* ]] || ! utils.find_dotfile_dir "$__item" || continue
        "$__loaded" || { cache.__load_all_dfs && __loaded=true; }
        [[ -z "${c_tags_df["${__item#t:}"]}" ]] || continue
        __res_ref+=("$__item")
    done
}

# $1: Path to the dotfile directory
# $2: result string name
cache.__prelude_df.dotfile_hash() {
    cache.__load_df "$1" || return 1
    local -n __str_ref="$2"
    local df_dir="${1%/}"
    __str_ref="${c_df_hashs["${df_dir##*/}"]}"
}

# $1: Path to the dotfile directory
# $2: result array name
cache.__prelude_df.dotfile_tags() {
    cache.__load_df "$1" || return 1
    local df_dir="${1%/}"
    cache.__split_lines "${c_df_tags["${df_dir##*/}"]}" "$2"
}

# $1: Path to the dotfile directory
# $2: result array name
# Result a list, each item is a dict definition named 'dep' ready to be evaluated,
# e.g. '([cmd]=X [check]=xxx [method]=xxx [install]=xxx)'
cache.__prelude_df.dotfile_deps() {
    cache.__load_df "$1" || return 1
    local df_dir="${1%/}"
    cache.__df_get_records c_df_deps "${df_dir##*/}" "$2"
}

# $1: Path to the dotfile directory
# $2: result array name
# Result a list, each item is a dict definition named 'cmd' ready to be evaluated,
# e.g. '([src]=X [tgt]=X [uid]=X [gid]=X [perm]=X [bak]=X [filter]=X)'
# All values are rendered. 'cond' is not stored since it is used and discarded/
cache.__prelude_df.dotfile_install_cmds() {
    cache.__load_df "$1" || return 1
    local df_dir="${1%/}"
    cache.__df_get_records c_df_cmds "${df_dir##*/}" "$2"
}

# $1: Path to the dotfile directory
# $2: result array name (sorted)
cache.__prelude_df.dotfile_vars() {
    cache.__load_df "$1" || return 1
    local df_dir="${1%/}"
    cache.__split_lines "${c_df_vars["${df_dir##*/}"]}" "$2"
}

cache.__wrap_functions
