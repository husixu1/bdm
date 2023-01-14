source "$BDM_LIBDIR/utils.sh"
source "$BDM_LIBDIR/distro.sh"
source "$BDM_LIBDIR/install.sh"

# $1: source location
# $2: target location
Link() { install:install_link_or_file "symlink" "$1" "$2" "$(id -u)" "$(id -g)" 755; }
# $1: source location
# $2: target location
LinkAsRoot() { install:install_link_or_file "symlink" "$1" "$2" "$(id -u root)" "$(id -g root)" 755; }
# $1: source location
# $2: target location
# $3: user
LinkAsUser() { install:install_link_or_file "symlink" "$1" "$2" "$(id -u "$3")" "$(id -g "$3")" 755; }

# $1: source location
# $2: target location
Copy() { install:install_link_or_file "file" "$1" "$2" "$(id -u)" "$(id -g)" 644; }
# $1: source location
# $2: target location
CopyAsRoot() { install:install_link_or_file "file" "$1" "$2" "$(id -u root)" "$(id -g root)" 644; }
# $1: source location
# $2: target location
# $3: user
CopyAsUser() { install:install_link_or_file "file" "$1" "$2" "$(id -u "$3")" "$(id -g "$3")" 644; }

# $1: target location
NewDir() { install:directory "$1" "$(id -u)" "$(id -g)" 755; }
# $1: target location
NewDirAsRoot() { install:directory "$1" "$(id -u root)" "$(id -g root)" 755; }
# $1: target location
# $2: user
NewDirAsUser() { install:directory "$1" "$(id -u "$2")" "$(id -g "$2")" 755; }

# $1 (optional): source file of the target
# $2: target (file/link/directory) to backup
Backup() { install:backup_if_not_installed "$@"; }

# The directory in which this `bootstrap.sh` resides
THISDIR=$({ cd "$(dirname "${BASH_SOURCE[0]}")" || exit; } && pwd -P)

# install wrapper
bootstrap:__install() {
    export LOG_INDENT=4
    install:transaction_start "$THISDIR.db"
    # install, fail fast
    bootstrap:install
    # purge old db
    install:purge_leftovers
    install:transaction_commit
    unset LOG_INDENT
}

bootstrap:__uninstall() {
    export LOG_INDENT=4
    install:transaction_start "$THISDIR.db"
    install:purge_leftovers
    install:transaction_commit
    unset LOG_INDENT
}
