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

# Saved through a temporary file: a failed save keeps the old db intact
test_db_save_atomic() {
    local -A db=([a]="x y" [b]=$'1\n2')
    db.save "$DB" db
    assert_equals 0 $?
    assert_equals "" "$(find "$BDM_DB_DIR" -name '*.tmp.*')"

    local dir="$BDM_DB_DIR/ro"
    mkdir -p "$dir" && db.save "$dir/x.db" db && chmod 500 "$dir"
    local -A db2=([c]=z)
    db.save "$dir/x.db" db2 2>/dev/null
    assert_not_equals 0 $?
    local -A loaded=()
    db.load "$dir/x.db" loaded
    assert_equals $'1\n2' "${loaded[b]}"
    assert_equals "" "${loaded[c]:-}"
    chmod 700 "$dir" && rm -rf -- "${dir:?}"
}
