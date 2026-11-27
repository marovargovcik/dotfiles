#!/usr/bin/env bats
# tt ui: the pickers as tabs of one fzf that keeps running in a hidden session; find's codes, the tabs' rows and what
# enter does on each.

# shellcheck source=helpers.bash
source "$BATS_TEST_DIRNAME/helpers.bash"

setup() {
    setup_tt
    git_repo app
    "$tt" new task </dev/null
    task=$(pane_of "$TT_WORKTREES/app/task")
    # A short path, for fzf's socket in it, as for tmux's.
    export TMPDIR=$TMUX_TMPDIR
    tmux set-environment -g TMPDIR "$TMPDIR"
    ui=$TMPDIR/tt-$UID
}

teardown() {
    teardown_tt
}

# plain: stdin without its colours.
plain() { sed $'s/\033\\[[0-9;]*m//g'; }

# ui_session: the session tt ui runs in, here a plain one, tagged with the client and pane it was opened from.
ui_session() {
    tmux new-session -d -s tt-ui \; set -t =tt-ui: @tt_ui_client /dev/pts/99 \; set -t =tt-ui: @tt_ui_pane "$task"
}

# tab <name>: makes it the tab fzf shows.
tab() {
    mkdir -p "$ui"
    echo "$1" >"$ui/ui.tab"
}

# logged_tmux: tmux, logging each call's arguments to $tmp/tmux.log.
logged_tmux() {
    # shellcheck disable=SC2016 # expanded by the stub
    stub tmux 'echo "$*" >>"'"$tmp"'/tmux.log"; exec '"$(command -v tmux)"' "$@"'
}

