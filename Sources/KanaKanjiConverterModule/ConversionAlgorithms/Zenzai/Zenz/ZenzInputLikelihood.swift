#if Zenzai || ZenzaiCPU
import llama
#endif

public import Foundation
import SwiftUtils

/// How likely the model finds an input reading itself, for callers that compare readings of the same keys (a word typed
/// in Latin letters read as the letters, or as romaji)
enum ZenzInputLikelihood {
    private static let inputTag = "\u{EE00}"
    private static let outputTag = "\u{EE01}"
    private static let contextTag = "\u{EE02}"

    /// The log-probability of `input` after `leftSideContext` (its last 40 characters). Not of the output tag after it:
    /// how likely the input ends there says nothing about how it reads, and the user may still be typing it
    static func logProbability(context: ZenzContext, input: String, leftSideContext: String) -> Float? {
        self.logProbability(context: context, of: input, after: (leftSideContext.isEmpty ? "" : contextTag + String(leftSideContext.suffix(40))) + inputTag)
    }

    /// What the model writes for `input`, a reading in katakana, taking the likeliest token each time, and how likely it
    /// finds that text as written Japanese: put where the text to the left goes, which the model has learned to read. Nil
    /// once `cancellation` calls it off, looked at before each inference
    static func written(context: ZenzContext, input: String, leftSideContext: String, cancellation: ConvertRequestOptions.ZenzaiMode.Cancellation? = nil) -> (text: String, logProbability: Float)? {
        let left = String(leftSideContext.suffix(40))
        let prompt = (left.isEmpty ? "" : contextTag + left) + inputTag + input + outputTag
        var tokens = context.encode(prompt, addBOS: true)
        let count = tokens.count
        let vocabSize = context.vocabSize
        // Written text is never much longer than its reading
        while tokens.count - count < input.count + 8 {
            guard cancellation?.isCancelled != true, let logits = context.evaluationLogits(tokens: tokens, startOffset: tokens.count - 1) else {
                return nil
            }
            var best = 0
            for index in 1 ..< vocabSize where logits[index] > logits[best] {
                best = index
            }
            guard best != Int(context.eosToken) else {
                break
            }
            tokens.append(.init(best))
        }
        let text = context.decodeTokens(Array(tokens.dropFirst(count)))
        guard !text.isEmpty, cancellation?.isCancelled != true, let score = self.logProbability(context: context, of: text, after: contextTag + left) else {
            return nil
        }
        return (text, score)
    }

    /// The log-probability of `input` after `head`
    private static func logProbability(context: ZenzContext, of input: String, after head: String) -> Float? {
        let headTokens = context.encode(head, addBOS: true)
        let tokens = context.encode(head + input, addBOS: true)
        guard tokens.starts(with: headTokens), tokens.count > headTokens.count else {
            return nil
        }
        let startOffset = headTokens.count - 1
        guard let logits = context.evaluationLogits(tokens: tokens, startOffset: startOffset) else {
            return nil
        }
        let vocabSize = context.vocabSize
        var total: Float = 0
        for position in headTokens.count ..< tokens.count {
            // The logits at the position before predict the token at this one
            let base = (position - 1 - startOffset) * vocabSize
            var maxLogit = -Float.infinity
            for index in 0 ..< vocabSize {
                maxLogit = max(maxLogit, logits[base + index])
            }
            var sum: Float = 0
            for index in 0 ..< vocabSize {
                sum += expf(logits[base + index] - maxLogit)
            }
            total += logits[base + Int(tokens[position])] - maxLogit - logf(sum)
        }
        return total
    }
}

extension KanaKanjiConverter {
    /// What the model writes for `input` (a reading in katakana, with letters typed as letters) and how likely it finds that
    /// text as written Japanese (see `ZenzInputLikelihood.written`): がわ reads alike whether it is 側 or a part of a name,
    /// and only the written text tells them apart. Nil without the model, and once `cancellation` calls it off
    public func zenzaiWritten(_ input: String, leftSideContext: String = "", modelURL: URL, cancellation: ConvertRequestOptions.ZenzaiMode.Cancellation? = nil) -> (text: String, logProbability: Float)? {
        self.getScoringModel(modelURL: modelURL)?.written(input, leftSideContext: leftSideContext, cancellation: cancellation)
    }

    /// The log-probability Zenzai gives `input` (a reading in katakana, with letters typed as letters) after
    /// `leftSideContext`: how likely the model finds the reading itself, to compare readings of the same keys (token as
    /// letters, or とけん). Nil without the model. The model may be another than the conversion's: it then scores on the
    /// side, and the conversion keeps its model and its caches
    public func zenzaiInputLogProbability(_ input: String, leftSideContext: String = "", modelURL: URL) -> Float? {
        self.getScoringModel(modelURL: modelURL)?.inputLogProbability(input, leftSideContext: leftSideContext)
    }
}
