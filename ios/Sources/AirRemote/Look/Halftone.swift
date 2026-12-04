#if canImport(MetalKit)
import SwiftUI
import MetalKit
import QuartzCore
import simd

/// The cover's halftone, in Metal: SuperAir's own shader, line for line from its AGSL.
///
/// A halftone is a picture drawn in dot area, so the wave is in the area: one slow swell crosses
/// the field and the dots grow and shrink with it. Near-black ground, dim gold dots. It is the
/// only ornament the pad has.
let halftoneSource = """
#include <metal_stdlib>
using namespace metal;

struct Out { float4 position [[position]]; };

vertex Out halftoneVertex(uint id [[vertex_id]]) {
    float2 p = float2((id << 1) & 2, id & 2);
    Out o;
    o.position = float4(p * 2.0 - 1.0, 0.0, 1.0);
    return o;
}

struct Uniforms {
    float2 resolution;
    float time;
    float pitch;
    float speed;
    float contrast;
    float angle;
    float pad;
    float4 ground;
    float4 ink;
};

static float2 rot(float2 p, float a) {
    float c = cos(a), s = sin(a);
    return float2(c * p.x - s * p.y, s * p.x + c * p.y);
}

fragment float4 halftoneFragment(Out in [[stage_in]], constant Uniforms &u [[buffer(0)]]) {
    float2 res = u.resolution;
    float2 p = (in.position.xy - 0.5 * res) / min(res.x, res.y);
    float2 q = rot(p, u.angle);
    float2 f = fract(q * u.pitch) - 0.5;
    float wave = sin(q.x * 3.0 + u.time * u.speed) * 0.5 +
                 sin(q.y * 2.2 - u.time * u.speed * 0.7) * 0.5;
    float radius = (0.16 + 0.30 * (wave * 0.5 + 0.5)) * u.contrast;
    float dot = smoothstep(radius, radius - 0.06, length(f));
    return mix(u.ground, u.ink, dot);
}
"""

struct HalftoneUniforms {
    var resolution: SIMD2<Float> = .zero
    var time: Float = 0
    var pitch: Float = 22
    var speed: Float = 0.5
    var contrast: Float = 0.8
    var angle: Float = 0.4
    var pad: Float = 0
    /// 141210 and 3A2E0E: the cover's ground and dots. Written as they are, into a non-sRGB target.
    var ground = SIMD4<Float>(0x14, 0x12, 0x10, 0xFF) / 255
    var ink = SIMD4<Float>(0x3A, 0x2E, 0x0E, 0xFF) / 255
}

public final class HalftoneRenderer {
    public let device: MTLDevice
    let queue: MTLCommandQueue
    let pipeline: MTLRenderPipelineState

    public init?() {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue(),
              let library = try? device.makeLibrary(source: halftoneSource, options: nil) else { return nil }
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = library.makeFunction(name: "halftoneVertex")
        descriptor.fragmentFunction = library.makeFunction(name: "halftoneFragment")
        descriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
        guard let pipeline = try? device.makeRenderPipelineState(descriptor: descriptor) else { return nil }
        self.device = device
        self.queue = queue
        self.pipeline = pipeline
    }

    /// The cover's dots are about nine points apart on a pad of any size. Its shader counts its
    /// pitch across the pad's short side, so here the pitch follows the size instead.
    static let dotSpacing: Float = 9

    func encode(into pass: MTLRenderPassDescriptor, buffer: MTLCommandBuffer, width: Int, height: Int, time: Float,
                scale: Float) {
        var u = HalftoneUniforms()
        u.resolution = SIMD2(Float(width), Float(height))
        u.time = time
        u.pitch = Float(min(width, height)) / (Self.dotSpacing * max(scale, 1))
        guard let encoder = buffer.makeRenderCommandEncoder(descriptor: pass) else { return }
        encoder.setRenderPipelineState(pipeline)
        encoder.setFragmentBytes(&u, length: MemoryLayout<HalftoneUniforms>.stride, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
    }

    /// A still, for pictures of the screens made on a Mac.
    public func still(width: Int, height: Int, time: Float = 4, scale: Float = 3) -> CGImage? {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: width,
                                                                  height: height, mipmapped: false)
        descriptor.usage = [.renderTarget, .shaderRead]
        descriptor.storageMode = .shared
        guard let texture = device.makeTexture(descriptor: descriptor),
              let buffer = queue.makeCommandBuffer() else { return nil }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = texture
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        encode(into: pass, buffer: buffer, width: width, height: height, time: time, scale: scale)
        buffer.commit()
        buffer.waitUntilCompleted()
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        texture.getBytes(&bytes, bytesPerRow: width * 4, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
        guard let provider = CGDataProvider(data: Data(bytes) as CFData) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                       space: CGColorSpace(name: CGColorSpace.sRGB)!,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue
                                                | CGBitmapInfo.byteOrder32Little.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}

public final class HalftoneCoordinator: NSObject, MTKViewDelegate {
    let renderer = HalftoneRenderer()
    private let start = CACurrentMediaTime()

    public func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    public func draw(in view: MTKView) {
        guard let renderer, let drawable = view.currentDrawable,
              let pass = view.currentRenderPassDescriptor,
              let buffer = renderer.queue.makeCommandBuffer() else { return }
        renderer.encode(into: pass, buffer: buffer, width: drawable.texture.width, height: drawable.texture.height,
                        time: Float(CACurrentMediaTime() - start),
                        scale: Float(view.drawableSize.width / max(view.bounds.width, 1)))
        buffer.present(drawable)
        buffer.commit()
    }
}

#if os(iOS)
typealias LookRepresentable = UIViewRepresentable
#else
typealias LookRepresentable = NSViewRepresentable
#endif

/// The live halftone. Drawing only: touches go to whatever is laid over it.
struct LiveHalftone: LookRepresentable {
    func makeCoordinator() -> HalftoneCoordinator { HalftoneCoordinator() }

    private func make(_ context: Context) -> MTKView {
        let view = MTKView(frame: .zero, device: context.coordinator.renderer?.device)
        view.delegate = context.coordinator
        view.colorPixelFormat = .bgra8Unorm
        view.framebufferOnly = true
        view.clearColor = MTLClearColorMake(0x14 / 255, 0x12 / 255, 0x10 / 255, 1)
        // The swell is slow: thirty frames show it as well as sixty, for half the battery.
        view.preferredFramesPerSecond = 30
        #if os(iOS)
        view.isUserInteractionEnabled = false
        #endif
        return view
    }

    #if os(iOS)
    func makeUIView(context: Context) -> MTKView { make(context) }
    func updateUIView(_ view: MTKView, context: Context) {}
    #else
    func makeNSView(context: Context) -> MTKView { make(context) }
    func updateNSView(_ view: MTKView, context: Context) {}
    #endif
}

/// The halftone, live, or as a still when one is given (the Mac's pictures of the screens).
public struct Halftone: View {
    var still: CGImage?

    public init(still: CGImage? = nil) { self.still = still }

    public var body: some View {
        if let still {
            Color.clear.overlay(Image(decorative: still, scale: 3).resizable().scaledToFill()).clipped()
        } else {
            LiveHalftone()
        }
    }
}
#endif
