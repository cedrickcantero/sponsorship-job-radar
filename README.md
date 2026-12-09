# Sponsorship Job Radar

An n8n workflow that checks company job boards every morning, keeps the engineering roles in the locations I'm targeting, flags whether each posting mentions visa sponsorship, and writes only the jobs it hasn't seen before to a Google Sheet. One email a day tells me what's new and whether any source failed.

![Job Radar workflow in the n8n editor](assets/job-radar-canvas.png)

## What it does

1. **Reads a list of boards.** Each entry is a source (the applicant tracking system) and a board name, for example `{ "source": "greenhouse", "board": "monzo" }`. The source and board come straight from the job URL: the domain tells you the ATS, the first path segment is the board.
2. **Fetches each board from its public API**, routed by source:
   - Ashby: `api.ashbyhq.com/posting-api/job-board/{board}`
   - Greenhouse: `boards-api.greenhouse.io/v1/boards/{board}/jobs`
   - Lever: `api.lever.co/v0/postings/{board}?mode=json`
3. **Normalizes every posting to one shape**, so nothing downstream cares which ATS it came from:
   `dedup_key, source, company, job_id, title, location, remote, url, published_at, description`
4. **Filters** by title (engineer / developer, excluding manager, sales and head-of roles) and by a list of target cities and countries.
5. **Adds `sponsorship_signal`** (`yes` / `no` / `maybe`) from the description. "No" phrases are checked first, so "we are unable to sponsor visas" can't be read as a yes because it contains "sponsor visas". Jobs marked `no` are kept and flagged, not dropped.
6. **Keeps only new jobs** and appends them to the **Radar** tab with a `first_seen` timestamp.
7. **Emails a daily summary**: the new jobs, plus any source that failed.

## Design decisions

### Idempotent writes: running it twice adds nothing
Every job gets a `dedup_key` of `source:board:job_id`. The posting ID is the stable part; it doesn't change between runs.

Duplicates are removed at two levels, because they come from two places:
- **Within one run**, *Remove Duplicates* drops repeats: the same board entered twice, or a split step that multiplies items (which once appended about 100 duplicate Lever rows). The sheet check can't catch these, because none of the copies is in the sheet yet.
- **Across runs**, *Keep New Jobs* compares the run against the keys already in the Radar sheet and keeps only the non-matches.

The sheet is the source of truth. Rows are appended, never updated or deleted, so a run that's repeated (or retried) leaves the sheet in the same state.

### Failures are isolated per source
The three *Fetch* nodes retry on failure (3 tries, 5 seconds apart), then send what still fails to an **error output** instead of stopping the run. Only the failed boards go down that branch. The other sources carry on and still get written.

Failed fetches are merged, written to an **Error** tab (`failed_at, source, board, status, message, execution_id`) and listed at the bottom of the daily email.

Retrying is the right call for a 429 or a 5xx, which can succeed a few seconds later. It can't fix a 404 (a wrong board name), so a 404 is retried briefly and then reported as one clear line, not looped on.

### The dedup read fails closed
*Read Radar Sheet* is the one node that is **not** allowed to continue on error. If it fails, the workflow stops. Carrying on with an empty read would make every job look new and append the whole set again as duplicates. Writing nothing is the safe failure.

### Three ways to fail, three signals
| What happens | How I find out |
|---|---|
| One source fails, the run finishes | The daily email lists the failed source, and the Error tab has the details |
| The run itself stops (e.g. the sheet read fails) | A separate **Error Workflow** emails "FAILED at <node>" with the error and an execution link |
| The run never starts (machine off, Docker down) | Nothing can report this from inside n8n, so the daily email goes out **every** run, even with 0 new jobs. No email by 9:15 means something is broken |

### Empty days still produce an email
If there are no new jobs, the merge has no output and n8n would normally stop the branch there. *Keep New Jobs* therefore always outputs an item, and a *Has Job* filter makes sure that empty item never reaches the sheet. The email counts only real jobs.

### No AI in v1
Filtering and the sponsorship signal are plain string rules. They're predictable, cheap and easy to test, and for this job that matters more than nuance.

## Files

| Path | What it is |
|---|---|
| `workflows/job-radar.json` | The main workflow |
| `workflows/job-radar-error-alert.json` | The Error Workflow (Error Trigger → alert email) |
| `scripts/scrub.jq` | Turns a raw n8n export into a publishable one |
| `scripts/scrub.sh` | Runs the scrub, then checks the result for leaks |

## Set it up

You need n8n (self-hosted or cloud), a Google Sheet, a Google Service Account credential, and an SMTP credential (for Gmail: `smtp.gmail.com`, port 465, SSL, with an app password).

1. **Create the sheet** with two tabs:
   - `Radar`: `dedup_key, source, company, job_id, title, location, remote, url, published_at, description, sponsorship_signal, first_seen`
   - `Error`: `failed_at, source, board, status, message, execution_id`

   Share the sheet with your service account's email address.
2. **Import both workflows** (`workflows/*.json`) into n8n.
3. **Attach credentials** where n8n flags them:
   - *Read Radar Sheet*, *Append to Radar*, *Append to Errors*: Google Service Account
   - *Send an Email* (main workflow) and *Send Failure Alert* (error workflow): SMTP
4. **Replace the placeholders:**
   - `YOUR_SHEET_ID` in the three Google Sheets nodes: pick your sheet from the list
   - `you@example.com` in both email nodes: your address, as sender and recipient (with Gmail SMTP the sender must be the account the app password belongs to)
5. **Re-link the Error Workflow:** open *Job Radar* → Settings → Error workflow → choose *Job Radar: Error Alert*. The link is stripped from the export because workflow IDs differ on every instance.
6. **Set the timezone** in the workflow settings. The Schedule Trigger fires at 09:00 in the workflow's timezone, or the instance default if none is set.
7. **Edit *Board List*** to the boards you care about, run it once with the Manual Trigger, then publish it.

## Publishing a changed workflow

Raw exports contain the sheet ID, email addresses, credential IDs and instance IDs, so they never go into this repo directly. Export to a folder **outside** the repo, either from the editor (⋯ → Download) or with the n8n CLI (`n8n export:workflow --id=<id> --output=<file>`), then:

```bash
scripts/scrub.sh ~/Downloads/Job_Radar.json workflows/job-radar.json
```

The script keeps only the fields an import needs (an allowlist, so sharing and owner details from a CLI export are dropped), replaces private values by their path (it contains none of the real values itself), matches nodes by type so a new Sheets or email node is covered automatically, and then runs two checks on the result:
- the **exact** private values, read from the raw export at run time
- anything that **looks** private: an email address or a Google Sheets link

It writes the clean file only if both checks find nothing. Otherwise it prints `LEAK` with line numbers and exits with an error.

## Limits

- Only boards on Ashby, Greenhouse or Lever, through their public posting APIs. No scraping.
- The filters are keyword rules; titles or locations phrased unusually can be missed.
- `sponsorship_signal` reads only the posting text. `maybe` is the most common answer, because most postings don't say.
- Lever has a separate EU host (`api.eu.lever.co`) that isn't wired in.

## License

MIT, see [LICENSE](LICENSE).
