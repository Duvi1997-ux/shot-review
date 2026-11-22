import ShotReviewCore
import Testing

@Suite("ShotReviewCore M0 Smoke Tests")
struct ShotReviewCoreTests {
    @Test("Metadata constants match Shot Review specification")
    func metadataConstants() {
        #expect(ShotReviewInfo.version == "1.0.0")
        #expect(ShotReviewInfo.bundleID == "com.duvanprieto.shotreview")
        #expect(ShotReviewInfo.appName == "Shot Review")
        #expect(ShotReviewInfo.urlScheme == "shotreview")
    }
}
