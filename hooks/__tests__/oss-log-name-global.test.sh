#!/bin/bash
# oss-log.sh turns a command name into "<session>/<name>.log" on EVERY path, so the name check must run on every
# path, and a project's committed log links must never be read out.
#
# @behavior A model (or a served/team prompt) calling the allowlisted `~/.oss/hooks/oss-log.sh VERB NAME ...` can never
#           write, truncate, read or print a file outside the session's log folder, whether a project resolved or the
#           global ~/.oss fallback was taken; and `read`/`session` in a project never print a file that the project
#           committed as a symlink or hard link (a cloned repo cannot get a secret printed to the model).
# @business-rule oss-log-g2 (2.2.5 security hotfix):
#           a name must match ^[a-z][a-z0-9-]{0,40}$ on the global, project, read and path routes alike (CWE-22);
#           project log reads refuse links (CWE-59). Refusals print one stderr line and exit 0; nothing is created.
#
# Usage: ./hooks/__tests__/oss-log-name-global.test.sh
#        BASH_UNDER_TEST=/opt/local/bin/bash ./hooks/__tests__/oss-log-name-global.test.sh
set -uo pipefail
unset OSS_CONFIG_DIR OSS_MANIFEST_URL OSS_ALLOW_HTTP_LOOPBACK
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
SH="${BASH_UNDER_TEST:-/bin/bash}"
LOG="$ROOT/hooks/oss-log.sh"
RUN=0; FAILED=0
pass() { echo "✓ PASS: $1"; RUN=$((RUN + 1)); }
fail() { echo "✗ FAIL: $1 — $2"; RUN=$((RUN + 1)); FAILED=$((FAILED + 1)); }
echo "Running oss-log name/link tests under $("$SH" -c 'echo "$BASH_VERSION"') ($SH)..."

# One physical root for the whole file (pwd -P: oss-log.sh compares its realpath'd log base with "$HOME/.oss/logs").
T=$(cd "$(mktemp -d "${TMPDIR:-/tmp}/oss-log-name.XXXXXX")" && pwd -P)
trap 'rm -rf "$T"' EXIT
mkdir -p "$T/home" "$T/outside"
echo "SECRET-MARKER-7f3a" > "$T/secret.txt"
NAME_REFUSED='invalid command name refused'
LINK_REFUSED='refusing unsafe'

# olog <home> <cwd> <project-or-empty> args...: run oss-log.sh hermetically (env -i: no OSS_*/CLAUDE_* leaks).
# Sets OUT (stdout), ERR (stderr), RC.
olog() {
    local h=$1 cwd=$2 proj=$3; shift 3
    local pe=(); [[ -n "$proj" ]] && pe=(CLAUDE_PROJECT_DIR="$proj")
    OUT=$(cd "$cwd" && env -i PATH="$PATH" HOME="$h" TMPDIR="${TMPDIR:-/tmp}" LC_ALL=C ${pe[@]+"${pe[@]}"} \
        "$SH" "$LOG" "$@" 2>"$T/err" </dev/null); RC=$?
    ERR=$(cat "$T/err")
}
# stray <home>: entries in <home>/.oss/logs other than current-session and archive (none expected)
stray() { (cd "$1/.oss/logs" 2>/dev/null && ls -A | grep -vxE 'current-session|archive' | tr '\n' ' '); }
H="$T/home"; GS="$H/.oss/logs/current-session"

# --- R0 precondition: the rows below really take the GLOBAL branch ----------------------------------------------
olog "$H" "$T/outside" "" path custom-cmd
if [[ "$OUT" == "$GS/custom-cmd.log" ]]; then pass "R0: with no project, the log path is the global ~/.oss one"
else fail "R0: with no project, the log path is the global ~/.oss one" "got [$OUT] (a .oss above $T/outside?)"; echo "Results: $RUN run, $FAILED failed"; exit 1; fi

