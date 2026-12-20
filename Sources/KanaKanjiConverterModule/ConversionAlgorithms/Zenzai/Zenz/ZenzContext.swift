#if Zenzai || ZenzaiCPU
// Zenzai/ZenzaiCPU が有効でない場合、llama-mock.swift の実装が利用される
import llama
#endif
#if canImport(Darwin)
import Darwin
#endif
#if os(Linux)
import Glibc
#endif

import Algorithms
import Foundation
import SwiftUtils

enum ZenzError: LocalizedError {
    case couldNotLoadModel(path: String)
    case couldNotLoadContext
    case couldNotLoadVocab

    var errorDescription: String? {
        switch self {
        case .couldNotLoadContext: return "failed to load context"
        case .couldNotLoadModel(path: let path): return "could not load model weight at \(path)"
        case .couldNotLoadVocab: return "failed to load vocab"
        }
    }
}

/// llama.cpp のバックエンドはプロセス単位で一度だけ初期化する。
///
/// `llama_backend_free()` は現在 MPI 用の後始末にしか使われないため、モデルや
/// コンテキストより先に解放される可能性があるプロセス終了時の明示解放は行わない。
private enum ZenzBackend {
    private static let initialized: Void = {
        llama_backend_init()
    }()

    static func initializeIfNeeded() {
        _ = self.initialized
    }
}

private final class ZenzTokenArrayBox {
    init(_ tokens: [llama_token]) {
        self.tokens = tokens
    }

    let tokens: [llama_token]
}

struct ZenzResolvedConversionCacheKey: Equatable, Hashable {
    var input: [ComposingText.InputElement]
    var convertTarget: String
    var convertTargetCursorPosition: Int?
    var boundary: LatticeBoundary?
    var sentenceHead: Kana2Kanji.SentenceHead?
    var keyboardLanguage: KeyboardLanguage
    var versionDependentConfig: ConvertRequestOptions.ZenzaiVersionDependentMode
    var prefixConstraint: Kana2Kanji.PrefixConstraint
    var inferenceLimit: Int
}

struct ZenzDraftConversionCacheKey: Equatable, Hashable {
    var input: [ComposingText.InputElement]
    var convertTarget: String
    var convertTargetCursorPosition: Int?
    var boundary: LatticeBoundary?
    var sentenceHead: Kana2Kanji.SentenceHead?
    var keyboardLanguage: KeyboardLanguage
    var versionDependentConfig: ConvertRequestOptions.ZenzaiVersionDependentMode
    var prefixConstraint: Kana2Kanji.PrefixConstraint
}

struct ZenzDraftConversion {
    var resultPrevs: [RegisteredNode]
    var resultLatticeHead: ZenzResolvedLatticeHead
}

struct ZenzResolvedConversion {
    var resultPrevs: [RegisteredNode]
    var resultLatticeHead: ZenzResolvedLatticeHead
    var prefixConstraint: Kana2Kanji.PrefixConstraint
    var satisfyingCandidate: Candidate
}

struct ZenzResolvedLatticeNode: Hashable {
    var data: DicdataElement
    var range: Lattice.LatticeRange
}

final class ZenzResolvedLatticeHead: @unchecked Sendable {
    init(nodes: [ZenzResolvedLatticeNode]) {
        self.nodes = nodes
        self.fingerprint = nodes.hashValue
    }

    let nodes: [ZenzResolvedLatticeNode]
    let fingerprint: Int
}

private final class ZenzResolvedConversionCache: @unchecked Sendable {
    private struct Entry {
        var value: ZenzResolvedConversion
        var accessIndex: UInt64
    }

    init(capacity: Int) {
        self.capacity = capacity
    }

    func value(for key: ZenzResolvedConversionCacheKey) -> ZenzResolvedConversion? {
        self.lock.withLock {
            guard var entry = self.entries[key] else {
                return nil
            }
            self.accessIndex &+= 1
            entry.accessIndex = self.accessIndex
            self.entries[key] = entry
            return entry.value
        }
    }

