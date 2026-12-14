# BDM - Bash Dotfile Manager

BDM is a dotfile manager that installs your dotfiles from a centralized repo.
It tracks every file it installs, and tells you what changed. It is also
self-contained script that needs only bash, coreutils and sudo.

![](res/bdm.demo.gif)

**Features**

- **Install modes:** Link, copy or render templates. Existing files are never replaced silently.
- **CURD:** Diff what changed, update, copy edits back, or uninstall.
  - **Installation is transactional:** A failure rolls it back.
- **Dependency management:** Other dotfiles, system or AUR packages, custom functions.
- **Friendly UX:** Per-machine settings, encrypted secrets, hooks, and tags for groups of
  dotfiles.

## Installation

- Requirements: `bash >= 5.0`, `coreutils`, `sudo`.
- Optional: `openssl` (encryption), `diff` (`bdm list -d`), `grep` (faster startup).

```bash
git clone --recursive https://github.com/husixu1/bdm.git
cd bdm && ./compile.sh                # builds ./bdm, a self-contained script
install -Dm755 bdm ~/.local/bin/bdm   # or anywhere in your $PATH
```

## Usage

### Getting started

```bash
bdm init                 # create the dotfile root, ~/.config/bdm, with an example
bdm install example      # install the example dotfile
bdm list -f example      # see its status and files
bdm uninstall example
```

A *dotfile* is a directory with the files to install and a `bootstrap.sh`
recipe that says where they go. Create one with `bdm new <name>` (it opens
the recipe in `$EDITOR`), or turn existing files into one:

```bash
bdm new vim
bdm collect --add -n vim ~/.vimrc   # copy ~/.vimrc into the dotfile
bdm edit vim                        # its recipe: enable the line added for it
bdm install -f vim                  # replace ~/.vimrc with the installed one
```

### Everyday commands

| Command                      | What it does                                         |
|------------------------------|------------------------------------------------------|
| `bdm install vim zsh`        | Install dotfiles, or update installed ones           |
| `bdm install old`            | Update everything installed (`old` = installed)      |
| `bdm install -i gui`         | Install the dotfiles tagged `gui`, and their missing dependencies |
| `bdm list`                   | Status of all dotfiles                               |
| `bdm list -f -d vim`         | ... with their files, and diffs of changed ones      |
| `bdm list -m -t`             | ... with tags, settings and dependencies (as a tree) |
| `bdm collect vim`            | Copy edits of installed copies back to the repository |
| `bdm info ~/.vimrc`          | Which dotfile owns a file, and how                   |
| `bdm edit ~/.vimrc`          | Edit the source of an installed file (in `$DIFF` or vimdiff) |
| `bdm uninstall zsh`          | Remove installed files                               |
| `bdm prune`                  | Forget dotfiles deleted from the repository          |

Dotfiles are named by their directory, or selected by tag (`t:<tag>` if a
dotfile has the same name). Three tags are built in: `all`, `old` (installed)
and `new` (not installed). See `bdm --help` for all options.

### Reading `bdm list`

```
 ┌── Dotfile (✓:bootstrap.sh unchanged, *:changed, ?:missing, !:not installed)
 │┌─ Installation (✓:up to date, !:new files, *:changed files, ✗:files to remove)
[✓*] vim (cli, editor)
  [✓✓] L: vimrc --> /home/me/.vimrc
  [✓*] C: coc-settings.json --> /home/me/.config/nvim/coc-settings.json
   │└─ Target (✓:unchanged, *:changed, ?:missing, ✗:to be removed)
   └── Source (✓:unchanged, *:changed, ?:missing, !:new)
```

Here the installed `coc-settings.json` was edited: `bdm list -d vim` shows the
diff, `bdm collect vim` copies the edit back, `bdm install vim` discards it.

## How it works

### The dotfile root

Everything lives in `~/.config/bdm` (`$XDG_CONFIG_HOME/bdm`), usually a git
repository:

