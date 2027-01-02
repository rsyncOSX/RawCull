# RawCull

Current project version: **3.5.6**. Build **500**.

**Cull faster. Keep the sharpest frame. Keep your photos private.**

[![macOS 27](https://img.shields.io/badge/macOS-27-000000?logo=apple)](https://www.apple.com/macos/)
[![Swift 6](https://img.shields.io/badge/Swift-6-F05138?logo=swift&logoColor=white)](https://www.swift.org/)
[![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)](Licence.MD)

RawCull is a native macOS app for reviewing and culling RAW photographs. It combines fast embedded previews, camera focus points, sharpness scoring, burst comparison, natural-language search, and optional on-device AI—without sending your photos to an external inference service.

> Built for Apple Silicon with Swift 6 and SwiftUI.

## Testing at a glance

RawCull is tested in two repositories:

- **This repository** runs synthetic tests: generated images, temporary files and mock data. They need no photos or AI models.
- **[RawCull-test](https://github.com/rsyncOSX/RawCull-test)** runs the tests on real photos: decoding ARW files, creating and caching thumbnails, concurrent preloading while browsing, sharpness scoring, and the installed AI models.

See [Test](#test) for the commands and the full breakdown.

## Highlights

| | Feature | What it gives you |
|---|---|---|
| ⚡️ | **Fast RAW review** | Scan catalogs and browse cached thumbnails or full-size embedded previews. |
| 🎯 | **Focus intelligence** | See Sony and Nikon AF points, focus masks, saliency, and sharpness evidence. |
| 🏆 | **Burst ranking** | Group similar frames and surface the strongest candidate with confidence and cautions. |
| 🔍 | **Close-ups** | Compare magnified crops across selected burst frames using recorded autofocus points, detected faces, or manually selected regions. The photo comes first; scoring and region controls fold away and stay as you left them. |
| 🔎 | **Search by meaning** | Find photos with natural-language queries using local CLIP embeddings. |
| 🖼️ | **Review** | Ask what is wrong with a photo. Focus check measures subject sharpness with SAM 3 masks; Describe gives a Qwen assessment; Full adds per-object crops and a written report. Tag, rate and mark reviewed from the result. |
| 🤖 | **Burst checks** | See which checks your bursts have had, and run the rest with one button: soft frames with SAM 3, and AI comments from a local Qwen model on the best two frames of each burst. Results open in the AI Assessment view. |
| ⭐️ | **A complete culling flow** | Tag, reject, rate, filter, compare, and persist your decisions. |
| 📦 | **Flexible export** | Export JPEG previews or copy selected RAW files with live rsync progress. |
| 🏷️ | **XMP ratings** | Exchange star ratings with other apps through XMP sidecar files, with a preview and conflict choices. |
| 🔌 | **MCP server** | Query an authorized catalog and retrieve ranked burst recommendations from a compatible desktop AI client. |

**Help → RawCull Help** (⌘?) opens at the topic for the current view. It says which AI model each button and check uses, and which model this Mac uses now. The **?** buttons open the topic for the controls beside them.

RawCull also reads core EXIF data, supports developed RAW previews, caches compatible analysis across sessions, and monitors cache usage and memory pressure.

## Finding your way

The four places are in the middle of the toolbar, also in the **View** menu:

| Place | Shortcut | What it shows |
|---|---|---|
| **Photos** | ⌘1 | All photos, one at a time in the loupe or as a grid |
| **Bursts** | ⌘2 | Similar shots grouped into bursts, and search |
| **Rated** | ⌘3 | Rated photos |
| **AI Review** | ⌘4 | AI review of selected or tagged photos |

In Photos, the buttons on the right switch between **Loupe** and **Grid**. To compare photos,
⌘-click or ⇧-click them in the grid, then click **Compare**; it shows up to four. **Esc** closes
the comparison and goes back to where you opened it. A click beside the thumbnails deselects the
photos, and so does leaving the grid, except for AI Review, which uses them as its input.

In Photos and Rated, the **Rating** menu filters by rating. Statistics and Scoring Parameters
are under **More**. The **Actions** menu can also start **Score Sharpness** and **Find Burst
Groups**.

In an open burst, the **Checks** menu has the soft-frame check, People Ranking and the AI
comments. The **Display** menu sets the frame order, the highlighted marks and the close-up
source.

In a burst, **Close-ups** shows a magnified crop of each selected frame; ⌘-click or ⇧-click
thumbnails to add frames. Drag the crop to pan, or drag the blue box in the small overview to
choose another region. Below each photo:

- **Zoom** sets the magnification.
- **Scoring** shows sharpness and rank, and opens to every measurement and the reason for a
  recommendation.
- **Region** sets the crop size and can center it on the AF point.
- **•••** pins the frame as a reference, shows it in the main view or resets the view.

At the top, **Fit** and **Pixels** set the scale, and **Link** pans and zooms all frames together.

## Local AI

RawCull's AI features run locally on the Mac. Model downloads and validation are managed by the app; photographs, masks, prompts, and results stay on the device.

| Model | Purpose | Used for |
|---|---|---|
| **DataComp CLIP** | Understands image/text similarity | Semantic search, visual similarity, burst grouping, and coarse subject labels |
| **SAM 3** | Finds where a prompted subject is | Subject masks, AF-point checks, the subject outline, and Review's focus measurement |
| **Qwen3-VL** | Describes and evaluates a photograph | Review's Describe and Full presets, burst AI assessment, and MCP photo assessments |

CLIP image embeddings are computed once and reused for later searches. SAM 3 masks and compatible analysis artifacts can also be cached. Qwen assessments are advisory: RawCull validates their structure, but the photographer remains the final judge.

## RawCull MCP server

The bundled Model Context Protocol (MCP) server lets you work with an authorized RawCull catalog from a compatible desktop AI client such as Codex. You can ask for photo counts, capture dates, and camera information while RawCull is closed. With burst analysis enabled, a prompt can open RawCull, run its on-device analysis, and retrieve ranked burst recommendations and coverage in chat.

You choose which catalog to share and whether the client can start analysis in **Settings → MCP**. The helper runs locally and returns authorized catalog metadata and analysis results. The AI client may send those results to its configured model provider.

A prompt can ask RawCull to set up a catalog, and each job asks for your approval, either for that job only or remembered for later jobs. [Copy-ready prompts](https://github.com/rsyncOSX/RawCull/blob/e32a93faee7f9e4f3f7de52ef0068e905b85c862/Docs/prompts.md) · [MCP server setup and supported tools](https://github.com/rsyncOSX/RawCull/blob/e32a93faee7f9e4f3f7de52ef0068e905b85c862/Docs/mcpserver.md)

## Review

Open **AI Review** from the toolbar, then choose selected or tagged images as the input and a preset:

- **Focus check**: SAM 3 subject masks, focus measurement and CLIP. It does not use Qwen and works without the Qwen model.
- **Describe**: one Qwen assessment of the whole photo.
- **Full**: everything, including per-object crops and a written report.

Each result shows the photo, its findings, and Tag, Rate and Mark Reviewed, with the grid's rating keys. Running or reopening a review never changes a rating. The photo stays in place while the panel beside it drills down: click a finding to see its crop and highlight its region on the photo, then **Region details** for the subject, crop geometry and provenance. The ↑ and ↓ keys step through findings and Esc goes back. Layer toggles under the photo show the regions, the subject mask and the crop geometry. **Coverage & limits**, the full technical record and run history open in a separate, resizable Review Record window that follows the selected photo. While a review runs, a card on the photo shows the current step and a progress bar. Focus check and Full also supply the subject outline (the S key) in the loupe, zoom and burst workspace.

Describe and Full need at least 16 GB of unified memory; 32 GB is recommended.

Saved reviews remain available outside the current input selection. Review settings, retention cleanup, selection comparison, and run diagnostics are available through disclosure controls. The complete structured record can be inspected and copied as JSON.

Findings retain their evidence limits and conflicts. If synthesis fails, available observations are labeled as observations only. Missing retained images do not erase the report or measurements.

## RAW previews

Fit-to-window RAW viewing uses viewport-sized development when a cached developed
JPEG is unavailable. Native zoom and exposure/clipping inspection use full
resolution. Completed previews share a 256 MiB memory cache, and compatible
persisted developed JPEGs can be reused across launches. The current image stays
visible while a higher-resolution preview loads.

## Sharpness

Sharpness is measured as a **focus ratio** (PhotoAnalysisKit `focusRatio`, 0–1): how
much fine detail an extra blur removes from the area around the camera's recorded AF
point, or around the detected subject when there is no AF point. Exposure and contrast
cancel out, so a darker or flatter frame is not marked softer than it is. The same value
drives the burst views' sharpness order, the badges and the recommended frame in each
burst.

The value is only comparable between frames of the same scene, so RawCull compares it
within a burst:

- **Burst views** order each burst's frames by sharpness. The grid and the loupe view
  sort only by name or by similarity; they never sort by sharpness.
- **Sharpness** in the info panel's Culling section is the frame's score relative to the
  sharpest frame in its burst, for example `Good · 78 % of burst’s sharpest`. In a burst where
  every frame is soft, the best of them still reads as sharp. Frames outside a burst
  show the raw focus ratio instead.
- **Sharpest** marks the recommended frame when it leads its burst clearly. It names what
  was measured, not the best photograph. Smaller leads show **Suggested** or **Check
  frame**. The **Ranking** order also weighs focus point, subject and exposure. In a
  **Clearly sharpest** burst, **B** gives the recommended frame three stars, and **K**
  in the burst list also gives the second frame two. Neither changes the other frames,
  and **U** in the burst list undoes the last one.

Scoring uses a preview of 1024 px or more; **Scoring Parameters** also offers 1536 and
2048 px. Build 482 and earlier used 512 px by default, where near-equal frames easily
changed places, so catalogs scored before build 483 are scored again once.

The sharpness score is a quick first measurement. For a more careful one, check bursts for
**soft frames**: press **C** or use the **Checks** menu in an open burst, or turn on **Soft frames** under **Burst
checks** in Burst Groups. The check needs the SAM 3 model and takes about 4 seconds per photo on
an M3 Pro. It measures only inside the bird or animal, in the full-size embedded preview, which
is more reliable when the subject is small or the background is sharp. A frame with little fine
detail in the head is marked **Possibly soft**, also when the whole burst is soft. Without a
clear head, frames below half of their burst's sharpest are marked. A frame without any animal
is marked **No subject**. A frame whose focus point landed beside every animal is marked
**Off subject**. The marks are hints to look, and nothing is rejected. Without an
outline a photo is measured around the focus point, or over most of the frame.

In a checked burst, **Highlight Marks** in the **Display** menu colors one kind of mark on
the thumbnails, with a count for each kind; **Reset Highlight** turns it off. In Burst Groups, a checked
burst's card says so and counts its possibly soft, no-subject and off-subject frames.

A checked burst is ranked again with these measurements, so the suggested frame can change.
Frames you picked yourself, review marks and ratings stay. Catalogs scored with the earlier
Subject Outline setting in Scoring Parameters are scored again once.

**Burst checks** tags each check as waiting to run, running or done. Choose all bursts or
only the close calls; bursts you have reviewed are skipped, and ratings never change. AI
comments are saved on this Mac for each catalog and come back when you open it again.
Running them again deletes the catalog's earlier comments first. **Delete Cache** in
Settings deletes the comments of every catalog.

A burst with a featureless subject area (fog, plain sky) has no measurable focus and its
frames score 0. The histogram in the info panel describes exposure only and plays no
part in sharpness scoring.

## Burst keys

In an open burst, **2** to **5** rate the frame, **0** picks it and **X** rejects it.
**B** keeps the top frame and **L** saves the burst for later; holding either key down
does not repeat it on the following bursts. **2** rates two stars everywhere.

## Copying files

Files missing from the source folder are left out of the copy, so the remaining files are
still copied. The missing names are listed, and the run counts as failed. The details view
shows rsync's errors in their own section.

## Review marks

Reviewed bursts and bursts saved for later are saved with the ratings. They survive **Delete Cache**
and reindexing, and a failed save is reported and can be retried. A mark belongs to an
exact set of frames, so a burst that gains or loses a frame is open again.

## XMP ratings

**File → Export Ratings to XMP…** and **Import Ratings from XMP…** exchange star
ratings and reject state with XMP sidecar files, with a preview, conflict choices and a results summary.
When a catalog opens, RawCull checks its sidecars and shows a banner if they hold new
ratings. The copy options can also copy sidecars with the RAW files and write changed
ratings to sidecars first.

## Workflow

```text
Open a RAW catalog
       ↓
Review previews, metadata, focus points, and sharpness
       ↓
Group bursts or search the catalog by description
       ↓
Check candidates with Review: Focus check, Describe or Full
       ↓
Rate, tag, reject, and export the keepers
```

## Requirements

- Apple Silicon Mac
- macOS 27
- Xcode 27 and Swift 6 for development

RawCull is focused on Sony ARW workflows. Its parsing layer also contains Nikon MakerNote support for normalized AF-point extraction.

## Architecture

The app keeps UI, workflow, caching, persistence, and culling policy in RawCull while focused Swift packages own reusable functionality:

| Package | Responsibility |
|---|---|
| [RawParserKit](https://github.com/rsyncOSX/RawParserKit) | RAW discovery, metadata, embedded JPEGs, previews, and MakerNotes |
| [PhotoAnalysisKit](https://github.com/rsyncOSX/PhotoAnalysisKit) | Sharpness, focus masks, saliency, classification, and calibration |
| [PhotoAIKit](https://github.com/rsyncOSX/PhotoAIKit) | CLIP, SAM 3, Qwen, model validation, similarity, and mask storage |
| [RawCullCore](https://github.com/rsyncOSX/RawCullCore) | Shared catalog, EXIF, burst grouping, ranking, and review models |
| [RsyncArguments](https://github.com/rsyncOSX/RsyncArguments) + [RsyncProcessStreaming](https://github.com/rsyncOSX/RsyncProcessStreaming) | Safe copy configuration and streaming execution |
| [PhotoEvidenceKit](https://github.com/rsyncOSX/PhotoEvidenceKit) | Close-ups panel: magnified crops compared across burst frames |
| [XMPSidecarKit](https://github.com/rsyncOSX/XMPSidecarKit) | Star rating and reject exchange through XMP sidecar files |
| [ParseRsyncOutput](https://github.com/rsyncOSX/ParseRsyncOutput) | Parsing rsync output into transfer statistics |
| [DecodeEncodeGeneric](https://github.com/rsyncOSX/DecodeEncodeGeneric) | Codable persistence helpers |

Inside the app, `RawCullViewModel` creates and owns the workspace models. Each model
owns one area of state: `CatalogWorkspace`, `SelectionModel`, `RatingsModel`,
`WorkspacePresentationModel`, `FileOperationsModel`, `ZoomOverlayModel`,
`LoupeViewportModel`, `BurstWorkflowController` and `WorkspaceNavigationModel`.
`CatalogController` and `CullingController` run the operations that span several
models, such as loading and sorting the catalog or rating a photo and moving to the
next one. `workspaceEnvironment(_:)` in
[`RawCullApp.swift`](RawCull/Main/RawCullApp.swift) puts these models, plus the
sharpness, similarity and Review subject-mask models, into the SwiftUI environment. Views
read only the models they need. The only files that use the view model directly are
the view model itself, `RawCullApp`, `RawCullMainView` and the MCP and intelligence
bindings.

Remote dependencies are pinned in [`Package.resolved`](RawCull.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved). The current resolved versions are:

| Package identity | Resolved pin |
|---|---|
| `coreai-models` | `1.0.0` |
| `decodeencodegeneric` | `1.0.0` |
| `eventsource` | `1.6.1` |
| `parsersyncoutput` | `1.0.2` |
| `photoaikit` | `3.1.1` |
| `photoanalysiskit` | `1.4.4` |
| `photoevidencekit` | `1.1.7` |
| `rawcullcore` | `1.1.6` |
| `rawparserkit` | `1.3.5` |
| `rsyncarguments` | `1.0.0` |
| `rsyncprocessstreaming` | `1.0.0` |
| `swift-asn1` | `1.8.1` |
| `swift-atomics` | `1.3.1` |
| `swift-collections` | `1.7.8` |
| `swift-crypto` | `4.5.2` |
| `swift-huggingface` | `1.0.3` |
| `swift-jinja` | `3.6.0` |
| `swift-log` | `1.18.0` |
| `swift-nio` | `2.106.1` |
| `swift-sdk` | `0.12.1` |
| `swift-system` | `1.9.1` |
| `swift-transformers` | `1.4.0` |
| `xgrammar` | `0.2.2` |
| `xmpsidecarkit` | `1.0.0` |
| `yyjson` | `0.13.0` |

Model manifests, licence notices, and provenance records live in [`ModelAssets`](ModelAssets/README.md).

## Build

Build and export a Debug archive:

```bash
make debug
```

Or build the Xcode scheme directly:

```bash
xcodebuild \
  -project RawCull.xcodeproj \
  -scheme RawCull \
  -destination 'platform=macOS,arch=arm64' \
  -onlyUsePackageVersionsFromResolvedFile
```

## Test

```bash
make test-smoke        # Fast integration and critical-path coverage
make test-full         # Full suite with Thread Sanitizer and serial test execution
make test-performance  # Performance and extreme-concurrency coverage
make test-scripts      # Python script checks; no models or photographs required
```

The Swift Testing suites cover RAW parsing, focus and sharpness metrics, similarity and semantic search, Review, Qwen responses, downloads, caches, persistence, cancellation, concurrency, and copy workflows.

### Where the tests live

RawCull's tests are split between this repository and
[RawCull-test](https://github.com/rsyncOSX/RawCull-test).

**This repository** keeps the tests that need no photos or AI models, plus the release checks:

| Kind | Where | Run with |
|---|---|---|
| Unit and integration tests (Swift Testing, hosted in the app) | `RawCullTests` | `make test-full` (the `RawCull` test plan) |
| Smoke tests: a fast subset of `RawCullTests` | the suites listed in `TestManifests/SmokeTests.txt` | `make test-smoke` |
| Performance and concurrency stress tests | the 2 tests listed in `TestManifests/PerformanceTests.txt` | `make test-performance` |
| MCP helper tests | `Tools/RawCullMCP` | `make test-mcp`, `make test-mcp-release` |
| Script tests | `Scripts/Test*.py` (MCP burst runners, model provenance) | `make test-scripts` |
| Release and repository checks | `Scripts/VerifyModelProvenance.py`, `VerifyAIImportBoundary.sh`, `VerifyTestEnumeration.swift` | `make release-check` |

**RawCull-test** holds the tests that need real ARW files, the installed AI models under
`~/ModelAssets/Release/Models`, or long benchmark runs. It's a Swift package with only the
RawCull code those tests need, kept in sync with this repository:

| Kind | Examples |
|---|---|
| Performance benchmarks | Real-catalog benchmark (`make catalog-performance`), RAW 9 preview benchmark, grid and JPEG benchmarks, trace and signpost analyzers |
| Real-photo release tests | Sharpness scoring across 11 scenarios, AF comparison export |
| Installed-model tests | A single Qwen vision request (`make qwentest`), Combined Review input-contract probes, single-image and six-ARW Combined Review regressions with Qwen, SAM 3 and CLIP |
| People ranking evaluation | `EvaluatePeopleRanking.py`, the eye-landmark pilot |
| Script tests for those tools | `make test-scripts` in RawCull-test |
| New features on real photos | Features built in RawCull, copied to RawCull-test under the same path and tested on real photos and installed models, such as eye state (`make eyestatetest`) |

RawCull-test's `README.md` and `Docs/ReleaseTests.md` describe its commands, model paths
and results.

### Troubleshooting: `MDB_MAP_FULL` in the console

You may see many lines like this in the Xcode console, while the app runs or during a test run:

```text
RawCull[38043:206681] mdb_txn_commit error: MDB_MAP_FULL: Environment mapsize limit reached
```

These come from macOS, not RawCull. Metal records which compiled-shader archives an app uses in a small LMDB database (`archiveUsage.db`) in the app's per-user cache folder, and that database has a fixed maximum size. RawCull compiles Core Image Metal kernels, and the test plan creates many Core Image contexts, so the database fills up. After that, every write fails and logs one line. Shaders still compile and run, and test results are not affected.

To clear it:

1. Quit RawCull and stop any running test.
2. Delete RawCull's Metal caches. macOS recreates them on the next launch, and the first launch may be slower while shaders recompile.

   ```bash
   rm -rf "$(getconf DARWIN_USER_CACHE_DIR)no.blogspot.RawCull/com.apple.metal" "$(getconf DARWIN_USER_CACHE_DIR)no.blogspot.RawCull/no.blogspot.RawCull/com.apple.metal"
   ```

To check whether a database is full first, look for `archiveUsage.db/data.mdb` files whose modification time no longer changes while the app runs:

```bash
find "$(getconf DARWIN_USER_CACHE_DIR)no.blogspot.RawCull" -path '*com.apple.metal/archiveUsage.db/data.mdb' -exec stat -f '%z bytes  %Sm  %N' {} \;
```

The message comes back once the database fills again. Nothing in RawCull's code controls its size. To hide the lines meanwhile, type `-MDB_MAP_FULL` in the Xcode console's filter field.

### Troubleshooting: `Cannot convert operand` in the console

While RawCull builds the CLIP index, the Xcode console may show many lines like this:

```text
Cannot convert operand of type computeStream(CoreAIRuntime.ComputeStreamType()) to ValueDescriptor
```

The text comes from macOS's system libraries, not RawCull, and names Core AI, which runs the CLIP model. RawCull passes Core AI only the image and, for some models, text tokens, so the compute stream is internal to Core AI. The lines are most likely harmless. To check a run, look for the line that ends each batch:

```text
RawCullCLIPSimilarityService.index(): produced 64 artifacts with 0 failures
```

With 0 failures, every photo in the batch was indexed. RawCull retries a CLIP result with invalid values, and leaves the photo out of burst grouping if it still fails. To hide the lines, type `-Cannot convert operand` in the Xcode console's filter field.

## Performance tools and scripts

The real-catalog performance benchmark, the RAW and grid preview benchmarks, and their
trace and signpost analyzers now live in
[RawCull-test](https://github.com/rsyncOSX/RawCull-test), a Swift package next to
this repository. It contains the RawCull code those tests need and is kept in sync with
RawCull. Run `make catalog-performance` there.

See the [scripts guide](Scripts/README.md) for the tools that stay in RawCull.

A standalone PhotoAnalysisKit comparison on 227 RAW files measured **30% less
time for serial batch analysis** (25.09 s to 17.48 s) and **49% less median time
for combined analysis and focus mask generation** (194.12 ms to 99.38 ms).
The comparison used one run per revision.

## Code knowledge graph

`graphify-out/` holds a [graphify](https://github.com/safishamsi/graphify) knowledge graph of the code. The folder is in `.gitignore`.

### Install and update graphify

graphify is published on PyPI as `graphifyy` (two y's); the command it installs is `graphify`. Install it with [uv](https://docs.astral.sh/uv/):

```bash
uv tool install graphifyy
```

Update it to the latest version:

```bash
uv tool upgrade graphifyy
```

`uv tool install --upgrade graphifyy` does both: it installs graphify if it is missing and upgrades it otherwise.

### Rebuild the graph

Run these from the repository root. The sibling packages `RawCullCore`, `PhotoAIKit` and `PhotoAnalysisKit` must be checked out next to this repository.

1. Delete the cache so every file is parsed again:

   ```bash
   rm -rf graphify-out/cache
   ```

2. Build the full graph:

   ```bash
   "$(cat graphify-out/.graphify_python)" graphify-out/rebuild.py
   ```

The last line it prints gives the counts, about `Graph: 7627 nodes, …`. This writes `graph.json` and `GRAPH_REPORT.md`, which is all that graph queries need.

Use only `rebuild.py`. `/graphify` and `graphify update` scan the app folder alone (about 6,200 nodes) and replace the full graph. Don't delete `rebuild.py`, `label_overrides.json`, `licence_semantic.json` or `.graphify_python` in `graphify-out/`: the rebuild needs them and git doesn't track them.

## Release

### Release checklist

RawCull is released through the App Store. The AI models download as Apple-hosted
Managed Background Assets, which work only in a TestFlight or App Store build.

Follow these steps for every release:

1. **Automated checks.** Tag the release commit first, then run the checks from a
   clean worktree on that commit. Each build gets its own tag, `vX.Y.Z-N`, from the
   app's `MARKETING_VERSION` and `CURRENT_PROJECT_VERSION`, because several builds can
   share a version. `release-preflight` fails when that tag is missing or points to
   another commit, and its message gives the exact `git tag` command. Keep the tag
   local until step 5, so you can move it if a fix is needed.

   ```bash
   git tag -a v3.5.6-500 -m "RawCull 3.5.6 (500)"
   ```

   ```bash
   make release-check
   ```

   It runs these in order and stops at the first failure:

   ```bash
   make release-preflight          # Clean worktree, version, build tag on HEAD, model provenance
   make verify-ai-import-boundary  # Restricted AI imports
   make test-mcp-release           # MCP helper tests, plus the shared job stores compiled in Release
   make test-smoke                 # App integration and critical paths
   ```

2. **Build numbers.** Check that the app and the `RawCullModelDownloader` extension
   have the same `CURRENT_PROJECT_VERSION`. `release.sh` sets both when Xcode
   manages build numbers or when `BUILD_NUMBER` is set. `ReleaseMetadataTests`,
   which runs in `make test-full`, fails when the two differ. `make upload-app-store`
   uploads with the project's build number, so App Store Connect shows the same build
   as the `vX.Y.Z-N` tag. Bump it before each upload: App Store Connect rejects a build
   number it already has.
3. **Upload to TestFlight.** Use `appstore`, so the build you test is the one you
   later submit (see [App Store Connect and TestFlight uploads](#app-store-connect-and-testflight-uploads)):

   ```bash
   make upload-app-store
   ```

4. **Manual smoke test on the TestFlight build.** Install the build from TestFlight,
   not from Xcode, so the model downloads run as they will for users. The workspace
   state is split into separate models that views read from the SwiftUI environment
   (see [Architecture](#architecture)). The automated tests do not run the full UI,
   so check these by hand:
   - Download the AI models from the app and check that they install and load.
   - Open a catalog. Switch between Photos (loupe and grid), Bursts, Rated and
     AI Review from the toolbar and with ⌘1–⌘4. Open a comparison, check that nothing
     covers the top of the photo, and close it with Esc. Open and close the zoom overlay.
   - Rate, tag and reject a photo. Check that the grid, filters and selection update
     and that the next photo is selected.
   - Group bursts and open the burst workspace. Run a Focus check Review on one
     burst and toggle the subject outline (S) in the loupe, zoom and burst workspace.
   - Run Review with each preset (Focus check, Describe and Full) on selected and on
     tagged photos. Focus check must run without the Qwen model installed. In a
     result, tag, rate and mark reviewed, and check that the grid updates. Reopen
     the review and check that the rating has not changed. Click a finding and check
     that its region lights up on the photo and its crop shows beside it; use ↑ ↓
     and Esc, open **Region details**, and open the Review Record window.
   - Rate a photo 4 stars, open its review and check that the tag button reads
     **Tagged** and is disabled, so it can't erase the stars. Check the same in the
     AI Assessment view.
   - After updating from an earlier build, check that the AI Analysis view and the
     "Show legacy AI Analysis" setting are gone and that the app launches cleanly
     with an old Objects mask cache on disk.
   - Copy or export one file.
   - Run one end-to-end MCP job from a desktop AI client: catalog approval, analysis,
     and retrieving the ranked burst recommendations.

   If a check fails, fix it on the branch, move the local tag to the new commit
   (`git tag -f -a vX.Y.Z-N -m "RawCull X.Y.Z (N)"`) and start again at step 1. A fix
   that bumps `CURRENT_PROJECT_VERSION` needs a new tag instead.
5. **Submit and publish the tag.** Submit the build for review in App Store Connect;
   the upload commands do not do that. Then push the tag:

   ```bash
   git push origin v3.5.6-500
   ```

### App Store Connect and TestFlight uploads

Build, sign, and upload in one command:

```bash
./Scripts/release.sh internal   # Internal TestFlight testing only
./Scripts/release.sh appstore   # TestFlight and eligible for App Store submission
```

The Makefile equivalents are `make upload-internal` and `make upload-app-store`.
Sign in to your Apple Developer account in **Xcode Settings > Accounts** first.
Both commands use the `AppStore` configuration, automatic signing, and pinned
package versions. They preserve archives and export diagnostics under `build/releases/`.
They do not submit for App Review or publish the app.

Preview either command by adding `--dry-run`, or with
`make upload-app-store UPLOAD_ARGS=--dry-run`. `make upload-app-store` sets the
app's and extension's build number to the project's `CURRENT_PROJECT_VERSION`, the
number in the release tag. `release.sh` on its own, and `make upload-internal`, let
Xcode manage upload build numbers. To specify one explicitly, use
`BUILD_NUMBER=400 ./Scripts/release.sh appstore` or `BUILD_NUMBER=400 make upload-app-store`;
choose an unused build number.
For API authentication, set `ASC_KEY_PATH` to your `.p8` file and also set
`ASC_KEY_ID` and `ASC_ISSUER_ID`. Keep the key outside the repository.

After Apple processes the upload, check the build in App Store Connect and assign
it to an internal TestFlight group if automatic distribution is not enabled.
An `internal` upload cannot be used for external TestFlight or App Store submission;
use `appstore` if you want to submit that same tested build later.

### Real-photo and installed-model tests

The opt-in tests that use real ARW files or the installed AI models (sharpness scoring,
AF comparison, Combined Review input probes, and the Combined Review regressions) live in
[RawCull-test](https://github.com/rsyncOSX/RawCull-test). Run them there with
`make releasesharpnesstest`, `make combinedinputstest`, `make combined-review`, and so on.
Its `Docs/ReleaseTests.md` describes model paths, overrides, and result semantics.

## License

RawCull is available under the [MIT License](Licence.MD). The optional AI models retain their respective licences and attribution requirements; see [`ModelAssets/Notices`](ModelAssets/Notices).
