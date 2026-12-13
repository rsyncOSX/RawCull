# Scripts

Run commands below from the repository root. Python tools use `python3`; Xcode
runners and Swift diagnostics require the project's macOS development toolchain.
Use `python3 Scripts/<script>.py --help` for each Python CLI's current options
(except `VerifyModelProvenance.py`, which runs its check directly).

## Moved to RawCull-test

The catalog and preview performance tools, the Combined Review regression runner, the
review-evidence tools, the people-ranking evaluators and their tests now live in
[RawCull-test](https://github.com/rsyncOSX/RawCull-test), together with the RawCull code
they need:

- `RunCatalogPerformance.py`, `ExportCatalogTrace.py`, `ValidateCatalogSignposts.py`,
  `AnalyzeGridPreparation.py`, `AnalyzeSourceLoadDiagnostics.py`
- `RunRAW9PreviewBenchmark.py`, `RAW9PreviewBenchmark.swift`,
  `BenchmarkGridPreparation.swift`, `BenchmarkJPEGEncoding.swift`
- `RunCombinedReviewSix.py`, `FreezeCombinedReviewBaseline.py`, `CompareAFSharpness.py`
- `PeopleAssessmentPilot.swift`, `EvaluatePeopleRanking.py`

## Moved to PhotoAnalysisKit

The before-and-after catalog evaluation (`RunPhotoAnalysisCatalog.py`,
`PhotoAnalysisCatalog.swift`) now lives in PhotoAnalysisKit's
`Tools/CatalogEvaluation`. It still defaults to the PhotoAnalysisKit revision pinned
by a RawCull clone next to it.

## Local AI and review evidence

### Prepare bursts without photo assessments

```sh
python3 Scripts/PrepareBursts.py
```

Or supply paths without interactive prompts:

```sh
python3 Scripts/PrepareBursts.py --catalog /absolute/path/to/catalog --output ~/RawCullPreparedBursts.json
python3 Scripts/PrepareBursts.py --continue ~/RawCullPreparedBursts.json
```

This Python 3.9+ standard-library runner reuses the MCP client in `AssessBursts.py`
(keep both files together). RawCull loads the catalog, computes sharpness and
similarity, groups and ranks bursts, and saves its normal analysis caches. The
script exports **all pages of bursts**, including coverage, recommendations,
alternates, confidence, reasons, cautions, and the ranked candidates exposed by
MCP. Currently that API exposes at most five candidates per burst; `frameCount`
reports the total membership. The export is not a list of every member photo.
No Qwen photo assessments are requested; Qwen installation is unnecessary.
RawCull's normal similarity models and analysis settings still apply.

The default results path is `~/RawCullPreparedBursts.json`. A new output file
starts new analysis, replacing RawCull's shared source result and dependent
assessments. Wait for other RawCull clients to finish first. RawCull may prompt
for catalog approval. An existing output file resumes its saved job and export
cursor; choose a different file to start fresh. `--continue` requires an existing
file and never prompts. `--minutes 15` limits this invocation (default unlimited);
Ctrl+C and time limits leave admitted work running. Resume with the printed
command. Completed exports can be reopened without rerunning analysis. Results
and lock files are created with private permissions.

Use `--helper /absolute/path/to/rawcull-mcp` for a different app installation.
Run `python3 -m unittest discover -s Scripts -p 'TestPrepareBursts.py'` for the
fake-client checks covering pagination, resume, setup replay, and failures.

### Assess bursts without a cloud AI client

Run the interactive Python 3.9+ runner from the repository root:

```sh
python3 Scripts/AssessBursts.py
```

After an interruption or time limit, use the command printed by the runner:

```sh
python3 Scripts/AssessBursts.py --continue ~/RawCullBurstResults.json
```

`--continue` requires an existing file and runs without prompts. Add
`--max-bursts 5` and/or `--minutes 15` to bound that invocation; omitted limits
mean unlimited. The same limit flags also work with the interactive runner.
Continuation recovers this script's saved requests; it cannot discover work
previously done by another client without that client's IDs and records.

`AssessBursts.py` uses only Python's standard library and connects directly to
the signed helper at `/Applications/RawCull.app/Contents/MacOS/rawcull-mcp`.
Use `--helper /absolute/path/to/rawcull-mcp` for a different installation.
It uses RawCull's local Qwen assessments and does not invoke Codex, Copilot,
Ollama, or a cloud model. Wait until any other RawCull client has finished
before running it; RawCull shares a single analysis worker and source result.

The prompts ask for:

- A JSON progress/results file (default `~/RawCullBurstResults.json`). Choose
  the same file to resume, or a different file for a new run.
- An absolute catalog folder path for a new progress file.
- Optional existing catalog and completed source job IDs from the MCP log.
  Supply both to reuse that source. The IDs determine the source; the folder
  path is only a label in this mode. Leaving both blank requests a **new burst
  analysis**, which replaces the shared source result and dependent assessments.
  RawCull may ask for folder selection and approval.
- A maximum number of additional bursts per invocation, and a maximum runtime
  in minutes including setup and burst analysis. Zero means unlimited.

Install Qwen and enable MCP photo assessments in RawCull first. The script
assesses the saved recommendation and alternate (at most two frames) for each
burst in source order, using composition, exposure, and subject visibility.
It prints progress and saves full findings and errors in the JSON file. It
does not independently pick a new winner or assess every frame in a burst.

Requests are checkpointed before submission and replayed with their original
IDs after interruption. Finished entries are skipped on resume. The time limit
and Ctrl+C stop this runner, **not** work already admitted by RawCull; that work
may finish afterward. Resume promptly with the same file to retrieve it. Shared
assessment results expire after 24 hours and become unavailable if the source
is replaced, access is revoked, or results are cleared. Errors stop the runner
and retain progress for inspection; it does not automatically retry failed
assessments with fresh IDs. A separate `.lock` file prevents two runners from
using the same progress file simultaneously. JSON writes are atomic and new
files use private permissions. Keep results outside the repository.

## Release and repository checks

| Tool | Command / role |
|---|---|
| `VerifyAIImportBoundary.sh` | `make verify-ai-import-boundary`; requires `rg` and checks restricted AI imports. |
| `VerifyModelProvenance.py` | `make verify-model-provenance`; validates the production model catalog and release evidence. Also used by `make release-preflight`. |
| `VerifyTestEnumeration.swift` | Used by `make verify-smoke-manifest` and `make verify-performance-manifest` before their test runs. |
| `release.sh` | `./Scripts/release.sh internal` or `appstore`; archive, sign, and upload with the AppStore configuration. Add `--dry-run` to inspect commands. |

Uploads require an Xcode Apple Developer account or all three API credentials:
`ASC_KEY_PATH`, `ASC_KEY_ID`, and `ASC_ISSUER_ID`. Optional `BUILD_NUMBER` overrides
both app and extension build numbers. Uploads preserve artifacts under
`build/releases/`; they do not submit for App Review or publish the app. An
`internal` upload is limited to internal TestFlight. See the root
[release guide](../README.md#release) for signing, notarization, and DMG commands.

## Script tests

```bash
make test-scripts
```

These tests use temporary fixtures and mocked Xcode invocations; installed models
and photographs are not required. The explicit `Test*.py` discovery pattern
matters: unittest's default lowercase `test*.py` pattern does not find these files.

| Test file | Coverage |
|---|---|
| `TestAssessBursts.py` | Interrupted and lost-response request replay, skipping finished bursts, and additional-burst limits using a fake MCP client. |
| `TestModelProvenance.py` | Current release evidence and rejection of malformed, missing, blocked or inconsistent provenance. |
| `TestPrepareBursts.py` | Pagination, resume, setup replay and failures using a fake MCP client. |

The MCP runners and `release.sh` are not executed by `test-scripts`. The tests for
the scripts that moved run in RawCull-test.