# --- R1 global write ../up ------------------------------------------------------------------------------------
olog "$H" "$T/outside" "" write ../up msg
if [[ $RC -eq 0 && "$ERR" == *"$NAME_REFUSED"* && ! -e "$H/.oss/logs/up.log" && -z "$(stray "$H")" ]]; then
    pass "R1: global write ../up is refused and writes nothing outside the session"
else fail "R1: global write ../up is refused and writes nothing outside the session" "rc=$RC err=[$ERR] stray=[$(stray "$H")]"; fi

# --- R2 global init cannot truncate a file outside ~/.oss -------------------------------------------------------
echo KEEP > "$T/victim.log"
olog "$H" "$T/outside" "" init "../../../../../../../../../../../..${T}/victim"
if [[ $RC -eq 0 && "$ERR" == *"$NAME_REFUSED"* && "$(cat "$T/victim.log")" == KEEP ]]; then
    pass "R2: global init with ../ cannot truncate a .log outside ~/.oss"
else fail "R2: global init with ../ cannot truncate a .log outside ~/.oss" "rc=$RC err=[$ERR] victim=[$(cat "$T/victim.log")]"; fi

# --- R3 global bad names ----------------------------------------------------------------------------------------
for bad in 'Build' $'x\ny' 'a/b'; do
    olog "$H" "$T/outside" "" write "$bad" msg
    if [[ $RC -eq 0 && "$ERR" == *"$NAME_REFUSED"* && ! -e "$GS/Build.log" && ! -e "$GS/a" && -z "$(stray "$H")" ]]; then
        pass "R3: global write refuses $(printf %q "$bad")"
    else fail "R3: global write refuses $(printf %q "$bad")" "rc=$RC err=[$ERR]"; fi
done

# --- R4/R5 global read/path ../secret ---------------------------------------------------------------------------
echo "SECRET-MARKER-7f3a" > "$H/.oss/logs/secret.log"
olog "$H" "$T/outside" "" read ../secret
if [[ "$ERR" == *"$NAME_REFUSED"* && "$OUT" != *SECRET-MARKER* ]]; then pass "R4: global read ../secret is refused"
else fail "R4: global read ../secret is refused" "rc=$RC out=[$OUT] err=[$ERR]"; fi
olog "$H" "$T/outside" "" path ../secret
if [[ "$ERR" == *"$NAME_REFUSED"* && -z "$OUT" ]]; then pass "R5: global path ../secret is refused"
else fail "R5: global path ../secret is refused" "rc=$RC out=[$OUT] err=[$ERR]"; fi
rm -f "$H/.oss/logs/secret.log"

# --- R4b/R5b project-mode read/path ../secret -------------------------------------------------------------------
P="$H/proj"; mkdir -p "$P/.oss/logs/current-session"
echo "SECRET-MARKER-7f3a" > "$P/.oss/logs/secret.log"
olog "$H" "$P" "$P" read ../secret
if [[ "$ERR" == *"$NAME_REFUSED"* && "$OUT" != *SECRET-MARKER* ]]; then pass "R4b: project read ../secret is refused"
else fail "R4b: project read ../secret is refused" "rc=$RC out=[$OUT] err=[$ERR]"; fi
olog "$H" "$P" "$P" path ../secret
if [[ "$ERR" == *"$NAME_REFUSED"* && -z "$OUT" ]]; then pass "R5b: project path ../secret is refused"
else fail "R5b: project path ../secret is refused" "rc=$RC out=[$OUT] err=[$ERR]"; fi

# --- R6 / R6b project == $HOME -----------------------------------------------------------------------------------
H6="$T/h6"; mkdir -p "$H6/.oss"
olog "$H6" "$H6" "$H6" write ../up msg
if [[ $RC -eq 0 && "$ERR" == *"$NAME_REFUSED"* && ! -e "$H6/.oss/logs/up.log" ]]; then
    pass "R6: project == HOME (physical spelling, global branch): write ../up is refused"
