#!/usr/bin/env bats
# screenshot: slurp picks a region, window or screen and grim shoots it.

# shellcheck source=helpers.bash
source "$BATS_TEST_DIRNAME/helpers.bash"

setup() {
    isolate jq date
    stub swaymsg 'echo '"'"'{"nodes": [
        {"pid": 1, "visible": true, "rect": {"x": 0, "y": 30, "width": 960, "height": 1050}},
        {"pid": 2, "visible": false, "rect": {"x": 0, "y": 30, "width": 1920, "height": 1050}},
        {"nodes": [{"pid": 3, "visible": true, "rect": {"x": 960, "y": 30, "width": 960, "height": 1050}}]}
    ]}'"'"
    # shellcheck disable=SC2016 # expanded by the stub
    stub grim 'echo grim "$@" >>"'"$tmp"'/calls"; touch "${@: -1}"'
    logged wl-copy notify-send
}

# slurp_answers <geometry>: a slurp that keeps the boxes it's offered in
# $tmp/boxes and answers with the geometry, or cancels when it's empty.
slurp_answers() {
    stub slurp 'cat >"'"$tmp"'/boxes"; [ -n "'"$1"'" ] && echo "'"$1"'"'
}

@test "slurp is offered the visible windows" {
    slurp_answers ''
    run "$bin/screenshot"
    assert_equal "$(cat "$tmp/boxes")" "0,30 960x1050
960,30 960x1050"
}

@test "the picked geometry lands in the pictures folder and on the clipboard" {
    slurp_answers '10,20 300x200'
    run "$bin/screenshot"
    assert_success
    file=$(echo "$HOME"/pictures/*_grim.png)
    assert_equal "$(calls)" "grim -g 10,20 300x200 $file
wl-copy -t image/png
notify-send -i $file Screenshot $(basename "$file")"
}

@test "user-dirs.dirs picks the folder" {
    mkdir -p "$HOME/.config"
    # shellcheck disable=SC2016 # expanded when the script sources it
    echo 'XDG_PICTURES_DIR="$HOME/shots"' >"$HOME/.config/user-dirs.dirs"
    slurp_answers '10,20 300x200'
    run "$bin/screenshot"
    assert [ -f "$(echo "$HOME"/shots/*_grim.png)" ]
}

@test "escape shoots nothing" {
    slurp_answers ''
    run "$bin/screenshot"
    assert_success
    assert_equal "$(calls)" ""
}
