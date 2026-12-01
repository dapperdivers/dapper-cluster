#!/usr/bin/env bash
# Print each workload's VPA recommendation (Goldilocks creates the VPA objects) next to the
# requests and limits its HelmRelease sets, for every namespace under kubernetes/apps/.
#
# Read only: `kubectl get vpa` and the HelmRelease files. It changes nothing in the cluster
# or the repository, except the files it writes into the output directory when given one.
#
# HelmReleases are matched to VPAs by namespace (the directory under kubernetes/apps/) and
# workload name. For app-template the workload is the HelmRelease name, or
# <HelmRelease name>-<controller>; the container is matched by name. For any other chart the
# top-level `values.resources` is used. Flux ${VAR} substitutions stay plain strings.
#
# Usage: scripts/vpa-recommendations.sh [output-dir]
#   output-dir  also write the raw recommendations (vpa-recommendations.json) there
# Needs: kubectl, jq, yq (mikefarah).
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APPS_DIR="${ROOT}/kubernetes/apps"
OUTPUT_DIR="${1:-}"

for tool in kubectl jq yq; do
    command -v "$tool" >/dev/null || { echo "missing tool: $tool" >&2; exit 1; }
done

workdir="$(mktemp -d)"
trap 'rm -rf "$workdir"' EXIT

kubectl get vpa --all-namespaces -o json > "$workdir/vpa.json"

if [ -n "$OUTPUT_DIR" ]; then
    mkdir -p "$OUTPUT_DIR"
    jq '[.items[]
         | select(.status.recommendation != null)
         | {namespace: .metadata.namespace, name: .metadata.name,
            target: .spec.targetRef.name, containers: .status.recommendation.containerRecommendations}]' \
        "$workdir/vpa.json" > "$OUTPUT_DIR/vpa-recommendations.json"
    echo "Raw recommendations written to $OUTPUT_DIR/vpa-recommendations.json" >&2
fi

# One JSON line per HelmRelease container: namespace, release, controller, container, resources.
find "$APPS_DIR" -type f \( -name '*.yaml' -o -name '*.yml' \) -print0 \
    | xargs -0 grep -lZ '^kind: HelmRelease' \
    | while IFS= read -r -d '' file; do
        ns="${file#"$APPS_DIR"/}"
        ns="${ns%%/*}"
        # yq overflows its stack when it builds a new object from some anchored files, so it
        # only converts the document; jq shapes it.
        { yq -o=json -I=0 'select(.kind == "HelmRelease")' "$file" 2>/dev/null \
            | jq -c --arg file "${file#"$ROOT"/}" --arg ns "$ns" \
                '{file: $file, ns: $ns, hr: .metadata.name, values: (.spec.values // {})}'; } \
            || echo "skipped (unparseable): $file" >&2
    done > "$workdir/hr.jsonl"

jq -r -n --slurpfile hrs "$workdir/hr.jsonl" --slurpfile vpa "$workdir/vpa.json" '
  def qty($q):
    if $q == null then null
    else ($q | tostring) as $s
      | ($s | capture("^(?<n>[0-9.]+)(?<u>[A-Za-z]*)$")) as $m
      | ($m.n | tonumber) as $n
      | (if   $m.u == "" then $n
         elif $m.u == "m" then $n / 1000
         elif $m.u == "k" then $n * 1000
         elif $m.u == "M" then $n * 1000000
         elif $m.u == "G" then $n * 1000000000
         elif $m.u == "Ki" then $n * 1024
         elif $m.u == "Mi" then $n * 1048576
         elif $m.u == "Gi" then $n * 1073741824
         else null end)
    end;
  def cpu($q): if $q == null then "-" else ((qty($q) * 1000 | round | tostring) + "m") end;
  def mem($q): if $q == null then "-" else ((qty($q) / 1048576 | round | tostring) + "Mi") end;
  def res($r; $k; $f): ($r // {}) | (.[$k] // {}) | .[$f];

  # HelmRelease containers
  [ $hrs[] as $h
    | ( ($h.values.controllers // {}) | to_entries[]
        | .key as $c
        | (.value.containers // {}) | to_entries[]
        | {file: $h.file, ns: $h.ns, hr: $h.hr, names: [$h.hr, ($h.hr + "-" + $c), $c],
           container: .key, resources: .value.resources} ),
      ( select($h.values.resources != null)
        | {file: $h.file, ns: $h.ns, hr: $h.hr, names: [$h.hr], container: null,
           resources: $h.values.resources} )
  ] as $containers
  | [ $vpa[0].items[]
      | select(.status.recommendation != null)
      | . as $v
      | .status.recommendation.containerRecommendations[]
      | . as $r
      | ([ $containers[]
           | select(.ns == $v.metadata.namespace
                    and (.names | index($v.spec.targetRef.name))
                    and (.container == null or .container == $r.containerName)) ][0]) as $c
      | [ $v.metadata.namespace, $v.spec.targetRef.name, $r.containerName,
          cpu($r.target.cpu), cpu($r.upperBound.cpu), mem($r.target.memory), mem($r.upperBound.memory),
          cpu(res($c.resources; "requests"; "cpu")), cpu(res($c.resources; "limits"; "cpu")),
          mem(res($c.resources; "requests"; "memory")), mem(res($c.resources; "limits"; "memory")),
          ($c.file // "(no HelmRelease matched)") ]
    ]
  | sort
  | (["NAMESPACE", "WORKLOAD", "CONTAINER", "VPA-CPU", "VPA-CPU-MAX", "VPA-MEM", "VPA-MEM-MAX",
      "REQ-CPU", "LIM-CPU", "REQ-MEM", "LIM-MEM", "FILE"] | @tsv),
    (.[] | @tsv)
' > "$workdir/table.tsv"

if command -v column >/dev/null; then
    column -t -s "$(printf '\t')" "$workdir/table.tsv"
else
    cat "$workdir/table.tsv"
fi
