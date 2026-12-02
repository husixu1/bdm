#!/bin/bash
# shellcheck source=utils.sh
# shellcheck source=cache.sh

# $1: file to edit
bdm.__edit_file() {
    { [[ $EDITOR ]] && command -v "$EDITOR" >/dev/null 2>&1; } || {
        log.inf "\$EDITOR not avaialble, please edit $1 manually"
        return 0
    }
    ($EDITOR "$1")
}

# $1: directory to edit
bdm.__edit_dir() {
    pushd "$1" >/dev/null || return
    log.inf "This is a directory, use popd to return after editing"
}

# $1: Name of new options directory
# ${@:2}: new options
# shellcheck disable=SC2154
bdm.__new_parse_args() {
    local -n __options_ref="$1" && shift

    while [[ $# -gt 0 ]]; do
        case "$1" in
        '-s' | '--short') __options_ref[template]='bootstrap_short' ;;
        '-n' | '--name') shift && __options_ref[name]="$1" ;;
        '-r' | '--repo' | '--repo-name') shift && __options_ref[repo_name]="$1" ;;
        *)
            [[ -z "${__options_ref[name]}" ]] || {
                log.err "Name '${__options_ref[name]}' already specified."
                exit 1
            }
            __options_ref[name]="$1"
            ;;
        esac
        shift
    done
}

