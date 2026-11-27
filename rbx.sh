
#!/bin/bash
set -euo pipefail

# ============================================================
# ROBLOX DIAGNOSTICS & AUTO SIGNER
# macOS - No Python or Xcode Command Line Tools required
#
# Usage:
#   ./rbx.sh
#   ./rbx.sh "/Applications/Roblox.app"
#   ./rbx.sh "$HOME/Applications/RobloxPlayer.app"
#
# ============================================================

OUTPUT="$HOME/Desktop/Roblox_Logs_$(date '+%Y%m%d_%H%M%S').csv"

echo "=========================================="
echo " ROBLOX DIAGNOSTICS & AUTO SIGNER"
echo "=========================================="
echo

# ============================================================
# DEPENDENCY CHECK
# ============================================================

if [[ ! -x /usr/bin/codesign ]]; then
    echo "ERROR: macOS codesign is unavailable."
    exit 1
fi

if [[ ! -x /usr/bin/find ]]; then
    echo "ERROR: find is unavailable."
    exit 1
fi

# ============================================================
# TEMPORARY FILES
# ============================================================

CANDIDATES_FILE="$(mktemp)"
CLEAN_FILE="$(mktemp)"
SEEN_FILE="$(mktemp)"
LOG_FILE="$(mktemp)"

cleanup() {
    rm -f "$CANDIDATES_FILE" "$CLEAN_FILE" \
          "$SEEN_FILE" "$LOG_FILE"
}

trap cleanup EXIT

# ============================================================
# CSV HELPERS
# ============================================================

csv_field() {
    local value="${1-}"
    value="${value//\"/\"\"}"
    printf '"%s"' "$value"
}

write_csv_row() {
    local first=1
    local field

    for field in "$@"; do
        [[ $first -eq 1 ]] || printf ','
        csv_field "$field"
        first=0
    done

    printf '\n'
}

# ============================================================
# 1. COLLECT ROBLOX LOGS
# ============================================================

echo "[1/3] Collecting Roblox diagnostic logs..."

mkdir -p "$HOME/Desktop"

{
    write_csv_row \
        "timestamp" \
        "source_type" \
        "source_path" \
        "log_type" \
        "content"

    ROOTS=(
        "$HOME/Library/Logs/Roblox"
        "$HOME/Library/Application Support/Roblox"
        "$HOME/Library/Roblox"
        "$HOME/Library/Logs/DiagnosticReports"
        "/Library/Logs/DiagnosticReports"
        "$HOME/Library/Logs"
    )

    for root in "${ROOTS[@]}"; do

        [[ -d "$root" ]] || continue

        diagnostics=0

        [[ "$root" == *DiagnosticReports* ]] && diagnostics=1

        while IFS= read -r -d '' path; do

            name="$(basename "$path")"
            ext="${name##*.}"

            case "$ext" in
                log|LOG|txt|TXT|crash|CRASH|ips|IPS|diag|DIAG|json|JSON)
                    ;;
                *)
                    continue
                    ;;
            esac

            if [[ $diagnostics -eq 0 &&
                  "$name" != *[Rr][Oo][Bb][Ll][Oo][Xx]* &&
                  "$root" != *Roblox* ]]; then
                continue
            fi

            # Avoid duplicate files
            if grep -Fqx "$path" "$SEEN_FILE"; then
                continue
            fi

            printf '%s\n' "$path" >> "$SEEN_FILE"

            modified="$(/usr/bin/stat -f '%m' "$path" 2>/dev/null || true)"

            timestamp=""

            if [[ -n "$modified" ]]; then
                timestamp="$(/bin/date -r "$modified" \
                    '+%Y-%m-%dT%H:%M:%S%z' 2>/dev/null || true)"
            fi

            content="$(/usr/bin/head -c 5242880 "$path" 2>/dev/null || true)"

            write_csv_row \
                "$timestamp" \
                "file" \
                "$path" \
                "$ext" \
                "$content"

        done < <(
            /usr/bin/find "$root" \
                \( -name Caches -o -name Containers \) -prune \
                -o -type f -print0 2>/dev/null
        )

    done

    # macOS unified logging

    echo "Collecting macOS unified logs..." >&2

    if /usr/bin/log show \
        --last 7d \
        --style compact \
        --predicate \
        '(process CONTAINS[c] "Roblox") OR
         (eventMessage CONTAINS[c] "Roblox") OR
         (senderImagePath CONTAINS[c] "Roblox")' \
        > "$LOG_FILE" 2>&1; then

        log_content="$(/usr/bin/head -c 20971520 "$LOG_FILE")"

        if [[ -n "$log_content" ]]; then
            write_csv_row \
                "$(/bin/date '+%Y-%m-%dT%H:%M:%S%z')" \
                "macOS_unified_log" \
                "Last 7 days" \
                "unified_log" \
                "$log_content"
        fi

    else

        log_error="$(/usr/bin/head -c 1048576 "$LOG_FILE")"

        write_csv_row \
            "" \
            "collection_note" \
            "macOS unified log" \
            "stderr" \
            "$log_error"

    fi

} > "$OUTPUT"

