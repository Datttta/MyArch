#!/bin/bash

FILTER_FILE="/home/DROS/.rclone-ignore.txt"

DOCS_LOCAL="/home/DROS/Documents"
DOCS_REMOTE="gdrive:MyArch/Documents"

PICS_LOCAL="/home/DROS/Pictures"
PICS_REMOTE="gdrive:MyArch/Pictures"

DUETIME_LOCAL="/home/DROS/.config/duetime"
DUETIME_REMOTE="gdrive:MyArch/duetime"

DEBOUNCE_SEC=5
PENDING_DIR="/tmp/rclone_watcher_pending"
mkdir -p "$PENDING_DIR"

echo "==> Starting initial full copies..."
rclone copy "$DOCS_LOCAL" "$DOCS_REMOTE" --filter-from "$FILTER_FILE" -v
rclone copy "$PICS_LOCAL" "$PICS_REMOTE" --filter-from "$FILTER_FILE" -v
rclone copy "$DUETIME_LOCAL" "$DUETIME_REMOTE" --filter-from "$FILTER_FILE" -v

flush_pending() {
    while true; do
        sleep "$DEBOUNCE_SEC"
        now=$(date +%s)

        for marker in "$PENDING_DIR"/*; do
            [ -e "$marker" ] || continue
            mtime=$(stat -c %Y "$marker" 2>/dev/null || continue)
            if (( now - mtime >= DEBOUNCE_SEC )); then
                IFS=$'\t' read -r action local_root remote_root rel_path < "$marker"
                rm -f "$marker"

                if [[ "$action" == "delete" ]]; then
                    echo "==> Debounced removal: $rel_path"
                    rclone deletefile "$remote_root/$rel_path" --filter-from "$FILTER_FILE" -v
                else
                    echo "==> Debounced sync: $rel_path"
                    rclone copyto "$local_root/$rel_path" "$remote_root/$rel_path" --filter-from "$FILTER_FILE" -v
                fi
            fi
        done
    done
}

flush_pending &
FLUSHER_PID=$!
trap 'kill "$FLUSHER_PID" 2>/dev/null || true; rm -rf "$PENDING_DIR"' EXIT

echo "==> Starting unified real-time watcher..."
inotifywait -m -r -e close_write,moved_to,moved_from,delete --format '%e %w%f' \
    "$DOCS_LOCAL" "$PICS_LOCAL" "$DUETIME_LOCAL" | while read -r EVENT FILE_PATH; do

    if [[ "$FILE_PATH" == "$DOCS_LOCAL"* ]]; then
        LOCAL_DIR="$DOCS_LOCAL"
        REMOTE_DIR="$DOCS_REMOTE"
    elif [[ "$FILE_PATH" == "$PICS_LOCAL"* ]]; then
        LOCAL_DIR="$PICS_LOCAL"
        REMOTE_DIR="$PICS_REMOTE"
    elif [[ "$FILE_PATH" == "$DUETIME_LOCAL"* ]]; then
        LOCAL_DIR="$DUETIME_LOCAL"
        REMOTE_DIR="$DUETIME_REMOTE"
    else
        continue
    fi

    REL_PATH="${FILE_PATH#"$LOCAL_DIR"/}"
    key=$(printf '%s' "$REMOTE_DIR/$REL_PATH" | sha1sum | awk '{print $1}')

    if [[ "$EVENT" =~ "DELETE" ]] || [[ "$EVENT" =~ "MOVED_FROM" ]]; then
        printf 'delete\t%s\t%s\t%s\n' "$LOCAL_DIR" "$REMOTE_DIR" "$REL_PATH" > "$PENDING_DIR/$key"
    else
        [ -f "$FILE_PATH" ] || continue
        printf 'sync\t%s\t%s\t%s\n' "$LOCAL_DIR" "$REMOTE_DIR" "$REL_PATH" > "$PENDING_DIR/$key"
    fi
done
