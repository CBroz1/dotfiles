#!/usr/bin/env bash
# Group tasks into batches that touch no file in common, so every task in a
# batch can be executed at once and still be staged and committed on its own.
#
#   concurrent_tasks.sh ~/wrk/spyglass/<wt>/.claude/_files_by_task.txt
#
# Input is shell-style, one line per task:  t1="A.py B.py"
# Output is one line per batch, tasks in file order:
#
#   batch 1: t1 t3 t4
#   batch 2: t2 t5
#
# Greedy in task order: a task joins the earliest batch whose files it does not
# overlap. Batches are a safe parallelization, not an optimal packing.
set -euo pipefail

list=${1:?usage: concurrent_tasks.sh <_files_by_task.txt>}

awk -F= '
/^[[:space:]]*[A-Za-z_][A-Za-z0-9_]*[[:space:]]*=/ {
    key = $1
    gsub(/[[:space:]]/, "", key)
    val = substr($0, index($0, "=") + 1)
    gsub(/"/, "", val)
    order[++n] = key
    files[key] = val
}
END {
    while (placed < n) {
        delete used
        batch = ""
        for (i = 1; i <= n; i++) {
            key = order[i]
            if (key in done) continue
            delete f
            cnt = split(files[key], f, " ")
            clash = 0
            for (j = 1; j <= cnt; j++)
                if (f[j] in used) clash = 1
            if (clash) continue
            for (j = 1; j <= cnt; j++) used[f[j]] = 1
            done[key] = 1
            placed++
            batch = batch (batch ? " " : "") key
        }
        printf "batch %d: %s\n", ++b, batch
    }
}
' "$list"
