#!/bin/bash
# oss-log.sh - Workflow logging for OSS commands
#
# Usage:
#   oss-log.sh init <command>                    # Initialize log for command
#   oss-log.sh write <command> <message>         # Append to command log
#   oss-log.sh phase <command> <phase> [status]  # Log TDD phase transition
#   oss-log.sh tool <command> <tool> [result]    # Log tool call
#   oss-log.sh test <command> <status> [details] # Log test execution
#   oss-log.sh error <command> <error>           # Log error/exception
#   oss-log.sh file <command> <action> <path>    # Log file operation
#   oss-log.sh agent <command> <agent> [task]    # Log agent delegation
#   oss-log.sh ironlaw <command> <status> [violations] # Log IRON LAW check result
#   oss-log.sh checklist <command>               # Log IRON LAW completion checklist
#   oss-log.sh health <status> <details_json>    # Log health check results
#   oss-log.sh read <command>                    # Read command log
#   oss-log.sh path <command>                    # Get log file path
#
# Logs are stored in ~/.oss/logs/current-session/
# Format is designed for supervisor watcher pattern detection

set -euo pipefail

# The one bash guard for writes into a project's .oss (ADR-1). Absent helper = every
# project-local write below is refused, and so is every command name (oss-log-g2 D1): fail closed.
_OSS_LOG_SCRIPT_DIR="${BASH_SOURCE[0]%/*}"; [[ "$_OSS_LOG_SCRIPT_DIR" == "${BASH_SOURCE[0]}" ]] && _OSS_LOG_SCRIPT_DIR=.  # G10: no dirname fork
if [[ -f "$_OSS_LOG_SCRIPT_DIR/oss-safe-path.sh" ]]; then source "$_OSS_LOG_SCRIPT_DIR/oss-safe-path.sh"; fi
if ! declare -F oss_safe_target >/dev/null; then
    oss_safe_mkdir() { return 1; }
    oss_safe_target() { return 1; }
    oss_refuse_unsafe() { echo "oss: refusing unsafe .oss path ${1:-} (oss-safe-path.sh missing)" >&2; }
fi
declare -F oss_valid_workflow_name >/dev/null || oss_valid_workflow_name() { return 1; }   # cut-short helper: refuse

