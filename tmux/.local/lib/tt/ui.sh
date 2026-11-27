# shellcheck shell=bash
# tt ui: tt's pickers as the tabs of one fzf: find (tt pick), agents (tt switch's menu), archive, restore and order.
# The fzf keeps running in a session of its own, $ui_session, so a shortcut shows it at once: tt ui tells it which tab
# to show, on its --listen socket, then switches the client to the session; closing switches it back. Not a popup:
# one would hold a second tmux client attached to the session, and tmux waits 500ms after each esc there, for
# answers the popup never gives to its queries. A tab change is fzf actions (new rows, header and key bindings), not
# a new picker. Rows stay current through tt _notify.
#
# find starts without a query: every row has a code (0-9, then a-z, top down), and typing one goes to that row; / starts
# a search, and esc ends it. A go switches the client the ui was opened on (switch-client -c) to the row.

[ -z "${tt_lib_ui:-}" ] || return 0
tt_lib_ui=1

# shellcheck source=pick.sh
source "${BASH_SOURCE[0]%/*}/pick.sh"
# shellcheck source=archive.sh
source "${BASH_SOURCE[0]%/*}/archive.sh"
# shellcheck source=switch.sh
source "${BASH_SOURCE[0]%/*}/switch.sh"

ui_tabs=(find agents archive restore order)
# fzf listens here, and reads its tab from ui_tab_file: what tt _notify's reload and enter act on.
ui_sock=$pickers/ui.sock
ui_tab_file=$pickers/ui.tab
# How wide find's rows were when last listed, for its preview to take the rest.
ui_find_width=$pickers/ui.find-width
ui_codes=0123456789abcdefghijklmnopqrstuvwxyz
# The keys only one tab binds: find's codes, search and row keys; archive's select-all; order's moves.
ui_code_keys=0,1,2,3,4,5,6,7,8,9,a,b,c,d,e,f,g,h,i,j,k,l,m,n,o,p,q,r,s,t,u,v,w,x,y,z
ui_find_keys="$ui_code_keys,/,ctrl-x,ctrl-s,ctrl-o"
ui_tab_keys="$ui_find_keys,ctrl-a,J,K"

# ui_current: the tab fzf shows.
ui_current() { cat "$ui_tab_file" 2>/dev/null || echo find; }

# ui_go_cmd: the shell command that goes to the row ({1}): the client the ui was opened on switches there, and is no
# longer the ui's (@tt_ui_client).
ui_go_cmd() {
    # shellcheck disable=SC2016 # the shell fzf runs it in expands it
    printf 'tmux switch-client -c "$(tmux show -qv -t =%s: @tt_ui_client)" -t {1} \\; select-window -t {1} \\; ' \
        "$ui_session"
    printf 'select-pane -t {1} \\; set -u -t =%s: @tt_ui_client' "$ui_session"
}

# ui_go <target>: ui_go_cmd's go, from tt.
ui_go() {
    local client
    client=$(tmux show -qv -t "=$ui_session:" @tt_ui_client)
    tmux switch-client ${client:+-c "$client"} -t "$1" \; select-window -t "$1" \; select-pane -t "$1" \; \
        set -u -t "=$ui_session:" @tt_ui_client
}

# ui_close: the fzf action that closes the ui: the client goes back to the session it came from (or the next one, if
# that's gone), and is no longer the ui's.
# shellcheck disable=SC2016 # the shell fzf runs it in expands it
ui_close() {
    printf 'execute-silent[c=$(tmux show -qv -t =%s: @tt_ui_client); tmux switch-client -c "$c" -l || ' "$ui_session"
    printf 'tmux switch-client -c "$c" -n; tmux set -u -t =%s: @tt_ui_client]\n' "$ui_session"
}

# ui_find_rows: pick's rows, each with its code after its id; their width (in characters, as shown, with the code)
# goes to $ui_find_width. LC_ALL=C: the width counts characters from UTF-8 bytes, as pick-rows.awk does.
ui_find_rows() {
    mkdir -p "$pickers"
    pick_rows | LC_ALL=C awk -F'\t' -v codes="$ui_codes" -v out="$ui_find_width" '{
        t = $2
        gsub(/\033\[[0-9;]*m|[\200-\277]/, "", t)
        if (length(t) > w) w = length(t)
        c = substr(codes, NR, 1)
        sub(/\t/, "\t" (c == "" ? " " : "\033[1;36m" c "\033[0m") "\t")
        print
    } END { print w + 2 >out }'
}

