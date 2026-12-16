@testable import KanaKanjiConverterModule
import XCTest

final class LatticeTests: XCTestCase {
    func sequentialInput(_ composingText: inout ComposingText, sequence: String, inputStyle: InputStyle) {
        for char in sequence {
            composingText.insertAtCursorPosition(String(char), inputStyle: inputStyle)
        }
    }

    func testDualIndexMap() throws {
        // ローマ字
        do {
            var c = ComposingText()
            sequentialInput(&c, sequence: "kyakkansi", inputStyle: .roman2kana)
            let latticeDualIndexMap = LatticeDualIndexMap(c)
            let indices = Array(latticeDualIndexMap.indices(inputCount: c.input.count, surfaceCount: c.convertTarget.count))
            XCTAssertEqual(indices[0], .bothIndex(inputIndex: 0, surfaceIndex: 0))     // ""
            XCTAssertEqual(indices[1], .inputIndex(1))     // k
            XCTAssertEqual(indices[2], .inputIndex(2))     // ky
            XCTAssertEqual(indices[3], .surfaceIndex(1))     // "きゃ"
            XCTAssertEqual(indices[4], .bothIndex(inputIndex: 3, surfaceIndex: 2))  // きゃ
            XCTAssertEqual(indices[5], .inputIndex(4))  // kyak
            XCTAssertEqual(indices[6], .inputIndex(5))  // kyakk
            XCTAssertEqual(indices[7], .surfaceIndex(3))  // きゃっ
            XCTAssertEqual(indices[8], .bothIndex(inputIndex: 6, surfaceIndex: 4))  // きゃっか
            XCTAssertEqual(indices[9], .inputIndex(7))  // kyakkan
            XCTAssertEqual(indices[10], .inputIndex(8))  // kyakkans
            XCTAssertEqual(indices[11], .surfaceIndex(5))  // きゃっかん
            XCTAssertEqual(indices.count, 12)  // 末尾は取り扱わない
        }
        // ローマ字
        do {
            var c = ComposingText()
            sequentialInput(&c, sequence: "kan", inputStyle: .roman2kana)
            c.insertAtCursorPosition([.init(piece: .compositionSeparator, inputStyle: .roman2kana)])
            let latticeDualIndexMap = LatticeDualIndexMap(c)
            let indices = Array(latticeDualIndexMap.indices(inputCount: c.input.count, surfaceCount: c.convertTarget.count))
            XCTAssertEqual(indices[0], .bothIndex(inputIndex: 0, surfaceIndex: 0))     // ""
            XCTAssertEqual(indices[1], .inputIndex(1))     // k
            XCTAssertEqual(indices[2], .bothIndex(inputIndex: 2, surfaceIndex: 1))     // ka
            XCTAssertEqual(indices[3], .inputIndex(3))     // "kan"
            XCTAssertEqual(indices.count, 4)  // 末尾は取り扱わない
        }
        // ローマ字
        do {
            var c = ComposingText()
            sequentialInput(&c, sequence: "kan", inputStyle: .roman2kana)
            c.insertAtCursorPosition([.init(piece: .compositionSeparator, inputStyle: .roman2kana)])
            sequentialInput(&c, sequence: "i", inputStyle: .roman2kana)
            let latticeDualIndexMap = LatticeDualIndexMap(c)
            let indices = Array(latticeDualIndexMap.indices(inputCount: c.input.count, surfaceCount: c.convertTarget.count))
            XCTAssertEqual(indices[0], .bothIndex(inputIndex: 0, surfaceIndex: 0))     // ""
            XCTAssertEqual(indices[1], .inputIndex(1))     // k
            XCTAssertEqual(indices[2], .bothIndex(inputIndex: 2, surfaceIndex: 1))     // ka
            XCTAssertEqual(indices[3], .inputIndex(3))     // "kan"
            XCTAssertEqual(indices[4], .bothIndex(inputIndex: 4, surfaceIndex: 2))     // "かん"
            XCTAssertEqual(indices.count, 5)  // 末尾は取り扱わない
        }
        // ローマ字
        do {
            InputStyleManager.registerInputStyle(table: InputTable(baseMapping: [
                [.piece(.character("k")), .piece(.character("i"))]: [],
                [.piece(.character("a"))]: [.character("あ")]
            ] as Dictionary), for: "test")
            var c = ComposingText()
            sequentialInput(&c, sequence: "ki", inputStyle: .mapped(id: .tableName("test")))
            XCTAssertEqual(c.convertTarget, "")
            XCTAssertEqual(c.input.count, 2)
            do {
                let latticeDualIndexMap = LatticeDualIndexMap(c)
                let indices = Array(latticeDualIndexMap.indices(inputCount: c.input.count, surfaceCount: c.convertTarget.count))
                XCTAssertEqual(indices[0], .inputIndex(0))     // "k-"
                XCTAssertEqual(indices[1], .inputIndex(1))     // "i-"
                XCTAssertEqual(indices.count, 2)  // 末尾は取り扱わない
            }
            sequentialInput(&c, sequence: "a", inputStyle: .mapped(id: .tableName("test")))
            XCTAssertEqual(c.convertTarget, "あ")
            XCTAssertEqual(c.input.count, 3)
            do {
                let latticeDualIndexMap = LatticeDualIndexMap(c)
                let map = c.inputIndexToSurfaceIndexMap()
                XCTAssertEqual(map[0], 0)     // ""
                XCTAssertEqual(map[1], 1)     // a-
                XCTAssertEqual(map[2], nil)     // a-
                XCTAssertEqual(map.count, 3)  // 末尾は取り扱わない
                let indices = Array(latticeDualIndexMap.indices(inputCount: c.input.count, surfaceCount: c.convertTarget.count))
                XCTAssertEqual(indices[0], .bothIndex(inputIndex: 0, surfaceIndex: 0))     // ""
                XCTAssertEqual(indices[1], .inputIndex(1))     // a-
                XCTAssertEqual(indices[2], .inputIndex(2))     // a-
                XCTAssertEqual(indices.count, 3)  // 末尾は取り扱わない
            }
        }
    }