# ask <path>: what fzf's state says at the path, such as .totalCount, asked on its socket.
ask() { curl -s --unix-socket "$ui/ui.sock" http://localhost | jq -r "$1"; }

# says <path> <value>: whether fzf's state has the value at the path.
says() { [ "$(ask "$1")" = "$2" ]; }

# listed: whether fzf lists as many rows as find has.
listed() { says .totalCount "$("$tt" _pick-rows | wc -l | tr -d ' ')"; }

# order_is <sessions>: whether tt order lists the sessions, on one line.
order_is() { [ "$("$tt" order | tr '\n' ' ')" = "$1" ]; }

@test "find's rows are pick's, each with a code after its id: 0-9, then a-z, top down, and none past z" {
    for _ in $(seq 36); do tmux new-window -d -t keep:; done
    run "$tt" _ui-rows find
    assert_success
    assert_equal "$(cut -f1 <<<"$output")" "$("$tt" _pick-rows | cut -f1)"
    assert_equal "$(cut -f2 <<<"$output" | plain | head -36 | tr -d '\n')" 0123456789abcdefghijklmnopqrstuvwxyz
    assert_equal "$(cut -f2 <<<"$output" | sed -n 37p)" " "
}

@test "tt ui's own session is left out of find and of the session order" {
    ui_session
    run "$tt" _ui-rows find
    refute_output --partial tt-ui
    assert_equal "$("$tt" order | tr '\n' ' ')" "app keep "
}

@test "a tab's actions: its header, its own keys bound and every other tab's not, then its rows" {
    run "$tt" _ui-tab order 120
    assert_success
    assert_output --partial 'unbind(0,1,2,'
    assert_output --partial ',ctrl-a,J,K)+'
    assert_output --partial '+rebind(J,K)+hide-input'
    assert_output --regexp '\+reload-sync\(.*tt _ui-rows order\)\+first$'
    assert_output --regexp $'\033\\[7m 5 order \033\\[0m'
    assert_equal "$(cat "$ui/ui.tab")" order
    run "$tt" _ui-tab find 120
    assert_output --partial '+rebind(0,1,2,'
    assert_output --partial ',z,/,ctrl-x,ctrl-s,ctrl-o)+hide-input'
    assert_output --partial '+change-nth(2,3,4,'
}

@test "the next and previous tab, wrapping around" {
    tab order
    "$tt" _ui-tab next >/dev/null
    assert_equal "$(cat "$ui/ui.tab")" find
    "$tt" _ui-tab prev >/dev/null
    assert_equal "$(cat "$ui/ui.tab")" order
    "$tt" _ui-tab prev >/dev/null
    assert_equal "$(cat "$ui/ui.tab")" restore
}

@test "an unknown tab is refused" {
    run "$tt" _ui-tab nope
    assert_failure
    assert_output "tt: no tab nope; tabs: find agents archive restore order"
}

@test "enter on find switches the client the ui was opened from to the row, which leaves the ui" {
    ui_session
    tab find
    logged_tmux
    run "$tt" _ui-enter "$(tag app:1 window_id)"
    grep -qxF "switch-client -c /dev/pts/99 -t $(tag app:1 window_id) ; select-window -t $(tag app:1 window_id) ; select-pane -t $(tag app:1 window_id) ; set -u -t =tt-ui: @tt_ui_client" "$tmp/tmux.log"
}

@test "enter on order goes to the session" {
    ui_session
    tab order
    logged_tmux
    run "$tt" _ui-enter app
    grep -qF "switch-client -c /dev/pts/99 -t $(tag app session_id) ;" "$tmp/tmux.log"
}

@test "enter on a row that goes nowhere does nothing" {
    tab agents
    run "$tt" _ui-enter -
    assert_success
    assert_output ""
}

@test "agents: this pane or all of them to either agent, what changes nothing dimmed; each row's id is its command" {
    ui_session
    agent_in "$task"
    run "$tt" _ui-rows agents
    assert_success
    assert_line --index 0 $'-\t\033[2mthis pane → claude\033[0m'
    assert_line --index 1 "switch --force codex $task"$'\tthis pane → codex (gpt-6.2-sol)'
    assert_line --index 2 $'-\t\033[2mall panes → claude\033[0m'
    assert_line --index 3 $'switch --force codex\tall panes → codex (gpt-6.2-sol) (1)'
}

@test "enter on agents: a switch runs in the background and closes the ui; a model is set, and the rows reload" {
    ui_session
    agent_in "$task"
    tab agents
    run "$tt" _ui-enter "switch --force codex $task"
    # shellcheck disable=SC2016 # the close action's own shell expands it
    assert_output --regexp '^execute-silent\[.*tmux switch-client -c "\$c" -l \|\| tmux switch-client -c "\$c" -n; '

    eventually prompted codex "$TT_WORKTREES/app/task" "moved this pane from Claude Code to you"
    run "$tt" _ui-enter "switch --set-model codex gpt-x"
    assert_output --regexp '^reload-sync\(.*tt _ui-rows agents\)\+change-footer\(enter: switch '
    assert_equal "$(cat "$XDG_STATE_HOME/tt/model/codex")" gpt-x
}

@test "archive: enter archives the tasks selected, in the terminal" {
    tab archive
    run "$tt" _ui-enter "$(tag app:1 window_id)"
    assert_output --regexp "^execute\(.*tt _ui-archive $(tag app:1 window_id)\)\+reload-sync\(.*tt _ui-rows archive --status\)$"
    run "$tt" _ui-archive "$(tag app:1 window_id)"
    assert_success
    assert [ ! -e "$TT_WORKTREES/app/task" ]
}

@test "restore: the archived tasks newest first; enter brings one back and goes to it" {
    "$tt" new other </dev/null
    "$tt" archive "$(window_of "$TT_WORKTREES/app/task")" "$(window_of "$TT_WORKTREES/app/other")" 2>/dev/null
    run "$tt" _ui-rows restore
    assert_equal "$(cut -f1 <<<"$output" | tr '\n' ' ')" "2 1 "
    assert_line --index 0 --partial ' app            other '
    ui_session
    logged_tmux
    run "$tt" _ui-restore 1
    assert [ -d "$TT_WORKTREES/app/task" ]
    assert_equal "$(cut -f3 "$XDG_STATE_HOME/tt/archive.tsv")" other
    grep -qF "switch-client -c /dev/pts/99 -t $(pane_of "$TT_WORKTREES/app/task") ;" "$tmp/tmux.log"
}

@test "up starts the ui: fzf on find in its own session, without a status line, kept current by tt _notify" {
    rm "$tmp/bin/fzf"
    run "$tt" up
    assert_success
    eventually tmux has-session -t =tt-ui
    assert_equal "$(tmux show -v -t =tt-ui: status)" off
    eventually listed
    eventually shows tt-ui ' 1 find '
    tmux new-window -d -t keep:
    "$tt" _notify
    eventually listed
}

@test "find: / searches, a session's row staying above what it finds; esc ends the search" {
    rm "$tmp/bin/fzf"
    "$tt" up
    eventually listed
    # Apart, as typed: in one read, fzf takes the t as a code before / has unbound the codes.
    tmux send-keys -t tt-ui /
    sleep 0.2
    tmux send-keys -t tt-ui task
    eventually says .matchCount 2
    assert_equal "$(ask '.matches[].text' | cut -f1 | tr '\n' ' ')" "$(tag app session_id) $(tag app:1 window_id) "
    tmux send-keys -t tt-ui Escape
    eventually says .query ""
    eventually says .matchCount "$(ask .totalCount)"
}

@test "find: a code goes to its row, and one past the last row goes nowhere" {
    rm "$tmp/bin/fzf"
    "$tt" up
    eventually listed
    logged_tmux
    tmux set -t =tt-ui: @tt_ui_client /dev/pts/99
    tmux send-keys -t tt-ui z
    sleep 0.5
    run grep -c switch-client "$tmp/tmux.log"
    assert_output 0
    tmux send-keys -t tt-ui 2
    eventually grep -qF "switch-client -c /dev/pts/99 -t $(tag app:1 window_id) ;" "$tmp/tmux.log"
}

@test "alt-5 shows the order tab, and J moves the session under the cursor down" {
    rm "$tmp/bin/fzf"
    "$tt" up
    eventually listed
    tmux send-keys -t tt-ui M-5
    eventually says '.current.text | split("\t")[0]' app
    tmux send-keys -t tt-ui J
    eventually order_is "keep app "
}