# ui_agents_rows: tt switch's menu as rows, for the pane the ui was opened from: this pane or all of them to either
# agent, then Codex's models. A row's id is the tt command it runs; one that would change nothing is dimmed, its id -.
ui_agents_rows() {
    local pane cur to name n busy cm slug desc
    pane=$(tmux show -qv -t "=$ui_session:" @tt_ui_pane)
    cur=$(tmux display -p -t "${pane:-none}" "#{?$live,#{@agent},}" 2>/dev/null) || cur=
    for to in claude codex; do
        name="this pane → $(on "$to")"
        if [ -n "$cur" ] && [ "$cur" != "$to" ]; then
            printf 'switch --force %s %s\t%s\n' "$to" "$pane" "$name"
        else
            printf -- '-\t\033[2m%s\033[0m\n' "$name"
        fi
    done
    for to in claude codex; do
        read -r n busy < <(agent_panes | awk -F'\t' -v a="$to" '$2 != a { n++; if ($3 == "working") b++ }
            END { print n + 0, b + 0 }')
        name="all panes → $(on "$to")"
        if [ "$n" -gt 0 ]; then
            name+=" ($n"
            [ "$busy" -eq 0 ] || name+=", $busy working"
            name+=")"
        fi
        if [ "$n" -gt 0 ] || [ "$(provider)" != "$to" ]; then
            printf 'switch --force %s\t%s\n' "$to" "$name"
        else
            printf -- '-\t\033[2m%s\033[0m\n' "$name"
        fi
    done
    cm=$(model codex)
    while IFS=$us read -r slug _ desc; do
        if [ "$slug" = "$cm" ]; then
            printf -- '-\t\033[2mcodex model: %s  %s\033[0m ◀\n' "$slug" "${desc:0:50}"
        else
            printf 'switch --set-model codex %s\tcodex model: %s  %s\n' "$slug" "$slug" "${desc:0:50}"
        fi
    done < <(codex_models | fields)
}

# ui_restore_rows: the archive log, newest first, each row's id its line.
ui_restore_rows() {
    [ -s "$log" ] || return 0
    awk -F'\t' '{ k = split($2, r, "/"); l[NR] = sprintf("%d\t%s  %-14s %-28s %s", NR, $1, r[k], $3, $6) }
        END { for (i = NR; i > 0; i--) print l[i] }' "$log"
}

# ui_order_rows: the sessions in order, each with its window count dimmed.
ui_order_rows() {
    awk -F'\t' 'NR == FNR { w[$1] = $2; next } { printf "%s\t%s \033[2m%s\033[0m\n", $0, $0, w[$0] }' \
        <(tmux list-sessions -F "#{session_name}$tab#{session_windows} window#{?#{==:#{session_windows},1},,s}") \
        <(session_order)
}

# ui_rows [tab] [--status]: the tab's rows, the tab fzf shows by default (as tt _notify reloads it): archive's with
# their statuses then, which take a second.
ui_rows() {
    local which=${1:-$(ui_current)} status=${2:-}
    [ -n "${1:-}" ] || status=--status
    case $which in
    find) ui_find_rows ;;
    agents) ui_agents_rows ;;
    archive) rows "$status" ;;
    restore) ui_restore_rows ;;
    order) ui_order_rows ;;
    esac
}

# ui_header <tab>: the tabs, the one shown in reverse video, and alt+N to go to each.
ui_header() {
    local t i=0 out=''
    for t in "${ui_tabs[@]}"; do
        i=$((i + 1))
        if [ "$t" = "$1" ]; then out+=$'\033[7m'" $i $t "$'\033[0m'; else out+=" $i $t "; fi
        out+=' '
    done
    printf '%s \033[2malt-1..5 or ctrl-h/ctrl-l: tab\033[0m' "$out"
}

# ui_footer <tab>: the tab's keys.
ui_footer() {
    case $1 in
    find)
        echo '0-9 a-z: go  enter: go  /: search  ctrl-o: open PR  ctrl-x: kill row  ctrl-s: kill session  esc: close'
        ;;
    agents)
        local m
        m=$(model "$(provider)")
        echo "enter: switch  esc: close    new agents start $(provider)${m:+ · $m}"
        ;;
    archive) echo 'tab: select  ctrl-a: all  enter: archive  esc: close' ;;
    restore) echo 'enter: restore  esc: close' ;;
    order) echo 'J/K: move the session down/up  enter: go  esc: close' ;;
    esac
}

