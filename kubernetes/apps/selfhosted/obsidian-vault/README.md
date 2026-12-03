# obsidian-vault

The Obsidian vault in the cluster: a Syncthing hub that keeps it in step with the owner's
devices, and the scheduled jobs that read and write it. Most of this guide is about the
reading pipeline, the jobs that connect the feed reader (Miniflux, `selfhosted/miniflux`) to
the vault.

## What is here

| Folder                 | Flux Kustomization      | What it holds                                                                                                                               |
| ---------------------- | ----------------------- | ------------------------------------------------------------------------------------------------------------------------------------------- |
| `vaults/second-brain/` | `obsidian-second-brain` | The vault's volume (`obsidian-second-brain`: the CephFS folder `/vaults/second-brain`) and its hourly VolSync backup. One folder per vault. |
| `app/`                 | `obsidian-vault`        | The Syncthing hub (HelmRelease `obsidian-vault`), its config volume, and the secrets the jobs read.                                         |
| `jobs/`                | `vault-jobs`            | The jobs that run as Kubernetes CronJobs (HelmRelease `vault-jobs`), and the read-only ClusterRole Night Watch uses (`rbac.yaml`).          |

Related, outside this folder:

- **Job scripts**: the private `dapperdivers/vault-jobs` repository, which builds the public
  image `ghcr.io/dapperdivers/vault-jobs`. One Python script per job; each script's docstring
  is its reference. No script lives in this repository.
- **Jobs that need a model**: Round Table Triggers in
  `kubernetes/apps/roundtable/knights/app/` (`triggers-vault-jobs.yaml`,
  `trigger-nightwatch.yaml`). A knight runs the same script from the same image.

### The Syncthing hub

Deployment `obsidian-vault-syncthing`. Its UI is `https://vault-sync.${SECRET_DOMAIN}` on the
internal gateway; devices sync to port 22000 on its own load-balancer address
(`OBSIDIAN_VAULT_VIP_GATEWAY`). The config volume (`obsidian-vault`) holds the hub's identity
and is backed up, so the device ID survives a rebuild. The API key is pinned from the
SOPS-encrypted Secret `obsidian-vault-secret`, so the jobs' copy of it cannot drift.

Each vault is mounted at `/data/<vault>` in the hub and `/vaults/<vault>` in the CronJobs. A
vault that has no `.stfolder` marker is not synced yet, and every job skips it.

The vault is a folder with a fixed name on CephFS, `/vaults/second-brain`
(`vaults/second-brain/volume.yaml`), attached by name the same way the VolSync repositories
are. The Round Table knights and the vault checks mount the same folder, at `/vault`, through
a PersistentVolume of the same shape in their own namespace
(`kubernetes/apps/roundtable/infrastructure/app/vault-hub.yaml`). There is one copy in the
cluster: a knight sees what the hub has at once. What a knight writes reaches the owner's
devices when the hub next scans the folder, which can take up to an hour; the CronJobs here
ask the hub to rescan, the knights do not.

Nothing about the volume is generated, so nothing needs repointing. A restore with
`task volsync:restore` writes into the same folder. On a rebuilt cluster both namespaces
attach to the files already there, because Ceph runs outside the cluster; a restore is only
for losing the files themselves. Backups read the live files (`VOLSYNC_COPYMETHOD: Direct`),
since a volume attached this way cannot be snapshotted.

## Jobs

There are two ways a job runs. Both run the same scripts.

### CronJobs (`vault-jobs` HelmRelease, namespace `selfhosted`)

Jobs that need no model, or only the local one. The CronJob is named `vault-jobs-<job>`.
Schedules are in the cluster's `${TIME_ZONE}` (`America/New_York`). Every job has
`concurrencyPolicy: Forbid`, keeps one successful and two failed Jobs, and asks the Syncthing
hub for a rescan after writing.

