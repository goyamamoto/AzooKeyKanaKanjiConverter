@testable import KanaKanjiConverterModule
import XCTest

/// The one budget of each learned word (see `LearnedWordBudgets`), without a model: the lengths of the tokens and the gaps,
/// by which a model prefers another token, are given
final class LearnedWordBudgetsTests: XCTestCase {
    private func word(_ word: String, _ ruby: String, isLearned: Bool = false) -> DicdataElement {
        DicdataElement(word: word, ruby: ruby, cid: CIDData.一般名詞.cid, mid: MIDData.一般.mid, value: -10, metadata: isLearned ? .isLearned : .empty)
    }

    /// The budget of a learned word whose reading has four characters or fewer
    private func budget(rubyCount: Int) -> Float {
        LearnedWordBudgets.scale * logf(Float(rubyCount + 2))
    }

    func testNoBudgetsWithoutALearnedWord() {
        XCTAssertNil(LearnedWordBudgets(data: [self.word("大河に", "タイガニ"), self.word("橋", "ハシ")], tokenByteCounts: [6, 3, 3], textByteCount: 12))
    }

    func testTheBudgetIsAddedOnceHoweverManyTokens() throws {
        let data = [self.word("タイガに", "タイガニ", isLearned: true), self.word("橋", "ハシ")]
        // タイガに as one token, as its four characters, and byte by byte
        for tokens in [[12], [3, 3, 3, 3], Array(repeating: 1, count: 12)] {
            let budgets = try XCTUnwrap(LearnedWordBudgets(data: data, tokenByteCounts: tokens + [3], textByteCount: 15))
            XCTAssertEqual(budgets.total, self.budget(rubyCount: 4))
            XCTAssertEqual(budgets.wordOfToken, Array(repeating: 0, count: tokens.count) + [nil])
        }
    }

    func testGapsSpendTheBudgetAndAgreeingTokensDoNot() throws {
        var budgets = try XCTUnwrap(LearnedWordBudgets(data: [self.word("ウテマ", "ウテマ", isLearned: true)], tokenByteCounts: [3, 3, 3], textByteCount: 9))
        let budget = self.budget(rubyCount: 3)
        // The model agrees with the first token (nothing is spent for it) and prefers others for the next two
        XCTAssertEqual(budgets.left, [budget])
        XCTAssertTrue(budgets.spend(budget / 2, atToken: 1))
        XCTAssertEqual(budgets.left[0], budget / 2, accuracy: 1e-5)
        XCTAssertTrue(budgets.spend(budget / 4, atToken: 2))
        // What was spent does not change what the candidate's probability gets
        XCTAssertEqual(budgets.total, budget)
    }

    func testAWordPastItsBudgetIsCorrected() throws {
        let data = [self.word("眼を", "メヲ", isLearned: true)]
        let budget = self.budget(rubyCount: 2)
        var budgets = try XCTUnwrap(LearnedWordBudgets(data: data, tokenByteCounts: [3, 3], textByteCount: 6))
        // Each gap is within the budget, the two together are not
        XCTAssertTrue(budgets.spend(budget * 0.75, atToken: 0))
        XCTAssertFalse(budgets.spend(budget * 0.75, atToken: 1))
        // A gap of just the budget is within it, and leaves nothing
        budgets = try XCTUnwrap(LearnedWordBudgets(data: data, tokenByteCounts: [3, 3], textByteCount: 6))
        XCTAssertTrue(budgets.spend(budget, atToken: 0))
        XCTAssertFalse(budgets.spend(0.01, atToken: 1))
    }

    func testTwoLearnedWordsHaveSeparateBudgets() throws {
        let data = [self.word("貴社の", "キシャノ", isLearned: true), self.word("記者が", "キシャガ"), self.word("汽車で", "キシャデ", isLearned: true)]
        var budgets = try XCTUnwrap(LearnedWordBudgets(data: data, tokenByteCounts: [6, 3, 6, 3, 6, 3], textByteCount: 27))
        let budget = self.budget(rubyCount: 4)
        XCTAssertEqual(budgets.total, budget * 2)
        XCTAssertEqual(budgets.wordOfToken, [0, 0, nil, nil, 2, 2])
        // The first is past its budget; the word between them has none; the last still has its own
        XCTAssertFalse(budgets.spend(budget * 2, atToken: 0))
        XCTAssertFalse(budgets.spend(0.01, atToken: 2))
        XCTAssertTrue(budgets.spend(budget / 2, atToken: 4))
        XCTAssertEqual(budgets.left[2], budget / 2, accuracy: 1e-5)
    }

    /// The fixed part is taken out of the text before it is judged, but a word it covers in part stays among the words: the
    /// rest of the word is still the learned word, with its whole budget, and the words after it keep their places
    func testAWordAFixedPrefixCoversInPart() throws {
        let fixed = "貴".utf8.count
        let data = ZenzCandidateEvaluator.droppingFixedData([self.word("貴社の", "キシャノ", isLearned: true), self.word("記者", "キシャ")], byteCount: fixed)
        XCTAssertEqual(data.map(\.word), ["貴社の", "記者"])
        var budgets = try XCTUnwrap(LearnedWordBudgets(data: data, tokenByteCounts: [3, 3, 6], textByteCount: "社の記者".utf8.count))
        XCTAssertEqual(budgets.wordOfToken, [0, 0, nil])
        XCTAssertEqual(budgets.total, self.budget(rubyCount: 4))
        XCTAssertTrue(budgets.spend(self.budget(rubyCount: 4), atToken: 0))
    }

    /// A learned word the fixed part covers whole is no longer among the words: no budget
    func testAWordAFixedPrefixCoversWhole() {
        let data = ZenzCandidateEvaluator.droppingFixedData([self.word("貴社の", "キシャノ", isLearned: true), self.word("記者", "キシャ")], byteCount: "貴社の".utf8.count)
        XCTAssertNil(LearnedWordBudgets(data: data, tokenByteCounts: [6], textByteCount: 6))
    }

    /// The addressed prefix and the accepted bytes stay in the text and are not corrected, but the gaps there are spent: a
    /// large one leaves nothing for the rest of the word, which the model may then correct
    func testGapsInAPrefixThatIsNotCheckedAreSpent() throws {
        var budgets = try XCTUnwrap(LearnedWordBudgets(data: [self.word("貴社の", "キシャノ", isLearned: true)], tokenByteCounts: [3, 3, 3], textByteCount: 9))
        _ = budgets.spend(self.budget(rubyCount: 4) * 3, atToken: 0)
        XCTAssertFalse(budgets.spend(0.01, atToken: 1))
    }

    /// What the text for the model has after the candidate (an alignment separator) belongs to no word
    func testATokenPastTheWordsHasNoBudget() throws {
        var budgets = try XCTUnwrap(LearnedWordBudgets(data: [self.word("橋", "ハシ", isLearned: true)], tokenByteCounts: [3, 3], textByteCount: 3))
        XCTAssertEqual(budgets.wordOfToken, [0, nil])
        XCTAssertFalse(budgets.spend(0.01, atToken: 1))
        XCTAssertFalse(budgets.spend(0.01, atToken: 5))
    }
}
