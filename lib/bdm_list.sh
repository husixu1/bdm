#!/bin/bash
# shellcheck source=utils.sh
# shellcheck source=cache.sh

# $1: Name of list options directory
# $2: Name of list dotfiles array
# ${@:3}: Options and dotfiles to list
bdm.__list_parse_args() {
    local -n __options_ref="$1" __dotfiles_ref="$2" && shift 2

    # list packages
    __options_ref=(
        [files]=false     # list files
        [diff]=false      # list file diffs
        [meta]=false      # list metas, such as deps, tags, etc
        [installed]=false # list only install dotfiles
        [diff_cmd]=diff   # diff command
    )

    while [[ $# -gt 0 ]]; do
        case "$1" in
        -i | --installed) __options_ref[installed]=true ;;
        -f | --files) __options_ref[files]=true ;;
        -d | --diff)
            # implies files
            __options_ref[files]=true
            __options_ref[diff]=true
            ;;
        -m | --meta)
            # implies files
            __options_ref[files]=true
            __options_ref[meta]=true
            ;;
        -dc | --diff-cmd) shift && __options_ref[diff_cmd]="$1" ;;
        -*)
            log.error "Option $1 unrecognized"
            exit 1
            ;;
        *) __dotfiles_ref+=("$1") ;;
        esac
        shift
    done
}

# $1: Dotfile directory
bdm.__list_meta() {
    local df_dir="$1"
    local -a deps=() tags=() vars=()
    local -r G=$'\033[90m' N=$'\033[0m'

    cache.dotfile_tags "$df_dir" tags
    cache.dotfile_deps "$df_dir" deps
    cache.dotfile_vars "$df_dir" vars
    [[ "${#vars[@]}" -eq 0 ]] || {
        echo "  vars:"
        echo "    ${vars[*]}"
    }
    [[ "${#tags[@]}" -eq 0 ]] || {
        echo "  tags:"
        echo "    ${tags[*]}"
    }
    [[ "${#deps[@]}" -eq 0 ]] || {
        echo "  deps:"
        local dep_def=''
        for dep_def in "${deps[@]}"; do
            local -A dep="$dep_def"
            echo -n "    ${dep[cmd]} ${dep[check]} "
            echo "${G}install=${N}${dep[install]} ${G}method=${N}${dep[method]}"
        done
    }
}

# List newly added files for dotfile specified by $1, and return a list of
# similar files among files specified by bootstrap.sh and it's corresponding
# db that records the installed files.
# $1: Dotfile directory
# $2: Install db name
# $3: Result array name, stores similar db records among bootstrap.sh and db.
# $4: Result array name, stores similar install cmds among bootstrap.sh and db.
bdm.__list_new_files() {
    local df_dir="$1" db="$2"
    local -n __similar_recs_ref="$3" __similar_cmds_ref="$4"

    # Show newly added files
    local entry=''
    local -a install_cmds=()
    cache.dotfile_install_cmds "$df_dir" install_cmds
    for entry in "${install_cmds[@]}"; do
        local -A cmd="$entry"

        # shellcheck disable=SC2317
        bdm.__list_filter_similar() {
            local -n rec="$1"
            local type_match=true
            case "${rec[type]}" in
            template) [[ ${cmd[cmd]} == T ]] ;;
            link) [[ ${cmd[cmd]} == L ]] ;;
            file) [[ ${cmd[cmd]} == C && -f "${cmd[src]}" ]] ;;
            dir) [[ ${cmd[cmd]} == C && -d "${cmd[src]}" ]] ;;
            esac || type_match=false
            $type_match && [[ "${rec[source]}" == "${cmd[src]}" &&
                "${rec[target]}" == "$(realpath -ms "${cmd[tgt]}")" ]]
        }
        local -a defs=()
        transaction.db_filter_records "$db" bdm.__list_filter_similar defs
        # Move recs from db to similar_recs
        local def=''
        for def in "${defs[@]}"; do
            __similar_recs_ref+=("$def")
            __similar_cmds_ref+=("$entry")
            local -A record="$def"
            db.remove_record "$db" "${record[id]}"
        done
        [[ "${#defs[@]}" -eq 0 ]] || continue

        local status="!?"
        echo "  [$status] ${cmd[cmd]}: ${cmd[src]}${cmd[src]:+ --> }${cmd[tgt]}"
    done
}