| Job               | Schedule        | What it does                                                                                                                      |
| ----------------- | --------------- | --------------------------------------------------------------------------------------------------------------------------------- |
| `snapshot`        | `15 * * * *`    | Writes `Vault Snapshot.md` and `Vault Catalog.md` under `Agents/Generated/`: plain-Markdown views for agents that read raw files. |
| `nightly`         | `0 2 * * *`     | Fills in missing `description:` frontmatter with the local model, then writes `Agents/Generated/Vault Health.md`.                 |
| `weekly-review`   | `0 7 * * 0`     | Writes the weekly review note under `Journal/<year>/Weekly/`.                                                                     |
| `feed-sorter`     | `10,40 * * * *` | Reading pipeline: scores new entries of one Miniflux category and marks the low-scoring part read.                                |
| `reading-inbox`   | `*/15 * * * *`  | Reading pipeline: one note under `Inbox/Reading/` per newly starred article.                                                      |
| `miniflux-export` | `30 1 * * *`    | Reading pipeline: copies the reader's configuration into `System/Miniflux/` and writes `Agents/Generated/Feed Health.md`.         |

### Round Table Triggers (namespace `roundtable`)

Jobs that need Claude. A Trigger hands a knight a task; the knight runs the script's
`--collect` half, answers the requests it prints, and runs its `--file` half, which checks
the answers and does the writing. The knight never writes to the vault itself. Schedules are
in `America/New_York`, the same zone as `${TIME_ZONE}`.

A run wakes the knight and takes a model turn even when there is nothing to do, so the jobs
that usually find nothing are **checked first**. For those the schedule belongs to a plain
CronJob with no model, `vault-checks-<job>` (HelmRelease `vault-checks`,
`kubernetes/apps/roundtable/vault-checks/`). It runs the job's script with `--pending`, which
counts what a run would do and writes nothing (a recording counts without being transcribed),
and calls the job's Trigger only when the count is above zero. In the table, "checked" marks
those jobs; the others keep a schedule on the Trigger and always start their knight.

| Job               | Schedule               | Knight (model)   | What it does                                                                                                                                                                                                                                      |
| ----------------- | ---------------------- | ---------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `reading-process` | checked `40 * * * *`   | patsy (Haiku)    | Reading pipeline: adds a `## Digest` section to each new article note, and files the notes digested on an earlier run.                                                                                                                            |
| `voice-inbox`     | checked `5,35 * * * *` | patsy (Haiku)    | Turns recordings in `Inbox/Voice/` into transcribed, summarised notes.                                                                                                                                                                            |
| `link-suggester`  | `20 0 * * *`           | patsy (Sonnet)   | Asks which existing notes a few unlinked notes relate to and appends the links that check out to each note as a `## Related` section (once, marked with a comment naming the job). `Agents/Generated/Link Suggestions.md` records what was added. |
| `blog-scout`      | `30 5 * * 0,3`         | patsy (Sonnet)   | Suggests blog post ideas from recently filed articles.                                                                                                                                                                                            |
| `blog-drafter`    | checked `25 6 * * *`   | patsy (Opus)     | Writes the first draft of a blog note the owner set to `stage: drafting`.                                                                                                                                                                         |
| `nightwatch`      | `0 3 * * *`            | tristan (Sonnet) | Checks the cluster with read-only access, triages what is new, and writes `Agents/NightWatch/<date>.md` with a ledger beside it.                                                                                                                  |

Things that differ from a CronJob:

- The two jobs that poll often run on Haiku. For a checked job the cron line is in the
  `vault-checks` HelmRelease and the model in its Trigger; for the others both are in the
  Trigger.
- A check reads the same volume the knights do. Settings that change what counts as work
  (`READING_AUTOFILE`) are set on the check as well as on the knight, and must match.
- Knights scale to zero when idle. `Suspended` in `kubectl get knights -n roundtable` is
  normal; a task wakes the knight.
- The knights run on the Claude subscription and stop taking tasks once a usage window is 80%
  used (`CLAUDE_PLAN_RESERVE` on the Knight).
