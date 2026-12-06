import Foundation
import Metal

/// Metal stress engine. A compute pass runs eight independent float4 multiply-add chains per thread while
/// reading and writing a large shared buffer, followed by an off-screen render pass that samples a texture
/// eight times per pixel. Work per command buffer adapts until one takes 25–50 ms of GPU time; two command
/// buffers stay in flight. About every 2 s a verification kernel computes an integer chain whose exact result
/// is known (`Integrity.gpuElement`) and the CPU compares it. A command buffer error stops the test.
final class GPUStressWorker: @unchecked Sendable {
    enum Failure: Equatable { case none, noDevice, compile(String), allocation, deviceLost(String), error(String) }

    let intensity: StressIntensity
    let counters = StressCounters()
    private let stopFlag = StopFlag()
    private let lock = NSLock()
    private var _failure: Failure = .none
    private var threadsPerPass: Int = 1 << 20
    private var lastGPUTime: Double = 0
    private var firstCompleted = DispatchSemaphore(value: 0)
    private var didSignalFirst = false
    private let finished = DispatchGroup()
    private(set) var bufferBytes: Int = 0
    private(set) var deviceName: String = ""

    static let verifyWidth = 256
    static let verifyHeight = 256
    static let targetLow: Double = 0.025
    static let targetHigh: Double = 0.050
    static let verifyEvery: Double = 2

    var failure: Failure { lock.lock(); defer { lock.unlock() }; return _failure }

    init(intensity: StressIntensity) { self.intensity = intensity }

    // MARK: Pure rules (unit-tested)

    /// Next number of threads per pass from the measured GPU time (doubling up / halving down).
    static func adapt(threads: Int, gpuSeconds: Double, maxThreads: Int) -> Int {
        if gpuSeconds < targetLow { return min(maxThreads, threads * 2) }
        if gpuSeconds > targetHigh { return max(4096, threads / 2) }
        return threads
    }

    /// Size of the stress buffer: 1/8 of the recommended working set, at most 512 MB, never more than a
    /// quarter of the memory that is free right now, at least 32 MB.
    static func bufferSize(recommendedWorkingSet: UInt64, availableMemory: UInt64?) -> Int {
        var size = min(recommendedWorkingSet / 8, 512 << 20)
        if let avail = availableMemory { size = min(size, avail / 4) }
        size = max(size, 32 << 20)
        return Int(size / 16 * 16)
    }

    // MARK: Lifecycle

