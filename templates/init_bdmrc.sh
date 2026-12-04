#!/bin/bash
# shellcheck disable=SC2034

# BDM configs
declare -A CONF__bdm=(
    # Set how to handle dependencies required by dotfiles.
    # Possible values:
    #   * skip: skip dependency checking. Install dotfiles only.
    #   * check: checks dependency, and refuse to install dotfile when check fails.
    #   * install: install missing dependencies using package manager or pkgsrc.
    # Can be overridden with command-line arguments.
    [depends]=check

    # Set AUR helper for archlinux
    # AUR packages will be installed as `<aur_helper_cmd> <pkg1> <pkg2> ...`
    [aur_helper_cmd]="yay -S --noconfirm"

    # Default permission for copy files
    [file_copy_default_perm]=644

    # Default permission for copy directories
    [dir_copy_default_perm]=755

    # Iterations for openssl key generation. (Default: 100000 if not specified)
    [openssl_iters]=100000

    # Path to the file that stores the encryption password
    # If left empty, will ask for password when decrypting is needed.
    [openssl_keyfile]=""

    # Max number of parallel jobs when building the dotfile cache.
    # (Default: number of CPU cores if not specified)
    [max_jobs]=""

    # Command to show file differences with (`bdm list -d`), called as
    # `<diff_cmd> <old> <new>`. Can be overridden with `-dc <cmd>`.
    # e.g. "diff --color", "git diff --no-index". (Default: diff)
    [diff_cmd]=""
)

# pkgsrc configs
declare -A CONF__pkgsrc=(
    # The pkgsrc source tree (absolute path). A dependency with method=user
    # builds install=<category>/<package> from it, e.g. install=editors/vim
    [src_root]=""

    # Where pkgsrc is installed (its bin/bmake is used to build packages)
    # Path must be absolute and contains no symlinks
    [prefix]=""

    # Custom additional pkgsrc packages for userland dotfile management
    # use '~' at the beginning of the path to represent $HOME
    [packages_dir]="$HOME/.config/bdm/pkgsrc_pkgs"
)

for var_name in "${!CONF__@}"; do
    declare -n var="$var_name"
    [[ "${var@a}" == "A" ]] || continue
    # e.g. CONF__bdm[depends] -> CONF__bdm__depends
    for key in "${!var[@]}"; do declare "${var_name}__${key}"="${var[$key]}"; done
done
unset -n var
unset var_name key

# Import per-machine settings (profiles)
__bdm_machine_id=''
[[ ! -r /etc/machine-id ]] || __bdm_machine_id="$(</etc/machine-id)"
for __bdm_profile in \
    "${BASH_SOURCE[0]%/*}/.profile/bdmrc-$HOSTNAME-$__bdm_machine_id" \
    "${BASH_SOURCE[0]%/*}/.profile/bdmrc-$HOSTNAME" \
    "${BASH_SOURCE[0]%/*}/.profile/bdmrc-default"; do
    # shellcheck source=/dev/null
    [[ ! -f "$__bdm_profile" ]] || { source "$__bdm_profile" && break; }
done
unset __bdm_machine_id __bdm_profile
