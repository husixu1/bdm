#!/bin/bash
# shellcheck source=utils.sh
# shellcheck source=cache.sh

# $1: Name of list options directory
# $2: Name of list dotfiles array
# ${@:3}: Options and dotfiles to list
# shellcheck disable=SC2154
bdm.__list_parse_args() {
    local -n __options_ref="$1" __dotfiles_ref="$2" && shift 2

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
        -t | --tree) __options_ref[tree]=true ;;
        -dc | --diff-cmd) shift && __options_ref[diff_cmd]="$1" ;;
        -*)
            log.err "Option $1 unrecognized"
            exit 1
            ;;
        *) __dotfiles_ref+=("$1") ;;
        esac
        shift
    done
}

# Find changed variables for installed dotfiles
# $1: dotfile name
# $2: dotfile directory
# $3: database dict name
# $4: Result dict name, will store (
#     [/count]=<changed-var-count>, only counts 'missing' and  'changed'
#     [varname_1]=(
#         [state]=...   # native, missing, changed, unchanged, new
#         [old]=...     # old value
#         [cur]=...     # current value
#     )
#     [varname_2]=(...)
#     ...
#  )
bdm.__find_changed_vars() {
    local df_name="$1" df_dir="$2" record_def='' c_name=''
    utils.canonical_pkg_name "$df_name" c_name
    local -n __res_ref="$4"
    __res_ref=(['/count']=0)

    transaction.db_get_meta_record "$3" record_def
    declare -A meta_record="$record_def"
    local vars_file="$BDM_RUNTIME_DIR/vars/$c_name"
    local vars_cache="$BDM_PERSIST_DIR/$df_name/${meta_record[vars_file_cache]}"

    # Get a list of vars currently in use
    local -a df_vars=()
    cache.dotfile_vars "$df_dir" df_vars

    # Native variables (such as $HOME, $XCHOME)
    local line=''
    while IFS='' read -r line; do
        __res_ref["${line%%:*}"]="${line#*:}"
    done < <(#
        for var in "${df_vars[@]}"; do
            [[ -v "$var" ]] || continue
            declare -A state=([state]='native' [old]='' [cur]="${!var}")
            cmd="$(typeset -p state)"
            echo "$var:${cmd#*state=}"
        done
    )

    # Required but not specified (in bdmrc) variables
    # We first assume that all variables are unchanged, and modify them later
    [[ ! -f "$vars_cache" ]] || while IFS='' read -r line; do
        __res_ref["${line%%:*}"]="${line#*:}"
        __res_ref['/count']=$((__res_ref['/count'] + 1))
    done < <(# shellcheck source=/dev/null
        source "$vars_cache" || exit
        for var in "${df_vars[@]}"; do
            declare conf_var="CONF__${c_name}__${var}"
            declare priv_var="PRIV__${c_name}__${var}"
            [[ ! -v "__res_ref[$var]" ]] || continue
            declare -A state=()
            if [[ -v "$conf_var" ]]; then
                state=([state]='missing' [old]="${!conf_var}" [cur]='')
                cmd="$(typeset -p state)"
            elif [[ -v "$priv_var" ]]; then
                state=([state]='missing' [old]="${!priv_var}" [cur]='')
                cmd="$(typeset -p state)"
            else
                state=([state]='missing' [old]='' [cur]='')
                cmd="$(typeset -p state)"
            fi
            echo "$var:${cmd#*state=}"
        done
    )

    # Required and specified, but changed/newly-added variables
    [[ ! -f "$vars_file" ]] || while IFS='' read -r line; do
        # shellcheck disable=SC2178
        local -A state="${line#*:}"
        __res_ref["${line%%:*}"]="${line#*:}"
        case "${state[state]}" in
        unchanged) __res_ref['/count']=$((__res_ref['/count'] - 1)) ;;
        changed) __res_ref['/count']=$((__res_ref['/count'] + 1)) ;;
        esac
    done < <(# shellcheck source=/dev/null
        source "$vars_file" || exit
        for var in "${df_vars[@]}"; do
            declare conf_var="CONF__${c_name}__${var}"
            declare priv_var="PRIV__${c_name}__${var}"
            declare -A state=()
            [[ -v "$conf_var" || -v "$priv_var" ]] || continue
            [[ -v "__res_ref[$var]" ]] || {
                state=([state]='new' [old]='' [cur]='')
                [[ ! -v "$conf_var" ]] || state[cur]="${!conf_var}"
                [[ ! -v "$priv_var" ]] || state[cur]="${!priv_var}"
                cmd="$(typeset -p state)"
                echo "$var:${cmd#*state=}" && continue
            }
            declare -A cache="${__res_ref[$var]}"
            [[ ! -v "$conf_var" ]] || {
                state=([state]='unchanged' [old]="${cache[old]}" [cur]="${!conf_var}")
                [[ "${!conf_var}" == "${cache[old]}" ]] || state[state]='changed'
            }
            [[ ! -v "$priv_var" ]] || {
                state=([state]='unchanged' [old]="${cache[old]}" [cur]="${!priv_var}")
                [[ "${!priv_var}" == "${cache[old]}" ]] || state[state]='changed'
            }
            cmd="$(typeset -p state)"
            echo "$var:${cmd#*state=}"
        done
    )
}

