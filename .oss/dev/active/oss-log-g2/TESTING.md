# Testing: oss-log-g2 (2.2.5)

Targeted test files, one at a time, on a separate Linux test machine.

## M1 RED (expected)
- hooks/__tests__/oss-log-name-global.test.sh: fails on the name and link rows (no fix yet).
- hooks/__tests__/oss-safe-path.test.sh: passes with TMPDIR set; with TMPDIR unset the tightened G2 rows fail (global
  fallback).

## Results
- (pending)

## Last Updated: 2026-12-09 20:26 +07 by /oss:build