- Settings are environment variables on the Knight (`patsy.yaml`, `tristan.yaml`), not in the
  `vault-jobs` HelmRelease, because the script runs in the knight's pod.

## The reading pipeline

```mermaid
flowchart TD
    web(["Feeds on the web"]) --> mf[("Miniflux")]
    profile["System/Feed Interests.md<br/>(owner edits)"] --> sorter
    mf -->|"new unread entries,<br/>one category"| sorter["feed-sorter"]
    sorter -->|"marks the low-scoring part read"| mf
    mf -->|"unread shortlist"| owner(("Owner"))
    owner -->|"stars an article"| mf
    mf -->|"starred entries"| inbox["reading-inbox"]
    inbox --> note["Inbox/Reading/ note"]
    note --> process["reading-process"]
    process <-->|"one answer per article"| patsy{{"patsy (Round Table knight)"}}
    process -->|"adds a Digest section"| note
    process -->|"next run: moves the note"| filed["the digest's folder<br/>(or Library/Reading/)"]
    mf -->|"configuration"| export["miniflux-export"]
    export --> copy["System/Miniflux/ export<br/>+ Feed Health note"]
```

1. **Sort.** Twice an hour `feed-sorter` scores the new unread entries of one Miniflux category
   (`SORT_CATEGORY`, "Security firehose") against the owner's profile note and marks the
   low-scoring part read. Other categories are never touched. Marking read is all it does:
   nothing is deleted, starred or unsubscribed, and a read entry stays in Miniflux's History.
2. **Shortlist.** What is still unread in that category is the shortlist.
3. **Star.** The owner stars an article in Miniflux, from any category. That is the "keep this"
   signal, and it also feeds the sorter's scoring.
4. **Inbox note.** Within 15 minutes `reading-inbox` writes one note per newly starred entry
   under `Inbox/Reading/`, with the link, the feed and the article text.
5. **Digest.** At the next hourly run `reading-process` has patsy answer for each unprocessed
   note and inserts a `## Digest` section above `## My notes`: summary, why it matters, related
   notes, a suggested folder, ideas worth a note of their own.
6. **File.** The hourly run after that moves the note out of `Inbox/Reading/` into the folder
   the digest names (`Library/Reading/` when it names none), sets `status: active`, adds
   `filed: <date>` and puts the folder's tag first in its tags when the vault note
   `System/Folder Tags.md` lists one for that folder. Nobody reviews the move: a starred
   article counts as read.
7. **Export.** At 01:30 `miniflux-export` copies the reader's configuration into the vault and
   writes the Feed Health note. Nothing else depends on it, but it is the only copy of the
   configuration outside the Miniflux database.

The morning brief is separate: the Round Table `morning-briefing-phase1` chain
(`kubernetes/apps/roundtable/knights/app/chain-morning-briefing.yaml`) reads Miniflux through
its own tool server and does not use these jobs' files.

### What each job reads and writes

| Job               | Reads                                                                                                                | Writes                                                                                                                                                                         | Calls                                                                           | If it fails                                                                                                                             |
| ----------------- | -------------------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ | ------------------------------------------------------------------------------- | --------------------------------------------------------------------------------------------------------------------------------------- |
| `feed-sorter`     | The profile note; unread entries of `SORT_CATEGORY` after its high-water mark; the 200 most recently starred entries | Entry status `read` in Miniflux; its state file, decisions file and the Feed Sorter Review note                                                                                | Miniflux API (GET, and PUT for the status); Ollama `/api/embed` (`EMBED_MODEL`) | Nothing is marked and the high-water mark does not move. Entries stay unread and the next good run works the backlog off, oldest first. |
| `reading-inbox`   | The 200 most recently starred entries; its ledger                                                                    | One note per new starred entry (at most 20 a run) and the ledger, under `Inbox/Reading/`                                                                                       | Miniflux API, GET only                                                          | Stars are untouched, so the next run picks the same entries up.                                                                         |
| `reading-process` | Notes in `Inbox/Reading/` with `type: article` and no `processed:` that have not been edited for 5 minutes           | A `## Digest` section, `processed: <date>` and extra tags in the note (at most 5 notes a run); its attempts ledger; digested notes moved to their folder, and its filed ledger | Nothing: patsy supplies the answers                                             | A failed article is counted and retried on later runs; after three failures it is left alone.                                           |
| `miniflux-export` | Miniflux settings, categories, feeds, OPML export, entry counts                                                      | `System/Miniflux/feeds.opml`, `System/Miniflux/miniflux-config.json`, `Agents/Generated/Feed Health.md`, each only when it changed                                             | Miniflux API, GET only                                                          | The previous export stays as it was. Fails on purpose when Miniflux has fewer than half the feeds of the last export (see the runbook). |

