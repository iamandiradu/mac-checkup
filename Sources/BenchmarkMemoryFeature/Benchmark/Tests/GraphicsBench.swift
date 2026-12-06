import Foundation
import Metal
import CheckupCore

/// Graphics tests in Metal (SMD Win GpuSuiteBenchmark): 3D render off-screen at 1920 × 1080 (16 layers of a 48 × 48 quad
/// grid, 24 lights per pixel → frames/s), compute (4 independent FP32 multiply-add chains → GFLOPS) and memory (blit copy
/// of a 64 MB buffer, read + write → GB/s). Each result is the median of ~200 ms batches timed with GPU timestamps.
/// Apple silicon Macs have one GPU and no eGPU support, so there is no adapter picker.
enum GraphicsBench {
    struct GPUInfo: Equatable, Sendable {
        var name: String
        var cores: Int?
    }

    struct BatchStats: Equatable, Sendable {
        var median: Double
        var min: Double
        var max: Double
        var batches: Int
    }

    struct Result: Equatable, Sendable {
        var renderFPS: BatchStats?
        var computeGFLOPS: BatchStats?
        var memoryGBps: BatchStats?
    }

    enum Failure: Error, Equatable { case noDevice, shader(String), stopped }

    static func info() -> GPUInfo? {
        guard let d = MTLCreateSystemDefaultDevice() else { return nil }
        let cores = (IORegistry.properties(className: "AGXAccelerator")?["gpu-core-count"] as? NSNumber)?.intValue
        return GPUInfo(name: d.name, cores: cores)
    }

    static let width = 1920, height = 1080, layers = 16, grid = 48, lights = 24
    static let computeThreads = 1 << 20, computeIters: UInt32 = 1024
    static let copyBytes = 64 * 1024 * 1024
    static let batchTarget = 0.2

    static let shaderSource = """
    #include <metal_stdlib>
    using namespace metal;
    struct VOut { float4 pos [[position]]; float2 uv; float layer; };
    vertex VOut quad_vs(uint vid [[vertex_id]], uint iid [[instance_id]], constant uint &layer [[buffer(0)]]) {
        const float2 corners[6] = { float2(0,0), float2(1,0), float2(0,1), float2(1,0), float2(1,1), float2(0,1) };
        uint qx = iid % 48u, qy = iid / 48u;
        float2 p = (float2(float(qx), float(qy)) + corners[vid] * 0.96) / 48.0;
        VOut o; o.pos = float4(p * 2.0 - 1.0, 0.0, 1.0); o.uv = p; o.layer = float(layer); return o;
    }
    fragment float4 lit_fs(VOut in [[stage_in]]) {
        float3 n = normalize(float3(sin(in.uv * 12.0 + in.layer), 1.0));
        float3 col = float3(0.0);
        for (int i = 0; i < 24; i++) {
            float a = float(i) * 0.2617 + in.layer * 0.1;
            float3 lp = float3(0.5 + 0.4 * cos(a), 0.5 + 0.4 * sin(a), 0.3);
            float3 l = lp - float3(in.uv, 0.0);
            float d = length(l);
            col += max(dot(n, l / d), 0.0) / (1.0 + 8.0 * d * d) * float3(0.6 + 0.4 * cos(a), 0.6, 0.6 + 0.4 * sin(a));
        }
        return float4(col * 0.15, 0.35);
    }
    kernel void fma_kernel(device float *out [[buffer(0)]], constant uint &iters [[buffer(1)]], uint gid [[thread_position_in_grid]]) {
        float a = float(gid) * 1e-7, b = a + 0.1, c = a + 0.2, d = a + 0.3;
        const float m = 0.999999, k = 1e-6;
        for (uint i = 0; i < iters; i++) { a = fma(a, m, k); b = fma(b, m, k); c = fma(c, m, k); d = fma(d, m, k); }
        out[gid] = a + b + c + d;
    }
    """

    /// Median / min / max of per-batch rates. Pure.
    static func stats(_ rates: [Double]) -> BatchStats? {
        let r = rates.filter { $0.isFinite && $0 > 0 }.sorted()
        guard !r.isEmpty else { return nil }
        return BatchStats(median: MemoryBench.median(r), min: r.first!, max: r.last!, batches: r.count)
    }

