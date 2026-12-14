#!/bin/bash
# shellcheck source=utils.sh
# shellcheck source=cache.sh

# $1: file to edit
bdm.__edit_file() {
    # $EDITOR may have arguments
    local editor_exe=''
    read -r editor_exe _ <<<"$EDITOR"
    { [[ $editor_exe ]] && command -v "$editor_exe" >/dev/null 2>&1; } || {
        log.inf "\$EDITOR not available, please edit $1 manually"
        return 0
    }
    ($EDITOR "$1")
}

# $1: directory to edit
bdm.__edit_dir() {
    pushd "$1" >/dev/null || return
    log.inf "This is a directory, use popd to return after editing"
}

# Edit a source file side by side with its target. Without the diff tool, edit
# the source file only.
# $1: Diff command, may have arguments
# $2: Source file (left)
# $3: Target file (right)
bdm.__edit_diff() {
    local diff_exe=''
    read -r diff_exe _ <<<"$1"
    command -v "$diff_exe" >/dev/null 2>&1 || {
        log.wrn "'$diff_exe' not found, editing the source file only."
        bdm.__edit_file "$2"
        return
    }
    # Like `diff`, tools may return 1 if the files differ
    ($1 "$2" "$3") || [[ $? -eq 1 ]]
}

# $1: Name of new options dict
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
        for ((i = 1; i <= ${#repo_names[@]}; ++i)); do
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

# Explain why the diff tool is not used, if it was asked for
# $1: Whether it was asked for
# $2: Reason
bdm.__edit_no_diff() {
    ! "$1" || log.wrn "Not using the diff tool: $2."
}

# $1: Name of edit options dict
# ${@:2}: new options
# shellcheck disable=SC2154
bdm.__edit_parse_args() {
    local -n __options_ref="$1" && shift

    while [[ $# -gt 0 ]]; do
        case "$1" in
        '-d' | '--diff') __options_ref[diff]=true ;;
        '-dc' | '--diff-command' | '--diff-cmd')
            # implies diff
            shift && __options_ref[diff_cmd]="$1"
            __options_ref[diff]=true
            ;;
        '-f' | '--file') shift && __options_ref[file]="$1" ;;
        '-n' | '--name') shift && __options_ref[name]="$1" ;;
        -*)
            log.err "Option $1 unrecognized"
            return 1
            ;;
        *)
            [[ -z "${__options_ref[tgt]}" ]] || {
                log.err "Name '${__options_ref[tgt]}' already specified."
                return 1
            }
            __options_ref[tgt]="$1"
            ;;
        esac
        shift
    done
}

