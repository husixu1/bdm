#!/bin/bash
# Example from `bdm init`: try `bdm install example`, `bdm list -f example`,
# then `bdm uninstall example`. Create your own with `bdm new`.

dotfile.tags() {
    T example
}

# shellcheck disable=all
dotfile.install() {
    # A template ({{greeting}}: CONF__example__greeting, from .profile/),
    # ignoring changed comments (filter from .prelude/)
    T src=hello.conf tgt={{HOME}}/.config/bdm-example/hello.conf filter=example.strip_comments
}

dotfile.post_install() {
    log.inf "Installed: $(sed -n 's/^greeting=//p' "$HOME/.config/bdm-example/hello.conf")"
}