    /// Units per batch so one batch takes about `target` seconds. Pure.
    static func calibrate(units: Int, seconds: Double, target: Double = batchTarget, maxUnits: Int = 4096) -> Int {
        guard seconds > 0 else { return units }
        return max(1, min(maxUnits, Int((Double(units) * target / seconds).rounded())))
    }

    static func gpuSeconds(_ cb: MTLCommandBuffer) -> Double {
        let g = cb.gpuEndTime - cb.gpuStartTime
        return g > 0 ? g : 0
    }

    /// Runs the three tests, `secondsPerTest` each. `progress(subKey, index, liveValue)`.
    static func run(secondsPerTest: Double, stop: StopFlag, progress: @escaping @Sendable (String, Int, Double?) -> Void) async -> Swift.Result<Result, Failure> {
        await withCheckedContinuation { c in
            DispatchQueue.global(qos: .userInitiated).async {
                c.resume(returning: runSync(secondsPerTest: secondsPerTest, stop: stop, progress: progress))
            }
        }
    }

    static func runSync(secondsPerTest: Double, stop: StopFlag, progress: @escaping @Sendable (String, Int, Double?) -> Void) -> Swift.Result<Result, Failure> {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else { return .failure(.noDevice) }
        let library: MTLLibrary
        do { library = try device.makeLibrary(source: shaderSource, options: nil) } catch { return .failure(.shader(error.localizedDescription)) }
        var result = Result()

        // 1 3D render
        progress("bench.sub.render", 1, nil)
        if let fps = render(device: device, queue: queue, library: library, seconds: secondsPerTest, stop: stop, progress: progress) {
            result.renderFPS = fps
        }
        if stop.isSet { return .failure(.stopped) }
        // 2 compute
        progress("bench.sub.compute", 2, nil)
        result.computeGFLOPS = compute(device: device, queue: queue, library: library, seconds: secondsPerTest, stop: stop, progress: progress)
        if stop.isSet { return .failure(.stopped) }
        // 3 memory
        progress("bench.sub.gpuMemory", 3, nil)
        result.memoryGBps = memory(device: device, queue: queue, seconds: secondsPerTest, stop: stop, progress: progress)
        if stop.isSet { return .failure(.stopped) }
        return .success(result)
    }

    private static func render(device: MTLDevice, queue: MTLCommandQueue, library: MTLLibrary, seconds: Double, stop: StopFlag,
                               progress: @escaping @Sendable (String, Int, Double?) -> Void) -> BatchStats? {
        let td = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: width, height: height, mipmapped: false)
        td.usage = [.renderTarget]
        td.storageMode = .private
        guard let target = device.makeTexture(descriptor: td),
              let vs = library.makeFunction(name: "quad_vs"), let fs = library.makeFunction(name: "lit_fs") else { return nil }
        let pd = MTLRenderPipelineDescriptor()
        pd.vertexFunction = vs; pd.fragmentFunction = fs
        let ca = pd.colorAttachments[0]!
        ca.pixelFormat = .rgba8Unorm
        ca.isBlendingEnabled = true
        ca.sourceRGBBlendFactor = .sourceAlpha; ca.destinationRGBBlendFactor = .oneMinusSourceAlpha
        ca.sourceAlphaBlendFactor = .one; ca.destinationAlphaBlendFactor = .oneMinusSourceAlpha
        guard let pipeline = try? device.makeRenderPipelineState(descriptor: pd) else { return nil }