    func insert(_ value: ZenzResolvedConversion, for key: ZenzResolvedConversionCacheKey) {
        var value = value
        self.lock.withLock {
            // 逐次入力では最大辞書長を超えた後の先頭候補が同一になる。
            // 不変配列を既存entryと共有し、prefixごとの重複保持を避ける。
            if let sharedHead = self.entries.values.lazy.map({
                $0.value.resultLatticeHead
            }).first(where: {
                $0.fingerprint == value.resultLatticeHead.fingerprint
                    && $0.nodes == value.resultLatticeHead.nodes
            }) {
                value.resultLatticeHead = sharedHead
            }
            self.accessIndex &+= 1
            self.entries[key] = Entry(value: value, accessIndex: self.accessIndex)
            if self.entries.count > self.capacity,
               let oldestKey = self.entries.min(by: {
                   $0.value.accessIndex < $1.value.accessIndex
               })?.key {
                self.entries.removeValue(forKey: oldestKey)
            }
        }
    }

    private let capacity: Int
    private var entries: [ZenzResolvedConversionCacheKey: Entry] = [:]
    private var accessIndex: UInt64 = 0
    private let lock = NSLock()
}

/// 同じ辞書状態・入力・制約から得た不変のdraft経路を共有するLRU cache。
/// 可変な探索状態を含むlattice本体は保持しない。
final class ZenzDraftConversionCache: @unchecked Sendable {
    private struct Entry {
        var value: ZenzDraftConversion
        var accessIndex: UInt64
    }

    init(capacity: Int) {
        self.capacity = capacity
    }

    func value(for key: ZenzDraftConversionCacheKey) -> ZenzDraftConversion? {
        self.lock.withLock {
            guard var entry = self.entries[key] else { return nil }
            self.accessIndex &+= 1
            entry.accessIndex = self.accessIndex
            self.entries[key] = entry
            return entry.value
        }
    }

    func insert(_ value: ZenzDraftConversion, for key: ZenzDraftConversionCacheKey) {
        var value = value
        self.lock.withLock {
            if let sharedHead = self.entries.values.lazy.map({
                $0.value.resultLatticeHead
            }).first(where: {
                $0.fingerprint == value.resultLatticeHead.fingerprint
                    && $0.nodes == value.resultLatticeHead.nodes
            }) {
                value.resultLatticeHead = sharedHead
            }
            self.accessIndex &+= 1
            self.entries[key] = Entry(value: value, accessIndex: self.accessIndex)
            if self.entries.count > self.capacity,
               let oldestKey = self.entries.min(by: {
                   $0.value.accessIndex < $1.value.accessIndex
               })?.key {
                self.entries.removeValue(forKey: oldestKey)
            }
        }
    }

    private let capacity: Int
    private var entries: [ZenzDraftConversionCacheKey: Entry] = [:]
    private var accessIndex: UInt64 = 0
    private let lock = NSLock()
}

/// 1つの`KanaKanjiConverter`内で再利用するZenzaiのメモ化キャッシュ。
///
/// モデルやnative contextとは所有者を分け、別Converter間では共有しない。一方、
/// `stopComposition()`は入力中の状態だけを終了するAPIなので、このキャッシュは
/// compositionを跨いで保持する。
final class ZenzaiMemoizationCache: @unchecked Sendable {
    init(
        evaluationCapacity: Int = 256,
        resolvedConversionCapacity: Int = 64,
        draftConversionCapacity: Int = 128,
        promptTokenCapacity: Int = 128
    ) {
        self.evaluationCache = ZenzEvaluationCache(capacity: evaluationCapacity)
        self.resolvedConversionCache = ZenzResolvedConversionCache(
            capacity: resolvedConversionCapacity
        )
        self.draftConversionCache = ZenzDraftConversionCache(
            capacity: draftConversionCapacity
        )
        self.evaluationPromptTokenCache.countLimit = promptTokenCapacity
    }

    func cachedEvaluation(for key: ZenzEvaluationCacheKey) -> CandidateEvaluationResult? {
        self.evaluationCache.value(for: key)
    }

    func cacheEvaluation(_ result: CandidateEvaluationResult, for key: ZenzEvaluationCacheKey) {
        self.evaluationCache.insert(result, for: key)
    }

    func cachedResolvedConversion(
        for key: ZenzResolvedConversionCacheKey
    ) -> ZenzResolvedConversion? {
        self.resolvedConversionCache.value(for: key)
    }

    func cacheResolvedConversion(
        _ value: ZenzResolvedConversion,
        for key: ZenzResolvedConversionCacheKey
    ) {
        self.resolvedConversionCache.insert(value, for: key)
    }