echo "Diagnostic CSV saved:"
echo "$OUTPUT"

# ============================================================
# 2. FIND ROBLOX PLAYER
# ============================================================

echo
echo "[2/3] Searching for Roblox Player..."

SEARCH_DIRS=(
    "$HOME/Applications"
    "/Applications"
    "$HOME/Library/Application Support/Roblox"
    "$HOME/Library/Roblox"
    "$HOME/Library/Caches"
    "$HOME/Downloads"
)

# Optional manually supplied application path.
# If provided, only that application is signed.

if [[ $# -gt 0 ]]; then

    APP_PATH="$1"

    echo "Using manually specified application:"
    echo "$APP_PATH"

    if [[ ! -d "$APP_PATH" ]]; then
        echo "ERROR: Application not found."
        exit 1
    fi

    case "$(basename "$APP_PATH")" in
        RobloxPlayer.app|Roblox.app)
            echo "$APP_PATH" >> "$CANDIDATES_FILE"
            ;;
        *)
            echo "ERROR: Expected Roblox.app or RobloxPlayer.app."
            exit 1
            ;;
    esac

else

    # Automatic application discovery

    for dir in "${SEARCH_DIRS[@]}"; do

        [[ -d "$dir" ]] || continue

        /usr/bin/find "$dir" \
            \( -name Caches -o -name Containers \) -prune \
            -o -type d \
            \( -name RobloxPlayer.app -o -name Roblox.app \) \
            -print 2>/dev/null >> "$CANDIDATES_FILE" || true

    done

    # Spotlight fallback

    if command -v mdfind >/dev/null 2>&1; then

        mdfind \
            'kMDItemFSName == "RobloxPlayer.app"cd || kMDItemFSName == "Roblox.app"cd' \
            2>/dev/null >> "$CANDIDATES_FILE" || true

    fi

fi

# Filter invalid applications

while IFS= read -r app; do

    [[ -d "$app" ]] || continue

    case "$(basename "$app")" in
        RobloxPlayerInstaller.app|RobloxStudioInstaller.app)
            continue
            ;;
    esac

    case "$app" in
        *RobloxPlayer.app|*Roblox.app)
            echo "$app" >> "$CLEAN_FILE"
            ;;
    esac

done < "$CANDIDATES_FILE"

sort -u "$CLEAN_FILE" -o "$CLEAN_FILE"

if [[ ! -s "$CLEAN_FILE" ]]; then

    echo
    echo "Roblox Player was not found."
    echo "The installer may not have installed the Player."
    echo
    echo "Diagnostic CSV:"
    echo "$OUTPUT"

    exit 0

fi

echo
echo "Found Roblox applications:"

while IFS= read -r app; do
    echo "  $app"
done < "$CLEAN_FILE"

# ============================================================
# 3. AD-HOC SIGN AND VERIFY
# ============================================================

echo
echo "[3/3] Signing Roblox applications..."

SUCCESS=0
FAILED=0

while IFS= read -r app; do

    echo
    echo "=========================================="
    echo "Signing: $app"
    echo "=========================================="

    PLIST="$app/Contents/Info.plist"

    if [[ ! -f "$PLIST" ]]; then
        echo "ERROR: Info.plist missing."
        FAILED=$((FAILED + 1))
        continue
    fi

    EXECUTABLE=$(
        /usr/libexec/PlistBuddy \
        -c "Print :CFBundleExecutable" \
        "$PLIST" 2>/dev/null || true
    )

    if [[ -z "$EXECUTABLE" ]]; then
        echo "ERROR: Executable name not found."
        FAILED=$((FAILED + 1))
        continue
    fi

    if [[ ! -f "$app/Contents/MacOS/$EXECUTABLE" ]]; then
        echo "ERROR: Main executable missing."
        FAILED=$((FAILED + 1))
        continue
    fi

    echo "Executable: $EXECUTABLE"
    echo "Applying ad-hoc signature..."

    if /usr/bin/codesign --force --deep --sign - "$app"; then

        echo
        echo "Verifying signature..."

        if /usr/bin/codesign \
            --verify \
            --deep \
            --strict \
            --verbose=2 \
            "$app"; then

            echo
            echo "SUCCESS: Signature verified."

            SUCCESS=$((SUCCESS + 1))

        else

            echo "ERROR: Verification failed."

            FAILED=$((FAILED + 1))

        fi

    else

        echo "ERROR: Signing failed."

        FAILED=$((FAILED + 1))

    fi

done < "$CLEAN_FILE"

# ============================================================
# FINAL SUMMARY
# ============================================================

echo
echo "=========================================="
echo " ROBLOX DIAGNOSTICS COMPLETED"
echo "=========================================="

echo "Successfully signed: $SUCCESS"
echo "Failed: $FAILED"
echo
echo "Diagnostic CSV:"
echo "$OUTPUT"

echo
echo "Original Roblox log files were not modified."

if [[ "$SUCCESS" -gt 0 ]]; then
    echo
    echo "You can now try launching Roblox Player."
fi

echo
echo "=========================================="
