source "$BDM_LIBDIR/utils.sh"
source "$BDM_LIBDIR/distro.sh"
source "$BDM_LIBDIR/transaction.sh"

# The directory in which this `bootstrap.sh` resides
THISDIR=$({ cd "$(dirname "${BASH_SOURCE[0]}")" || exit; } && pwd -P)

# $1: source location
# $2: target location
Link() { transaction:install_link "$1" "$2" "$(id -u)" "$(id -g)" 755; }
# $1: source location
# $2: target location
LinkAsRoot() { transaction:install_link "$1" "$2" "$(id -u root)" "$(id -g root)" 755; }
# $1: source location
# $2: target location
# $3: user
LinkAsUser() { transaction:install_link "$1" "$2" "$(id -u "$3")" "$(id -g "$3")" 755; }

# $1: source location
# $2: target location
Copy() { transaction:install_file "$1" "$2" "$(id -u)" "$(id -g)" 644; }
# $1: source location
# $2: target location
CopyAsRoot() { transaction:install_file "$1" "$2" "$(id -u root)" "$(id -g root)" 644; }
# $1: source location
# $2: target location
# $3: user
CopyAsUser() { transaction:install_file "$1" "$2" "$(id -u "$3")" "$(id -g "$3")" 644; }

# $@: <cmd> [args...] --
# $@+2: target location
Template() { transaction:install_template "$@" "$(id -u)" "$(id -g)" 644; }
# $@: <cmd> [args...] --
# $@+2: target location
TemplateAsRoot() { transaction:install_template "$@" "$(id -u root)" "$(id -g root)" 644; }
# $@: <cmd> [args...] --
# $@+2: target location
# $3: user
TemplateAsUser() { transaction:install_template "$@" "$(id -u "$2")" "$(id -g "$2")" 644; }

# $1: target location
NewDir() { transaction:install_directory "$1" "$(id -u)" "$(id -g)" 755; }
# $1: target location
NewDirAsRoot() { transaction:install_directory "$1" "$(id -u root)" "$(id -g root)" 755; }
# $1: target location
# $2: user
NewDirAsUser() { transaction:install_directory "$1" "$(id -u "$2")" "$(id -g "$2")" 755; }

# $1 (optional): source file of the target
# $2: target (file/link/directory) to backup
Backup() { transaction:backup_if_not_installed "$@"; }

# install wrapper
bootstrap:__install() {
    # TODO: record the hash of the bootstrap.sh, to detect bootstrap.sh changes
    export LOG_INDENT=4
    transaction:start "$THISDIR"
    # install, fail fast
    bootstrap:install
    # purge old db
    transaction:purge_leftovers
    transaction:commit
    unset LOG_INDENT
}

bootstrap:__uninstall() {
    export LOG_INDENT=4
    transaction:start "$THISDIR"
    transaction:purge_leftovers
    transaction:commit
    unset LOG_INDENT
}
