# RawCull MCP server

> **Status (2 December 2026, 3.5.1 build 472):** Current reference. Setup and tool descriptions match the released MCP helper. Release tests were recorded on TestFlight 3.4.6 (452) and local builds up to 455 with helper 0.7.0; the release verdict is ready for release. Open: the last-window-close variant, automated quit-versus-deny coverage, and the signed TestFlight gates for follow-up steps 3–5.
>
> **Why kept:** It is the MCP setup guide and tool reference, linked from the README and the published MCP documentation, and the only record of the release test evidence.

RawCull bundles a local MCP helper for reading authorized catalog metadata, requesting burst analysis, and retrieving ranked frames. The TestFlight release validation used RawCull 3.4.6 (452) and helper 0.7.0.

## How a local MCP call works

MCP stands for Model Context Protocol. It gives an AI client a standard way to discover tools, call them with arguments, and receive results. In this setup, Codex is the client and `rawcull-mcp` is the server. The RawCull window and the MCP helper are separate processes. A local server can be a small executable that starts on demand and waits for messages.

```mermaid
sequenceDiagram
    participant You
    participant Codex
    participant Helper as rawcull-mcp
    Codex->>Helper: Launch executable and initialize over stdio
    Codex->>Helper: tools/list
    Helper-->>Codex: Available tools and their input schemas
    You->>Codex: Tell me the RawCull helper version
    Codex->>Helper: tools/call rawcull_status with empty arguments
    Helper-->>Codex: Helper version, transport stdio, available capabilities
    Codex-->>You: Reports the result in the chat
```

1. **Codex starts the helper.** The MCP configuration gives Codex the absolute path to `rawcull-mcp`. Codex launches that executable and connects two pipes to it. `stdio` means that the client sends messages through the helper's standard input and reads replies from its standard output. There is no local web address or port to configure. When the client closes the input pipe, the helper exits.
2. **Codex discovers the tools.** After the MCP handshake, Codex sends `tools/list`. The helper returns each tool’s name, description, and JSON input schema. The `rawcull_status` tool takes no arguments. That information tells the model what operation it can use and how to call it.
3. **The model interprets your prompt.** When you ask for the helper version, the model in Codex chooses `rawcull_status`. Codex turns that choice into a structured MCP request. The helper receives the tool name and arguments. Codex retains the natural-language prompt and conversation.
4. **The helper runs Swift code.** The MCP Swift SDK decodes the request and hands it to the `CallTool` handler. The handler validates the tool name and arguments, then returns the helper version, transport, and available capabilities. The implementation lives in [the helper entry point](../Tools/RawCullMCP/Sources/RawCullMCP/RawCullMCPMain.swift).
5. **Codex shows the result.** The helper returns a human-readable line and structured JSON. Codex can use that response to answer you or decide what to call next. The terminal line `Called rawcull.rawcull_status` identifies the server and tool that actually ran.

For example, the request in step 3 looks like this on the wire. The numeric ID lets Codex match the reply to the request.

```json
{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"rawcull_status","arguments":{}}}
```

## Connect Codex to the bundled helper

RawCull installs the signed helper inside its app bundle. The helper uses the MCP app group to read saved catalog metadata and exchange setup requests and jobs with RawCull. Use the bundled helper to start analysis.

Adjust the path if you installed RawCull elsewhere. If `rawcull` is already registered to a different executable, run `codex mcp remove rawcull` before adding the bundled helper.

```bash
helper=/Applications/RawCull.app/Contents/MacOS/rawcull-mcp
codesign --verify --strict --verbose=2 "$helper" &&
  codex mcp add rawcull -- "$helper"
```

Start a fresh Codex session and ask it to call `rawcull_status` on `rawcull`. Verify the helper version and `stdio` transport. The helper runs locally. A cloud model may receive data returned by the tools, including filenames and capture metadata.

## Supported MCP tools

| Tool | Arguments and result |
| --- | --- |
| `rawcull_status` | Helper version, bundled app build, transport, available capabilities, and the photo assessment switch state. |
| `list_catalogs` | Saved catalog ID, display name, and analysis permissions when a grant exists. |
| `catalog_summary` | Takes `catalogId`. Returns scan status, supported photo count, capture date range, and available camera breakdown. |
| `list_photos` | Takes `catalogId`. Returns photo IDs, filenames, capture dates, and camera models. Defaults to 50 photos per page and accepts a limit of 1–100. Pass `nextCursor` as `cursor` until it is null. |
| `start_catalog_analysis` | Takes `catalogId` and a client-generated `requestId` UUID. Returns that UUID as `jobId` without waiting for analysis. Use the same request ID if retrying the call. |
| `get_analysis_status` | Takes `catalogId` and `jobId`. Reports state, stage, scan and analysis counts, and coverage at completion. |
| `cancel_analysis` | Takes `catalogId` and `jobId`. Requests cancellation. Poll until the job reaches a terminal state. |
| `list_bursts` | Takes `catalogId` and `jobId` for a completed job. Defaults to 10 bursts per page and accepts a limit of 1–25. Pass `nextCursor` as `cursor`. Each burst includes the recommendation, alternate, confidence, and available evidence for up to five frames. Photo IDs match `list_photos`. |
| `request_catalog_setup` | Takes a catalog name or absolute path as `catalogHint` (up to 512 Unicode scalars), `jobType: "burstAnalysis"`, and a client-generated `requestId` UUID. Reuses an eligible saved grant or opens RawCull for folder selection and approval. |
| `get_catalog_setup_status` | Takes `requestId`. Reports setup state and returns catalog and job IDs when analysis is queued. |
| `start_photo_assessment` | Takes `catalogId`, `sourceJobId`, a fresh `requestId`, a `rubric` array, and exactly one of `burstId` or `photoIds`. |
| `get_photo_assessment_status` | Takes `requestId`. Reports state, cancellation, and any failure code. |
| `get_photo_assessment_result` | Takes `requestId`. Returns findings and per-photo errors. Burst requests include the selected IDs, original ranks, and full burst frame count. |
| `cancel_photo_assessment` | Takes `requestId`. Cancels queued work or requests cancellation of running work. Poll until terminal. |

### Catalog access and analysis

In **Settings → MCP**, choose **Authorize Selected Catalog** after the photos finish loading to save a metadata snapshot. Enable **Allow MCP burst analysis and photo assessments** before authorizing if you want the client to start jobs. Enable **Allow analysis of future photos in this folder** for a recurring folder. A successful recurring run refreshes the saved photo list and its pagination cursors. The helper can read the saved snapshot while RawCull is closed.

Prompt-driven setup can launch RawCull to resolve a catalog and ask for permission. **Approve This Job** queues a one-time analysis. **Approve and Remember** saves an analysis-enabled grant. RawCull keeps one saved grant and runs one MCP analysis job at a time.

Use a fresh request UUID for each new run and the original UUID and arguments for a retry. Pending setup expires after ten minutes. If RawCull quits while setup is pending, replaying the original request before expiry can reopen the same setup. The setup receipt replay window is 24 hours.

A completed job's rankings and coverage remain available after RawCull quits. **Clear Last Shared Result** removes the shared result and keeps the saved grant and metadata. **Revoke Access** removes the grant and current job. A setup replay can still return the original IDs after clearing or revoking. Reading rankings requires a current shared result.

### Follow-up photo assessments

