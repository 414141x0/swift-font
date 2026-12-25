// FontGPU/SpriteRenderer.swift
// Draws text and icons from the atlases of a `GlyphCache`, with one draw call for everything.

import FontCore
import FontDrawing
import FontGraphics
import FontLayout
import GPU

/// The sprites of a frame.
public struct SpriteBatch: Sendable {
    /// As the shader reads it: 64 bytes.
    typealias Record = InlineArray<4, SIMD4<Float>>
    private(set) var records: [Record] = []
    public var count: Int { records.count }

    public init() {}

    public mutating func removeAll() { records.removeAll(keepingCapacity: true) }

    public mutating func append(_ s: Sprite) { records.append(Self.record(s)) }
    private static func record(_ s: Sprite) -> Record {
        let kind: UInt32, range: Float
        switch s.kind {
        case .mask: kind = 0; range = 0
        case .distance(let r): kind = 1; range = r
        case .color: kind = 2; range = 0
        }
        let a = s.color.w
        return [
            SIMD4(s.frame.minX, s.frame.minY, s.frame.width, s.frame.height),
            SIMD4(Float(s.source.x), Float(s.source.y), Float(s.source.width), Float(s.source.height)),
            SIMD4(s.color.x * a, s.color.y * a, s.color.z * a, a),
            SIMD4(Float(bitPattern: kind), Float(bitPattern: UInt32(truncatingIfNeeded: s.page)), range, 0)]
    }

    /// Adds everything there is to draw for a layout. See `GlyphCache.forEachSprite`.
    @discardableResult
    public mutating func append(
        _ layout: borrowing TextLayout, at origin: LayoutPoint = .zero, scale: Float = 1, color: (Int) -> RGBA, from cache: inout GlyphCache
    ) -> Bool {
        var list = records
        records = []
        let isComplete = cache.forEachSprite(of: layout, at: origin, scale: scale, color: color) { list.append(Self.record($0)) }
        records = list
        return isComplete
    }
}

/// Owns copies of the atlases on the GPU, and keeps them up to date.
public struct SpriteRenderer<Device: GPUDevice>: ~Copyable {
    private let pipeline: GPUPipeline
    private var masks: [GPUTexture] = []
    private var colors: [GPUTexture] = []
    private let pageSize: Int
    private var frames: GPUFrameBuffer

    /// `target` is the format of what will be drawn into, and `framesInFlight` how many frames the GPU may be behind.
    public init(_ device: inout Device, pageSize: Int, target: GPUPixelFormat = .bgra8, framesInFlight: Int = 3) throws(GPUError) {
        precondition(pageSize > 0)
        self.pageSize = pageSize
        frames = GPUFrameBuffer(framesInFlight: framesInFlight)
        pipeline = try device.makePipeline(GPUPipelineDescriptor(source: SpriteShader.metal, vertex: "sprite_vertex", fragment: "sprite_fragment", target: target))
    }

    /// Sends what is new in the atlases to the GPU. Only what has changed is copied.
    public mutating func update(from cache: inout GlyphCache, with device: inout Device) throws(GPUError) {
        var changes: [(isColor: Bool, page: Int, rect: PixelRect)] = []
        cache.takeChanges { changes.append(($0, $1, $2)) }
        for c in changes {
            let format: GPUPixelFormat = c.isColor ? .rgba8 : .r8, size = c.isColor ? 4 : 1
            while (c.isColor ? colors.count : masks.count) <= c.page {
                let t = try device.makeTexture(width: pageSize, height: pageSize, format: format)
                if c.isColor { colors.append(t) } else { masks.append(t) }
            }
            // Rows of the changed part, one after another.
            var pixels: [UInt8] = []
            pixels.reserveCapacity(c.rect.width &* c.rect.height &* size)
            func copy(_ page: Span<UInt8>) {
                for y in c.rect.y..<c.rect.y &+ c.rect.height {
                    let start = (y &* pageSize &+ c.rect.x) &* size
                    for i in start..<start &+ c.rect.width &* size { pixels.append(page[i]) }
                }
            }
            if c.isColor { cache.colors.withPage(c.page, copy) } else { cache.masks.withPage(c.page, copy) }
            try device.write(pixels.span, bytesPerRow: c.rect.width &* size, to: c.isColor ? colors[c.page] : masks[c.page],
                             x: c.rect.x, y: c.rect.y, width: c.rect.width, height: c.rect.height)
        }
    }