    func cachedDraftConversion(for key: ZenzDraftConversionCacheKey) -> ZenzDraftConversion? {
        self.draftConversionCache.value(for: key)
    }

    func cacheDraftConversion(
        _ value: ZenzDraftConversion,
        for key: ZenzDraftConversionCacheKey
    ) {
        self.draftConversionCache.insert(value, for: key)
    }

    func cachedEvaluationPromptTokens(for prompt: String) -> [llama_token]? {
        self.evaluationPromptTokenCache.object(forKey: prompt as NSString)?.tokens
    }

    func cacheEvaluationPromptTokens(_ tokens: [llama_token], for prompt: String) {
        self.evaluationPromptTokenCache.setObject(
            ZenzTokenArrayBox(tokens),
            forKey: prompt as NSString
        )
    }

    private let evaluationCache: ZenzEvaluationCache
    private let resolvedConversionCache: ZenzResolvedConversionCache
    private let draftConversionCache: ZenzDraftConversionCache
    private let evaluationPromptTokenCache = NSCache<NSString, ZenzTokenArrayBox>()
}

/// 読み取り専用のGGUFモデルを複数の推論コンテキスト間で共有する。
///
/// KV cacheなどの可変状態は`ZenzContext`側に残し、モデルの重みとvocabularyだけを
/// 共有することで、同じモデルを利用するConverterごとの再ロードを避ける。
private final class SharedZenzModel {
    init(path: String) throws {
        ZenzBackend.initializeIfNeeded()
        var modelParams = llama_model_default_params()
        modelParams.use_mmap = true
        #if ZenzaiCPU
        modelParams.n_gpu_layers = 0
        modelParams.split_mode = LLAMA_SPLIT_MODE_NONE
        guard let cpuDevice = ggml_backend_dev_by_type(GGML_BACKEND_DEVICE_TYPE_CPU) else {
            debug("Could not find CPU backend")
            throw ZenzError.couldNotLoadModel(path: path)
        }
        // NULL終端のCPU-onlyデバイスリストを渡す。`n_gpu_layers = 0`だけでは
        // llama.cppがMetalデバイスも列挙し、context生成時に初期化してしまう。
        var devices = [cpuDevice, nil]
        let loadedModel = devices.withUnsafeMutableBufferPointer { buffer in
            modelParams.devices = buffer.baseAddress
            return llama_model_load_from_file(path, modelParams)
        }
        #elseif Zenzai && !canImport(Darwin)
        let loadedModel = ZenzaiGraphics.everyLayer ? try Self.loadEveryLayerOnGraphics(path: path, params: modelParams) : llama_model_load_from_file(path, modelParams)
        #else
        let loadedModel = llama_model_load_from_file(path, modelParams)
        #endif
        guard let model = loadedModel else {
            debug("Could not load model at \(path)")
            throw ZenzError.couldNotLoadModel(path: path)
        }
        guard let vocab = llama_model_get_vocab(model) else {
            llama_model_free(model)
            debug("Could not load vocab!")
            throw ZenzError.couldNotLoadVocab
        }
        self.model = model
        self.vocab = vocab
        self.attentionPrecision = ZenzAttentionPrecision(
            metadataValue: Self.metadataValue(model, key: ZenzAttentionPrecision.metadataKey)
        )
        if self.attentionPrecision == .single {
            debug("Attention in single precision for \(path)")
        }
    }

    deinit {
        llama_model_free(self.model)
    }

