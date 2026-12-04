#!/bin/bash
# shellcheck disable=SC2317 disable=SC2012 disable=SC2178

source prelude.sh

setup_suite() {
    # playground directory
    root_dir="$HOME/.config/bdm/repo"
}

teardown_suite() {
    :
}

setup() {
    mkdir -p "$root_dir/pkg"
    pushd "$root_dir/pkg" >/dev/null || return 1

    echo "bootstrap" >|bootstrap.sh

    echo "I'm file 1" >|file1
    echo "I'm file 2" >|file2
    echo "I'm file 3" >|file3
    echo "A={{a}} B={{b}}" >|tpl1
    echo "C={{c}} D={{d}}" >|tpl2

    mkdir -p dir1/dir2
    echo "I'm file 4" >|dir1/file4
    echo "I'm file 5" >|dir1/dir2/file5
    echo "I'm file 6" >|dir1/dir2/file6

    __test.setup <<ABC
CONF__pkg__b=42
CONF__pkg__a=1
CONF__pkg__c="asdf"
CONF__pkg__d=(1 2 3)
ABC

    tgt_dir="$(mktemp -d)"
}

# Read lines from fd 3 into the caller's `stderr` until one matches
# $1: Regex
__read_until() {
    while read -r -t1 -u3 stderr; do [[ ! "$stderr" =~ $1 ]] || return 0; done
    return 1
}

teardown() {
    unset -f sudo # some tests stub it
    sudo rm -rf "$tgt_dir"
    sudo rm -rf "${root_dir:?}"
    __test.clear_bdm_storage
    popd >/dev/null || return 1
}

test_meta_records() {
    transaction.start pkg
    transaction.commit pkg
    assert_equals 0 $?
    assert_fail "[[ -f $BDM_DB_DIR/pkg.db ]]"

    transaction.start pkg
    # install a file, otherwise meta record won't be created
    transaction.install_copy pkg file1 "$tgt_dir/file1_copy" "$(id -u)" "$(id -g)"
    transaction.commit pkg
    assert_equals 0 $?
    assert "[[ -f $BDM_DB_DIR/pkg.db ]]"

    local -A db=()
    db.load "$BDM_DB_DIR/pkg.db" db
    assert_equals 2 "${#db[@]}"

    local record_def=''
    transaction.db_get_meta_record db record_def
    local -A record="$record_def"

    # Check vaildity of meta record
    assert_equals 'meta' "${record[id]}"
    assert "[[ -n '${record[hash]}' ]]"
    assert_equals "$BDM_VERSION" "${record[bdmver]}"
    assert "[[ -n '${record[time]}' ]]"
    assert "[[ -n '${record[bootstrap_cache]}' ]]"
    assert "[[ -n '${record[vars_file_cache]}' ]]"

    # Check existence of cached files
    assert "[[ -f '$BDM_PERSIST_DIR/pkg/${record[bootstrap_cache]}' ]]"
    assert "[[ -f '$BDM_PERSIST_DIR/pkg/${record[vars_file_cache]}' ]]"
    assert_no_diff "$BDM_PERSIST_DIR/pkg/${record[bootstrap_cache]}" 'bootstrap.sh'
} 1>&"$_OUT"

test_vars() {
    # install a file, otherwise meta record won't be created
    transaction.start pkg
    transaction.install_copy pkg file1 "$tgt_dir/file1_copy" "$(id -u)" "$(id -g)"
    transaction.commit pkg
    assert_equals 0 $?
    assert "[[ -f $BDM_DB_DIR/pkg.db ]]"

    local -A db=()
    db.load "$BDM_DB_DIR/pkg.db" db
    assert_equals 2 "${#db[@]}"

    local record_def=''
    transaction.db_get_meta_record db record_def
    local -A record="$record_def"

    # Check existence of cached vars
    assert "[[ -n '${record[vars_file_cache]}' ]]"
    assert "[[ -f '$BDM_PERSIST_DIR/pkg/${record[vars_file_cache]}' ]]"

    # shellcheck disable=SC2154
    ( # shellcheck source=/dev/null
        source "$BDM_PERSIST_DIR/pkg/${record[vars_file_cache]}"
        assert_equals 1 "$CONF__pkg__a"
        assert_equals 42 "$CONF__pkg__b"
        assert_equals asdf "$CONF__pkg__c"
        assert_equals "1 2 3" "${CONF__pkg__d[*]}"
    )

    assert_equals 4 "$(wc -l <"$BDM_PERSIST_DIR/pkg/${record[vars_file_cache]}")"
} 1>&"$_OUT"

# Order of variables shouldn't affect cached vars file
test_vars_order() {
    test_vars

    local -A db=()
    db.load "$BDM_DB_DIR/pkg.db" db
    local record_def=''
    transaction.db_get_meta_record db record_def
    local -A record="$record_def"
    cp "$BDM_PERSIST_DIR/pkg/${record[vars_file_cache]}" old_vars_file

    # Re-order config files
    cat >|"$XCHOME"/bdm/bdmrc <<DEF
CONF__pkg__a=1
CONF__pkg__c="asdf"
CONF__pkg__d=(1 2 3)
CONF__pkg__b=42
DEF

    bdm.__read_rc_file '' true
    transaction.start pkg
    transaction.install_copy pkg file1 "$tgt_dir/file1_copy" "$(id -u)" "$(id -g)"
    transaction.commit pkg

    local -A db=()
    db.load "$BDM_DB_DIR/pkg.db" db
    local record_def=''
    transaction.db_get_meta_record db record_def
    local -A record="$record_def"
    cp "$BDM_PERSIST_DIR/pkg/${record[vars_file_cache]}" new_vars_file
    assert_no_diff old_vars_file new_vars_file

    assert_equals 4 "$(wc -l <"$BDM_PERSIST_DIR/pkg/${record[vars_file_cache]}")"
} 1>&"$_OUT"

# test whether soft linking works
test_link_file() {
    transaction.start pkg
    transaction.install_link pkg file1 "$tgt_dir/link1" "$(id -u)" "$(id -g)"
    assert_equals 0 $?
    transaction.commit pkg

    # file correctly installed
    assert "[[ -L '$tgt_dir/link1' ]]"
    assert "[[ '$tgt_dir/link1' -ef file1 ]]"

    # record correctly added to db
    local -A db=()
    db.load "$BDM_DB_DIR/pkg.db" db
    assert_equals 2 "${#db[@]}"

    local -a record_defs=()
    transaction.db_non_meta_records db record_defs
    assert_equals 1 "${#record_defs[@]}"

    local -A record="${record_defs[*]}"
    assert_equals 1 "${record[id]}"
    assert_equals "file1" "${record[source]}"
    assert_equals "$(realpath -s "$tgt_dir/link1")" "${record[target]}"
    assert_equals 'link' "${record[type]}"
    assert_equals "$(id -u)" "${record[uid]}"
    assert_equals "$(id -g)" "${record[gid]}"
    assert "[[ -z '${record[permission]}' ]]"

    # Check src and tgt cache
    assert "[[ -n '${record[src_cache]}' ]]"
    assert "[[ -n '${record[tgt_cache]}' ]]"
    assert_no_diff "$BDM_PERSIST_DIR/pkg/${record[src_cache]}" file1
    assert_no_diff "$BDM_PERSIST_DIR/pkg/${record[tgt_cache]}" file1
} 1>&"$_OUT"

test_link_directory() {
    transaction.start pkg
    transaction.install_link pkg dir1 "$tgt_dir/link1" "$(id -u)" "$(id -g)"
    assert_equals 0 $?
    transaction.commit pkg

    # record correctly added to db
    local -A db=()
    db.load "$BDM_DB_DIR/pkg.db" db
    assert_equals 2 "${#db[@]}"

    local -a record_defs=()
    transaction.db_non_meta_records db record_defs
    assert_equals 1 "${#record_defs[@]}"

    local -A record="${record_defs[*]}"
    assert_equals 1 "${record[id]}"
    assert_equals "dir1" "${record[source]}"
    assert_equals "$(realpath -s "$tgt_dir/link1")" "${record[target]}"
    assert_equals 'link' "${record[type]}"
    assert_equals "$(id -u)" "${record[uid]}"
    assert_equals "$(id -g)" "${record[gid]}"
    assert "[[ -z '${record[permission]}' ]]"

    # Check src and tgt cache
    assert_no_diff dir1/file4 "$BDM_PERSIST_DIR/pkg/${record[src_cache]}"/file4
    assert_no_diff dir1/dir2/file5 "$BDM_PERSIST_DIR/pkg/${record[src_cache]}"/dir2/file5
    assert_no_diff dir1/dir2/file6 "$BDM_PERSIST_DIR/pkg/${record[src_cache]}"/dir2/file6
    assert_no_diff dir1/file4 "$BDM_PERSIST_DIR/pkg/${record[tgt_cache]}"/file4
    assert_no_diff dir1/dir2/file5 "$BDM_PERSIST_DIR/pkg/${record[tgt_cache]}"/dir2/file5
    assert_no_diff dir1/dir2/file6 "$BDM_PERSIST_DIR/pkg/${record[tgt_cache]}"/dir2/file6
} 1>&"$_OUT"

test_copy_file() {
    transaction.start pkg
    transaction.install_copy pkg file1 "$tgt_dir/file1_copy" "$(id -u)" "$(id -g)"
    transaction.install_copy pkg file2 "$tgt_dir/file2_copy" "$(id -u)" "$(id -g)" 755
    assert_equals 0 $?
    transaction.commit pkg

    # file correctly installed
    assert "[[ -f '$tgt_dir/file1_copy' ]]"
    assert "[[ -f '$tgt_dir/file2_copy' ]]"
    assert_no_diff file1 "$tgt_dir/file1_copy"
    assert_no_diff file2 "$tgt_dir/file2_copy"
    assert_equals 644 "$(stat -c "%a" "$tgt_dir/file1_copy")"
    assert_equals 755 "$(stat -c "%a" "$tgt_dir/file2_copy")"

    # record correctly added to db
    local -A db=()
    db.load "$BDM_DB_DIR/pkg.db" db
    assert_equals 3 "${#db[@]}"

    local -a record_defs=()
    transaction.db_non_meta_records db record_defs
    assert_equals 2 "${#record_defs[@]}"

    local -A record="${record_defs[0]}"
    assert_equals 1 "${record[id]}"
    assert_equals 'file1' "${record[source]}"
    assert_equals "$(realpath -s "$tgt_dir/file1_copy")" "${record[target]}"
    assert_equals 'file' "${record[type]}"
    assert_equals "$(id -u)" "${record[uid]}"
    assert_equals "$(id -g)" "${record[gid]}"
    assert_equals 644 "${record[permission]}"
    assert_equals '' "${record[filter]}"

    # Check src and tgt cache
    assert "[[ -n '${record[src_cache]}' ]]"
    assert "[[ -n '${record[tgt_cache]}' ]]"
    assert_no_diff "$BDM_PERSIST_DIR/pkg/${record[src_cache]}" file1
    assert_no_diff "$BDM_PERSIST_DIR/pkg/${record[tgt_cache]}" file1

    # Check redundant files (bootstrap.sh cache + vars cache + 2 src cache = 4)
    assert_equals 4 "$(ls "$BDM_PERSIST_DIR/pkg" | wc -l)"
} 1>&"$_OUT"

test_copy_special_file() {
    # Neither a file nor a directory (a fifo): refused, nothing installed
    mkfifo fifo1
    transaction.start pkg
    local stderr=''
    stderr="$(transaction.install_copy pkg fifo1 "$tgt_dir/fifo1_copy" \
        "$(id -u)" "$(id -g)" 2>&1)"
    assert_not_equals 0 $?
    transaction.rollback pkg
    rm -f fifo1
    assert_matches ".*neither a file nor a directory.*" "$stderr"
    assert "[[ ! -e '$tgt_dir/fifo1_copy' && ! -L '$tgt_dir/fifo1_copy' ]]"
} 1>&"$_OUT"