    /// Everything needed to draw a batch on something `width` by `height` pixels big. Give it to the device.
    public mutating func command(for batch: SpriteBatch, width: Int, height: Int, with device: inout Device) throws(GPUError) -> GPUDraw {
        let buffer = try frames.next(batch.records.span.bytes, with: &device)
        // The arguments: the sprites, the size of the target, and 16 places for textures of each kind.
        var arguments = GPUArguments()
        arguments.append(buffer.address)
        arguments.append(SIMD2(Float(width), Float(height)))
        // Places without a texture are never read.
        for list in [masks, colors] {
            for i in 0..<SpriteRendererLimits.pages { arguments.append(i < list.count ? try device.address(of: list[i]) : GPUAddress(rawValue: 0)) }
        }
        return GPUDraw(pipeline, instanceCount: batch.count, arguments: arguments, buffers: [buffer], textures: masks + colors)
    }
}

public enum SpriteRendererLimits {
    /// More pages than this of either kind can't be drawn from.
    public static let pages = 16
}

enum SpriteShader {
    /// Textures are found by their 64-bit addresses, so there is nothing to bind.
    static let metal: String = """
    #include <metal_stdlib>
    using namespace metal;

    struct Sprite {
        float4 frame;   // pixels on the target: x, y, width, height
        float4 source;  // pixels in the atlas
        float4 color;   // premultiplied
        uint kind;      // 0 coverage, 1 distances, 2 colours
        uint page;
        float range;    // pixels on the target from the edge to the largest distance
        uint unused;
    };

    struct Arguments {
        const device Sprite* sprites;
        float2 size;
        texture2d<float> masks[16];
        texture2d<float> colors[16];
    };

    struct Corner {
        float4 position [[position]];
        float2 at;
        float4 color [[flat]];
        float4 limits [[flat]];
        uint2 which [[flat]];
        float range [[flat]];
    };

    vertex Corner sprite_vertex(uint v [[vertex_id]], uint i [[instance_id]], constant Arguments& a [[buffer(0)]]) {
        const device Sprite& s = a.sprites[i];
        float2 unit = float2(v & 1, v >> 1), p = s.frame.xy + unit * s.frame.zw;
        Corner c;
        c.position = float4(p.x / a.size.x * 2 - 1, 1 - p.y / a.size.y * 2, 0, 1);
        c.at = s.source.xy + unit * s.source.zw;
        c.color = s.color;
        c.limits = float4(s.source.xy + 0.5, s.source.xy + s.source.zw - 0.5);
        c.which = uint2(s.kind, s.page);
        c.range = s.range;
        return c;
    }

    fragment float4 sprite_fragment(Corner c [[stage_in]], constant Arguments& a [[buffer(0)]]) {
        constexpr sampler smooth(coord::pixel, filter::linear, address::clamp_to_edge);
        if (c.which.x == 0) { return c.color * a.masks[c.which.y].read(uint2(c.at)).r; }
        if (c.which.x == 2) { return a.colors[c.which.y].read(uint2(c.at)) * c.color.a; }
        // Neighbours in the atlas must not show at the edges.
        float d = a.masks[c.which.y].sample(smooth, clamp(c.at, c.limits.xy, c.limits.zw)).r;
        return c.color * saturate((d * 255 - 128) / 127 * c.range + 0.5);
    }
    """
}