    #if Zenzai && !canImport(Darwin)
    /// The model with every layer on the GPU llama.cpp has registered, when its free memory takes the model with its context
    /// and buffers; else with the processor's backend alone, and `ZenzaiGraphics.failure` says why (see `ZenzaiGraphics`)
    private static func loadEveryLayerOnGraphics(path: String, params: llama_model_params) throws -> OpaquePointer? {
        var params = params
        var chosen: OpaquePointer?
        ZenzaiGraphics.failure = nil
        if let gpu = GGMLDevices.byType(GGMLDevices.gpu) {
            var free = 0, total = 0
            GGMLDevices.memory(gpu, &free, &total)
            let size = ((try? FileManager.default.attributesOfItem(atPath: path)[.size] as? Int) ?? nil) ?? 0
            let need = size + size / 4 + 192 << 20
            if free >= need {
                chosen = gpu
            } else {
                ZenzaiGraphics.failure = "the GPU has \(free >> 20) MiB free, \(need >> 20) MiB needed"
            }
        } else {
            ZenzaiGraphics.failure = "no GPU registered"
        }
        if chosen == nil {
            guard let cpu = GGMLDevices.byType(GGMLDevices.cpu) else {
                debug("Could not find CPU backend")
                throw ZenzError.couldNotLoadModel(path: path)
            }
            chosen = cpu
        }
        params.n_gpu_layers = ZenzaiGraphics.failure == nil ? 999 : 0
        params.split_mode = LLAMA_SPLIT_MODE_NONE
        var devices: [OpaquePointer?] = [chosen, nil]
        return devices.withUnsafeMutableBufferPointer { buffer in
            params.devices = buffer.baseAddress
            return llama_model_load_from_file(path, params)
        }
    }
    #endif

    /// The value of a metadata key of the GGUF, nil when the GGUF has no such key
    private static func metadataValue(_ model: OpaquePointer, key: String) -> String? {
        var buffer = [CChar](repeating: 0, count: 64)
        let length = Int(llama_model_meta_val_str(model, key, &buffer, buffer.count))
        guard 0 <= length, length < buffer.count else {
            return nil
        }
        return String(bytes: buffer[..<length].map { UInt8(bitPattern: $0) }, encoding: .utf8)
    }

    let model: OpaquePointer
    let vocab: OpaquePointer
    let attentionPrecision: ZenzAttentionPrecision
}

/// The precision a model needs for its attention scores. Flash attention computes them in half precision, and so does
/// the CPU from a half precision K/V cache, while some models' scores exceed its range: genmai, a fine-tune of
/// zenz-v2.5-medium, has scores near 3.5M in one layer, which overflow into wrong conversions without any error. The
/// GGUF of such a model asks for single precision with the metadata key `zenzai.attention.precision` = `f32`
enum ZenzAttentionPrecision: Equatable {
    /// Flash attention, with the K/V cache in half precision
    case half
    /// No flash attention, so the GPU multiplies the K/V cache into single precision; on the CPU, which would multiply
    /// a half precision cache in half precision, the K/V cache in single precision too
    case single

    static let metadataKey = "zenzai.attention.precision"

    init(metadataValue: String?) {
        self = metadataValue == "f32" ? .single : .half
    }
}

/// 同時に強参照するモデルを1個に制限する、プロセス共通のモデルキャッシュ。
///
/// `NSCache`にすることでメモリプレッシャー時にはモデルを解放できる。呼び出し側の
/// `ZenzContext`もモデルを強参照するため、使用中のモデルが解放されることはない。
private final class SharedZenzModelCache: @unchecked Sendable {
    static let shared = SharedZenzModelCache()

    private init() {
        self.cache.countLimit = 1
    }

    func model(path: String) throws -> SharedZenzModel {
        try self.lock.withLock {
            #if !canImport(Darwin)
            let key = ZenzaiGraphics.cacheKey(path) as NSString
            #else
            let key = path as NSString
            #endif
            if let cached = self.cache.object(forKey: key) {
                return cached
            }
            let model = try SharedZenzModel(path: path)
            self.cache.setObject(model, forKey: key)
            return model
        }
    }

    private let cache = NSCache<NSString, SharedZenzModel>()
    private let lock = NSLock()
}

#if Zenzai && !canImport(Darwin)
/// ggml's device functions, looked up in the process: the converter links llama.cpp alone, and they are ggml's
private enum GGMLDevices {
    /// GGML_BACKEND_DEVICE_TYPE_CPU and _GPU of ggml-backend.h
    static let cpu: Int32 = 0
    static let gpu: Int32 = 1

    private static let byTypeAddress = dlsym(nil, "ggml_backend_dev_by_type").map { Int(bitPattern: $0) }
    private static let memoryAddress = dlsym(nil, "ggml_backend_dev_memory").map { Int(bitPattern: $0) }

    static func byType(_ type: Int32) -> OpaquePointer? {
        guard let address = Self.byTypeAddress, let symbol = UnsafeRawPointer(bitPattern: address) else {
            return nil
        }
        return unsafeBitCast(symbol, to: (@convention(c) (Int32) -> OpaquePointer?).self)(type)
    }

