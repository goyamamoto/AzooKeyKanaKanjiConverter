@testable import KanaKanjiConverterModule
import XCTest

final class ZenzKeptLogitsTests: XCTestCase {
    private func plan(_ previous: [Int32], from previousStart: Int, _ tokens: [Int32], from start: Int) -> ZenzKeptLogits {
        ZenzKeptLogits.plan(previousTokens: previous, previousStart: previousStart, tokens: tokens, start: start)
    }

    func testNothingIsKeptWithoutALastEvaluation() {
        XCTAssertEqual(self.plan([], from: 0, [1, 2, 3, 4], from: 2), .none)
    }

    // Prompt 1 2 3 (the rows start at its last token), candidates 10 11 12 13 and 10 11 20 21
    func testAnotherCandidateForTheSamePromptKeepsTheRowsOfWhatItShares() {
        let kept = self.plan([1, 2, 3, 10, 11, 12, 13], from: 2, [1, 2, 3, 10, 11, 20, 21], from: 2)
        // Positions 2, 3 and 4: the row of position 4 says what follows 11, which is where the two part
        XCTAssertEqual(kept, ZenzKeptLogits(rowCount: 3, rowOffset: 0))
    }

    func testTheSameTokensKeepEveryRow() {
        XCTAssertEqual(self.plan([1, 2, 3, 10, 11], from: 2, [1, 2, 3, 10, 11], from: 2), ZenzKeptLogits(rowCount: 3, rowOffset: 0))
    }

    func testAShorterCandidateKeepsTheRowsItHas() {
        XCTAssertEqual(self.plan([1, 2, 3, 10, 11, 12], from: 2, [1, 2, 3, 10], from: 2), ZenzKeptLogits(rowCount: 2, rowOffset: 0))
    }

    // A key more: the reading in the prompt grew, so the tokens part inside the prompt, before the rows begin
    func testAChangedPromptKeepsNothing() {
        XCTAssertEqual(self.plan([1, 2, 3, 10, 11], from: 2, [1, 2, 4, 3, 10, 11], from: 3), .none)
    }

    func testRowsNeededFromALaterPositionAreTakenFromWhereTheyAre() {
        XCTAssertEqual(self.plan([1, 2, 3, 10, 11], from: 2, [1, 2, 3, 10, 11], from: 4), ZenzKeptLogits(rowCount: 1, rowOffset: 2))
    }

    func testRowsThatWereNotKeptFromThatPositionAreNotThere() {
        // The last evaluation kept its rows from position 4; this one needs them from 2
        XCTAssertEqual(self.plan([1, 2, 3, 10, 11, 12], from: 4, [1, 2, 3, 10, 11, 12], from: 2), .none)
    }

    func testTheRowsShareNothingWhenTheFirstNeededPositionDiffers() {
        XCTAssertEqual(self.plan([1, 2, 3, 10], from: 2, [1, 2, 9, 10], from: 2), .none)
    }
}
