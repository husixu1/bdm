#!/bin/bash
# shellcheck disable=SC2317

source prelude.sh

setup_suite() {
    BDM_DB_DIR="$(mktemp -d)"
}

teardown_suite() {
    rm -rf "${BDM_DB_DIR:?}"
}

setup() {
    DB="$(mktemp -p "$BDM_DB_DIR")"
}

teardown() {
    rm "${DB:?}"
}

test_db_save_load() {
    local -A db=([1]=1 [2]=2)
    db.save "$DB" db

    local -A new_db=()
    db.load "$DB" new_db

    assert_equals 2 "${#new_db[@]}"
    assert_equals 1 "${new_db[1]}"
    assert_equals 2 "${new_db[2]}"
    new_db[0]=3

    db.save "$DB" new_db

    local -A new_db2=()
    db.load "$DB" new_db2

    assert_equals 3 "${#new_db2[@]}"
    assert_equals 3 "${new_db2[0]}"
}