```
~/.config/bdm/
├── bdmrc                  # settings
├── .profile/
│   └── bdmrc-<hostname>   # settings of one machine, loaded by bdmrc
├── .prelude/
│   └── default.sh         # shell code shared by hooks and filters
├── dotfiles/              # a repository: any directory holding dotfiles
│   ├── vim/
│   │   ├── bootstrap.sh   # the recipe
│   │   └── vimrc
│   └── zsh/ ...
└── work/                  # more repositories, e.g. a private git submodule
```

### Templates and settings

Recipes, and files installed with `T`, are *templates*: text whose `{{name}}`
placeholders bdm replaces before use. The values come from settings, set in
`bdmrc` (a bash script) as `CONF__<dotfile>__<name>`:

```bash
CONF__kitty__font_size=13      # bdmrc
```

```
font_size {{font_size}}        # kitty.conf in the kitty dotfile: font_size 13
```

A setting belongs to one dotfile; it is also `$font_size` in that dotfile's
hooks. (In `<dotfile>`, characters other than letters, digits and `_` become
`_`.) Environment variables work too: `{{HOME}}`, `{{XCHOME}}`
(`$XDG_CONFIG_HOME`), `{{DISTRO}}` (`arch`, `ubuntu`, ...). `CONF__bdm__*`
configure bdm itself (see the comments in the generated `bdmrc`), which then
loads `.profile/bdmrc-<hostname>` for per-machine overrides.

