#!/bin/sh
# Claude Code hook injected by cter's `claude` shell function.
#
# Usage: cter-claude-hook.sh <event>   (hook JSON on stdin)
#
# Forwards the event to cter over the control socket (`claude_hook`), which tracks
# what the agent in this terminal is doing (running, needs input, done) and raises
# notifications. Events: session-start, prompt-submit, pre-tool-use, post-tool-use,
# push-notification, notification, stop, session-end. No argument means session-start.
#
# session-start also stores the payload (session_id, cwd, transcript_path) as
# $CTER_CLAUDE_SESSION_DIR/$CTER_PANEL_ID.json so cter can run
# `claude --resume <session_id>` in this terminal after the app quits or crashes. It runs
# on startup, /resume, /clear and compaction, so the file always names the open session.
#
# Prints nothing: stdout of SessionStart and UserPromptSubmit hooks becomes Claude context.

event=${1:-session-start}

[ -n "$CTER_PANEL_ID" ] || exit 0

payload=$(cat) || payload=""

if [ "$event" = "session-start" ] && [ -n "$payload" ] && [ -n "$CTER_CLAUDE_SESSION_DIR" ]; then
    if mkdir -p "$CTER_CLAUDE_SESSION_DIR" 2>/dev/null; then
        file="$CTER_CLAUDE_SESSION_DIR/$CTER_PANEL_ID.json"
        tmp="$file.$$.tmp"
        if printf '%s\n' "$payload" > "$tmp" 2>/dev/null; then
            mv -f "$tmp" "$file" 2>/dev/null || rm -f "$tmp"
        fi
    fi
fi

[ -n "$CTER_SOCKET_PATH" ] && [ -S "$CTER_SOCKET_PATH" ] || exit 0

# post-tool-use runs after every tool and only needs the event itself; its payload holds
# the tool output, which can be large.
encoded=""
if [ "$event" != "post-tool-use" ] && [ -n "$payload" ]; then
    encoded=$(printf '%s' "$payload" | /usr/bin/base64 | tr -d '\n')
fi

line="claude_hook $event $CTER_PANEL_ID ${CTER_TAB_ID:--} $encoded"

# cter keeps the connection open after replying, so the client must close it once the
# line is written (plain `nc -U` would hang).
if command -v ncat >/dev/null 2>&1; then
    printf '%s\n' "$line" | ncat -U "$CTER_SOCKET_PATH" --send-only >/dev/null 2>&1
elif command -v socat >/dev/null 2>&1; then
    printf '%s\n' "$line" | socat -t 1 - "UNIX-CONNECT:$CTER_SOCKET_PATH" >/dev/null 2>&1
elif command -v nc >/dev/null 2>&1; then
    printf '%s\n' "$line" | nc -N -U "$CTER_SOCKET_PATH" >/dev/null 2>&1 \
        || printf '%s\n' "$line" | nc -w 1 -U "$CTER_SOCKET_PATH" >/dev/null 2>&1
fi
exit 0
