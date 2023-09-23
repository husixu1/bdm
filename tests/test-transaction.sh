#!/bin/bash
# shellcheck disable=SC2317
# This file contains some spaghetti code to unit-test the transaction.sh library

source ../bdm

set -eo pipefail

setup_suite() {
    # playground directory
    root_dir="$HOME/.config/bdm/repo/pkg"
    mkdir -p "$root_dir"
    pushd "$root_dir" >/dev/null || return 1
    export root_dir

    : >|bootstrap.sh

    echo "I'm file 1" >| file1
    echo "I'm file 2" >| file2
    echo "I'm file 3" >| file3
    echo "A={{a}} B={{b}}" >| tpl1

    cat >"$HOME/.config/bdm/bdmrc" <<EOF
CONF__pkg__b=42
CONF__pkg__a=1
CONF__pkg__c="asdf"
CONF__pkg__d=(1 2 3)
EOF
}

teardown_suite() {
    popd >/dev/null || return 1
    sudo rm -r "${root_dir:?}"
}

setup() {
    tgt_dir="$(mktemp -d)"
    bdm.__read_rc_file
}

teardown() {
    sudo rm -rf "$tgt_dir"
    sudo rm -rf "${BDM_CACHE_DIR:?}"/{*,.[^.]*}
    sudo rm -rf "${BDM_DB_DIR}"/{*,.[^.]*}
    sudo rm -rf "${BDM_PERSIST_DIR}"/{*,.[^.]*}
}

test_meta_records() {
    transaction.start pkg
    transaction.commit pkg
    assert_equals 0 $?
    assert "[[ -f $BDM_DB_DIR/pkg.db ]]"

    local -a db=()
    db.load "$BDM_DB_DIR/pkg.db" db
    assert_equals 1 "${#db[@]}"

    local record_cmd=''
    local -A record=()
    transaction.db_get_meta_record db record_cmd
    eval "${record_cmd}"

    # Check vaildity of meta record
    assert_equals 'meta' "${record[id]}"
    assert "[[ -n '${record[hash]}' ]]"
    assert_equals "$BDM_VERSION" "${record[bdmver]}"
    assert "[[ -n '${record[time]}' ]]"
    assert "[[ -n '${record[bootstrap_cache]}' ]]"
    assert "[[ -n '${record[vars_file_cache]}' ]]"

    # Check existence of cached files
    assert "[[ -f '$BDM_PERSIST_DIR/${record[bootstrap_cache]}' ]]"
    assert "[[ -f '$BDM_PERSIST_DIR/${record[vars_file_cache]}' ]]"
    assert_no_diff "$BDM_PERSIST_DIR/${record[bootstrap_cache]}" 'bootstrap.sh'
}

test_vars() {
    transaction.start pkg
    transaction.commit pkg
    assert_equals 0 $?

    local -a db=()
    db.load "$BDM_DB_DIR/pkg.db" db
    assert_equals 1 "${#db[@]}"

    local record_cmd=''
    local -A record=()
    transaction.db_get_meta_record db record_cmd
    eval "${record_cmd}"

    # Check existence of cached vars
    assert "[[ -n '${record[vars_file_cache]}' ]]"
    assert "[[ -f '$BDM_PERSIST_DIR/${record[vars_file_cache]}' ]]"

    local a b c
    local -a d
    # shellcheck source=/dev/null
    source "$BDM_PERSIST_DIR/${record[vars_file_cache]}"
    assert_equals 1 "$a"
    assert_equals 42 "$b"
    assert_equals asdf "$c"
    assert_equals "1 2 3" "${d[*]}"
}

# Order of variables shouldn't affect cached vars file
test_vars_order() {
    test_vars

    local -a db=()
    db.load "$BDM_DB_DIR/pkg.db" db
    local record_cmd=''
    local -A record=()
    transaction.db_get_meta_record db record_cmd
    eval "${record_cmd}"
    cp "$BDM_PERSIST_DIR/${record[vars_file_cache]}" old_vars_file

    # Re-order config files
    cat >"$LOCAL_CONFIG_DIR"/bdm/bdmrc <<EOF
CONF__pkg__a=1
CONF__pkg__c="asdf"
CONF__pkg__d=(1 2 3)
CONF__pkg__b=42
EOF
    bdm.__read_rc_file
    transaction.start pkg
    transaction.commit pkg

    local -a db=()
    db.load "$BDM_DB_DIR/pkg.db" db
    local record_cmd=''
    local -A record=()
    transaction.db_get_meta_record db record_cmd
    eval "${record_cmd}"
    cp "$BDM_PERSIST_DIR/${record[vars_file_cache]}" new_vars_file
    assert_no_diff old_vars_file new_vars_file
}

