@testable import KanaKanjiConverterModule
import XCTest

final class ZenzaiRetryTests: XCTestCase {
    private func candidate(_ text: String, _ value: PValue) -> Candidate {
        Candidate(
            text: text,
            value: value,
            composingCount: .surfaceCount(text.count),
            lastMid: MIDData.一般.mid,
            data: [.init(word: text, ruby: "タイショウ", cid: CIDData.固有名詞.cid, mid: MIDData.一般.mid, value: value)]
        )
    }

    private func retry(_ candidates: [Candidate], except reviewed: Int, startingWith prefix: String) -> String? {
        Kana2Kanji.retryIndex(among: candidates, except: reviewed) { $0.text.hasPrefix(prefix) }.map { candidates[$0].text }
    }

    /// たいしょう, the model correcting 対象 to 大…: the dictionary's best of the drafts with 大, wherever it stands
    func testTheBestValuedDraftThatSatisfiesTheCorrectionIsTaken() {
        let drafts = [self.candidate("対象", -9.8), self.candidate("大小", -19.4), self.candidate("大正", -12.5), self.candidate("大賞", -11.7)]
        XCTAssertEqual(self.retry(drafts, except: 0, startingWith: "大"), "大賞")
        // The same drafts as another run listed them
        XCTAssertEqual(self.retry([drafts[0], drafts[2], drafts[3], drafts[1]], except: 0, startingWith: "大"), "大賞")
        XCTAssertEqual(self.retry([drafts[3], drafts[1], drafts[0], drafts[2]], except: 2, startingWith: "大"), "大賞")
    }

    func testTheDraftReviewedIsNotTakenAgain() {
        let drafts = [self.candidate("大賞", -11.7), self.candidate("大正", -12.5)]
        XCTAssertEqual(self.retry(drafts, except: 0, startingWith: "大"), "大正")
    }

    func testNoDraftWhenNoneSatisfiesTheCorrection() {
        let drafts = [self.candidate("対象", -9.8), self.candidate("大賞", -11.7)]
        XCTAssertNil(self.retry(drafts, except: 0, startingWith: "隊"))
        XCTAssertNil(self.retry(drafts, except: 1, startingWith: "大"))
    }

    func testOfDraftsValuedAlikeTheEarlierIsTaken() {
        let drafts = [self.candidate("対象", -9.8), self.candidate("大正", -12.5), self.candidate("大昭", -12.5)]
        XCTAssertEqual(self.retry(drafts, except: 0, startingWith: "大"), "大正")
    }
}
