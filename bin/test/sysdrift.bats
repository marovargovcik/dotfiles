#!/usr/bin/env bats
# sysdrift: edits to packages' files in /etc, then the files no package owns.

# shellcheck source=helpers.bash
source "$BATS_TEST_DIRNAME/helpers.bash"

setup() {
    isolate find comm sort diff readlink wc ln
    export SYSDRIFT_ROOT=$tmp/root
    stub id 'echo 0'
    # shellcheck disable=SC2016 # expanded by the stub
    stub xetcchanges 'echo xetcchanges "$@" >>"'"$tmp"'/calls"; cat "'"$tmp"'/diffs" 2>/dev/null'
    # shellcheck disable=SC2016 # expanded by the stub
    stub xbps-query 'case $2 in
"/etc/*") echo "elogind-255_1: /etc/elogind/logind.conf (configuration file)"
    echo "runit-void-1_1: /etc/sv/cronie/run (regular file)" ;;
esac'
    stub xbps-alternatives 'printf "crond\n - cronie (current)\n  - crond:/etc/sv/cronie\n  - crontab.1:/usr/share/man/man1/cronie-crontab.1\n"'
    mkdir -p "$SYSDRIFT_ROOT"/{etc/elogind,etc/sv/cronie,etc/udev/rules.d,etc/ssl/certs,usr/local/bin,opt/Vendor/lib}
    touch "$SYSDRIFT_ROOT"/etc/elogind/logind.conf "$SYSDRIFT_ROOT"/etc/sv/cronie/run
}

@test "edits to packages' files come first, from xetcchanges" {
    run "$bin/sysdrift"
    assert_success
    assert_equal "$(calls)" "xetcchanges"
}

@test "a skipped file's diff goes, the next file's stays" {
    printf '%s\n' '--- cups-2.4_1/etc/cups/printers.conf' '+++ /etc/cups/printers.conf' '+<Printer x>' \
        '--- base-files-1_1/etc/fstab' '+++ /etc/fstab' '+tmpfs /tmp' >"$tmp/diffs"
    run "$bin/sysdrift"
    assert_output "--- base-files-1_1/etc/fstab
+++ /etc/fstab
+tmpfs /tmp"
}

@test "what the ignore file names is skipped, in the diffs too" {
    printf '%s\n' '--- base-files-1_1/etc/hosts' '+++ /etc/hosts' '+127.0.0.1 x' >"$tmp/diffs"
    mkdir -p "$SYSDRIFT_ROOT/opt/Mine"
    touch "$SYSDRIFT_ROOT/opt/Mine/app" "$SYSDRIFT_ROOT/usr/local/bin/mine"
    printf '%s\n' '# not in the repo' '^/opt/Mine/' '' '^/usr/local/bin/mine$' '^/etc/hosts$' >"$tmp/ignore"
    run "$bin/sysdrift" "$tmp/ignore"
    assert_output ""
}

@test "a file no package owns comes in full; owned ones don't come at all" {
    echo 'ACTION=="add"' >"$SYSDRIFT_ROOT/etc/udev/rules.d/99-x.rules"
    run "$bin/sysdrift"
    assert_output "--- /dev/null
+++ /etc/udev/rules.d/99-x.rules
@@ -0,0 +1 @@
+ACTION==\"add\""
}

@test "a link comes as its target, unless xbps-alternatives made it" {
    ln -s /usr/share/zoneinfo/Europe/Bratislava "$SYSDRIFT_ROOT/etc/localtime"
    ln -s cronie "$SYSDRIFT_ROOT/etc/sv/crond"
    run "$bin/sysdrift"
    assert_output "/etc/localtime -> /usr/share/zoneinfo/Europe/Bratislava"
}

@test "a binary file comes as its size, a vendor tree in /opt as one line" {
    printf '\0\1\2' >"$SYSDRIFT_ROOT/usr/local/bin/tool"
    touch "$SYSDRIFT_ROOT"/opt/Vendor/{app,lib/a.so,lib/b.so}
    run "$bin/sysdrift"
    assert_output "/opt/Vendor: 3 files, no package
/usr/local/bin/tool: binary, 3 bytes"
}

@test "what tools write, and secrets, are skipped" {
    touch "$SYSDRIFT_ROOT"/etc/{shadow,gshadow-,passwd-,ld.so.cache,ssl/certs/abc.0}
    run "$bin/sysdrift"
    assert_output ""
}
