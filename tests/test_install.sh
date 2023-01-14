#!/bin/bash
# This file contains some spaghetti code to unit-test the transaction.sh library

# shellcheck source=../lib/transaction.sh
source /usr/local/libexec/bdm/transaction.sh
set -eo pipefail

setup_suite() {
    # playground directory
    root_dir="$(mktemp -d)"
    pushd "$root_dir" >/dev/null || return 1
    export root_dir

    # common config
    export db_name="test_db"
    export STORAGE_DIR="$root_dir/vars"
}

teardown_suite() {
    popd >/dev/null || return 1
    sudo rm -r "${root_dir:?}"
}

setup() {
    echo "this is file 1" >|file1
    echo "this is file 2" >|file2
    echo "this is file 3" >|file3

    # for db testing
    declare -gA test_db=()
}

teardown() {
    sudo rm -r "${root_dir:?}"/*
}

test_simple_transaction() {
    transaction:start $db_name
    transaction:commit
    assert_equals 0 $?
    assert "[ -f $STORAGE_DIR/$db_name ]"
}

# test whether soft linking works
test_install_link_file() {
    transaction:start "$db_name"
    transaction:install_link file1 link1 "$(id -u)" "$(id -g)" 755
    transaction:commit

    # file correctly installed
    assert "[ -L link1 ]"
    assert "[ link1 -ef file1 ]"

    # record correctly added to db
    db:load "$STORAGE_DIR/$db_name" test_db
    assert_equals 1 "${#test_db[@]}"

    # record content is correct
    for cmd in "${test_db[@]}"; do
        declare -A record=()
        eval "$cmd"
        assert_equals "$(realpath file1)" "${record[source]}"
        assert_equals "$(realpath -s link1)" "${record[target]}"
        assert_equals "link" "${record[type]}"
    done
} 1>/dev/null

# test whether file copy works
test_install_copy_file() {
    transaction:start "$db_name"
    transaction:install_file file1 file1_copy "$(id -u)" "$(id -g)" 755
    transaction:commit

    # file correctly installed
    assert "[ -f file1_copy ]"
    assert "[ -z $(diff file1 file1_copy) ]"
    assert "[ $(stat -c "%a" file1_copy) -eq 755 ]"

    # record correctly added to db
    db:load "$STORAGE_DIR/$db_name" test_db
    assert_equals 1 "${#test_db[@]}"

    # record content is correct
    for cmd in "${test_db[@]}"; do
        declare -A record=()
        echo "$cmd"
        eval "$cmd"
        assert_equals "file" "${record[type]}"
        assert_equals "$(realpath file1)" "${record[source]}"
        assert_equals "$(realpath file1_copy)" "${record[target]}"
        assert_equals "$(hash_file file1)" "${record[hash]}"
        assert_equals 755 "${record[permission]}"
    done
} 1>/dev/null

test_install_template() {
    transaction:start "$db_name"
    transaction:install_template echo "asdf" -- generated_file "$(id -u)" "$(id -g)" 755
    transaction:commit

    assert "[ -f generated_file ]"
    assert_equals "$(cat generated_file)" "asdf"
    assert "[ $(stat -c "%a" generated_file) -eq 755 ]"

    # record correctly added to db
    db:load "$STORAGE_DIR/$db_name" test_db
    assert_equals 1 "${#test_db[@]}"

    # record content is correct
    for cmd in "${test_db[@]}"; do
        declare -A record=()
        echo "$cmd"
        eval "$cmd"
        assert_equals "template" "${record[type]}"
        assert_equals "$(realpath generated_file)" "${record[target]}"
        assert_equals "$(hash_file generated_file)" "${record[hash]}"
        assert_equals 755 "${record[permission]}"
    done
} 1>/dev/null

# same target cannot be installed twice
test_install_twice_within_transaction_1() {
    transaction:start "$db_name"

    # two same installation with same source and destination
    # can't happen in the same transaction
    transaction:install_link file1 file1_link "$(id -u)" "$(id -g)" 755
    assert_equals 0 $?
    transaction:install_link file1 file1_link "$(id -u)" "$(id -g)" 644
    assert_not_equals 0 $?
} >/dev/null 2>&1

# same target cannot be installed twice, even with different type
test_install_twice_within_transaction_2() {
    transaction:start "$db_name"

    # two same installation with same source and destination
    # can't happen in the same transaction
    transaction:install_link file1 file1_link "$(id -u)" "$(id -g)" 755
    assert_equals 0 $?
    transaction:install_link file1 file1_link "$(id -u)" "$(id -g)" 644
    assert_not_equals 0 $?
} >/dev/null 2>&1

# same target cannot be installed twice, even with different source
test_install_twice_within_transaction_3() {
    transaction:start "$db_name"

    # two same installation with same source and destination
    # can't happen in the same transaction
    transaction:install_link file1 file_link "$(id -u)" "$(id -g)" 755
    assert_equals 0 $?
    transaction:install_link file2 file_link "$(id -u)" "$(id -g)" 755
    assert_not_equals 0 $?
} >/dev/null 2>&1

# if the same source -> target intalled in different transaction,
# file and db should remain unchanged
test_install_link_twice_across_transaction() {
    transaction:start "$db_name"
    transaction:install_link file1 file1_link "$(id -u)" "$(id -g)" 755
    transaction:commit

    # file correctly installed
    assert "[ -L file1_link ]"
    assert "[ file1_link -ef file1 ]"

    # record correctly added to db
    db:load "$STORAGE_DIR/$db_name" test_db
    assert_equals 1 "${#test_db[@]}"

    # change content and install again
    echo "some spice" >>file1
    transaction:start "$db_name"
    transaction:install_link file1 file1_link "$(id -u)" "$(id -g)" 755
    transaction:commit

    # file remains the same
    assert "[ -L file1_link ]"
    assert "[ file1_link -ef file1 ]"

    # db is not changed
    db:load "$STORAGE_DIR/$db_name" test_db
    assert_equals 1 "${#test_db[@]}"
} 1>/dev/null

# if content of source file changed, it should be correctly propagated to
# destination file
test_install_file_twice_across_transaction() {
    transaction:start "$db_name"
    transaction:install_file file1 file1_copy "$(id -u)" "$(id -g)" 755
    transaction:commit

    # file correctly installed
    assert "[ -f file1_copy ]"
    assert "[ -z '$(diff file1_copy file1)' ]"

    # change content and install again
    echo "some spice" >>file1
    transaction:start "$db_name"
    transaction:install_file file1 file1_copy "$(id -u)" "$(id -g)" 755
    transaction:commit

    # file remains the same
    assert "[ -f file1_copy ]"
    assert "[ -z '$(diff file1_copy file1)' ]"

    # db is not changed
    db:load "$STORAGE_DIR/$db_name" test_db
    assert_equals 1 "${#test_db[@]}"
} 1>/dev/null

# if content of source file changed, it should be correctly propagated to
# destination file
test_install_template_twice_across_transaction() {
    transaction:start "$db_name"
    transaction:install_template echo "asdf" -- generated_file "$(id -u)" "$(id -g)" 755
    transaction:commit

    # file correctly installed
    assert "[ -f generated_file ]"
    assert_equals "$(cat generated_file)" "asdf"

    # change content and install again
    echo "some spice" >>file1
    transaction:start "$db_name"
    transaction:install_template echo "fdsa" -- generated_file "$(id -u)" "$(id -g)" 755
    transaction:commit

    # file remains the same
    assert "[ -f generated_file ]"
    assert_equals "$(cat generated_file)" "fdsa"

    # db is not changed
    db:load "$STORAGE_DIR/$db_name" test_db
    assert_equals 1 "${#test_db[@]}"
} 1>/dev/null

# foreign file removal to installed file should not break next installation
test_install_resilience_to_foreign_remove() {
    # link file1 -> file_link
    transaction:start "$db_name"
    transaction:install_link file1 file_link "$(id -u)" "$(id -g)" 755
    transaction:commit

    # file correctly installed
    assert "[ -L file_link ]"

    # make foreign change 1
    #######################
    unlink file_link

    # link file1 -> file_link again
    transaction:start "$db_name"
    transaction:install_link file1 file_link "$(id -u)" "$(id -g)" 755
    transaction:commit

    # new link correctly installed
    assert "[ -L file_link ]"
    assert "[ file_link -ef file1 ]"

    # db is not affected by foreign changes
    db:load "$STORAGE_DIR/$db_name" test_db
    assert_equals 1 "${#test_db[@]}"

    declare -A record=()
    value_arr=("${test_db[@]}")
    eval "${value_arr[0]}"
    assert_equals "$(realpath file1)" "${record[source]}"

    # make foreign change 2
    #######################
    unlink file_link

    # link file2 -> file_link
    transaction:start "$db_name"
    transaction:install_link file2 file_link "$(id -u)" "$(id -g)" 755
    transaction:commit

    # new link correctly installed
    assert "[ -L file_link ]"
    assert "[ file_link -ef file2 ]"

    # db is not affected by foreign changes
    db:load "$STORAGE_DIR/$db_name" test_db
    assert_equals 1 "${#test_db[@]}"

    declare -A record=()
    value_arr=("${test_db[@]}")
    eval "${value_arr[0]}"
    assert_equals "$(realpath file2)" "${record[source]}"
} 1>/dev/null 2>&1

# foreign file modification to installed file should not break next installation
test_install_resilience_to_foreign_modification() {
    # copy file1 -> file_copy
    transaction:start "$db_name"
    transaction:install_file file1 file_copy "$(id -u)" "$(id -g)" 755
    transaction:commit

    # file correctly installed
    assert "[ -f file_copy ]"
    assert "[ -z '$(diff file1 file_copy)' ]"

    db:load "$STORAGE_DIR/$db_name" test_db
    __old_db="$(declare -p test_db)"

    # make foreign change 1
    #######################
    echo "some modifications" >>file_copy

    # copy file1 -> file_copy again
    transaction:start "$db_name"
    stderr=$(transaction:install_file file1 file_copy "$(id -u)" "$(id -g)" 755 2>&1 >/dev/null)

    # check error output
    [[ "${stderr//$'\n'/ }" == *"changed externally"* ]] ||
        fail "should complain that the target file is changed externally"
    echo "$stderr"

    # Rerun. The last command is run in subshell and cannot change the `test_db` in this shell
    transaction:install_file file1 file_copy "$(id -u)" "$(id -g)" 755 >/dev/null 2>&1

    # this should fail, since foreign changes are made, and we should not
    # overwrite user's change.
    assert_not_equals 0 $?

    # commit the changes
    transaction:commit

    db:load "$STORAGE_DIR/$db_name" test_db
    __new_db="$(declare -p test_db)"

    # db should remain unchanged after commit
    assert "[ \"\$__old_db\" == \"\$__new_db\" ]"
} 1>/dev/null

# installation on a existing file that is not inside the db should fail
test_install_over_foreign_file() {
    echo "this is an existing file" >>file_copy

    # copy file1 -> file_copy again
    transaction:start "$db_name"
    stderr=$(transaction:install_file file1 file_copy "$(id -u)" "$(id -g)" 755 2>&1 >/dev/null)

    # this should fail, since foreign changes are made, and we should not
    # overwrite user's change.
    assert_not_equals 0 $?

    # check error output
    [[ "${stderr//$'\n'/ }" == *"not managed"* ]] ||
        fail "should complain that the target file is not managed"
}

# if db accidentally removed, existing installation
# should not be affected in the next round
test_install_resilience_to_db_removal() {
    # do a base installation
    transaction:start "$db_name"
    transaction:install_link file1 file1_link "$(id -u)" "$(id -g)" 755
    transaction:install_file file2 file2_copy "$(id -u)" "$(id -g)" 644
    transaction:commit

    # file correctly installed
    assert "[ -L file1_link ]"
    assert "[ file1_link -ef file1 ]"
    assert "[ -f file2_copy ]"
    assert "[ -z '$(diff file2_copy file2)' ]"

    # remove db
    rm "$STORAGE_DIR/$db_name"
    assert_fail "[ -f $STORAGE_DIR/$db_name ]"

    # install again
    transaction:start "$db_name"
    transaction:install_link file1 file1_link "$(id -u)" "$(id -g)" 755
    transaction:install_file file2 file2_copy "$(id -u)" "$(id -g)" 644
    transaction:commit

    # file still correctly installed
    assert "[ -L file1_link ]"
    assert "[ file1_link -ef file1 ]"
    assert "[ -f file2_copy ]"
    assert "[ -z '$(diff file2_copy file2)' ]"

    # new records correctly added to db
    db:load "$STORAGE_DIR/$db_name" test_db
    assert_equals 2 "${#test_db[@]}"
} >/dev/null 2>&1

test_install_directory() {
    transaction:start "$db_name"
    transaction:install_directory dir1 "$(id -u)" "$(id -g)" 755
    transaction:commit

    # dir correctly installed
    assert "[ -d dir1 ]"
    assert "[ $(stat -c "%a" dir1) -eq 755 ]"

    # record correctly added to db
    db:load "$STORAGE_DIR/$db_name" test_db
    assert_equals 1 "${#test_db[@]}"

    # record content is correct
    for cmd in "${test_db[@]}"; do
        declare -A record=()
        eval "$cmd"
        assert_equals "" "${record[source]}"
        assert_equals "$(realpath dir1)" "${record[target]}"
        assert_equals "dir" "${record[type]}"
        assert_equals "" "${record[hash]}"
        assert_equals 755 "${record[permission]}"
    done
} 1>/dev/null

# install the same directory twice with the same should fail
test_install_dir_twice_within_transaction() {
    transaction:start "$db_name"
    transaction:install_directory dir1 "$(id -u)" "$(id -g)" 755
    assert_equals 0 $?
    transaction:install_directory dir1 "$(id -u)" "$(id -g)" 755
    assert_not_equals 0 $?
} 1>/dev/null 2>&1

test_install_dir_twice_across_transaction() {
    transaction:start "$db_name"
    transaction:install_directory dir1 "$(id -u)" "$(id -g)" 755
    transaction:commit

    # directory installed correctly
    assert "[ -d dir1 ]"

    transaction:start "$db_name"
    transaction:install_directory dir1 "$(id -u)" "$(id -g)" 755
    transaction:commit

    # directory installed correctly
    assert "[ -d dir1 ]"

    # db still only has 1 record
    db:load "$STORAGE_DIR/$db_name" test_db
    assert_equals 1 "${#test_db[@]}"
} 1>/dev/null

test_remove_file_within_transaction() {
    transaction:start "$db_name"
    transaction:install_link file1 link1 "$(id -u)" "$(id -g)" 755
    transaction:remove_link file1 link1
    transaction:commit

    # file correctly removed
    assert_fail "[ -L link1 ]"

    # record correctly added to db
    db:load "$STORAGE_DIR/$db_name" test_db
    assert_equals 0 "${#test_db[@]}"
} 1>/dev/null

test_remove_file_across_transction() {
    transaction:start "$db_name"
    transaction:install_link file1 link1 "$(id -u)" "$(id -g)" 755
    transaction:commit

    transaction:start "$db_name"
    transaction:remove_link file1 link1
    transaction:commit

    # file correctly removed
    assert_fail "[ -L link1 ]"

    # record correctly removed
    db:load "$STORAGE_DIR/$db_name" test_db
    assert_equals 0 "${#test_db[@]}"
} 1>/dev/null

# if file is removed by user, subsequent removal by bdm should still work
test_remove_file_resilience_to_foreign_remove() {
    transaction:start "$db_name"
    transaction:install_link file1 link1 "$(id -u)" "$(id -g)" 755
    transaction:install_file file2 copy2 "$(id -u)" "$(id -g)" 755
    transaction:install_link file2 link2 "$(id -u)" "$(id -g)" 755
    transaction:commit

    # manual removal
    rm copy2
    unlink link1
    unlink link2

    # verify removal
    assert_fail "[ -L link1 ]"
    assert_fail "[ -f copy2 ]"
    assert_fail "[ -L link2 ]"

    transaction:start "$db_name"
    transaction:remove_link file1 link1
    assert_equals 0 $?
    transaction:remove_file file2 copy2
    assert_equals 0 $?
    transaction:remove_link file2 link2
    assert_equals 0 $?
    transaction:commit

    # record correctly removed
    db:load "$STORAGE_DIR/$db_name" test_db
    assert_equals 0 "${#test_db[@]}"
} 1>/dev/null 2>&1

# if file is changed by user, subsequent removal by bdm should only remove
# records in db, as we should not always respect user's change
test_remove_file_resilience_to_foreign_change() {
    transaction:start "$db_name"
    transaction:install_file file1 copy1 "$(id -u)" "$(id -g)" 755
    transaction:commit

    # change file content
    echo "some spice" >>copy1
    old_content="$(cat copy1)"

    # remove the installation
    transaction:start "$db_name"
    transaction:remove_file file1 copy1
    transaction:commit

    # file remains unchanged
    assert "[ -z $(diff <(echo "$old_content") copy1) ]"

    # record correctly removed
    db:load "$STORAGE_DIR/$db_name" test_db
    assert_equals 0 "${#test_db[@]}"
} 1>/dev/null 2>&1

# foreign file should not be removed
test_remove_foreign_file() {
    # change file content
    echo "some spice" >>copy1
    old_content="$(cat copy1)"

    # remove the installation
    transaction:start "$db_name"
    stderr="$(transaction:remove_link file1 copy1 2>&1 >/dev/null)"
    # function call should return success
    assert_equals 0 $?
    transaction:commit

    # check error output
    [[ "${stderr//$'\n'/ }" == *"not managed"* ]] ||
        fail "should warn about the foreign file"
}

# if db accidentally removed, removal should not be affected in the next round
test_remove_file_resilience_to_db_removal() {
    transaction:start "$db_name"
    transaction:install_file file1 copy1 "$(id -u)" "$(id -g)" 755
    transaction:commit

    # remove db
    rm "$STORAGE_DIR/$db_name"
    assert_fail "[ -f $STORAGE_DIR/$db_name ]"

    # remove the installation
    transaction:start "$db_name"
    transaction:remove_file file1 copy1
    assert_equals 0 $?
    transaction:commit

    # file removed
    assert_fail "[ -f copy1 ]"

    # record correctly removed
    db:load "$STORAGE_DIR/$db_name" test_db
    assert_equals 0 "${#test_db[@]}"
} 1>/dev/null 2>&1

# non-existing file should just be skipped
test_remove_non_existing_file() {
    # remove the installation
    transaction:start "$db_name"
    transaction:remove_link file1 some_copy
    assert_equals 0 $?
    transaction:commit
} 1>/dev/null 2>&1

test_remove_directory_within_transaction() {
    transaction:start "$db_name"
    transaction:install_directory dir1 "$(id -u)" "$(id -g)" 755
    transaction:remove_directory dir1
    transaction:commit

    # dir correctly removed
    assert_fail "[ -d dir1 ]"

    # record correctly removed
    db:load "$STORAGE_DIR/$db_name" test_db
    assert_equals 0 "${#test_db[@]}"
} 1>/dev/null

test_remove_directory_across_transaction() {
    transaction:start "$db_name"
    transaction:install_directory dir1 "$(id -u)" "$(id -g)" 755
    transaction:commit

    transaction:start "$db_name"
    transaction:remove_directory dir1
    assert_equals 0 $?
    transaction:commit

    # dir correctly removed
    assert_fail "[ -d dir1 ]"

    # record correctly removed
    db:load "$STORAGE_DIR/$db_name" test_db
    assert_equals 0 "${#test_db[@]}"
} 1>/dev/null

# if directory is remove by user, subsequent removal should still succeed
test_remove_dir_resilience_to_foreign_remove() {
    transaction:start "$db_name"
    transaction:install_directory dir1 "$(id -u)" "$(id -g)" 755
    transaction:commit

    # remove directory manually
    rm -r dir1
    assert_fail "[ -d dir1 ]"

    transaction:start "$db_name"
    transaction:remove_directory dir1
    assert_equals 0 $?
    transaction:commit

    # dir correctly removed
    assert_fail "[ -d dir1 ]"

    # record correctly removed
    db:load "$STORAGE_DIR/$db_name" test_db
    assert_equals 0 "${#test_db[@]}"
} 1>/dev/null 2>&1

# remove foreign directory should always succeess, in the directory case,
# it is equvalent to `resistance_to_db_removal`, since the foreign dir is
# not recorded in the db.
test_remove_foreign_directory() {
    # create the directory
    mkdir dir1
    assert "[ -d dir1 ]"

    transaction:start "$db_name"
    transaction:remove_directory dir1
    assert_equals 0 $?
    transaction:commit

    # record removed
    db:load "$STORAGE_DIR/$db_name" test_db
    assert_equals 0 "${#test_db[@]}"
} 1>/dev/null 2>&1

# this should just skip
test_remove_non_existing_directory() {
    transaction:start "$db_name"
    transaction:remove_directory some_dir
    assert_equals 0 $?
    transaction:commit

    # record removed
    db:load "$STORAGE_DIR/$db_name" test_db
    assert_equals 0 "${#test_db[@]}"
} 1>/dev/null 2>&1

# test_clean() {
#     transaction:start "$db_name"
#     transaction:install_directory dir1 "$(id -u)" "$(id -g)" 755
#     transaction:install_link file1 dir1/link1 "$(id -u)" "$(id -g)" 755
#     transaction:install_file file2 dir1/file2 "$(id -u)" "$(id -g)" 755
#     transaction:commit
#
#     # record correctly added to db
#     db:load "$STORAGE_DIR/$db_name" test_db
#     assert_equals 3 "${#test_db[@]}"
#
#     # remove one file and clean db
#     rm file1
#     transaction:clean "$db_name"
#     # link removed
#     assert_fail "[ -L dir1/link1 ]"
#     # record removed
#     db:load "$STORAGE_DIR/$db_name" test_db
#     assert_equals 2 "${#test_db[@]}"
#
#     # remove all targets and clean db
#     rm file2
#     transaction:clean "$db_name"
#     # file removed
#     assert_fail "[ -f dir1/file2 ]"
#     # record removed
#     db:load "$STORAGE_DIR/$db_name" test_db
#     assert_equals 1 "${#test_db[@]}"
# } 1>/dev/null

test_purge() {
    transaction:start "$db_name"
    transaction:install_directory dir1 "$(id -u)" "$(id -g)" 755
    transaction:install_link file1 dir1/link1 "$(id -u)" "$(id -g)" 755
    transaction:install_file file2 dir1/file2 "$(id -u)" "$(id -g)" 755
    transaction:commit

    # targets installed
    assert "[[ -L dir1/link1 && dir1/link1 -ef file1 ]]"
    assert "[ -f dir1/file2 ]"
    assert_equals "$(hash_file dir1/file2)" "$(hash_file file2)"
    assert "[ -d dir1 ]"

    # record correctly added to db
    db:load "$STORAGE_DIR/$db_name" test_db
    assert_equals 3 "${#test_db[@]}"

    transaction:start "$db_name"
    transaction:purge_leftovers
    transaction:commit

    # targets removed
    assert_fail "[ -L dir1/link1 ]"
    assert_fail "[ -f dir1/file2 ]"
    assert_fail "[ -d dir1 ]"

    # record removed
    db:load "$STORAGE_DIR/$db_name" test_db
    assert_equals 0 "${#test_db[@]}"
} 1>/dev/null

test_backup_non_existing_target() {
    transaction:start "$db_name"
    # nothing should happen
    transaction:backup_if_not_installed foreign_file
    assert_equals 0 $?
    transaction:commit
}

test_backup_foreign_file() {
    transaction:start "$db_name"

    # create a foreign file
    echo "foreign file" >foreign_file
    assert "[ -f foreign_file ]"

    transaction:backup_if_not_installed foreign_file
    assert_equals 0 $?

    # file successfully backed
    assert_fail "[ -f foreign_file ]"
    assert "[ -f foreign_file.bdm_bak_* ]"

    transaction:commit
}

test_backup_with_src() {
    transaction:start "$db_name"

    # install file manually
    ln -s "file1" "link1"
    assert "[ -L link1 ]"

    transaction:backup_if_not_installed file1 link1
    assert_equals 0 $?

    # link1 should not be backed up
    assert "[ -L link1 ]"
    assert_fail "[ -L link1.bdm_bak_* ]"

    transaction:commit
}

test_backup_file_with_sudo() {
    transaction:start "$db_name"

    # create a foreign file
    echo "foreign file" >foreign_file
    sudo chown root:root foreign_file
    assert "[ -f foreign_file ]"
    assert "[[ $(stat -c %u foreign_file) == $(id -u root) ]]"

    transaction:backup_if_not_installed foreign_file
    assert_equals 0 $?

    # file successfully backed
    assert_fail "[ -f foreign_file ]"
    assert "[ -f foreign_file.bdm_bak_* ]"

    transaction:commit
}

test_backup_installed_file_1() {
    transaction:start "$db_name"
    transaction:install_link file1 link1 "$(id -u)" "$(id -g)" 755
    transaction:commit

    transaction:start "$db_name"
    transaction:backup_if_not_installed link1
    assert_equals 0 $?

    # link1 should not be backed up
    assert "[ -L link1 ]"
    assert_fail "[ -L link1.bdm_bak_* ]"

    transaction:commit
} 1>/dev/null

test_backup_installed_file_2() {
    transaction:start "$db_name"
    transaction:install_link file1 link1 "$(id -u)" "$(id -g)" 755
    transaction:commit

    # remove source file
    rm file1
    assert_fail "[ -f file1 ]"

    transaction:start "$db_name"
    transaction:backup_if_not_installed link1
    assert_equals 0 $?

    # link1 should be backed up, if source file is removed (not installed anymore)
    assert_fail "[ -L link1 ]"
    assert "[ -L link1.bdm_bak_* ]"

    transaction:commit
} 1>/dev/null

test_backup_installed_modified_file() {
    transaction:start "$db_name"
    transaction:install_file file1 file1_copy "$(id -u)" "$(id -g)" 755
    transaction:commit

    # modify the destination file
    echo "some spice" >>file1_copy

    transaction:start "$db_name"
    transaction:backup_if_not_installed file1_copy
    assert_equals 0 $?

    # link1 should be backed up, if target file is no longer managed by bdm
    assert_fail "[ -f file1_copy ]"
    assert "[ -f file1_copy.bdm_bak_* ]"

    transaction:commit
} 1>/dev/null

test_backup_within_transaction() {
    transaction:start "$db_name"
    transaction:install_file file1 file1_copy "$(id -u)" "$(id -g)" 755

    transaction:backup_if_not_installed file1_copy
    assert_equals 0 $?

    transaction:commit

    # link1 should not be backed up, if tgt is installed within same transaction
    assert "[ -f file1_copy ]"
    assert_fail "[ -f file1_copy.bdm_bak_* ]"
} 1>/dev/null
