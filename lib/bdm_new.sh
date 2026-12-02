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

# $1: Name of new options directory
# ${@:2}: new options
# shellcheck disable=SC2178
bdm.__collect_parse_args() {
    local -n __options_ref="$1" __files_ref="$2" && shift 2

    __options_ref=(
        [name]=''
    )

    while [[ $# -gt 0 ]]; do
        case "$1" in
        '-n' | '--name') shift && __options_ref[name]="$1" ;;
        *) __files_ref+=("$1") ;;
        esac
        shift
    done

    [[ "${__options_ref[name]}" ]] || {
        log.err "Please specify the dotfile name."
        return 1
    }
}

bdm.collect() {
    local -A collect_options=()
    local -a collect_files=()
    bdm.__collect_parse_args collect_options collect_files "$@" || return

    local df_dir=''
    utils.find_dotfile_dir "${collect_options[name]}" df_dir || {
        log.err "Dotfile '${collect_options[name]}' not found."
        return 1
    }

    local tgt_name='' tmp_file='' lineno=0
    tmp_file="$(mktemp)" || {
        log.err "Failed to create a temporary file."
        return 1
    }
    # shellcheck disable=SC2064
    trap "rm -f ${tmp_file@Q}; trap - RETURN" RETURN

    # Keep whitespaces and the last line without trailing newline
    local found_install=false
    local line=''
    while IFS= read -r line || [[ -n "$line" ]]; do
        ((++lineno))
        [[ ! "$line" =~ ^[[:space:]]*dotfile\.install[[:space:]]*\( ]] ||
            { found_install=true && break; }
        printf '%s\n' "$line" >>"$tmp_file"
    done <"$df_dir/bootstrap.sh"
    # If dotfile.install is not found, append to the end
    local start_lineno=$lineno
    $found_install || start_lineno=$((lineno + 1))

    local file=''
    for file in "${collect_files[@]}"; do
        [[ -e "$file" ]] || continue
        tgt_name="${file%/}" && tgt_name="${tgt_name##*/}"

        # Copy the files
        log.inf "Collecting '$file' to '$df_dir/$tgt_name'"
        cp -n -r -f -- "$file" "$df_dir/$tgt_name" || {
            log.err "Failed to copy '$file' to '$df_dir/$tgt_name'."
            return 1
        }

        # Add the files to bootstrap.sh
        local file_path=''
        file_path="$(realpath "$file")"
        echo "# C src=${tgt_name@Q} tgt=${file_path@Q}" >>"$tmp_file"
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