# $1: Name of list options directory
# $2: Simlar records array name
# $3: Simlar commands array name
# $4: Dotfile name
bdm.__list_common_files() {
    # shellcheck disable=SC2178
    local -n __options_ref="$1" __similar_recs_ref="$2" __similar_cmds_ref="$3"
    local df_name="$4"
    local -r G=$'\033[92m' Y=$'\033[93m' N=$'\033[0m'

    # Test whether diff exists
    local has_diff=false
    ! command -v diff >/dev/null 2>&1 || has_diff=true
    $has_diff || "'diff' not found, not showing file diffs"

    local -a install_cmds=()
    cache.dotfile_install_cmds "$df_dir" install_cmds
    local i=0
    for ((i = 0; i < "${#__similar_recs_ref[@]}"; ++i)); do
        local rec_def="${__similar_recs_ref[$i]}" entry="${__similar_cmds_ref[$i]}"
        local -A record="$rec_def" # Installed record
        local -A cmd="$entry"      # bootstrap.sh commands
        local status="✔✔" type=${record[type]} C="$G"
        local src="${record[source]}" tgt="${record[target]}"

        [[ -e "$src" ]] || { status="?${status:1:1}" && C="$Y"; }
        [[ -e "$tgt" ]] || { status="${status:0:1}?" && C="$Y"; }

        # Diff sources use new filter, tgt use cached old filter
        [[ ! -e "$src" ]] || {
            transaction.check_cache \
                "$df_name" "$src" "${record[src_cache]}" "${cmd[filter]}"
        } || { status="*${status:1:1}" && C="$Y"; }

        [[ ! -e "$tgt" ]] || {
            transaction.check_cache \
                "$df_name" "$tgt" "${record[tgt_cache]}" "${record[filter]}" &&
                { [[ "${record[type]}" != link ]] ||
                    transaction.link_correctly_installed "$src" "$tgt"; }
        } || { status="${status:0:1}*" && C="$Y"; }

        echo "  ${C}[$status]${N} ${cmd[cmd]}: $src${src:+ --> }$tgt"
        # Show file diff details
        { "${__options_ref[diff]}" && $has_diff; } || continue
        local diff_cmd="${__options_ref[diff_cmd]:-diff}"
        [[ ! -f "$src" || ! -f "$tgt" ]] || diff_cmd="diff -r"
        [[ "$type" == link ]] || {
            $diff_cmd "$BDM_PERSIST_DIR/$df_name/${record[src_cache]}" "$src"
            $diff_cmd "$BDM_PERSIST_DIR/$df_name/${record[tgt_cache]}" "$tgt"
        }
    done
}

