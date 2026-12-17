import CryptoKit
import Foundation

/// Hashes of the files in the released model archives, and the check that a
/// downloaded model matches them. Update them with `expectedArchiveSHA256`.
nonisolated enum RawCullAIModelFileHashes {
    static let clipDataComp = [
        "ViT-B-32-256-datacomp_s34b_b86k_float16_static.aimodel/main.hash": "7f5049506ec91025596aa3b453a35ac84b072494128f927d28c4908c5035c8f7",
        "ViT-B-32-256-datacomp_s34b_b86k_float16_static.aimodel/main.mlirb": "41596f6f7a9f8f8d1171b0056f4e3a90902ef88d73303713ab3bed4847b6266d",
        "ViT-B-32-256-datacomp_s34b_b86k_float16_static.aimodel/metadata.json": "70f324a64dfe40a2d3956b710fe81cc6fe81033112315d8cd801a03c0986ef48",
        "metadata.json": "d6ccb58bd7bfe2cbe917a9dd25addd20c17d3492a1581920c981b2ea6f650bdd",
        "tokenizer/merges.txt": "9fd691f7c8039210e0fced15865466c65820d09b63988b0174bfe25de299051a",
        "tokenizer/special_tokens_map.json": "2cdb3b8331a60c92fc1e55a13e9fd61fd2293c5a51275fdcccd62b780052530e",
        "tokenizer/tokenizer.json": "6d9109cc838977f3ca94a379eec36aecc7c807e1785cd729660ca2fc0171fb35",
        "tokenizer/tokenizer_config.json": "39bae5313c2da6467866dee758e754d69f0e302a875027b142531cb9c51c7c28",
        "tokenizer/vocab.json": "5047b556ce86ccaf6aa22b3ffccfc52d391ea4accdab9c2f2407da5b742d4363"
    ]

    static let sam3 = [
        "metadata.json": "47abbbcd493d8e31b6d6232f9a1b84367a5977bfb18dd48f8486b9e02c5acb83",
        "sam3_float16.aimodel/main.hash": "7ad85255f2ff5d49b93d8012a03147f76d2ff166c80f4872a41289b32cf8c0d1",
        "sam3_float16.aimodel/main.mlirb": "43a9b88e40d193f5a6608a7fee536a78f4ba4ec5d95f1eb24db03031630f0a31",
        "sam3_float16.aimodel/metadata.json": "b0e24d438610dbe7a9188e7c265b1d165d583f887e2f0ac3186cce9c069c4a67",
        "tokenizer/tokenizer.json": "6d9109cc838977f3ca94a379eec36aecc7c807e1785cd729660ca2fc0171fb35",
        "tokenizer/tokenizer_config.json": "ba2f20c87f2db0090a796af4c19ad0bbba24163909ff416c421488d650bc85f5"
    ]

    static let qwen3VL2B = [
        "embed.aimodel/main.hash": "e13bf911bddac8c4883bc6996ccab4b80460ccc36169a5ad987726dc2f01b6b5",
        "embed.aimodel/main.mlirb": "0ea016ee6948565cc3955f1c6175959a41ec7240aef92b916045a1da526e425a",
        "embed.aimodel/metadata.json": "ebb391a40266c415719a5e0a3e2c1661653ff4f89cc8f9750faa23510fc56c9b",
        "metadata.json": "2700bbe2e66e1c7ae281d7bdc0ad47e99670ef1a8141e71a76f15015635c402e",
        "qwen3_vl_2b.aimodel/main.hash": "77f656de0a9f0545335160063f40a6555a4e741ee30f7961df4cd893b00989fb",
        "qwen3_vl_2b.aimodel/main.mlirb": "270c0447e6e1dc8e43ca55b99b4b7dd6832127cef1e12f6cd5507c6cb5dcf4c7",
        "qwen3_vl_2b.aimodel/metadata.json": "8e3ac598f75df36e2fd4462472f47e7170fd21e7baccf7a70332e83ec248fdde",
        "tokenizer/chat_template.jinja": "3636d0f0bd6bef02654cdffdc447b79cb2cef8ab02cc75267345946291a489e4",
        "tokenizer/tokenizer.json": "be75606093db2094d7cd20f3c2f385c212750648bd6ea4fb2bf507a6a4c55506",
        "tokenizer/tokenizer_config.json": "928c3c44a7d2168cede835051a5f630c22b9ef4c6f6bd672d2ba8677af2343b3",
        "vision.aimodel/main.hash": "1126fe1d3b260ee68da08f6a68619702575ceb8b633d933df4c82d36d9ec2bf1",
        "vision.aimodel/main.mlirb": "bc52138936a87df59711b6a45007d9bf0c1f834ddcc9f4fc0c1197fde2960099",
        "vision.aimodel/metadata.json": "bd854862cd387f3a1e1dcd89b97380a72614b91458ad8dd070cf9a28993bb758"
    ]

    /// Whether every expected file is in `directory` with its expected hash.
    /// Extra files are ignored. An unreadable file counts as a mismatch.
    @concurrent
    static func matches(_ expected: [String: String], in directory: URL) async throws -> Bool {
        for (path, hash) in expected {
            guard let actual = try sha256(of: directory.appendingPathComponent(path)), actual == hash else { return false }
        }
        return true
    }

    private static func sha256(of url: URL) throws -> String? {
        guard let file = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? file.close() }
        var hasher = SHA256()
        do {
            while try autoreleasepool(invoking: {
                try Task.checkCancellation()
                guard let chunk = try file.read(upToCount: 8 * 1024 * 1024), !chunk.isEmpty else { return false }
                hasher.update(data: chunk)
                return true
            }) {}
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return nil
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