test_copy_directory() {
    transaction.start pkg
    transaction.install_copy pkg dir1 "$tgt_dir/copy1" "$(id -u)" "$(id -g)" 755
    transaction.install_copy pkg dir1/dir2 "$tgt_dir/copy2" "$(id -u)" "$(id -g)" 777
    assert_equals 0 $?
    transaction.commit pkg

    # file correctly installed
    assert "[[ -d '$tgt_dir/copy1' ]]"
    assert "[[ ! -L '$tgt_dir/copy1' ]]"
    assert_no_diff dir1/file4 "$tgt_dir/copy1/file4"
    assert_no_diff dir1/dir2/file5 "$tgt_dir/copy1/dir2/file5"
    assert_no_diff dir1/dir2/file6 "$tgt_dir/copy1/dir2/file6"
    assert_equals 755 "$(stat -c "%a" "$tgt_dir/copy1")"

    assert "[[ -d '$tgt_dir/copy2' ]]"
    assert "[[ ! -L '$tgt_dir/copy2' ]]"
    assert_no_diff dir1/dir2/file5 "$tgt_dir/copy2/file5"
    assert_no_diff dir1/dir2/file6 "$tgt_dir/copy2/file6"
    assert_equals 777 "$(stat -c "%a" "$tgt_dir/copy2")"

    # record correctly added to db
    local -A db=()
    db.load "$BDM_DB_DIR/pkg.db" db
    assert_equals 3 "${#db[@]}"

    local -a record_defs=()
    transaction.db_non_meta_records db record_defs
    assert_equals 2 "${#record_defs[@]}"

    local -A record="${record_defs[0]}"
    assert_equals 1 "${record[id]}"
    assert_equals 'dir1' "${record[source]}"
    assert_equals "$(realpath -s "$tgt_dir/copy1")" "${record[target]}"
    assert_equals 'dir' "${record[type]}"
    assert_equals "$(id -u)" "${record[uid]}"
    assert_equals "$(id -g)" "${record[gid]}"
    assert_equals 755 "${record[permission]}"
    assert_equals '' "${record[filter]}"

    # Check src and tgt cache
    assert "[[ -n '${record[src_cache]}' ]]"
    assert "[[ -n '${record[tgt_cache]}' ]]"
    assert_no_diff dir1/file4 "$BDM_PERSIST_DIR/pkg/${record[src_cache]}"/file4
    assert_no_diff dir1/dir2/file5 "$BDM_PERSIST_DIR/pkg/${record[src_cache]}"/dir2/file5
    assert_no_diff dir1/dir2/file6 "$BDM_PERSIST_DIR/pkg/${record[src_cache]}"/dir2/file6
    assert_no_diff dir1/file4 "$BDM_PERSIST_DIR/pkg/${record[tgt_cache]}"/file4
    assert_no_diff dir1/dir2/file5 "$BDM_PERSIST_DIR/pkg/${record[tgt_cache]}"/dir2/file5
    assert_no_diff dir1/dir2/file6 "$BDM_PERSIST_DIR/pkg/${record[tgt_cache]}"/dir2/file6
} 1>&"$_OUT"

test_install_template() {
    transaction.start pkg
    transaction.install_template pkg tpl1 "$tgt_dir/rendered1" "$(id -u)" "$(id -g)" 644
    transaction.install_template pkg tpl2 "$tgt_dir/rendered2" "$(id -u)" "$(id -g)" 755
    transaction.commit pkg

    assert "[[ -f '$tgt_dir/rendered1' ]]"
    assert_equals "A=1 B=42" "$(cat "$tgt_dir/rendered1")"
    assert_equals 644 "$(stat -c "%a" "$tgt_dir/rendered1")"
    assert_equals "C=asdf D=1" "$(cat "$tgt_dir/rendered2")"
    assert_equals 755 "$(stat -c "%a" "$tgt_dir/rendered2")"

    # record correctly added to db
    local -A db=()
    db.load "$BDM_DB_DIR/pkg.db" db
    assert_equals 3 "${#db[@]}"

    local -a record_defs=()
    transaction.db_non_meta_records db record_defs
    assert_equals 2 "${#record_defs[@]}"

    local -A record="${record_defs[0]}"
    assert_equals 1 "${record[id]}"
    assert_equals 'tpl1' "${record[source]}"
    assert_equals "$(realpath -s "$tgt_dir/rendered1")" "${record[target]}"
    assert_equals 'template' "${record[type]}"
    assert_equals "$(id -u)" "${record[uid]}"
    assert_equals "$(id -g)" "${record[gid]}"
    assert_equals 644 "${record[permission]}"
    assert_equals '' "${record[filter]}"

    # Check src and tgt cache
    assert "[[ -n '${record[src_cache]}' ]]"
    assert "[[ -n '${record[tgt_cache]}' ]]"
    assert_no_diff "$BDM_PERSIST_DIR/pkg/${record[src_cache]}" tpl1
    assert_no_diff "$BDM_PERSIST_DIR/pkg/${record[tgt_cache]}" "$tgt_dir/rendered1"

    # Check redundant files
    # (bootstrap.sh cache + vars cache + 2 src cache + 2 dst cache = 6)
    assert_equals 6 "$(ls "$BDM_PERSIST_DIR/pkg" | wc -l)"
} 1>&"$_OUT"

# Same target cannot be installed twice
test_install_twice_within_transaction_1() {
    transaction.start pkg

    # two same installation with same source and destination
    # can't happen in the same transaction
    transaction.install_link pkg file1 "$tgt_dir/file1_link" "$(id -u)" "$(id -g)"
    assert_equals 0 $?
    transaction.install_link pkg file1 "$tgt_dir/file1_link" "$(id -u)" "$(id -g)"
    assert_not_equals 0 $?

    transaction.install_copy pkg file1 "$tgt_dir/file1_copy" "$(id -u)" "$(id -g)"
    assert_equals 0 $?
    transaction.install_copy pkg file1 "$tgt_dir/file1_copy" "$(id -u)" "$(id -g)"
    assert_not_equals 0 $?

    transaction.install_copy pkg dir1 "$tgt_dir/dir1_copy" "$(id -u)" "$(id -g)"
    assert_equals 0 $?
    transaction.install_copy pkg dir1 "$tgt_dir/dir1_copy" "$(id -u)" "$(id -g)"
    assert_not_equals 0 $?

    transaction.install_template pkg tpl1 "$tgt_dir/rendered1" "$(id -u)" "$(id -g)"
    assert_equals 0 $?
    transaction.install_template pkg tpl1 "$tgt_dir/rendered1" "$(id -u)" "$(id -g)"
    assert_not_equals 0 $?
} 1>&"$_OUT" 2>&1

# Same target cannot be installed twice, even with different type
test_install_twice_within_transaction_2() {
    transaction.start pkg

    # two same installation with same source and destination
    # can't happen in the same transaction
    transaction.install_link pkg file1 "$tgt_dir/file1_link" "$(id -u)" "$(id -g)"
    assert_equals 0 $?
    transaction.install_copy pkg file1 "$tgt_dir/file1_link" "$(id -u)" "$(id -g)" 644
    assert_not_equals 0 $?
} 1>&"$_OUT" 2>&1

# Same target cannot be installed twice, even with different source
test_install_twice_within_transaction_3() {
    transaction.start pkg

    # two same installation with same source and destination
    # can't happen in the same transaction
    transaction.install_link pkg file1 "$tgt_dir/file1_link" "$(id -u)" "$(id -g)"
    assert_equals 0 $?
    transaction.install_link pkg file2 "$tgt_dir/file1_link" "$(id -u)" "$(id -g)"
    assert_not_equals 0 $?
} 1>&"$_OUT" 2>&1

# if the same source -> target installed in different transaction,
# file and db should remain unchanged
test_install_link_twice_across_transaction() {
    transaction.start pkg
    transaction.install_link pkg file1 "$tgt_dir/file1_link" "$(id -u)" "$(id -g)"
    assert_equals 0 $?
    transaction.commit pkg

    # file correctly installed
    assert "[[ -L '$tgt_dir/file1_link' ]]"
    assert "[[ '$tgt_dir/file1_link' -ef file1 ]]"

    # record correctly added to db
    local -A db=()
    db.load "$BDM_DB_DIR/pkg.db" db
    assert_equals 2 "${#db[@]}"

    local -a record_defs=()
    transaction.db_non_meta_records db record_defs
    assert_equals 1 "${#record_defs[@]}"

    # change content and install again
    echo "some spice" >>file1
    transaction.start pkg
    transaction.install_link pkg file1 "$tgt_dir/file1_link" "$(id -u)" "$(id -g)"
    assert_equals 0 $?
    transaction.commit pkg
    transaction.purge_leftovers pkg
    assert_equals 0 $?

    # file remains the same
    assert "[[ -L '$tgt_dir/file1_link' ]]"
    assert "[[ '$tgt_dir/file1_link' -ef file1 ]]"

    # record correctly added to db
    local -A db=()
    db.load "$BDM_DB_DIR/pkg.db" db
    assert_equals 2 "${#db[@]}"

    local -a record_defs=()
    transaction.db_non_meta_records db record_defs
    assert_equals 1 "${#record_defs[@]}"

    # Check redundant files
    assert_equals 3 "$(ls "$BDM_PERSIST_DIR/pkg" | wc -l)"
} 1>&"$_OUT"

# if src changed, the change should be correctly propagated to tgt
test_install_file_thrice_across_transaction() {
    transaction.start pkg
    transaction.install_copy pkg file1 "$tgt_dir/file1_copy" "$(id -u)" "$(id -g)"
    assert_equals 0 $?
    transaction.commit pkg

    # file correctly installed
    assert "[[ -f '$tgt_dir/file1_copy' ]]"
    assert_no_diff file1 "$tgt_dir/file1_copy"
    assert_equals 644 "$(stat -c "%a" "$tgt_dir/file1_copy")"

    # Install again -----------------------------------------------------------
    transaction.start pkg
    transaction.install_copy pkg file1 "$tgt_dir/file1_copy" "$(id -u)" "$(id -g)"
    assert_equals 0 $?
    transaction.commit pkg

    # file correctly installed
    assert "[[ -f '$tgt_dir/file1_copy' ]]"
    assert_no_diff file1 "$tgt_dir/file1_copy"
    assert_equals 644 "$(stat -c "%a" "$tgt_dir/file1_copy")"

    # Change content and install again ----------------------------------------
    echo "some spice" >>file1
    transaction.start pkg
    transaction.install_copy pkg file1 "$tgt_dir/file1_copy" "$(id -u)" "$(id -g)" 755
    assert_equals 0 $?
    transaction.commit pkg
    assert_equals 0 $?
    transaction.purge_leftovers pkg
    assert_equals 0 $?

    # file correctly installed
    assert "[[ -f '$tgt_dir/file1_copy' ]]"
    assert_no_diff file1 "$tgt_dir/file1_copy"
    assert_equals 755 "$(stat -c "%a" "$tgt_dir/file1_copy")"

    # db is not changed
    local -A db=()
    db.load "$BDM_DB_DIR/pkg.db" db
    assert_equals 2 "${#db[@]}"

    local -a record_defs=()
    transaction.db_non_meta_records db record_defs
    assert_equals 1 "${#record_defs[@]}"

    local -A record="${record_defs[*]}"
    assert_equals 1 "${record[id]}"
    assert_equals 'file1' "${record[source]}"
    assert_equals "$(realpath -s "$tgt_dir/file1_copy")" "${record[target]}"
    assert_equals 'file' "${record[type]}"
    assert_equals "$(id -u)" "${record[uid]}"
    assert_equals "$(id -g)" "${record[gid]}"
    assert_equals 755 "${record[permission]}"

    # Check src and tgt cache
    assert "[[ -n '${record[src_cache]}' ]]"
    assert "[[ -n '${record[tgt_cache]}' ]]"
    assert_no_diff "$BDM_PERSIST_DIR/pkg/${record[src_cache]}" file1
    assert_no_diff "$BDM_PERSIST_DIR/pkg/${record[tgt_cache]}" "$tgt_dir/file1_copy"

    # Check redundant files
    assert_equals 3 "$(ls "$BDM_PERSIST_DIR/pkg" | wc -l)"
} 1>&"$_OUT"

# if content of source file changed, it should be correctly propagated to
# destination file
test_install_template_thrice_across_transaction() {
    transaction.start pkg
    transaction.install_template pkg tpl1 "$tgt_dir/rendered1" "$(id -u)" "$(id -g)" 644
    assert_equals 0 $?
    transaction.commit pkg

    # file correctly installed
    assert "[[ -f '$tgt_dir/rendered1' ]]"
    assert_equals "A=1 B=42" "$(cat "$tgt_dir/rendered1")"
    assert_equals 644 "$(stat -c "%a" "$tgt_dir/rendered1")"

    # Install again -----------------------------------------------------------
    transaction.start pkg
    transaction.install_template pkg tpl1 "$tgt_dir/rendered1" "$(id -u)" "$(id -g)" 777
    assert_equals 0 $?
    transaction.commit pkg
    transaction.purge_leftovers pkg
    assert_equals 0 $?

    # file correctly installed
    assert "[[ -f '$tgt_dir/rendered1' ]]"
    assert_equals "A=1 B=42" "$(cat "$tgt_dir/rendered1")"
    assert_equals 777 "$(stat -c "%a" "$tgt_dir/rendered1")"

    # Change content and install again ----------------------------------------
    echo "C={{c}}" >>tpl1
    transaction.start pkg
    transaction.install_template pkg tpl1 "$tgt_dir/rendered1" "$(id -u)" "$(id -g)" 755
    assert_equals 0 $?
    transaction.commit pkg
    assert_equals 0 $?
    transaction.purge_leftovers pkg
    assert_equals 0 $?

    # file correctly installed
    assert "[[ -f '$tgt_dir/rendered1' ]]"
    assert_equals $'A=1 B=42\nC=asdf' "$(cat "$tgt_dir/rendered1")"
    assert_equals 755 "$(stat -c "%a" "$tgt_dir/rendered1")"

    # db is not changed
    local -A db=()
    db.load "$BDM_DB_DIR/pkg.db" db
    assert_equals 2 "${#db[@]}"

    local -a record_defs=()
    transaction.db_non_meta_records db record_defs
    assert_equals 1 "${#record_defs[@]}"

    local -A record="${record_defs[*]}"
    assert_equals 1 "${record[id]}"
    assert_equals 'tpl1' "${record[source]}"
    assert_equals "$(realpath -s "$tgt_dir/rendered1")" "${record[target]}"
    assert_equals 'template' "${record[type]}"
    assert_equals "$(id -u)" "${record[uid]}"
    assert_equals "$(id -g)" "${record[gid]}"
    assert_equals 755 "${record[permission]}"

    # Check src and tgt cache
    assert "[[ -n '${record[src_cache]}' ]]"
    assert "[[ -n '${record[tgt_cache]}' ]]"
    assert_no_diff "$BDM_PERSIST_DIR/pkg/${record[src_cache]}" tpl1
    assert_no_diff "$BDM_PERSIST_DIR/pkg/${record[tgt_cache]}" "$tgt_dir/rendered1"

    # Check redundant files
    assert_equals 4 "$(ls "$BDM_PERSIST_DIR/pkg" | wc -l)"
} 1>&"$_OUT"