    /// Builds the pipelines and starts the GPU thread. Returns false (with `failure` set) when Metal is unusable.
    func start(availableMemory: UInt64?) -> Bool {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else {
            setFailure(.noDevice); return false
        }
        deviceName = device.name
        let library: MTLLibrary
        do {
            let opts = MTLCompileOptions()
            if #available(macOS 15.0, *) { opts.mathMode = .safe } else { opts.fastMathEnabled = false }
            library = try device.makeLibrary(source: Self.shaderSource, options: opts)
        } catch {
            setFailure(.compile(error.localizedDescription)); return false
        }
        guard let stressFn = library.makeFunction(name: "stress_kernel"),
              let verifyFn = library.makeFunction(name: "verify_kernel"),
              let vfn = library.makeFunction(name: "fs_vertex"),
              let ffn = library.makeFunction(name: "fs_fragment"),
              let stressPSO = try? device.makeComputePipelineState(function: stressFn),
              let verifyPSO = try? device.makeComputePipelineState(function: verifyFn) else {
            setFailure(.compile("pipeline")); return false
        }
        let rpd = MTLRenderPipelineDescriptor()
        rpd.vertexFunction = vfn; rpd.fragmentFunction = ffn
        rpd.colorAttachments[0].pixelFormat = .rgba8Unorm
        guard let renderPSO = try? device.makeRenderPipelineState(descriptor: rpd) else { setFailure(.compile("render")); return false }

        let size = Self.bufferSize(recommendedWorkingSet: device.recommendedMaxWorkingSetSize, availableMemory: availableMemory)
        guard let buffer = device.makeBuffer(length: size, options: .storageModeShared),
              let verifyBuffer = device.makeBuffer(length: Self.verifyWidth * Self.verifyHeight * 4, options: .storageModeShared) else {
            setFailure(.allocation); return false
        }
        bufferBytes = size
        // Seed the stress buffer with small finite values.
        let floats = buffer.contents().bindMemory(to: Float.self, capacity: size / 4)
        for i in stride(from: 0, to: size / 4, by: 1) { floats[i] = Float(i % 97) * 0.01 }

        let texSize = 1024
        let td = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: texSize, height: texSize, mipmapped: false)
        td.usage = [.shaderRead]
        guard let source = device.makeTexture(descriptor: td) else { setFailure(.allocation); return false }
        var pixels = [UInt8](repeating: 0, count: texSize * texSize * 4)
        for i in 0..<pixels.count { pixels[i] = UInt8(truncatingIfNeeded: i &* 2654435761 >> 13) }
        source.replace(region: MTLRegionMake2D(0, 0, texSize, texSize), mipmapLevel: 0, withBytes: pixels, bytesPerRow: texSize * 4)
        let rd = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: texSize, height: texSize, mipmapped: false)
        rd.usage = [.renderTarget]; rd.storageMode = .private
        guard let target = device.makeTexture(descriptor: rd) else { setFailure(.allocation); return false }
        let sd = MTLSamplerDescriptor(); sd.minFilter = .linear; sd.magFilter = .linear; sd.sAddressMode = .repeat; sd.tAddressMode = .repeat
        guard let sampler = device.makeSamplerState(descriptor: sd) else { setFailure(.allocation); return false }

        let ctx = Context(queue: queue, stressPSO: stressPSO, verifyPSO: verifyPSO, renderPSO: renderPSO, buffer: buffer,
                          verifyBuffer: verifyBuffer, source: source, target: target, sampler: sampler)
        finished.enter()
        let t = Thread { [self] in
            self.loop(ctx)
            self.finished.leave()
        }
        t.qualityOfService = .userInitiated
        t.name = "maccheckup.stress.gpu"
        t.start()
        return true
    }

    /// Waits until the first command buffer completed (combined test starts the CPU load only after this).
    func waitForFirstPass(timeout: TimeInterval) -> Bool {
        firstCompleted.wait(timeout: .now() + timeout) == .success
    }

    @discardableResult
    func stop(timeout: TimeInterval = 1) -> Bool {
        stopFlag.stop()
        return finished.wait(timeout: .now() + timeout) == .success
    }

    var isStopped: Bool { stopFlag.isStopped }

    private struct Context {
        let queue: MTLCommandQueue
        let stressPSO: MTLComputePipelineState
        let verifyPSO: MTLComputePipelineState
        let renderPSO: MTLRenderPipelineState
        let buffer: MTLBuffer
        let verifyBuffer: MTLBuffer
        let source: MTLTexture
        let target: MTLTexture
        let sampler: MTLSamplerState
    }

    private func setFailure(_ f: Failure) {
        lock.lock(); if _failure == .none { _failure = f }; lock.unlock()
    }

    private func loop(_ c: Context) {
        let inFlight = DispatchSemaphore(value: 2)
        let count = UInt32(c.buffer.length / 16)
        let maxThreads = 1 << 26
        var lastVerify = MonoClock.now()
        var verifyIteration = 0
        var loops: UInt32 = 64
        while !stopFlag.isStopped {
            inFlight.wait()
            if stopFlag.isStopped || failure != .none { inFlight.signal(); break }
            guard let cb = c.queue.makeCommandBuffer() else {
                setFailure(.error("command buffer")); inFlight.signal(); break
            }
            lock.lock(); let threads = threadsPerPass; lock.unlock()
            if let enc = cb.makeComputeCommandEncoder() {
                enc.setComputePipelineState(c.stressPSO)
                enc.setBuffer(c.buffer, offset: 0, index: 0)
                var cnt = count
                enc.setBytes(&cnt, length: 4, index: 1)
                enc.setBytes(&loops, length: 4, index: 2)
                let w = c.stressPSO.threadExecutionWidth
                enc.dispatchThreads(MTLSize(width: threads, height: 1, depth: 1), threadsPerThreadgroup: MTLSize(width: w, height: 1, depth: 1))
                enc.endEncoding()
            }
            let pass = MTLRenderPassDescriptor()
            pass.colorAttachments[0].texture = c.target
            pass.colorAttachments[0].loadAction = .dontCare
            pass.colorAttachments[0].storeAction = .store
            if let r = cb.makeRenderCommandEncoder(descriptor: pass) {
                r.setRenderPipelineState(c.renderPSO)
                r.setFragmentTexture(c.source, index: 0)
                r.setFragmentSamplerState(c.sampler, index: 0)
                r.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
                r.endEncoding()
            }
            var verifyIteration_: Int?
            if MonoClock.now() - lastVerify >= Self.verifyEvery, let enc = cb.makeComputeCommandEncoder() {
                lastVerify = MonoClock.now()
                verifyIteration += 1
                verifyIteration_ = verifyIteration
                enc.setComputePipelineState(c.verifyPSO)
                enc.setBuffer(c.verifyBuffer, offset: 0, index: 0)
                var seed = Integrity.gpuSeed(iteration: verifyIteration)
                var rounds = Integrity.gpuRounds
                enc.setBytes(&seed, length: 4, index: 1)
                enc.setBytes(&rounds, length: 4, index: 2)
                let n = Self.verifyWidth * Self.verifyHeight
                enc.dispatchThreads(MTLSize(width: n, height: 1, depth: 1),
                                    threadsPerThreadgroup: MTLSize(width: c.verifyPSO.threadExecutionWidth, height: 1, depth: 1))
                enc.endEncoding()
            }
            let verifyBuffer = c.verifyBuffer
            let verifyThis = verifyIteration_
            cb.addCompletedHandler { [weak self] done in
                defer { inFlight.signal() }
                guard let self else { return }
                if done.status == .error {
                    let err = done.error as NSError?
                    let code = err.map { MTLCommandBufferError.Code(rawValue: UInt($0.code)) } ?? nil
                    let text = err?.localizedDescription ?? "unknown"
                    switch code {
                    case .some(.timeout), .some(.pageFault), .some(.notPermitted), .some(.deviceRemoved), .some(.accessRevoked), .some(.internal):
                        self.setFailure(.deviceLost(text))
                    default:
                        self.setFailure(.error(text))
                    }
                    return
                }
                let gpuTime = done.gpuEndTime - done.gpuStartTime
                self.lock.lock()
                self.lastGPUTime = gpuTime
                self.threadsPerPass = Self.adapt(threads: self.threadsPerPass, gpuSeconds: gpuTime, maxThreads: maxThreads)
                let signalFirst = !self.didSignalFirst
                self.didSignalFirst = true
                self.lock.unlock()
                if signalFirst { self.firstCompleted.signal() }
                self.counters.addWork(1)
                if let it = verifyThis {
                    let n = Self.verifyWidth * Self.verifyHeight
                    let ptr = verifyBuffer.contents().bindMemory(to: UInt32.self, capacity: n)
                    let bad = Integrity.mismatches(in: UnsafeBufferPointer(start: ptr, count: n), iteration: it)
                    if bad > 0 { self.counters.addError(1) }
                }
            }
            cb.commit()
            if intensity == .endurance {
                lock.lock(); let g = lastGPUTime; lock.unlock()
                // 80 % duty: rest a quarter of the last pass's GPU time.
                Thread.sleep(forTimeInterval: min(0.05, max(0.005, g * 0.25)))
            }
        }
        // Drain in-flight work so no completion handler touches freed state.
        inFlight.wait(); inFlight.wait()
        inFlight.signal(); inFlight.signal()
        if !didSignalFirst { firstCompleted.signal() }
    }

    static let shaderSource = """
    #include <metal_stdlib>
    using namespace metal;

    kernel void stress_kernel(device float4 *buf [[buffer(0)]],
                              constant uint &count [[buffer(1)]],
                              constant uint &loops [[buffer(2)]],
                              uint gid [[thread_position_in_grid]]) {
        uint idx = gid % count;
        float4 a = buf[idx];
        float4 m = float4(0.9999f, 0.9998f, 0.9997f, 0.9996f);
        float4 k = float4(0.0001f, 0.0002f, 0.0003f, 0.0004f);
        float4 c0 = a, c1 = a + 0.1f, c2 = a + 0.2f, c3 = a + 0.3f;
        float4 c4 = a + 0.4f, c5 = a + 0.5f, c6 = a + 0.6f, c7 = a + 0.7f;
        for (uint i = 0; i < loops; i++) {
            c0 = fma(c0, m, k); c1 = fma(c1, m, k); c2 = fma(c2, m, k); c3 = fma(c3, m, k);
            c4 = fma(c4, m, k); c5 = fma(c5, m, k); c6 = fma(c6, m, k); c7 = fma(c7, m, k);
        }
        float4 s = (c0 + c1 + c2 + c3 + c4 + c5 + c6 + c7) * 0.125f;
        buf[(idx * 7u + 13u) % count] = clamp(s, -1000.0f, 1000.0f);
    }

    kernel void verify_kernel(device uint *out [[buffer(0)]],
                              constant uint &seed [[buffer(1)]],
                              constant uint &rounds [[buffer(2)]],
                              uint gid [[thread_position_in_grid]]) {
        uint x = gid * 0x9E3779B1u ^ seed;
        for (uint r = 0; r < rounds; r++) {
            x ^= x << 13;
            x ^= x >> 17;
            x ^= x << 5;
            x = x * 1664525u + 1013904223u + r;
        }
        out[gid] = x;
    }

    struct VOut { float4 pos [[position]]; float2 uv; };

    vertex VOut fs_vertex(uint vid [[vertex_id]]) {
        float2 p = float2((vid << 1) & 2, vid & 2);
        VOut o;
        o.pos = float4(p * 2.0f - 1.0f, 0.0f, 1.0f);
        o.uv = p;
        return o;
    }

    fragment float4 fs_fragment(VOut in [[stage_in]], texture2d<float> tex [[texture(0)]], sampler s [[sampler(0)]]) {
        float4 acc = float4(0.0f);
        for (int i = 0; i < 8; i++) {
            acc += tex.sample(s, in.uv * (1.0f + float(i) * 0.13f) + float2(float(i) * 0.01f));
        }
        return acc * 0.125f;
    }
    """
}