`feed-sorter`, `reading-inbox` and `miniflux-export` read the Miniflux API key from the Secret
`obsidian-vault-miniflux-secret` (ExternalSecret `obsidian-vault-miniflux`, Infisical key
`MINIFLUX_API_KEY`).

### Files in the vault

Paths are relative to the vault root. "Generated" files are overwritten by their job: do not
edit them.

| Path                                          | Owner                                                                                                                                                                 |
| --------------------------------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `System/Feed Interests.md`                    | **The owner edits it.** `feed-sorter` writes a starter once, when the note does not exist, and never touches it again.                                                |
| `Inbox/Reading/<date> <title>.md`             | Created by `reading-inbox`. `reading-process` adds the Digest, then moves the note to the digest's folder (`status: active`, `filed:`). `## My notes` is the owner's. |
| `Inbox/Reading/ledger.json`                   | Generated by `reading-inbox`: Miniflux entry id to the note it wrote, so a filed or deleted note is not written again.                                                |
| `Inbox/Reading/process-ledger.json`           | Generated by `reading-process`: failed attempts per note file name.                                                                                                   |
| `Inbox/Reading/filed-ledger.json`             | Generated by `reading-process`: where each note was moved and when (30 days).                                                                                         |
| `Agents/Generated/feed-sorter-state.json`     | Generated by `feed-sorter`: calibration, `last_id`, `last_run`, per-day counts for 14 days.                                                                           |
| `Agents/Generated/feed-sorter-decisions.json` | Generated by `feed-sorter`: one row per entry handled in the last 14 days (at most 5000).                                                                             |
| `Agents/Generated/Feed Sorter Review.md`      | Generated by `feed-sorter` on its first run of each day.                                                                                                              |
| `System/Miniflux/feeds.opml`                  | Generated by `miniflux-export`: the subscriptions.                                                                                                                    |
| `System/Miniflux/miniflux-config.json`        | Generated by `miniflux-export`: user settings, category flags, per-feed options. Never feed credentials.                                                              |
| `Agents/Generated/Feed Health.md`             | Generated by `miniflux-export`.                                                                                                                                       |

### The profile note

`System/Feed Interests.md` holds bullets under `##` headings. Only bullets count; other lines,
and bullets still carrying the starter's `(replace me)` marker, are ignored.

| Section        | Meaning                                                                                                                 |
| -------------- | ----------------------------------------------------------------------------------------------------------------------- |
| `## Interests` | One topic per bullet, in the words an article about it would use. An entry is scored by its nearest interest.           |
| `## Noise`     | Kinds of entry to push down, for example "webinar invitation, product launch".                                          |
| `## Watchlist` | Names matched as whole words (three characters or more). An entry that mentions one is always kept, whatever its score. |

Until the note has at least one real interest the sorter does nothing. The note may also hold
a `## Priority categories` section; no job reads it now that `night-shift` is gone.

## Tuning the sorter

**How the sorter decides.** For each new entry it first checks, in this order: a watchlist hit
(kept), a title already seen in the category this week (read, "duplicate"), non-English text
(read). Everything else is scored from the title and the start of the text: similarity to the
nearest interest, plus similarity to the three nearest starred articles, minus similarity to
the nearest noise bullet. Each part is standardised against a 30-day sample of the category, and
the cut-off is the `READ_BELOW_PCT` percentile of that sample.