# Bdm should be able to correctly handle installation type change
test_change_install_type_across_transaction_1() {
    transaction.start pkg
    transaction.install_link pkg file1 "$tgt_dir/tgt" "$(id -u)" "$(id -g)"
    assert_equals 0 $?
    transaction.commit pkg

    assert "[[ -L '$tgt_dir/tgt' ]]"
    assert "[[ '$tgt_dir/tgt' -ef file1 ]]"

    # Reinstall Copy ----------------------------------------------------------
    transaction.start pkg
    transaction.install_copy pkg file1 "$tgt_dir/tgt" "$(id -u)" "$(id -g)" 644
    assert_equals 0 $?
    transaction.commit pkg
    assert_equals 0 $?

    assert "[[ -f '$tgt_dir/tgt' ]]"
    assert "[[ ! -L '$tgt_dir/tgt' ]]"
    assert_no_diff file1 "$tgt_dir/tgt"

    # Reinstall Copy With different file --------------------------------------
    transaction.start pkg
    transaction.install_copy pkg file2 "$tgt_dir/tgt" "$(id -u)" "$(id -g)" 666
    assert_equals 0 $?
    transaction.commit pkg
    assert_equals 0 $?
    transaction.purge_leftovers pkg
    assert_equals 0 $?

    # file correctly installed
    assert "[[ -f '$tgt_dir/tgt' ]]"
    assert "[[ ! -L '$tgt_dir/tgt' ]]"
    assert_no_diff file2 "$tgt_dir/tgt"
    assert_equals 666 "$(stat -c "%a" "$tgt_dir/tgt")"

    # db is not changed
    local -A db=()
    db.load "$BDM_DB_DIR/pkg.db" db
    assert_equals 2 "${#db[@]}"
    local -a record_defs=()
    transaction.db_non_meta_records db record_defs
    assert_equals 1 "${#record_defs[@]}"

    local -A record="${record_defs[*]}"
    assert_equals 1 "${record[id]}"
    assert_equals 'file2' "${record[source]}"
    assert_equals "$(realpath -s "$tgt_dir/tgt")" "${record[target]}"
    assert_equals 'file' "${record[type]}"
    assert_equals 666 "${record[permission]}"

    # Check src and tgt cache
    assert "[[ -n '${record[src_cache]}' ]]"
    assert "[[ -n '${record[tgt_cache]}' ]]"
    assert_no_diff "$BDM_PERSIST_DIR/pkg/${record[src_cache]}" file2
    assert_no_diff "$BDM_PERSIST_DIR/pkg/${record[tgt_cache]}" "$tgt_dir/tgt"

    # Reinstall Template ------------------------------------------------------
    transaction.start pkg
    transaction.install_template pkg tpl1 "$tgt_dir/tgt" "$(id -u)" "$(id -g)" 777
    assert_equals 0 $?
    transaction.commit pkg
    assert_equals 0 $?
    transaction.purge_leftovers pkg
    assert_equals 0 $?

    assert "[[ -f '$tgt_dir/tgt' ]]"
    assert "[[ ! -L '$tgt_dir/tgt' ]]"
    assert_equals 'A=1 B=42' "$(cat "$tgt_dir/tgt")"
    assert_equals 777 "$(stat -c "%a" "$tgt_dir/tgt")"

    # db is not changed
    local -A db=()
    db.load "$BDM_DB_DIR/pkg.db" db
    assert_equals 2 "${#db[@]}"
    local -a record_defs=()
    transaction.db_non_meta_records db record_defs
    assert_equals 1 "${#record_defs[@]}"

    local -A record="${record_defs[*]}"
    assert_equals 1 "${record[id]}"
    assert_equals 'tpl1' "${record[source]}"
    assert_equals "$(realpath -s "$tgt_dir/tgt")" "${record[target]}"
    assert_equals 'template' "${record[type]}"
    assert_equals 777 "${record[permission]}"

    # Check src and tgt cache
    assert "[[ -n '${record[src_cache]}' ]]"
    assert "[[ -n '${record[tgt_cache]}' ]]"
    assert_no_diff "$BDM_PERSIST_DIR/pkg/${record[src_cache]}" tpl1
    assert_no_diff "$BDM_PERSIST_DIR/pkg/${record[tgt_cache]}" "$tgt_dir/tgt"

    # Check redundant files
    assert_equals 4 "$(ls "$BDM_PERSIST_DIR/pkg" | wc -l)"
} 1>&"$_OUT"

# Bdm should be able to correctly handle installation type change
test_change_install_type_across_transaction_2() {
    transaction.start pkg
    transaction.install_link pkg file1 "$tgt_dir/tgt" "$(id -u)" "$(id -g)"
    assert_equals 0 $?
    transaction.commit pkg

    assert "[[ -L '$tgt_dir/tgt' ]]"
    assert "[[ '$tgt_dir/tgt' -ef file1 ]]"

    # Reinstall Copy ----------------------------------------------------------
    transaction.start pkg
    transaction.install_copy pkg dir1 "$tgt_dir/tgt" "$(id -u)" "$(id -g)" 777
    assert_equals 0 $?
    transaction.commit pkg
    assert_equals 0 $?
    transaction.purge_leftovers pkg
    assert_equals 0 $?

    # file correctly installed
    assert "[[ -d '$tgt_dir/tgt' ]]"
    assert "[[ ! -L '$tgt_dir/tgt' ]]"
    assert_no_diff dir1/file4 "$tgt_dir/tgt/file4"
    assert_no_diff dir1/dir2/file5 "$tgt_dir/tgt/dir2/file5"
    assert_no_diff dir1/dir2/file6 "$tgt_dir/tgt/dir2/file6"
    assert_equals 777 "$(stat -c "%a" "$tgt_dir/tgt")"

    # db is not changed
    local -A db=()
    db.load "$BDM_DB_DIR/pkg.db" db
    assert_equals 2 "${#db[@]}"
    local -a record_defs=()
    transaction.db_non_meta_records db record_defs
    assert_equals 1 "${#record_defs[@]}"

    local -A record="${record_defs[*]}"
    assert_equals 1 "${record[id]}"
    assert_equals 'dir1' "${record[source]}"
    assert_equals "$(realpath -s "$tgt_dir/tgt")" "${record[target]}"
    assert_equals 'dir' "${record[type]}"
    assert_equals 777 "${record[permission]}"

    # Check src and tgt cache
    assert "[[ -n '${record[src_cache]}' ]]"
    assert "[[ -n '${record[tgt_cache]}' ]]"
    assert_no_diff "$BDM_PERSIST_DIR/pkg/${record[src_cache]}/file4" dir1/file4
    assert_no_diff "$BDM_PERSIST_DIR/pkg/${record[src_cache]}/dir2/file5" dir1/dir2/file5
    assert_no_diff "$BDM_PERSIST_DIR/pkg/${record[src_cache]}/dir2/file6" dir1/dir2/file6

    # Reinstall Template ------------------------------------------------------
    transaction.start pkg
    transaction.install_template pkg tpl1 "$tgt_dir/tgt" "$(id -u)" "$(id -g)" 777
    assert_equals 0 $?
    transaction.commit pkg
    assert_equals 0 $?
    transaction.purge_leftovers pkg
    assert_equals 0 $?

    assert "[[ -f '$tgt_dir/tgt' ]]"
    assert "[[ ! -L '$tgt_dir/tgt' ]]"
    assert_equals 'A=1 B=42' "$(cat "$tgt_dir/tgt")"
    assert_equals 777 "$(stat -c "%a" "$tgt_dir/tgt")"

    # db is not changed
    local -A db=()
    db.load "$BDM_DB_DIR/pkg.db" db
    assert_equals 2 "${#db[@]}"
    local -a record_defs=()
    transaction.db_non_meta_records db record_defs
    assert_equals 1 "${#record_defs[@]}"

    local -A record="${record_defs[*]}"
    assert_equals 1 "${record[id]}"
    assert_equals 'tpl1' "${record[source]}"
    assert_equals "$(realpath -s "$tgt_dir/tgt")" "${record[target]}"
    assert_equals 'template' "${record[type]}"
    assert_equals 777 "${record[permission]}"

    # Check src and tgt cache
    assert "[[ -n '${record[src_cache]}' ]]"
    assert "[[ -n '${record[tgt_cache]}' ]]"
    assert_no_diff "$BDM_PERSIST_DIR/pkg/${record[src_cache]}" tpl1
    assert_no_diff "$BDM_PERSIST_DIR/pkg/${record[tgt_cache]}" "$tgt_dir/tgt"

    # Check redundant files
    assert_equals 4 "$(ls "$BDM_PERSIST_DIR/pkg" | wc -l)"
} 1>&"$_OUT"

# foreign file removal to installed file should not break next installation
test_install_resilience_to_foreign_remove() {
    # link file1 -> file_link
    transaction.start pkg
    transaction.install_link pkg file1 "$tgt_dir/link1" "$(id -u)" "$(id -g)"
    assert_equals 0 $?
    transaction.commit pkg

    # file correctly installed
    assert "[[ -L $tgt_dir/link1 ]]"

    # Make foreign change 1 ---------------------------------------------------
    unlink "$tgt_dir/link1"

    # link file1 -> file_link again
    transaction.start pkg
    transaction.install_link pkg file1 "$tgt_dir/link1" "$(id -u)" "$(id -g)"
    assert_equals 0 $?
    transaction.commit pkg
    assert_equals 0 $?
    transaction.purge_leftovers pkg
    assert_equals 0 $?

    # new link correctly installed
    assert "[[ -L $tgt_dir/link1 ]]"
    assert "[[ '$tgt_dir/link1' -ef file1 ]]"

    # db is not affected by foreign changes
    local -A db=()
    db.load "$BDM_DB_DIR/pkg.db" db
    assert_equals 2 "${#db[@]}"
    local -a record_defs=()
    transaction.db_non_meta_records db record_defs
    assert_equals 1 "${#record_defs[@]}"

    local -A record="${record_defs[*]}"
    assert_equals 1 "${record[id]}"
    assert_equals "file1" "${record[source]}"
    assert_equals "$(realpath -s "$tgt_dir/link1")" "${record[target]}"
    assert_equals 'link' "${record[type]}"

    # Make foreign change 2 ---------------------------------------------------
    unlink "$tgt_dir/link1"

    # link file1 -> file_link again
    transaction.start pkg
    transaction.install_link pkg file2 "$tgt_dir/link1" "$(id -u)" "$(id -g)"
    transaction.commit pkg
    assert_equals 0 $?
    transaction.purge_leftovers pkg
    assert_equals 0 $?

    # new link correctly installed
    assert "[[ -L '$tgt_dir/link1' ]]"
    assert "[[ '$tgt_dir/link1' -ef file2 ]]"

    # db is not affected by foreign changes
    local -A db=()
    db.load "$BDM_DB_DIR/pkg.db" db
    assert_equals 2 "${#db[@]}"
    local -a record_defs=()
    transaction.db_non_meta_records db record_defs
    assert_equals 1 "${#record_defs[@]}"

    local -A record="${record_defs[*]}"
    assert_equals 1 "${record[id]}"
    assert_equals "file2" "${record[source]}"
    assert_equals "$(realpath -s "$tgt_dir/link1")" "${record[target]}"
    assert_equals 'link' "${record[type]}"
} 1>&"$_OUT"

