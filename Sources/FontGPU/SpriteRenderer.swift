// FontGPU/SpriteRenderer.swift
// Draws text and icons from the atlases of a `GlyphCache`, with one draw call for everything.

import FontCore
import FontDrawing
import FontGraphics
import FontLayout
import GPU
import ShaderDialect
import Shaders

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
    private let device: Device, pipeline: GPUPipeline
    private var masks: [GPUTexture] = []
    private var colors: [GPUTexture] = []
    private let pageSize: Int

    /// `target` is the format of what will be drawn into.
    public init(_ device: Device, pageSize: Int, target: GPUPixelFormat = .bgra8) throws(GPUError) {
        precondition(pageSize > 0)
        self.pageSize = pageSize
        self.device = device
        pipeline = try device.makePipeline(GPUPipelineDescriptor(vertex: SpriteShader.corners, fragment: SpriteShader.pixels, target: target))
    }

    /// Sends what is new in the atlases to the GPU. Only what has changed is copied.
    public mutating func update(from cache: inout GlyphCache) throws(GPUError) {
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

    /// Everything needed to draw a batch on something `width` by `height` pixels big. Give it to the device with what you submit next.
    public mutating func command(for batch: SpriteBatch, width: Int, height: Int) throws(GPUError) -> GPUDraw {
        // The arguments: the sprites, the size of the target, and 16 places for textures of each kind.
        var arguments = GPUArguments(try device.temporary(batch.records.span).bound(to: SpriteShader.Sprite.self), SIMD2(Float(width), Float(height)))
        // Places without a texture are never read.
        for list in [masks, colors] {
            for i in 0..<SpriteRendererLimits.pages { arguments.append(i < list.count ? list[i] : .none) }
        }
        return GPUDraw(pipeline, instanceCount: batch.count, arguments)
    }
}

public enum SpriteRendererLimits {
    /// More pages than this of either kind can't be drawn from.
    public static let pages = 16
}

enum SpriteShader {
    /// A `SpriteBatch.Record`.
    struct Sprite: BitwiseCopyable {
        /// Left, top, width and height: in pixels of the target, and of the atlas.
        var frame: SIMD4<Float>, source: SIMD4<Float>
        /// Multiplied by its opacity.
        var color: SIMD4<Float>
        /// 0 for how much is covered, 1 for distances, and 2 for colours.
        var kind: UInt32, page: UInt32
        /// Pixels of the target from the edge to the largest distance.
        var range: Float, unused: Float
    }
    struct Arguments {
        let sprites: Reads<Sprite>, size: float2, masks: Textures<Float>, colors: Textures<Float>
        init(_ p: some ShaderInputs) {
            sprites = p.reads(of: Sprite.self); size = p.value()
            masks = p.textures(of: Float.self, count: SpriteRendererLimits.pages); colors = p.textures(of: Float.self, count: SpriteRendererLimits.pages)
        }
    }
    struct Corner: Varyings {
        var at = float2(), color = float4(), limits = float4(), which = uint2(), range = float()
        mutating func visit(_ v: inout VaryingVisitor) { v.straight(&at); v.flat(&color); v.flat(&limits); v.flat(&which); v.flat(&range) }
    }
    static let corners = Shader.vertex("sprite_corners") { v in
        let a = Arguments(v), s = a.sprites[v.instance], unit = float2(float(v.vertex & 1), float(v.vertex >> 1)), frame = s.frame, source = s.source, p = frame.xy + unit * frame.zw
        let limits = float4(source.xy + 0.5, source.xy + source.zw - 0.5), place = float4(p.x / a.size.x * 2 - 1, 1 - p.y / a.size.y * 2, 0, 1)
        return (place, Corner(at: source.xy + unit * source.zw, color: s.color, limits: limits, which: uint2(s.kind, s.page), range: s.range))
    }
    static let pixels = Shader.fragment("sprite_pixels", of: Corner.self) { pixel($1, Arguments($0)) }

    @OnGPU private static func pixel(_ c: Corner, _ a: Arguments) -> float4 {
        if c.which.x == 0 { return c.color * a.masks[c.which.y][uint2(c.at)].r }
        if c.which.x == 2 { return a.colors[c.which.y][uint2(c.at)] * c.color.a }
        // Neighbours in the atlas must not show at the edges.
        let d = a.masks[c.which.y].sample(clamp(c.at, c.limits.xy, c.limits.zw), Sampler(.linear, inPixels: true)).r
        return c.color * saturate((d * 255 - 128) / 127 * c.range + 0.5)
    }
}