Templates are rendered by [bpt](lib/bpt), bundled with bdm (see
[Template syntax](#template-syntax)).

### Installing

`bdm install` checks each dotfile's dependencies, then installs its files in
one transaction (a failure removes the new files and restores replaced ones),
then runs its `post_install` hook. Installed files are recorded in
`~/.local/share/bdm/db`, with copies of each source and target in
`~/.local/share/bdm/persist`. Comparing with these copies tells what changed:

```mermaid
flowchart LR
    S["source<br>(repository)"] -- "L / C / T" --> T["target<br>(installed file)"]
    S -. "compared: Source status" .- PS[("copy of the source")]
    T -. "compared: Target status" .- PT[("copy of the target")]
```

This gives the two status symbols of `bdm list`, and lets bdm update only
what changed and never silently overwrite or remove your edits. Parsed recipes
are cached in `~/.cache/bdm`.

## Writing a recipe

`bootstrap.sh` is a bash script defining a few functions (`bdm new` creates
a commented one):

```bash
dotfile.tags() {
    T cli editor
}

dotfile.deps() {
    D git                                  # another dotfile, installed first
    E nvim install=neovim                  # an executable, from a system package
    F check={{HOME}}/.local/share/nvim/site/autoload/plug.vim \
        method=func install=install_plug   # a file, made by a function
}

dotfile.install() {
    L vimrc {{HOME}}/.vimrc                # link
    C coc-settings.json {{XCHOME}}/nvim/coc-settings.json
    T init.vim {{XCHOME}}/nvim/init.vim    # template, rendered with settings
}

dotfile.post_install() {
    nvim --headless +PlugInstall +qa
}

install_plug() {
    curl -fLo ~/.local/share/nvim/site/autoload/plug.vim --create-dirs \
        https://raw.githubusercontent.com/junegunn/vim-plug/master/plug.vim
}
```

### Installing files

Each line of `dotfile.install` installs one file or directory:

- `L src tgt`: link; edits go straight to the repository.
- `C src tgt`: copy, for programs that rewrite their config or don't follow
  links (`bdm collect` brings edits back).
- `T src tgt`: render the template `src`.

`src` is relative to the dotfile, `tgt` absolute; both may be named
(`src=... tgt=...`). Options:

| Option       | Meaning                                                         |
|--------------|-----------------------------------------------------------------|
| `perm=644`   | Permission (`C` and `T`)                                        |
| `uid=`/`gid=`| Owner and group; targets of another user are installed with sudo |
| `bak=2`      | If `tgt` exists (not from bdm), keep 2 backups (`<tgt>.bdm_bak.<n>`); `bak=-1` replaces it. Default: stop (`bdm install -f` replaces it) |
| `cond=...`   | Install only if `true`, `yes` or a non-zero number      |
| `filter=...` | Ignore some differences when comparing, see [Filters](#filters) |

```bash
dotfile.install() {
    L nvim {{XCHOME}}/nvim                    # a whole directory
    C sshd_config /etc/ssh/sshd_config perm=600 uid=root gid=root
    T src=xinitrc tgt={{HOME}}/.xinitrc bak=1 cond={{with_x}}
}
```

`{{with_x}}` is a setting of this dotfile (`CONF__<dotfile>__with_x=true` in
`bdmrc`). Tags are not template variables.

### Template syntax

Besides `{{name}}`, templates support defaults and conditions:

```
font_size {{font_size or "11"}}                     # 11 if unset
{{if {{DISTRO}} == "arch": "shell /usr/bin/fish"}}  # only on Arch
{{if {{with_x}}: "x11" else: "tty"}}                # setting with_x
```

In a recipe, conditions typically pick a package or feed `cond=`:

```bash
E fd install={{if {{DISTRO}} == "ubuntu": "fd-find" else: "fd"}}
```

See [bpt](lib/bpt) for loops, includes and string operations.

### Dependencies

`dotfile.deps` lists: `D` another dotfile, `E` an executable, `F` a file,
`N` a check function, `V` always installed. `install=` names what to install
(default: the checked name), `method=` how: `sys` (system package manager,
default), `aur` (`CONF__bdm__aur_helper_cmd`) or `func` (a function of the
recipe). bdm only checks dependencies; `bdm install -i` installs missing
ones, `-s` skips them.

```bash
dotfile.deps() {
    D zsh                                        # the zsh dotfile
    E rg install=ripgrep                         # package ripgrep provides rg
    E code method=aur install=visual-studio-code-bin \
        cond={{if {{DISTRO}} == "arch": "true"}}
    N has_rust method=func install=install_rust  # has_rust() checks
    V fonts method=func install=update_fonts     # always run with -i
}

has_rust() { command -v cargo >/dev/null; }
install_rust() { curl -sSf https://sh.rustup.rs | sh -s -- -y; }
update_fonts() { fc-cache -f; }
```

### Hooks

`dotfile.post_install`/`post_uninstall` run after each dotfile,
`dotfile.post_install_all`/`post_uninstall_all` once at the end. They run in
the dotfile's directory, in a clean login shell with the dotfile's settings as
variables; `.prelude/default.sh` imports session variables like `$DISPLAY`.

```bash
dotfile.post_install() {
    systemctl --user restart dunst
    echo "font size: $font_size"     # the setting CONF__dunst__font_size
}

dotfile.post_install_all() {
    log.wrn "Log out and in again to apply the new theme"
}
```

### Secrets

- **Settings**: `PRIV__<dotfile>__<name>`, set to the output of `bdm encrypt`
  (without files, it encrypts typed text). Decrypted only while used.
- **Files**: `bdm encrypt netrc` writes `netrc.bdmenc`; commit only that. The
  recipe still names `netrc`; `bdm collect` re-encrypts edits.

```bash
# bdmrc
PRIV__git__email='<output of bdm encrypt>'   # {{email}} in the git dotfile

# git/bootstrap.sh, with git/netrc.bdmenc in the repository
C netrc {{HOME}}/.netrc perm=600
```

The password is asked once per run, or read from
`CONF__bdm__openssl_keyfile`.

### Filters

A `filter=` command (stdin to stdout) makes bdm ignore irrelevant changes.
For a file it gets the content; for a directory, the entries' paths (sorted,
one per line). It prints what to compare:

```bash
dotfile.install(){
    ...
    C settings.ini {{XCHOME}}/app/settings.ini filter='grep -v ^last_opened='
    L picard {{XCHOME}}/MusicBrainz/Picard filter='grep -v __pycache__'
    T hello.conf {{XCHOME}}/hello.conf filter=example.strip_comments
}
```

Filters and hooks can use functions from `.prelude/*.sh`, like
`example.strip_comments` in the generated `.prelude/default.sh`.

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md).

## License

[![GPLv3 or later](./res/gplv3-or-later.svg)](COPYING)
