#!/usr/bin/env bats
# clip-menu: the cliphist history in fuzzel; copy, remove an entry, or clear all.

# shellcheck source=helpers.bash
source "$BATS_TEST_DIRNAME/helpers.bash"

setup() {
    isolate cut mv ls
    printf '3\thello\n2\t[[ binary data 12 KiB png 640x480 ]]\n1\t[[ binary data 9 KiB jpg 320x200 ]]\n' >"$tmp/history"
    # shellcheck disable=SC2016 # expanded by the stub
    stub cliphist 'echo cliphist "$@" >>"'"$tmp"'/calls"
case $1 in
list) cat "'"$tmp"'/history" ;;
decode) id=$(cut -f1); echo "content $id" ;;
delete) id=$(cut -f1); grep -v "^$id	" "'"$tmp"'/history" >"'"$tmp"'/h"; mv "'"$tmp"'/h" "'"$tmp"'/history" ;;
esac'
    # shellcheck disable=SC2016 # expanded by the stub
    stub wl-copy 'echo wl-copy "$(cat)" >>"'"$tmp"'/calls"'
}

# fuzzel_answers <exit:line...>: a fuzzel that appends each menu it's shown to
# $tmp/menu and answers each call with the next pick: that line, that exit code
# (10 and 11 are clip-menu's shift+delete and ctrl+shift+delete).
fuzzel_answers() {
    printf '%s\n' "$@" >"$tmp/picks"
    # shellcheck disable=SC2016 # expanded by the stub
    stub fuzzel 'cat >>"'"$tmp"'/menu"; echo --- >>"'"$tmp"'/menu"
pick=$(head -1 "'"$tmp"'/picks")
sed -i 1d "'"$tmp"'/picks"
[ -n "$pick" ] || exit 1
printf "%b\n" "${pick#*:}"
exit "${pick%%:*}"'
}

@test "the menu: a PNG gets its thumbnail as the icon, other entries none" {
    fuzzel_answers ''
    run "$bin/clip-menu"
    thumb=$HOME/.cache/clip-menu/2.png
    assert_equal "$(cat -v "$tmp/menu")" "3	hello
2	[[ binary data 12 KiB png 640x480 ]]^@icon^_$thumb
1	[[ binary data 9 KiB jpg 320x200 ]]
---"
    assert_equal "$(cat "$thumb")" "content 2"
}

@test "enter copies the entry back" {
    fuzzel_answers '0:3\thello'
    run "$bin/clip-menu"
    assert_success
    assert_equal "$(calls | tail -2)" "cliphist decode
wl-copy content 3"
}

@test "shift+delete removes the entry and its thumbnail, and reopens the list" {
    fuzzel_answers '10:2\t[[ binary data 12 KiB png 640x480 ]]' ''
    run "$bin/clip-menu"
    assert_equal "$(calls | grep -v list | tail -1)" "cliphist delete"
    assert [ ! -e "$HOME/.cache/clip-menu/2.png" ]
    assert_equal "$(sed -n '/^---$/,$p' "$tmp/menu" | sed 1d)" "3	hello
1	[[ binary data 9 KiB jpg 320x200 ]]
---"
}

@test "ctrl+shift+delete clears the history and the thumbnails" {
    fuzzel_answers '11:3\thello'
    run "$bin/clip-menu"
    assert_equal "$(calls | grep -v list | tail -1)" "cliphist wipe"
    assert_equal "$(ls "$HOME/.cache/clip-menu")" ""
}

@test "a thumbnail whose entry left the history goes" {
    mkdir -p "$HOME/.cache/clip-menu"
    touch "$HOME/.cache/clip-menu/99.png"
    fuzzel_answers ''
    run "$bin/clip-menu"
    assert [ ! -e "$HOME/.cache/clip-menu/99.png" ]
}