# Security: Validate project path to prevent path traversal attacks
# Returns validated canonical path or empty string if invalid
validate_project_path() {
    local project_path="$1"

    # Reject empty paths
    [[ -z "$project_path" ]] && return 1

    # Must be absolute path
    [[ "$project_path" != /* ]] && return 1

    # Canonicalize with realpath (resolves symlinks)
    local canonical
    _oss_phys_dir "$project_path" || return 1; canonical="$_OSS_PD"   # R2-5: the one physical-path rule
    [[ -z "$canonical" ]] && return 1

    # Must be a directory
    [[ ! -d "$canonical" ]] && return 1

    # Security: Must be within $HOME or user's temp directory
    local home_resolved
    home_resolved=$(realpath "$HOME" 2>/dev/null) || return 1

    # Check if in home
    local in_home=false
    [[ "$canonical" == "$home_resolved" || "$canonical" == "$home_resolved"/* ]] && in_home=true

    # Check if in temp directory (for tests)
    local in_tmp=false
    if [[ -n "${TMPDIR:-}" ]]; then
        local tmp_resolved
        tmp_resolved=$(realpath "$TMPDIR" 2>/dev/null) || true
        [[ -n "$tmp_resolved" && ("$canonical" == "$tmp_resolved" || "$canonical" == "$tmp_resolved"/*) ]] && in_tmp=true
    fi
    # Also check /private/tmp and /private/var/folders (macOS temp locations)
    [[ "$canonical" == /private/tmp/* || "$canonical" == /private/var/folders/* ]] && in_tmp=true

    if [[ "$in_home" == "false" && "$in_tmp" == "false" ]]; then
        return 1
    fi

    _OSS_VALID="$canonical"   # -> _OSS_VALID (a variable: $(...) would drop a trailing newline)
    return 0
}

# The project this invocation belongs to: oss_resolve_project (hooks/oss-safe-path.sh), the one
# rule every site below uses. "" = none (the global ~/.oss). Absent helper: none (fail closed).
_OSS_PROJ=""
declare -F oss_resolve_project >/dev/null && oss_resolve_project
OSS_LOG_PROJECT_DIR="$_OSS_PROJ"

# Get log base directory - project-local first, global fallback (~/.oss/logs)
get_log_base() {
    local project_dir="$OSS_LOG_PROJECT_DIR"

    # Validate and use project-local if valid
    if [[ -n "$project_dir" ]]; then
        local validated_path
        validate_project_path "$project_dir" && validated_path="$_OSS_VALID" || validated_path=""
        if [[ -n "$validated_path" ]]; then
            echo "$validated_path/.oss/logs"
            return 0
        fi
    fi

    # Fallback to global
    echo "$HOME/.oss/logs"
}

LOG_BASE=$(get_log_base)
CURRENT_SESSION="${LOG_BASE}/current-session"
UNIFIED_LOG="${CURRENT_SESSION}/session.log"
ARCHIVE_DIR="${LOG_BASE}/archive"

# Configuration (can be overridden via ~/.oss/settings.json)
MAX_SESSION_SIZE_MB=10           # Max size of session.log before rotation
MAX_COMMAND_LOG_SIZE_KB=500      # Max size of individual command logs
MAX_ARCHIVE_COUNT=5              # Keep last N archived sessions
MAX_ARCHIVE_AGE_DAYS=7           # Delete archives older than N days

# Ensure directories exist. Project-local: through the guard, and the two log files this
# invocation appends to must be plain files — a cloned repo's links are refused, rc 0.
_OSS_LOG_PROJECT=""
[[ "$LOG_BASE" != "$HOME/.oss/logs" ]] && _OSS_LOG_PROJECT="${LOG_BASE%/.oss/logs}"
# oss_log_guard <rel-under-project>: 0 when <rel> may be written (always, for the global logs)
oss_log_guard() {
    [[ -z "$_OSS_LOG_PROJECT" ]] && return 0
    oss_safe_target "$_OSS_LOG_PROJECT" "$1" && return 0
    oss_refuse_unsafe "$1"
    return 1
}
# oss_log_read_ok <rel-under-project>: 0 when <rel> may be read or listed (always, for the global logs).
# oss-log-g2 (CWE-59): no part of <rel> may be a link a cloned repo committed, and a file must be a plain file.
oss_log_read_ok() {
    [[ -z "$_OSS_LOG_PROJECT" ]] && return 0
    local p="$_OSS_LOG_PROJECT" c IFS=/
    for c in $1; do
        p="$p/$c"
        [[ -L "$p" ]] && { oss_refuse_unsafe "$1"; return 1; }
    done
    [[ -d "$p" ]] || oss_single_link "$p" || { oss_refuse_unsafe "$1"; return 1; }
}
case "${1:-}" in
    read|path|list|session|session-path|status|archives) _OSS_LOG_READONLY=1 ;;   # G8: create nothing (tail touches session.log: guarded)
    *) _OSS_LOG_READONLY="" ;;
esac
# oss-log-g2: these build "<session>/<name>.log" on every route (project, global ~/.oss, read-only), so a given name
# must be a plain command name everywhere. An empty name is left to each verb's usage line (pick B).
case "${1:-}" in
    init|write|phase|tool|test|error|file|agent|progress|milestone|recovery|timeout|ironlaw|checklist|read|path)
        if [[ -n "${2:-}" ]] && ! oss_valid_workflow_name "$2"; then
            echo "oss-log: invalid command name refused (must match ^[a-z][a-z0-9-]{0,40}\$)" >&2
            exit 0
        fi ;;
esac
if [[ -n "$_OSS_LOG_READONLY" ]]; then
    :
elif [[ -n "$_OSS_LOG_PROJECT" ]]; then
    _OSS_LOG_RELS=(.oss/logs/archive/ .oss/logs/current-session/session.log)
    case "${1:-}" in
        init|write|phase|tool|test|error|file|agent|progress|milestone|recovery|timeout|ironlaw|checklist)
            # These append to <name>.log: only a plain command name may become a path (G2)
            if ! oss_valid_workflow_name "${2:-}"; then
                echo "oss-log: invalid command name refused (must match ^[a-z][a-z0-9-]{0,40}\$)" >&2
                exit 0
            fi
            _OSS_LOG_RELS+=(".oss/logs/current-session/${2}.log") ;;
    esac
    for _rel in "${_OSS_LOG_RELS[@]}"; do
        if [[ "$_rel" == */ ]]; then
            oss_safe_mkdir "$_OSS_LOG_PROJECT" "${_rel%/}" && continue
            oss_refuse_unsafe "${_rel%/}"
            exit 0
        fi
        oss_log_guard "$_rel" || exit 0
    done
else
    mkdir -p "$CURRENT_SESSION"
    mkdir -p "$ARCHIVE_DIR"
fi

# Load settings if available
if [[ -f "${HOME}/.oss/settings.json" ]] && command -v jq &>/dev/null; then
    MAX_SESSION_SIZE_MB=$(jq -r '.logs.maxSessionSizeMB // 10' "${HOME}/.oss/settings.json" 2>/dev/null)
    MAX_COMMAND_LOG_SIZE_KB=$(jq -r '.logs.maxCommandLogSizeKB // 500' "${HOME}/.oss/settings.json" 2>/dev/null)
    MAX_ARCHIVE_COUNT=$(jq -r '.logs.maxArchiveCount // 5' "${HOME}/.oss/settings.json" 2>/dev/null)
    MAX_ARCHIVE_AGE_DAYS=$(jq -r '.logs.maxArchiveAgeDays // 7' "${HOME}/.oss/settings.json" 2>/dev/null)
fi

# Helper: Check and rotate session log if too large
check_session_size() {
    if [[ -f "$UNIFIED_LOG" ]]; then
        local size_kb=$(du -k "$UNIFIED_LOG" | cut -f1)
        local max_kb=$((MAX_SESSION_SIZE_MB * 1024))
        if [[ "$size_kb" -gt "$max_kb" ]]; then
            rotate_session_log
        fi
    fi
}

# Helper: Rotate session log
rotate_session_log() {
    local timestamp=$(date '+%Y%m%d-%H%M%S')
    local archive_name="session-${timestamp}.log"
    # R2-4: an existing name (a committed link to a folder) would take session.log out of the repo
    if [[ -e "${ARCHIVE_DIR}/${archive_name}" || -L "${ARCHIVE_DIR}/${archive_name}" ]]; then oss_refuse_unsafe "logs/archive/${archive_name}"; return 1; fi
    mv "$UNIFIED_LOG" "${ARCHIVE_DIR}/${archive_name}"
    # Compress the archive
    gzip "${ARCHIVE_DIR}/${archive_name}" 2>/dev/null || true
    # Start fresh
    echo "[$(date '+%H:%M:%S')] [system] [INFO] Session log rotated (previous archived)" > "$UNIFIED_LOG"
}

# Helper: Check and truncate command log if too large
check_command_log_size() {
    local log_file="$1"
    if [[ -f "$log_file" ]]; then
        local size_kb=$(du -k "$log_file" | cut -f1)
        if [[ "$size_kb" -gt "$MAX_COMMAND_LOG_SIZE_KB" ]]; then
            # Keep last 1000 lines, prepend truncation notice
            local temp_file=$(mktemp)
            echo "═══════════════════════════════════════════════════════════════" > "$temp_file"
            echo "  [Log truncated - kept last 1000 lines]" >> "$temp_file"
            echo "═══════════════════════════════════════════════════════════════" >> "$temp_file"
            tail -1000 "$log_file" >> "$temp_file"
            mv "$temp_file" "$log_file"
        fi
    fi
}

# Helper: Clean old archives
clean_old_archives() {
    # Remove archives older than MAX_ARCHIVE_AGE_DAYS
    find "$ARCHIVE_DIR" -name "session-*.log.gz" -mtime +${MAX_ARCHIVE_AGE_DAYS} -delete 2>/dev/null || true

    # Keep only MAX_ARCHIVE_COUNT most recent archives
    local archive_count=$(ls -1 "$ARCHIVE_DIR"/session-*.log.gz 2>/dev/null | wc -l | tr -d ' ')
    if [[ "$archive_count" -gt "$MAX_ARCHIVE_COUNT" ]]; then
        # one name per line, removed as a whole (G14: xargs split names on whitespace)
        ls -1t "$ARCHIVE_DIR"/session-*.log.gz 2>/dev/null | tail -n +$((MAX_ARCHIVE_COUNT + 1)) | while IFS= read -r old; do
            rm -f -- "$old"
        done || true
    fi
}

ACTION="${1:-}"
COMMAND="${2:-}"
ARG3="${3:-}"
ARG4="${4:-}"

# Helper to write with consistent format (writes to both command log AND unified session log)
log_entry() {
    local cmd="$1"
    local type="$2"
    local message="$3"
    local timestamp=$(date '+%H:%M:%S')
    local log_file="$CURRENT_SESSION/${cmd}.log"

    # Write to command-specific log
    echo "[$timestamp] [$type] $message" >> "$log_file"

    # Write to unified session log with command prefix
    echo "[$timestamp] [$cmd] [$type] $message" >> "$UNIFIED_LOG"

    # Periodically check sizes (every ~100 writes based on random chance to avoid overhead)
    if [[ $((RANDOM % 100)) -eq 0 ]]; then
        check_session_size
        check_command_log_size "$log_file"
    fi
}

case "$ACTION" in
    init)
        if [[ -z "$COMMAND" ]]; then
            echo "Usage: oss-log.sh init <command>" >&2
            exit 1
        fi
        LOG_FILE="$CURRENT_SESSION/${COMMAND}.log"
        TIMESTAMP=$(date '+%Y-%m-%d %H:%M:%S')

        # Create/clear command log file with header
        {
            echo "═══════════════════════════════════════════════════════════════"
            echo "  OSS Command: /oss:${COMMAND}"
            echo "  Started: $TIMESTAMP"
            echo "  Session: current-session"
            echo "  PID: $$"
            echo "═══════════════════════════════════════════════════════════════"
            echo ""
        } > "$LOG_FILE"

        # Also log to unified session log
        echo "" >> "$UNIFIED_LOG"
        echo "[$(date '+%H:%M:%S')] [$COMMAND] [INIT] ════════ /oss:$COMMAND started ════════" >> "$UNIFIED_LOG"

        echo "$LOG_FILE"
        ;;

    write)
        if [[ -z "$COMMAND" || -z "$ARG3" ]]; then
            echo "Usage: oss-log.sh write <command> <message>" >&2
            exit 1
        fi
        LOG_FILE="$CURRENT_SESSION/${COMMAND}.log"
        TIMESTAMP=$(date '+%H:%M:%S')
        # Append timestamped message to both logs
        echo "[$TIMESTAMP] $ARG3" >> "$LOG_FILE"
        echo "[$TIMESTAMP] [$COMMAND] $ARG3" >> "$UNIFIED_LOG"
        ;;

    phase)
        # Log TDD phase transitions: RED, GREEN, REFACTOR
        # Watcher uses this to detect stuck phases and TDD violations
        if [[ -z "$COMMAND" || -z "$ARG3" ]]; then
            echo "Usage: oss-log.sh phase <command> <phase> [status]" >&2
            exit 1
        fi
        PHASE="$ARG3"
        STATUS="${ARG4:-start}"
        log_entry "$COMMAND" "PHASE" "$PHASE $STATUS"

        # Update workflow-state.json for status line display
        # Only update on "start" events for TDD phases (RED, GREEN, REFACTOR)
        if [[ "$STATUS" == "start" ]]; then
            PHASE_LOWER=$(echo "$PHASE" | tr '[:upper:]' '[:lower:]')
            if [[ "$PHASE_LOWER" =~ ^(red|green|refactor)$ ]]; then
                PROJECT_DIR="$OSS_LOG_PROJECT_DIR"   # --project-dir for the state CLI

                # Find update-workflow-state.js CLI (version-agnostic lookup)
                UPDATE_CLI=""
                if [[ -n "${CLAUDE_PLUGIN_ROOT:-}" && -f "${CLAUDE_PLUGIN_ROOT}/watcher/dist/cli/update-workflow-state.js" ]]; then
                    UPDATE_CLI="${CLAUDE_PLUGIN_ROOT}/watcher/dist/cli/update-workflow-state.js"
                else
                    # Find latest installed version (version-agnostic)
                    UPDATE_CLI=$(find "$HOME/.claude/plugins/cache/one-shot-ship-plugin" -name "update-workflow-state.js" -path "*/watcher/dist/cli/*" -type f 2>/dev/null | head -1 || true)
                fi

                if [[ -n "$UPDATE_CLI" ]]; then
                    if [[ -n "$PROJECT_DIR" && -d "$PROJECT_DIR/.oss" ]]; then
                        node "$UPDATE_CLI" --project-dir "$PROJECT_DIR" setTddPhase "$PHASE_LOWER" 2>/dev/null || true
                    else
                        node "$UPDATE_CLI" setTddPhase "$PHASE_LOWER" 2>/dev/null || true
                    fi
                fi
            fi
        fi
        ;;

    tool)
        # Log tool calls: Read, Write, Edit, Bash, Grep, etc.
        # Watcher uses repeat_count to detect loops
        if [[ -z "$COMMAND" || -z "$ARG3" ]]; then
            echo "Usage: oss-log.sh tool <command> <tool> [result]" >&2
            exit 1
        fi
        TOOL="$ARG3"
        RESULT="${ARG4:-called}"
        log_entry "$COMMAND" "TOOL" "$TOOL: $RESULT"
        ;;

    test)
        # Log test execution results
        # Watcher uses this to detect test_failure, test_flaky, coverage_drop
        if [[ -z "$COMMAND" || -z "$ARG3" ]]; then
            echo "Usage: oss-log.sh test <command> <status> [details]" >&2
            exit 1
        fi
        STATUS="$ARG3"
        DETAILS="${ARG4:-}"
        if [[ -n "$DETAILS" ]]; then
            log_entry "$COMMAND" "TEST" "$STATUS - $DETAILS"
        else
            log_entry "$COMMAND" "TEST" "$STATUS"
        fi
        ;;

    error)
        # Log errors and exceptions
        # Watcher uses this to detect agent_error, exception
        if [[ -z "$COMMAND" || -z "$ARG3" ]]; then
            echo "Usage: oss-log.sh error <command> <error>" >&2
            exit 1
        fi
        ERROR="$ARG3"
        log_entry "$COMMAND" "ERROR" "$ERROR"

        # Standardized error contract (US-007/ADR-006): also emit a structured
        # OSS_ERROR line to the project workflow.log via the oss-error emitter.
        # Fallback: emitter absent or failing → legacy plaintext behavior only.
        OSS_ERROR_CLI=""
        if [[ -n "${CLAUDE_PLUGIN_ROOT:-}" && -f "${CLAUDE_PLUGIN_ROOT}/watcher/dist/cli/oss-error.js" ]]; then
            OSS_ERROR_CLI="${CLAUDE_PLUGIN_ROOT}/watcher/dist/cli/oss-error.js"
        else
            # Find latest installed version (version-agnostic); never fail the hook
            OSS_ERROR_CLI=$(find "$HOME/.claude/plugins/cache/one-shot-ship-plugin" -name "oss-error.js" -path "*/watcher/dist/cli/*" -type f 2>/dev/null | head -1 || true)
        fi
        if [[ -n "$OSS_ERROR_CLI" ]]; then
            node "$OSS_ERROR_CLI" --code "OSS-WORKFLOW-902" --severity "MEDIUM" \
                --message "$ERROR" --source "hooks/oss-log.sh" >/dev/null 2>&1 || true
        fi
        ;;

    file)
        # Log file operations: create, modify, delete
        if [[ -z "$COMMAND" || -z "$ARG3" ]]; then
            echo "Usage: oss-log.sh file <command> <action> <path>" >&2
            exit 1
        fi
        FILE_ACTION="$ARG3"
        FILE_PATH="${ARG4:-}"
        log_entry "$COMMAND" "FILE" "$FILE_ACTION $FILE_PATH"
        ;;

    agent)
        # Log agent delegations
        # Watcher uses this to track agent spawning and potential loops
        if [[ -z "$COMMAND" || -z "$ARG3" ]]; then
            echo "Usage: oss-log.sh agent <command> <agent> [task]" >&2
            exit 1
        fi
        AGENT="$ARG3"
        TASK="${ARG4:-spawned}"
        log_entry "$COMMAND" "AGENT" "$AGENT: $TASK"

        # Update workflow-state.json for status line display
        # Detect "starting:" or "completed:" patterns in task message
        PROJECT_DIR="$OSS_LOG_PROJECT_DIR"   # --project-dir for the state CLI

        # Find update-workflow-state.js CLI (version-agnostic lookup)
        UPDATE_CLI=""
        if [[ -n "${CLAUDE_PLUGIN_ROOT:-}" && -f "${CLAUDE_PLUGIN_ROOT}/watcher/dist/cli/update-workflow-state.js" ]]; then
            UPDATE_CLI="${CLAUDE_PLUGIN_ROOT}/watcher/dist/cli/update-workflow-state.js"
        else
            # Find latest installed version (version-agnostic)
            UPDATE_CLI=$(find "$HOME/.claude/plugins/cache/one-shot-ship-plugin" -name "update-workflow-state.js" -path "*/watcher/dist/cli/*" -type f 2>/dev/null | head -1 || true)
        fi

        if [[ -n "$UPDATE_CLI" ]]; then
            # Extract task description from message (after "starting:" or "completed:")
            TASK_DESC=""
            if [[ "$TASK" =~ starting:\ *(.+) ]]; then
                TASK_DESC="${BASH_REMATCH[1]}"
                # Validate task description (provide default if empty after regex match)
                [[ -z "$TASK_DESC" ]] && TASK_DESC="(no task description)"
                # Set active agent and supervisor to intervening (sequentially to avoid race)
                # Use jq for safe JSON construction (prevents injection)
                AGENT_JSON=$(jq -n --arg type "$AGENT" --arg task "$TASK_DESC" '{type: $type, task: $task}')
                if [[ -n "$PROJECT_DIR" && -d "$PROJECT_DIR/.oss" ]]; then
                    (node "$UPDATE_CLI" --project-dir "$PROJECT_DIR" setSupervisor intervening 2>/dev/null && \
                     node "$UPDATE_CLI" --project-dir "$PROJECT_DIR" setActiveAgent "$AGENT_JSON" 2>/dev/null) </dev/null >/dev/null 2>&1 &
                else
                    (node "$UPDATE_CLI" setSupervisor intervening 2>/dev/null && \
                     node "$UPDATE_CLI" setActiveAgent "$AGENT_JSON" 2>/dev/null) </dev/null >/dev/null 2>&1 &
                fi
            elif [[ "$TASK" =~ completed:\ * ]]; then
                # Clear active agent and set supervisor to watching (sequentially to avoid race)
                if [[ -n "$PROJECT_DIR" && -d "$PROJECT_DIR/.oss" ]]; then
                    (node "$UPDATE_CLI" --project-dir "$PROJECT_DIR" clearActiveAgent 2>/dev/null && \
                     node "$UPDATE_CLI" --project-dir "$PROJECT_DIR" setSupervisor watching 2>/dev/null) </dev/null >/dev/null 2>&1 &
                else
                    (node "$UPDATE_CLI" clearActiveAgent 2>/dev/null && \
                     node "$UPDATE_CLI" setSupervisor watching 2>/dev/null) </dev/null >/dev/null 2>&1 &
                fi
            fi
        fi
        ;;

    progress)
        # Log task progress for build command
        if [[ -z "$COMMAND" || -z "$ARG3" ]]; then
            echo "Usage: oss-log.sh progress <command> <current/total> [task_name]" >&2
            exit 1
        fi
        PROGRESS="$ARG3"
        TASK_NAME="${ARG4:-}"
        if [[ -n "$TASK_NAME" ]]; then
            log_entry "$COMMAND" "PROGRESS" "$PROGRESS - $TASK_NAME"
        else
            log_entry "$COMMAND" "PROGRESS" "$PROGRESS"
        fi
        ;;

    hook)
        # Log hook execution for supervisor visibility
        # Usage: oss-log.sh hook <hook_name> <event> [details]
        # Events: START, COMPLETE, FAILED
        if [[ -z "$COMMAND" || -z "$ARG3" ]]; then
            echo "Usage: oss-log.sh hook <hook_name> <START|COMPLETE|FAILED> [details]" >&2
            exit 1
        fi
        HOOK_NAME="$COMMAND"
        EVENT="$ARG3"
        DETAILS="${ARG4:-}"
        TIMESTAMP=$(date '+%H:%M:%S')

        # Write directly to session log (hooks don't have their own log file)
        if [[ -n "$DETAILS" ]]; then
            echo "[$TIMESTAMP] [hook] [$EVENT] $HOOK_NAME $DETAILS" >> "$UNIFIED_LOG"
        else
            echo "[$TIMESTAMP] [hook] [$EVENT] $HOOK_NAME" >> "$UNIFIED_LOG"
        fi
        ;;

    milestone)
        # Log command milestones for supervisor visibility
        # Usage: oss-log.sh milestone <command> <milestone_name> <description>
        if [[ -z "$COMMAND" || -z "$ARG3" ]]; then
            echo "Usage: oss-log.sh milestone <command> <milestone_name> <description>" >&2
            exit 1
        fi
        CMD="$COMMAND"
        MILESTONE_NAME="$ARG3"
        DESCRIPTION="${ARG4:-}"
        log_entry "$CMD" "MILESTONE" "$MILESTONE_NAME: $DESCRIPTION"
        ;;

    skill)
        # Log skill execution for supervisor visibility
        # Usage: oss-log.sh skill <skill_name> <event> [details]
        # Events: START, COMPLETE, FAILED
        if [[ -z "$COMMAND" || -z "$ARG3" ]]; then
            echo "Usage: oss-log.sh skill <skill_name> <START|COMPLETE|FAILED> [details]" >&2
            exit 1
        fi
        SKILL_NAME="$COMMAND"
        EVENT="$ARG3"
        DETAILS="${ARG4:-}"
        TIMESTAMP=$(date '+%H:%M:%S')

        # Write directly to session log (skills share format with hooks)
        if [[ -n "$DETAILS" ]]; then
            echo "[$TIMESTAMP] [skill] [$EVENT] $SKILL_NAME $DETAILS" >> "$UNIFIED_LOG"
        else
            echo "[$TIMESTAMP] [skill] [$EVENT] $SKILL_NAME" >> "$UNIFIED_LOG"
        fi
        ;;

    recovery)
        # Log error recovery attempts for supervisor visibility
        # Usage: oss-log.sh recovery <command> <message> [details]
        if [[ -z "$COMMAND" || -z "$ARG3" ]]; then
            echo "Usage: oss-log.sh recovery <command> <message> [details]" >&2
            exit 1
        fi
        CMD="$COMMAND"
        MESSAGE="$ARG3"
        DETAILS="${ARG4:-}"
        if [[ -n "$DETAILS" ]]; then
            log_entry "$CMD" "RECOVERY" "$MESSAGE $DETAILS"
        else
            log_entry "$CMD" "RECOVERY" "$MESSAGE"
        fi
        ;;

    timeout)
        # Log timeout/hung process detection for supervisor visibility
        # Usage: oss-log.sh timeout <command> <message> [details]
        if [[ -z "$COMMAND" || -z "$ARG3" ]]; then
            echo "Usage: oss-log.sh timeout <command> <message> [details]" >&2
            exit 1
        fi
        CMD="$COMMAND"
        MESSAGE="$ARG3"
        DETAILS="${ARG4:-}"
        if [[ -n "$DETAILS" ]]; then
            log_entry "$CMD" "TIMEOUT" "$MESSAGE $DETAILS"
        else
            log_entry "$CMD" "TIMEOUT" "$MESSAGE"
        fi
        ;;

    ironlaw)
        # Log IRON LAW check results
        # Supervisor uses this to track compliance history
        # Format: [HH:MM:SS] [cmd] [IRON_LAW] PASSED|FAILED violations=[1,4]
        if [[ -z "$COMMAND" || -z "$ARG3" ]]; then
            echo "Usage: oss-log.sh ironlaw <command> <PASSED|FAILED> [violations]" >&2
            exit 1
        fi
        STATUS="$ARG3"
        VIOLATIONS="${ARG4:-}"
        if [[ "$STATUS" == "FAILED" && -n "$VIOLATIONS" ]]; then
            log_entry "$COMMAND" "IRON_LAW" "FAILED violations=[$VIOLATIONS]"
        else
            log_entry "$COMMAND" "IRON_LAW" "$STATUS"
        fi
        ;;

    checklist)
        # Log IRON LAW compliance checklist at command completion
        # This creates a human-readable summary in the logs
        if [[ -z "$COMMAND" ]]; then
            echo "Usage: oss-log.sh checklist <command>" >&2
            exit 1
        fi
        LOG_FILE="$CURRENT_SESSION/${COMMAND}.log"
        TIMESTAMP=$(date '+%H:%M:%S')

        # Gather current state for checklist
        BRANCH=$(git branch --show-current 2>/dev/null || echo "unknown")
        ON_FEATURE=$([[ "$BRANCH" != "main" && "$BRANCH" != "master" ]] && echo "✓" || echo "✗")

        # Check for skipped tests
        SKIPPED_TESTS="✓"
        if [[ -f "package.json" ]]; then
            if grep -rql "\.skip\|\.todo\|\.only" --include="*.test.ts" --include="*.test.js" --exclude-dir=node_modules 2>/dev/null; then
                SKIPPED_TESTS="✗"
            fi
        fi

        # Check for any types in staged files
        ANY_TYPES="✓"
        if [[ -f "tsconfig.json" ]]; then
            STAGED_TS=$(git diff --cached --name-only 2>/dev/null | grep -E "\.tsx?$" || true)
            if [[ -n "$STAGED_TS" ]]; then
                while IFS= read -r file; do
                    if [[ -n "$file" && -f "$file" ]] && grep -q ": any" "$file" 2>/dev/null; then
                        ANY_TYPES="✗"
                        break
                    fi
                done <<< "$STAGED_TS"
            fi
        fi

        # Check dev docs exist (project-local or global)
        # Priority: 1) ./.oss/dev/active, 2) ./dev/active, 3) ~/.oss/dev/active
        PROJECT_DIR=$(pwd)
        if [[ -d "$PROJECT_DIR/.oss/dev/active" || -d "$PROJECT_DIR/dev/active" || -d "$HOME/.oss/dev/active" ]]; then
            DEV_DOCS="✓"
        else
            DEV_DOCS="✗"
        fi

        # Write checklist to command log
        {
            echo ""
            echo "[$TIMESTAMP] ═══════════════════════════════════════════════════════"
            echo "[$TIMESTAMP] IRON LAW COMPLIANCE CHECKLIST (/oss:$COMMAND complete)"
            echo "[$TIMESTAMP] ═══════════════════════════════════════════════════════"
            echo "[$TIMESTAMP]   [$ON_FEATURE] LAW #4: On feature branch ($BRANCH)"
            echo "[$TIMESTAMP]   [$SKIPPED_TESTS] LAW #1: No skipped tests (.skip/.todo/.only)"
            echo "[$TIMESTAMP]   [$ANY_TYPES] LAW #2: No 'any' types in staged files"
            echo "[$TIMESTAMP]   [$DEV_DOCS] LAW #6: Dev docs structure exists"
            echo "[$TIMESTAMP]   [?] LAW #3: No loops detected (runtime check)"
            echo "[$TIMESTAMP]   [?] LAW #5: Agent delegation used (manual verification)"
            echo "[$TIMESTAMP] ═══════════════════════════════════════════════════════"
            echo ""
        } >> "$LOG_FILE"

        # Write summary to unified session log
        PASS_COUNT=0
        [[ "$ON_FEATURE" == "✓" ]] && ((PASS_COUNT++))
        [[ "$SKIPPED_TESTS" == "✓" ]] && ((PASS_COUNT++))
        [[ "$ANY_TYPES" == "✓" ]] && ((PASS_COUNT++))
        [[ "$DEV_DOCS" == "✓" ]] && ((PASS_COUNT++))

        echo "[$TIMESTAMP] [$COMMAND] [IRON_LAW] CHECKLIST: ${PASS_COUNT}/4 automated checks passed" >> "$UNIFIED_LOG"
        ;;

    read)
        if [[ -z "$COMMAND" ]]; then
            echo "Usage: oss-log.sh read <command>" >&2
            exit 1
        fi
        oss_log_read_ok ".oss/logs/current-session/${COMMAND}.log" || exit 0
        LOG_FILE="$CURRENT_SESSION/${COMMAND}.log"
        if [[ -f "$LOG_FILE" ]]; then
            cat "$LOG_FILE"
        else
            echo "No log found for /oss:${COMMAND}"
        fi
        ;;

    path)
        if [[ -z "$COMMAND" ]]; then
            echo "Usage: oss-log.sh path <command>" >&2
            exit 1
        fi
        echo "$CURRENT_SESSION/${COMMAND}.log"
        ;;

    clear-session)
        # Archive current session and start fresh
        if [[ -d "$CURRENT_SESSION" ]]; then
            ARCHIVE_NAME="session-$(date '+%Y%m%d-%H%M%S')"
            # R2-4: an existing name (a committed link to a folder) would take the session out of the repo
            if [[ -e "${LOG_BASE}/${ARCHIVE_NAME}" || -L "${LOG_BASE}/${ARCHIVE_NAME}" ]]; then oss_refuse_unsafe "logs/${ARCHIVE_NAME}"; exit 0; fi
            mv "$CURRENT_SESSION" "${LOG_BASE}/${ARCHIVE_NAME}"
        fi
        mkdir -p "$CURRENT_SESSION"
        echo "Session archived. Started fresh session."
        ;;

    list)
        # List all logs in current session
        oss_log_read_ok .oss/logs/current-session || exit 0
        if [[ -d "$CURRENT_SESSION" ]]; then
            ls -la "$CURRENT_SESSION"/*.log 2>/dev/null || echo "No logs in current session"
        else
            echo "No current session"
        fi
        ;;

    session)
        # Read the unified session log
        oss_log_read_ok .oss/logs/current-session/session.log || exit 0
        if [[ -f "$UNIFIED_LOG" ]]; then
            cat "$UNIFIED_LOG"
        else
            echo "No session log found"
        fi
        ;;

    tail)
        # Follow the unified session log in real-time
        if [[ ! -f "$UNIFIED_LOG" ]]; then
            touch "$UNIFIED_LOG"
        fi
        echo "Following session log (Ctrl+C to stop)..."
        echo "─────────────────────────────────────────"
        tail -f "$UNIFIED_LOG"
        ;;

    session-path)
        # Return path to unified session log
        echo "$UNIFIED_LOG"
        ;;

    # ==========================================================================
    # Log Management Commands
    # ==========================================================================

    status)
        # Show log status and disk usage
        echo "═══════════════════════════════════════════════════════════════"
        echo "  OSS Log Status"
        echo "═══════════════════════════════════════════════════════════════"
        echo ""

        # Current session
        echo "Current Session:"
        if [[ -d "$CURRENT_SESSION" ]]; then
            local session_size=$(du -sh "$CURRENT_SESSION" 2>/dev/null | cut -f1)
            local log_count=$(ls -1 "$CURRENT_SESSION"/*.log 2>/dev/null | wc -l | tr -d ' ')
            echo "  Location: $CURRENT_SESSION"
            echo "  Size: $session_size"
            echo "  Log files: $log_count"
            if [[ -f "$UNIFIED_LOG" ]]; then
                local session_lines=$(wc -l < "$UNIFIED_LOG" | tr -d ' ')
                local session_file_size=$(du -h "$UNIFIED_LOG" | cut -f1)
                echo "  Session log: $session_file_size ($session_lines lines)"
            fi
        else
            echo "  No active session"
        fi
        echo ""

        # Archives
        echo "Archives:"
        if [[ -d "$ARCHIVE_DIR" ]]; then
            local archive_size=$(du -sh "$ARCHIVE_DIR" 2>/dev/null | cut -f1)
            local archive_count=$(ls -1 "$ARCHIVE_DIR"/*.gz 2>/dev/null | wc -l | tr -d ' ')
            echo "  Location: $ARCHIVE_DIR"
            echo "  Size: $archive_size"
            echo "  Archived sessions: $archive_count"
        else
            echo "  No archives"
        fi
        echo ""

        # Total
        local total_size=$(du -sh "$LOG_BASE" 2>/dev/null | cut -f1)
        echo "Total log usage: $total_size"
        echo ""

        # Settings
        echo "Settings:"
        echo "  Max session size: ${MAX_SESSION_SIZE_MB}MB"
        echo "  Max command log: ${MAX_COMMAND_LOG_SIZE_KB}KB"
        echo "  Max archives: $MAX_ARCHIVE_COUNT"
        echo "  Archive retention: ${MAX_ARCHIVE_AGE_DAYS} days"
        ;;

    rotate)
        # Force rotate session log
        if [[ -f "$UNIFIED_LOG" ]]; then
            if rotate_session_log; then echo "Session log rotated and archived."; fi
        else
            echo "No session log to rotate."
        fi
        ;;

    clean)
        # Clean old archives and truncate large logs
        echo "Cleaning logs..."

        # Clean old archives
        clean_old_archives
        echo "  ✓ Old archives cleaned"

        # Check and truncate large command logs
        for logfile in "$CURRENT_SESSION"/*.log; do
            if [[ -f "$logfile" && "$(basename "$logfile")" != "session.log" ]]; then
                check_command_log_size "$logfile"
            fi
        done
        echo "  ✓ Large command logs truncated"

        # Check session log
        check_session_size
        echo "  ✓ Session log size checked"

        echo "Done."
        ;;

    purge)
        # Delete all logs (with confirmation)
        if [[ "${ARG3:-}" == "--force" ]]; then
            rm -rf "$CURRENT_SESSION"/*
            rm -rf "$ARCHIVE_DIR"/*
            mkdir -p "$CURRENT_SESSION"
            echo "All logs purged."
        else
            echo "This will delete ALL logs (current session and archives)."
            echo "To confirm, run: oss-log.sh purge --force"
        fi
        ;;

    archives)
        # List archived sessions
        oss_log_read_ok .oss/logs/archive || exit 0
        echo "Archived Sessions:"
        if [[ -d "$ARCHIVE_DIR" ]]; then
            ls -lh "$ARCHIVE_DIR"/*.gz 2>/dev/null | awk '{print "  " $9 " (" $5 ")"}'
            if [[ $? -ne 0 ]]; then
                echo "  No archives found"
            fi
        else
            echo "  No archive directory"
        fi
        ;;

    health)
        # Log health check results
        # Usage: oss-log.sh health <status> <details_json>
        if [[ -z "$COMMAND" || -z "$ARG3" ]]; then
            echo "Usage: oss-log.sh health <status> <details_json>" >&2
            exit 1
        fi
        STATUS="$COMMAND"
        DETAILS_JSON="$ARG3"

        # Log to unified session log with structured format
        TIMESTAMP=$(date '+%H:%M:%S')
        echo "[$TIMESTAMP] [healthcheck] [HEALTH_CHECK] status=$STATUS details=$DETAILS_JSON" >> "$UNIFIED_LOG"
        ;;

    workflow)
        # Manage workflow state (current feature, last step)
        # Used by health checks to track workflow progression
        # Usage:
        #   oss-log.sh workflow get                    - Get current workflow state
        #   oss-log.sh workflow set-feature <name>     - Set current feature
        #   oss-log.sh workflow complete <step>        - Mark step as completed (ideate|plan|build|ship)
        #   oss-log.sh workflow clear                  - Clear workflow state
        SUBCOMMAND="${COMMAND:-}"
        # Use separate file from main workflow-state.json (used by status line)
        # Use project-local health state if available (with security validation)
        RAW_PROJECT="$OSS_LOG_PROJECT_DIR"
        CURRENT_PROJECT=""
        if [[ -n "$RAW_PROJECT" ]]; then
            validate_project_path "$RAW_PROJECT" && CURRENT_PROJECT="$_OSS_VALID" || CURRENT_PROJECT=""
        fi
        if [[ -n "$CURRENT_PROJECT" && -d "$CURRENT_PROJECT/.oss" ]]; then
            WORKFLOW_STATE_FILE="$CURRENT_PROJECT/.oss/health-workflow-state.json"
            if [[ "$SUBCOMMAND" != get ]] && ! oss_safe_target "$CURRENT_PROJECT" .oss/health-workflow-state.json; then
                oss_refuse_unsafe .oss/health-workflow-state.json
                exit 0
            fi
        else
            WORKFLOW_STATE_FILE="$HOME/.oss/health-workflow-state.json"
        fi

        case "$SUBCOMMAND" in
            get)
                if [[ -f "$WORKFLOW_STATE_FILE" ]]; then
                    cat "$WORKFLOW_STATE_FILE"
                else
                    echo '{"currentFeature":null,"lastCompletedStep":null,"lastStepTimestamp":null}'
                fi
                ;;
            set-feature)
                FEATURE_NAME="${ARG3:-}"
                if [[ -z "$FEATURE_NAME" ]]; then
                    echo "Usage: oss-log.sh workflow set-feature <name>" >&2
                    exit 1
                fi
                # Create or update workflow state with new feature (clears step state)
                cat > "$WORKFLOW_STATE_FILE" << EOF
{
  "currentFeature": "$FEATURE_NAME",
  "lastCompletedStep": null,
  "lastStepTimestamp": null
}
EOF
                echo "Workflow: Set feature to '$FEATURE_NAME'"
                ;;
            complete)
                STEP="${ARG3:-}"
                if [[ ! "$STEP" =~ ^(ideate|plan|build|ship)$ ]]; then
                    echo "Usage: oss-log.sh workflow complete <ideate|plan|build|ship>" >&2
                    exit 1
                fi
                TIMESTAMP=$(date -u +"%Y-%m-%dT%H:%M:%S.000Z")
                # Read current feature if exists
                CURRENT_FEATURE="null"
                if [[ -f "$WORKFLOW_STATE_FILE" ]]; then
                    CURRENT_FEATURE=$(grep -o '"currentFeature"[[:space:]]*:[[:space:]]*"[^"]*"' "$WORKFLOW_STATE_FILE" 2>/dev/null | cut -d'"' -f4 || echo "")
                    [[ -n "$CURRENT_FEATURE" ]] && CURRENT_FEATURE="\"$CURRENT_FEATURE\"" || CURRENT_FEATURE="null"
                fi
                cat > "$WORKFLOW_STATE_FILE" << EOF
{
  "currentFeature": $CURRENT_FEATURE,
  "lastCompletedStep": "$STEP",
  "lastStepTimestamp": "$TIMESTAMP"
}
EOF
                echo "Workflow: Marked '$STEP' as completed at $TIMESTAMP"
                ;;
            clear)
                cat > "$WORKFLOW_STATE_FILE" << EOF
{
  "currentFeature": null,
  "lastCompletedStep": null,
  "lastStepTimestamp": null
}
EOF
                echo "Workflow: State cleared"
                ;;
            *)
                echo "Usage: oss-log.sh workflow <get|set-feature|complete|clear>" >&2
                echo "" >&2
                echo "Commands:" >&2
                echo "  get                    Get current workflow state (JSON)" >&2
                echo "  set-feature <name>     Set current feature (clears step state)" >&2
                echo "  complete <step>        Mark step as completed (ideate|plan|build|ship)" >&2
                echo "  clear                  Clear all workflow state" >&2
                exit 1
                ;;
        esac
        ;;

    health-check)
        # Run health check in current project
        # The project is OSS_LOG_PROJECT_DIR (the shared rule)
        # Output written to health-check.log for status detection
        validate_project_path "$OSS_LOG_PROJECT_DIR" && CURRENT_PROJECT="$_OSS_VALID" || CURRENT_PROJECT=""

        if [[ -z "$CURRENT_PROJECT" ]]; then
            echo "Not inside a project (no .oss found and no session pointer)"
            exit 1
        fi

        # Get plugin root for health check CLI
        PLUGIN_ROOT=""
        if [[ -f "$HOME/.oss/plugin-root" ]]; then
            PLUGIN_ROOT=$(cat "$HOME/.oss/plugin-root" 2>/dev/null)
        fi
        HEALTH_CHECK_CLI="$PLUGIN_ROOT/watcher/dist/cli/health-check.js"

        if [[ ! -f "$HEALTH_CHECK_CLI" ]]; then
            echo "Health check CLI not found at: $HEALTH_CHECK_CLI"
            exit 1
        fi

        # Health check log file (used for status detection)
        HC_LOG="$CURRENT_SESSION/health-check.log"
        oss_log_guard .oss/logs/current-session/health-check.log || exit 0

        echo "Running health check in: $CURRENT_PROJECT"
        echo "─────────────────────────────────────────"

        # Run health check, capture output to both terminal and log file
        cd "$CURRENT_PROJECT" && node "$HEALTH_CHECK_CLI" --verbose 2>&1 | tee "$HC_LOG"
        HC_EXIT="${PIPESTATUS[0]}"

        exit "$HC_EXIT"
        ;;

    *)
        echo "Usage: oss-log.sh <command> [args]" >&2
        echo "" >&2
        echo "Logging Commands:" >&2
        echo "  init <cmd>              Initialize log for command" >&2
        echo "  write <cmd> <msg>       Write to command log" >&2
        echo "  phase <cmd> <phase>     Log TDD phase transition" >&2
        echo "  tool <cmd> <tool>       Log tool call" >&2
        echo "  test <cmd> <status>     Log test result" >&2
        echo "  error <cmd> <error>     Log error" >&2
        echo "  file <cmd> <action>     Log file operation" >&2
        echo "  agent <cmd> <agent>     Log agent delegation" >&2
        echo "  progress <cmd> <n/m>    Log task progress" >&2
        echo "  hook <name> <event>     Log hook execution (START|COMPLETE|FAILED)" >&2
        echo "  milestone <cmd> <name>  Log command milestone" >&2
        echo "  skill <name> <event>    Log skill execution (START|COMPLETE|FAILED)" >&2
        echo "  recovery <cmd> <msg>    Log error recovery attempt" >&2
        echo "  timeout <cmd> <msg>     Log timeout/hung process" >&2
        echo "  ironlaw <cmd> <status>  Log IRON LAW check result" >&2
        echo "  checklist <cmd>         Log IRON LAW completion checklist" >&2
        echo "  health <status> <json>  Log health check results" >&2
        echo "" >&2
        echo "Reading Commands:" >&2
        echo "  read <cmd>              Read command log" >&2
        echo "  path <cmd>              Get command log path" >&2
        echo "  session                 Read unified session log" >&2
        echo "  tail                    Follow session log (real-time)" >&2
        echo "  session-path            Get session log path" >&2
        echo "  list                    List all logs" >&2
        echo "" >&2
        echo "Management Commands:" >&2
        echo "  status                  Show log status and disk usage" >&2
        echo "  rotate                  Force rotate session log" >&2
        echo "  clean                   Clean old archives, truncate large logs" >&2
        echo "  purge [--force]         Delete all logs" >&2
        echo "  archives                List archived sessions" >&2
        echo "  clear-session           Archive current and start fresh" >&2
        echo "" >&2
        echo "Workflow State Commands:" >&2
        echo "  workflow get            Get current workflow state (JSON)" >&2
        echo "  workflow set-feature    Set current feature name" >&2
        echo "  workflow complete       Mark step completed (ideate|plan|build|ship)" >&2
        echo "  workflow clear          Clear workflow state" >&2
        exit 1
        ;;
esac