# Find new variables for yet-to-install dotfiles
# $1: dotfile directory
# $2: Result dict name, the same as __find_changed_vars
# shellcheck disable=SC2178
bdm.__find_new_vars() {
    local df_dir="${1%/}" c_name=''
    local df_name="${df_dir##*/}"
    local -n __res_ref="$2"
    __res_ref=(['/count']=0)
    utils.canonical_pkg_name "$df_name" c_name
    local vars_file="$BDM_RUNTIME_DIR/vars/$c_name"

    # Get a list of vars currently in use
    local -a df_vars=()
    cache.dotfile_vars "$df_dir" df_vars

    # Native variables (such as $HOME, $XCHOME)
    local line=''
    while IFS='' read -r line; do
        __res_ref["${line%%:*}"]="${line#*:}"
    done < <(#
        for var in "${df_vars[@]}"; do
            [[ -v "$var" ]] || continue
            declare -A state=([state]='native' [old]='' [cur]="${!var}")
            cmd="$(typeset -p state)"
            echo "$var:${cmd#*state=}"
        done
    )

    # Required and specified, but changed/newly-added variables
    [[ ! -f "$vars_file" ]] || while IFS='' read -r line; do
        # shellcheck disable=SC2178
        local -A state="${line#*:}"
        __res_ref["${line%%:*}"]="${line#*:}"
        __res_ref['/count']=$((__res_ref['/count'] + 1))
    done < <(# shellcheck source=/dev/null
        source "$vars_file" || exit
        for var in "${df_vars[@]}"; do
            declare conf_var="CONF__${c_name}__${var}"
            declare priv_var="PRIV__${c_name}__${var}"
            declare -A state=()
            [[ -v "$conf_var" || -v "$priv_var" ]] || continue
            [[ ! -v "__res_ref[$var]" ]] || continue
            state=([state]='unchanged' [old]='' [cur]='')
            [[ ! -v "$conf_var" ]] || state[cur]="${!conf_var}"
            [[ ! -v "$priv_var" ]] || state[cur]="${!priv_var}"
            state[old]="${state[cur]}" # pretend that it's unchanged
            cmd="$(typeset -p state)"
            echo "$var:${cmd#*state=}" && continue
        done
    )
}