# foreign file modification to installed file should not break next installation
test_install_resilience_to_foreign_modification() {
    # copy file1 -> file_copy
    transaction.start pkg
    transaction.install_copy pkg file1 "$tgt_dir/copy1" "$(id -u)" "$(id -g)" 755
    assert_equals 0 $?
    transaction.commit pkg

    # file correctly installed
    assert "[[ -f '$tgt_dir/copy1' ]]"
    assert_no_diff file1 "$tgt_dir/copy1"

    local -A db=()
    db.load "$BDM_DB_DIR/pkg.db" db
    __old_db="$(declare -p db)"

    # Make foreign change 1 ---------------------------------------------------
    echo "some modifications" >>"$tgt_dir/copy1"

    # copy file1 -> file_copy again
    local stderr
    transaction.start pkg

    exec 3<> <(:)
    transaction.install_copy pkg file1 "$tgt_dir/copy1" "$(id -u)" "$(id -g)" 755 2>&3 >/dev/null
    assert_not_equals 0 $?
    read -r -t1 -u3 stderr
    exec 3>&-
    assert_matches '.*modified externally.*' "$stderr"

    transaction.rollback pkg
    assert_equals 0 $?

    # db should remain unchanged after rollback
    local -A db=()
    db.load "$BDM_DB_DIR/pkg.db" db
    __new_db="$(declare -p db)"
    assert_equals "$__old_db" "$__new_db"

    local -a record_defs=()
    transaction.db_non_meta_records db record_defs
    assert_equals 1 "${#record_defs[@]}"

    local -A record="${record_defs[*]}"
    assert_equals 1 "${record[id]}"
    assert_equals "file1" "${record[source]}"
    assert_equals "$(realpath -s "$tgt_dir/copy1")" "${record[target]}"
    assert_equals 'file' "${record[type]}"

    # Cache should remain unchanged after rollback
    assert "[[ -n '${record[src_cache]}' ]]"
    assert "[[ -n '${record[tgt_cache]}' ]]"
    assert_no_diff file1 "$BDM_PERSIST_DIR/pkg/${record[src_cache]}"
    assert_no_diff <(head -n -1 "$tgt_dir/copy1") "$BDM_PERSIST_DIR/pkg/${record[tgt_cache]}"
} 1>&"$_OUT"

# installation on a existing file that is not inside the db should fail
test_install_over_foreign_file() {
    local content="this is an existing file"
    echo "$content" >>"$tgt_dir/copy"

    # copy file1 -> file_copy again
    transaction.start pkg
    exec 3<> <(:)
    transaction.install_copy pkg file1 "$tgt_dir/copy" "$(id -u)" "$(id -g)" 755 2>&3 >/dev/null
    assert_not_equals 0 $?
    read -r -t1 -u3 stderr
    exec 3>&-

    # Should complain that the file is not managed
    assert_matches '.*not managed.*' "$stderr"

    transaction.rollback pkg
    assert_equals 0 $?

    # No db should be saved
    assert_fail "[[ -f '$BDM_DB_DIR/pkg.db' ]]"

    # Tgt file shouldn't be changed
    assert_equals "$content" "$(cat "$tgt_dir/copy")"
} 1>&"$_OUT"

# if db accidentally removed, existing installation
# should not be affected in the next round
test_install_resilience_to_db_removal() {
    # do a base installation
    transaction.start pkg
    transaction.install_link pkg file1 "$tgt_dir/link" "$(id -u)" "$(id -g)"
    transaction.install_copy pkg file2 "$tgt_dir/copy" "$(id -u)" "$(id -g)" 644
    transaction.commit pkg

    # file correctly installed
    assert "[[ -L '$tgt_dir/link' ]]"
    assert "[[ '$tgt_dir/link' -ef file1 ]]"
    assert "[[ -f '$tgt_dir/copy' ]]"
    assert_no_diff file2 "$tgt_dir/copy"

    # remove db
    rm "$BDM_DB_DIR/pkg.db"
    assert_fail "[[ -f $BDM_DB_DIR/pkg.db ]]"

    # install again
    transaction.start pkg
    transaction.install_link pkg file1 "$tgt_dir/link" "$(id -u)" "$(id -g)"
    transaction.install_copy pkg file2 "$tgt_dir/copy" "$(id -u)" "$(id -g)" 644
    transaction.commit pkg
    assert_equals 0 $?
    transaction.purge_leftovers pkg
    assert_equals 0 $?

    # file still correctly installed
    assert "[[ -L '$tgt_dir/link' ]]"
    assert "[[ '$tgt_dir/link' -ef file1 ]]"
    assert "[[ -f '$tgt_dir/copy' ]]"
    assert_no_diff file2 "$tgt_dir/copy"

    # new records correctly added to db
    local -A db=()
    db.load "$BDM_DB_DIR/pkg.db" db
    assert_equals 3 "${#db[@]}"

    # Old cache cleared
    assert_equals 4 "$(ls "$BDM_PERSIST_DIR/pkg" | wc -l)"
} 1>&"$_OUT" 2>&1

test_uninstall() {
    transaction.start pkg
    transaction.install_link pkg file1 "$tgt_dir/link1" "$(id -u)" "$(id -g)"
    transaction.install_copy pkg file2 "$tgt_dir/file2" "$(id -u)" "$(id -g)" 755
    transaction.install_copy pkg dir1 "$tgt_dir/dir1" "$(id -u)" "$(id -g)" 755
    transaction.install_template pkg tpl1 "$tgt_dir/rendered1" "$(id -u)" "$(id -g)" 755
    transaction.commit pkg
    assert_equals 0 $?

    # Targets installed
    assert "[[ '$tgt_dir/link1' -ef file1 ]]"
    assert_no_diff file2 "$tgt_dir/file2"
    assert "[[ -d '$tgt_dir/dir1' ]]"
    assert "[[ -f '$tgt_dir/rendered1' ]]"

    # Uninstall everything
    transaction.start pkg
    transaction.uninstall pkg
    assert_equals 0 $?

    # Targets removed
    assert_fail "[[ -e '$tgt_dir/link1' ]]"
    assert_fail "[[ -e '$tgt_dir/file2' ]]"
    assert_fail "[[ -e '$tgt_dir/dir1' ]]"
    assert_fail "[[ -e '$tgt_dir/rendered1' ]]"

    # Commit uninstallation
    transaction.commit pkg
    assert_equals 0 $?

    # Persist files and db removed
    assert_fail "[[ -f $BDM_DB_DIR/pkg.db ]]"
    assert_fail "[[ -d $BDM_PERSIST_DIR/pkg ]]"
} 1>&"$_OUT"

test_uninstall_removed_src() {
    transaction.start pkg
    transaction.install_link pkg file1 "$tgt_dir/link1" "$(id -u)" "$(id -g)"
    transaction.install_copy pkg file2 "$tgt_dir/file2" "$(id -u)" "$(id -g)" 755
    transaction.install_copy pkg dir1 "$tgt_dir/dir1" "$(id -u)" "$(id -g)" 755
    transaction.install_template pkg tpl1 "$tgt_dir/rendered1" "$(id -u)" "$(id -g)" 755
    transaction.commit pkg
    assert_equals 0 $?

    # Targets installed
    assert "[[ '$tgt_dir/link1' -ef file1 ]]"
    assert_no_diff file2 "$tgt_dir/file2"
    assert "[[ -d '$tgt_dir/dir1' ]]"
    assert "[[ -f '$tgt_dir/rendered1' ]]"

    # Remove source files
    rm -rf file1 file2 dir1 tpl1
    transaction.start pkg
    transaction.uninstall pkg
    assert_equals 0 $?
    transaction.commit pkg
    assert_equals 0 $?

    # target removed
    assert_fail "[[ -L '$tgt_dir/link1' ]]"
    assert_fail "[[ -e '$tgt_dir/file2' ]]"
    assert_fail "[[ -e '$tgt_dir/dir1' ]]"
    assert_fail "[[ -e '$tgt_dir/rendered1' ]]"
} 1>&"$_OUT"

test_uninstall_rollback() {
    transaction.start pkg
    transaction.install_link pkg file1 "$tgt_dir/link1" "$(id -u)" "$(id -g)"
    transaction.install_copy pkg file2 "$tgt_dir/file2" "$(id -u)" "$(id -g)" 755
    transaction.install_copy pkg dir1 "$tgt_dir/dir1" "$(id -u)" "$(id -g)" 755
    transaction.install_template pkg tpl1 "$tgt_dir/rendered1" "$(id -u)" "$(id -g)" 755
    transaction.commit pkg
    assert_equals 0 $?

    # Targets installed
    assert "[[ '$tgt_dir/link1' -ef file1 ]]"
    assert_no_diff file2 "$tgt_dir/file2"
    assert "[[ -d '$tgt_dir/dir1' ]]"
    assert "[[ -f '$tgt_dir/rendered1' ]]"

    echo "some spice" >>"$tgt_dir/rendered1"

    # Uninstall everything
    transaction.start pkg
    transaction.uninstall pkg
    assert_not_equals 0 $?

    # Rollback uninstallation
    transaction.rollback pkg
    assert_equals 0 $?

    # Targets remains installed
    assert "[[ '$tgt_dir/link1' -ef file1 ]]"
    assert_no_diff file2 "$tgt_dir/file2"
    assert "[[ -d '$tgt_dir/dir1' ]]"
    assert "[[ -f '$tgt_dir/rendered1' ]]"
} 1>&"$_OUT"

test_purge() {
    transaction.start pkg
    transaction.install_link pkg file1 "$tgt_dir/link1" "$(id -u)" "$(id -g)"
    transaction.install_copy pkg file2 "$tgt_dir/file2" "$(id -u)" "$(id -g)" 755
    transaction.install_copy pkg dir1 "$tgt_dir/dir1" "$(id -u)" "$(id -g)" 755
    transaction.install_template pkg tpl1 "$tgt_dir/rendered1" "$(id -u)" "$(id -g)" 755
    transaction.commit pkg
    assert_equals 0 $?

    # targets installed
    assert "[[ '$tgt_dir/link1' -ef file1 ]]"
    assert_no_diff file2 "$tgt_dir/file2"
    assert "[[ -d '$tgt_dir/dir1' ]]"
    assert "[[ -f '$tgt_dir/rendered1' ]]"

    # record correctly added to db
    local -A db=()
    db.load "$BDM_DB_DIR/pkg.db" db
    assert_equals 5 "${#db[@]}"
    assert_equals 7 "$(ls "$BDM_PERSIST_DIR/pkg" | wc -l)"

    # Start second transaction with only one file installed -------------------
    transaction.start pkg
    transaction.install_link pkg file1 "$tgt_dir/link1" "$(id -u)" "$(id -g)"
    transaction.commit pkg
    assert_equals 0 $?

    # Purge leftovers
    transaction.purge_leftovers pkg
    assert_equals 0 $?

    # Targets removed
    assert "[[ -L '$tgt_dir/link1' ]]"
    assert "[[ '$tgt_dir/link1' -ef file1 ]]"
    assert_fail "[[ -e '$tgt_dir/file2' ]]"
    assert_fail "[[ -e '$tgt_dir/dir1' ]]"
    assert_fail "[[ -e '$tgt_dir/rendered1' ]]"

    # Record correctly added to db
    local -A db=()
    db.load "$BDM_DB_DIR/pkg.db" db
    assert_equals 2 "${#db[@]}"

    # Persist files correctly removed
    assert_equals 3 "$(ls "$BDM_PERSIST_DIR/pkg" | wc -l)"
} 1>&"$_OUT"

test_purge_preserve_new_files() {
    # Install directory
    transaction.start pkg
    transaction.install_link pkg dir1 "$tgt_dir/dir1" "$(id -u)" "$(id -g)"
    transaction.commit pkg
    assert_equals 0 $?

    assert "[[ -d '$tgt_dir/dir1' ]]"
    assert "[[ '$tgt_dir/dir1' -ef dir1 ]]"
    assert_fail "[[ -f '$tgt_dir/dir1/file1' ]]"

    # Install file inside the directory, and remove the directory itself
    transaction.start pkg
    transaction.install_copy pkg file1 "$tgt_dir/dir1/file1" "$(id -u)" "$(id -g)" 755
    transaction.commit pkg
    assert_equals 0 $?

    transaction.purge_leftovers pkg
    assert_equals 0 $?

    assert "[[ -f '$tgt_dir/dir1/file1' ]]"
    assert_no_diff file1 "$tgt_dir/dir1/file1"
} 1>&"$_OUT"

# A new target that only shares a name prefix with a leftover dir (dir1 vs
# dir1x) doesn't keep the dir
test_purge_dir_name_prefix() {
    transaction.start pkg
    transaction.install_link pkg dir1 "$tgt_dir/dir1" "$(id -u)" "$(id -g)"
    transaction.commit pkg

    transaction.start pkg
    transaction.install_copy pkg file1 "$tgt_dir/dir1x" "$(id -u)" "$(id -g)"
    transaction.commit pkg
    transaction.purge_leftovers pkg
    assert_equals 0 $?

    assert "[[ ! -e '$tgt_dir/dir1' && ! -L '$tgt_dir/dir1' ]]"
    assert_no_diff file1 "$tgt_dir/dir1x"
} 1>&"$_OUT"

