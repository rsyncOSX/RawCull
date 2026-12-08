# Plan: burst evidence on Close Up cards (steps 1–2)

Scope for 3.5.2, from rank 2 of the New Features plan. Steps 3 (subject region
proposals) and 4 (Close Up shortlist to Review) are out of scope.

Goal: every Close Up card in the burst workspace shows the measurements behind
the burst recommendation, with where they come from, and the recommended frame
says why it was picked. Values that cannot be compared are withheld with a
reason. Nothing here changes ratings, rankings, caches or XMP.

## Mockup

![Close Up evidence mockup](burst-evidence-mockup.svg)

The left column is the Close Up panel at its real 304 pt width with two cards:
the recommended frame (green, with a Why block and a note that the card shows
a different render than the one scored) and the second-best frame (AF point
missing, with a caution). The right column shows the other states: a reference
frame from another burst with withheld values, your own manual pick with the
algorithm's pick as a secondary line, and a card with stale, loading, failed
and missing values. Frame names and numbers are illustrative.

### Integrated in the burst workspace

![Close Up evidence in the burst workspace](burst-evidence-integrated-mockup.svg)

The same burst workspace window as today (Moskus · Burst 08, three frames,
one Close Up on DSC07124). Only the Close Up card changes; the toolbar, the
evidence shelf over the image, the subject thumbnails, the Close Up controls,
the crop and the filmstrip stay as they are. The purple markers show the new
parts:

1. **Badge** beside "Current": Recommended, Second best, Your pick or Other
   burst, with the burst confidence.
2. **Evidence block** of four one-line rows (whole-frame sharpness,
   burst-relative sharpness with rank, Best Frame score with the lead over the
   runner-up, AF point recorded but not measured) and one provenance line.
   Region and source details go in help text. This is the compact form of the
   cards in the mockup above, chosen to meet the card height limit in Risks.
3. **Why**, on the recommended and second-best cards only: the lead, at most
   one caution, and the whole-frame limit.

With one Close Up, the card grows by about 95 pt and the crop moves down by
that much. The panel already scrolls, so nothing is clipped, but the crop
starts lower on a 900 pt window. If that is a problem on TestFlight, collapse
the evidence block to the badge and a disclosure.

## What exists today

| Piece | Where | What it gives |
| --- | --- | --- |
| Close Up cards | `PhotoEvidenceKit/Sources/PhotoEvidenceUI/CloseUpPanel.swift` (`CloseUpCard`) | Crop, manual region, zoom, render source label and size, AF button with an availability reason. No measurements |
| Close Up host | `RawCull/Views/ComparisonGridView/BurstCloseUpsView.swift`, built in `BurstCullingWorkspaceView.swift:183` | Passes URLs, AF points (`FileItem.afFocusNormalized`, already oriented), render source |
| Ranking | `RawCullCore/Sources/RawCullCore/BurstRankingEngine.swift` | Per candidate: `overallScore`, `sharpnessComponent`, `burstRelativeSharpnessComponent`, `focusPointComponent`, `saliencyComponent`, `metadataComponent`, `reasons`, `cautions`. Per burst: `confidence`, `recommendedFileID`, `secondBestFileID`, `reasons`, `cautions` |
| Score provenance | `SharpnessScoringSignature` in `Intelligence/Persistence/BurstAnalysisCache.swift` | Catalog-wide: `analysisDescriptor` (algorithm version 8), `scoringSource` (embedded preview or RAW demosaic), `thumbnailMaxPixelSize`, `inputPipelineVersion` |
| Evidence shelf | `Views/ComparisonGridView/BurstEvidenceShelf.swift` | Normalized sharpness and Best Frame score for the selected frame only |
| Subject-mask Focus check | `Intelligence/SubjectMasks/SubjectMaskFocusScorer.swift` (`SubjectMaskFocusEvidence`) | Rich evidence (mask coverage, AF inside mask, scorer version) but only inside a Review run, not cached per burst frame |

Findings that shape the plan:

1. **Sharpness scores carry no per-file provenance.** `sharpnessScores` is
   `[UUID: Float]`; source, render size and algorithm live in one catalog-wide
   signature. The card can state provenance only by reading that signature.
2. **`focusPointComponent` is not an AF measurement.** It is 0.70 when an AF
   point exists and 0.45 when not (`BurstRankingEngine.swift:133`). It only
   records that an AF point exists.