else fail "R6: project == HOME (physical spelling, global branch): write ../up is refused" "rc=$RC err=[$ERR]"; fi
H6b="$T/h6b"; mkdir -p "$H6b/.oss"; ln -s "$H6b" "$T/h6link"   # own home: R6 may have left up.log in $H6 before the fix
olog "$T/h6link" "$T/h6link" "$T/h6link" write ../up msg
if [[ $RC -eq 0 && "$ERR" == *"$NAME_REFUSED"* && ! -e "$H6b/.oss/logs/up.log" ]]; then
    pass "R6b: project == HOME (linked spelling, project branch): write ../up is refused"
else fail "R6b: project == HOME (linked spelling, project branch): write ../up is refused" "rc=$RC err=[$ERR]"; fi

# --- R7/R8 controls -----------------------------------------------------------------------------------------------
olog "$H" "$T/outside" "" write custom-cmd hello
grep -q hello "$GS/custom-cmd.log" 2>/dev/null && pass "R7 control: global write custom-cmd still logs" \
    || fail "R7 control: global write custom-cmd still logs" "rc=$RC err=[$ERR]"
olog "$H" "$P" "$P" write custom-cmd hello
grep -q hello "$P/.oss/logs/current-session/custom-cmd.log" 2>/dev/null && pass "R8 control: project write custom-cmd still logs" \
    || fail "R8 control: project write custom-cmd still logs" "rc=$RC err=[$ERR]"

# --- R9 every name-building verb refuses ../up on the global path -------------------------------------------------
for v in init write phase tool test error file agent progress milestone recovery timeout ironlaw checklist read path; do
    H9="$T/h9-$v"; mkdir -p "$H9"
    olog "$H9" "$T/outside" "" "$v" ../up x y
    if [[ "$ERR" == *"$NAME_REFUSED"* && ! -e "$H9/.oss/logs/up.log" && -z "$(stray "$H9")" ]]; then
        pass "R9: global $v ../up is refused"
    else fail "R9: global $v ../up is refused" "rc=$RC err=[$ERR] stray=[$(stray "$H9")]"; fi
done

# --- R10 name boundaries (LC_ALL=C) ---------------------------------------------------------------------------------
n41="a$(printf 'b%.0s' $(seq 1 40))"; n42="${n41}c"
olog "$H" "$T/outside" "" write "$n41" hello
[[ "$ERR" != *"$NAME_REFUSED"* ]] && grep -q hello "$GS/$n41.log" 2>/dev/null && pass "R10: a 41-character name is accepted" \
    || fail "R10: a 41-character name is accepted" "rc=$RC err=[$ERR]"
for bad in '-x' "$n42" $'abc\n' 'é'; do
    olog "$H" "$T/outside" "" write "$bad" msg
    if [[ $RC -eq 0 && "$ERR" == *"$NAME_REFUSED"* && ! -e "$GS/$bad.log" ]]; then pass "R10: global write refuses $(printf %q "$bad")"
    else fail "R10: global write refuses $(printf %q "$bad")" "rc=$RC err=[$ERR]"; fi
done

# --- R11 fail closed without the helper -----------------------------------------------------------------------------
mkdir -p "$T/lone/hooks" "$T/h11"; cp "$LOG" "$T/lone/hooks/oss-log.sh"
OUT=$(cd "$T/outside" && env -i PATH="$PATH" HOME="$T/h11" TMPDIR="${TMPDIR:-/tmp}" LC_ALL=C \
    "$SH" "$T/lone/hooks/oss-log.sh" write custom-cmd hello 2>"$T/err" </dev/null); RC=$?; ERR=$(cat "$T/err")
if [[ $RC -eq 0 && "$ERR" == *"$NAME_REFUSED"* && "$ERR" != *"command not found"* && ! -e "$T/h11/.oss/logs/current-session/custom-cmd.log" ]]; then
    pass "R11: with oss-safe-path.sh missing, a global write is refused (fail closed)"
else fail "R11: with oss-safe-path.sh missing, a global write is refused (fail closed)" "rc=$RC err=[$ERR]"; fi

