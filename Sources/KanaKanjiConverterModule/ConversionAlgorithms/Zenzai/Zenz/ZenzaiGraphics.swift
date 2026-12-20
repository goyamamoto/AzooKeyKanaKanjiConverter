// Linux only: Windows has no dlsym for the device functions it needs (ZenzContext.swift), and no GPU build of llama.cpp
// to use; there the models load as they always have
#if os(Linux)
/// On Linux: whether the Zenzai models this process loads compute on the GPU that llama.cpp has
/// registered, every layer there. Off by default, and the models load as before. Set before a model is loaded: one
/// already loaded stays where it is (a model loaded with it on is kept apart from one loaded with it off, so that a
/// process can compute the same model on both, to compare them)
public enum ZenzaiGraphics {
    /// Each model loaded from now on has every layer on the GPU, when llama.cpp has one registered and its free memory
    /// takes the model; else the processor's backend alone (with a GPU registered, llama.cpp would otherwise send each
    /// batch of 32 tokens or more of a model on the processor to it)
    nonisolated(unsafe) public static var everyLayer = false
    /// Why the last model loaded with `everyLayer` is on the processor; nil when it is on the GPU
    nonisolated(unsafe) public static var failure: String?

    /// The key of a model in the process's caches: a model for the GPU has a key of its own
    static func cacheKey(_ name: String) -> String {
        Self.everyLayer ? "graphics \(name)" : name
    }
}
#endif
