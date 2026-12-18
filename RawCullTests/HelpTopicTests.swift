import Foundation
@testable import RawCull
import Testing

@Suite("Help topics")
@MainActor
struct HelpTopicTests {
    private let installed = HelpModelState(clip: .available, sam3: .available, qwen: .available, similarityUsesCLIP: true)

    private func entry(_ title: String, in topic: HelpTopic, _ state: HelpModelState) -> HelpEntry? {
        topic.page(state).sections.flatMap(\.entries).first { $0.title == title }
    }

    @Test(arguments: [
        (HelpContext(mode: .loupe), HelpTopic.sharpness),
        (HelpContext(mode: .grid), .sharpness),
        (HelpContext(mode: .ratedGrid), .sharpness),
        (HelpContext(mode: .similarityGrid), .burstGroups),
        (HelpContext(mode: .similarityGrid, isSearching: true), .search),
        (HelpContext(mode: .comparisonGrid), .sharpness),
        (HelpContext(mode: .comparisonGrid, isBurstOpen: true), .burstReview),
        (HelpContext(mode: .combinedReview), .aiReview),
        (HelpContext(mode: .loupe, showsAIAssessment: true), .burstGroups)
    ])
    func `each view has its topic`(context: HelpContext, topic: HelpTopic) {
        #expect(context.topic == topic)
    }

    @Test func `help follows the view until a topic is chosen`() {
        let navigation = HelpNavigation()
        #expect(navigation.topic(for: HelpContext(mode: .grid)) == .sharpness)
        #expect(navigation.topic(for: HelpContext(mode: .combinedReview)) == .aiReview)
        navigation.choose(.models)
        #expect(!navigation.followsCurrentView)
        #expect(navigation.topic(for: HelpContext(mode: .combinedReview)) == .models)
        navigation.followCurrentView()
        #expect(navigation.topic(for: HelpContext(mode: .grid)) == .sharpness)
    }

    @Test func `similarity names the model in use and why`() {
        #expect(installed.similarityText.contains("uses DataComp CLIP"))
        #expect(HelpModelState().similarityText.contains("not installed"))
        #expect(HelpModelState(clip: .available).similarityText.contains("is off"))
        #expect(HelpModelState(clip: .checking).similarityText.contains("checking"))
        #expect(entry("Grouping", in: .burstGroups, installed)?.models == [.clip])
        #expect(entry("Grouping", in: .burstGroups, HelpModelState())?.models == [.vision])
    }

    @Test func `burst checks name their models`() {
        #expect(entry("Sharpness ranking", in: .burstGroups, installed)?.models == [.vision])
        var outline = installed
        outline.scoresInsideOutline = true
        #expect(entry("Sharpness ranking", in: .burstGroups, outline)?.models == [.sam3])
        #expect(entry("Soft frames", in: .burstGroups, installed)?.models == [.sam3])
        #expect(entry("AI comments", in: .burstGroups, installed)?.models == [.qwen])
    }

    /// Help must not drift from the models the review types use.
    @Test(arguments: ReviewPreset.allCases)
    func `review types name the models they use`(preset: ReviewPreset) throws {
        let keys: [HelpModel: String] = [.sam3: "sam", .clip: "clip", .qwen: "qwen"]
        let models = try #require(entry(String(localized: preset.title), in: .aiReview, installed)).models
        #expect(Set(models.compactMap { keys[$0] }) == preset.usedModels)
    }

    @Test func `Qwen is not available without enough memory`() {
        var small = installed
        small.hasMemoryForQwen = false
        #expect(small.availability(of: .qwen) == .missing)
        #expect(installed.availability(of: .qwen) == .available)
    }

    @Test func `topics have unique entries and a guide page`() {
        for topic in HelpTopic.allCases {
            let titles = topic.page(installed).sections.flatMap(\.entries).map(\.title)
            #expect(Set(titles).count == titles.count)
            #expect(topic.guideURL != nil)
        }
    }
}