# test whether soft linking works
test_install_link() {
    transaction.start pkg
    transaction.install_link pkg file1 "$tgt_dir/link1" "$(id -u)" "$(id -g)"
    assert_equals 0 $?
    transaction.commit pkg

    # file correctly installed
    assert "[[ -L '$tgt_dir/link1' ]]"
    assert "[[ '$tgt_dir/link1' -ef file1 ]]"

    # record correctly added to db
    local -a db=()
    db.load "$BDM_DB_DIR/pkg.db" db
    assert_equals 2 "${#db[@]}"

    local -a record_cmds=()
    transaction.db_non_meta_records db record_cmds
    assert_equals 1 "${#record_cmds[@]}"

    local -A record=()
    eval "${record_cmds[0]}"
    assert_equals 1 "${record[id]}"
    assert_equals 'file1' "${record[source]}"
    assert_equals "$(realpath -s "$tgt_dir/link1")" "${record[target]}"
    assert_equals 'link' "${record[type]}"
    assert_equals "$(id -u)" "${record[uid]}"
    assert_equals "$(id -g)" "${record[gid]}"
    assert "[[ -z '${record[permission]}' ]]"

    # Check src and tgt cache
    assert "[[ -n '${record[src_cache]}' ]]"
    assert "[[ -n '${record[tgt_cache]}' ]]"
    assert_no_diff "$BDM_PERSIST_DIR/${record[src_cache]}" file1
    assert_no_diff "$BDM_PERSIST_DIR/${record[tgt_cache]}" file1
} 1>/dev/null

test_install_file() {
    transaction.start pkg
    transaction.install_file pkg file1 "$tgt_dir/file1_copy" "$(id -u)" "$(id -g)" 755
    assert_equals 0 $?
    transaction.commit pkg

    # file correctly installed
    assert "[[ -f '$tgt_dir/file1_copy' ]]"
    assert_no_diff file1 "$tgt_dir/file1_copy"
    assert_equals 755 "$(stat -c "%a" "$tgt_dir/file1_copy")"

    # record correctly added to db
    local -a db=()
    db.load "$BDM_DB_DIR/pkg.db" db
    assert_equals 2 "${#db[@]}"

    local -a record_cmds=()
    transaction.db_non_meta_records db record_cmds
    assert_equals 1 "${#record_cmds[@]}"

    local -A record=()
    eval "${record_cmds[0]}"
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
    assert_no_diff "$BDM_PERSIST_DIR/${record[src_cache]}" file1
    assert_no_diff "$BDM_PERSIST_DIR/${record[tgt_cache]}" file1
} 1>/dev/null