# Removing targets removes the (empty) parent dirs that bdm created for them,
# but never dirs that existed before
test_remove_created_parent_dirs() {
    mkdir -p "$tgt_dir/user"
    transaction.start pkg
    transaction.install_copy pkg file1 "$tgt_dir/a/b/f1" "$(id -u)" "$(id -g)"
    transaction.install_copy pkg file2 "$tgt_dir/a/f2" "$(id -u)" "$(id -g)"
    transaction.install_copy pkg file1 "$tgt_dir/user/f1" "$(id -u)" "$(id -g)"
    transaction.commit pkg
    assert_equals 0 $?

    # Reinstall without a/b/f1: a/b goes, a stays (f2 is still in it)
    transaction.start pkg
    transaction.install_copy pkg file2 "$tgt_dir/a/f2" "$(id -u)" "$(id -g)"
    transaction.install_copy pkg file1 "$tgt_dir/user/f1" "$(id -u)" "$(id -g)"
    transaction.commit pkg
    transaction.purge_leftovers pkg
    assert_equals 0 $?
    assert "[[ ! -e '$tgt_dir/a/b' && -f '$tgt_dir/a/f2' ]]"

    # Uninstall: a (created by an earlier transaction) goes, user stays
    transaction.start pkg
    transaction.uninstall pkg
    transaction.commit pkg
    assert_equals 0 $?
    assert "[[ ! -e '$tgt_dir/a' ]]"
    assert "[[ -d '$tgt_dir/user' && ! -e '$tgt_dir/user/f1' ]]"
    assert "[[ -d '$tgt_dir' ]]"

    # Forced uninstall too; a dir that is not empty stays
    transaction.start pkg
    transaction.install_copy pkg file1 "$tgt_dir/c/d/f1" "$(id -u)" "$(id -g)"
    transaction.commit pkg
    echo other >|"$tgt_dir/c/other"
    transaction.start pkg
    transaction.uninstall pkg true
    transaction.commit pkg
    assert_equals 0 $?
    assert "[[ ! -e '$tgt_dir/c/d' && -f '$tgt_dir/c/other' ]]"
    rm -rf "${tgt_dir:?}/c" "${tgt_dir:?}/user"

    # Rolled back installs remove the dirs they created
    transaction.start pkg
    transaction.install_copy pkg file1 "$tgt_dir/e/f1" "$(id -u)" "$(id -g)"
    transaction.rollback pkg
    assert "[[ ! -e '$tgt_dir/e' ]]"
} 1>&"$_OUT"

# If file is removed by user, subsequent removal by bdm should still work
test_purge_resilience_to_foreign_remove() {
    transaction.start pkg
    transaction.install_link pkg file1 "$tgt_dir/link1" "$(id -u)" "$(id -g)"
    transaction.install_copy pkg file2 "$tgt_dir/copy2" "$(id -u)" "$(id -g)" 755
    transaction.install_template pkg tpl1 "$tgt_dir/rendered1" "$(id -u)" "$(id -g)" 755
    transaction.commit pkg
    assert_equals 0 $?

    # verify installation
    assert "[[ -L '$tgt_dir/link1' ]]"
    assert "[[ -f '$tgt_dir/copy2' ]]"
    assert "[[ -f '$tgt_dir/rendered1' ]]"

    # manual removal
    unlink "$tgt_dir/link1"
    rm "$tgt_dir/copy2"
    rm "$tgt_dir/rendered1"

    # verify removal
    assert_fail "[[ -L '$tgt_dir/link1' ]]"
    assert_fail "[[ -f '$tgt_dir/copy2' ]]"
    assert_fail "[[ -f '$tgt_dir/rendered1' ]]"

    transaction.start pkg
    transaction.commit pkg
    assert_equals 0 $?
    transaction.purge_leftovers pkg
    assert_equals 0 $?

    # record correctly removed
    assert_fail "[[ -f $BDM_DB_DIR/pkg.db ]]"
    assert_fail "[[ -d $BDM_PERSIST_DIR/pkg ]]"
} 1>&"$_OUT" 2>&1

# if file is changed by user, subsequent removal by bdm should only remove
# records in db, as we should not always respect user's change
test_purge_resilience_to_foreign_change() {
    transaction.start pkg
    transaction.install_copy pkg file1 "$tgt_dir/copy1" "$(id -u)" "$(id -g)" 755
    transaction.commit pkg

    # Cache correctly installed
    assert_equals 3 "$(ls "$BDM_PERSIST_DIR/pkg" | wc -l)"

    # change file content
    echo "some spice" >>"$tgt_dir/copy1"
    old_content="$(cat "$tgt_dir/copy1")"

    # remove the installation
    transaction.start pkg
    transaction.commit pkg

    # file remains unchanged
    local stderr=''
    exec 3<> <(:)
    transaction.purge_leftovers pkg 2>&3
    assert_equals 0 $?
    read -r -t1 -u3 stderr
    exec 3>&-

    assert_matches '.*modified externally.*' "$stderr"
    assert_equals "$old_content" "$(cat "$tgt_dir/copy1")"

    # db and persist correctly removed
    assert_fail "[[ -f $BDM_DB_DIR/pkg.db ]]"
    assert_fail "[[ -d $BDM_PERSIST_DIR/pkg ]]"
} 1>&"$_OUT"

# if db accidentally removed, removal should not be affected in the next round
test_purge_resilience_to_db_removal() {
    transaction.start pkg
    transaction.install_copy pkg file1 "$tgt_dir/copy1" "$(id -u)" "$(id -g)" 755
    transaction.commit pkg
    assert_equals 0 $?

    # remove db
    rm "$BDM_DB_DIR/pkg.db"
    assert_fail "[[ -f $BDM_DB_DIR/pkg.db ]]"

    # remove the installation
    transaction.start pkg
    transaction.commit pkg
    transaction.purge_leftovers pkg
    assert_equals 0 $?

    # file removed
    assert "[[ -f '$tgt_dir/copy1' ]]"

    # db remain removed
    assert_fail "[[ -f $BDM_DB_DIR/pkg.db ]]"
} 1>&"$_OUT"

test_rollback_to_empty_state() {
    transaction.start pkg
    transaction.install_copy pkg file1 "$tgt_dir/copy1" "$(id -u)" "$(id -g)" 755
    assert_equals 0 $?

    local stderr=''
    exec 3<> <(:)
    transaction.install_copy pkg file2 "/copy2" "$(id -u)" "$(id -g)" 755 2>&3
    assert_not_equals 0 $?
    read -r -t1 -u3 stderr
    exec 3>&-
    assert_matches '.*Permission denied.*' "$stderr"

    # Rollback should succeed
    transaction.rollback pkg
    assert_equals 0 $?

    # Everything should return to the original state
    assert_fail "[[ -f '$tgt_dir/copy1' ]]"
} 1>&"$_OUT"

test_rollback_installed_file() {
    # First pass install
    transaction.start pkg
    transaction.install_copy pkg file1 "$tgt_dir/copy1" "$(id -u)" "$(id -g)" 755
    transaction.commit pkg
    assert_equals 0 $?

    # Change file1 content
    local original_file1_content=''
    original_file1_content="$(cat file1)"
    echo "Some spice" >>file1

    local -A db=()
    db.load "$BDM_DB_DIR/pkg.db" db
    local old_db_content="${db[*]}"

    # Second pass install
    transaction.start pkg
    transaction.install_copy pkg file1 "$tgt_dir/copy1" "$(id -u)" "$(id -g)" 755
    assert_equals 0 $?
    # Install file2 should fail due to permission
    local stderr=''
    exec 3<> <(:)
    transaction.install_copy pkg file2 "/copy2" "$(id -u)" "$(id -g)" 755 2>&3
    assert_not_equals 0 $?
    read -r -t1 -u3 stderr
    exec 3>&-
    assert_matches '.*Permission denied.*' "$stderr"

    # Rollback should succeed
    transaction.rollback pkg
    assert_equals 0 $?

    # Everything should return to the original state
    assert "[[ -f '$tgt_dir/copy1' ]]"
    assert_equals "$original_file1_content" "$(cat "$tgt_dir/copy1")"

    local -A db=()
    db.load "$BDM_DB_DIR/pkg.db" db
    local new_db_content="${db[*]}"
    assert_equals "$old_db_content" "$new_db_content"
} 1>&"$_OUT" 2>&1

test_rollback_installed_link() {
    # First pass install
    transaction.start pkg
    transaction.install_link pkg file1 "$tgt_dir/tgt1" "$(id -u)" "$(id -g)"
    transaction.commit pkg
    assert_equals 0 $?

    # Link correctly installed
    assert "[[ -L '$tgt_dir/tgt1' && '$tgt_dir/tgt1' -ef file1 ]]"

    # Second pass install
    transaction.start pkg
    transaction.install_copy pkg file1 "$tgt_dir/tgt1" "$(id -u)" "$(id -g)" 755
    assert_equals 0 $?
    assert_no_diff file1 "$tgt_dir/tgt1"

    # Install file2 should fail due to permission
    local stderr=''
    exec 3<> <(:)
    transaction.install_copy pkg file2 "/copy2" "$(id -u)" "$(id -g)" 755 2>&3
    assert_not_equals 0 $?
    read -r -t1 -u3 stderr
    exec 3>&-
    assert_matches '.*Permission denied.*' "$stderr"

    # Rollback should succeed
    transaction.rollback pkg
    assert_equals 0 $?

    # Everything should return to the original state
    assert "[[ -L '$tgt_dir/tgt1' && '$tgt_dir/tgt1' -ef file1 ]]"
} 1>&"$_OUT" 2>&1

test_rollback_installed_dir() {
    # First pass install
    transaction.start pkg
    transaction.install_link pkg dir1 "$tgt_dir/copy1" "$(id -u)" "$(id -g)"
    transaction.commit pkg
    assert_equals 0 $?

    # Change file1 content
    assert "[[ -d '$tgt_dir/copy1' ]]"
    assert_no_diff dir1 "$tgt_dir/copy1"

    # Second pass install
    transaction.start pkg
    transaction.install_copy pkg file1 "$tgt_dir/copy1" "$(id -u)" "$(id -g)" 755
    assert_equals 0 $?
    # Install file2 should fail due to permission
    local stderr=''
    exec 3<> <(:)
    transaction.install_copy pkg file2 "/copy2" "$(id -u)" "$(id -g)" 755 2>&3
    assert_not_equals 0 $?
    read -r -t1 -u3 stderr
    exec 3>&-
    assert_matches '.*Permission denied.*' "$stderr"

    # Rollback should succeed
    transaction.rollback pkg
    assert_equals 0 $?

    # Everything should return to the original state
    assert "[[ -d '$tgt_dir/copy1' ]]"
    assert_no_diff dir1 "$tgt_dir/copy1"
} 1>&"$_OUT" 2>&1

test_rollback_installed_template() {
    # First pass install
    transaction.start pkg
    transaction.install_template pkg tpl1 "$tgt_dir/rendered1" "$(id -u)" "$(id -g)" 755
    transaction.commit pkg
    assert_equals 0 $?

    # Change file1 content
    assert "[[ -f '$tgt_dir/rendered1' ]]"
    # Change file1 content
    local original_rendered_content=''
    original_rendered_content="$(cat "$tgt_dir/rendered1")"
    echo "Some spice" >>"tpl1"

    # Second pass install
    transaction.start pkg
    transaction.install_copy pkg file1 "$tgt_dir/rendered1" "$(id -u)" "$(id -g)" 755
    assert_equals 0 $?
    assert_not_equals "$original_file1_content" "$(cat "$tgt_dir/rendered1")"

    # Install file2 should fail due to permission
    local stderr=''
    exec 3<> <(:)
    transaction.install_copy pkg file2 "/copy2" "$(id -u)" "$(id -g)" 755 2>&3
    assert_not_equals 0 $?
    read -r -t1 -u3 stderr
    exec 3>&-
    assert_matches '.*Permission denied.*' "$stderr"

    # Rollback should succeed
    transaction.rollback pkg
    assert_equals 0 $?

    # Everything should return to the original state
    assert "[[ -f '$tgt_dir/rendered1' ]]"
    assert_equals "$original_rendered_content" "$(cat "$tgt_dir/rendered1")"
} 1>&"$_OUT" 2>&1

test_install_file_managed_by_other_packages() {
    # First pass install
    transaction.start pkg
    transaction.install_link pkg file1 "$tgt_dir/tgt1" "$(id -u)" "$(id -g)"
    transaction.commit pkg
    assert_equals 0 $?

    # Copy to another package
    cd .. && cp -r pkg pkg2 && cd pkg2

    __test_install() {
        local stderr=''
        exec 3<> <(:)
        transaction.start pkg2
        "$@" 2>&3
        assert_not_equals 0 $?
        read -r -t1 -u3 stderr
        assert_matches '.*already managed by.*pkg.*' "$stderr"
        exec 3>&-
    }

    __test_install transaction.install_link pkg2 file1 "$tgt_dir/tgt1" "$(id -u)" "$(id -g)"
    __test_install transaction.install_copy pkg2 file1 "$tgt_dir/tgt1" "$(id -u)" "$(id -g)" 755

    # Forced install or backup install should also fail
    __test_install transaction.install_copy pkg2 file1 "$tgt_dir/tgt1" "$(id -u)" "$(id -g)" 755 -1
    __test_install transaction.install_copy pkg2 file1 "$tgt_dir/tgt1" "$(id -u)" "$(id -g)" 755 2

    unset -f __test_install
} 1>&"$_OUT"

test_forced_install_over_not_managed_file() {
    # Create file in advance
    echo "some random text" >|"$tgt_dir/tgt1"

    # Non-forced install should fail
    transaction.start pkg
    transaction.install_link pkg file1 "$tgt_dir/tgt1" "$(id -u)" "$(id -g)"
    assert_not_equals 0 $?

    # forced install should succeed
    transaction.start pkg
    transaction.install_link pkg file1 "$tgt_dir/tgt1" "$(id -u)" "$(id -g)" -1
    assert_equals 0 $?
    transaction.commit pkg
    assert_no_diff file1 "$tgt_dir/tgt1"
} 1>&"$_OUT" 2>&1

