# RawCull 3.5.2 model review: Core AI updates and SAM 3 prompts

> **Status (2 December 2026, 3.5.1 build 472):** Open. Nothing has been built yet. Next: confirm the shipped SAM 3 model's prompt length, then export and qualify a SAM 3-only pack. Move the coreai-models runtime when Apple tags a release.
>
> **Why kept:** It is the current model review and the plan for the 3.5.2 SAM 3 pack.

Reviewed December 2, 2026, against app commit `6f2fc03e` (version 3.5.1, build 472). Source references below are relative to the RawCull repository. This was a review only: no models were converted, no packs were built and no code was changed.

## Summary

1. **Core AI:** `apple/coreai-models` has no tag after `1.0.0` (October 12, 2026), but `main` is 137 commits ahead of the `1.0.0` commit RawCull pins. Only the SAM 3 changes affect RawCull's exported models. The runtime fixes for Qwen arrive with a package update and need no re-export.
2. **Hugging Face sources:** all four pinned revisions are still valid. The only change is two README-only commits on `Qwen/Qwen3-VL-2B-Instruct`.
3. **SAM 3 prompt truncation:** PhotoAIKit's SAM 3 exporter has the bug Apple fixed in coreai-models PR #385. The shipped model has **3 prompt slots**, so every prompt of two or more words reaches SAM 3 incomplete. Qwen proposes the main SAM 3 prompts as 1–3 words, so this affects real use.
4. **Recommendation:** do not rebuild CLIP or Qwen. Rebuild only SAM 3, using an export that keeps the current inputs and computes the attention mask inside the model. That pack works with the current app build, so it can ship without a new RawCull version, provided Apple-hosted packs can be updated on their own (see [Open questions](#open-questions)).
5. Move the coreai-models runtime when Apple tags the next release. At that point Apple's own SAM 3 exporter, with its separate `attention_mask` input, can replace the PhotoAIKit workaround.

## Current pins

| Component | Pin |
|---|---|
| coreai-models (app lockfile) | `1.0.0`, `5de95c6cd29e5e390fb36d87e13b2396668f7974` |
| PhotoAIKit (app lockfile) | `3.1.0`, `26647c62d9933968d92bd00b162290cdd7c78fee`; its `Package.swift` pins coreai-models `exact: "1.0.0"` |
| swift-transformers | `1.4.0` (Apple raised coreai-models to 1.4.0 in PR #555, so no change needed) |
| Core AI modules RawCull imports | `CoreAI`, `CoreAICLIPBackend`, `CoreAILanguageModels`, `CoreAIQwenBackend`, `CoreAISAM`, `CoreAIShared` |

Moving the app to coreai-models `main` requires changing PhotoAIKit first, because PhotoAIKit pins an exact version.

## Core AI changes since 1.0.0

### Affects RawCull

| Area | Change | Action |
|---|---|---|
| SAM 3 export | **PR #385:** the export example used `["dummy"]` without padding, which fixes the prompt at 3 tokens and truncates any prompt longer than about two words. The detector also attended to padding slots, which drowned out short prompts. Fixed by padding to `max_text_seq_len` (32) and adding an `attention_mask` input to export and runtime. | PhotoAIKit's `Tools/export_sam3.py` line 39 still has the old code. See [SAM 3 prompt truncation](#sam-3-prompt-truncation). |
| SAM 3 Lite | **PR #548:** fixes a Neural Engine crash on M2-generation chips in SAM 3 Lite. | None. RawCull ships SAM 3 Full. Relevant only if switching to Lite. |
| Qwen3-VL runtime (`CoreAILM`) | **PR #388:** the vision-language engine was merged into `CoreAISequentialEngine` (the old name remains as a deprecated alias). Vision-language bundles now reject engine variants they cannot run, where the setting used to be ignored. | Check engine selection when the package moves. |
| | **PR #530:** generation stops at the `eos_token_ids` declared in `metadata.json`. | Arrives with the package update. |
| | **PRs #359, #368, #532:** JSON grammar fixes. Whitespace is limited between JSON tokens, and greedy JSON output keeps the schema's property order, so it is repeatable. | Useful for combined review's JSON responses. |
| | **PR #501:** image embeddings are cached when a session reuses an image. | Arrives with the package update. |
| CLIP | **PR #395:** `models/clip/export.py` was deleted and replaced by `coreai.embedding.export clip-vit-b32`, which covers only OpenAI ViT-B/32. | None. The DataComp checkpoint is still exported by PhotoAIKit through OpenCLIP. |
| Exporter Python packages | `main` uses `coreai-core==1.0.0b3`, `coreai-torch==0.4.3`, `coreai-opt==0.4.0`. The recipe in the RawCull AI models documentation pins `1.0.0b2` and `0.4.1`. | Recheck exporter options before any re-export. |

None of the Qwen runtime changes requires re-exporting the Qwen pack.

### Does not affect RawCull

Gemma 4 (export, image input, draft heads, QAT), Qwen3.5 text models (macOS and iOS), speculative decoding, `llm-server` batching and prefix caching, Flux2, Sana, Parakeet, EmbeddingGemma 2, Qwen3-Embedding, SmolLM3, and the FP4/FP8 quantization presets.

## Hugging Face sources

The revisions below are those listed in the RawCull AI models documentation (`techdocrawcull/content/en/docs/ai/rawcullai.md`, section 3).

| Model | Pinned | Current `main` | Change |
|---|---|---|---|
| `laion/CLIP-ViT-B-32-256x256-DataComp-s34B-b86K` | `4afec35` | `4afec35` | None |
| `facebook/sam3` (gated) | `3c879f3` | `3c879f3` | None; last changed November 20, 2025 |
| `Qwen/Qwen3-VL-2B-Instruct` | `78448d7` | `8964489` | Two later commits (October 20 and 23, 2025). A file-list comparison shows only `README.md` changed. The weights are the same. |
| `openai/clip-vit-base-patch32` (tokenizer) | `3d74acf` | `3d74acf` | None |

### Newer model families

None of these is a drop-in update. Each would be a new model with its own export and qualification.

- **SAM 3.1** (`facebook/sam3.1`, March 2026, gated). coreai-models has no recipe for it, so the export would have to come from PhotoAIKit.
- **Qwen3.5** (0.8B, 2B; February 2026) and **Qwen3.6** (27B, 35B-A3B; April 2026) are image-text models on Hugging Face. coreai-models exports Qwen3.5 only as a text model. Its vision-language exporter still lists only `qwen3-vl` (= `Qwen/Qwen3-VL-2B-Instruct`) and Muse-Glimmer-30B, and Gemma 4 E2B/E4B is the only other on-device image option. Qwen3-VL-2B remains Apple's own reference vision-language model.
- **CLIP alternatives:** nothing newer in the ViT-B/32 DataComp line. Apple MobileCLIP2 (August 2025) and SigLIP2 `naflex` (May 2026) are possible replacements, but switching would mean a new model.

### Documentation link check

The link to Apple's vision-language exporter (`python/src/coreai_models/vlm/export.py` on `main`) still works.

## Is rebuilding the packs worth it?

| Pack | Rebuild? | Reason |
|---|---|---|
| CLIP DataComp | No | Source weights unchanged. No relevant exporter fix. |
| Qwen3-VL-2B | No | Source weights unchanged. Improvements are in the Swift runtime and arrive with the package update. |
| SAM 3 | **Yes** | Multi-word prompts are truncated in the current pack (below). |

## SAM 3 prompt truncation

### Where SAM 3 prompts come from

1. **Qwen's suggestions (main path).** In combined review, Qwen returns up to three `concepts`, and each `query` goes to SAM 3 as is. The instruction asks for "a short singular object noun phrase, preferably 1 to 3 words". See [CombinedReviewResponse.swift](../RawCull/Intelligence/CombinedReview/CombinedReviewResponse.swift#L61) and [CombinedReviewLiveBackend.swift](../RawCull/Intelligence/Composition/CombinedReviewLiveBackend.swift#L83). Test fixtures already contain `first bird` and `second bird`.
2. **A fixed `"head"` query** for the head pass. See [CombinedReviewExecution.swift](../RawCull/Intelligence/CombinedReview/Execution/CombinedReviewExecution.swift#L190).
3. **PhotoAIKit's built-in prompts** (`SubjectSegmentationPrompt` in `PhotoAIContracts/SubjectSegmentation.swift`): `subject`, `person`, `bird`, `deer`, `animal`, `car`, `face`, `bird head`, `animal head`.

### Why the model has only 3 prompt slots

- PhotoAIKit's `Tools/export_sam3.py` builds its example input with `processor.tokenizer(["dummy"], return_tensors="pt")` and calls `torch.export.export` without dynamic shapes. `"dummy"` is 3 tokens: start, word, end. The exported `input_ids` input therefore has 3 slots.
- At run time, the PhotoAIKit SAM 3 provider encodes the prompt into 77 slots (`SegmentationParameters.tokenizerContextLength`, default 77).
- The coreai-models 1.0.0 engine (`ImageSegmentationEngine.buildTextTokensNDArray` / `tokenValue`) reads the model's declared length and copies only that many slots, silently dropping the rest.

Caveat: the 3-slot length is inferred from the exporter code. It could not be read from the 1.6 GB `main.mlirb`, and the original export environment no longer exists. The app working at all with 77-slot prompts is consistent with this, because the engine cuts input to the model's declared length. To confirm, log the `input_ids` shape the engine reports when the model loads.

### What the model receives

Tokenized with the shipped tokenizer (`ModelAssets/Release/Models/SAM3/tokenizer/tokenizer.json`):

| Prompt | Tokens | Model sees | Effect |
|---|---|---|---|
| `bird`, `deer`, `head`, `face`, `osprey`, `kingfisher`, `subject`, `person`, `animal`, `car` | 3 | `<sot> word <eot>` | Complete |
| `bird head`, `animal head`, `great egret`, `red fox`, `tree branch`, `first bird` | 4 | `<sot> word word` | Words kept, **no end token** |
| `bird of prey` | 5 | `<sot> bird of` | `prey` lost |
| `car headlight` | 5 | `<sot> car head` | Second word cut |
| `white-tailed eagle` | 6 | `<sot> white -` | The bird is lost entirely |

Two-word prompts keep their words but give the model an input shape it never saw in training, which probably lowers mask quality and scores. Prompts of three or more tokens lose meaning. Fixed single-word prompts are unaffected.

### Interim workaround

Until a new pack ships, the Qwen instruction can ask for a single-word `query` per concept. That stops the truncation but loses detail: `great egret` becomes `egret`.

## Updating only the SAM 3 pack, without a new RawCull build

### Why the current app can run a replacement pack

- **No hash check at run time.** `expectedArchiveSHA256` in [RawCullAIModelDownloadCatalog.swift](../RawCull/Intelligence/ModelManagement/RawCullAIModelDownloadCatalog.swift#L197) is compared only in tests (`ReleaseMetadataTests`, `RawCullAIModelDownloadsTests`). The app installs whatever pack `AssetPackManager` serves ([RawCullAIModelDownloadService.swift](../RawCull/Intelligence/ModelManagement/RawCullAIModelDownloadService.swift#L229)).
- **The engine adapts to the model's prompt length.** A model with 32 slots is filled from the 77-slot prompt with no code change.
- **Padding uses the end token everywhere.** PhotoAIKit's `CoreAIClipTokenizer.encode` (3.1.0) pads with the end token, and so does the engine's `tokenValue`. "Every slot up to and including the first end token is real" holds for every prompt.

### What does not work with the current app

| Option | Works with the current app? | Problem |
|---|---|---|
| Copy Apple's PR #385 export (separate `attention_mask` input) | No | Only coreai-models `main` fills that input. The 1.0.0 engine never sets it, so inference fails. Needs a new app build. |
| Pad to 32 slots without a mask | Yes | The model attends to padding slots, which drowns out short prompts. That would hurt the single-word prompts that are correct today. |
| **Pad to 32 slots and compute the mask inside the model** | **Yes** | Recommended. See below. |

### Recommended export change (PhotoAIKit `Tools/export_sam3.py`)

1. Pad the example prompt: `processor.tokenizer(["dummy"], padding="max_length", max_length=32, return_tensors="pt")`, so the model has 32 prompt slots.
2. Wrap the model so it works out the mask from `input_ids`: mark end tokens, take a cumulative sum, and keep every slot up to and including the first end token. Pass the mask as `attention_mask` to `transformers.Sam3Model`, which accepts one.
3. Keep the inputs (`pixel_values`, `input_ids`) and outputs (`pred_masks`, `pred_boxes`, `pred_logits`, `presence_logits`, `semantic_seg`) exactly as they are now.
4. Run `Tools/select_sam3_asset.py` as before, so the bundle fingerprint is refreshed.

The app keeps sending what it sends today and gets correct results for both one-word and multi-word prompts. Re-export, qualify the result, then upload a new version of the `rawcull-sam3` asset pack.

### Open questions

- **Delivery:** confirm in App Store Connect that a new version of an Apple-hosted asset pack reaches existing app builds, and whether that version needs App Review. This could not be verified from the code.
- **Export:** the in-model mask uses a cumulative-sum step that must survive Apple's converter and run on the Neural Engine. Only a real export will show that.
- **Tests and metadata:** the next RawCull build must update the catalog's `expectedArchiveSHA256` and provenance links (the conversion link still points at coreai-models `bffc38fe`), or the release tests fail. This does not block shipping the pack itself.
- **Cached masks:** the selector refreshes the model fingerprint, so masks saved with the old model should be discarded. Confirm on a test machine.

### Qualification checklist for the new pack

- `input_ids` shape is `[1, 32]` and the input and output names are unchanged.
- One-word prompts (`bird`, `head`, `subject`) give masks and scores at least as good as the current pack.
- Multi-word prompts (`bird head`, `great egret`, `bird of prey`, `white-tailed eagle`) improve against the current pack on the same images.
- `make combinedinputstest` and `make combinedselectiontest` pass with the candidate installed.
- Archive SHA-256, source revision, exporter commit and notices are recorded as described in the RawCull AI models documentation.

## Later: runtime update

When Apple tags the next coreai-models release:

1. Raise the coreai-models pin in PhotoAIKit, then in RawCull.
2. Check Qwen engine selection after PR #388, and confirm the stop-token (PR #530) and JSON grammar changes.
3. Consider moving SAM 3 to Apple's exporter with a separate `attention_mask` input. That needs a matching app build, because older builds cannot fill the new input.