**Change the cut-off.** `READ_BELOW_PCT` on the `feed-sorter` controller in the HelmRelease
(now `"50"`): higher marks more entries read, lower keeps more. It is a pull request, not a
vault edit.

**Edit the profile.** Change the bullets from any device; the note is read on every run. Add or
reword an interest for something that should have been kept, add a noise bullet for something
that should not. A watchlist change applies on the next run with no recalibration.

**What triggers recalibration.** The 30-day sample is re-measured when the Interests bullets,
the Noise bullets or `READ_BELOW_PCT` change, and otherwise every 7 days. The log line is
`calibrated on N entries; cut-off ...`. With fewer than 50 entries in the sample the sorter
marks nothing. Overriding `READ_BELOW_PCT` in a one-off Job therefore recalibrates twice: once
for that run, and again on the next scheduled run.

**Read the Feed Sorter Review note.** It is rewritten once a day and covers yesterday onwards:

- The line under the header gives the current cut-off score.
- **Counts**: new, kept by score, kept by watchlist, and read as low score, duplicate or
  non-English, for yesterday and the last 7 days. This is the place to see what share is
  actually being removed.
- **Misses**: entries you starred that the sorter had marked read or scored below today's
  cut-off. Each one is an argument for a new or reworded interest. To produce one on purpose,
  find a marked-read entry in Miniflux's History and star it.
- **Top kept**: the highest scores left unread. Junk here wants a noise bullet.
- **Borderline**: marked read, closest below the cut-off. If these look worth reading, the
  cut-off is too high or an interest is missing.
- **Other marked read**: a sample across the rest. It should look uninteresting.

Scores are standardised against the sample, so only their order and their distance from the
cut-off mean anything. Watchlist, duplicate and non-English rows show `n/a`.

**Other knobs** (environment variables with defaults in the scripts): `SORT_MAX_PER_RUN` (1500
entries a run), `SORT_WINDOW_HOURS` (3, first run only), `READING_PER_RUN` (20),
`READING_MAX_CHARS` (40000), `READING_PROCESS_PER_RUN` (5), `READING_MIN_AGE_S` (300),
`READING_AUTOFILE` (set to `true` on patsy; unset means no filing), `READING_FILE_FALLBACK`
(`Library/Reading`), `FEED_STALE_DAYS` (90). A CronJob's go in its controller's `env` in
`jobs/helmrelease.yaml`; `reading-process`'s go in `env` on the patsy Knight.

## Checking health

**In the vault.**

- **Feed Sorter Review** for the sorter's calls (above).
- **Feed Health** for the reader itself: totals, feeds with parsing errors, enabled feeds whose
  newest entry is older than 90 days, enabled feeds with no entries, and the busiest feeds of
  the last 7 days.
- **Vault Health** for the vault: written nightly by `nightly`.
- **`Agents/NightWatch/<date>.md`** for the cluster.

**In the cluster.**

```sh
# CronJobs: last schedule and last success of each
kubectl get cronjob -n selfhosted -l app.kubernetes.io/name=vault-jobs

# Runs still kept for one job (one successful, two failed), and their logs
kubectl get jobs -n selfhosted -l app.kubernetes.io/controller=feed-sorter
kubectl logs -n selfhosted -l app.kubernetes.io/controller=feed-sorter --tail=100 --prefix

# Round Table jobs: schedule, knight and when each last fired
kubectl get triggers -n roundtable

# The checks: when each last ran, and what the last one counted
kubectl get cronjob -n roundtable -l app.kubernetes.io/instance=vault-checks
kubectl logs -n roundtable -l app.kubernetes.io/controller=reading-process --tail=20

# The last few firings of one, each with its outcome
kubectl get trigger -n roundtable reading-process -o jsonpath='{.status.recentFirings}'
```

