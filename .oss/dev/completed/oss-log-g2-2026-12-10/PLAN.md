# Plan: oss-log-g2 (2.2.5)

In 2.2.4, hooks/oss-log.sh checks the command name only when a project resolves. On the global ~/.oss fallback a name
such as `a/b` or `../x` reaches `<session>/<name>.log` unchecked (CWE-22). The read-only verbs also print a project's
log file even when the project committed it as a symlink or hard link (CWE-59). The helpers the fix needs already exist
in hooks/oss-safe-path.sh (oss_valid_workflow_name, oss_single_link, oss_refuse_unsafe).

## Tasks
- M1 RED: add hooks/__tests__/oss-log-name-global.test.sh (new) and tighten the G2 rows of
  hooks/__tests__/oss-safe-path.test.sh. Commit RED alone. Expected: name-global fails on the name and link rows;
  oss-safe-path G2 rows fail only on the global fallback (TMPDIR unset).
- M2 GREEN: hooks/oss-log.sh: one name check for all 16 verbs before the route split; oss_log_read_ok (component
  symlink walk + oss_single_link) on the read, list and session paths; fail closed if oss-safe-path.sh is missing.
  Expected: name-global 50/0; oss-safe-path 25/0 (TMPDIR set); session-routing unchanged.
- M3 version: .claude-plugin/plugin.json 2.2.4 -> 2.2.5 (the only file that holds the version). No rebundle: the
  hooks are not in the bundle.
- M4 ship: security review + code review on this diff, full test run against main, then push and PR.

Last Updated: 2026-12-09 20:26 +07 by /oss:build