        func batch(frames: Int) -> Double? {
            guard let cb = queue.makeCommandBuffer() else { return nil }
            for _ in 0..<frames {
                let rp = MTLRenderPassDescriptor()
                rp.colorAttachments[0].texture = target
                rp.colorAttachments[0].loadAction = .clear
                rp.colorAttachments[0].storeAction = .store
                rp.colorAttachments[0].clearColor = MTLClearColor(red: 0.05, green: 0.05, blue: 0.08, alpha: 1)
                guard let enc = cb.makeRenderCommandEncoder(descriptor: rp) else { return nil }
                enc.setRenderPipelineState(pipeline)
                for l in 0..<layers {
                    var layer = UInt32(l)
                    enc.setVertexBytes(&layer, length: 4, index: 0)
                    enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 6, instanceCount: grid * grid)
                }
                enc.endEncoding()
            }
            cb.commit(); cb.waitUntilCompleted()
            guard cb.status == .completed else { return nil }
            return gpuSeconds(cb)
        }
        return timedBatches(seconds: seconds, stop: stop, run: batch, rate: { units, secs in Double(units) / secs },
                            progress: { progress("bench.sub.render", 1, $0) })
    }

    private static func compute(device: MTLDevice, queue: MTLCommandQueue, library: MTLLibrary, seconds: Double, stop: StopFlag,
                                progress: @escaping @Sendable (String, Int, Double?) -> Void) -> BatchStats? {
        guard let fn = library.makeFunction(name: "fma_kernel"), let pso = try? device.makeComputePipelineState(function: fn),
              let out = device.makeBuffer(length: computeThreads * 4, options: .storageModePrivate) else { return nil }
        func batch(dispatches: Int) -> Double? {
            guard let cb = queue.makeCommandBuffer(), let enc = cb.makeComputeCommandEncoder() else { return nil }
            enc.setComputePipelineState(pso)
            enc.setBuffer(out, offset: 0, index: 0)
            var iters = computeIters
            enc.setBytes(&iters, length: 4, index: 1)
            let tg = MTLSize(width: min(256, pso.maxTotalThreadsPerThreadgroup), height: 1, depth: 1)
            for _ in 0..<dispatches {
                enc.dispatchThreads(MTLSize(width: computeThreads, height: 1, depth: 1), threadsPerThreadgroup: tg)
            }
            enc.endEncoding()
            cb.commit(); cb.waitUntilCompleted()
            guard cb.status == .completed else { return nil }
            return gpuSeconds(cb)
        }
        let flopsPerDispatch = Double(computeThreads) * Double(computeIters) * 8
        return timedBatches(seconds: seconds, stop: stop, run: batch, rate: { units, secs in Double(units) * flopsPerDispatch / secs / 1e9 },
                            progress: { progress("bench.sub.compute", 2, $0) })
    }

    private static func memory(device: MTLDevice, queue: MTLCommandQueue, seconds: Double, stop: StopFlag,
                               progress: @escaping @Sendable (String, Int, Double?) -> Void) -> BatchStats? {
        guard let src = device.makeBuffer(length: copyBytes, options: .storageModePrivate),
              let dst = device.makeBuffer(length: copyBytes, options: .storageModePrivate) else { return nil }
        func batch(copies: Int) -> Double? {
            guard let cb = queue.makeCommandBuffer(), let enc = cb.makeBlitCommandEncoder() else { return nil }
            for i in 0..<copies {
                if i % 2 == 0 { enc.copy(from: src, sourceOffset: 0, to: dst, destinationOffset: 0, size: copyBytes) }
                else { enc.copy(from: dst, sourceOffset: 0, to: src, destinationOffset: 0, size: copyBytes) }
            }
            enc.endEncoding()
            cb.commit(); cb.waitUntilCompleted()
            guard cb.status == .completed else { return nil }
            return gpuSeconds(cb)
        }
        return timedBatches(seconds: seconds, stop: stop, run: batch, rate: { units, secs in Double(units) * Double(copyBytes) * 2 / secs / 1e9 },
                            progress: { progress("bench.sub.gpuMemory", 3, $0) })
    }

    /// Calibrates the batch size to ~200 ms, then runs batches for `seconds` and returns the batch statistics.
    private static func timedBatches(seconds: Double, stop: StopFlag, run: (Int) -> Double?, rate: (Int, Double) -> Double,
                                     progress: (Double) -> Void) -> BatchStats? {
        var units = 2
        // warm-up + calibration
        for _ in 0..<3 {
            guard let s = run(units), s > 0 else { return nil }
            units = calibrate(units: units, seconds: s)
            if stop.isSet { return nil }
        }
        var rates: [Double] = []
        let start = Date()
        while Date().timeIntervalSince(start) < seconds && !stop.isSet {
            guard let s = run(units), s > 0 else { break }
            rates.append(rate(units, s))
            if let m = stats(rates)?.median { progress(m) }
        }
        return stats(rates)
    }
}
