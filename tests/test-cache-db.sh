#!/bin/bash
# shellcheck disable=SC2317
# shellcheck disable=SC2012

source prelude.sh

setup_suite() {
    mkdir -p "$BDM_DB_DIR"
}

teardown_suite() {
    rm -rf "${BDM_DB_DIR:?}"
}

__fake_db_add_record() {
    local record_cmd
    local -A "$2_copy=()" # Avoid name clash
    record_cmd="$(declare -p "$2")"
    record_cmd="$2_copy=${record_cmd#*"$2"=}"
    eval "${record_cmd}"
    local -n __record_ref="$2_copy"
    record_cmd="$(declare -p "$2_copy")"
    record_cmd="record=${record_cmd#*"$2_copy"=}"
    db.add_record "$1" "${__record_ref[id]}" "$record_cmd"
}

setup() {
    local -A db=()
    local -A record=([id]='1' [target]='/test/1')
    __fake_db_add_record db record
    db.save "$BDM_DB_DIR/pkg1.db" db
    # shellcheck disable=SC2034
    declare -gA db=()
}

teardown() {
    unset db
    rm -rf "${BDM_DB_DIR:?}"/*
}

test_find_db_by_tgt() {
    local -a res=()
    cache.find_installed_dbs_by_tgts res '/test/1'
    assert_equals 0 $?
    assert_equals 1 "${#res[@]}"
    assert_equals pkg1 "${res[0]}"

    local -a res=()
    cache.find_installed_dbs_by_tgts res '/test/3'
    assert_not_equals 0 $?
    assert_equals 0 "${#res[@]}"
}

test_find_db_by_tgt_update_record() {
    # Add record --------------------------------------------------------------
    db.load "$BDM_DB_DIR/pkg1.db" db
    local -A record=([id]='2' [target]='/test/2')
    __fake_db_add_record db record
    db.save "$BDM_DB_DIR/pkg1.db" db

    local -a res=()
    cache.find_installed_dbs_by_tgts res '/test/1'
    assert_equals 0 $?
    assert_equals 1 "${#res[@]}"
    assert_equals pkg1 "${res[0]}"

    local -a res=()
    cache.find_installed_dbs_by_tgts res '/test/2'
    assert_equals 0 $?
    assert_equals 1 "${#res[@]}"
    assert_equals pkg1 "${res[0]}"

    local -a res=()
    cache.find_installed_dbs_by_tgts res '/test/3'
    assert_not_equals 0 $?
    assert_equals 0 "${#res[@]}"

    # Del record --------------------------------------------------------------
    db.load "$BDM_DB_DIR/pkg1.db" db
    unset 'db[2]'
    db.save "$BDM_DB_DIR/pkg1.db" db

    local -a res=()
    cache.find_installed_dbs_by_tgts res '/test/2'
    assert_not_equals 0 $?
    assert_equals 0 "${#res[@]}"

    # Update record -----------------------------------------------------------
    db.load "$BDM_DB_DIR/pkg1.db" db
    local -A record=([id]='1' [target]='/test/100')
    __fake_db_add_record db record
    db.save "$BDM_DB_DIR/pkg1.db" db

    local -a res=()
    cache.find_installed_dbs_by_tgts res '/test/1'
    assert_not_equals 0 $?
    assert_equals 0 "${#res[@]}"

    local -a res=()
    cache.find_installed_dbs_by_tgts res '/test/100'
    assert_equals 0 $?
    assert_equals 1 "${#res[@]}"
    assert_equals pkg1 "${res[0]}"
}

test_find_db_by_tgt_update_db() {
    local -A record=([id]='2' [target]='/test/2')
    __fake_db_add_record db record
    db.save "$BDM_DB_DIR/pkg2.db" db

    local -a res=()
    cache.find_installed_dbs_by_tgts res '/test/1'
    assert_equals 0 $?
    assert_equals 1 "${#res[@]}"
    assert_equals pkg1 "${res[0]}"

    local -a res=()
    cache.find_installed_dbs_by_tgts res '/test/2'
    assert_equals 0 $?
    assert_equals 1 "${#res[@]}"
    assert_equals pkg2 "${res[0]}"

    # Remove db
    mv "$BDM_DB_DIR/pkg1.db" /tmp/tmpdb

    local -a res=()
    cache.find_installed_dbs_by_tgts res '/test/1'
    assert_not_equals 0 $?
    assert_equals 0 "${#res[@]}"

    local -a res=()
    cache.find_installed_dbs_by_tgts res '/test/2'
    assert_equals 0 $?
    assert_equals 1 "${#res[@]}"
    assert_equals pkg2 "${res[0]}"

    # Update db
    mv /tmp/tmpdb "$BDM_DB_DIR/pkg2.db"
    local -a res=()
    cache.find_installed_dbs_by_tgts res '/test/1'
    assert_equals 0 $?
    assert_equals 1 "${#res[@]}"
    assert_equals pkg2 "${res[0]}"

    local -a res=()
    cache.find_installed_dbs_by_tgts res '/test/2'
    assert_not_equals 0 $?
    assert_equals 0 "${#res[@]}"
}

test_find_db_by_tgt_update_timestamp() {
    local -a res=()
    cache.find_installed_dbs_by_tgts res '/test/1'
    assert_equals 0 $?
    assert_equals 1 "${#res[@]}"
    assert_equals pkg1 "${res[0]}"

    touch "$BDM_DB_DIR/pkg1.db"

    local -a res=()
    cache.find_installed_dbs_by_tgts res '/test/1'
    assert_equals 0 $?
    assert_equals 1 "${#res[@]}"
    assert_equals pkg1 "${res[0]}"
}

test_find_db_by_tgt_multiple_dbs() {
    local -A record=([id]='2' [target]='/test/1')
    __fake_db_add_record db record
    db.save "$BDM_DB_DIR/pkg2.db" db

    cache.find_installed_dbs_by_tgts res '/test/1'
    assert_equals 0 $?
    assert_equals 2 "${#res[@]}"
    assert_equals $'pkg1\npkg2' "$(printf '%s\n' "${res[@]}" | sort)"
}

test_find_db_by_tgt_multiple_tgts() {
    db.load "$BDM_DB_DIR/pkg1.db" db
    local -A record=([id]='2' [target]='/test/2')
    __fake_db_add_record db record
    db.save "$BDM_DB_DIR/pkg1.db" db

    cache.find_installed_dbs_by_tgts res '/test/1' '/test/2'
    assert_equals 0 $?
    assert_equals 1 "${#res[@]}"
    assert_equals pkg1 "${res[0]}"

    local -A record=([id]='2' [target]='/test/1')
    __fake_db_add_record db record
    db.save "$BDM_DB_DIR/pkg2.db" db

    cache.find_installed_dbs_by_tgts res '/test/1'
    assert_equals 0 $?
    assert_equals 2 "${#res[@]}"
    assert_equals $'pkg1\npkg2' "$(printf '%s\n' "${res[@]}" | sort)"

    cache.find_installed_dbs_by_tgts res '/test/1' '/test/2'
    assert_equals 0 $?
    assert_equals 2 "${#res[@]}"
    assert_equals $'pkg1\npkg2' "$(printf '%s\n' "${res[@]}" | sort)"
}

test_find_db_by_tgt_implicit_dirs() {
    db.load "$BDM_DB_DIR/pkg1.db" db
    local -A record=([id]='2' [target]='/test/dir')
    __fake_db_add_record db record
    db.save "$BDM_DB_DIR/pkg1.db" db

    local -A record=([id]='2' [target]='/test/dir2')
    __fake_db_add_record db record
    db.save "$BDM_DB_DIR/pkg2.db" db

    cache.find_installed_dbs_by_tgts res '/test/dir/1'
    assert_equals 0 $?
    assert_equals 1 "${#res[@]}"
    assert_equals 'pkg1' "$(printf '%s\n' "${res[@]}" | sort)"

    cache.find_installed_dbs_by_tgts res '/test/dir/1' '/test/dir2/a'
    assert_equals 0 $?
    assert_equals 2 "${#res[@]}"
    assert_equals $'pkg1\npkg2' "$(printf '%s\n' "${res[@]}" | sort)"
}

test_filter_valid_installed_dbs() {
    db.load "$BDM_DB_DIR/pkg1.db" db
    local -A record=([id]='2' [target]='/test/dir')
    __fake_db_add_record db record
    db.save "$BDM_DB_DIR/pkg1.db" db

    local -A record=([id]='2' [target]='/test/dir2')
    __fake_db_add_record db record
    db.save "$BDM_DB_DIR/pkg2.db" db

    local -a res=()
    cache.filter_valid_installed_dbs res all
    assert_equals 0 $?
    assert_equals 2 "${#res[@]}"
    assert_equals $'pkg1\npkg2' "$(printf '%s\n' "${res[@]}" | sort)"

    local -a res=()
    cache.filter_valid_installed_dbs res 'pkg1' 'pkg2' 'pkg3'
    assert_equals 0 $?
    assert_equals 2 "${#res[@]}"
    assert_equals $'pkg1\npkg2' "$(printf '%s\n' "${res[@]}" | sort)"

    # Remove pkg1
    db.load "$BDM_DB_DIR/pkg1.db" db
    db.purge db
    db.save "$BDM_DB_DIR/pkg1.db" db
    local -a res=()
    cache.filter_valid_installed_dbs res 'pkg1' 'pkg2' 'pkg3'
    assert_equals 0 $?
    assert_equals 1 "${#res[@]}"
    assert_equals pkg2 "${res[0]}"

    # Remove pkg2
    rm "$BDM_DB_DIR/pkg2.db"
    local -a res=()
    cache.filter_valid_installed_dbs res 'pkg1' 'pkg2' 'pkg3'
    assert_equals 0 $?
    assert_equals 0 "${#res[@]}"
}