# shellcheck disable=SC2034 disable=SC2178 disable=SC2317
bdm.edit() {
    local -A edit_options=(
        [diff]=false  # edit source and target in the diff tool
        [diff_cmd]='' # diff tool (default: $DIFF, or vimdiff)
        [file]=''
        [name]=''
        [tgt]=''
    )
    bdm.__edit_parse_args edit_options "$@" || return
    local tgt="${edit_options[tgt]}"
    local file="${edit_options[file]}"
    local name="${edit_options[name]}"
    local asked="${edit_options[diff]}" # diff asked for with -d or -dc

    # At least one of tgt/file/name must be specified
    [[ "$tgt" || $file || $name ]] ||
        { log.err "Please specify a file/package" && return 1; }

    # Only one of tgt/file/name can be specified
    [[ "$tgt" && ! $file && ! $name ]] ||
        [[ ! "$tgt" && $file && ! $name ]] ||
        [[ ! "$tgt" && ! $file && $name ]] || {
        log.err "Please specify only one file/package"
        return 1
    }

    # Try to edit bootstrap.sh, if specified tgt is a dotfile name
    ! [[ "$tgt" || "$name" ]] || {
        tgt="${name:-$tgt}"
        local -a dotfiles=()
        cache.filter_valid_dotfiles dotfiles "$tgt"
        [[ ${#dotfiles[@]} -eq 0 ]] || {
            local bootstrap_file=''
            ! utils.find_bootstrap_sh "$tgt" bootstrap_file || {
                bdm.__edit_no_diff "$asked" "'$tgt' is a dotfile, editing its recipe"
                bdm.__edit_file "$bootstrap_file"
                return
            }
        }
    }

    [[ ! "$name" ]] || { log.err "Dotfile '$name' not found." && return 1; }
    tgt="${file:-$tgt}"

    # Find db of the installed file
    local -a dbs=()
    tgt="$(realpath -ms "$tgt")"
    cache.find_installed_dbs_by_tgts dbs "$tgt"
    [[ "${#dbs[@]}" -gt 0 ]] || {
        bdm.__edit_no_diff "$asked" "'$tgt' is not installed by bdm"
        bdm.__edit_file "$tgt"
        return
    }
    [[ "${#dbs[@]}" -eq 1 ]] || {
        log.err "Multiple dotfiles own '$tgt' (${dbs[*]})"
        return 1
    }
    local db_file="$BDM_DB_DIR/${dbs[0]}.db" df_name="${dbs[0]}" df_dir=''
    utils.find_dotfile_dir "$df_name" df_dir || {
        bdm.__edit_no_diff "$asked" "the source of '$df_name' is not found"
        bdm.__edit_file "$tgt"
        return
    }

    # Find corresponding source file
    local -A tmp_db=() && db.load "$db_file" tmp_db
    # shellcheck disable=SC2329
    bdm.__filter_tgt() {
        local -n rec="$1"
        [[ ${rec[target]} == "$tgt" ]]
    }
    local -a defs=()
    transaction.db_filter_records tmp_db bdm.__filter_tgt defs
    unset -f bdm.__filter_tgt

    # Corresponding source file not found
    [[ "${#defs[@]}" -gt 0 ]] || {
        log.wrn "No source file recorded for '$tgt', editing it directly."
        bdm.__edit_file "$tgt"
        return
    }

    # Corresponding source file found
    local -A record="${defs[0]}"
    [[ ! -d "$df_dir/${record[source]}" ]] || {
        bdm.__edit_no_diff "$asked" "'$tgt' is a directory"
        bdm.__edit_dir "$df_dir/${record[source]}"
        return
    }
    [[ "${record[type]}" != dir ]] || {
        log.err "Directory '${record[source]}' does not exist."
        return 1
    }

    # Changes of templates can't be collected, so they are always compared with
    # the target; other files only if asked to. A link is its own source.
    local src="$df_dir/${record[source]}"
    [[ "${record[type]}" != template ]] || edit_options[diff]=true
    [[ -e "$tgt" ]] || {
        bdm.__edit_no_diff "${edit_options[diff]}" "'$tgt' does not exist"
        edit_options[diff]=false
    }
    [[ ! "$src" -ef "$tgt" ]] || {
        bdm.__edit_no_diff "$asked" "'$tgt' is a link to its source"
        edit_options[diff]=false
    }
    ! "${edit_options[diff]}" || {
        bdm.__edit_diff "${edit_options[diff_cmd]:-${DIFF:-vimdiff}}" "$src" "$tgt"
        return
    }
    bdm.__edit_file "$src"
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
    utils.confirm_passwd "$passwd" || return 1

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

    # Encrypt files (all of them, even if one fails), through a temporary
    # file: a failure keeps the existing .bdmenc
    local ret=0
    for file in "${files[@]}"; do
        log.inf "Encrypting '$file'"
        { utils.encrypt_file "$passwd" "$file" "$file.bdmenc.tmp" "$iters" &&
            mv -f -- "$file.bdmenc.tmp" "$file.bdmenc"; } || {
            rm -f -- "$file.bdmenc.tmp"
            log.err "Failed to encrypt '$file'."
            ret=1
        }
    done
    return "$ret"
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
            <(IFS= read -er -p "Ciphertext (^D to finish):"$'\n' -d $'\04' c && printf '%s' "$c") \
            /dev/stdout)" || return
        echo "$out"
        return
    }

    # Decrypt files (all of them, even if one fails)
    local ret=0
    for file in "${files[@]}"; do
        log.inf "Decrypting '$file'"
        utils.decrypt_file "$passwd" "$file" "${file%.bdmenc}" || {
            log.err "Failed to decrypt '$file'."
            ret=1
        }
    done
    return "$ret"
}

# Write a file unless it exists (never overwrite)
# $1: File
# $2: Content
bdm.__init_file() {
    [[ ! -e "$1" && ! -L "$1" ]] || {
        log.inf "Kept '$1' (exists)"
        return 0
    }
    { mkdir -p -- "${1%/*}" && printf '%s\n' "$2" >"$1"; } || {
        log.err "Failed to create '$1'."
        return 1
    }
    log.inf "Created '$1'"
}

# Initialize the dotfile root. Existing files are kept, so it is safe to rerun
bdm.init() {
    [[ $# -eq 0 ]] || { log.err "init takes no arguments." && return 1; }
    local root="$BDM_DOTFILE_ROOT" tpl="$BDM_LIBDIR/templates" content=''
    local machine_id='' profile='' date_str='' example_dir=''
    [[ ! -r /etc/machine-id ]] || machine_id="$(</etc/machine-id)"
    printf -v date_str '%(%F)T' -1
    log.inf "Initializing '$root'"

    content="$(<"$tpl/init_bdmrc")" &&
        bdm.__init_file "$root/bdmrc" "$content" || return 1

    # Named as bdmrc looks for it
    profile="$root/.profile/bdmrc-$HOSTNAME${machine_id:+-$machine_id}"
    content="$(<"$tpl/init_profile")" || return 1
    content="${content//@HOSTNAME@/$HOSTNAME}"
    content="${content//@DISTRO@/$DISTRO}"
    content="${content//@MACHINE_ID@/${machine_id:-unknown}}"
    content="${content//@DATE@/$date_str}"
    bdm.__init_file "$profile" "$content" || return 1

    content="$(<"$tpl/init_prelude")" &&
        bdm.__init_file "$root/.prelude/default.sh" "$content" || return 1

    # The example dotfile, in the first repository (or a new one)
    utils.find_dotfile_dir example example_dir || {
        local -a repos=()
        utils.get_repo_names repos
        example_dir="$root/${repos[0]:-dotfiles}/example"
    }
    content="$(<"$tpl/init_example_bootstrap")" &&
        bdm.__init_file "$example_dir/bootstrap.sh" "$content" || return 1
    content="$(<"$tpl/init_example_conf")" &&
        bdm.__init_file "$example_dir/hello.conf" "$content" || return 1

    log.inf "Done. Try \`${__BDM_SOURCE##*/} install example\`."
}