# ui_tab <tab|next|prev> [columns]: the fzf actions that show the tab, and makes it the one fzf shows. The rows come
# from fzf's reload, after the header has changed, so the ui opening on the tab needn't wait for them. find's
# preview takes the width its last rows left beside them, as pick's does (columns: fzf's width, $FZF_COLUMNS inside
# fzf). The query is cleared before these actions, not by them: from a transform, fzf 0.74 brings it back on
# hide-input.
ui_tab() {
    local which=$1 cols=${2:-${FZF_COLUMNS:-120}} self a i list query root
    self=$(printf %q "$0")
    case $which in
    next | prev)
        for ((i = 0; i < ${#ui_tabs[@]}; i++)); do [ "${ui_tabs[i]}" = "$(ui_current)" ] && break; done
        [ "$which" = next ] && i=$((i + 1)) || i=$((i - 1 + ${#ui_tabs[@]}))
        which=${ui_tabs[i % ${#ui_tabs[@]}]}
        ;;
    find | agents | archive | restore | order) ;;
    *) die "no tab $which; tabs: ${ui_tabs[*]}" ;;
    esac
    mkdir -p "$pickers"
    echo "$which" >"$ui_tab_file"
    a="unbind($ui_tab_keys)+clear-multi+change-prompt(> )"
    a+="+change-header($(ui_header "$which"))+change-footer($(ui_footer "$which"))"
    case $which in
    find)
        [ -s "$ui_find_width" ] || ui_find_rows >/dev/null
        read -r list <"$ui_find_width"
        list=$((list + 4))
        a+="+rebind($ui_find_keys)+hide-input+change-multi(0)+change-nth($(pick_nth 2))"
        a+="+change-preview($self _preview {1})"
        a+="+change-preview-window[right,$((cols - list)),follow,<$((list + 60))(down,50%,follow)]+show-preview"
        ;;
    archive)
        a+="+rebind(ctrl-a)+show-input+change-multi+change-nth(..)+change-preview($self _preview {1})"
        a+="+change-preview-window(right,50%,follow)+show-preview"
        ;;
    restore)
        # The repo of the pane the ui was opened from, as restore's own picker starts on; ctrl-u clears it.
        root=$(repo_root "$(tmux display -p -t "$(tmux show -qv -t "=$ui_session:" @tt_ui_pane)" \
            '#{pane_current_path}' 2>/dev/null)" 2>/dev/null) && query="'${root##*/} " || query=
        a+="+show-input+change-multi(0)+change-nth(..)+hide-preview+change-query($query)"
        ;;
    order) a+="+rebind(J,K)+hide-input+change-multi(0)+change-nth(..)+hide-preview" ;;
    agents) a+="+hide-input+change-multi(0)+change-nth(..)+hide-preview" ;;
    esac
    a+="+reload-sync($self _ui-rows $which)+first"
    [ "$which" != archive ] || a+="+reload($self _ui-rows archive --status)"
    echo "$a"
}

# ui_enter <id...>: what enter does on the tab's rows (the selected ones, or the one under the cursor), as fzf actions.
ui_enter() {
    local self args
    self=$(printf %q "$0")
    [ $# -gt 0 ] && [ "$1" != - ] || return 0
    case $(ui_current) in
    find) ui_go "$1" ;;
    order) ui_go "$(tmux display -p -t "=$1:" '#{session_id}')" ;;
    agents)
        read -ra args <<<"$1"
        if [ "${args[1]}" = --set-model ]; then
            "$0" "${args[@]}" >/dev/null 2>&1
            echo "reload-sync($self _ui-rows agents)+change-footer($(ui_footer agents))"
        else
            tmux run-shell -b "$self $(printf '%q ' "${args[@]}") >/dev/null"
            ui_close
        fi
        ;;
    archive) printf 'execute(%s _ui-archive %s)+reload-sync(%s _ui-rows archive --status)\n' "$self" "$*" "$self" ;;
    restore) printf 'execute(%s _ui-restore %s)\n' "$self" "$1" ;;
    esac
}

# ui_wait: after a failure, holds what it printed on screen until a key.
ui_wait() { read -rsn1 -p $'\npress a key' </dev/tty || true; }

# ui_archive <window...>: archive's enter, in the terminal, for its progress and errors.
ui_archive() { archive_cmd "$@" || ui_wait; }

# ui_restore <log line>: restore's enter: the task comes back, and the client goes to it.
ui_restore() {
    local pane
    pane=$(restore_line "$1" '' </dev/null) || {
        ui_wait
        return 0
    }
    ui_go "$pane"
}