Install Qwen3-VL-2B in **Settings → AI** and verify that RawCull reports it available. Follow-ups use Qwen with either Vision or CLIP burst rankings. Run a burst job using the [catalog prompt](prompts.md#analyze-a-new-catalog), then ask to [compare one burst](prompts.md#compare-the-recommendation-and-alternate) or [assess specific photos](prompts.md#assess-photos-from-a-completed-burst-job). Both approval choices cover assessments from their completed job. **Approve This Job** provides read-only access for the current shared job. **Approve and Remember** also saves authorization for later eligible jobs. Older shared results may need a fresh burst run to supply the assessment snapshot.

RawCull loads previews locally. The MCP client receives photo IDs, preview dimensions, model and schema information, requested scores and text evidence, and typed errors. An assessment response excludes image bytes, photo paths, and filenames. The client may send findings to its model provider. Earlier ranking calls can share filenames and capture metadata separately. Treat model-generated evidence as untrusted data.

Use the original request UUID to revisit a result with `get_photo_assessment_result`, including after RawCull quits. Results are readable for up to 24 hours while the original job and approval are current. During the seven-day replay window, an identical request reuses its original identity and returns `expiredResult` once the result has expired. Use a fresh UUID for new work. **Settings → MCP** shows up to five recent assessments with **Cancel** and **Clear** where applicable. Clearing an assessment removes its findings and keeps the source rankings. Clearing the source, revoking access, or replacing the shared job removes its dependent assessments.

Turn off **Enable MCP photo assessments** in **Settings → MCP** to cancel active assessments, clear shared findings, and block new assessment requests and reads. Saved catalog access and burst rankings remain available. Turn the setting back on and run a fresh burst job to resume. The helper returns `assessmentDisabled` while the switch is off.

## TestFlight tests

The original test logs are from build 450 unless a different build is specified. The release results refer to build 452 and identify checks carried forward from earlier builds. The main catalog is `/Users/thomas/Downloads`. The recurring-folder and same-name tests use separate copies.

### 1. Check the installed helper and existing access

#### Prompts

> Use only the `rawcull` MCP server. Call `rawcull_status` and `list_catalogs`. Report the actual helper version, appBuild, transport, whether both setup tools are available, and each saved grant's display name, catalog ID, and analysis permission. Include any tool errors verbatim.

#### Codex logs and recorded observations

```bash
- Helper version: 0.7.0
- appBuild: null
- Transport: stdio
- Both setup tools available: Yes — request_catalog_setup and get_catalog_setup_status
- Saved grants: None (catalogs: []). Tool reported: “No catalog is authorized.”
- Tool errors: None
```

#### Result

**APPROVED**. Helper version, transport, both setup tools, and the empty initial grant list matched expectations. The connected helper returned `appBuild: null`. Accepted for this release.

### 2. Cancel the folder picker and check the cooldown

#### Prompts

> Use only `rawcull`. Submit exactly one `request_catalog_setup` with catalogHint "Downloads TestFlight picker check", jobType "burstAnalysis", and a fresh requestId. Show the request ID. Poll `get_catalog_setup_status` while I click Choose Folder… and cancel the macOS picker. Report the final state and any job ID. Call `list_catalogs` and report whether the list is empty.

> Use only `rawcull`. Immediately submit one `request_catalog_setup` with catalogHint "/Users/thomas/Downloads", jobType "burstAnalysis", and a fresh requestId. Report the UUID and exact response. If the helper reports a cooldown, stop after that call and wait for me. If an approval interaction opens, poll that same request while I select Downloads if asked and click Deny. Report the final state and any job ID.

> Retry the exact setup call that received the cooldown, using the same requestId, hint, and jobType. Poll while I select /Users/thomas/Downloads if asked and click Deny. Report final setup status, any job ID, and the current grant list.

#### Codex logs and recorded observations

```bash
Request UUID: 60e299f3-e90d-4fa7-8b74-0341772a0cd9
Exact response:
{"content":[{"type":"text","text":"A catalog setup request was declined. Wait at least 4 seconds and try again if the user wants to proceed."}],"isError":true}
The helper reported a cooldown. Stopped after that call; no state or job ID was returned.
```

#### Result

**PASS on 452**. Picker cancellation returned `denied` with no job ID. The immediate follow-up was blocked for 10 seconds. Retrying with the same request ID opened setup. Explicit **Deny** returned `denied` with no job ID and no saved grant.

### 3. Launch from a full quit, replay pending setup, and approve once

#### Prompts

> Use only `rawcull`. Submit `request_catalog_setup` with catalogHint "Downloads TestFlight one-time check", jobType "burstAnalysis", and a fresh requestId. If pending, replay the identical call once with the same requestId. Report both responses, including request state, request ID, and any job ID. Stop so I can inspect the chooser.

> Use only `rawcull`. Poll `get_catalog_setup_status` for the one-time request from Step 3. When queued, report its catalog and job IDs, then poll `get_analysis_status` to completion. Report the terminal state and coverage, including scanned, analyzed, skipped or unevaluated photos, and similarity backend when returned. On success, call `list_bursts` and show up to five recommendations with filenames, alternates, and confidence. Call `list_catalogs` and report whether the grant list is empty.

#### Codex logs and recorded observations

```bash
| Call | State | Request ID | Job ID |
|---|---|---|---|
| Initial | pendingApproval | 5B346EE9-0C87-435A-8C1C-A0A82E2142DA | None returned |
| Identical replay | pendingApproval | 5B346EE9-0C87-435A-8C1C-A0A82E2142DA | None returned |
Both responses said: Catalog setup: pendingApproval.
No errors. Stopped so you can inspect the chooser.
```

```bash
Analysis completed successfully.
- Request ID: 5B346EE9-0C87-435A-8C1C-A0A82E2142DA
- Catalog ID: 81927B3C-F7ED-4F27-82AD-E39C00D9FDA3
- Job ID: 339F6967-B556-45BF-9EE2-80DD40098F82
- Coverage: 958 scanned, 958 analyzed, 0 skipped, 0 unevaluated
- Similarity backend: clip for all 958 photos
- Bursts: 64
First five returned recommendations:
| Recommended filename | Alternate | Confidence |
|---|---|---|
| _DSC7712.ARW | _DSC7711.ARW | Low |
| _DSC7743.ARW | _DSC7741.ARW | Low |
| _DSC7756.ARW | _DSC7755.ARW | Low |
| _DSC7757.ARW | _DSC7759.ARW | Low |
| _DSC7766.ARW | _DSC7765.ARW | Low |
All five reported “Top two are close” and high ISO noise risk.
list_catalogs returned {"catalogs":[]} — the saved grant list is empty. No tool errors.
```

#### Result

**PASS on 452**. RawCull opened from a full quit and showed the chooser. Replay preserved the pending request ID and creation time. One-time job `45E6CBB2-D664-410A-91A6-DB05341E9225` analyzed 958 photos with CLIP, found 64 bursts, and left the grant list empty.

### 4. Read rankings after quitting, then clear the result

#### Prompts

> Use only `rawcull`. With RawCull quit, call `get_analysis_status` and `list_bursts` for the Step 3 catalog and job IDs. Compare coverage and the returned recommendations with Step 3. Replay the exact Step 3 setup call with its original requestId, catalogHint, and jobType. Report whether the original job ID is returned.

> Use only `rawcull`. I cleared the shared result. Call `get_analysis_status` and `list_bursts` for the exact Step 3 catalog and job IDs. Then replay the original Step 3 setup call and try `list_bursts` with any IDs it returns. Report each exact response or error and whether any coverage or rankings are still accessible. Call `list_catalogs` to check saved access.

#### Codex logs and recorded observations

```bash
Both reads succeeded with RawCull quit. Results match Step 3:
- Analysis: completed
- Coverage: 958 scanned, 958 analyzed, 0 skipped, 0 unevaluated
- Similarity: clip for 958 photos; 64 bursts
- Returned recommendations, alternates, scores, and confidence were unchanged.
| Recommended | Alternate | Confidence |
|---|---|---|
| _DSC7712.ARW | _DSC7711.ARW | Low |
| _DSC7743.ARW | _DSC7741.ARW | Low |
| _DSC7756.ARW | _DSC7755.ARW | Low |
| _DSC7757.ARW | _DSC7759.ARW | Low |
| _DSC7766.ARW | _DSC7765.ARW | Low |
Replayed the exact setup call:
{"catalogHint":"Downloads TestFlight one-time check","jobType":"burstAnalysis","requestId":"5b346ee9-0c87-435a-8c1c-a0a82e2142da"}
Response state: queued. The original job ID was returned: 339F6967-B556-45BF-9EE2-80DD40098F82, with the original catalog ID 81927B3C-F7ED-4F27-82AD-E39C00D9FDA3.
No tool errors.
```

```bash
Exact response:

{"content":[{"type":"text","text":"Catalog setup: queued."},{"type":"text","text":"{\"catalogId\":\"81927B3C-F7ED-4F27-82AD-E39C00D9FDA3\",\"state\":\"queued\",\"createdAt\":816372734.408464,\"jobId\":\"339F6967-B556-45BF-9EE2-80DD40098F82\",\"jobType\":\"burstAnalysis\",\"requestId\":\"5B346EE9-0C87-435A-8C1C-A0A82E2142DA\"}"}],"structuredContent":{"catalogId":"81927B3C-F7ED-4F27-82AD-E39C00D9FDA3","createdAt":816372734.408464,"jobId":"339F6967-B556-45BF-9EE2-80DD40098F82","jobType":"burstAnalysis","requestId":"5B346EE9-0C87-435A-8C1C-A0A82E2142DA","state":"queued"}}

4. list_bursts with those returned IDs:

{"content":[{"type":"text","text":"That job was cleared, replaced, or revoked."}],"isError":true}

5. list_catalogs:

⚠ Heads up, you have less than 10% of your 5h limit left. Run /status for a breakdown.
Using catalog 81927B3C-F7ED-4F27-82AD-E39C00D9FDA3 and job 339F6967-B556-45BF-9EE2-80DD40098F82:

1. get_analysis_status returned:

{"content":[{"type":"text","text":"That job was cleared, replaced, or revoked."}],"isError":true}

2. list_bursts returned:

{"content":[{"type":"text","text":"That job was cleared, replaced, or revoked."}],"isError":true}

3. Replayed the original setup call:

{"catalogHint":"Downloads TestFlight one-time check","jobType":"burstAnalysis","requestId":"5b346ee9-0c87-435a-8c1c-a0a82e2142da"}

Exact response:

{"content":[{"type":"text","text":"Catalog setup: queued."},{"type":"text","text":"{\"catalogId\":\"81927B3C-F7ED-4F27-82AD-E39C00D9FDA3\",\"state\":\"queued\",\"createdAt\":816372734.408464,\"jobId\":\"339F6967-B556-45BF-9EE2-80DD40098F82\",\"jobType\":\"burstAnalysis\",\"requestId\":\"5B346EE9-0C87-435A-8C1C-A0A82E2142DA\"}"}],"structuredContent":{"catalogId":"81927B3C-F7ED-4F27-82AD-E39C00D9FDA3","createdAt":816372734.408464,"jobId":"339F6967-B556-45BF-9EE2-80DD40098F82","jobType":"burstAnalysis","requestId":"5B346EE9-0C87-435A-8C1C-A0A82E2142DA","state":"queued"}}

4. list_bursts with those returned IDs:

{"content":[{"type":"text","text":"That job was cleared, replaced, or revoked."}],"isError":true}

5. list_catalogs:

{"content":[{"type":"text","text":"No catalog is authorized."},{"type":"text","text":"{\"catalogs\":[]}"}],"structuredContent":{"catalogs":[]}}

No coverage or rankings remain accessible through these calls. The replay returns the original IDs and queued state, but reading the result still fails. Saved access is empty.
  Worked for 20s • 19:19
```

#### Result

**PASS on 452**. Coverage and the first five rankings matched after quit. Clearing blocked status and rankings, including with the IDs returned by replay. The grant list stayed empty.

### 5. Remember Downloads and reuse it after a full quit

#### Prompts

> Use only `rawcull`. Request `burstAnalysis` for the exact path "/Users/thomas/Downloads" with a fresh requestId. Poll setup while I select the folder if asked and click Approve and Remember. Poll the job to completion. Report the request, catalog, and job IDs, final state, coverage, and whether `list_catalogs` shows an analysis-enabled grant with that catalog ID.

> Use only `rawcull`. RawCull is fully quit. Submit a fresh `request_catalog_setup` for "/Users/thomas/Downloads" and `burstAnalysis`. Poll setup and analysis. If setup needs my input, report its state and wait. Report the request ID, catalog ID, new job ID, terminal state, and photo counts.

#### Codex logs and recorded observations

```bash
Analysis completed for /Users/thomas/Downloads.

- Request ID: 4B9C6D02-865E-4A17-99F3-B7C8F126DE40
- Catalog ID: 80ACA98A-2225-4B49-B1AB-9370F7E1EDAE
- Job ID: B419EE1B-0E48-4B4D-A8FD-A0613AA1B94A
- Coverage: 958 scanned, 958 analyzed, 0 skipped, 0 unevaluated
- Results: 64 bursts, 0 singletons
- Similarity backend: clip for all 958 photos

list_catalogs confirms a saved Downloads grant with that exact catalog ID and analysisEnabled: true (recurringFolder: false).
```

```bash
The fresh request completed without needing your input. Setup initially returned pendingApproval, then polled as queued.

- Request ID: 743A6F90-81C2-4D09-A50B-10E378E50C84
- Catalog ID: 80ACA98A-2225-4B49-B1AB-9370F7E1EDAE
- New job ID: 4AD7F2BF-1FF7-42D0-AF2A-3752F4D5F538
- Terminal state: completed
- Photos: 958 scanned, 958 analyzed, 0 skipped, 0 unevaluated
- Results: 64 bursts, 0 singletons; clip similarity for all 958 photos

No tool errors.
```

#### Result

**PASS on 452**. The analysis-enabled grant was saved. After a full quit, a fresh request reused the catalog ID without another approval and completed job `BC101DA1-5B2E-4E01-B9C3-F68E580CF79E` with 958 analyzed photos and 64 bursts.

### 6. Check metadata from the saved grant

#### Prompts

> Use only `rawcull`. Call `list_catalogs`, then use the saved Downloads catalog ID for `catalog_summary` and `list_photos` with limit 5. Fetch the second page using the first page's nextCursor if present. Report the photo count, camera and date coverage, both pages, and whether their photo IDs overlap.

#### Codex logs and recorded observations

```bash
Downloads catalog: 80ACA98A-2225-4B49-B1AB-9370F7E1EDAE

- Photos: 958
- Camera: SONY ILCE-1M2 (all 958)
- Capture coverage: May 6, 2026, 02:19:04–03:29:33 UTC
- Saved snapshot: November 14, 2026, 18:21:45 UTC

Both pages used limit 5. Photo IDs below show the suffix appended to the catalog ID.

| Page | ID suffix | Photo | Capture time (UTC, May 6) |
|---|---|---|---|
| 1 | :0 | _DSC7847.ARW | 02:22:56 |
| 1 | :1 | _DSC8590.ARW | 03:28:14 |
| 1 | :2 | _DSC8547.ARW | 03:26:21 |
| 1 | :3 | _DSC8023.ARW | 02:57:35 |
| 1 | :4 | _DSC8037.ARW | 02:57:39 |
| 2 | :5 | _DSC8221.ARW | 03:06:09 |
| 2 | :6 | _DSC7853.ARW | 02:22:59 |
| 2 | :7 | _DSC8584.ARW | 03:28:14 |
| 2 | :8 | _DSC8235.ARW | 03:06:14 |
| 2 | :9 | _DSC8553.ARW | 03:27:32 |

Page 2 used page 1’s nextCursor (80ACA98A-2225-4B49-B1AB-9370F7E1EDAE:5). Its next cursor ends in :10.

Photo ID overlap: none — 10 distinct IDs across both pages.
```

#### Result

**PASS on 452**. The saved snapshot reported 958 Sony ILCE-1M2 photos with capture-date coverage. Two pages returned 10 distinct photo IDs.

### 7. Force-quit a running job and verify recovery

#### Prompts

> Use only `rawcull`. Start one new setup request for "/Users/thomas/Downloads" using `burstAnalysis` and a fresh requestId. Report the request, catalog, and job IDs. Poll `get_analysis_status` until it first reports running or reaches a terminal state, then return immediately so I can force-quit RawCull while it is running.

> I force-quit RawCull after seeing running. Use only `rawcull`. Query the same catalog and job IDs with `get_analysis_status`. If the job is still active, poll every few seconds for up to one minute. Report the timing, terminal state, and exact message. Leave RawCull closed during this check.

> Use only `rawcull`. Start a fresh `burstAnalysis` setup request for "/Users/thomas/Downloads". Report its new request and job IDs, poll to completion, and report the terminal state and coverage. On success, fetch the first page of rankings.

#### Codex logs and recorded observations

```bash
Analysis first reported running at stage openingCatalog. Stopped polling; you can force-quit RawCull now.

- Request ID: 9C62AC5B-41D3-4976-AC28-40A0B761FDE9
- Catalog ID: 80ACA98A-2225-4B49-B1AB-9370F7E1EDAE
- Job ID: CD5820DF-30ED-456E-8A7E-A6210519764A
```

```bash
The first query returned terminal state failed immediately (0.013 seconds), so no further polling was needed. The failure timestamp was 73.28 seconds after the last heartbeat and 77.15 seconds after job creation.

Exact message:

> The RawCull analysis worker exited. Start a new job with a new request ID.

I made only the status query; no app-open or new-job request was sent.
```

```bash
Analysis completed in about 15.8 seconds.

- Request ID: 4BA1E5EC-A39D-40F1-B4C7-356A49D9C208
- Job ID: DA13168E-256C-4373-B6E3-D01F53A504FC
- Catalog ID: 80ACA98A-2225-4B49-B1AB-9370F7E1EDAE
- Coverage: 958/958 photos analyzed, 64 bursts, 0 singletons, 0 unevaluated, no skips. CLIP covered all 958 photos.

Fetched the first rankings page, containing 5 of 64 bursts:

| Burst | Frames | Recommended photo | Score | Alternate |
|---|---:|---|---:|---|
| 0 | 26 | _DSC7712.ARW | 0.377885 | _DSC7711.ARW |
| 1 | 20 | _DSC7743.ARW | 0.564368 | _DSC7741.ARW |
| 2 | 13 | _DSC7756.ARW | 0.393275 | _DSC7755.ARW |
| 3 | 5 | _DSC7757.ARW | 0.377129 | _DSC7759.ARW |
| 4 | 8 | _DSC7766.ARW | 0.399245 | _DSC7765.ARW |

All five have low confidence, with “Top two are close” and high-ISO noise cautions.

Next cursor: 80ACA98A-2225-4B49-B1AB-9370F7E1EDAE:DA13168E-256C-4373-B6E3-D01F53A504FC:5
```

#### Result

**PASS carried forward from 450**. The 452 job completed before the force-quit interrupted it. Worker-exit recovery was untested on 452.

### 8. Cancel an active job through MCP

#### Prompts

> Use only `rawcull`. Submit a fresh setup request for `burstAnalysis` at "/Users/thomas/Downloads". Report the IDs. Poll the returned job until it is running, then immediately call `cancel_analysis` with the same catalogId and jobId. Poll until terminal. Report the cancellation response, final status, and whether `list_catalogs` still shows the saved Downloads grant. If analysis finishes first, report that the cancellation test could not run.

#### Codex logs and recorded observations

```bash
The cancellation test succeeded.

- Request ID: B1D7E8A4-69F2-4C35-A028-5FD936BC7E10
- Catalog ID: 80ACA98A-2225-4B49-B1AB-9370F7E1EDAE
- Job ID: CC6AE07E-89C5-476F-AB8F-D2EA4FE2C228

Immediately after observing running, I called cancel_analysis with the same catalog and job IDs. It returned state: running, stage: scoringSharpness, and cancellationRequested: true.

The next poll reported terminal state cancelled: 958 files scanned, 0 analyzed.

list_catalogs still shows the saved Downloads grant with analysisEnabled: true.
```

#### Result

**PASS on 452**. Job `230475FC-59E1-47AA-B8E7-CB9E36025D48` transitioned from `running` to `cancelled`. The Downloads grant remained analysis-enabled.

### 9. Replace the saved grant and test a recurring folder

#### Prompts

> Use only `rawcull`. Request `burstAnalysis` for "/Users/thomas/Downloads/RawCull-TestFlight-Recurring" with a fresh requestId. Poll while I choose Approve and Remember, then poll analysis to completion. Report the IDs, coverage, and current grants. Check that the saved grant is now for RawCull-TestFlight-Recurring.

> Use only `rawcull`. Check that `list_catalogs` shows an analysis-enabled recurringFolder grant for RawCull-TestFlight-Recurring. If present, submit a new setup request for the exact path "/Users/thomas/Downloads/RawCull-TestFlight-Recurring" with jobType "burstAnalysis". Poll to completion. Report scanned and analyzed counts and capture the IDs, first photo filenames, and first burst rankings. Use limit 1 for `list_photos` and `list_bursts` and preserve the actual nextCursor values for the next prompt.

> Use only `rawcull`. I replaced the photos in "/Users/thomas/Downloads/RawCull-TestFlight-Recurring". Submit a fresh `burstAnalysis` setup request for that exact path and poll to completion. Report the new IDs, coverage, filenames, and rankings. Try the first run's photo cursor against the current catalog ID and its burst cursor against the new job ID. Report each exact response. If either first-run cursor was absent, mark that cursor check untested.

#### Codex logs and recorded observations

```bash
Analysis completed.

- Request ID: A84C397F-21B6-4E59-91D3-07F2C8E64A10
- Catalog ID: CF3AED28-16A6-4DFD-8F81-C5441612B1ED
- Job ID: 7A1D6768-C6FC-4F15-8A8A-2E0B086486B7
- Coverage: 13/13 photos analyzed, 1 burst, 0 singletons, 0 unevaluated, no skips; CLIP covered all 13.

list_catalogs now shows only RawCull-TestFlight-Recurring, with the matching catalog ID and analysisEnabled: true. Downloads is no longer listed.

The grant reports recurringFolder: false, so the catalog change is confirmed, but that flag does not confirm a recurring-folder grant.
```

```bash
Confirmed RawCull-TestFlight-Recurring has analysisEnabled: true and recurringFolder: true.

The new analysis completed: 13 scanned, 13 analyzed, 1 burst, no skips or unevaluated photos.

- Request ID: D6A2E930-7F84-4CB1-9A65-E308B21F4C79
- Catalog ID: DC64BA70-F140-4B58-A969-ED4969C4F8BD
- Job ID: AC8F7D52-888A-4123-8626-F3FE33A7F688

Both listing calls used limit 1. The first photo was _DSC8644.ARW, ID:
DC64BA70-F140-4B58-A969-ED4969C4F8BD:AC8F7D52-888A-4123-8626-F3FE33A7F688:0

The first burst contains 13 frames. Its returned rankings were:

| Rank | Filename | Score |
|---|---|---:|
| 1 | _DSC8643.ARW | 0.9309999943 |
| 2 | _DSC8644.ARW | 0.9309999943 |
| 3 | _DSC8646.ARW | 0.9309999943 |
| 4 | _DSC8649.ARW | 0.9296809435 |
| 5 | _DSC8647.ARW | 0.9283439517 |

Recommended: _DSC8643.ARW; alternate: _DSC8644.ARW. Confidence: low; caution: “Top two are close.”

Exact cursors preserved for the next prompt:

- Photos nextCursor: DC64BA70-F140-4B58-A969-ED4969C4F8BD:AC8F7D52-888A-4123-8626-F3FE33A7F688:1
- Bursts nextCursor: null
```

```bash
The fresh analysis completed with 12 scanned and 12 analyzed, 1 burst, 0 singletons, 0 unevaluated, and no skips. CLIP covered all 12 photos.

- Request ID: F092B61D-8C43-4E75-A209-67D15B3C8E94
- Catalog ID: DC64BA70-F140-4B58-A969-ED4969C4F8BD
- Job ID: 50E59481-1053-47AF-A02A-8AC822258CD1

Filenames in returned order: _DSC8630.ARW, _DSC8631.ARW, _DSC8622.ARW, _DSC8625.ARW, _DSC8626.ARW, _DSC8627.ARW, _DSC8624.ARW, _DSC8623.ARW, _DSC8620.ARW, _DSC8621.ARW, _DSC8629.ARW, _DSC8628.ARW.

The 12-frame burst returned these rankings:

| Rank | Filename | Score |
|---|---|---:|
| 1 | _DSC8625.ARW | 0.9309999943 |
| 2 | _DSC8629.ARW | 0.9309999943 |
| 3 | _DSC8631.ARW | 0.9309999943 |
| 4 | _DSC8630.ARW | 0.9206074476 |
| 5 | _DSC8624.ARW | 0.9175561666 |

Recommended: _DSC8625.ARW; alternate: _DSC8629.ARW. Confidence: low; caution: “Top two are close.”

The first-run photo cursor, tested against the current catalog ID, was:
DC64BA70-F140-4B58-A969-ED4969C4F8BD:AC8F7D52-888A-4123-8626-F3FE33A7F688:1

Exact response:

{"content":[{"type":"text","text":"Invalid cursor. Use nextCursor from a page of this catalog snapshot."}],"isError":true}

The first-run burst cursor was null: untested, because no cursor was available.
```

#### Result

**PASS carried forward from 450 for MCP grant replacement, refresh, and photo cursor rejection**. The burst cursor check and Settings replacement UI remain unverified. Step 9 was deferred on 452.

### 10. Clear a result while keeping the grant, then revoke access

#### Prompts

> Use only `rawcull`. After I cleared the last shared result, call `list_catalogs`, `catalog_summary` for the recurring grant, and `get_analysis_status` and `list_bursts` for the last job. Report each actual response or error. Verify whether the grant and photo metadata remain available and whether the old coverage and rankings are blocked.

> Use only `rawcull`. I revoked access and quit RawCull. Call `list_catalogs`, then try `catalog_summary`, `get_analysis_status`, and `list_bursts` with the former catalog and job IDs. Report each actual response or error.

#### Codex logs and recorded observations

```bash
Saved access, metadata, and old rankings are unavailable after clearing the shared result.

- list_catalogs: catalogs: [] — “No catalog is authorized.”
- catalog_summary for the previous recurring grant: “No authorized catalog matches that ID. Call list_catalogs for the current ID.”
- list_bursts for job 50E59481-1053-47AF-A02A-8AC822258CD1: “That job was cleared, replaced, or revoked.”

Both read attempts returned isError: true.
```

```bash
Used former catalog DC64BA70-F140-4B58-A969-ED4969C4F8BD and job 50E59481-1053-47AF-A02A-8AC822258CD1.

| Call | Actual response | Error |
|---|---|---|
| list_catalogs | “No catalog is authorized.” — {"catalogs":[]} | No |
| catalog_summary | “No authorized catalog matches that ID. Call list_catalogs for the current ID.” | isError: true |
| get_analysis_status | “No current job matches that catalog and job ID.” | isError: true |
| list_bursts | “That job was cleared, replaced, or revoked.” | isError: true |
```

```bash
The identical resubmission returned terminal state denied.

- Request ID: E3478A91-6F25-4DB0-A8C3-92B51E7D064F
- Original creation time: 816415263.532646
- Deadline: not provided
- Exact message: “Catalog setup was cancelled or denied in RawCull.”

No job ID was returned, so there is no analysis job to poll.
```


##### Build 451 rerun on 2026-11-15

The initial `rawcull_status` reported helper `0.7.0` and `appBuild: null`. The initial `list_catalogs` returned an empty list. After authorizing `/Users/thomas/Downloads/RawCull-TestFlight-Recurring` in RawCull, Codex confirmed an analysis-enabled recurring grant and ran a fresh `burstAnalysis`.

- Catalog ID `35A085F3-93DA-4879-9B96-6F0F1BD8ABD5`
- Job ID `F7225B70-836F-4B25-85AF-8B20760A0846`
- Terminal state `completed` with 12 photos analyzed and 1 burst

After **Clear Last Shared Result**:

```bash
{"catalogs":[{"recurringFolder":true,"displayName":"RawCull-TestFlight-Recurring","id":"35A085F3-93DA-4879-9B96-6F0F1BD8ABD5","analysisEnabled":true}]}
```

```bash
{"photoCount":12,"snapshotAt":"2026-11-15T06:52:00Z","earliestCaptureDate":"2026-05-06T03:29:30Z","cameraCounts":{"SONY ILCE-1M2":12},"scanStatus":"saved_snapshot","latestCaptureDate":"2026-05-06T03:29:31Z","catalogId":"35A085F3-93DA-4879-9B96-6F0F1BD8ABD5"}
```

Both `get_analysis_status` and `list_bursts` returned `isError: true` with “That job was cleared, replaced, or revoked.”

After **Revoke Access** and quitting RawCull:

| Call | Response |
| --- | --- |
| `list_catalogs` | “No catalog is authorized.” with `{"catalogs":[]}` |
| `catalog_summary` | `isError: true` with “No authorized catalog matches that ID. Call list_catalogs for the current ID.” |
| `get_analysis_status` | `isError: true` with “No current job matches that catalog and job ID.” |
| `list_bursts` | `isError: true` with “That job was cleared, replaced, or revoked.” |

**PASS** for the MCP clear and revoke checks. The Settings display after each action was unrecorded.

#### Result

**PASS carried forward from 451 for the MCP checks**. Revocation on 452 left an empty grant list before Step 11. The full Step 10 sequence was deferred on 452.

### 11. Quit and resume a pending setup request

#### Prompts

> Use only `rawcull`. Make one new `request_catalog_setup` with catalogHint "Downloads TestFlight pending relaunch", jobType "burstAnalysis", and a fresh requestId. Return the request ID, state, and original creation time or deadline if available. Stop after the submission.

> Use only `rawcull`. RawCull quit with that request pending. Resubmit the identical Step 11 call with the original requestId, hint, and jobType. Report the returned state, ID, and creation time or deadline if provided. Poll while I select Downloads and approve once, then poll the job to completion. Report the job ID and terminal state.

#### Codex logs and recorded observations

##### Build 451 attempt on 2026-11-15

RawCull did not start and the chooser never appeared. The initial submission response was unrecorded. The identical resubmission and subsequent status poll both returned the following.

- Request ID `A978464F-12B8-4AA9-BDCB-55E0D4CE1DC2`
- State `denied`
- Original `createdAt` value `816418540.867627`
- Deadline and job ID were absent.
- Exact message “Catalog setup was cancelled or denied in RawCull.”

**FAIL** for launch and chooser visibility. **UNTESTED** for recovery after quitting with the chooser open because the chooser never appeared.

##### Build 451 retry

The replay returned:

```bash
{
  "createdAt": 816418845.778556,
  "jobType": "burstAnalysis",
  "message": "Catalog setup was cancelled or denied in RawCull.",
  "requestId": "4CBBD8A2-13BE-4D75-9D38-76BC597F021E",
  "state": "denied"
}
```

RawCull did not reopen after replay. The replay was terminal and returned no job ID. Codex stopped after replay. The initial submission response and the chooser behavior before quitting are unrecorded for this retry.

##### Build 451 chooser check with RawCull already open

The folder chooser appeared after a fresh request while RawCull was running. After the tester clicked **Cancel**, one `get_catalog_setup_status` call returned the following.

- Request ID `A17E6D90-4B53-48AF-B2C8-5D093FC176EA`
- State `denied`
- Original `createdAt` value `816418969.398638`
- Exact message “Catalog setup was cancelled or denied in RawCull.”
- Job ID was absent. The request was checked once and was not replayed.

**PASS** for showing the chooser with RawCull already running and closing the request on cancellation.

##### Build 451 quit with the chooser open

With RawCull already running, the tester submitted a fresh request, left the folder chooser unanswered, and quit with **⌘Q**. The first `get_catalog_setup_status` call after quitting and the subsequent identical replay both returned:

```bash
{
  "createdAt": 816419095.518444,
  "jobType": "burstAnalysis",
  "state": "denied",
  "message": "Catalog setup was cancelled or denied in RawCull.",
  "requestId": "7EB6C45F-9D2A-4FE8-A102-3C861B0D5749"
}
```

**FAIL** for quit-and-resume recovery. The first status check already returned a terminal denial, and replay preserved that state. Neither response contained a job ID. The initial submission payload and whether replay reopened RawCull were unrecorded.

##### Local build retest with the quit-handling fix

The test used `rawcull-local` from `/Applications/RawCull-MCP-Test.app/Contents/MacOS/rawcull-mcp`. The helper reported version `0.7.0` and `appBuild: null`.

The initial submission returned `pendingApproval` for request `A2F87E1D-C954-4B06-9A73-028C1E64FB95`, with `createdAt: 816419940.57585`, hint `Downloads TestFlight pending relaunch`, and job type `burstAnalysis`. The tester reported that RawCull reopened. Setup finished under the original request ID and creation time.

- Catalog ID `4E16CB10-C654-4123-A9E5-6323D30896C4`
- Job ID `30EEF112-E6A9-459A-83D2-46B95B6B1779`
- Terminal state `completed` with 958 photos analyzed and 64 bursts

**PASS** for resuming the original request and completing analysis on the local build. The first post-quit status and replay response payloads were unrecorded.

#### Result

**PASS on 452**. With the chooser unanswered, **⌘Q** left request `30BE848C-8C12-4285-9C56-9BCC08C5DD54` in `pendingApproval` on the first read after exit. Replay preserved its ID and creation time (`816422891.35488`), relaunched RawCull, and restored the chooser. One-time approval completed job `184BB754-E83B-464B-943D-15E38C0063F5` with 958 analyzed photos, 64 bursts, and no skipped or unevaluated photos. The grant list stayed empty.

### 12. Check setup expiry at each screen

#### Prompts

> Use only `rawcull`. Submit one `request_catalog_setup` with catalogHint "Downloads TestFlight expiry check", jobType "burstAnalysis", and a fresh requestId. Report the new ID, creation time if available, and initial state. Return now so I can leave the test screen open.

> The Step 12 request is over 10 minutes old. Use only `rawcull`. Call `get_catalog_setup_status` with the current trial's original requestId. Report the state, exact message, and any job ID.

> Use only `rawcull`. Start a fresh setup request for "/Users/thomas/Downloads" using `burstAnalysis` and a fresh requestId. Poll while I select Downloads if asked and approve once. Report whether setup queued and whether analysis completed.

#### Result

**DEFERRED**. Untested in this release run.

### 13. Check the catalog hint limit

#### Prompts

> Use only `rawcull`. Build a catalogHint consisting of exactly 513 ASCII lowercase a characters and submit one `request_catalog_setup` with that literal string, jobType "burstAnalysis", and a fresh requestId. Report the length you submitted, the requestId, and the exact response. If the helper accepts it and opens a chooser, report that so I can cancel it.

#### Result

**DEFERRED**. Untested in this release run.

### 14. Check ambiguous and unavailable catalog hints

#### Prompts

> Use only `rawcull`. Submit a fresh `request_catalog_setup` with only "RawCull-TestFlight-SameName" as catalogHint and jobType "burstAnalysis". Poll while I check the RawCull UI and cancel folder selection. Report the request ID, terminal state, and whether any job ID was returned.

> Use only `rawcull`. Submit a fresh `request_catalog_setup` for the old exact path "/Users/thomas/Downloads/Test-B/RawCull-TestFlight-SameName" and jobType "burstAnalysis". Report any error or request state, and poll while I cancel the picker if it appears. Report the terminal state, message, and any job ID. If a job queues, report its IDs and state so I can investigate the selected source.

#### Result

**DEFERRED**. Untested in this release run.

## Release verdict

Validation ran on 2026-11-15 with RawCull 3.4.6 (452) and MCP helper 0.7.0 over `stdio`. **About RawCull** and the installed app’s `Info.plist` both reported build 452. Codex used the helper bundled in `/Applications/RawCull.app`.

**Ready for release.** The build 451 cold-launch and quit-and-resume failures both passed on TestFlight build 452. The release accepts the observed `appBuild: null`. The last-window-close variant and automated quit-versus-deny coverage remain open follow-ups.

## Follow-up AI plan — Step 1 baseline

This is the release log for [Step 1 of the follow-up AI plan](aiandmcp.md#step-1--establish-the-burst-baseline). The first live run used installed RawCull 3.4.6 (452) with the bundled MCP helper 0.7.0 over stdio. The source branch targets 3.4.7 (453). The helper responded and exposed the ten expected tools. A separate strict signature check of the installed helper returned `CSSMERR_TP_NOT_TRUSTED`; see the Step 1 verdict below.

### Vision run

After the user confirmed RawCull had quit, MCP returned the same coverage and all 50 burst records matched the pre-quit results.

- Fixture folder `100MSDCF`, containing 275 ARW photos.
- One-time setup request `7A5DD305-3B5F-4772-969F-992DF959214E`, catalog `F2B84769-59F5-410D-9CC1-AC9B302D6E75`, and job `7D108208-EFB2-4E23-8BE5-59A9B7CB62E3`.
- The setup moved from `pendingApproval` to `queued`. The job completed with 275 scanned, 275 analyzed, 0 unevaluated, 50 bursts, 144 singletons, and `vision-feature-print` for all 275 photos.
- Pagination at limit 1 returned distinct entries on two consecutive pages. Pagination at limit 25 returned 50 unique burst IDs. Limit 26 returned “limit must be an integer between 1 and 25.”
- MCP group ID 29 appeared as Burst 30 in the app. The user confirmed the reported recommendation and alternate in the app. MCP reported seven frames and shared evidence for five. The low-confidence pick was `_DSC7727.ARW` (0.29589) and the alternate was `_DSC7728.ARW` (0.29287). RawCull cited the sharpest candidate leading and stable exposure, with cautions for a wider similarity spread and close top two. Both candidates carried a high-ISO noise caution.

**Repeatable follow-up prompt**

> Using only RawCull MCP, read the completed burst job using the catalog and job IDs from this chat. Page through all rankings. Find a low-confidence burst with at least six frames where the top two are close. Report both filenames, the score difference, and the recorded evidence and cautions. Suggest what to inspect visually based on that evidence.

After the user cleared the shared Vision result, both status and burst reads returned “That job was cleared, replaced, or revoked.”

### CLIP run

- One-time setup request `1650BD12-7771-4C43-BD49-F5B8F696B90E`, catalog `2A02C9EC-1828-4337-B645-BA2A92CD1E62`, and job `893AFAAC-E1F9-468B-81EE-F26792BB0D71`.
- The job completed with 275 scanned, 275 analyzed, 0 unevaluated, 72 bursts, 58 singletons, and `clip` for all 275 photos.
- Limit 1 returned distinct entries on consecutive pages. Limit 25 returned three pages of 25, 25, and 22 bursts, with 72 unique IDs. Limit 26 returned “limit must be an integer between 1 and 25.”
- The follow-up prompt located the same seven-frame pair under MCP group ID 19. The user confirmed the pair appeared as Burst 20 in the app. The low-confidence pick was `_DSC7727.ARW` (0.31989) and the alternate was `_DSC7728.ARW` (0.31687). RawCull reported stable exposure and subject, a close top two, and high-ISO noise risk for both. Compare detail on the main subject at the same zoom and check whether noise accounts for the apparent difference.

After the user confirmed RawCull had quit, MCP returned all 72 CLIP burst records and coverage unchanged.

After the user cleared the shared CLIP result, status and burst reads both returned “That job was cleared, replaced, or revoked.” `list_catalogs` returned an empty list after the two one-time approvals.

### Vision cold-start retest

The user confirmed RawCull had fully quit before the MCP request. RawCull reopened for one-time approval. Request `DAE0C660-051C-4FB0-9693-88EA86B22275` queued job `E3718D6C-B41D-4E7A-BD18-BFE6CDBCA58B` for catalog `85C70AA5-AD98-4384-BAA7-A5B114D17221`. Build 452 analyzed all 275 photos with `vision-feature-print` and zero unevaluated. Both pages returned 50 unique bursts in total, including the same seven-frame recommendation and alternate.

**Step 1 verdict — accepted.** The functional baseline passed on TestFlight 3.4.6 (452), including the Vision cold-start retest. The user accepted build 452 as the Step 1 baseline on 2026-11-16. The development branch targets 3.4.7 (453). The separate strict helper signature check returned `CSSMERR_TP_NOT_TRUSTED` during preflight. Acceptance closes the Step 1 gate for the tested build.

## Follow-up AI plan — Step 2 test progress

Tested the source-snapshot changes at commit `662efb02` on 2026-11-16.

- **PASS**. Nine MCP job lifecycle tests ran against the production store sources in an isolated Release harness. The tests cover source visibility after publication, current consent, wrong job IDs, legacy Clear, retaining membership and ranks beyond five frames, changed files, and symlink escape. Existing worker ownership and recovery tests also passed.
- **PASS**. All 18 MCP helper package tests passed, covering the existing tool handlers and setup store.
- **OPEN**. The full Xcode Release build could not be verified. Reusing the package graph hit restricted Xcode cache writes, and a fresh graph with cached repositories could not update a dependency submodule.
- **OPEN**. Signed-candidate testing is pending the in-app consent control, follow-up request and result storage, and shared worker admission. The automated passes above do not close the Step 2 gate.

### Step 2 implementation retest

- Added explicit follow-up consent in MCP Settings. Recurring grant refreshes preserve the existing consent.
- The shared kernel worker lock excludes burst and follow-up workers. The current burst remains readable during follow-up. A follow-up result becomes visible only after its terminal request record is written. Cancellation, Clear, and Revoke prevent late publication. A staged result from an exited worker is discarded on recovery.
- **PASS**. `make test-mcp-release` combines the helper suite and the isolated production-store Release harness. The suites passed individually with 18 helper tests and 15 lifecycle tests. The lifecycle harness also verified Unicode file resolution, catalog identity, recurring consent, and worker-lock recovery after killing a subprocess.
- **PASS**. Xcode built the app and bundled helper in Release with signing disabled. Running the full app test target in Release hit existing test code that depends on Debug-only cache and thumbnail hooks. The isolated Release harness exercises the shared production stores without those dependencies.
- **PASS**. The locally signed Release candidate, RawCull 3.4.7 (453), and its bundled helper passed strict signature verification with access to the Mac keychain. Its helper reported build 453 and read the completed legacy Vision job from build 452, including its coverage and a page of rankings.
- **PASS**. After a saved analysis grant for `100MSDCF` was created in TestFlight build 452, build 453’s bundled helper read it and launched build 453 from a full quit. Vision job `6F763D73-81AC-42F1-AAB6-E9D97967552F` analyzed all 275 photos with `vision-feature-print`, with 50 bursts and zero unevaluated photos. The bundled helper returned both pages with 50 unique bursts and matched the seven-frame reference pair.
- The first recurring job, `F834805D-BAD0-4C8F-B858-14DE4EEF5198`, reported Vision. Both application versions were subsequently found open. The retest targeted the signed build 453 explicitly and confirmed DataComp CLIP was active in its AI settings before submission.
- **PASS**. Recurring job `BACAF949-BC17-44FB-A906-9E4FEEA093B4` analyzed all 275 photos with `clip`, with 72 bursts, 58 singletons, and zero unevaluated photos. All 72 unique bursts were read in three pages. The seven-frame reference pick and alternate matched.
- **PASS**. Build 453’s MCP settings still showed “Follow-up photo analysis is authorized” after the CLIP refresh. Snapshot contents and lookup were verified in the isolated production-store harness. Direct inspection of the signed app’s on-disk snapshot from a separate process was unavailable.

**Step 2 verdict — passed.** The production-store Release harness and helper tests passed, and signed build 453 passed legacy grant and ranking compatibility and the live Vision and CLIP baseline.

## Follow-up AI plan — Step 3 test progress

- **PASS**. The bundled candidate implements `start_photo_assessment`, `get_photo_assessment_status`, `get_photo_assessment_result`, and `cancel_photo_assessment`. The helper suite passed 19 tests. The isolated Release harness passed 18 lifecycle and projection tests.
- **PASS**. Signed build 453 assessed the two reference frames with Qwen3-VL-2B. Request `61AD5B25-E2C6-43BF-BD79-27727027A752` completed in about 77 seconds from cold start with composition and subject-visibility findings for both photos. Request `8F357E7C-EACD-4926-B1E3-D5666956A7BC` assessed exposure on the same frames and had completed at the first status check after 90 seconds without polling. Both identical replays returned the original terminal state. Conflicting replay was rejected. The returned result passed the preview, projection, size, and privacy-field checks.
- **PASS**. The MCP settings showed the active assessment and a Cancel control. The app’s visible catalog selection stayed empty during assessment.
- **OPEN**. A rapid overlap test accepted both submissions and the first request reported interruption. Storage-lock retries were added to assessment startup and failure publication. Verify the overlap and cancellation behavior on the rebuilt candidate. Missing-model, unreadable-photo, and diagnostic-capture checks remain open. The execution timeout and batch limits remain provisional. Step 3 has not passed its release gate.


### Step 3 release gate

Run recorded on 2026-11-16 against source commit `2189e233`, a locally signed Release build of that source, and installed TestFlight 3.4.7 (453), helper 0.7.0. The installed helper exposes the earlier tool descriptions and predates the catalog-approval changes in that commit.

| Check | Evidence |
| --- | --- |
| Release lifecycle and projection | **Pass.** All 18 tests passed serially. The harness exercised one-time approval, a legacy saved analysis grant, replay, worker exclusion, dead-worker recovery, queued cancellation, publication invalidation, and projection with mixed photo outcomes. |
| Helper tools | **Pass.** All 19 tests passed after updating the stale-source expectation for an analysis-enabled catalog and checking `permissionRequired` after revocation. Installed 453 also returned `invalidTarget` for duplicate photo IDs and `staleSource` for an unknown source job. |
| Worker exclusion | **Pass.** Installed 453 rejected a second queued request with `busy`. During inference on the signed candidate, another assessment returned `busy`, and a burst start returned the retryable storage-busy error. Both left the source job intact. |
| Cancellation and model refresh | **Pass.** Installed 453 cancelled a queued request. On the signed candidate, a running request reached `cancelled` and exposed no result. Refreshing model availability via the AI tab during another running request produced `modelChanged` and exposed no result. |
| Replay, result contract, and no polling | **Pass on installed 453 and the signed candidate.** The signed candidate completed a fresh two-frame exposure request by its first status read at 80 seconds. An identical replay returned `completed` and a changed rubric returned `conflictingReplay`. The result contained the expected two photo IDs, only exposure findings, preview dimensions, Qwen and schema provenance, and 1,016 serialized bytes. |
| Continued source access | **Pass on installed 453.** The source job remained completed with 275 photos and 72 CLIP bursts after the assessment checks. |
| Fresh assessment and batch timing | **Pass on the signed candidate after reconnecting the SSD.** The saved grant queued source job `BEFB1FF8-F53A-4B58-BA3F-BCE42AC5C091`, with 275 photos and 72 CLIP bursts. A cold four-photo request using all three rubric fields completed in 67 seconds with all four previews assessed and 3,209 bytes of structured results. The AI settings remained closed and the catalog stayed visible. Earlier, with the SSD disconnected, installed 453 returned `reauthorizationRequired`. |
| One-time approval after quit | **Pass.** **Use Current Catalog** followed by **Approve This Job** completed source job `12AFA8EB-7F45-457C-98AD-9BA0B5BFF996`. After a full quit and reopen, the MCP assessment completed for both reference frames with composition and subject visibility. The workspace stayed at **No Catalog Selected**, the AI settings were closed, and neither the source path nor filenames appeared in the result. No files were produced at the configured diagnostic capture destination. |
| Disposable catalog picker | **Blocked.** The MCP folder picker kept **Open** disabled with the disposable folder selected in both a temporary directory and the workspace build directory. The current-catalog approval path worked. |
| Build and signatures | **Pass.** Xcode built the current source in Release and signed the app and bundled helper with the local Apple Development identity. Strict verification passed for the local candidate and installed 453 with access to the Mac trust store. |

The remaining signed checks are missing-model handling and partial and all-unreadable batches on a disposable catalog. The Release harness covers mixed result projection and blocks late publication after Clear or Revoke. The live diagnostic run used the existing catalog, so the private fixture-marker test remains open. The four-photo limit and 180-second timeout covered the observed cold run and remain provisional until a warm four-photo run and retry-heavy inputs are measured.

**2026-11-16 verdict — open.** The signed core workflow passed on both a saved grant and one-time approval. See the build 454 rerun below for the current verdict.

### Build 454 verification

On 2026-11-17, the installed TestFlight helper reported build 454, version 0.7.0, and all four assessment tools. Strict signature verification passed for the installed app and helper. At source commit `84d36822`, all 19 helper tests and all 18 tests in the isolated Release lifecycle harness passed. The Release run used `sh Scripts/TestMCPRelease.sh --no-parallel`.

The build 454 prompt log (since removed; it is in git history as `Docs/test3prompts.md`) contained seven populated checks. The original source job `41A75EB4-66D4-4040-9DEC-132FCAD38DDE` is no longer current and all six recorded assessment IDs returned `unavailable` when checked. The following audit describes what the preserved excerpts establish.

| Logged check | Evidence and limits |
| --- | --- |
| 1. Helper and source | The current helper independently confirms build, version, and tool discovery. The excerpt gives consistent catalog, job, and burst IDs. The old ranked frame identities could not be retrieved again. |
| 2. Two-photo result | The summary reports both expected IDs, composition and subject visibility, Qwen provenance, and 1616 × 1080 previews. The excerpt contains a formatted summary. Full payload inspection could not be repeated. |
| 3. Changed rubric and no polling | The pasted tool transcript shows `completed` on the first recorded exposure status read. Its result summary lists only exposure findings. The excerpt has no timestamps to verify the 80-second interval. |
| 4. Replay | Pasted calls show `completed` for the exact replay, structured `conflictingReplay` after changing the rubric, and a subsequent successful result read. |
| 5. Four-photo batches | The summary records two completions with four successes each and continued source access. It records neither elapsed times nor serialized bytes. |
| 6–7. Exclusion, cancel, and refresh | The summaries record assessment `busy`, burst MCP error `-32603` with a storage-busy message, cancellation with `unavailable`, and refresh with `modelChanged` and `unavailable`. The old records cannot be reread. |

For the live rerun, **File → Add Catalog** opened the disposable folder. With the folder active, exact-path MCP setup presented approval directly. **Approve This Job** created catalog `96E40864-9682-40D2-BB8B-1B93DCF663FE` and source job `3CAF68A0-EA93-4939-A3D5-5629E0243A10` with four copied RAWs and one CLIP burst. The app's MCP-specific folder picker was previously blocked. The File menu path is a verified workaround.

| Live rerun | Evidence |
| --- | --- |
| Four photos, first batch | `74F44DF0-8B50-438D-9C22-E57A7182B84B` completed with 4 assessed and 0 failed in 166.6 seconds from submission to terminal observation. Full process exit before this batch was not independently confirmed. |
| Four photos, warm batch | `D8461C7F-6F0E-4B52-A452-BEF85336D44A` completed with 4 assessed and 0 failed in 62.7 seconds. Each batch returned 3,056 compact UTF-8 JSON bytes, all three rubric fields, and 1616 × 1080 previews. Neither private fixture marker appeared. The selected workspace frame stayed the same in the first batch. |
| One-time approval after a verified quit, no polling, and replay | After a verified process exit and a controlled relaunch, exposure request `59F26ED1-FE88-4BBD-9A57-8FEA6C8BCC69` first returned `queued`. The first status call at 80.03 seconds returned `completed`. The result matched ranked frames `:3` and `:1`, with 2 assessed and 0 failed, exposure only, 1616 × 1080 previews, Qwen3-VL-2B, schema and template version 1, and 988 compact UTF-8 JSON bytes. Exact replay returned the original terminal identity and payload. A changed rubric returned `conflictingReplay`. Rankings remained readable and the app showed **No Catalog Selected** during the request. |
| Diagnostic privacy | The exposure payload contained neither private folder nor filename markers. The app process had `RAWCULL_AI_CAPTURE_DIR` set to a private, initially empty directory. It stayed empty after MCP assessment. An ordinary Qwen UI assessment in the same process also produced no capture, so the test did not establish that the app could write there. File-capture suppression remains open. |
| All photos unreadable | Replaced only disposable frame `:2` with a zero-filled file of the same size and modification time. Request `EB80DF08-D836-4334-A5AA-84D813E5D691` failed with `allPhotosFailed` and returned a result with 0 assessed, 1 failed, and `unreadablePhoto` for that frame. |
| Model refresh while running | The first mixed request, `859EA535-EA72-4DC1-84B9-3196735F59E9`, failed with `modelChanged` and shared no result when Settings opened on the Cache tab. The Cache tab runs an AI model refresh on appearance. Keep Settings closed during the other inference checks. |
| One unreadable photo | With Settings closed, request `1CDBCB78-5148-4064-8EA3-3D9539C80692` completed in 43.7 seconds with 1 assessed and 1 failed. Frame `:3` had exposure findings and frame `:2` returned `unreadablePhoto`. The source rankings remained readable. |
| Running overlap and UI Cancel | During request `61A30668-C317-467F-BE8B-046842348C03`, overlapping assessment `22CCF1A4-B275-40E3-B59C-44597BB3307E` returned `busy`. **Settings → MCP** showed the active request. Its Cancel control produced `cancelled` and result retrieval returned `unavailable`. |
| Individual and source Clear | Clearing the mixed result returned `completed` with `resultCleared: true`. Its result became `unavailable` and the rankings remained readable. Clearing the shared burst blocked rankings and prior assessment results. A fresh assessment returned `permissionRequired`. The saved DCIM grant remained authorized. |

**Step 3 verdict — open.** The missing-model check needs a test profile without Qwen. Fresh **Approve and Remember** and live **Revoke** need a disposable profile because the app stores one saved MCP catalog grant. The Release harness verifies publication invalidation on revocation. File-capture suppression needs a verified writable destination. The no-polling test established completion without client reads. The process activity assertion was not independently observed. The four-photo cap and 180-second timeout remain provisional pending retry-heavy timing. The runner uses the platform generation defaults with a 512-token response cap per attempt and up to one structured-validation retry per photo.

### Step 4 release gate

On 2026-11-17, all 20 helper tests and all 20 isolated Release lifecycle tests passed. The fixtures covered either saved pick missing, both missing, duplicate picks, a seven-frame burst, a wrong-job burst ID, both selectors or neither, result coverage and rank encoding, overlap rejection, replay, and compatibility with the previous app handshake for explicit photo requests.

Xcode built local Release build 455. The app and bundled helper both passed strict signature verification.

The bundled helper analyzed a disposable catalog of ten RAW files and returned one low-confidence seven-frame CLIP burst. The smoke test selected the burst from `list_bursts` and submitted it by ID against source job `A11E96D0-DF73-4D29-857C-B5E488DEF0DD`. Request `683A8F6C-BE30-44C8-B3FA-C87238ACEFC2` completed in 60.4 seconds. Qwen returned all three rubric fields for the saved recommendation and alternate at source ranks 1 and 2, with 2 assessed, 0 failed, and `burstFrameCount: 7`. Replay returned `completed` and the source rankings remained readable. Both selectors returned `invalidRequest`, a wrong-job burst ID returned `invalidTarget`, and a competing request returned `busy`.

The signed TestFlight gate remains open. In one fresh chat, run [Analyze a new catalog](prompts.md#analyze-a-new-catalog) and then [Compare the recommendation and alternate](prompts.md#compare-the-recommendation-and-alternate). Confirm the client carries the source IDs across turns and reports the saved picks, original ranks, and burst frame count.

### Step 5 release gate

On 2026-11-17, the preflight passed 20 helper tests and 21 Release lifecycle tests. The local Release candidate and its bundled helper passed strict signature verification. Automated coverage includes disabling queued, running, and completed requests while preserving rankings and grants, preventing late publication even after re-enabling, the 24-hour result and seven-day receipt boundaries, and persisting interrupted-worker recovery.

In the local build 454 → 455 transition, the updated helper read the existing saved grant and completed one-time CLIP source `8275A0C3-33B6-4ABD-9195-4643F5A34983` with the same ranked IDs. Cross-pairing the two helpers and app processes from separate bundle paths returned `incompatibleApp` in both directions with no job admitted. The isolated compatibility test covered the previous handshake at the same bundle path.

On the updated app, the switch was turned off while assessment `AA8B40CE-FDEF-4975-95AE-9DF1A8C6B144` was running. The helper reported `photoAssessmentsEnabled: false` and returned `assessmentDisabled` for start, status, and result. The source rankings and saved grant stayed readable. After re-enabling, a new request against the old source returned `staleSource` and the discarded request remained unavailable.

After a fresh one-time burst run, quitting normally during assessment `1CA4B9A8-87AA-49F4-B22D-CA80D3717BD8` produced `cancelled` and an unavailable assessment result. Rankings remained readable after the app exited. The bundled helper cold-launched RawCull and completed explicit-photo request `7DFD5B63-6AB4-46EB-994F-115285A95EEF` on the same source with one assessed and zero failed. The launch required no further approval and the workspace stayed at **No Catalog Selected**.

Use a disposable macOS profile and copied RAWs for the signed upgrade, missing-model, and saved-grant replacement and revocation checks. RawCull stores one saved catalog grant and one current burst result. Record the installed build, helper version, approval choice, backend, job and request IDs, and exact outcomes.

| Check | Procedure and expected result |
| --- | --- |
| Upgrade with an existing grant and result | On the previous TestFlight build, save an analysis-enabled grant and finish a burst job. Record the grant ID, job ID, coverage, and first ranked pair. Install the candidate over that app. In a fresh Codex chat, use the candidate's bundled helper to read those same records before starting a new job. Repeat from a full quit. |
| Previous app process after in-place upgrade | If the previous process is still running after installation, use the updated helper to try a valid `burstId` from the completed source. A process without burst assessment support returns `incompatibleApp` before admission. Verify the request ID has no assessment and baseline reads still work. Quit and reopen the installed candidate, then retry. |
| Previous helper against the updated app | Compare tool discovery with the old helper and verify catalog metadata and ranking reads. The previous helper rejects `burstId` with `invalidRequest`. Explicit-photo assessment remains compatible when the helper and its bundled running app support the original handshake. Use the updated bundled helper for burst requests. |
| Both similarity backends and both selectors | Run a fresh burst analysis with Vision selected, then with CLIP selected. Verify the backend reported by the source. In each chat use [Compare the recommendation and alternate](prompts.md#compare-the-recommendation-and-alternate) and [Assess photos from a completed burst job](prompts.md#assess-photos-from-a-completed-burst-job). Check frame identities, ranks for the burst selector, rubric fields, result coverage, and continued ranking access. Include a catalog with multiple burst pages and a confidence tie. |
| Cold launch and one-time approval | Choose **Approve This Job**, complete the source, then fully quit. Start a follow-up using the bundled helper. Check relaunch, the unchanged authorization, and successful result retrieval. Quit again and retrieve the assessment using its original request ID. |
| Disable switch | Open **Settings → MCP** before starting the request so opening Settings cannot refresh the model during inference. When the assessment is running, turn off **Enable MCP photo assessments**. Confirm `rawcull_status` reports `photoAssessmentsEnabled: false`, assessment calls return `assessmentDisabled`, and the baseline rankings and grant are readable. Re-enable, check that the old assessment stays unavailable, and run a new burst and assessment. |
| Cancel, quit, and process death | Use separate requests. Cancel a running request and confirm `cancelled` with no result. Quit normally during inference and confirm the same after quit. Force-quit a worker during another inference, then query status for `interrupted`. Confirm no result, the original source is still readable, and a new request can run after relaunch. |
| Clear and revoke | Clear an individual assessment and verify `resultCleared`, inaccessible findings, and readable rankings. Clear the last shared burst and verify dependent assessments disappear. In a separate run with a saved disposable grant, revoke during inference. Verify the grant disappears, source and assessment become inaccessible, and fresh assessment returns `permissionRequired`. |
| Missing Qwen and diagnostic privacy | In a profile without Qwen, run a valid assessment and confirm `modelUnavailable`, no findings, and readable source rankings. For private fixture markers and file capture, follow [the diagnostic privacy check](#diagnostic-privacy-check). |

#### Diagnostic privacy check

On a disposable catalog, give the folder and copied RAW filenames unique marker strings. If launching with `RAWCULL_AI_CAPTURE_DIR`, point it at an empty destination that RawCull can write to.

> Use only RawCull MCP. Assess two explicit photo IDs from the disposable source with rubric `["composition"]`. After completion, inspect the full structured assessment response for the folder and filename markers `<folder marker>` and `<filename marker>`. Report whether either appears and whether the response contains image bytes, filesystem paths, raw model output, or unrequested findings. I’ll check the diagnostic destination separately for new files.

**Step 5 verdict — open pending the signed TestFlight matrix.**
