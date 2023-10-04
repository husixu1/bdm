#!/bin/bash
# shellcheck disable=SC1090
# shellcheck source=utils.sh

if [[ -n $__DEFINED_CACHE_SH ]]; then return; fi
declare __DEFINED_CACHE_SH=1

# Dotfile Metadata Caches ######################################################
################################################################################

# dotfile dependency arrays
# key: dotfile name
# value: dotfile hash value
declare -A __dotfile_hashs
# dotfile dependency arrays
# key: dotfile name
# value: declare command of the tags list of this dotfile
declare -A __dotfile_tags
# dotfile dependency arrays
# key: dotfile name
# value: declare command of the dependencies list
declare -A __dotfile_deps
# dotfile options
# key: dotfile name
# value: declare command of the option dict
declare -A __dotfile_opts

# $1: function name
# ${@:1} function args
cache.__prelude_wrapper_db() {
    local __PFX='__bdm_cache'

    typeset -p "${__PFX}_uuid_d" &>/dev/null || declare -gA "${__PFX}_uuid_d=()"
    typeset -p "${__PFX}_d_uuid" &>/dev/null || declare -gA "${__PFX}_d_uuid=()"
    typeset -p "${__PFX}_uuid_t" &>/dev/null || declare -gA "${__PFX}_uuid_t=()"
    typeset -p "${__PFX}_t_uuid" &>/dev/null || declare -gA "${__PFX}_t_uuid=()"
    typeset -p "${__PFX}_db_c" &>/dev/null || declare -gA "${__PFX}_db_c=()"
    typeset -p "${__PFX}_db_h" &>/dev/null || declare -gA "${__PFX}_db_h=()"
    typeset -p "${__PFX}_db_t" &>/dev/null || declare -gA "${__PFX}_db_t=()"
    typeset -p "${__PFX}_t_db" &>/dev/null || declare -gA "${__PFX}_t_db=()"

    # map adhoc uuids to dbs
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
    # Map target files to ':<db-uuid-1>\n<db-uuid-2>\n...'
    local -n c_tgts_db="${__PFX}_t_db"
    "$@"
}

# Wrap all functions prefixed by '__prelude.' with '__prelude_wrapper'
cache.__wrap_functions() {
    local -a cmd=()
    while read -ra cmd; do
        local func_name="${cmd[2]}"
        [[ ! $func_name =~ ^cache.__prelude_db.[[:alpha:]].*$ ]] ||
            eval "cache${func_name#cache.__prelude_db}() {
                    cache.__prelude_wrapper_db $func_name \"\$@\"; }"
        [[ ! $func_name =~ ^cache.__prelude_bs.[[:alpha:]].*$ ]] ||
            eval "cache${func_name#cache.__prelude_bs}() {
                    cache.__prelude_wrapper_bootstrap $func_name \"\$@\"; }"
    done < <(declare -F)
}