    static func memory(_ device: OpaquePointer, _ free: UnsafeMutablePointer<Int>, _ total: UnsafeMutablePointer<Int>) {
        guard let address = Self.memoryAddress, let symbol = UnsafeRawPointer(bitPattern: address) else {
            return
        }
        unsafeBitCast(symbol, to: (@convention(c) (OpaquePointer, UnsafeMutablePointer<Int>, UnsafeMutablePointer<Int>) -> Void).self)(device, free, total)
    }
}
#endif

final class ZenzContext {
    private let sharedModel: SharedZenzModel
    private var context: OpaquePointer
    private var batch: llama_batch
    private var prevInputBySeq: [llama_seq_id: [llama_token]] = [:]
    private var prevPromptBySeq: [llama_seq_id: String] = [:]

    private let n_len: Int32 = 512
    private let evalSeqId: llama_seq_id = 0
    private let inputPredictionSeqId: llama_seq_id = 1

    /// The logits of the last evaluation: a row of the vocabulary for each position from `keptLogitsStart` of
    /// `keptLogitsTokens`. The next evaluation takes the rows of the positions it shares with that one from here and
    /// computes the rest (see `ZenzKeptLogits`). Before, every evaluation computed the whole candidate again, and a key
    /// that needed two took twice as long
    private var keptLogits: UnsafeMutablePointer<Float>?
    private var keptLogitsRowCapacity = 0
    private var keptLogitsStart = 0
    private var keptLogitsTokens: [llama_token] = []
    /// Off with `OGURA_ZENZAI_KEEP_LOGITS=0` in the environment, for the evaluation harnesses: every row is computed again
    private static let keepsLogits = ProcessInfo.processInfo.environment["OGURA_ZENZAI_KEEP_LOGITS"] != "0"

    private init(sharedModel: SharedZenzModel, context: OpaquePointer) {
        self.sharedModel = sharedModel
        self.context = context
        self.batch = llama_batch_init(512, 0, 1)
    }

    deinit {
        self.keptLogits?.deallocate()
        llama_batch_free(self.batch)
        llama_free(context)
    }

    static func ctx_params(attentionPrecision: ZenzAttentionPrecision) -> llama_context_params {
        let n_threads = self.inferenceThreadCount
        debug("Using \(n_threads) threads")
        var ctx_params = llama_context_default_params()
        ctx_params.n_ctx = 512
        ctx_params.flash_attn = attentionPrecision == .half
        ctx_params.n_threads       = Int32(n_threads)
        ctx_params.n_threads_batch = Int32(n_threads)
        ctx_params.n_batch = 512
        #if Zenzai || ZenzaiCPU
        ctx_params.n_ubatch = 64
        #endif
        // Outside of Apple's systems the model may run on the CPU with the Zenzai trait too: llama.cpp's backends are
        // chosen when it runs
        #if ZenzaiCPU || (Zenzai && !canImport(Darwin))
        if attentionPrecision == .single {
            ctx_params.type_k = GGML_TYPE_F32
            ctx_params.type_v = GGML_TYPE_F32
        }
        #endif
        // 推論時間は呼び出し側で計測する。llama.cpp内部の統計更新は不要。
        ctx_params.no_perf = true
        return ctx_params
    }

    /// 対話的な推論に使うCPUスレッド数を実行環境のトポロジーから決定する。
    ///
    /// Apple Siliconでは性能の異なるクラスタを跨ぐと短いdecodeのbarrier待ちが
    /// 増えるため、最高性能クラスタの物理コア数を利用する。それ以外の環境では
    /// OSへ応答性の余地を残しつつ、llama.cppの小規模モデルで過剰並列にならない
    /// よう8スレッドを上限とする。
    private static var inferenceThreadCount: Int {
        let activeProcessorCount = max(1, ProcessInfo.processInfo.activeProcessorCount)
        #if canImport(Darwin)
        let performanceCoreCount = self.sysctlInt32("hw.perflevel0.physicalcpu")
        #else
        let performanceCoreCount: Int? = nil
        #endif
        return self.selectInferenceThreadCount(
            activeProcessorCount: activeProcessorCount,
            performanceCoreCount: performanceCoreCount
        )
    }