A CronJob whose last run failed raises the `CronJobLastRunFailed` alert after 15 minutes; it
clears on the next successful run. Each script ends with a one-line summary
(`feed-sorter: 40 new; 12 left unread by score, ...`); a Round Table run ends with
`<job>: filed N of M answer(s)`, which the knight quotes in its reply.

## Runbook

### A job succeeds but does nothing

Each of these is a normal exit with a line in the log, not an error:

- `has no .stfolder marker`: the vault volume is empty or not synced. Look at the Syncthing hub.
- `MINIFLUX_URL / MINIFLUX_API_KEY not set`.
- `writing a starter System/Feed Interests.md` or `has no interests yet`: the profile note
  needs editing.
- `no Miniflux category named ...`: the category was renamed in Miniflux. `SORT_CATEGORY` (a
  YAML anchor in the HelmRelease) must match its title exactly.
- `too few to calibrate, nothing marked`: fewer than 50 entries in the category in 30 days.

### The HelmRelease will not upgrade

Values the app-template schema rejects make the upgrade fail and roll back, so the CronJobs
keep their old spec. `kustomize build` cannot see this. The "Obsidian Vault" workflow renders
both HelmReleases with their chart on every pull request that touches them; run the same
locally before pushing:

```sh
scripts/helm-values-check.sh kubernetes/apps/selfhosted/obsidian-vault/*/helmrelease.yaml
```

If it happens anyway, check `flux get hr -n selfhosted vault-jobs` and revert the offending
commit. A script that fails on start is a `vault-jobs` problem: its CI starts every script the
way a CronJob does before an image is published. The data jobs are safe to miss runs: each
resumes from its own ledger or high-water mark.

### A Round Table run fails or never happens

0. For a checked job, look at its check first (commands above). Its log ends with
   `{"job": "<job>", "count": N}`. A count of zero means there was nothing to do and the knight
   was rightly left alone. A check that found work and could not tell the gateway fails, and
   `CronJobLastRunFailed` fires.
1. `kubectl get triggers -n roundtable`: is the Trigger Ready, and when did it last fire?
2. `recentFirings` on the Trigger (above): a firing with an `outcome` ran; one with a
   `skipReason` did not.
3. `kubectl get knights -n roundtable`: `Suspended` is idle and normal. A knight that stays
   not Ready after a task arrives is the problem; look at its pod in `roundtable`.
4. A reply that says the run FAILED quotes what the script printed. `--collect` exits 3 when
   the vault is not synced.

Nothing is lost by a missed run: `reading-process` and `voice-inbox` pick the same notes and
recordings up next time.

### The model server is unavailable

`feed-sorter` needs it for embeddings (`MODEL_BASE_URL`, `EMBED_MODEL`). The run fails before
anything is marked read, so nothing is lost: entries pile up unread. The server is llama.cpp
(`kubernetes/apps/ai/llama-cpp`): check that its pod is up and that `GET /v1/models` lists
`EMBED_MODEL` and `CHAT_MODEL`. `nightly` and `weekly-review` use the chat model too.

### The sorter is catching up after an outage

The sorter remembers the highest entry id it handled (`last_id`) and asks for unread entries
after it, oldest first, at most `SORT_MAX_PER_RUN` (1500) a run. After an outage it works the
backlog off over the following runs and logs `N more wait for the next run` until it is level.
Nothing is skipped and there is nothing to do. To go faster, run it by hand between schedules
(below). Entries less than a minute old are left for the next run on purpose.

### An article is stuck unprocessed

Open the note and check in this order:

1. **Edited recently.** A note touched in the last 5 minutes is skipped.
2. **Backlog.** Five notes a run, in file-name order.
3. **Given up.** Three failed attempts. Delete the note's entry from
   `Inbox/Reading/process-ledger.json`, or delete the file to release every note.
4. **Not an inbox article any more.** The job only looks at notes directly in `Inbox/Reading/`
   with `type: article` in the frontmatter. A note that was moved or lost its frontmatter is
   out of scope.