# ui_post <actions>: sends fzf the actions.
ui_post() { curl -s -o /dev/null --max-time 2 --unix-socket "$ui_sock" http://localhost -d "$1"; }

# ui_running: whether the ui's fzf answers on its socket.
ui_running() { [ -S "$ui_sock" ] && curl -s -o /dev/null --max-time 1 --unix-socket "$ui_sock" http://localhost; }

# ui_start [--wait]: starts the ui's session, unless it's there; --wait waits for its fzf to listen. The session has
# no status line, and a client that lands on it without tt ui (its own session killed) moves on to the next one.
ui_start() {
    local i
    if ! tmux has-session -t "=$ui_session" 2>/dev/null; then
        tmux new-session -d -s "$ui_session" -x 200 -y 50 "exec $(printf %q "$src") _ui-serve" \; set status off
        local landed="#{&&:#{==:#{session_name},$ui_session},#{!=:#{client_name},#{@tt_ui_client}}}"
        tmux set-hook -g 'client-session-changed[90]' "if -F '$landed' 'switch-client -n'"
    fi
    [ "${1:-}" = --wait ] || return 0
    for ((i = 0; i < 50; i++)); do
        ui_running && return 0
        sleep 0.1
    done
    die "the ui didn't start"
}

# ui_serve: the ui session's program: fzf on the find tab, started again if it ever exits. Every key that would end
# fzf closes the ui instead. ESCDELAY: esc acts after 25ms, not fzf's 100. A code goes nowhere when the list is
# shorter: pos() stops at the last row.
ui_serve() {
    local self go esc i binds=()
    self=$(printf %q "$0")
    go=$(ui_go_cmd)
    mkdir -p "$pickers"
    for ((i = 0; i < ${#ui_codes}; i++)); do
        binds+=(--bind="${ui_codes:i:1}:pos($((i + 1)))+execute-silent[test \"\$FZF_POS\" = $((i + 1)) && $go]")
    done
    # esc ends a search in find, and otherwise closes.
    esc="read -r t <$(printf %q "$ui_tab_file"); if [ \"\$t\" = find ] && [ \"\$FZF_INPUT_STATE\" != hidden ];"
    esc+=" then echo 'hide-input+rebind($ui_find_keys)+first'; else echo '$(ui_close)'; fi"
    for i in "${!ui_tabs[@]}"; do
        binds+=(--bind="alt-$((i + 1)):clear-query+transform($self _ui-tab ${ui_tabs[i]})")
    done
    while :; do
        rm -f "$ui_sock"
        ESCDELAY=25 fzf --listen="$ui_sock" --id-nth=1 --ansi --no-sort --no-hscroll --ellipsis= --no-input --multi \
            --delimiter='\t' --with-nth=2.. --tabstop=1 --info=inline-right \
            --bind="start:$(ui_tab find 200)" "${binds[@]}" \
            --bind="/:show-input+change-prompt(/ )+unbind($ui_code_keys,/)" \
            --bind="esc:clear-query+transform:$esc" \
            --bind="ctrl-c:$(ui_close),ctrl-g:$(ui_close),ctrl-q:$(ui_close)" \
            --bind="ctrl-h:clear-query+transform($self _ui-tab prev)" \
            --bind="ctrl-l:clear-query+transform($self _ui-tab next)" \
            --bind="enter:transform($self _ui-enter {+1}),double-click:transform($self _ui-enter {+1})" \
            --bind="ctrl-x:execute($self _kill row {1})+reload-sync($self _ui-rows find)" \
            --bind="ctrl-s:execute($self _kill session {1})+reload-sync($self _ui-rows find)" \
            --bind="ctrl-o:execute-silent($self _pr {1})" \
            --bind=ctrl-a:toggle-all --bind=ctrl-/:toggle-preview \
            --bind="J:execute-silent($self order {1} down)+reload-sync($self _ui-rows order)" \
            --bind="K:execute-silent($self order {1} up)+reload-sync($self _ui-rows order)" \
            </dev/null >/dev/null || true
        sleep 0.5
    done
}

# ui_open [tab] [client] [pane]: shows the ui on the tab (find by default), for the client and the pane it was opened
# from (the current ones by default), starting it if it isn't running. On a client in the ui already, only the tab
# changes.
ui_open() {
    local which=${1:-find} client=${2:-} pane=${3:-} on_ui width a
    [ -n "${TMUX:-}" ] || [ -n "$client" ] || die "ui runs in tmux"
    [ -n "$client" ] || client=$(tmux display -p '#{client_name}')
    [ -n "$pane" ] || pane=$(tmux list-clients -f "#{==:#{client_name},$client}" -F '#{pane_id}')
    tmux has-session -t "=$ui_session" 2>/dev/null || ui_start --wait
    IFS=$us read -r on_ui width < <(tmux list-clients -f "#{==:#{client_name},$client}" \
        -F "#{==:#{session_name},$ui_session}$us#{client_width}")
    [ -n "$width" ] || die "no client $client"
    [ "$on_ui" = 1 ] ||
        tmux set -t "=$ui_session:" @tt_ui_client "$client" \; set -t "=$ui_session:" @tt_ui_pane "$pane"
    a="clear-query+$(ui_tab "$which" "$width")"
    # fzf may be starting again.
    ui_post "$a" || { ui_start --wait && ui_post "$a"; }
    [ "$on_ui" = 1 ] || tmux switch-client -c "$client" -t "=$ui_session:"
}