test_install_template() {
    transaction.start pkg
    # We need to change the library loading mechanism. We should package libraries as data,
    # Extract the indirectly from main script and then source them.
    transaction.install_template pkg tpl1 "$tgt_dir/rendered1" "$(id -u)" "$(id -g)" 755
    transaction.commit pkg

    assert "[[ -f '$tgt_dir/rendered1' ]]"
    assert_equals "A=1 B=42" "$(cat "$tgt_dir/rendered1")"
    assert_equals 755 "$(stat -c "%a" "$tgt_dir/rendered1")"

    # record correctly added to db
    local -a db=()
    db.load "$BDM_DB_DIR/pkg.db" db
    assert_equals 2 "${#db[@]}"

    local -a record_cmds=()
    transaction.db_non_meta_records db record_cmds
    assert_equals 1 "${#record_cmds[@]}"

    local -A record=()
    eval "${record_cmds[0]}"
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
    assert_no_diff "$BDM_PERSIST_DIR/${record[src_cache]}" tpl1
    assert_no_diff "$BDM_PERSIST_DIR/${record[tgt_cache]}" "$tgt_dir/rendered1"
} 1>/dev/null
#
# # same target cannot be installed twice
# test_install_twice_within_transaction_1() {
#     transaction.start "$db_name"
#
#     # two same installation with same source and destination
#     # can't happen in the same transaction
#     transaction.install_link file1 file1_link "$(id -u)" "$(id -g)" 755
#     assert_equals 0 $?
#     transaction.install_link file1 file1_link "$(id -u)" "$(id -g)" 644
#     assert_not_equals 0 $?
# } >/dev/null 2>&1
#
# # same target cannot be installed twice, even with different type
# test_install_twice_within_transaction_2() {
#     transaction.start "$db_name"
#
#     # two same installation with same source and destination
#     # can't happen in the same transaction
#     transaction.install_link file1 file1_link "$(id -u)" "$(id -g)" 755
#     assert_equals 0 $?
#     transaction.install_link file1 file1_link "$(id -u)" "$(id -g)" 644
#     assert_not_equals 0 $?
# } >/dev/null 2>&1
#
# # same target cannot be installed twice, even with different source
# test_install_twice_within_transaction_3() {
#     transaction.start "$db_name"
#
#     # two same installation with same source and destination
#     # can't happen in the same transaction
#     transaction.install_link file1 file_link "$(id -u)" "$(id -g)" 755
#     assert_equals 0 $?
#     transaction.install_link file2 file_link "$(id -u)" "$(id -g)" 755
#     assert_not_equals 0 $?
# } >/dev/null 2>&1
#
# # if the same source -> target intalled in different transaction,
# # file and db should remain unchanged
# test_install_link_twice_across_transaction() {
#     transaction.start "$db_name"
#     transaction.install_link file1 file1_link "$(id -u)" "$(id -g)" 755
#     transaction.commit
#
#     # file correctly installed
#     assert "[ -L file1_link ]"
#     assert "[ file1_link -ef file1 ]"
#
#     # record correctly added to db
#     db.load "$BDM_DB_DIR/${db_name}.db" test_db
#     assert_equals 1 "${#test_db[@]}"
#
#     # change content and install again
#     echo "some spice" >>file1
#     transaction.start "$db_name"
#     transaction.install_link file1 file1_link "$(id -u)" "$(id -g)" 755
#     transaction.commit
#
#     # file remains the same
#     assert "[ -L file1_link ]"
#     assert "[ file1_link -ef file1 ]"
#
#     # db is not changed
#     db.load "$BDM_DB_DIR/${db_name}.db" test_db
#     assert_equals 1 "${#test_db[@]}"
# } 1>/dev/null
#
# # if content of source file changed, it should be correctly propagated to
# # destination file
# test_install_file_twice_across_transaction() {
#     transaction.start "$db_name"
#     transaction.install_file file1 file1_copy "$(id -u)" "$(id -g)" 755
#     transaction.commit
#
#     # file correctly installed
#     assert "[ -f file1_copy ]"
#     assert "[ -z '$(diff file1_copy file1)' ]"
#
#     # change content and install again
#     echo "some spice" >>file1
#     transaction.start "$db_name"
#     transaction.install_file file1 file1_copy "$(id -u)" "$(id -g)" 755
#     transaction.commit
#
#     # file remains the same
#     assert "[ -f file1_copy ]"
#     assert "[ -z '$(diff file1_copy file1)' ]"
#
#     # db is not changed
#     db.load "$BDM_DB_DIR/${db_name}.db" test_db
#     assert_equals 1 "${#test_db[@]}"
# } 1>/dev/null
#
# # if content of source file changed, it should be correctly propagated to
# # destination file
# test_install_template_twice_across_transaction() {
#     transaction.start "$db_name"
#     transaction.install_template echo "asdf" -- generated_file "$(id -u)" "$(id -g)" 755
#     transaction.commit
#
#     # file correctly installed
#     assert "[ -f generated_file ]"
#     assert_equals "$(cat generated_file)" "asdf"
#
#     # change content and install again
#     echo "some spice" >>file1
#     transaction.start "$db_name"
#     transaction.install_template echo "fdsa" -- generated_file "$(id -u)" "$(id -g)" 755
#     transaction.commit
#
#     # file remains the same
#     assert "[ -f generated_file ]"
#     assert_equals "$(cat generated_file)" "fdsa"
#
#     # db is not changed
#     db.load "$BDM_DB_DIR/${db_name}.db" test_db
#     assert_equals 1 "${#test_db[@]}"
# } 1>/dev/null
#
# # foreign file removal to installed file should not break next installation
# test_install_resilience_to_foreign_remove() {
#     # link file1 -> file_link
#     transaction.start "$db_name"
#     transaction.install_link file1 file_link "$(id -u)" "$(id -g)" 755
#     transaction.commit
#
#     # file correctly installed
#     assert "[ -L file_link ]"
#
#     # make foreign change 1
#     #######################
#     unlink file_link
#
#     # link file1 -> file_link again
#     transaction.start "$db_name"
#     transaction.install_link file1 file_link "$(id -u)" "$(id -g)" 755
#     transaction.commit
#
#     # new link correctly installed
#     assert "[ -L file_link ]"
#     assert "[ file_link -ef file1 ]"
#
#     # db is not affected by foreign changes
#     db.load "$BDM_DB_DIR/${db_name}.db" test_db
#     assert_equals 1 "${#test_db[@]}"
#
#     declare -A record=()
#     value_arr=("${test_db[@]}")
#     eval "${value_arr[0]}"
#     assert_equals "$(realpath file1)" "${record[source]}"
#
#     # make foreign change 2
#     #######################
#     unlink file_link
#
#     # link file2 -> file_link
#     transaction.start "$db_name"
#     transaction.install_link file2 file_link "$(id -u)" "$(id -g)" 755
#     transaction.commit
#
#     # new link correctly installed
#     assert "[ -L file_link ]"
#     assert "[ file_link -ef file2 ]"
#
#     # db is not affected by foreign changes
#     db.load "$BDM_DB_DIR/${db_name}.db" test_db
#     assert_equals 1 "${#test_db[@]}"
#
#     declare -A record=()
#     value_arr=("${test_db[@]}")
#     eval "${value_arr[0]}"
#     assert_equals "$(realpath file2)" "${record[source]}"
# } 1>/dev/null 2>&1
#
# # foreign file modification to installed file should not break next installation
# test_install_resilience_to_foreign_modification() {
#     # copy file1 -> file_copy
#     transaction.start "$db_name"
#     transaction.install_file file1 file_copy "$(id -u)" "$(id -g)" 755
#     transaction.commit
#
#     # file correctly installed
#     assert "[ -f file_copy ]"
#     assert "[ -z '$(diff file1 file_copy)' ]"
#
#     db.load "$BDM_DB_DIR/${db_name}.db" test_db
#     __old_db="$(declare -p test_db)"
#
#     # make foreign change 1
#     #######################
#     echo "some modifications" >>file_copy
#
#     # copy file1 -> file_copy again
#     transaction.start "$db_name"
#     stderr=$(transaction.install_file file1 file_copy "$(id -u)" "$(id -g)" 755 2>&1 >/dev/null)
#
#     # check error output
#     [[ "${stderr//$'\n'/ }" == *"changed externally"* ]] ||
#         fail "should complain that the target file is changed externally"
#     echo "$stderr"
#
#     # Rerun. The last command is run in subshell and cannot change the `test_db` in this shell
#     transaction.install_file file1 file_copy "$(id -u)" "$(id -g)" 755 >/dev/null 2>&1
#
#     # this should fail, since foreign changes are made, and we should not
#     # overwrite user's change.
#     assert_not_equals 0 $?
#
#     # commit the changes
#     transaction.commit
#
#     db.load "$BDM_DB_DIR/${db_name}.db" test_db
#     __new_db="$(declare -p test_db)"
#
#     # db should remain unchanged after commit
#     assert "[ \"\$__old_db\" == \"\$__new_db\" ]"
# } 1>/dev/null
#
# # installation on a existing file that is not inside the db should fail
# test_install_over_foreign_file() {
#     echo "this is an existing file" >>file_copy
#
#     # copy file1 -> file_copy again
#     transaction.start "$db_name"
#     stderr=$(transaction.install_file file1 file_copy "$(id -u)" "$(id -g)" 755 2>&1 >/dev/null)
#
#     # this should fail, since foreign changes are made, and we should not
#     # overwrite user's change.
#     assert_not_equals 0 $?
#
#     # check error output
#     [[ "${stderr//$'\n'/ }" == *"not managed"* ]] ||
#         fail "should complain that the target file is not managed"
# }
#
# # if db accidentally removed, existing installation
# # should not be affected in the next round
# test_install_resilience_to_db_removal() {
#     # do a base installation
#     transaction.start "$db_name"
#     transaction.install_link file1 file1_link "$(id -u)" "$(id -g)" 755
#     transaction.install_file file2 file2_copy "$(id -u)" "$(id -g)" 644
#     transaction.commit
#
#     # file correctly installed
#     assert "[ -L file1_link ]"
#     assert "[ file1_link -ef file1 ]"
#     assert "[ -f file2_copy ]"
#     assert "[ -z '$(diff file2_copy file2)' ]"
#
#     # remove db
#     rm "$BDM_DB_DIR/$db_name"
#     assert_fail "[ -f $BDM_DB_DIR/$db_name ]"
#
#     # install again
#     transaction.start "$db_name"
#     transaction.install_link file1 file1_link "$(id -u)" "$(id -g)" 755
#     transaction.install_file file2 file2_copy "$(id -u)" "$(id -g)" 644
#     transaction.commit
#
#     # file still correctly installed
#     assert "[ -L file1_link ]"
#     assert "[ file1_link -ef file1 ]"
#     assert "[ -f file2_copy ]"
#     assert "[ -z '$(diff file2_copy file2)' ]"
#
#     # new records correctly added to db
#     db.load "$BDM_DB_DIR/${db_name}.db" test_db
#     assert_equals 2 "${#test_db[@]}"
# } >/dev/null 2>&1
#
# test_install_directory() {
#     transaction.start "$db_name"
#     transaction.install_directory dir1 "$(id -u)" "$(id -g)" 755
#     transaction.commit
#
#     # dir correctly installed
#     assert "[ -d dir1 ]"
#     assert "[ $(stat -c "%a" dir1) -eq 755 ]"
#
#     # record correctly added to db
#     db.load "$BDM_DB_DIR/${db_name}.db" test_db
#     assert_equals 1 "${#test_db[@]}"
#
#     # record content is correct
#     for cmd in "${test_db[@]}"; do
#         declare -A record=()
#         eval "$cmd"
#         assert_equals "" "${record[source]}"
#         assert_equals "$(realpath dir1)" "${record[target]}"
#         assert_equals "dir" "${record[type]}"
#         assert_equals "" "${record[hash]}"
#         assert_equals 755 "${record[permission]}"
#     done
# } 1>/dev/null
#
# # install the same directory twice with the same should fail
# test_install_dir_twice_within_transaction() {
#     transaction.start "$db_name"
#     transaction.install_directory dir1 "$(id -u)" "$(id -g)" 755
#     assert_equals 0 $?
#     transaction.install_directory dir1 "$(id -u)" "$(id -g)" 755
#     assert_not_equals 0 $?
# } 1>/dev/null 2>&1
#
# test_install_dir_twice_across_transaction() {
#     transaction.start "$db_name"
#     transaction.install_directory dir1 "$(id -u)" "$(id -g)" 755
#     transaction.commit
#
#     # directory installed correctly
#     assert "[ -d dir1 ]"
#
#     transaction.start "$db_name"
#     transaction.install_directory dir1 "$(id -u)" "$(id -g)" 755
#     transaction.commit
#
#     # directory installed correctly
#     assert "[ -d dir1 ]"
#
#     # db still only has 1 record
#     db.load "$BDM_DB_DIR/${db_name}.db" test_db
#     assert_equals 1 "${#test_db[@]}"
# } 1>/dev/null
#
# test_remove_file_within_transaction() {
#     transaction.start "$db_name"
#     transaction.install_link file1 link1 "$(id -u)" "$(id -g)" 755
#     transaction.remove_link file1 link1
#     transaction.commit
#
#     # file correctly removed
#     assert_fail "[ -L link1 ]"
#
#     # record correctly added to db
#     db.load "$BDM_DB_DIR/${db_name}.db" test_db
#     assert_equals 0 "${#test_db[@]}"
# } 1>/dev/null
#
# test_remove_file_across_transction() {
#     transaction.start "$db_name"
#     transaction.install_link file1 link1 "$(id -u)" "$(id -g)" 755
#     transaction.commit
#
#     transaction.start "$db_name"
#     transaction.remove_link file1 link1
#     transaction.commit
#
#     # file correctly removed
#     assert_fail "[ -L link1 ]"
#
#     # record correctly removed
#     db.load "$BDM_DB_DIR/${db_name}.db" test_db
#     assert_equals 0 "${#test_db[@]}"
# } 1>/dev/null
#
# # if file is removed by user, subsequent removal by bdm should still work
# test_remove_file_resilience_to_foreign_remove() {
#     transaction.start "$db_name"
#     transaction.install_link file1 link1 "$(id -u)" "$(id -g)" 755
#     transaction.install_file file2 copy2 "$(id -u)" "$(id -g)" 755
#     transaction.install_link file2 link2 "$(id -u)" "$(id -g)" 755
#     transaction.commit
#
#     # manual removal
#     rm copy2
#     unlink link1
#     unlink link2
#
#     # verify removal
#     assert_fail "[ -L link1 ]"
#     assert_fail "[ -f copy2 ]"
#     assert_fail "[ -L link2 ]"
#
#     transaction.start "$db_name"
#     transaction.remove_link file1 link1
#     assert_equals 0 $?
#     transaction.remove_file file2 copy2
#     assert_equals 0 $?
#     transaction.remove_link file2 link2
#     assert_equals 0 $?
#     transaction.commit
#
#     # record correctly removed
#     db.load "$BDM_DB_DIR/${db_name}.db" test_db
#     assert_equals 0 "${#test_db[@]}"
# } 1>/dev/null 2>&1
#
# # if file is changed by user, subsequent removal by bdm should only remove
# # records in db, as we should not always respect user's change
# test_remove_file_resilience_to_foreign_change() {
#     transaction.start "$db_name"
#     transaction.install_file file1 copy1 "$(id -u)" "$(id -g)" 755
#     transaction.commit
#
#     # change file content
#     echo "some spice" >>copy1
#     old_content="$(cat copy1)"
#
#     # remove the installation
#     transaction.start "$db_name"
#     transaction.remove_file file1 copy1
#     transaction.commit
#
#     # file remains unchanged
#     assert "[ -z $(diff <(echo "$old_content") copy1) ]"
#
#     # record correctly removed
#     db.load "$BDM_DB_DIR/${db_name}.db" test_db
#     assert_equals 0 "${#test_db[@]}"
# } 1>/dev/null 2>&1
#
# # foreign file should not be removed
# test_remove_foreign_file() {
#     # change file content
#     echo "some spice" >>copy1
#     old_content="$(cat copy1)"
#
#     # remove the installation
#     transaction.start "$db_name"
#     stderr="$(transaction.remove_link file1 copy1 2>&1 >/dev/null)"
#     # function call should return success
#     assert_equals 0 $?
#     transaction.commit
#
#     # check error output
#     [[ "${stderr//$'\n'/ }" == *"not managed"* ]] ||
#         fail "should warn about the foreign file"
# }
#
# # if db accidentally removed, removal should not be affected in the next round
# test_remove_file_resilience_to_db_removal() {
#     transaction.start "$db_name"
#     transaction.install_file file1 copy1 "$(id -u)" "$(id -g)" 755
#     transaction.commit
#
#     # remove db
#     rm "$BDM_DB_DIR/$db_name"
#     assert_fail "[ -f $BDM_DB_DIR/$db_name ]"
#
#     # remove the installation
#     transaction.start "$db_name"
#     transaction.remove_file file1 copy1
#     assert_equals 0 $?
#     transaction.commit
#
#     # file removed
#     assert_fail "[ -f copy1 ]"
#
#     # record correctly removed
#     db.load "$BDM_DB_DIR/${db_name}.db" test_db
#     assert_equals 0 "${#test_db[@]}"
# } 1>/dev/null 2>&1
#
# # non-existing file should just be skipped
# test_remove_non_existing_file() {
#     # remove the installation
#     transaction.start "$db_name"
#     transaction.remove_link file1 some_copy
#     assert_equals 0 $?
#     transaction.commit
# } 1>/dev/null 2>&1
#
# test_remove_directory_within_transaction() {
#     transaction.start "$db_name"
#     transaction.install_directory dir1 "$(id -u)" "$(id -g)" 755
#     transaction.remove_directory dir1
#     transaction.commit
#
#     # dir correctly removed
#     assert_fail "[ -d dir1 ]"
#
#     # record correctly removed
#     db.load "$BDM_DB_DIR/${db_name}.db" test_db
#     assert_equals 0 "${#test_db[@]}"
# } 1>/dev/null
#
# test_remove_directory_across_transaction() {
#     transaction.start "$db_name"
#     transaction.install_directory dir1 "$(id -u)" "$(id -g)" 755
#     transaction.commit
#
#     transaction.start "$db_name"
#     transaction.remove_directory dir1
#     assert_equals 0 $?
#     transaction.commit
#
#     # dir correctly removed
#     assert_fail "[ -d dir1 ]"
#
#     # record correctly removed
#     db.load "$BDM_DB_DIR/${db_name}.db" test_db
#     assert_equals 0 "${#test_db[@]}"
# } 1>/dev/null
#
# # if directory is remove by user, subsequent removal should still succeed
# test_remove_dir_resilience_to_foreign_remove() {
#     transaction.start "$db_name"
#     transaction.install_directory dir1 "$(id -u)" "$(id -g)" 755
#     transaction.commit
#
#     # remove directory manually
#     rm -r dir1
#     assert_fail "[ -d dir1 ]"
#
#     transaction.start "$db_name"
#     transaction.remove_directory dir1
#     assert_equals 0 $?
#     transaction.commit
#
#     # dir correctly removed
#     assert_fail "[ -d dir1 ]"
#
#     # record correctly removed
#     db.load "$BDM_DB_DIR/${db_name}.db" test_db
#     assert_equals 0 "${#test_db[@]}"
# } 1>/dev/null 2>&1
#
# # remove foreign directory should always succeess, in the directory case,
# # it is equvalent to `resistance_to_db_removal`, since the foreign dir is
# # not recorded in the db.
# test_remove_foreign_directory() {
#     # create the directory
#     mkdir dir1
#     assert "[ -d dir1 ]"
#
#     transaction.start "$db_name"
#     transaction.remove_directory dir1
#     assert_equals 0 $?
#     transaction.commit
#
#     # record removed
#     db.load "$BDM_DB_DIR/${db_name}.db" test_db
#     assert_equals 0 "${#test_db[@]}"
# } 1>/dev/null 2>&1
#
# # this should just skip
# test_remove_non_existing_directory() {
#     transaction.start "$db_name"
#     transaction.remove_directory some_dir
#     assert_equals 0 $?
#     transaction.commit
#
#     # record removed
#     db.load "$BDM_DB_DIR/${db_name}.db" test_db
#     assert_equals 0 "${#test_db[@]}"
# } 1>/dev/null 2>&1
#
# test_purge() {
#     transaction.start "$db_name"
#     transaction.install_directory dir1 "$(id -u)" "$(id -g)" 755
#     transaction.install_link file1 dir1/link1 "$(id -u)" "$(id -g)" 755
#     transaction.install_file file2 dir1/file2 "$(id -u)" "$(id -g)" 755
#     transaction.commit
#
#     # targets installed
#     assert "[[ -L dir1/link1 && dir1/link1 -ef file1 ]]"
#     assert "[ -f dir1/file2 ]"
#     assert_equals "$(hash_file dir1/file2)" "$(hash_file file2)"
#     assert "[ -d dir1 ]"
#
#     # record correctly added to db
#     db.load "$BDM_DB_DIR/${db_name}.db" test_db
#     assert_equals 3 "${#test_db[@]}"
#
#     transaction.start "$db_name"
#     transaction.purge_leftovers
#     transaction.commit
#
#     # targets removed
#     assert_fail "[ -L dir1/link1 ]"
#     assert_fail "[ -f dir1/file2 ]"
#     assert_fail "[ -d dir1 ]"
#
#     # record removed
#     db.load "$BDM_DB_DIR/${db_name}.db" test_db
#     assert_equals 0 "${#test_db[@]}"
# } 1>/dev/null
#
# test_backup_non_existing_target() {
#     transaction.start "$db_name"
#     # nothing should happen
#     transaction.backup_if_not_installed foreign_file
#     assert_equals 0 $?
#     transaction.commit
# }
#
# test_backup_foreign_file() {
#     transaction.start "$db_name"
#
#     # create a foreign file
#     echo "foreign file" >foreign_file
#     assert "[ -f foreign_file ]"
#
#     transaction.backup_if_not_installed foreign_file
#     assert_equals 0 $?
#
#     # file successfully backed
#     assert_fail "[ -f foreign_file ]"
#     assert "[ -f foreign_file.bdm_bak_* ]"
#
#     transaction.commit
# }
#
# test_backup_with_src() {
#     transaction.start "$db_name"
#
#     # install file manually
#     ln -s "file1" "link1"
#     assert "[ -L link1 ]"
#
#     transaction.backup_if_not_installed file1 link1
#     assert_equals 0 $?
#
#     # link1 should not be backed up
#     assert "[ -L link1 ]"
#     assert_fail "[ -L link1.bdm_bak_* ]"
#
#     transaction.commit
# }
#
# test_backup_file_with_sudo() {
#     transaction.start "$db_name"
#
#     # create a foreign file
#     echo "foreign file" >foreign_file
#     sudo chown root:root foreign_file
#     assert "[ -f foreign_file ]"
#     assert "[[ $(stat -c %u foreign_file) == $(id -u root) ]]"
#
#     transaction.backup_if_not_installed foreign_file
#     assert_equals 0 $?
#
#     # file successfully backed
#     assert_fail "[ -f foreign_file ]"
#     assert "[ -f foreign_file.bdm_bak_* ]"
#
#     transaction.commit
# }
#
# test_backup_installed_file_1() {
#     transaction.start "$db_name"
#     transaction.install_link file1 link1 "$(id -u)" "$(id -g)" 755
#     transaction.commit
#
#     transaction.start "$db_name"
#     transaction.backup_if_not_installed link1
#     assert_equals 0 $?
#
#     # link1 should not be backed up
#     assert "[ -L link1 ]"
#     assert_fail "[ -L link1.bdm_bak_* ]"
#
#     transaction.commit
# } 1>/dev/null
#
# test_backup_installed_file_2() {
#     transaction.start "$db_name"
#     transaction.install_link file1 link1 "$(id -u)" "$(id -g)" 755
#     transaction.commit
#
#     # remove source file
#     rm file1
#     assert_fail "[ -f file1 ]"
#
#     transaction.start "$db_name"
#     transaction.backup_if_not_installed link1
#     assert_equals 0 $?
#
#     # link1 should be backed up, if source file is removed (not installed anymore)
#     assert_fail "[ -L link1 ]"
#     assert "[ -L link1.bdm_bak_* ]"
#
#     transaction.commit
# } 1>/dev/null
#
# test_backup_installed_modified_file() {
#     transaction.start "$db_name"
#     transaction.install_file file1 file1_copy "$(id -u)" "$(id -g)" 755
#     transaction.commit
#
#     # modify the destination file
#     echo "some spice" >>file1_copy
#
#     transaction.start "$db_name"
#     transaction.backup_if_not_installed file1_copy
#     assert_equals 0 $?
#
#     # link1 should be backed up, if target file is no longer managed by bdm
#     assert_fail "[ -f file1_copy ]"
#     assert "[ -f file1_copy.bdm_bak_* ]"
#
#     transaction.commit
# } 1>/dev/null
#
# test_backup_within_transaction() {
#     transaction.start "$db_name"
#     transaction.install_file file1 file1_copy "$(id -u)" "$(id -g)" 755
#
#     transaction.backup_if_not_installed file1_copy
#     assert_equals 0 $?
#
#     transaction.commit
#
#     # link1 should not be backed up, if tgt is installed within same transaction
#     assert "[ -f file1_copy ]"
#     assert_fail "[ -f file1_copy.bdm_bak_* ]"
# } 1>/dev/null
