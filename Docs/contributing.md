# Contributor notes

> **Status (2 December 2026, 3.5.1 build 472):** Current. The `try?` rule is enforced by the SwiftLint rule `try_optional_empty_data_fallback` in `.swiftlint.yml`.
>
> **Why kept:** These are the project's contributor rules, and `.swiftlint.yml` points here.

## Error handling: when `try?` is fine

`try?` is fine for:

- best-effort cleanup (`removeItem`, `close()`) and `Task.sleep`
- decoding optional fields with a default, for format compatibility (`SettingsViewModel`, `BurstAnalysisCache` init)
- validation used as a yes/no check (`(try? admit(...)) != nil`)
- tolerant parsing of model output where a fallback path exists

Everything else uses `do`/`catch` with a `Logger` line, or rethrows.

Never turn a failure into a constant value. `(try? encoder.encode(x)) ?? Data()` makes every
input that fails to encode share one value, for example one cache key for every photo. The
SwiftLint rule `try_optional_empty_data_fallback` in `.swiftlint.yml` rejects that pattern.
