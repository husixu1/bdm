#!/bin/bash

dotfile.tags() {
    : # T - Tag

    # e.g.
    # T root
    # T gui
    # T {{if {{DISTRO}} == "arch": "arch"}}
    # T a b c  # <- This specifies three tags tag: a, b, and c
    # T "a b c"  # <- This specifies one tag: `a b c`
}

dotfile.deps() {
    : # D - Dotfiles, E - Executable, F - File, N - Function, V - Virtual
    # Args:
    #   check: Dependency target to check (can be specified positionally)
    #   method: Method for installing the target (ignored for 'D')
    #       sys: System package manager (default)
    #       aur: Archlinux AUR package manager
    #       user: Userland package manager pkgsrc
    #       func: function specified by 'install'
    #   install: Install target. Defaults to name specified by 'check'
    #   cond: Install condition: true, yes (any case) or a non-zero integer.
    #       Anything else (false, no, 0, empty) skips it.

    # e.g.
    # D bash
    # E vim
    # E check=nvim method=aur install=neovim-qt cond={{if {{DISTRO}} == 'arch': 'true'}}
    # E check=nvim method=aur install=neovim cond={{if {{DISTRO}} != 'arch': 'true'}}
    # F check=/usr/bin/git install=git
    # N check=check_pyenv method=func install=install_pyenv
    # V virtual1 method=func install=func
    # V virtual2 method=aur install=act
}

# shellcheck disable=all
dotfile.install() {
    : # L - Link, C - Copy, T - Template
    # Args:
    #   src: Source path (relative)
    #   tgt: Target path (absolute)
    #   perm: Permission. not applicable to the 'L' command.
    #   uid: User ID
    #   gid: Group ID
    #   bak: What to do if the target exists (and was not installed by bdm)
    #       0: stop the installation (default; `bdm install -f` overwrites)
    #       >0: back it up, keeping this many backups (<tgt>.bdm_bak.<n>)
    #       <0: overwrite it, no backup
    #   cond: Install condition: true, yes (any case) or a non-zero integer.
    #       Anything else (false, no, 0, empty) skips it.
    #   filter: Command (stdin to stdout) applied before comparing source and
    #       target, e.g. to ignore lines an app rewrites. For a directory it
    #       reads the entries' relative paths (sorted, one per line) and prints
    #       those to compare, e.g. filter='grep -v __pycache__'.
    #       May use functions from .prelude/.

    # e.g.
    # L src=a.conf tgt=/etc/a.conf bak=0
    # C src=b.conf tgt={{HOME}}/.b.conf perm=644 uid=user gid=user bak=1 cond={{if {{DISTRO}} == 'arch': 'true'}}
    # C src=dirA tgt={{HOME}}/dirA bak=2 cond=true
    # T src=c.template tgt=/etc/{{c_tgt}} perm=755 uid=root gid=root bak=0 cond=true
}

dotfile.post_install() {
    : # Commands to execute after installing this package
}

dotfile.post_install_all() {
    : # Commands to execute after installing all packages (usually for messages)

    # e.g.
    # log.wrn "Further human intervention required ..."
}

dotfile.post_uninstall() {
    : # Commands to execute after uninstalling this package
}

dotfile.post_uninstall_all() {
    : # Commands to execute after uninstalling all packages (usually for messages)

    # e.g.
    # log.wrn "Further human intervention required ..."
}