    func testBoundaryIsCrossedOnlyByWordsThatRunAcrossIt() throws {
        var text = ComposingText()
        text.insertAtCursorPosition("guntominkan", inputStyle: .roman2kana)
        XCTAssertNil(LatticeBoundary(cursorOf: text))
        _ = text.moveCursorFromCursorPosition(count: 3 - text.convertTarget.count)
        let boundary = try XCTUnwrap(LatticeBoundary(cursorOf: text))
        XCTAssertFalse(boundary.isCrossed(by: .surface(from: 0, to: 3)))
        XCTAssertFalse(boundary.isCrossed(by: .surface(from: 3, to: 5)))
        XCTAssertTrue(boundary.isCrossed(by: .surface(from: 2, to: 4)))
        XCTAssertFalse(boundary.isCrossed(by: .input(from: 0, to: 5)))
        XCTAssertTrue(boundary.isCrossed(by: .input(from: 3, to: 7)))
    }

    func testSentenceHeadIsPutBeforeTheQuestionAndTakenOffTheAnswer() throws {
        XCTAssertNil(Kana2Kanji.SentenceHead([]))
        let head = try XCTUnwrap(Kana2Kanji.SentenceHead([DicdataElement(word: "軍と", ruby: "グント", cid: 0, mid: 0, value: 0)]))
        XCTAssertEqual(head.reading(before: "みんかん"), "グントみんかん")
        let constraint = head.joined(to: Kana2Kanji.PrefixConstraint(Array("民".utf8)))
        XCTAssertEqual(String(decoding: constraint.constraint, as: UTF8.self), "軍と民")
        XCTAssertEqual(constraint.acceptedByteCount, "軍と".utf8.count)
        XCTAssertEqual(head.removed(from: .fixRequired(prefixConstraint: Array("軍と民間".utf8), likelihood: nil)), .fixRequired(prefixConstraint: Array("民間".utf8), likelihood: nil))
        XCTAssertEqual(head.removed(from: .wholeResult("軍と民間")), .wholeResult("民間"))
    }
}