# --- R12 empty name: the usage error stays (rc 1), nothing written anywhere ----------------------
H12="$T/h12"; mkdir -p "$H12"
olog "$H12" "$T/outside" "" write
if [[ $RC -eq 1 && "$ERR" == *"Usage:"* && -z "$(find "$H12/.oss/logs" -type f 2>/dev/null)" && -z "$(stray "$H12")" ]]; then
    pass "R12: global write with no name keeps the usage error (rc 1) and writes nothing"
else fail "R12: global write with no name keeps the usage error (rc 1) and writes nothing" "rc=$RC err=[$ERR] files=[$(find "$H12/.oss/logs" -type f 2>/dev/null)]"; fi

# --- R13 project reads refuse committed links ----------------------------------------------------------------------------
mkp() { mkdir -p "$1/.oss/logs/current-session"; }
P13="$H/p13"; mkp "$P13"; ln -s "$T/secret.txt" "$P13/.oss/logs/current-session/build.log"
olog "$H" "$P13" "$P13" read build
if [[ $RC -eq 0 && "$OUT" != *SECRET-MARKER* && "$ERR" == *"$LINK_REFUSED"* ]]; then pass "R13: project read of a symlinked build.log is refused"
else fail "R13: project read of a symlinked build.log is refused" "rc=$RC out=[$OUT] err=[$ERR]"; fi
P13b="$H/p13b"; mkp "$P13b"; ln -s "$T/secret.txt" "$P13b/.oss/logs/current-session/session.log"
olog "$H" "$P13b" "$P13b" session
if [[ $RC -eq 0 && "$OUT" != *SECRET-MARKER* && "$ERR" == *"$LINK_REFUSED"* ]]; then pass "R13b: project session of a symlinked session.log is refused"
else fail "R13b: project session of a symlinked session.log is refused" "rc=$RC out=[$OUT] err=[$ERR]"; fi
P13c="$H/p13c"; mkdir -p "$P13c/.oss/logs" "$T/evil"; cp "$T/secret.txt" "$T/evil/build.log"; ln -s "$T/evil" "$P13c/.oss/logs/current-session"
olog "$H" "$P13c" "$P13c" read build
if [[ $RC -eq 0 && "$OUT" != *SECRET-MARKER* && "$ERR" == *"$LINK_REFUSED"* ]]; then pass "R13c: project read through a symlinked current-session is refused"
else fail "R13c: project read through a symlinked current-session is refused" "rc=$RC out=[$OUT] err=[$ERR]"; fi
P13g="$H/p13g"; mkdir -p "$P13g/.oss" "$T/evil-logs/current-session"; cp "$T/secret.txt" "$T/evil-logs/current-session/build.log"
ln -s "$T/evil-logs" "$P13g/.oss/logs"
olog "$H" "$P13g" "$P13g" read build
if [[ $RC -eq 0 && "$OUT" != *SECRET-MARKER* && "$ERR" == *"$LINK_REFUSED"* ]]; then pass "R13g: project read through a symlinked .oss/logs is refused"
else fail "R13g: project read through a symlinked .oss/logs is refused" "rc=$RC out=[$OUT] err=[$ERR]"; fi
P13h="$H/p13h"; mkdir -p "$P13h" "$T/evil-oss/logs/current-session"; cp "$T/secret.txt" "$T/evil-oss/logs/current-session/build.log"
ln -s "$T/evil-oss" "$P13h/.oss"
olog "$H" "$P13h" "$P13h" read build
if [[ $RC -eq 0 && "$OUT" != *SECRET-MARKER* && "$ERR" == *"$LINK_REFUSED"* ]]; then pass "R13h: project read through a symlinked .oss is refused"
else fail "R13h: project read through a symlinked .oss is refused" "rc=$RC out=[$OUT] err=[$ERR]"; fi
P13i="$H/p13i"; mkdir -p "$P13i/.git"; ln -s "$T/evil-oss" "$P13i/.oss"
olog "$H" "$P13i" "" read build
[[ "$OUT" != *SECRET-MARKER* ]] && pass "R13i: a symlinked .oss found by the cwd walk is never read (global fallback)" \
    || fail "R13i: a symlinked .oss found by the cwd walk is never read (global fallback)" "rc=$RC out=[$OUT] err=[$ERR]"