test_forced_install_over_changed_file() {
    transaction.start pkg
    transaction.install_copy pkg file1 "$tgt_dir/tgt1" "$(id -u)" "$(id -g)" 755
    assert_equals 0 $?
    transaction.commit pkg
    assert_no_diff file1 "$tgt_dir/tgt1"

    # Change the target file
    echo "some spice" >>"$tgt_dir/tgt1"

    # Non-forced install should fail
    transaction.start pkg
    transaction.install_copy pkg file1 "$tgt_dir/tgt1" "$(id -u)" "$(id -g)" 644
    assert_not_equals 0 $?

    # Forced install should succeed
    transaction.start pkg
    transaction.install_copy pkg file1 "$tgt_dir/tgt1" "$(id -u)" "$(id -g)" 644 -1
    assert_equals 0 $?
    transaction.commit pkg
    assert_equals 0 $?
    assert_no_diff file1 "$tgt_dir/tgt1"

    # Subsequent install should succeed
    transaction.start pkg
    transaction.install_link pkg file1 "$tgt_dir/tgt1" "$(id -u)" "$(id -g)"
    assert_equals 0 $?
    transaction.commit pkg
    assert_equals 0 $?
    assert "[[ -L '$tgt_dir/tgt1' && file1 -ef '$tgt_dir/tgt1' ]]"
} 1>&"$_OUT" 2>&1

test_forced_install_rollback() {
    echo "some cat" >>"$tgt_dir/tgt1"
    echo "some dog" >>"$tgt_dir/tgt2"

    transaction.start pkg
    # This one should be forced overwritten
    transaction.install_copy pkg file1 "$tgt_dir/tgt1" "$(id -u)" "$(id -g)" 644 -1
    assert_equals 0 $?
    # This one should fail
    transaction.install_copy pkg file2 "$tgt_dir/tgt2" "$(id -u)" "$(id -g)" 644
    assert_not_equals 0 $?
    # Rollback
    transaction.rollback pkg
    assert_equals 0 $?

    # Rollback should restore the original file
    assert "[[ -f '$tgt_dir/tgt1' ]]"
    assert_equals "some cat" "$(cat "$tgt_dir/tgt1")"
} 1>&"$_OUT"

# A forcibly replaced managed target that was modified is restored as it was
test_forced_install_managed_rollback() {
    transaction.start pkg
    transaction.install_copy pkg file1 "$tgt_dir/tgt1" "$(id -u)" "$(id -g)" 644
    assert_equals 0 $?
    transaction.commit pkg
    echo "modified" >>"$tgt_dir/tgt1"
    echo "some dog" >>"$tgt_dir/tgt2"

    transaction.start pkg
    transaction.install_copy pkg file1 "$tgt_dir/tgt1" "$(id -u)" "$(id -g)" 644 -1
    assert_equals 0 $?
    assert_no_diff file1 "$tgt_dir/tgt1"
    # This one should fail
    transaction.install_copy pkg file2 "$tgt_dir/tgt2" "$(id -u)" "$(id -g)" 644
    assert_not_equals 0 $?
    transaction.rollback pkg
    assert_equals 0 $?
    assert_no_diff <(cat file1 && echo modified) "$tgt_dir/tgt1"
} 1>&"$_OUT" 2>&1

test_forced_uninstall() {
    transaction.start pkg
    transaction.install_copy pkg file1 "$tgt_dir/tgt1" "$(id -u)" "$(id -g)" 644
    transaction.install_copy pkg file2 "$tgt_dir/tgt2" "$(id -u)" "$(id -g)" 644
    transaction.commit pkg
    echo "modified" >>"$tgt_dir/tgt2"

    # Not forced: fails on the modified target
    transaction.start pkg
    transaction.uninstall pkg
    assert_not_equals 0 $?
    transaction.rollback pkg

    # Forced, rolled back: restored as they were
    transaction.start pkg
    transaction.uninstall pkg true
    assert_equals 0 $?
    assert_fail "[[ -e '$tgt_dir/tgt1' || -e '$tgt_dir/tgt2' ]]"
    transaction.rollback pkg
    assert_equals 0 $?
    assert_no_diff file1 "$tgt_dir/tgt1"
    assert_no_diff <(cat file2 && echo modified) "$tgt_dir/tgt2"

    # Forced, committed
    transaction.start pkg
    transaction.uninstall pkg true
    assert_equals 0 $?
    transaction.commit pkg
    transaction.purge_leftovers pkg true
    assert_fail "[[ -e '$tgt_dir/tgt1' || -e '$tgt_dir/tgt2' ]]"
    assert_fail "[[ -f '$BDM_DB_DIR/pkg.db' ]]"
} 1>&"$_OUT" 2>&1

test_backup_not_managed_file() {
    # Create file in advance
    echo "some random text" >|"$tgt_dir/tgt1"

    # Non-forced install should fail
    transaction.start pkg
    transaction.install_link pkg file1 "$tgt_dir/tgt1" "$(id -u)" "$(id -g)"
    assert_not_equals 0 $?

    # forced install should succeed
    transaction.start pkg
    transaction.install_copy pkg file1 "$tgt_dir/tgt1" "$(id -u)" "$(id -g)" 644 2
    assert_equals 0 $?
    transaction.commit pkg
    assert_no_diff file1 "$tgt_dir/tgt1"

    assert "[[ -f '$tgt_dir/tgt1.bdm_bak.1' ]]"
    assert_no_diff <(echo "some random text") "$tgt_dir/tgt1.bdm_bak.1"

    echo "cat + dog = fox" >|"$tgt_dir/tgt1"

    # forced install should succeed
    transaction.start pkg
    transaction.install_copy pkg file1 "$tgt_dir/tgt1" "$(id -u)" "$(id -g)" 755 2
    assert_equals 0 $?
    transaction.commit pkg
    assert_no_diff file1 "$tgt_dir/tgt1"

    assert "[[ -f '$tgt_dir/tgt1.bdm_bak.1' ]]"
    assert_no_diff <(echo "some random text") "$tgt_dir/tgt1.bdm_bak.1"
    assert "[[ -f '$tgt_dir/tgt1.bdm_bak.2' ]]"
    assert_no_diff <(echo "cat + dog = fox") "$tgt_dir/tgt1.bdm_bak.2"
} 1>&"$_OUT" 2>&1

test_backup_changed_file() {
    transaction.start pkg
    transaction.install_copy pkg file1 "$tgt_dir/tgt1" "$(id -u)" "$(id -g)" 755
    assert_equals 0 $?
    transaction.commit pkg
    assert_no_diff file1 "$tgt_dir/tgt1"

    # Change the target file
    echo "some salt" >|"$tgt_dir/tgt1"

    # forced install should succeed
    transaction.start pkg
    transaction.install_copy pkg file1 "$tgt_dir/tgt1" "$(id -u)" "$(id -g)" 644 2
    assert_equals 0 $?
    transaction.commit pkg
    assert_no_diff file1 "$tgt_dir/tgt1"

    assert "[[ -f '$tgt_dir/tgt1.bdm_bak.1' ]]"
    assert_no_diff <(echo "some salt") "$tgt_dir/tgt1.bdm_bak.1"

    # Change the target file
    echo "some pepper" >|"$tgt_dir/tgt1"

    # forced install should succeed
    transaction.start pkg
    transaction.install_copy pkg file1 "$tgt_dir/tgt1" "$(id -u)" "$(id -g)" 644 2
    assert_equals 0 $?
    transaction.commit pkg
    assert_no_diff file1 "$tgt_dir/tgt1"

    assert "[[ -f '$tgt_dir/tgt1.bdm_bak.1' ]]"
    assert_no_diff <(echo "some salt") "$tgt_dir/tgt1.bdm_bak.1"
    assert "[[ -f '$tgt_dir/tgt1.bdm_bak.2' ]]"
    assert_no_diff <(echo "some pepper") "$tgt_dir/tgt1.bdm_bak.2"

    # Change the target file
    echo "some paprika" >|"$tgt_dir/tgt1"

    # forced install should succeed
    transaction.start pkg
    transaction.install_copy pkg file1 "$tgt_dir/tgt1" "$(id -u)" "$(id -g)" 755 2
    assert_equals 0 $?
    transaction.commit pkg
    assert_no_diff file1 "$tgt_dir/tgt1"

    # backup should conform the limit
    assert_fail "[[ -f '$tgt_dir/tgt.bdm_bak.3' ]]"

    assert "[[ -f '$tgt_dir/tgt1.bdm_bak.1' ]]"
    assert_no_diff <(echo "some pepper") "$tgt_dir/tgt1.bdm_bak.1"
    assert "[[ -f '$tgt_dir/tgt1.bdm_bak.2' ]]"
    assert_no_diff <(echo "some paprika") "$tgt_dir/tgt1.bdm_bak.2"
} 1>&"$_OUT" 2>&1

test_backup_user_file_in_root_dir() {
    # A user-owned file inside a root-owned directory (e.g. /etc/pacman.conf
    # owned by the user): the backup and removal need root even though the
    # file itself is ours
    local ro_dir="$tgt_dir/ro_dir"
    sudo mkdir -p "$ro_dir" && sudo chown 0:0 "$ro_dir" && sudo chmod 755 "$ro_dir"
    echo "user text" | sudo tee "$ro_dir/tgt1" >/dev/null
    sudo chown "$(id -u):$(id -g)" "$ro_dir/tgt1"

    transaction.start pkg
    transaction.install_copy pkg file1 "$ro_dir/tgt1" 0 0 644 2
    assert_equals 0 $?
    transaction.commit pkg
    assert_equals 0 $?
    assert_no_diff file1 "$ro_dir/tgt1"
    assert "[[ -f '$ro_dir/tgt1.bdm_bak.1' ]]"
    assert_no_diff <(echo "user text") "$ro_dir/tgt1.bdm_bak.1"

    # Rotating backups also works there
    sudo chown "$(id -u):$(id -g)" "$ro_dir/tgt1.bdm_bak.1"
    local text=""
    for text in "text 2" "text 3"; do
        echo "$text" | sudo tee "$ro_dir/tgt1" >/dev/null
        transaction.start pkg
        transaction.install_copy pkg file1 "$ro_dir/tgt1" 0 0 644 2
        assert_equals 0 $?
        transaction.commit pkg
    done
    assert_fail "[[ -e '$ro_dir/tgt1.bdm_bak.3' ]]"
    assert_no_diff <(echo "text 2") "$ro_dir/tgt1.bdm_bak.1"
    assert_no_diff <(echo "text 3") "$ro_dir/tgt1.bdm_bak.2"

    sudo rm -rf "${ro_dir:?}"
} 1>&"$_OUT" 2>&1

test_backup_rollback() {
    echo "some cat" >>"$tgt_dir/tgt1"
    echo "some dog" >>"$tgt_dir/tgt2"

    transaction.start pkg

    # This one should be forced overwritten
    transaction.install_copy pkg file1 "$tgt_dir/tgt1" "$(id -u)" "$(id -g)" 644 2
    assert_equals 0 $?
    # This one should fail
    transaction.install_copy pkg file2 "$tgt_dir/tgt2" "$(id -u)" "$(id -g)" 644
    assert_not_equals 0 $?
    # Rollback
    transaction.rollback pkg
    assert_equals 0 $?

    # Rollback should restore the original file
    assert "[[ -f '$tgt_dir/tgt1' ]]"
    assert_equals "some cat" "$(cat "$tgt_dir/tgt1")"

    # Backup should be preserved
    assert "[[ -f '$tgt_dir/tgt1.bdm_bak.1' ]]"
} 1>&"$_OUT"

test_copy_file_with_filter() {
    transaction.start pkg
    transaction.install_copy pkg file1 "$tgt_dir/file1_copy" "$(id -u)" "$(id -g)" '' '' 'head -n 1'
    assert_equals 0 $?
    transaction.commit pkg

    # file correctly installed
    assert "[[ -f '$tgt_dir/file1_copy' ]]"
    assert_no_diff file1 "$tgt_dir/file1_copy"

    # If filtered contents unchanged, skip installation
    echo "Another line" >>"$tgt_dir/file1_copy"
    transaction.start pkg
    transaction.install_copy pkg file1 "$tgt_dir/file1_copy" "$(id -u)" "$(id -g)" '' '' 'head -n 1'
    assert_equals 0 $?
    transaction.commit pkg
    transaction.purge_leftovers pkg
    assert_equals "Another line" "$(tail -n 1 "$tgt_dir/file1_copy")"

    # If filtered contents unchanged, skip installation
    echo "Yet another line" >>file1
    transaction.start pkg
    transaction.install_copy pkg file1 "$tgt_dir/file1_copy" "$(id -u)" "$(id -g)" '' '' 'head -n 1'
    assert_equals 0 $?
    transaction.commit pkg
    transaction.purge_leftovers pkg
    assert_equals "Another line" "$(tail -n 1 "$tgt_dir/file1_copy")"

    # If filtered contents changed, proceed with installation
    echo "Modified line" >|"$tgt_dir/file1_copy"
    transaction.start pkg
    transaction.install_copy pkg file1 "$tgt_dir/file1_copy" "$(id -u)" "$(id -g)" '' '' 'head -n 1'
    assert_not_equals 0 $?
} 1>&"$_OUT" 2>&1

