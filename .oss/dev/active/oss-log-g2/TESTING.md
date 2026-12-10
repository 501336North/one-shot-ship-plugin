# Testing: oss-log-g2 (2.2.5)

Targeted test files, one at a time, on a separate Linux test machine.

## M1 RED (expected)
- hooks/__tests__/oss-log-name-global.test.sh: fails on the name and link rows (no fix yet).
- hooks/__tests__/oss-safe-path.test.sh: passes with TMPDIR set; with TMPDIR unset the tightened G2 rows fail (global
  fallback).

## Results
- RED and GREEN, one job on public main 7b6d0e9c with the RED commit's then the GREEN commit's hooks/ changes
  applied, file shas pinned after each step, 2026-12-09 21:01-21:05 +07, 7 of 7 runs as expected:
  - RED: name-global 10 pass / 40 fail (all name and link rows); oss-safe-path 25/0 with TMPDIR set; 19/6 with
    TMPDIR unset (the 4 tightened G2 rows on the global fallback, plus the G2 control and G14).
  - GREEN: name-global 50/0; oss-safe-path 25/0 with TMPDIR set; 23/2 with TMPDIR unset; session-routing 124/0.
  - The 2 GREEN failures with TMPDIR unset (G2 control, G14) also fail on untouched main with TMPDIR unset: they
    come from the test machine's missing TMPDIR, not from this change.
- Full test run against main (same code: hooks/oss-log.sh, oss-safe-path.test.sh and plugin.json byte-identical,
  oss-log-name-global.test.sh different only in 3 comment lines), 2026-12-09:
  - npm ci, build and tsc --noEmit pass on main and on the fix; console.log count unchanged (32 and 32).
  - Shell suite: the same 4 files fail on main and on the fix (fetch-fallback, trust-verify-projection,
    ensure-decrypt-cli, oss-merge-test); nothing new.
  - Watcher vitest: 4018 tests, the same 7 fail on main and on the fix (6 in prompts/refactored.test.ts, 1 in
    statusline/claude-code-statusline.test.ts); nothing new, nothing fixed. Two files that call a real local model
    server (proxy-integration, ollama-real) were left out.
  - On untouched main with TMPDIR unset, oss-safe-path is 22/3; the third failure is "G2: write refuses command
    name a/b", the bug this fix closes.

## Last Updated: 2026-12-09 21:07 +07 by /oss:build