5. **Half-processed by hand.** To redo a digest, remove both the `processed:` line and the
   whole `## Digest` section. With only the Digest removed the note is skipped.
6. **The answer is rejected every time.** The script drops related notes and folders that do
   not exist and quotes that are not in the article, but an answer with no summary, or no JSON
   at all, is a failure. Usually the article text is the problem (a page that would not
   scrape). The job stops by itself after the third attempt.

A starred article with no note at all is a `reading-inbox` question: it considers only the 200
most recently starred entries and skips any entry id already in `Inbox/Reading/ledger.json`
(that is what stops a filed or deleted note coming back). Remove the id from the ledger to
have the note written again.

### The export's shrink guard fires

`miniflux-export` fails every night with
`Miniflux has N feeds but the last export has M; refusing to overwrite it` when the live
instance has fewer than half the feeds of the last export (and that export had at least 10).
This is the intended behaviour after Miniflux was rebuilt empty: the good export is protected
until the feeds are back.

- **Rebuilt instance:** restore first (next section). The job succeeds again once the feed
  count is back above half.
- **The drop is intended** (you really removed most of the feeds): run the export once with
  `--force`. That is a command-line flag, not an environment variable, so the one-off Job needs
  its arguments replaced; see the last example below.

### Run a job once by hand

**A CronJob:**

```sh
kubectl create job -n selfhosted --from=cronjob/vault-jobs-feed-sorter feed-sorter-manual
kubectl logs -n selfhosted job/feed-sorter-manual -f
kubectl delete job -n selfhosted feed-sorter-manual
```

`concurrencyPolicy: Forbid` does not apply to a Job made this way: do not start one while the
scheduled run is due or running.

To override an environment variable for one run, edit the Job before creating it. This sets
`SORT_MAX_PER_RUN` whether or not the CronJob already has it:

```sh
kubectl create job -n selfhosted --from=cronjob/vault-jobs-feed-sorter feed-sorter-manual \
  --dry-run=client -o json \
  | jq '.spec.template.spec.containers[0].env |= (map(select(.name != "SORT_MAX_PER_RUN")) + [{"name": "SORT_MAX_PER_RUN", "value": "3000"}])' \
  | kubectl create -f -
```

Flags (`--dry-run` on every job, `--force` on the export) go in the container's arguments
instead. The arguments are the job's name; the image's entrypoint passes whatever follows a
`--` on to the script, for every vault:

```sh
kubectl create job -n selfhosted --from=cronjob/vault-jobs-miniflux-export miniflux-export-force \
  --dry-run=client -o json \
  | jq '.spec.template.spec.containers[0].args = ["miniflux-export", "--", "--force"]' \
  | kubectl create -f -
```

**A Round Table job:** annotate its Trigger with a new value.

```sh
kubectl annotate trigger -n roundtable reading-process ai.roundtable.io/run-now=$(date +%s) --overwrite
kubectl get trigger -n roundtable reading-process -o jsonpath='{.status.recentFirings[0]}'
```

That starts the knight whatever the check would say. Do not create a Job from the operator's
`trigger-<job>` CronJob: the operator skips it as a missed schedule. To run only a check:

```sh
kubectl create job -n roundtable --from=cronjob/vault-checks-reading-process reading-check-manual
kubectl logs -n roundtable job/reading-check-manual
kubectl delete job -n roundtable reading-check-manual
```

## Restoring Miniflux from the export

> **Warning: the restore mode has not been run against a real instance.** `--restore-plan` is
> read-only and safe to try. `--restore` creates and updates through the Miniflux API. Read the
> plan before applying it, and expect to finish some of it by hand.

Miniflux keeps all its state in Postgres. If the database or a backup of it survives, restore
that: it brings back entries, read state and stars, which the export does not hold. The export
is for when the database is gone. It holds the subscriptions (`feeds.opml`) and what OPML does
not carry (`miniflux-config.json`: user settings, category flags, per-feed options). It never
holds feed usernames, passwords, cookies or proxy URLs, only the names of the ones that were
set.

