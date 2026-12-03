import Testing
@testable import Madobe

@Suite("Viewer prefetch plan")
struct ViewerPrefetchPlanTests {
    @Test("uses the configured forward count while playing a slideshow")
    func slideshowForwardCount() {
        #expect(ViewerPrefetchPlan.forwardCount(isPlaying: true, configured: 3) == 3)
        #expect(ViewerPrefetchPlan.forwardCount(isPlaying: false, configured: 3) == 3)
        #expect(ViewerPrefetchPlan.forwardCount(isPlaying: true, configured: 4) == 4)
    }

    @Test("never disables prefetch with a zero or negative setting")
    func clampsCounts() {
        #expect(ViewerPrefetchPlan.forwardCount(isPlaying: true, configured: 0) == 1)
        #expect(ViewerPrefetchPlan.backwardCount(configured: 0) == 1)
        #expect(ViewerPrefetchPlan.backwardCount(configured: 2) == 2)
    }
}