# $1: Dotfile directory
# $2: (optional) Array name of changed vars
# shellcheck disable=SC2178
bdm.__list_meta() {
    local df_dir="$1"
    local -A __empty_changed_vars=()
    local -n __changes="${2:-__empty_changed_vars}"
    local -a deps=() tags=() vars=()
    local -r R=$'\033[91m' G=$'\033[92m' Y=$'\033[93m' N=$'\033[0m' D=$'\033[90m'

    cache.dotfile_tags "$df_dir" tags
    [[ "${#tags[@]}" -eq 0 ]] || {
        echo "  tags:"
        echo "    ${tags[*]}"
    }
    cache.dotfile_vars "$df_dir" vars
    [[ "${#vars[@]}" -eq 0 ]] || {
        echo "  vars:"
        for var in "${vars[@]}"; do
            local C='' was=false
            local -A state=()
            [[ ! -v __changes["$var"] ]] || local -A state="${__changes["$var"]}"
            [[ "${state[cur]}" == "${state[old]}" ]] || was=true
            case "${state[state]}" in
            native) C="$D" && was=false ;;
            missing) C="$R" && state[cur]='** Missing **' ;;
            changed) C="$Y" ;;
            new) C="$G" && was=false ;;
            esac
            [[ "${#state[cur]}" -le 26 ]] || state[cur]="${state[cur]:0:13}...${state[cur]:(-13)}"
            [[ "${#state[old]}" -le 26 ]] || state[old]="${state[old]:0:13}...${state[old]:(-13)}"
            echo "    ${C}${var}: ${state[cur]}${N}"
            var="${var//?/ }"
            ! $was || echo " ${D}${var}was: ${state[old]}${N}"
        done
    }
    cache.dotfile_deps "$df_dir" deps
    [[ "${#deps[@]}" -eq 0 ]] || {
        echo "  deps:"
        local dep_def=''
        for dep_def in "${deps[@]}"; do
            local -A dep="$dep_def"
            echo -n "    ${dep[cmd]} ${dep[check]} "
            [[ -z "${dep[install]}" ]] || echo -n "${D}install=${N}${dep[install]} "
            [[ -z "${dep[method]}" ]] || echo -n "${D}method=${N}${dep[method]}"
            echo
        done
    }
}

