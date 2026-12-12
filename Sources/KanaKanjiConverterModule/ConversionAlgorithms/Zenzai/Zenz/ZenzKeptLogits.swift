/// Which rows of the last evaluation's logits the next evaluation takes over.
///
/// An evaluation gets a row of the vocabulary for each position from its start (the end of the prompt) on. A position's
/// row depends on the tokens up to that position only, so an evaluation that begins with the same tokens as the last
/// one (another candidate for the same input, which is what a correction of the first asks about) needs to compute only
/// the positions after what the two share.
struct ZenzKeptLogits: Equatable {
    /// How many rows are taken over, from the evaluation's first row on
    var rowCount: Int
    /// Where the first of them is among the last evaluation's rows
    var rowOffset: Int

    static let none = ZenzKeptLogits(rowCount: 0, rowOffset: 0)

    /// - Parameters:
    ///   - previousTokens: the tokens of the last evaluation, whose rows are kept from `previousStart`
    ///   - tokens: the tokens of this evaluation, which needs rows from `start`
    static func plan<Token: Equatable>(previousTokens: [Token], previousStart: Int, tokens: [Token], start: Int) -> ZenzKeptLogits {
        var shared = 0
        while shared < previousTokens.count, shared < tokens.count, previousTokens[shared] == tokens[shared] {
            shared += 1
        }
        // The rows of the positions before `shared` are the same. They are of use when they reach into what this
        // evaluation needs, and are there when the last evaluation kept them from that position
        guard 0 <= previousStart, previousStart <= start, start < shared else {
            return .none
        }
        return ZenzKeptLogits(rowCount: shared - start, rowOffset: start - previousStart)
    }
}