3. **The scorer region is not the Close Up region.** *Corrected during
   implementation:* the stored sharpness score is PhotoAnalysisKit's
   `focusRatio` (`RawCullPhotoAnalysisAdapter.rankingScore`), measured around
   the recorded AF point when there is one, else on the winning salient region,
   else on the inner frame (`FocusMaskEngine+Scoring.swift`, `focusRatioRegion`).
   RawCull passes `FileItem.afFocusNormalized` to the scorer. So the card says
   "measured around the AF point" when an AF point exists, and "main subject
   area" when not. It is still never the Close Up crop, and the card says so.
   The first draft's "whole frame" and "AF point recorded, not measured"
   wording would have been wrong.
4. **Close Up renders and scoring can use different sources.** Close Up can
   show the developed RAW while scores came from the embedded preview, or the
   reverse.
5. **Focus check evidence is out of reach for now.** It exists only per Review
   run. Showing it on cards needs a cache; leave it for step 4.

## Step 1: evidence on each card

### 1a. Evidence model (RawCull, pure, testable)

New file `RawCull/Intelligence/BurstAnalysis/BurstFrameEvidence.swift`:

```swift
nonisolated struct BurstFrameEvidence: Equatable, Sendable {
    enum Availability: Equatable, Sendable {
        case available
        case missing(reason: String)   // never scored, no AF metadata
        case loading                   // analysis running
        case failed(reason: String)
        case stale(reason: String)     // signature or file revision changed
        case withheld(reason: String)  // set in step 2
    }
    struct Value: Equatable, Sendable {
        let title: String              // "Normalized sharpness"
        let value: Float?
        let availability: Availability
        let source: String             // "Embedded preview · 1024 px · sharpness v8"
        let region: String             // "Around the recorded AF point"
    }
    let fileID: UUID
    let rank: Int?                     // position in the burst order
    let isRecommended: Bool
    let isSecondBest: Bool
    let sharpness: Value
    let burstRelativeSharpness: Value
    let afPoint: Value                 // recorded, not measured
    let overall: Value                 // Best Frame score
    let reasons: [String]
    let cautions: [String]
}
```

`BurstFrameEvidenceBuilder.evidence(for:in:signature:currentSignature:progress:)`
builds it from `BurstAnalysisResult`, `BurstCandidateScore`, the stored and
current `SharpnessScoringSignature`, and `BurstAnalysisProgress`:

- `loading` while `progress.step` is `.scoringSharpness` or `.ranking`.
- `stale` when the stored signature differs from the current one (source,
  descriptor, thumbnail size or input pipeline version), with the field named.
- `missing` when the candidate has no score (`cautions` contains
  "Sharpness missing") or no AF point.
- `failed` when the analysis failed for the burst (check how the coordinator
  reports this today; if it does not, leave the case unused).

### 1b. A host slot in PhotoEvidenceKit

`CloseUpPanel` knows nothing about RawCull. Add a generic slot rather than
RawCull types:

- `PhotoEvidenceContracts`: `CloseUpEvidenceLine` (title, value text,
  detail text, state: `.available/.missing/.loading/.failed/.stale/.withheld`,
  help text) and `CloseUpFrameEvidence` (badge such as "Recommended",
  `[CloseUpEvidenceLine]`, optional explanation lines).
- `CloseUpPanel.init` gains `evidence: [URL: CloseUpFrameEvidence] = [:]`.
  Default empty keeps other hosts and tests working.
- `CloseUpCard` shows a compact evidence block under the header: badge, then
  one line per value with state styling (secondary text and an SF Symbol for
  missing, loading, stale, withheld). Help text carries source and region.
- Bump PhotoEvidenceKit's version and changelog; add a snapshot-free unit test
  for the line formatting if the package has a test target.

### 1c. Wire it up

- `BurstCullingWorkspaceView` already has `analysis` and the sharpness model;
  map `closeUpFiles` to `BurstFrameEvidence`, then to `CloseUpFrameEvidence`,
  and pass it through `BurstCloseUpsView` to `CloseUpPanel`.
- Each line's source says when the Close Up render differs from the scoring
  source, for example "Scored on embedded preview; shown as developed RAW".
- Keep `BurstEvidenceShelf` as it is for the selected frame; consider reusing
  the builder there later.

## Step 2: comparability and an explained recommendation

### 2a. Comparability rules

`BurstEvidenceComparability.compare(_ frames: [BurstFrameEvidence], ...)` runs
over the frames shown together and withholds a value on every card when it
cannot be compared, with one reason:

| Rule | Withhold | Reason shown |
| --- | --- | --- |
| Frames come from different bursts | Burst-relative sharpness, rank, Best Frame score | "Frames are from different bursts; burst-relative values do not compare" |
| Stored signature differs from current, or frames scored under different signatures | Sharpness, burst-relative, Best Frame score | "Scored with different settings (source / algorithm / size)" |
| A frame's file revision changed after scoring | That frame's values | "File changed after scoring" |
| One frame has no score | Not withheld on the others; that card shows missing | — |
| Reference frame (Close Up `model.reference`) outside the burst | Burst-relative values on the reference | "Reference is outside this burst" |

Normalized sharpness across bursts is comparable only when the signature is the
same and `maxScore` is catalog-wide. *Confirmed:* `SharpnessScoringModel.rankBursts`
passes each burst's own sharpest score as `maxScore`, so normalized sharpness is
burst-relative too and is withheld across bursts with the other values.

### 2b. Explanation for the recommended frame

`BurstRecommendationExplanation.make(result:candidates:)` turns existing data
into short sentences on the recommended card, and a one-line contrast on the
second-best card:

- Lead: "Recommended: sharpest by 0.14 over DSC07118" from the
  `overallScore` gap and the sharpness components.
- Confidence: `BurstDecisionConfidence.title` with the result `cautions`
  ("Top two are close", "Exposure or metadata changed").
- Limits, always shown: "Sharpness is measured around the AF point, not on this
  Close-up region", or "on the main subject area" when no AF point exists (see
  finding 3).
- Manual override: when `reviewState == .manualWinnerOverride`, say "Your pick"
  and show the algorithm's pick as a secondary line. Never reorder or rate.

Wording rules: no "best photo", no claims about eyes, no merged AI verdict. Qwen
burst assessment marks stay where they are and are not folded into the
explanation.

## Tests

- `BurstFrameEvidenceTests`: each availability state from fixture results;
  stale per signature field; missing score and missing AF.
- `BurstEvidenceComparabilityTests`: every rule in the table, plus the
  reference-outside-burst case.
- `BurstRecommendationExplanationTests`: high, medium and low confidence;
  close top two; manual override; no AF.
- Existing `BurstCloseUpTests` and `BurstFrameMarksTests` must pass unchanged.
- Manual check on TestFlight: the bird burst with a sharp background and a soft
  bird. Confirm the explanation states the whole-frame limit and does not
  present the background as subject sharpness.

## Order of work

1. `BurstFrameEvidence` and builder, with tests.
2. PhotoEvidenceKit evidence slot, version bump.
3. Wiring in `BurstCullingWorkspaceView` and `BurstCloseUpsView`.
4. Comparability rules, with tests.
5. Recommendation explanation, with tests.
6. Docs: Close Up and Burst Groups pages; mark rank 2 steps 1–2 in New Features.

## Risks

- **Card height.** The panel is 304 pt wide; keep evidence to four lines and
  move detail into help text.
- **Over-claiming.** The main risk is wording that implies subject or AF
  sharpness. Review every string against findings 2 and 3.
- **Package churn late in a TestFlight cycle.** The PhotoEvidenceKit change is
  additive with a default argument; tag it before wiring RawCull.

## Status (3.5.2)

Implemented on `version-3.5.2`:

- `RawCull/Intelligence/BurstAnalysis/BurstFrameEvidence.swift`: evidence model
  and builder (loading, stale per signature field, missing score, missing AF,
  frame outside an analysed burst). `failed` is unused: the coordinator does not
  report per-burst failures.
- `BurstEvidenceComparability.swift`: every rule in the table. The
  "file changed after scoring" rule takes `changedFileIDs`, but no per-file
  scoring revision is recorded in memory yet, so the workspace passes none.
- `BurstRecommendationExplanation.swift`: lead, one caution, the region limit,
  the second-best contrast and the manual override lines.
- `Views/ComparisonGridView/BurstCloseUpEvidence.swift`: maps to the
  PhotoEvidenceKit slot; rows keep a short label, full reasons and region go in
  help text, and a withheld card shows the full reason once under Why.
- PhotoEvidenceKit `version-1.1.6` branch: `CloseUpFrameEvidence`,
  `CloseUpEvidenceLine`, `CloseUpPanel(evidence:)`. Needs tagging and the
  project's package pin moving from 1.1.5 before RawCull builds from a clean
  checkout.
- Tests: `BurstFrameEvidenceTests`, `BurstEvidenceComparabilityTests`,
  `BurstRecommendationExplanationTests`, and `CloseUpEvidenceTests` in the package.

Not done: the user docs (Close Up, Burst Groups, New Features) live in the
DocsyDocs repository; the TestFlight check with the bird burst.