    /// DarwinではmacOS/iOSともに最高性能クラスタを優先し、sysctl値を取得できない
    /// 端末やDarwin以外では論理CPU数から安全なフォールバックを選ぶ。
    static func selectInferenceThreadCount(
        activeProcessorCount: Int,
        performanceCoreCount: Int?
    ) -> Int {
        let activeProcessorCount = max(1, activeProcessorCount)
        if let performanceCoreCount,
           performanceCoreCount > 0,
           performanceCoreCount <= activeProcessorCount {
            return performanceCoreCount
        }
        let reservedProcessorCount = if activeProcessorCount >= 8 {
            2
        } else if activeProcessorCount >= 4 {
            1
        } else {
            0
        }
        return max(1, min(8, activeProcessorCount - reservedProcessorCount))
    }

    #if canImport(Darwin)
    private static func sysctlInt32(_ name: String) -> Int? {
        var value: Int32 = 0
        var size = MemoryLayout<Int32>.size
        guard sysctlbyname(name, &value, &size, nil, 0) == 0, size == MemoryLayout<Int32>.size else {
            return nil
        }
        return Int(value)
    }
    #endif

    static func createContext(path: String) throws -> ZenzContext {
        let sharedModel = try SharedZenzModelCache.shared.model(path: path)
        var params = ctx_params(attentionPrecision: sharedModel.attentionPrecision)
        #if ZenzaiCPU
        // CPU 専用: KV / KQV 等の GPU オフロードを完全に無効化
        params.offload_kqv = false
        #endif
        let context = llama_init_from_model(sharedModel.model, params)
        guard let context else {
            debug("Could not load context!")
            throw ZenzError.couldNotLoadContext
        }

        return ZenzContext(sharedModel: sharedModel, context: context)
    }

    func resetContext() throws {
        llama_free(self.context)
        var params = Self.ctx_params(attentionPrecision: self.sharedModel.attentionPrecision)
        #if ZenzaiCPU
        params.offload_kqv = false
        #endif
        let context = llama_init_from_model(self.sharedModel.model, params)
        guard let context else {
            debug("Could not load context!")
            throw ZenzError.couldNotLoadContext
        }
        self.context = context
        self.prevInputBySeq = [:]
        self.prevPromptBySeq = [:]
        self.keptLogitsTokens = []
    }

