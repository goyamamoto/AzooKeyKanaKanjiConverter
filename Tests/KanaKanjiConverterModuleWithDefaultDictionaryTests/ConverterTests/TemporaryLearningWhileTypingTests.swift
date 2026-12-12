import Foundation
@testable import KanaKanjiConverterModule
@testable import KanaKanjiConverterModuleWithDefaultDictionary
import XCTest

/// 確定してまだ保存していない学習（短期記憶）が、1 文字ずつ打って変換するときにも候補に出ることを確かめる。
/// 打つたびの変換は、新しく打った文字で終わる語だけを辞書から引く。短期記憶の語がその絞り込みで落ちると、保存する
/// （`commitUpdateLearningData`）までは学習が効かない
final class TemporaryLearningWhileTypingTests: XCTestCase {
    private func requestOptions(memoryDirectoryURL: URL) -> ConvertRequestOptions {
        .init(
            N_best: 10,
            requireJapanesePrediction: .disabled,
            requireEnglishPrediction: .disabled,
            keyboardLanguage: .ja_JP,
            englishCandidateInRoman2KanaInput: true,
            fullWidthRomanCandidate: false,
            halfWidthKanaCandidate: false,
            learningType: .inputAndOutput,
            maxMemoryCount: 100,
            shouldResetMemory: false,
            memoryDirectoryURL: memoryDirectoryURL,
            sharedContainerURL: URL(fileURLWithPath: ""),
            textReplacer: .empty,
            specialCandidateProviders: [],
            metadata: nil
        )
    }

    /// `reading`を 1 文字ずつ打ち、打つたびに変換したときの、最後の変換の候補に含まれる学習から来た語の表記
    private func learnedWordsTypedOneByOne(_ reading: String, converter: KanaKanjiConverter, options: ConvertRequestOptions) -> [String] {
        converter.stopComposition()
        var composingText = ComposingText()
        var results: [Candidate] = []
        for character in reading {
            composingText.insertAtCursorPosition(String(character), inputStyle: .direct)
            results = converter.requestCandidates(composingText, options: options).mainResults
        }
        return results.flatMap { candidate in
            candidate.data.filter { $0.metadata.contains(.isLearned) }.map(\.word)
        }
    }

    func testUnsavedLearningIsFoundWhileTypingOneCharacterAtATime() throws {
        let memory = FileManager.default.temporaryDirectory.appendingPathComponent("temporary-learning-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: memory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: memory) }
        let converter = KanaKanjiConverter.withDefaultDictionary()
        let options = self.requestOptions(memoryDirectoryURL: memory)
        converter.updateLearningConfig(LearningConfig(learningType: .inputAndOutput, maxMemoryCount: 100, memoryURL: memory))

        let name = DicdataElement(word: "透", ruby: "トオル", cid: CIDData.固有名詞.cid, mid: MIDData.一般.mid, value: -5)
        converter.updateLearningData(Candidate(text: "透", value: -5, composingCount: .inputCount(3), lastMid: MIDData.一般.mid, data: [name]))

        // Not saved: only the unsaved learning has the word
        XCTAssertTrue(self.learnedWordsTypedOneByOne("とおる", converter: converter, options: options).contains("透"))
        // A word after it, typed a character at a time as well
        XCTAssertTrue(self.learnedWordsTypedOneByOne("とおるは", converter: converter, options: options).contains("透"))
    }
}