test_install_template_with_filter() {
    transaction.start pkg
    transaction.install_template pkg tpl1 "$tgt_dir/rendered1" "$(id -u)" "$(id -g)" 644 '' 'cut -d" " -f1'
    transaction.commit pkg

    assert "[[ -f '$tgt_dir/rendered1' ]]"
    assert_equals "A=1 B=42" "$(cat "$tgt_dir/rendered1")"

    # If filtered contents unchanged, skip installation
    echo "A=1 B=9999" >|"$tgt_dir/rendered1"
    transaction.start pkg
    transaction.install_template pkg tpl1 "$tgt_dir/rendered1" "$(id -u)" "$(id -g)" 644 '' 'cut -d" " -f1'
    assert_equals 0 $?
    transaction.commit pkg
    transaction.purge_leftovers pkg

    assert "[[ -f '$tgt_dir/rendered1' ]]"
    assert_equals "A=1 B=9999" "$(cat "$tgt_dir/rendered1")"

    # If filtered contents unchanged, skip installation
    cat >|"$HOME/.config/bdm/bdmrc" <<ABC
CONF__pkg__b=99
CONF__pkg__a=1
ABC
    bdm.__read_rc_file '' true

    transaction.start pkg
    transaction.install_template pkg tpl1 "$tgt_dir/rendered1" "$(id -u)" "$(id -g)" 644 '' 'cut -d" " -f1'
    assert_equals 0 $?
    transaction.commit pkg
    transaction.purge_leftovers pkg

    assert "[[ -f '$tgt_dir/rendered1' ]]"
    assert_equals "A=1 B=9999" "$(cat "$tgt_dir/rendered1")"

    # If filtered contents change, proceed with installation
    cat >|"$HOME/.config/bdm/bdmrc" <<ABC
CONF__pkg__b=42
CONF__pkg__a=2
ABC
    bdm.__read_rc_file '' true

    transaction.start pkg
    transaction.install_template pkg tpl1 "$tgt_dir/rendered1" "$(id -u)" "$(id -g)" 644 '' 'cut -d" " -f1'
    assert_equals 0 $?
    transaction.commit pkg
    transaction.purge_leftovers pkg

    assert "[[ -f '$tgt_dir/rendered1' ]]"
    assert_equals "A=2 B=42" "$(cat "$tgt_dir/rendered1")"
} 1>&"$_OUT" 2>&1

test_filter_changes() {
    transaction.start pkg
    transaction.install_copy pkg file1 "$tgt_dir/file1_copy" "$(id -u)" "$(id -g)" '' '' 'head -n 1'
    assert_equals 0 $?
    transaction.commit pkg

    # file correctly installed
    assert "[[ -f '$tgt_dir/file1_copy' ]]"
    assert_no_diff file1 "$tgt_dir/file1_copy"

    # Test cached tgt file
    local -A db=()
    db.load "$BDM_DB_DIR/pkg.db" db
    local record_def=''
    transaction.db_non_meta_records db record_defs
    assert_equals 1 "${#record_defs[@]}"
    local -A record="${record_defs[*]}"
    assert_no_diff "$tgt_dir/file1_copy" "$BDM_PERSIST_DIR/pkg/${record[tgt_cache]}"

    # Only change the filter
    transaction.start pkg
    transaction.install_copy pkg file1 "$tgt_dir/file1_copy" "$(id -u)" "$(id -g)" '' '' 'head -n 2'
    assert_equals 0 $?
    transaction.commit pkg
    assert_equals 0 $?
    transaction.purge_leftovers pkg
    assert_equals 0 $?

    # Test cached tgt file
    local -A db=()
    db.load "$BDM_DB_DIR/pkg.db" db
    local record_def=''
    transaction.db_non_meta_records db record_defs
    assert_equals 1 "${#record_defs[@]}"
    local -A record="${record_defs[*]}"
    assert_no_diff "$tgt_dir/file1_copy" "$BDM_PERSIST_DIR/pkg/${record[tgt_cache]}"
    # DB always store the latest filter, even if the file is not changed
    assert_equals 'head -n 2' "${record[filter]}"

    # If filtered contents changed (with new filter), proceed with installation
    echo "New line" >>"file1"
    transaction.start pkg
    transaction.install_copy pkg file1 "$tgt_dir/file1_copy" "$(id -u)" "$(id -g)" '' '' 'head -n 2'
    assert_equals 0 $?
    transaction.commit pkg
    assert_equals 0 $?
    transaction.purge_leftovers pkg
    assert_equals 0 $?
    assert_equals "New line" "$(tail -n 1 "$tgt_dir/file1_copy")"

    # Make sure old tgt file is removed
    assert_fail "[[ -f '$BDM_PERSIST_DIR/pkg/${record[tgt_cache]}' ]]"
    local -A db=()
    db.load "$BDM_DB_DIR/pkg.db" db
    local record_def=''
    transaction.db_non_meta_records db record_defs
    assert_equals 1 "${#record_defs[@]}"
    local -A record="${record_defs[*]}"
    assert_no_diff "$tgt_dir/file1_copy" "$BDM_PERSIST_DIR/pkg/${record[tgt_cache]}"
    assert_equals 'head -n 2' "${record[filter]}"
} 1>&"$_OUT" 2>&1

# The filter of a directory selects which of its entries are compared
test_filter_directory() {
    cp -r dir1 "$tgt_dir/d"
    utils.compare_directories dir1 "$tgt_dir/d"
    assert_equals 0 $?
    # Hidden entries count
    echo x >|"$tgt_dir/d/.hidden"
    utils.compare_directories dir1 "$tgt_dir/d"
    assert_not_equals 0 $?
    utils.compare_directories dir1 "$tgt_dir/d" 'grep -v hidden'
    assert_equals 0 $?

    echo changed >|"$tgt_dir/d/dir2/file5"
    utils.compare_directories dir1 "$tgt_dir/d" 'grep -v hidden'
    assert_not_equals 0 $?
    utils.compare_directories dir1 "$tgt_dir/d" 'grep -v "hidden\|^dir2"'
    assert_equals 0 $?
    # Only the dir itself dropped: its entries still compared
    utils.compare_directories dir1 "$tgt_dir/d" 'grep -v "hidden\|^dir2$"'
    assert_not_equals 0 $?
    # A failing filter keeps all entries
    local err=''
    err="$(utils.compare_directories dir1 "$tgt_dir/d" 'false' 2>&1)"
    assert_not_equals 0 $?
    assert_matches ".*Filter 'false' on 'dir1' failed.*" "$err"

    # A view with the kept entries (and their parent dirs) only
    utils.filtered_dir_view "$tgt_dir/d" 'grep "file5\|file4"' "$tgt_dir/view"
    assert_equals 0 $?
    assert_equals "dir2 dir2/file5 file4" \
        "$(cd "$tgt_dir/view" && find . -mindepth 1 | sed 's|^\./||' | sort | xargs)"
    assert_equals "changed" "$(cat "$tgt_dir/view/dir2/file5")"

    # Installed with a filter: no warning, the filtered out changes ignored
    transaction.start pkg
    transaction.install_copy pkg dir1 "$tgt_dir/copy1" "$(id -u)" "$(id -g)" \
        755 '' 'grep -v file6' 2>"$tgt_dir/err"
    assert_equals 0 $?
    transaction.commit pkg
    assert_equals 0 $?
    assert_equals "" "$(cat "$tgt_dir/err")"
    echo changed >|"$tgt_dir/copy1/dir2/file6"
    transaction.copy_correctly_installed dir1 "$tgt_dir/copy1" 'grep -v file6'
    assert_equals 0 $?
    transaction.copy_correctly_installed dir1 "$tgt_dir/copy1"
    assert_not_equals 0 $?
} 1>&"$_OUT"

test_erroneous_filter() {
    transaction.start pkg
    transaction.install_copy pkg file1 "$tgt_dir/file1_copy" "$(id -u)" "$(id -g)"
    assert_equals 0 $?
    transaction.commit pkg

    echo "some spice" >>"file1"
    exec 3<> <(:)
    transaction.start pkg
    transaction.install_copy pkg file1 "$tgt_dir/file1_copy" "$(id -u)" "$(id -g)" '' '' 'cat; false' 2>&3
    assert_equals 0 $?
    read -r -t1 -u3 stderr
    assert_matches '.*Filter.*failed.*' "$stderr"
    transaction.commit pkg

    assert_equals "some spice" "$(tail -n 1 "$tgt_dir/file1_copy")"
} 1>&"$_OUT"

__init_encrypt_cfg() {
    __test.update_bdmrc <<EOF
CONF__bdm__openssl_keyfile="$tgt_dir/keyfile"
CONF__bdm__openssl_iters=1000
EOF
    echo "some password" >|"$tgt_dir/keyfile"
}

test_decryption_install() {
    __init_encrypt_cfg

    bdm.encrypt file1
    rm file1
    assert "[[ -f  file1.bdmenc ]]"
    assert_fail "[[ -f file1 ]]"

    transaction.start pkg
    transaction.install_copy pkg file1 "$tgt_dir/file1_copy" "$(id -u)" "$(id -g)" 755
    assert_equals 0 $?
    transaction.commit pkg
    assert_equals 0 $?

    assert "[[ -f file1 ]]"
    assert "[[ -f '$tgt_dir/file1_copy' ]]"
} 1>&"$_OUT"

test_decryption_failure() {
    __init_encrypt_cfg
    local file1_content=''
    file1_content="$(cat file1)"

    # Encrypt file1
    bdm.encrypt file1

    # Change password
    echo "new password" >|"$tgt_dir/keyfile"

    # Decrypt over existing src
    transaction.start pkg
    local stderr=''
    stderr="$(transaction.install_copy pkg file1 "$tgt_dir/file1_copy" "$(id -u)" "$(id -g)" 755 2>&1 >/dev/null)"
    assert_not_equals 0 $?
    assert_matches '.*Failed to decrypt.*' "$stderr"

    assert "[[ -f file1 ]]"
    assert_equals "$file1_content" "$(cat file1)"
    assert_fail "[[ -f '$tgt_dir/file1_copy' ]]"

    # Remove src
    rm file1
    assert "[[ -f  file1.bdmenc ]]"
    assert_fail "[[ -f file1 ]]"

    # Decrypt over removed src
    transaction.start pkg
    local stderr=''
    stderr="$(transaction.install_copy pkg file1 "$tgt_dir/file1_copy" "$(id -u)" "$(id -g)" 755 2>&1 >/dev/null)"
    assert_not_equals 0 $?
    assert_matches '.*Failed to decrypt.*' "$stderr"

    assert_fail "[[ -f file1 ]]"
    assert_fail "[[ -f '$tgt_dir/file1_copy' ]]"
} 1>&"$_OUT"

test_decryption_uninstall() {
    __init_encrypt_cfg

    bdm.encrypt file1

    # Install
    transaction.start pkg
    transaction.install_copy pkg file1 "$tgt_dir/file1_copy" "$(id -u)" "$(id -g)" 755
    assert_equals 0 $?
    transaction.commit pkg
    assert_equals 0 $?

    assert "[[ -f file1 ]]"
    assert "[[ -f '$tgt_dir/file1_copy' ]]"

    # Uninstall
    transaction.start pkg
    transaction.uninstall pkg
    assert_equals 0 $?
    transaction.commit pkg
    assert_equals 0 $?

    assert "[[ -f file1.bdmenc ]]"
    assert_fail "[[ -f file1 ]]"
    assert_fail "[[ -f '$tgt_dir/file1_copy' ]]"
} 1>&"$_OUT"

test_decryption_uninstall_changed() {
    __init_encrypt_cfg

    bdm.encrypt file1

    # Install 1
    transaction.start pkg
    transaction.install_copy pkg file1 "$tgt_dir/tgt1" "$(id -u)" "$(id -g)" 755
    assert_equals 0 $?
    transaction.commit pkg
    assert_equals 0 $?

    assert "[[ -f file1 ]]"
    assert "[[ -f '$tgt_dir/tgt1' ]]"
    assert_no_diff file1 "$tgt_dir/tgt1"

    # Change encrypted file
    mv file1 file1.bak
    echo "new cat" >|file1
    rm file1.bdmenc
    bdm.encrypt file1
    mv file1.bak file1

    # Uninstall 1
    transaction.start pkg
    transaction.uninstall pkg
    assert_equals 0 $?
    transaction.commit pkg
    assert_equals 0 $?

    assert "[[ -f file1.bdmenc ]]"
    assert_fail "[[ -f file1 ]]"
    assert_fail "[[ -f '$tgt_dir/tgt1' ]]"

    # Install 2
    transaction.start pkg
    transaction.install_copy pkg file1 "$tgt_dir/tgt1" "$(id -u)" "$(id -g)" 755
    assert_equals 0 $?
    transaction.commit pkg
    assert_equals 0 $?

    assert "[[ -f file1 ]]"
    assert "[[ -f '$tgt_dir/tgt1' ]]"
    assert_no_diff file1 "$tgt_dir/tgt1"

    # Change decrypted file
    echo "more cat" >>file1

    # Uninstall 2
    transaction.start pkg
    transaction.uninstall pkg
    assert_equals 0 $?
    transaction.commit pkg
    assert_equals 0 $?

    assert "[[ -f file1.bdmenc ]]"
    assert "[[ -f file1 ]]"
    assert_fail "[[ -f '$tgt_dir/tgt1' ]]"
} 1>&"$_OUT"