    private func getLogits(tokens: [llama_token], logits_start_index: Int = 0, seqId: llama_seq_id = 0) -> UnsafeMutablePointer<Float>? {
        let currentPrevInput = self.prevInputBySeq[seqId] ?? []
        var effectivePrevInput = currentPrevInput

        // Try to copy KV cache from the other sequence if it gives a longer prefix match.
        let otherSeqId: llama_seq_id? = if seqId == evalSeqId {
            inputPredictionSeqId
        } else if seqId == inputPredictionSeqId {
            evalSeqId
        } else {
            nil
        }
        if let otherSeqId, let otherPrevInput = self.prevInputBySeq[otherSeqId] {
            let currentPrefix = currentPrevInput.commonPrefix(with: tokens).count
            let otherPrefix = otherPrevInput.commonPrefix(with: tokens).count
            if otherPrefix > currentPrefix {
                let copiedPrefixCount = min(otherPrefix, logits_start_index)
                if copiedPrefixCount > 0 {
                    llama_kv_cache_seq_rm(context, seqId, 0, -1)
                    llama_kv_cache_seq_cp(context, otherSeqId, seqId, 0, llama_pos(copiedPrefixCount))
                    effectivePrevInput = otherPrevInput
                }
            }
        }

        // Manage KV cache: remove entries that differ from previous input
        let prefixCacheCount: Int
        // The rows this evaluation takes over from the last one (see `keptLogits`)
        var kept = ZenzKeptLogits.none
        do {
            let pos_max = llama_kv_cache_seq_pos_max(self.context, seqId)
            debug("pos max:", pos_max, "prevInput count:", effectivePrevInput.count, "tokens count:", tokens.count)
            let commonTokens = effectivePrevInput.commonPrefix(with: tokens)
            // Only the evaluation's own sequence keeps rows, and only when its cache was not taken from the other one
            if Self.keepsLogits, seqId == self.evalSeqId, effectivePrevInput == currentPrevInput, self.keptLogitsTokens == currentPrevInput {
                kept = ZenzKeptLogits.plan(previousTokens: self.keptLogitsTokens, previousStart: self.keptLogitsStart, tokens: tokens, start: logits_start_index)
            }
            // Remove KV cache from position commonTokens.count onwards to recompute divergent part
            // removed range: [llama_pos(commonTokens.count), inf)
            prefixCacheCount = kept.rowCount > 0 ? logits_start_index + kept.rowCount : min(commonTokens.count, logits_start_index)
            llama_kv_cache_seq_rm(context, seqId, llama_pos(prefixCacheCount), -1)
            debug("new pos max:", llama_kv_cache_seq_pos_max(self.context, seqId), "commonTokens:", commonTokens.count)
        }
        self.batch.n_tokens = 0
        let n_ctx = llama_n_ctx(context)
        let n_kv_req = tokens.count + (Int(n_len) - tokens.count)
        if n_kv_req > n_ctx {
            debug("error: n_kv_req > n_ctx, the required KV cache size is not big enough")
        }
        for i in tokens.indices.dropFirst(prefixCacheCount) {
            llama_batch_add(&self.batch, tokens[i], Int32(i), [seqId], logits: logits_start_index <= i)
        }
        // 評価 (nothing is left to compute when every token is shared with the last evaluation)
        if self.batch.n_tokens > 0, llama_decode(context, self.batch) != 0 {
            debug("llama_decode() failed")
            if seqId == self.evalSeqId {
                self.keptLogitsTokens = []
            }
            return nil
        }
        // update cached input for next call (for KV cache management)
        self.prevInputBySeq[seqId] = tokens
        guard seqId == self.evalSeqId, Self.keepsLogits else {
            return llama_get_logits(context)
        }
        // The rows taken over and the rows just computed, as one run of rows from `logits_start_index`
        let vocabularySize = self.vocabSize
        let rowCount = max(0, tokens.count - logits_start_index)
        let computedRowCount = rowCount - kept.rowCount
        let computed = computedRowCount > 0 ? llama_get_logits(context) : nil
        if computedRowCount > 0, computed == nil {
            self.keptLogitsTokens = []
            return nil
        }
        if self.keptLogitsRowCapacity < rowCount || self.keptLogits == nil {
            let capacity = max(rowCount, 64)
            let rows = UnsafeMutablePointer<Float>.allocate(capacity: capacity * vocabularySize)
            if kept.rowCount > 0, let last = self.keptLogits {
                rows.update(from: last + kept.rowOffset * vocabularySize, count: kept.rowCount * vocabularySize)
            }
            self.keptLogits?.deallocate()
            self.keptLogits = rows
            self.keptLogitsRowCapacity = capacity
        } else if kept.rowCount > 0, kept.rowOffset > 0, let rows = self.keptLogits {
            // To the front, over itself: `update(from:count:)` copies as memmove does
            rows.update(from: rows + kept.rowOffset * vocabularySize, count: kept.rowCount * vocabularySize)
        }
        guard let rows = self.keptLogits else {
            return nil
        }
        if let computed, computedRowCount > 0 {
            (rows + kept.rowCount * vocabularySize).update(from: computed, count: computedRowCount * vocabularySize)
        }
        self.keptLogitsStart = logits_start_index
        self.keptLogitsTokens = tokens
        return rows
    }

    func previousEvaluationPrompt() -> String {
        self.prevPromptBySeq[evalSeqId] ?? ""
    }

    func setPreviousEvaluationPrompt(_ prompt: String) {
        self.prevPromptBySeq[evalSeqId] = prompt
    }

    func normalizeForModel(_ text: String) -> String {
        self.preprocessText(text: text)
    }

    func encodeEvaluationPrompt(
        _ prompt: String,
        memoizationCache: ZenzaiMemoizationCache
    ) -> [llama_token] {
        if let cached = memoizationCache.cachedEvaluationPromptTokens(for: prompt) {
            return cached
        }
        let tokens = self.encode(prompt, addBOS: true, addEOS: false)
        memoizationCache.cacheEvaluationPromptTokens(tokens, for: prompt)
        return tokens
    }