# shellcheck disable=SC2064 disable=SC2178
bdm.list() {
    local -A list_options=()
    local -a dotfiles=()
    bdm.__list_parse_args list_options dotfiles "$@" || return

    local -r R=$'\033[91m' G=$'\033[92m' Y=$'\033[93m' N=$'\033[0m'

    # dotfiles to list
    local -A dotfiles_set=()
    [[ "${#dotfiles[@]}" -gt 0 ]] || dotfiles=(all)
    cache.filter_valid_dotfiles dotfiles "${dotfiles[@]}"
    for dotfile in "${dotfiles[@]}"; do dotfiles_set["$dotfile"]=1; done

    # list all entries of installed dotfiles
    trap "$(shopt -p nullglob dotglob failglob); trap - RETURN" RETURN
    shopt -s nullglob dotglob
    shopt -u failglob
    local df_name=''
    for db_file in "$BDM_DB_DIR"/*.db; do
        [[ -f "$db_file" ]] || continue
        df_name="$(basename "${db_file%.db}")"
        local -A tmp_db=()
        db.load "$db_file" tmp_db
        [[ "${#tmp_db[@]}" -gt 0 ]] || continue
        [[ -z "${dotfiles_set["$df_name"]}" ]] || unset "dotfiles_set[$df_name]"

        # Status are pairs of [src dst] installation status
        # ! - new, * - updated, ? - missing, ✔ - good, ✗ - (to be) removed

        # Check if bootstrap.sh is missing or changed, and show its status
        local record_def='' bootstrap_file='' bootstrap_sh_status='?' df_dir=''
        db.load "$db_file" tmp_db
        transaction.db_get_meta_record tmp_db record_def
        local -A record="$record_def"
        ! utils.find_bootstrap_sh "$df_name" bootstrap_file || {
            local bootstrap_sh_status="✔"
            [[ "${record[hash]}" == "$(utils.hash_file "$bootstrap_file")" ]] ||
                bootstrap_sh_status="*"
        }
        echo -e "\033[1m[$bootstrap_sh_status] $df_name\033[0m"
        "${list_options[files]}" || continue

        [[ -z "$bootstrap_file" ]] || {
            df_dir="$(dirname "$bootstrap_file")"
            # List details: deps, tags, etc
            ! "${list_options[meta]}" || bdm.__list_meta "$df_dir"
            # shellcheck disable=SC2034
            local -a similar_recs=() similar_cmds=()
            # List newly added files, and diff common files
            pushd "$df_dir" >/dev/null || return 1
            bdm.__list_new_files "$df_dir" tmp_db similar_recs similar_cmds
            bdm.__list_common_files list_options similar_recs similar_cmds "$df_name"
            popd >/dev/null || return 1
        }

        # List leftovers (to be removed)
        local -a remaining_defs=()
        transaction.db_non_meta_records tmp_db remaining_defs
        for def in "${remaining_defs[@]}"; do
            local -A record="$def"
            local status="?✗" type=${record[type]:0:1}
            # For remaining files, we still need to calculate status for target
            [[ -e "${record[target]}" ]] || status="??"
            local src="${record[src]}" tgt="${record[target]}"
            echo "  ${R}[$status]${N} ${type^^}: $src${src:+ --> }$tgt"
        done
    done

    # Show not yet installed dotfiles
    ! "${list_options[installed]}" || return 0
    for df_name in "${!dotfiles_set[@]}"; do
        local bootstrap_sh_status="!" df_dir='' bootstrap_file=''
        local -a install_cmds=()
        utils.find_bootstrap_sh "$df_name" bootstrap_file || continue
        echo -e "\033[1m[$bootstrap_sh_status] $dotfile\033[0m"
        "${list_options[files]}" || continue

        df_dir="$(dirname "$bootstrap_file")"
        cache.dotfile_install_cmds "$df_dir" install_cmds || continue

        # List details: deps, tags, etc
        ! "${list_options[meta]}" || bdm.__list_meta "$df_dir"

        # Show newly added files
        for entry in "${install_cmds[@]}"; do
            local -A cmd="$entry"
            local status="!?"
            echo "  [$status] ${cmd[cmd]}: ${cmd[src]}${cmd[src]:+ --> }${cmd[tgt]}"
        done
    done
}

# Find information about dotfiles
bdm.info() {
    local -a files=("$@")
    [[ "${#files[@]}" -gt 0 ]] || {
        log.error "No files specified."
        return 1
    }

    # For each file, find its belonging dotfile
    cache.find_installed_dbs_by_tgts dbs "${files[@]}" || {
        for file in "${files[@]}"; do
            log.info "File '$file' is not owned by any dotfile."
        done
        return 1
    }

    local all_dbs=()
    for file in "${files[@]}"; do
        local dbs=()
        cache.find_installed_dbs_by_tgts dbs "$file" || {
            log.info "File '$file' is not owned by any dotfile."
            return 1
        }
        for db in "${dbs[@]}"; do log.info "File '$file' is owned by '$db'"; done
        all_dbs+=("${dbs[@]}")
    done
}