The procedure, as documented in the export script:

1. Log in to the new instance and create an API key (Settings, API Keys).
2. From a machine that has the vault, a checkout of `dapperdivers/vault-jobs` and a way to
   reach Miniflux, for example `kubectl port-forward -n selfhosted svc/miniflux 8080:8080`:

   ```sh
   cd vault-jobs/scripts
   export MINIFLUX_URL=http://127.0.0.1:8080 MINIFLUX_API_KEY=<the new key>
   python3 miniflux-export.py --restore-plan <vault>      # look at what it would do
   python3 miniflux-export.py --restore <vault> --yes
   python3 miniflux-export.py --restore-plan <vault>      # should now report no differences
   ```

   `<vault>` is the vault folder on that machine. The script needs its helper module
   (`vaultlib.py`) beside it and nothing outside the Python standard library. The plan prints
   feed titles and URLs: run it in a terminal, never as a CronJob.

3. Re-enter by hand whatever the last plan still lists: feed credentials and any option the API
   did not accept.
4. Put the new API key in Infisical as `MINIFLUX_API_KEY`, so the vault jobs and the `miniflux`
   tool server pick it up and the nightly export resumes. Until the restore is done the nightly
   run fails on purpose rather than overwrite the export with an empty one.

What a restore does: creates missing categories, imports only the missing feeds from the OPML,
then sets category flags, feed options and user settings. It never deletes, and it leaves
alone feeds and categories that exist in Miniflux but not in the export. `--restore` refuses to
run without `--yes` and exits non-zero if anything failed or still differs.

After a rebuild with a new database, entry ids start again from the beginning. This follows
from the code and has not been tested either:

- `feed-sorter` only asks for entries after `last_id`, so it would see nothing new for a long
  time. Delete `Agents/Generated/feed-sorter-state.json`; the next run recalibrates and starts
  from the last 3 hours. It marks nothing until the category has 50 entries again.
- `reading-inbox` skips entry ids that are in its ledger, and new ids will collide with old
  ones. Empty `Inbox/Reading/ledger.json`.

## Privacy

This repository is public; the vault is not. The rule for anything added here:

- **What the owner reads and cares about lives in the vault**: interests, noise and watchlist
  in the profile note, the feed list in the export. None of it belongs in a manifest, a
  Trigger's task text, a commit message or a pull request. Use made-up examples.
- **Keys live in secrets**: the Miniflux API key comes from Infisical through an ExternalSecret,
  the Syncthing API key from the SOPS-encrypted Secret.
- **Job logs are not private.** They leave the pod and are kept with the rest of the cluster's
  logs. The scripts are written accordingly: the sorter logs titles and feed names but never
  watchlist names, the export logs counts only.
- The one name in Git is the sorted category's title, because the sorter needs it as
  configuration.

## Changing things

| To                                   | Do                                                                                                                                                                            |
| ------------------------------------ | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Change a script                      | Pull request in `dapperdivers/vault-jobs`. Its CI publishes a new image; Renovate proposes the new tag here.                                                                  |
| Roll a new image out to the CronJobs | The `&image` anchor in `jobs/helmrelease.yaml`, tag and digest together.                                                                                                      |
| Roll a new image out to the knights  | The `vault-jobs` arsenal's `oci.reference` in `patsy.yaml` and `tristan.yaml` (`kubernetes/apps/roundtable/knights/app/`).                                                    |
| Add a job that needs no model        | Copy a controller in `jobs/helmrelease.yaml` and change its name, schedule, deadline, `args` and `env`.                                                                       |
| Add a job that needs Claude          | Copy a Trigger in `triggers-vault-jobs.yaml` and change the job name, script and schedule. The script needs the `--collect` and `--file` modes (see the `vault-jobs` README). |
| Add a vault                          | A folder under `vaults/`, a Flux Kustomization for it in `ks.yaml`, and a `persistence` entry in both HelmReleases.                                                           |