    func encode(_ text: String, addBOS: Bool, addEOS: Bool = false) -> [llama_token] {
        self.tokenize(text: self.preprocessText(text: text), add_bos: addBOS, add_eos: addEOS)
    }

    func encodeRaw(_ text: String, addBOS: Bool, addEOS: Bool = false) -> [llama_token] {
        self.tokenize(text: text, add_bos: addBOS, add_eos: addEOS)
    }

    func evaluationLogits(tokens: [llama_token], startOffset: Int) -> UnsafeMutablePointer<Float>? {
        self.getLogits(tokens: tokens, logits_start_index: startOffset, seqId: evalSeqId)
    }

    func inputPredictionLogits(tokens: [llama_token], startOffset: Int) -> UnsafeMutablePointer<Float>? {
        self.getLogits(tokens: tokens, logits_start_index: startOffset, seqId: inputPredictionSeqId)
    }

    var vocabSize: Int {
        Int(llama_vocab_n_tokens(self.sharedModel.vocab))
    }

    var eosToken: llama_token {
        llama_vocab_eos(self.sharedModel.vocab)
    }

    func decodeTokens(_ tokens: [llama_token]) -> String {
        let cchars: [CChar] = tokens.flatMap(self.tokenToPiece)
        let data = Data(cchars.map { UInt8(bitPattern: $0) })
        return String(data: data, encoding: .utf8) ?? ""
    }

    private func llama_batch_add(_ batch: inout llama_batch, _ id: llama_token, _ pos: llama_pos, _ seq_ids: [llama_seq_id], logits: Bool) {
        batch.token   [Int(batch.n_tokens)] = id
        batch.pos     [Int(batch.n_tokens)] = pos
        batch.n_seq_id[Int(batch.n_tokens)] = Int32(seq_ids.count)
        for i in 0..<seq_ids.count {
            batch.seq_id[Int(batch.n_tokens)]![Int(i)] = seq_ids[i]
        }
        batch.logits  [Int(batch.n_tokens)] = logits ? 1 : 0
        batch.n_tokens += 1
    }

    private func preprocessText(text: String) -> String {
        // replace space into ideographic space (\u3000) for zenz tokenizer
        // replace newline into null for zenz tokenizer
        text.replacingOccurrences(of: " ", with: "\u{3000}").replacingOccurrences(of: "\n", with: "")
    }
    private func tokenize(text: String, add_bos: Bool, add_eos: Bool = false) -> [llama_token] {
        let utf8Count = text.utf8.count
        let n_tokens = utf8Count + (add_bos ? 1 : 0)
        let tokens = UnsafeMutablePointer<llama_token>.allocate(capacity: n_tokens)
        let tokenCount = llama_tokenize(self.sharedModel.vocab, text, Int32(utf8Count), tokens, Int32(n_tokens), add_bos, false)
        var swiftTokens: [llama_token] = if tokenCount < 0 {
            [llama_vocab_bos(self.sharedModel.vocab)]
        } else {
            (0..<tokenCount).map {tokens[Int($0)]}
        }
        tokens.deallocate()
        if add_eos {
            swiftTokens.append(llama_vocab_eos(self.sharedModel.vocab))
        }
        return swiftTokens
    }

    /// - note: The result does not contain null-terminator
    func tokenToPiece(token: llama_token) -> [CChar] {
        let result = UnsafeMutablePointer<Int8>.allocate(capacity: 8)
        result.initialize(repeating: Int8(0), count: 8)
        defer {
            result.deallocate()
        }
        let nTokens = llama_token_to_piece(self.sharedModel.vocab, token, result, 8, 0, false)

        if nTokens < 0 {
            let newResult = UnsafeMutablePointer<Int8>.allocate(capacity: Int(-nTokens))
            newResult.initialize(repeating: Int8(0), count: Int(-nTokens))
            defer {
                newResult.deallocate()
            }
            let nNewTokens = llama_token_to_piece(self.sharedModel.vocab, token, newResult, Int32(-nTokens), 0, false)
            let bufferPointer: UnsafeBufferPointer<Int8> = UnsafeBufferPointer(start: newResult, count: Int(nNewTokens))
            return Array(bufferPointer)
        } else {
            let bufferPointer: UnsafeBufferPointer<Int8> = UnsafeBufferPointer(start: result, count: Int(nTokens))
            return Array(bufferPointer)
        }
    }
}