# List dependency tree
# $1: Dotfile name
bdm.__list_deps() {
    local name="$1"
    local -r G=$'\033[90m' Y=$'\033[93m' N=$'\033[0m'
    echo "  tree:"

    bdm.__print_deps() {
        local name="$1" pfx="$2" dep='' lpfx='' i=0
        local -n __unique_set_ref="$3"
        [[ "${pfx:(-2)}" != "│ " ]] || lpfx="${pfx:0:(-2)}├ "
        [[ "${pfx:(-2)}" != "  " ]] || lpfx="${pfx:0:(-2)}└ "
        printf '%s' "${G}${lpfx}${N}${name}"
        [[ -z ${__unique_set_ref[$name]} ]] || {
            printf "%s\n" " ${Y}(dependency loop detected)${N}"
            return
        }
        printf '\n'
        __unique_set_ref["$name"]=1

        local -a depends=()
        deps.extract_dotfile_depends "$name" depends || return
        for ((i = 0; i < "${#depends[@]}"; ++i)); do
            dep="${depends[$i]}"
            [[ $i -ge $((${#depends[@]} - 1)) ]] || pfx+="│ "
            [[ $i -ne $((${#depends[@]} - 1)) ]] || pfx+="  "
            bdm.__print_deps "$dep" "$pfx" "$3"
            pfx="${pfx:0:(-2)}"
        done
        unset "__unique_set_ref[$name]"
    }

    local name=''
    for name in "$@"; do
        # shellcheck disable=SC2034
        local -A unique_set=()
        bdm.__print_deps "$name" '' unique_set
    done | nl -w 9 -s '    ' | cut -c10-
    unset -f bdm.__print_deps
}

# List newly added files for dotfile specified by $1, and return a list of
# similar files among files specified by bootstrap.sh and it's corresponding
# db that records the installed files.
# $1: Dotfile directory
# $2: Install db name
# $3: Result array name, stores new files to print to stdout
# $4: Result array name, stores similar db records among bootstrap.sh and db.
# $5: Result array name, stores similar install cmds among bootstrap.sh and db.
# shellcheck disable=SC2178
bdm.__check_new_files() {
    local df_dir="$1" db="$2"
    local -n __res_ref="$3" __similar_recs_ref="$4" __similar_cmds_ref="$5"
    local -r G=$'\033[92m' Y=$'\033[93m' N=$'\033[0m' RS=$'\x1e'
    __res_ref=()

    local -a install_cmds=() srcs=() tgts=() rel_srcs=() abs_tgts=()
    local entry='' i=0
    cache.dotfile_install_cmds "$df_dir" install_cmds
    [[ ${#install_cmds[@]} -gt 0 ]] || return 0
    for entry in "${install_cmds[@]}"; do
        local -A cmd="$entry"
        srcs+=("${cmd[src]}") tgts+=("${cmd[tgt]}")
    done

    # Resolve paths in batch, the same way as transaction.install_*
    mapfile -t rel_srcs < <(realpath -ms --relative-base=. -- "${srcs[@]}")
    mapfile -t abs_tgts < <(realpath -ms -- "${tgts[@]}")
    # Fallback to one-by-one resolving (e.g. paths containing newlines)
    [[ ${#rel_srcs[@]} -eq ${#srcs[@]} && ${#abs_tgts[@]} -eq ${#tgts[@]} ]] || {
        rel_srcs=() abs_tgts=()
        for ((i = 0; i < ${#srcs[@]}; ++i)); do
            rel_srcs+=("$(realpath -ms --relative-base=. -- "${srcs[i]}")")
            abs_tgts+=("$(realpath -ms -- "${tgts[i]}")")
        done
    }

    # Index installed records by '<source>\x1e<target>' (in record id order)
    local -a rec_defs=()
    local -A rec_index=()
    local j=0
    transaction.db_non_meta_records "$db" rec_defs
    for ((j = 0; j < ${#rec_defs[@]}; ++j)); do
        local -A record="${rec_defs[j]}"
        rec_index["${record[source]}$RS${record[target]}"]+="$j "
    done

    local key='' remaining='' found=false
    for ((i = 0; i < ${#install_cmds[@]}; ++i)); do
        entry="${install_cmds[i]}"
        local -A cmd="$entry"
        key="${rel_srcs[i]}$RS${abs_tgts[i]}"
        remaining='' found=false

        # Move similar records from db to similar_recs
        for j in ${rec_index["$key"]}; do
            local -A record="${rec_defs[j]}"
            case "${record[type]}" in
            template) [[ ${cmd[cmd]} == T ]] ;;
            link) [[ ${cmd[cmd]} == L ]] ;;
            file) [[ ${cmd[cmd]} == C && -f "${cmd[src]}" ]] ;;
            dir) [[ ${cmd[cmd]} == C && -d "${cmd[src]}" ]] ;;
            *) ;; # Unknown types are not filtered (same as before)
            esac || { remaining+="$j " && continue; }
            found=true
            __similar_recs_ref+=("${rec_defs[j]}")
            __similar_cmds_ref+=("$entry")
            db.remove_record "$db" "${record[id]}"
        done
        rec_index["$key"]="$remaining"
        "$found" && continue

        __res_ref+=("  ${G}[!?]${N} ${cmd[cmd]}: ${cmd[src]}${cmd[src]:+ --> }${cmd[tgt]}")
    done
}

# $1: Dotfile name
# $2: Simlar records array name
# $3: Simlar commands array name
# $4: Result array name, stores a list of
#   ([state]="..." # Common files to print to stdout
#    [attr_changed]=<true|false> # Metadata (owner, permission, etc) changed
#    [src_changed]=<true|false> [src]=... [src_cache]=...
#    [tgt_changed]=<true|false> [tgt]=... [tgt_cache]=...)
# shellcheck disable=SC2178
bdm.__check_common_files() {
    # shellcheck disable=SC2178
    local df_name="$1"
    local -n __similar_recs_ref="$2" __similar_cmds_ref="$3"
    local -n __res_ref="$4"
    local -r G=$'\033[92m' Y=$'\033[93m' N=$'\033[0m' D=$'\033[90m'
    __res_ref=()

    local i=0
    for ((i = 0; i < "${#__similar_recs_ref[@]}"; ++i)); do
        local rec_def="${__similar_recs_ref[$i]}" entry="${__similar_cmds_ref[$i]}"
        local -A record="$rec_def" # Installed record
        local -A cmd="$entry"      # bootstrap.sh commands
        local status="✔✔" type=${record[type]} C="$G"
        local src="${record[source]}" tgt="${record[target]}"

        [[ -e "$src" ]] || { status="?${status:1:1}" && C="$Y"; }
        [[ -e "$tgt" ]] || { status="${status:0:1}?" && C="$Y"; }

        # Always use the newest filter to check cache
        local -A state=(
            [state]='' [attr_changed]=false [filter]="${cmd[filter]:-cat}"
            [src]="$src" [src_changed]=false [src_cache]="${record[src_cache]}"
            [tgt]="$tgt" [tgt_changed]=false [tgt_cache]="${record[tgt_cache]}"
            [type]="${record[type]}"
        )

        [[ ! -e "$src" ]] || {
            transaction.check_cache \
                "$df_name" "$src" "${record[src_cache]}" "${cmd[filter]}"
        } || { status="*${status:1:1}" && C="$Y" && state[src_changed]=true; }
        [[ ! -e "$tgt" ]] || {
            transaction.check_cache \
                "$df_name" "$tgt" "${record[tgt_cache]}" "${cmd[filter]}" &&
                { [[ "${record[type]}" != link ]] ||
                    transaction.link_correctly_installed "$src" "$tgt"; }
        } || { status="${status:0:1}*" && C="$Y" && state[tgt_changed]=true; }

        # If both changed, check whether they are still correctly installed
        ! { ${state[src_changed]} && ${state[tgt_changed]}; } || {
            ! { transaction.link_correctly_installed "$src" "$tgt" ||
                transaction.copy_correctly_installed "$src" "$tgt" "${cmd[filter]}"; } ||
                status="✔✔"
        }

        # Check metadatas (permission, owner, group, etc)
        local uid='' gid='' perm='' cperm='' cuid='' cgid=''
        utils.resolve_uid "${cmd[uid]}" cuid || cuid="${cmd[uid]}"
        utils.resolve_gid "${cmd[gid]}" cgid || cgid="${cmd[gid]}"
        [[ ! -e "$tgt" ]] || {
            transaction.check_ownership "$tgt" "$cuid" "$cgid" || {
                local owner='' &&
                    owner="$(stat -c %u:%g "$tgt")" &&
                    uid="${owner%:*}" gid="${owner#*:}" && C="$Y"
            }
            [[ ! -f "$tgt" ]] || cperm="${cmd[perm]:-${CONF__bdm__file_copy_default_perm:-644}}"
            [[ ! -d "$tgt" ]] || cperm="${cmd[perm]:-${CONF__bdm__dir_copy_default_perm:-755}}"
            transaction.check_permission "$tgt" "$cperm" ||
                { perm=$(stat -c %a "$tgt") && C="$Y"; }
        }
        state[state]="  ${C}[$status]${N} ${cmd[cmd]}: $src${src:+ --> }$tgt"
        [[ -z "$uid" && -z "$gid" && -z "$perm" ]] || {
            state[attr_changed]=true
            state[state]+=$'\n'"    "
            state[state]+="${Y}ATTR:${N}"
            state[state]+="${uid:+" ${D}uid=${N}$uid"}"
            state[state]+="${gid:+" ${D}gid=${N}$gid"}"
            state[state]+="${perm:+" ${D}perm=${N}$perm"}"
            state[state]+=", should be:"
            state[state]+="${uid:+" ${D}uid=${N}$cuid"}"
            state[state]+="${gid:+" ${D}gid=${N}$cgid"}"
            state[state]+="${perm:+" ${D}perm=${N}$cperm"}"
        }

        local state_cmd=''
        state_cmd="$(typeset -p state)"
        __res_ref+=("${state_cmd#*state=}")
    done
}

# $1: List options array name
# $2: Common files array name
# shellcheck disable=SC2178
bdm.__list_common_files() {
    local -n __options_ref="$1" __common_files_ref="$2"

    # Test whether diff exists
    local has_diff=false
    ! command -v diff >/dev/null 2>&1 || has_diff=true
    $has_diff || log.wrn "'diff' not found, not showing file diffs"

    bdm.__show_diff() {
        local diff_cmd="$1" left="$BDM_PERSIST_DIR/$df_name/$2" right="$3"
        local filter="$4" loader="cat"
        [[ ! -f "$left" || ! -f "$right" ]] || {
            [[ -r "$right" ]] || loader="sudo cat"
            $diff_cmd <(eval "$filter" <"$left") \
                <(eval "$filter" < <($loader "$right"))
        }
        [[ -f "$left" && -f "$right" ]] || {
            [[ $diff_cmd != diff ]] || diff_cmd="diff -qr"
            $diff_cmd "$left" "$right"
        }
    }

    local entry=''
    for entry in "${__common_files_ref[@]}"; do
        local -A state="$entry"
        echo "${state[state]}"

        # Show file diff details
        { "${__options_ref[diff]}" && $has_diff; } || continue
        local diff_cmd="${__options_ref[diff_cmd]:-diff}"

        local src="${state[src]}" tgt="${state[tgt]}"
        local src_changed="${state[src_changed]}" tgt_changed="${state[tgt_changed]}"
        local src_cache="${state[src_cache]}" tgt_cache="${state[tgt_cache]}"

        # Show source diff
        ! "$src_changed" || {
            echo "${Y}Diff (cached vs new) src:${N} $src"
            bdm.__show_diff "$diff_cmd" "$src_cache" "$src" "${state[filter]:-cat}"
        }
        # For linked target, only show src changes
        [[ "${state[type]}" != link ]] || continue
        ! "$tgt_changed" || {
            echo "${Y}Diff (cached vs new) tgt:${N} $tgt"
            bdm.__show_diff "$diff_cmd" "$tgt_cache" "$tgt" "${state[filter]:-cat}"
        }
    done
}

# Hash all files that listing a dotfile may compare in one batch, so the later
# per-file checks hit the fs cache instead of forking stat/md5sum per file.
# $1: Dotfile name
# $2: Dotfile dir (may be empty)
# $3: Name of the loaded db dict
# shellcheck disable=SC2034 disable=SC2064
bdm.__list_prehash() {
    local df_name="$1" df_dir="$2" def=''
    local -n __prehash_db="$3"
    local -a paths=()
    local -A hashes=()
    local __shopt='' && utils.shopt_save __shopt globstar nullglob dotglob
    trap "$__shopt trap - RETURN" RETURN
    shopt -s globstar nullglob dotglob

    paths=("$BDM_DB_DIR/$df_name.db" "$BDM_PERSIST_DIR/$df_name"/**)
    [[ -z "$df_dir" ]] || paths+=("$df_dir"/**)
    # Order does not matter here, so skip sorting (forks) the records
    for def in "${__prehash_db[@]}"; do
        local -A record="$def"
        [[ "${record[id]}" != meta ]] || continue
        paths+=("${record[target]}")
        [[ ! -d "${record[target]}" ]] || paths+=("${record[target]}"/**)
    done
    cache.hash_files hashes "${paths[@]}"
}

# For package, status shows [bootstrap_status package_status]
# For files, status shows [src_status tgt_status]
# Status icons: ! - new, * - updated, ? - missing, ✔ - good, ✗ - (to be) removed
# shellcheck disable=SC2064 disable=SC2178
bdm.list() {
    local -A list_options=(
        [files]=false     # list files
        [diff]=false      # list file diffs
        [meta]=false      # list metas, such as deps, tags, etc
        [tree]=false      # list deps tree
        [installed]=false # list only install dotfiles
        [diff_cmd]='diff' # diff command
    )

    local -a dotfiles=() dbs=()
    local -r R=$'\033[91m' G=$'\033[92m' Y=$'\033[93m' N=$'\033[0m'
    bdm.__list_parse_args list_options dotfiles "$@" || return

    # preload caches
    cache.refresh_all_files_hash sudo
    cache.assume_ro
    local __shopt='' && utils.shopt_save __shopt nullglob dotglob failglob
    trap "cache.assume_rw; $__shopt trap - RETURN" RETURN

    # dotfiles to list
    [[ "${#dotfiles[@]}" -gt 0 ]] || dotfiles=(all)
    dbs=("${dotfiles[@]}")

    # Filter out invalid dotfiles
    local -A dotfiles_set=()
    cache.filter_valid_dotfiles dotfiles "${dotfiles[@]}"
    cache.filter_valid_installed_dbs dbs "${dbs[@]}"
    for dotfile in "${dotfiles[@]}"; do dotfiles_set["$dotfile"]=1; done
    for dotfile in "${dbs[@]}"; do dotfiles_set["$dotfile"]=1; done

    # list all entries of installed dotfiles
    shopt -s nullglob dotglob
    shopt -u failglob
    local df_name=''
    for db_file in "$BDM_DB_DIR"/*.db; do
        [[ -f "$db_file" ]] || continue
        df_name="${db_file%.db}" && df_name="${df_name##*/}"
        local -A tmp_db=()
        db.load "$db_file" tmp_db
        [[ "${#tmp_db[@]}" -gt 0 ]] || continue
        [[ "${dotfiles_set["$df_name"]}" ]] || continue
        unset "dotfiles_set[$df_name]"

        # Check if bootstrap.sh is missing or changed, and show its status
        local record_def='' bootstrap_file='' bootstrap_sh_status='?' df_dir=''
        transaction.db_get_meta_record tmp_db record_def
        local -A record="$record_def"
        utils.find_bootstrap_sh "$df_name" bootstrap_file || bootstrap_file=''
        bdm.__list_prehash "$df_name" "${bootstrap_file%/*}" tmp_db
        [[ -z "$bootstrap_file" ]] || {
            local bootstrap_sh_status="✔" bootstrap_hash=''
            cache.hash_file "$bootstrap_file" bootstrap_hash
            [[ "${record[hash]}" == "$bootstrap_hash" ]] || bootstrap_sh_status="*"
        }

        # shellcheck disable=SC2034
        # Find new files and common files
        local -a new_files=() comm_states=()
        local -A changed_vars=()
        [[ -z "$bootstrap_file" ]] || {
            df_dir="${bootstrap_file%/*}"
            # shellcheck disable=SC2034
            local -a similar_recs=() similar_cmds=()
            # List newly added files, and diff common files
            pushd "$df_dir" >/dev/null || return 1
            bdm.__check_new_files "$df_dir" tmp_db new_files similar_recs similar_cmds
            bdm.__check_common_files "$df_name" similar_recs similar_cmds comm_states
            popd >/dev/null || return 1
            # Also check for vars files changes
            bdm.__find_changed_vars "$df_name" "$df_dir" tmp_db changed_vars
        }

        # Find leftovers (to be removed)
        local -a remaining_defs=() del_files=()
        transaction.db_non_meta_records tmp_db remaining_defs
        for def in "${remaining_defs[@]}"; do
            local -A record="$def"
            local status="?✗" type=${record[type]:0:1}
            # For remaining files, we still need to calculate status for target
            [[ -e "${record[target]}" ]] || status="??"
            local src="${record[source]}" tgt="${record[target]}"
            del_files+=("  ${R}[$status]${N} ${type^^}: $src${src:+ --> }$tgt")
        done

        # Show dotfile status
        local pkg_status="✔" C="$G"
        local -A changes=()
        [[ "$bootstrap_sh_status" == "✔" ]] || C="$Y"
        [[ "${#new_files[@]}" -eq 0 ]] || { pkg_status="!" && C="$Y"; }
        local entry=''
        for entry in "${comm_states[@]}"; do
            local -A state="$entry"
            ! "${state[attr_changed]}" || { C="$Y" && changes['attr']=1; }
            { ! "${state[src_changed]}" && ! "${state[tgt_changed]}"; } ||
                { pkg_status="*" && C="$Y" && break; }
        done
        [[ "${changed_vars['/count']}" -eq 0 ]] || { C="$Y" && changes['vars']=1; }
        [[ "${#del_files[@]}" -eq 0 || $pkg_status != "✔" ]] || pkg_status="✗"
        echo -ne "\033[1m${C}[${bootstrap_sh_status}${pkg_status}]${N} "
        echo -e "$df_name ${C}${changes[*]:+(}${!changes[*]}${changes[*]:+)}${N}\033[0m"

        # Show file status
        local entry=''
        [[ -z "$bootstrap_file" ]] || {
            # List details: deps, tags, etc
            ! "${list_options[meta]}" || bdm.__list_meta "$df_dir" changed_vars
            ! "${list_options[tree]}" || bdm.__list_deps "$df_name"
            ! "${list_options[files]}" || {
                for entry in "${new_files[@]}"; do echo "$entry"; done
                pushd "$df_dir" >/dev/null || return 1
                bdm.__list_common_files list_options comm_states
                popd >/dev/null || return 1
            }
        }
        "${list_options[files]}" || continue
        for entry in "${del_files[@]}"; do echo "$entry"; done
    done

    # Show not yet installed dotfiles
    ! "${list_options[installed]}" || return 0
    for df_name in "${!dotfiles_set[@]}"; do
        local bootstrap_sh_status="!!" df_dir='' bootstrap_file=''
        local -a install_cmds=()
        utils.find_bootstrap_sh "$df_name" bootstrap_file || continue
        echo -e "\033[1m[$bootstrap_sh_status] $df_name${N}"

        df_dir="${bootstrap_file%/*}"

        # List details: deps, tags, etc
        local -A changed_vars=()
        bdm.__find_new_vars "$df_dir" changed_vars
        ! "${list_options[meta]}" || bdm.__list_meta "$df_dir" changed_vars
        ! "${list_options[tree]}" || bdm.__list_deps "$df_name"

        # Show newly added files
        "${list_options[files]}" || continue
        cache.dotfile_install_cmds "$df_dir" install_cmds || continue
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
        log.err "No files specified."
        return 1
    }

    # Convert to absolute path
    local i=''
    for i in "${!files[@]}"; do
        files["$i"]="$(realpath -ms "${files["$i"]}")"
    done

    # For each file, find its belonging dotfile
    cache.find_installed_dbs_by_tgts dbs "${files[@]}" || {
        for file in "${files[@]}"; do
            log.inf "File '$file' is not owned by any dotfile."
        done
        return 1
    }

    local all_dbs=()
    for file in "${files[@]}"; do
        local dbs=()
        cache.find_installed_dbs_by_tgts dbs "$file" || {
            log.inf "File '$file' is not owned by any dotfile."
            return 1
        }
        for db in "${dbs[@]}"; do log.inf "File '$file' is owned by '$db'"; done
        all_dbs+=("${dbs[@]}")
    done
}