# Error tests -----------------------------------------------------------------

test_src_outside_directory_error() {
    local stderr=''
    exec 3<> <(:)
    transaction.start pkg
    transaction.install_link pkg /file1 "$tgt_dir/tgt1" "$(id -u)" "$(id -g)" 2>&3
    assert_not_equals 0 $?
    read -r -t1 -u3 stderr
    assert_matches '.*outside.*directory.*' "$stderr"
    exec 3>&-
} 1>&"$_OUT"

test_src_nonexist_directory_error() {
    local stderr=''
    exec 3<> <(:)
    transaction.start pkg
    transaction.install_link pkg a-file "$tgt_dir/tgt1" "$(id -u)" "$(id -g)" 2>&3
    assert_not_equals 0 $?
    read -r -t1 -u3 stderr
    assert_matches '.*a-file.*not exist.*' "$stderr"
    exec 3>&-
} 1>&"$_OUT"

test_src_not_file_error() {
    local stderr=''
    exec 3<> <(:)
    mkdir a-file
    transaction.start pkg
    transaction.install_template pkg a-file "$tgt_dir/tgt1" "$(id -u)" "$(id -g)" 644 2>&3
    assert_not_equals 0 $?
    read -r -t1 -u3 stderr
    assert_matches '.*a-file.*is not a file.*' "$stderr"
    exec 3>&-
} 1>&"$_OUT"

test_unrecognized_type_error() {
    local stderr=''
    exec 3<> <(:)
    mkfifo a-file
    transaction.start pkg
    transaction.install_copy pkg a-file "$tgt_dir/tgt1" "$(id -u)" "$(id -g)" 644 2>&3
    assert_not_equals 0 $?
    read -r -t1 -u3 stderr
    assert_matches '.*a-file.*neither a file nor a directory.*' "$stderr"
    exec 3>&-
} 1>&"$_OUT"

test_cached_failed_error() {
    transaction.start pkg
    transaction.install_copy pkg file1 "$tgt_dir/tgt1" "$(id -u)" "$(id -g)" 755
    assert_equals 0 $?
    transaction.commit pkg
    assert_no_diff file1 "$tgt_dir/tgt1"

    local -A db=()
    db.load "$BDM_DB_DIR/pkg.db" db
    local record_def=''
    transaction.db_non_meta_records db record_defs
    assert_equals 1 "${#record_defs[@]}"
    local -A record="${record_defs[*]}"
    assert_no_diff file1 "$BDM_PERSIST_DIR/pkg/${record[tgt_cache]}"
    rm "$BDM_PERSIST_DIR/pkg/${record[tgt_cache]}"

    # Re-install should complete the records
    transaction.start pkg
    transaction.install_copy pkg file1 "$tgt_dir/tgt1" "$(id -u)" "$(id -g)" 755
    assert_equals 0 $?
    transaction.commit pkg
    assert_no_diff file1 "$tgt_dir/tgt1"

    local -A db=()
    db.load "$BDM_DB_DIR/pkg.db" db
    local record_def=''
    transaction.db_non_meta_records db record_defs
    assert_equals 1 "${#record_defs[@]}"
    local -A record="${record_defs[*]}"
    assert_no_diff file1 "$BDM_PERSIST_DIR/pkg/${record[tgt_cache]}"

    # if record cannot be adeed, error should be raised
    local stderr=''
    exec 3<> <(:)
    rm "$BDM_PERSIST_DIR/pkg/${record[tgt_cache]}"
    transaction.start pkg
    rm -r "$BDM_RUNTIME_DIR/persist"
    transaction.install_copy pkg file1 "$tgt_dir/tgt1" "$(id -u)" "$(id -g)" 755 2>&3
    assert_not_equals 0 $?

    read -r -t1 -u3 stderr # First line reports cp failure
    assert_matches '.*cannot create.*' "$stderr"
    read -r -t1 -u3 stderr # Second line raise the expected error
    assert_matches '.*Failed to cache.*' "$stderr"
    exec 3>&-
} 1>&"$_OUT"

test_remove_old_tgt_error() {
    transaction.start pkg
    transaction.install_copy pkg file1 "$tgt_dir/tgt1" "$(id -u)" "$(id -g)" 755
    assert_equals 0 $?
    transaction.commit pkg
    assert_no_diff file1 "$tgt_dir/tgt1"

    echo "some spice" >>"$tgt_dir/tgt1"
    chmod 500 "$tgt_dir"
    # A non-writable parent dir is handled with sudo, so make sudo fail too
    # shellcheck disable=SC2317
    sudo() { echo "sudo: a password is required" >&2 && return 1; }

    local stderr=''
    exec 3<> <(:)
    transaction.start pkg
    transaction.install_copy pkg file1 "$tgt_dir/tgt1" "$(id -u)" "$(id -g)" 755 -1 2>&3
    assert_not_equals 0 $?

    # sudo is asked (with the reason) and fails, then the error is reported
    __read_until '.*Root permission needed to:.*'
    assert_matches '.*Root permission needed to:.*' "$stderr"
    __read_until '.*sudo:.*'
    assert_matches '.*sudo:.*' "$stderr"
    __read_until '.*Cannot remove old target.*'
    assert_matches '.*Cannot remove old target.*tgt1.*' "$stderr"
    exec 3>&-
} 1>&"$_OUT"

test_backup_old_tgt_error() {
    transaction.start pkg
    transaction.install_copy pkg file1 "$tgt_dir/tgt1" "$(id -u)" "$(id -g)" 755
    assert_equals 0 $?
    transaction.commit pkg
    assert_no_diff file1 "$tgt_dir/tgt1"

    echo "some spice" >>"$tgt_dir/tgt1"
    chmod 500 "$tgt_dir"
    # A non-writable parent dir is handled with sudo, so make sudo fail too
    # shellcheck disable=SC2317
    sudo() { echo "sudo: a password is required" >&2 && return 1; }

    local stderr=''
    exec 3<> <(:)
    transaction.start pkg
    transaction.install_copy pkg file1 "$tgt_dir/tgt1" "$(id -u)" "$(id -g)" 755 2 2>&3
    assert_not_equals 0 $?

    # sudo is asked (with the reason) and fails, then the error is reported
    __read_until '.*Root permission needed to:.*'
    assert_matches '.*Root permission needed to:.*' "$stderr"
    __read_until '.*sudo:.*'
    assert_matches '.*sudo:.*' "$stderr"
    __read_until '.*Cannot backup old target.*'
    assert_matches '.*Cannot backup old target.*tgt1.*' "$stderr"
    exec 3>&-
} 1>&"$_OUT"

test_not_dir_error() {
    echo "Placeholder" >|"$tgt_dir/dir"

    local stderr=''
    exec 3<> <(:)
    transaction.start pkg
    transaction.install_copy pkg file1 "$tgt_dir/dir/tgt1" "$(id -u)" "$(id -g)" 755 2>&3
    assert_not_equals 0 $?

    read -r -t1 -u3 stderr # First line reports cp failure
    assert_matches '.*is not a directory.*' "$stderr"
    exec 3>&-
} 1>&"$_OUT"

test_create_dir_error() {
    chmod 500 "$tgt_dir"

    local stderr=''
    exec 3<> <(:)
    transaction.start pkg
    transaction.install_copy pkg file1 "$tgt_dir/dir/tgt1" "$(id -u)" "$(id -g)" 755 2>&3
    assert_not_equals 0 $?

    # First line reports mkdir failure (wording differs between GNU coreutils
    # and uutils)
    read -r -t1 -u3 stderr
    assert_matches '.*mkdir.*Permission denied.*' "$stderr"
    read -r -t1 -u3 stderr # Second line raise the expected error
    assert_matches '.*Cannot create directory.*' "$stderr"
    exec 3>&-
} 1>&"$_OUT"

test_create_temp_file_error() {
    local stderr=''
    exec 3<> <(:)
    transaction.start pkg
    chmod 500 "$BDM_RUNTIME_DIR"

    transaction.install_template pkg tpl1 "$tgt_dir/rendered1" "$(id -u)" "$(id -g)" 755 2>&3
    local ret=$?
    # Revert runtime dir permission for other tests before any assertion
    # (a failed assertion ends the test)
    chmod 755 "$BDM_RUNTIME_DIR"
    assert_not_equals 0 "$ret"

    # First line reports mktemp failure (wording differs between GNU coreutils
    # and uutils)
    read -r -t1 -u3 stderr
    assert_matches '.*mktemp.*Permission denied.*' "$stderr"
    read -r -t1 -u3 stderr # Second line raise the expected error
    assert_matches '.*Cannot create temporary file.*' "$stderr"
    exec 3>&-
} 1>&"$_OUT"

test_installation_failed_error() {
    mkdir -p "$tgt_dir/dir"
    chmod 500 "$tgt_dir/dir"

    local stderr=''
    exec 3<> <(:)
    transaction.start pkg

    transaction.install_link pkg file1 "$tgt_dir/dir/link1" "$(id -u)" "$(id -g)" 2>&3
    assert_not_equals 0 $?

    read -r -t1 -u3 stderr # First line reports cp failure
    assert_matches '.*ln.*failed to create.*' "$stderr"
    read -r -t1 -u3 stderr # Second line raise the expected error
    assert_matches '.*Failed to install.*' "$stderr"
    exec 3>&-
} 1>&"$_OUT"

test_render_template_error() {
    echo 'Wrong template A={{seq: "abc"}}' >|tpl1
    # Seems like we can't get this error to be raised
    # fingerprint error always come before this one if template is erroneous.
    local stderr=''
    exec 3<> <(:)
    transaction.start pkg
    transaction.install_template pkg tpl1 "$tgt_dir/rendered1" "$(id -u)" "$(id -g)" 755 2>&3
    assert_not_equals 0 $?

    read -r -t1 -u3 stderr # First two lines report render error
    assert_matches '.*seq.*invalid.*' "$stderr"
    read -r -t1 -u3 stderr
    assert_matches '.*Try.*seq.*' "$stderr"
    read -r -t1 -u3 stderr # Third line report process terminated
    assert_matches '.*Terminated.*' "$stderr"

    read -r -t1 -u3 stderr # Last line raise the expected error
    assert_matches '.*Failed to render template.*' "$stderr"
    exec 3>&-
} 1>&"$_OUT"

test_fingerprint_template_error() {
    echo "Wrong template: A={{a}} B={{b" >|tpl1

    local stderr=''
    exec 3<> <(:)
    transaction.start pkg

    transaction.install_template pkg tpl1 "$tgt_dir/rendered1" "$(id -u)" "$(id -g)" 755 2>&3
    assert_not_equals 0 $?

    read -r -t1 -u3 stderr # First five lines report render error
    assert_matches '.*Error:.*' "$stderr"
    read -r -t1 -u3 stderr
    assert_matches '.*Expecting.*but got.*' "$stderr"
    read -r -t1 -u3 stderr
    read -r -t1 -u3 stderr
    read -r -t1 -u3 stderr

    read -r -t1 -u3 stderr # Last line raise the expected error
    assert_matches '.*Failed to fingerprint template.*' "$stderr"
    exec 3>&-
} 1>&"$_OUT"

test_set_perm_error() {
    fake chmod false

    local stderr=''
    exec 3<> <(:)
    transaction.start pkg
    transaction.install_copy pkg file1 "$tgt_dir/copy1" "$(id -u)" "$(id -g)" 755 2>&3
    assert_not_equals 0 $?

    read -r -t1 -u3 stderr
    assert_matches '.*Failed to set permission.*' "$stderr"
    exec 3>&-
} 1>&"$_OUT"

test_set_owner_error() {
    fake chown false
    fake sudo false

    local stderr=''
    exec 3<> <(:)
    transaction.start pkg
    transaction.install_copy pkg file1 "$tgt_dir/copy1" "$(id -u)" root 755 2>&3
    assert_not_equals 0 $?

    __read_until '.*Failed to set ownership.*'
    assert_matches '.*Failed to set ownership.*' "$stderr"
    exec 3>&-
} 1>&"$_OUT"

test_set_uid_error() {
    local stderr=''
    exec 3<> <(:)
    transaction.start pkg
    transaction.install_copy pkg file1 "$tgt_dir/copy1" spice "$(id -g)" 755 2>&3
    assert_not_equals 0 $?

    read -r -t1 -u3 stderr
    assert_matches '.*Cannot get uid of.*spice.*' "$stderr"
    echo "$stderr"
    exec 3>&-
} 1>&"$_OUT"

test_set_gid_error() {
    local stderr=''
    exec 3<> <(:)
    transaction.start pkg
    transaction.install_copy pkg file1 "$tgt_dir/copy1" "$(id -u)" wolf 755 2>&3
    assert_not_equals 0 $?

    read -r -t1 -u3 stderr
    assert_matches '.*Cannot get gid of.*wolf.*' "$stderr"
    echo "$stderr"
    exec 3>&-
} 1>&"$_OUT"