# Create a new dotfile package
# $1: package name
# ${@:2}: new options
bdm.new() {
    local -A new_options=(
        [name]=''
        [repo_name]=''
        [template]='bootstrap' # Use short template
    )
    bdm.__new_parse_args new_options "$@"
    local df_name="${new_options[name]}"

    [[ "$df_name" ]] || {
        log.err "Please specify the dotfile name."
        return 1
    }

    local old_dir=''
    ! utils.find_dotfile_dir "$df_name" old_dir || {
        log.err "$df_name already exists ($old_dir)"
        return 1
    }

    # Get all valid repo names
    local -a repo_names=()
    utils.get_repo_names repo_names

    log.inf "Creating package '$df_name'"
    [[ ${#repo_names[@]} -gt 0 ]] || {
        log.err "No dotfile directory found. Please create one manually."
        return 1
    }

    local repo_name='' ROOT="$BDM_DOTFILE_ROOT"

    # if target dir specified, check if it is valid
    [[ -z "${new_options[repo_name]}" ]] || {
        # test if the specified dir is one of the configured dirs ...
        for repo_name in "${repo_names[@]}" ''; do
            [[ ! "$ROOT/$repo_name" -ef "$ROOT/${new_options[repo_name]}" ]] || break
        done

        # ... if not, report error and exit
        [[ -n "$repo_name" ]] || {
            log.err "'${new_options[repo_name]}' invalid. Please use one of the following:"
            local dir=''
            for dir in "${repo_names[@]}"; do log.err "  - $dir"; done
            return 1
        }
    }

    # Try to auto select a repo
    [[ "$repo_name" ]] ||
        for repo_name in "${repo_names[@]}" ''; do
            [[ ! -d "$BDM_DOTFILE_ROOT/$repo_name/$df_name" ]] || break
        done

    # If target dir not specified, ask interactively
    [[ "$repo_name" ]] || {
        log.inf "Select one of the following directories to put the new dotfile package:"
        local i=''
        for i in $(seq "${#repo_names[@]}"); do
            echo "$i: ${repo_names[$((i - 1))]}"
        done
        local ans=1
        while true; do
            echo -n "Please specify a number [1-${#repo_names[@]}], (default 1, 'q' to quit): "
            read -r ans
            [[ $ans ]] || break
            [[ $ans != 'q' ]] || return 0
            [[ ! $ans =~ ^[0-9]+$ || $ans -lt 1 || -z ${repo_names["$((ans - 1))"]} ]] || {
                repo_name=${repo_names["$((ans - 1))"]}
                break
            }
            log.wrn "Please specify a valid number."
        done
    }

    repo_name="${repo_name:-"${repo_names[0]}"}"
    { mkdir -p "$ROOT/$repo_name/$df_name" &&
        cp "$BDM_LIBDIR/templates/${new_options[template]}" \
            "$ROOT/$repo_name/$df_name/bootstrap.sh"; } || {
        log.err "Failed to create '$ROOT/$repo_name/$df_name/bootstrap.sh'."
        return 1
    }

    bdm.__edit_file "$ROOT/$repo_name/$df_name/bootstrap.sh"
}

# $1: Name of the collect options dict
# $2: Name of the result array of arguments (dotfiles, tags or files)
# ${@:3}: collect options and arguments
# shellcheck disable=SC2178
bdm.__collect_parse_args() {
    local -n __options_ref="$1" __args_ref="$2" && shift 2
    __options_ref=([add]=false [name]='' [yes]=false)

    while [[ $# -gt 0 ]]; do
        case "$1" in
        -a | --add) __options_ref[add]=true ;;
        -n | --name) shift && __options_ref[name]="$1" ;;
        -y | --yes) __options_ref[yes]=true ;;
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

    local tmp_file='' lineno=0
    tmp_file="$(mktemp)" || {
        log.err "Failed to create a temporary file."
        return 1
    }
    # shellcheck disable=SC2064
    trap "rm -f ${tmp_file@Q}; trap - RETURN" RETURN

    # Keep whitespaces and the last line without trailing newline
    local found_install=false line=''
    while IFS= read -r line || [[ -n "$line" ]]; do
        ((++lineno))
        [[ ! "$line" =~ ^[[:space:]]*dotfile\.install[[:space:]]*\( ]] ||
            { found_install=true && break; }
        printf '%s\n' "$line" >>"$tmp_file"
    done <"$df_dir/bootstrap.sh"
    # If dotfile.install is not found, append to the end
    local start_lineno=$lineno
    $found_install || start_lineno=$((lineno + 1))

    local file='' src_name='' file_path=''
    for file in "$@"; do
        [[ -e "$file" ]] || { log.err "'$file' does not exist." && return 1; }
        src_name="${file%/}" && src_name="${src_name##*/}"
        [[ ! -e "$df_dir/$src_name" ]] || {
            log.err "'$df_dir/$src_name' already exists, not overwriting it."
            return 1
        }

        log.inf "Adding '$file' to '$df_dir/$src_name'"
        cp -r -- "$file" "$df_dir/$src_name" || {
            log.err "Failed to copy '$file' to '$df_dir/$src_name'."
            return 1
        }
        file_path="$(realpath "$file")"
        echo "# C src=${src_name@Q} tgt=${file_path@Q}" >>"$tmp_file"
    done

    lineno=0
    while IFS= read -r line || [[ -n "$line" ]]; do
        ((++lineno))
        ((lineno >= start_lineno)) || continue
        printf '%s\n' "$line" >>"$tmp_file"
    done <"$df_dir/bootstrap.sh"
    cp -f -- "$tmp_file" "$df_dir/bootstrap.sh"

    bdm.__edit_file "$df_dir/bootstrap.sh"
}

# Whether the source of a copied file or dir is unchanged since installation.
# An encrypted source (`<src>.bdmenc`) without its is decrypted to compare it.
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

    local dec="$BDM_RUNTIME_DIR/collect.$BASHPID" passwd='' iters='' ret=0
    { : >|"$dec" && chmod 600 "$dec"; } || return 1
    { utils.get_encrypt_params passwd iters &&
        utils.decrypt_file "$passwd" "$src.bdmenc" "$dec"; } || {
        log.err "Failed to decrypt '$src.bdmenc'."
        rm -f -- "$dec"
        return 1
    }
    transaction.check_cache "$df_name" "$dec" "$uuid" "$filter" || ret=1
    rm -f -- "$dec"
    return "$ret"
}

# Find the installed targets of a dotfile that can be collected, i.e. copies
# whose target changed while their source did not. Warns about the others
# that changed (templates, replaced links, conflicts).
# $1: Dotfile name
# $2: Dotfile dir
# $3: Result array name, stores the records (dict definitions) to collect
# $4: (optional) Only consider the record installing this (absolute) path, or
#     the directory containing it
# shellcheck disable=SC2178
bdm.__collect_plan() {
    local df_name="$1" df_dir="$2" only="${4:-}"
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
            transaction.link_correctly_installed "$src" "$tgt" ||
                log.wrn "$df_name: '$tgt' is no longer a link to '$src', skipped."
            ;;
        template)
            transaction.check_cache \
                "$df_name" "$tgt" "${rec[tgt_cache]}" "${rec[filter]}" ||
                log.wrn "$df_name: '$tgt' changed, but it is rendered from a" \
                    "template, which cannot be collected. Edit '$src' instead."
            ;;
        file | dir)
            ! transaction.check_cache \
                "$df_name" "$tgt" "${rec[tgt_cache]}" "${rec[filter]}" ||
                continue
            bdm.__collect_src_unchanged \
                "$df_name" "$src" "${rec[src_cache]}" "${rec[filter]}" || {
                # Both changed: nothing to do if they are the same again
                [[ ! -e "$src" ]] ||
                    ! transaction.copy_correctly_installed \
                        "$src" "$tgt" "${rec[filter]}" ||
                    continue
                log.wrn "$df_name: both '$tgt' and its source '$src' changed" \
                    "(or the source is missing), skipped."
                continue
            }
            __plan_ref+=("$def")
            ;;
        esac
    done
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
    [[ -r "$tgt" ]] || sudo=sudo
    log.inf "Collecting '$tgt' --> '$src' ..."

    # Directories: replace the source dir with a copy of the target
    [[ "${rec[type]}" != dir ]] || {
        local tmp="$BDM_RUNTIME_DIR/collect.$BASHPID"
        rm -rf -- "$tmp"
        $sudo cp -rT -- "$tgt" "$tmp" ||
            { log.err "Failed to copy '$tgt'." && return 1; }
        [[ -z "$sudo" ]] ||
            sudo chown -R "$EUID:${GROUPS[0]}" -- "$tmp" || return 1
        { rm -rf -- "$src" && cp -rT -- "$tmp" "$src" &&
            rm -rf -- "$cache" && cp -rT -- "$tmp" "$cache"; } || {
            log.err "Failed to update '$src'."
            rm -rf -- "$tmp"
            return 1
        }
        rm -rf -- "$tmp"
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
        log.inf "Re-encrypting '$src.bdmenc' ..."
        { utils.get_encrypt_params passwd iters &&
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
    return "$ret"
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

    # Each argument is a dotfile name, a tag ('all' must be explicit), or an
    # installed file/dir (collected alone, in the dotfile owning it). Names
    # win over files of the same name; anything with a '/' is a path.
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

    # Find what to collect (each record once)
    local df_dir='' def='' i=0
    local -a plan=() plan_dfs=() plan_dirs=()
    local -A planned=()
    for ((i = 0; i < ${#dotfiles[@]}; ++i)); do
        dotfile="${dotfiles[i]}"
        utils.find_dotfile_dir "$dotfile" df_dir ||
            { log.wrn "Source of $dotfile not found, skipped." && continue; }
        local -a df_plan=()
        bdm.__collect_plan "$dotfile" "$df_dir" df_plan "${onlys[i]:-}" || return 1
        for def in "${df_plan[@]}"; do
            local -A rec="$def"
            [[ ! -v planned["$dotfile/${rec[id]}"] ]] || continue
            planned["$dotfile/${rec[id]}"]=1
            plan+=("$def") plan_dfs+=("$dotfile") plan_dirs+=("$df_dir")
        done
    done
    [[ ${#plan[@]} -gt 0 ]] || { log.inf "Nothing to collect." && return 0; }

    local src=''
    log.inf "Targets to collect (target --> source):"
    for ((i = 0; i < ${#plan[@]}; ++i)); do
        local -A rec="${plan[i]}"
        src="${rec[source]}"
        [[ "$src" == /* ]] || src="${plan_dirs[i]}/$src"
        log.inf "  ${plan_dfs[i]}: ${rec[target]} --> $src"
    done
    # Sources are overwritten: proceed only if explicitly confirmed
    "${collect_options[yes]}" || {
        local ans=''
        read -r -p "Proceed? [y/N]: " ans
        [[ $ans == [yY] ]] || { log.inf "Nothing collected." && return 0; }
    }

    for ((i = 0; i < ${#plan[@]}; ++i)); do
        bdm.__collect_one \
            "${plan_dfs[i]}" "${plan_dirs[i]}" "${plan[i]}" || return 1
    done
}

# shellcheck disable=SC2034 disable=SC2178 disable=SC2317
bdm.edit() {
    local tgt="$1"
    [[ "$tgt" ]] || { log.err "Please specify a file/package" && return 1; }

    # Try to edit bootstrap.sh, if specified tgt is a dotfile name
    local -a dotfiles=()
    cache.filter_valid_dotfiles dotfiles "$tgt"
    [[ ${#dotfiles[@]} -eq 0 ]] || {
        local bootstrap_file=''
        ! utils.find_bootstrap_sh "$tgt" bootstrap_file || {
            bdm.__edit_file "$bootstrap_file"
            return
        }
    }

    # Find db of the installed file
    local -a dbs=()
    tgt="$(realpath -ms "$tgt")"
    cache.find_installed_dbs_by_tgts dbs "$tgt"
    [[ "${#dbs[@]}" -gt 0 ]] || {
        bdm.__edit_file "$tgt"
        return
    }
    [[ "${#dbs[@]}" -eq 1 ]] || {
        log.err "Multiple dotfiles own '$tgt' (${dbs[*]})"
        return 1
    }
    local db_file="$BDM_DB_DIR/${dbs[0]}.db" df_name="${dbs[0]}" df_dir=''
    utils.find_dotfile_dir "$df_name" df_dir || {
        bdm.__edit_file "$tgt"
        return
    }

    # Find corresponding source file
    local -A tmp_db=() && db.load "$db_file" tmp_db
    bdm.__filter_tgt() {
        local -n rec="$1"
        [[ ${rec[target]} == "$tgt" ]]
    }
    local -a defs=()
    transaction.db_filter_records tmp_db bdm.__filter_tgt defs
    unset -f bdm.__filter_tgt

    # Corresponding source file not found
    [[ "${#defs[@]}" -gt 0 ]] || {
        bdm.__edit_file "$tgt"
        return
    }

    # Corresponding source file found
    local -A record="${defs[0]}"
    [[ ! -d "$df_dir/${record[source]}" ]] || {
        bdm.__edit_dir "$df_dir/${record[source]}"
        return
    }
    [[ "${record[type]}" != dir ]] || {
        log.err "Directory '${record[source]}' does not exist."
        return 1
    }
    bdm.__edit_file "$df_dir/${record[source]}"
}

bdm.encrypt() {
    local -a files=("$@") existing_files=()
    local file=''
    for file in "${files[@]}"; do
        [[ -e "$file" ]] || {
            log.err "File '$file' does not exist."
            return 1
        }
        [[ ! -e "$file.bdmenc" ]] || existing_files+=("$file.bdmenc")

    done
    [[ "${#existing_files[@]}" -eq 0 ]] || {
        for file in "${existing_files[@]}"; do
            log.wrn "File '$file' already exists."
        done
        local ans=''
        read -r -p "Overwrite? [y/N] " ans
        [[ $ans == [yY] ]] || return
    }

    local passwd='' iters=''
    utils.get_encrypt_params passwd iters || return

    # If no files provided, read from stdin
    # (Don't use `>(...)` since it is not waited by bash)
    [[ "${#files[@]}" -gt 0 ]] || {
        local out=''
        out="$(utils.encrypt_file "$passwd" <(
            IFS= read -er -p "Cleartext (^D to finish):"$'\n' -d $'\04' c &&
                printf '%s' "$c"
        ) /dev/stdout "$iters")" || return
        echo "$out"
        return
    }

    # Encrypt files
    for file in "${files[@]}"; do
        log.inf "Encrypting '$file'"
        utils.encrypt_file "$passwd" "$file" "$file.bdmenc" "$iters"
    done
}

bdm.decrypt() {
    local -a files=("$@") existing_files=()
    local file=''
    for file in "${files[@]}"; do
        [[ -e "$file" ]] || {
            log.err "File '$file' does not exist."
            return 1
        }
        [[ $file =~ \.bdmenc$ ]] || {
            log.err "File '$file' is not a .bdmenc file."
            return 1
        }
        [[ ! -e "${file%.bdmenc}" ]] || existing_files+=("${file%.bdmenc}")
    done
    [[ "${#existing_files[@]}" -eq 0 ]] || {
        for file in "${existing_files[@]}"; do
            log.wrn "File '$file' already exists."
        done
        local ans=''
        read -r -p "Overwrite? [y/N] " ans
        [[ $ans == [yY] ]] || { log.inf "Not decrypting anything." && return; }
    }

    local passwd='' iters=''
    utils.get_encrypt_params passwd iters || return

    # If no files provided, read from stdin
    # (Output captured synchronously, see bdm.encrypt)
    [[ "${#files[@]}" -gt 0 ]] || {
        local out=''
        out="$(utils.decrypt_file "$passwd" \
            <(IFS= read -er -p "Cyphertext (^D to finish):"$'\n' -d $'\04' c && printf '%s' "$c") \
            /dev/stdout)" || return
        echo "$out"
        return
    }

    # Decrypt files
    for file in "${files[@]}"; do
        log.inf "Decrypting '$file'"
        utils.decrypt_file "$passwd" "$file" "${file%.bdmenc}"
    done
}