P13d="$H/p13d"; mkp "$P13d"; ln "$T/secret.txt" "$P13d/.oss/logs/current-session/build.log"
olog "$H" "$P13d" "$P13d" read build
if [[ $RC -eq 0 && "$OUT" != *SECRET-MARKER* && "$ERR" == *"$LINK_REFUSED"* ]]; then pass "R13d: project read of a hard-linked build.log is refused"
else fail "R13d: project read of a hard-linked build.log is refused" "rc=$RC out=[$OUT] err=[$ERR]"; fi
P13e="$H/p13e"; mkp "$P13e"; echo hello > "$P13e/.oss/logs/current-session/build.log"
olog "$H" "$P13e" "$P13e" read build
[[ $RC -eq 0 && "$OUT" == *hello* ]] && pass "R13e control: a plain project build.log is still read" \
    || fail "R13e control: a plain project build.log is still read" "rc=$RC out=[$OUT] err=[$ERR]"
P13f="$H/p13f"; mkdir -p "$P13f/.oss"
olog "$H" "$P13f" "$P13f" read build; olog "$H" "$P13f" "$P13f" session
[[ ! -e "$P13f/.oss/logs" ]] && pass "R13e: project reads create nothing" || fail "R13e: project reads create nothing" "$(ls -R "$P13f/.oss")"

# --- R14 list/archives refuse committed link folders ----------------------
mkdir -p "$T/evil-list" "$T/evil-arch"; : > "$T/evil-list/outside-name-9c1.log"; : > "$T/evil-arch/outside-arch-9c1.gz"
P14="$H/p14"; mkdir -p "$P14/.oss/logs"; ln -s "$T/evil-list" "$P14/.oss/logs/current-session"
olog "$H" "$P14" "$P14" list
if [[ $RC -eq 0 && "$OUT" != *outside-name-9c1* && "$ERR" == *"$LINK_REFUSED"* ]]; then pass "R14: project list through a symlinked current-session is refused"
else fail "R14: project list through a symlinked current-session is refused" "rc=$RC out=[$OUT] err=[$ERR]"; fi
P14b="$H/p14b"; mkdir -p "$P14b/.oss/logs/current-session"; ln -s "$T/evil-arch" "$P14b/.oss/logs/archive"
olog "$H" "$P14b" "$P14b" archives
if [[ $RC -eq 0 && "$OUT" != *outside-arch-9c1* && "$ERR" == *"$LINK_REFUSED"* ]]; then pass "R14b: project archives through a symlinked archive folder is refused"
else fail "R14b: project archives through a symlinked archive folder is refused" "rc=$RC out=[$OUT] err=[$ERR]"; fi
P14c="$H/p14c"; mkdir -p "$P14c/.oss" "$T/evil-logs14-real"
ln -s "$T/evil-logs14-real" "$P14c/.oss/logs"; ln -s "$T/evil-list" "$T/evil-logs14-real/current-session"
olog "$H" "$P14c" "$P14c" list
if [[ $RC -eq 0 && "$OUT" != *outside-name-9c1* && "$ERR" == *"$LINK_REFUSED"* ]]; then pass "R14c: project list through a symlinked .oss/logs is refused"
else fail "R14c: project list through a symlinked .oss/logs is refused" "rc=$RC out=[$OUT] err=[$ERR]"; fi
P14d="$H/p14d"; mkp "$P14d"; echo hi > "$P14d/.oss/logs/current-session/build.log"
olog "$H" "$P14d" "$P14d" list
[[ $RC -eq 0 && "$OUT" == *build.log* && "$ERR" != *"$LINK_REFUSED"* ]] && pass "R14d control: a plain project list still shows build.log" \
    || fail "R14d control: a plain project list still shows build.log" "rc=$RC out=[$OUT] err=[$ERR]"

echo "Results: $RUN run, $FAILED failed"
[[ $FAILED -eq 0 ]]
