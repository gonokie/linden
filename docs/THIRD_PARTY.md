# Third-party code

Code that Linden includes or adapts from other projects. One entry per source
file or dependency: origin, commit, license, and what was changed.

| Linden file | Origin | License | Changes |
|---|---|---|---|
| `Package.swift` (`LindenModels`) | `ml-explore/mlx-swift-lm` `3.33.0` (`MLXLLM`, `MLXLMCommon`, `MLXGuidedGeneration`, `MLXHuggingFace`) and `huggingface/swift-transformers` `1.4.0` (`Tokenizers`) | MIT / Apache-2.0 | Unmodified SwiftPM dependencies (`FoundationModelsIntegration` trait disabled for macOS 26 SDK compatibility; strictly offline directory loading) |
