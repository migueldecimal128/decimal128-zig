# SPDX-FileCopyrightText: 2026 MiguelDecimal128
# SPDX-License-Identifier: MIT

# Rosetta totals: one section per test step's report directory under
# rosetta-report/, from the ROSETTA lines the runners appended there
# (ROSETTA_REPORT_DIR). Per runner and corpus the TOTAL line (native, which
# reports per file only, is summed here), then every ROSETTA-MISMATCH, then a
# ROSETTA-PROBLEM line for a corpus that failed a case, ran no case, or has
# file lines but no TOTAL, for an empty report file, and for a directory
# with no ROSETTA line. To the log and the job summary; exit 1 on any
# problem or when no report was written.
root=rosetta-report
summary=${GITHUB_STEP_SUMMARY:-/dev/null}
status=0
runs=$(find "$root" -mindepth 1 -maxdepth 1 -type d 2>/dev/null | sort)
if [ -z "$runs" ] || [ -z "$(find "$root" -name '*.txt' 2>/dev/null)" ]; then
  echo "ROSETTA-PROBLEM no report files under $root" | tee -a "$summary"
  exit 1
fi
for run in $runs; do
  section=$(find "$run" -name '*.txt' | sort | xargs cat | awk '
      function v(f) { sub(/^[a-z]+=/, "", f); return f + 0 }
      $1 == "ROSETTA" && $5 == "TOTAL" {
        print
        k = $2 " " $3 " " $4; total[k] = 1; ntotal++
        if (v($9) > 0) problem[++np] = k " failed=" v($9)
        if (v($6) == 0) problem[++np] = k " ran no case"
        next
      }
      $1 == "ROSETTA" && $4 == "native" {
        k = $2 " " $3
        if (!(k in nf)) norder[++nn] = k
        nf[k]++; nc[k] += v($6); npass[k] += v($7); ns[k] += v($8); nx[k] += v($9)
        next
      }
      $1 == "ROSETTA" { seen[$2 " " $3 " " $4] = 1; next }
      $1 == "ROSETTA-MISMATCH" { mismatch[++nm] = $0; next }
      END {
        if (ntotal + nn == 0) problem[++np] = "no ROSETTA lines"
        for (i = 1; i <= nn; i++) {
          k = norder[i]
          printf "ROSETTA %s native TOTAL cases=%d passed=%d skipped=%d failed=%d (sum of %d files)\n", k, nc[k], npass[k], ns[k], nx[k], nf[k]
          if (nx[k] > 0) problem[++np] = k " native failed=" nx[k]
          if (nc[k] == 0) problem[++np] = k " native ran no case"
        }
        for (k in seen) if (!(k in total)) problem[++np] = k " has file lines but no TOTAL"
        for (i = 1; i <= nm; i++) print mismatch[i]
        for (i = 1; i <= np; i++) print "ROSETTA-PROBLEM " problem[i]
        exit (nm + np > 0)
      }') || status=1
  for f in $(find "$run" -name '*.txt' -empty | sort); do
    section="$section"$'\n'"ROSETTA-PROBLEM empty report file $(basename "$f")"
    status=1
  done
  printf '### Rosetta: %s\n```\n%s\n```\n' "$(basename "$run")" "$section" | tee -a "$summary"
done
exit $status