# Remove db frome cache
# $1: db name (must exist in cache)
cache.__remove_db() {
    unset "c_db_ctime[$db]"
    unset "c_db_hashs[$db]"
    local db_uuid="${c_db_uuid["$db"]}"
    unset "c_db_uuid[$db]"
    unset "c_uuid_db[$db_uuid]"

    local -a tgt_uuids=()
    mapfile -t tgt_uuids <<<"${c_db_tgts["$db"]}"
    local tgt_uuid='' tgt=''
    for tgt_uuid in "${tgt_uuids[@]}"; do
        [[ -n "$tgt_uuid" ]] || continue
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
# I'm must be drunk when writing this function.
cache.__load_dbs() {
    pushd "$BDM_DB_DIR" >/dev/null || exit 1
    # shellcheck disable=SC2064
    trap "$(shopt -p nullglob dotglob failglob)
        popd >/dev/null || exit 1
        trap - RETURN" RETURN

    shopt -s nullglob dotglob
    shopt -u failglob
    local -a db_files=(*.db)
    [[ ${#db_files[@]} -gt 0 ]] || {
        # If there's no dbs, simply unset everything and return
        c_db_uuid=() c_uuid_db=() c_tgts_uuid=() c_uuid_tgts=()
        c_db_ctime=() c_db_hashs=() c_db_tgts=() c_tgts_db=()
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
        local db="${db_file%.db}"
        cache.__remove_db "$db"
    done

    # Load changed and added dbs
    local old_ctimes='' db='' new_ctimes='' db_file=''
    for db in "${!c_db_ctime[@]}"; do
        old_ctimes+="${c_db_ctime["$db"]} $db.db"$'\n'
    done
    for db_file in "${db_files[@]}"; do
        new_ctimes+="$(date -d "$(stat -c %z "$db_file")" +%s.%09N) $db_file"$'\n'
    done
    mapfile -t add_dbs < <(comm -13 \
        <(sort <<<"$old_ctimes") <(sort <<<"$new_ctimes"))
    local db_file=''
    for line in "${add_dbs[@]}"; do
        [[ -n "$line" ]] || continue
        read -r ctime db_file <<<"$line"
        local db="${db_file%.db}"

        # Test if db content changed/added. If content not changed,
        # no update other than ctime is needed
        [[ -z "${c_db_ctime[$db]}" ]] || {
            [[ ${c_db_hashs[$db]} != "$(hash_file "$db_file")" ]] || {
                c_db_ctime["$db"]="$ctime"
                continue
            }
            cache.__remove_db "$db"
        }

        # udpate everything
        local db_uuid=''
        while
            db_uuid="$(gen_uuid)"
            [[ -n ${c_uuid_db["$db_uuid"]} ]]
        do :; done
        c_uuid_db["$db_uuid"]="$db"
        c_db_uuid["$db"]="$db_uuid"

        c_db_hashs["$db"]="$(hash_file "$db_file")"
        c_db_tgts["$db"]=''
        c_db_ctime["$db"]="$ctime"

        # shellcheck disable=SC2034
        local -a tmp_db=() record_cmds=()
        db.load "$db_file" tmp_db
        transaction.db_non_meta_records tmp_db record_cmds
        local record_cmd=''
        for record_cmd in "${record_cmds[@]}"; do
            local -A record=()
            eval "$record_cmd"
            local tgt="${record[target]}"

            # Update tgt-related cache
            local tgt_uuid="${c_tgts_uuid["$tgt"]}"
            [[ -n "$tgt_uuid" ]] || {
                while
                    tgt_uuid="$(gen_uuid)"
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

# $1: result array name
# ${@:1}: target files
cache.__prelude_db.find_installed_dbs_by_tgts() {
    # Since we don't know which dotfiles will own these target files,
    # we need a full cache update.
    cache.__load_dbs

    local -n __res_ref="$1"
    shift
    local -a result=''
    for file in "$@"; do
        [[ -z "${c_tgts_db["$file"]}" ]] || result+="${c_tgts_db["$file"]}"
    done

    # Print unique results
    result="$(echo -n "$result" | sort -u)"
    __res_ref=()
    while read -r uuid; do
        [[ -z "$uuid" ]] || __res_ref+=("${c_uuid_db["$uuid"]}")
    done <<<"$result"

    [[ ${#__res_ref[@]} -gt 0 ]]
}

# Update metadata of all dotfiles packages and update both the in-memory cache
# and persistent file cache.
cache.update_cache() {
    # read in old tags file
    local cache_file="${BDM_CACHE_DIR}/dotfiles.cache"
    [[ -f "$cache_file" ]] && {
        local cmd=""
        while read -r cmd; do
            eval "${cmd/#declare /declare -g }"
        done <"$cache_file"
    }

    local -A new_hashs=()
    local -A new_tags=()
    local -A new_opts=()
    local -A new_deps=()

    # decide which dotfiles to preserve and which to update
    mapfile -t dotfiles < <(filter_valid_dotfiles "t:all")
    for dotfile in "${dotfiles[@]}"; do
        bootstrap_path="$(find_bootstrap_sh "$dotfile")" || return $?
        new_hash="$(md5sum "$bootstrap_path" | cut -d' ' -f1)"

        # if new has is equal to old hash, we need further judgement
        if [[ "$new_hash" == "$(cache.dotfile_hash "$dotfile")" ]]; then
            local -A opts=()
            eval "${__dotfile_opts["$dotfile"]}"
            for opt in "${!opts[@]}"; do
                if [[ "${opts["$opt"]}" == "${!opt}" ]]; then
                    dotfile_unchanged=false
                    break
                fi
            done

            if $dotfile_unchanged; then
                # copy old metas to new metas
                new_hashs["$dotfile"]="${__dotfile_hashs["$dotfile"]}"
                new_opts["$dotfile"]="${__dotfile_opts["$dotfile"]}"
                new_deps["$dotfile"]="${__dotfile_deps["$dotfile"]}"
                new_tags["$dotfile"]="${__dotfile_tags["$dotfile"]}"
                continue
            fi
        fi

        # get new metadatas
        local -a cmds=()
        mapfile -t cmds < <(
            # ignore any errors when parsing tags, otherwise some options
            # may cause parsing failure. Don't use set -e here.
            declare -a tags=()
            declare -a deps=()
            unset opts
            declare -a opts=()

            source "$bootstrap_path" >/dev/null 2>&1
            export -n tags
            export -n deps
            export -n opts

            declare -p tags
            declare -p deps

            # prase and print opts dict
            declare -A __opts_dict=()
            for opt in "${opts[@]}"; do
                __opts_dict["$opt"]="${!opt}"
            done
            __opts_cmd="$(declare -p __opts_dict)"
            echo "${__opts_cmd/ __opts_dict/ opts}"
        )
        if [[ "${#cmds[@]}" -eq 0 ]]; then
            log.warning "'$dotfile' can't be parsed given current config, using empty metadata instead."
            new_hashs["$dotfile"]="$new_hash"
            new_tags["$dotfile"]="declare -a tags=()"
            new_deps["$dotfile"]="declare -a deps=()"
            new_opts["$dotfile"]="declare -A opts=()"
        else
            new_hashs["$dotfile"]="$new_hash"
            new_tags["$dotfile"]="${cmds[0]}"
            new_deps["$dotfile"]="${cmds[1]}"
            new_opts["$dotfile"]="${cmds[2]}"
        fi
    done

    __dotfile_hashs=()
    __dotfile_tags=()
    __dotfile_opts=()
    __dotfile_deps=()
    for dotfile in "${!new_hashs[@]}"; do
        __dotfile_hashs["$dotfile"]="${new_hashs["$dotfile"]}"
        __dotfile_tags["$dotfile"]="${new_tags["$dotfile"]}"
        __dotfile_deps["$dotfile"]="${new_deps["$dotfile"]}"
        __dotfile_opts["$dotfile"]="${new_opts["$dotfile"]}"
    done

    {
        declare -p __dotfile_hashs
        declare -p __dotfile_tags
        declare -p __dotfile_deps
        declare -p __dotfile_opts
    } >|"$cache_file"
}

# read deps from cache
# $1: name of the dotfile
cache.dotfile_hash() {
    echo "${__dotfile_hashs["$1"]}"
}

# read deps from cache
# $1: name of the dotfile
cache.dotfile_deps() {
    declare -a deps=()
    eval "${__dotfile_deps["$1"]}"
    for dep in "${deps[@]}"; do
        echo "$dep"
    done
}

# read deps from cache
# $1: name of the dotfile
cache.dotfile_tags() {
    declare -a tags=()
    eval "${__dotfile_tags["$1"]}"
    for tag in "${tags[@]}"; do
        echo "$tag"
    done
}

# read existing opts from cache
# echo: opt_name="opt_value" ..., one per line. This can be read into an array
# and passed to the 'env'  command
cache.dotfile_opts() {
    declare -a opts=()
    eval "${__dotfile_opts["$1"]}"
    for opt in "${!opts[@]}"; do
        printf "%s=%q\n" "$opt" "${opts["$opt"]}"
    done
}

# find dotfiles trough tags
# $@: tags
cache.tags_to_dotfiles() {
    for dotfile in "${!__dotfile_hashs[@]}"; do
        local dotfile_tags=()
        mapfile -t dotfile_tags < <(cache.dotfile_tags "$dotfile")
        for tag in "$@"; do
            if [[ " ${dotfile_tags[*]} " == *" $tag "* ]]; then
                echo "$dotfile"
                break
            fi
        done
    done
}

cache.__wrap_functions
