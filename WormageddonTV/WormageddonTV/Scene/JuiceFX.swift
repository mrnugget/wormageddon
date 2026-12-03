import SpriteKit

// "Juice": the screen shake, particles, flashes and pop-text that make every
// hit feel heavy. Everything here is generated in code (no particle files or
// extra image assets) and keeps to the Sonnenfleck palette in `Art`.

// MARK: - Generated textures

enum FXTextures {
    /// Soft round blob: glows, fireballs, embers, dust.
    static let softDot: SKTexture = radial(size: 64, stops: [(0.0, 1.0), (0.35, 0.85), (0.7, 0.3), (1.0, 0.0)])
    /// Small crisp dot with a soft edge: sparks, droplets.
    static let hardDot: SKTexture = radial(size: 32, stops: [(0.0, 1.0), (0.6, 1.0), (1.0, 0.0)])
    /// Lumpy gouache-style smoke puff built from overlapping soft circles.
    static let smoke: SKTexture = makeSmoke(size: 96)
    /// Thin bright ring for shockwaves.
    static let ring: SKTexture = radial(size: 128, stops: [(0.0, 0.0), (0.72, 0.0), (0.86, 1.0), (1.0, 0.0)])
    /// Rounded little chunk of dirt or rock.
    static let chunk: SKTexture = makeChunk(size: 20)
    /// Screen vignette: clear centre, dark plum edges.
    static let vignette: SKTexture = radial(size: 256, stops: [(0.0, 0.0), (0.55, 0.0), (0.85, 0.55), (1.0, 1.0)], rgb: (0.10, 0.04, 0.14), extend: true)

    private static func context(width: Int, height: Int) -> CGContext? {
        return CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )
    }

    private static func texture(from ctx: CGContext) -> SKTexture {
        guard let image = ctx.makeImage() else { return SKTexture() }
        let tex = SKTexture(cgImage: image)
        tex.filteringMode = .linear
        return tex
    }

    /// Radial gradient: `stops` are (location 0...1, alpha).
    private static func radial(size: Int, stops: [(CGFloat, CGFloat)], rgb: (CGFloat, CGFloat, CGFloat) = (1, 1, 1), extend: Bool = false) -> SKTexture {
        guard let ctx = context(width: size, height: size) else { return SKTexture() }
        let colors: [CGColor] = stops.map { CGColor(red: rgb.0, green: rgb.1, blue: rgb.2, alpha: $0.1) }
        var locations: [CGFloat] = stops.map { $0.0 }
        guard let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors as CFArray, locations: &locations) else {
            return SKTexture()
        }
        let c = CGPoint(x: CGFloat(size) * 0.5, y: CGFloat(size) * 0.5)
        // For the vignette the gradient reaches the corners, not just the edges.
        let radius: CGFloat = extend ? CGFloat(size) * 0.5 * 1.414 : CGFloat(size) * 0.5
        ctx.drawRadialGradient(gradient, startCenter: c, startRadius: 0, endCenter: c, endRadius: radius, options: extend ? [.drawsAfterEndLocation] : [])
        return texture(from: ctx)
    }

    private static func makeSmoke(size: Int) -> SKTexture {
        guard let ctx = context(width: size, height: size) else { return SKTexture() }
        let s = CGFloat(size)
        let colors: [CGColor] = [CGColor(red: 1, green: 1, blue: 1, alpha: 0.75), CGColor(red: 1, green: 1, blue: 1, alpha: 0)]
        var locations: [CGFloat] = [0.0, 1.0]
        guard let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors as CFArray, locations: &locations) else {
            return SKTexture()
        }
        let blobs: [(CGFloat, CGFloat, CGFloat)] = [
            (0.50, 0.50, 0.34), (0.36, 0.56, 0.22), (0.64, 0.58, 0.22),
            (0.44, 0.38, 0.20), (0.60, 0.40, 0.19), (0.50, 0.66, 0.18)
        ]
        for (bx, by, br) in blobs {
            let c = CGPoint(x: bx * s, y: by * s)
            ctx.drawRadialGradient(gradient, startCenter: c, startRadius: 0, endCenter: c, endRadius: br * s, options: [])
        }
        return texture(from: ctx)
    }

    private static func makeChunk(size: Int) -> SKTexture {
        guard let ctx = context(width: size, height: size) else { return SKTexture() }
        let s = CGFloat(size)
        let path = CGMutablePath()
        // Irregular pebble
        let pts: [CGPoint] = [
            CGPoint(x: 0.18 * s, y: 0.30 * s), CGPoint(x: 0.45 * s, y: 0.10 * s),
            CGPoint(x: 0.82 * s, y: 0.22 * s), CGPoint(x: 0.90 * s, y: 0.60 * s),
            CGPoint(x: 0.62 * s, y: 0.90 * s), CGPoint(x: 0.22 * s, y: 0.78 * s)
        ]
        path.addLines(between: pts)
        path.closeSubpath()
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        ctx.addPath(path)
        ctx.fillPath()
        return texture(from: ctx)
    }
}

// MARK: - Camera shake (trauma model)

/// Trauma-based shake: events add trauma (0...1), the visible shake is
/// trauma², and offsets come from smooth pseudo-noise instead of white noise,
/// so the camera rattles rather than teleports. Rotation is included because
/// tiny rolls sell impacts far better than translation alone.
struct CameraShake {
    private(set) var trauma: CGFloat = 0
    private var time: Double = 0
    /// Directional one-shot push (recoil), decays fast.
    private var kick = CGVector.zero

    var maxOffset: CGFloat = 46
    var maxAngle: CGFloat = 0.045

    mutating func add(_ amount: CGFloat) {
        trauma = min(1.0, trauma + amount)
    }

    mutating func addKick(dx: CGFloat, dy: CGFloat) {
        kick.dx += dx
        kick.dy += dy
    }

    mutating func update(dt: TimeInterval) -> (offset: CGPoint, angle: CGFloat) {
        time += dt
        let shake = trauma * trauma
        let ox = maxOffset * shake * CameraShake.noise(time, seed: 1.0)
        let oy = maxOffset * shake * CameraShake.noise(time, seed: 2.7)
        let angle = maxAngle * shake * CameraShake.noise(time, seed: 5.3)
        trauma = max(0, trauma - CGFloat(dt) * 1.15)
        let decay = CGFloat(pow(0.0008, dt))
        kick.dx *= decay
        kick.dy *= decay
        return (CGPoint(x: ox + kick.dx, y: oy + kick.dy), angle)
    }

    /// Smooth noise in roughly -1...1 from incommensurate sines.
    private static func noise(_ t: Double, seed: Double) -> CGFloat {
        let a: Double = sin(t * 31.0 + seed * 1.3) * 0.5
        let b: Double = sin(t * 47.3 + seed * 2.1) * 0.3
        let c: Double = sin(t * 73.7 + seed * 0.7) * 0.2
        return CGFloat(a + b + c)
    }
}

// MARK: - Effects

enum JuiceFX {
    // Draw order inside the world fx layer (the view ignores sibling order).
    enum Z {
        static let smoke: CGFloat = 0
        static let debris: CGFloat = 1
        static let glow: CGFloat = 2
        static let fire: CGFloat = 3
        static let ink: CGFloat = 4
        static let sparks: CGFloat = 5
        static let text: CGFloat = 8
    }

    static let fireOrange = SKColor(red: 1.0, green: 0.55, blue: 0.20, alpha: 1)
    static let ember = SKColor(red: 0.85, green: 0.25, blue: 0.18, alpha: 1)

    private static func seq(_ values: [SKColor], _ times: [Double]) -> SKKeyframeSequence {
        return SKKeyframeSequence(keyframeValues: values, times: times.map { NSNumber(value: $0) })
    }

    private static func numSeq(_ values: [CGFloat], _ times: [Double]) -> SKKeyframeSequence {
        return SKKeyframeSequence(keyframeValues: values.map { NSNumber(value: Double($0)) }, times: times.map { NSNumber(value: $0) })
    }

    /// One-shot burst emitter that removes itself once its particles are gone.
    private static func burst(
        _ texture: SKTexture,
        count: Int,
        at position: CGPoint,
        in layer: SKNode,
        z: CGFloat,
        lifetime: CGFloat,
        lifetimeRange: CGFloat = 0,
        speed: CGFloat,
        speedRange: CGFloat = 0,
        angle: CGFloat = .pi * 0.5,
        angleRange: CGFloat = .pi * 2,
        gravity: CGFloat = 0,
        wind: CGFloat = 0,
        scale: CGFloat,
        scaleRange: CGFloat = 0,
        scaleSpeed: CGFloat = 0,
        positionRange: CGVector = .zero,
        color: SKColor = .white,
        colorSequence: SKKeyframeSequence? = nil,
        alpha: CGFloat = 1,
        alphaSpeed: CGFloat = 0,
        alphaSequence: SKKeyframeSequence? = nil,
        rotationSpeed: CGFloat = 0,
        blend: SKBlendMode = .alpha
    ) {
        guard count > 0 else { return }
        let e = SKEmitterNode()
        e.particleTexture = texture
        e.particleBirthRate = 100_000
        e.numParticlesToEmit = count
        e.particleLifetime = lifetime
        e.particleLifetimeRange = lifetimeRange
        e.particleSpeed = speed
        e.particleSpeedRange = speedRange
        e.emissionAngle = angle
        e.emissionAngleRange = angleRange
        e.yAcceleration = gravity
        e.xAcceleration = wind
        e.particleScale = scale
        e.particleScaleRange = scaleRange
        e.particleScaleSpeed = scaleSpeed
        e.particlePositionRange = positionRange
        e.particleColorBlendFactor = 1
        e.particleColor = color
        if let colorSequence = colorSequence { e.particleColorSequence = colorSequence }
        e.particleAlpha = alpha
        e.particleAlphaSpeed = alphaSpeed
        if let alphaSequence = alphaSequence { e.particleAlphaSequence = alphaSequence }
        e.particleRotationRange = rotationSpeed != 0 ? .pi * 2 : 0
        e.particleRotationSpeed = rotationSpeed
        e.particleBlendMode = blend
        e.position = position
        e.zPosition = z
        layer.addChild(e)
        let life = TimeInterval(lifetime + lifetimeRange * 0.5 + 0.2)
        e.run(.sequence([.wait(forDuration: life), .removeFromParent()]))
    }

    /// Additive glow sprite that pops and fades.
    private static func flashGlow(at position: CGPoint, in layer: SKNode, size: CGFloat, color: SKColor, alpha: CGFloat, duration: TimeInterval, z: CGFloat, grow: CGFloat = 1.3) {
        let glow = SKSpriteNode(texture: FXTextures.softDot, size: CGSize(width: size, height: size))
        glow.color = color
        glow.colorBlendFactor = 1
        glow.blendMode = .add
        glow.alpha = alpha
        glow.position = position
        glow.zPosition = z
        glow.setScale(0.75)
        layer.addChild(glow)
        let fade = SKAction.fadeOut(withDuration: duration)
        fade.timingMode = .easeIn
        let scale = SKAction.scale(to: grow, duration: duration)
        scale.timingMode = .easeOut
        glow.run(.sequence([.group([fade, scale]), .removeFromParent()]))
    }

    // MARK: Explosions

    /// The full explosion: light bloom, layered fireball, ink-outlined cartoon
    /// core, shockwave rings, embers, terrain-tinted debris and lingering smoke.
    static func explosion(at center: CGPoint, radius: CGFloat, isHoly: Bool, debrisColors: [SKColor], wind: CGFloat, in layer: SKNode) {
        let r = max(20, radius)
        let power = min(1.6, r / 70)

        // 1. Light bloom: briefly lights the terrain and sky around the blast
        flashGlow(at: center, in: layer, size: r * 7.5, color: isHoly ? Art.sun : fireOrange, alpha: 0.75, duration: 0.5, z: Z.glow, grow: 1.15)
        flashGlow(at: center, in: layer, size: r * 3.0, color: Art.cream, alpha: 1.0, duration: 0.16, z: Z.fire + 0.5, grow: 1.4)

        // 2. Layered fireball blobs (additive) that swell and shrink away
        let fireColors: [SKColor] = isHoly ? [Art.cream, Art.sun, Art.sun] : [Art.sun, fireOrange, Art.coral, fireOrange]
        let blobCount = isHoly ? 9 : 6 + Int(power * 2)
        for i in 0..<blobCount {
            let blob = SKSpriteNode(texture: FXTextures.softDot, size: CGSize(width: r * 2.0, height: r * 2.0))
            blob.color = fireColors[i % fireColors.count]
            blob.colorBlendFactor = 1
            blob.blendMode = .add
            blob.position = CGPoint(x: center.x + CGFloat.random(in: -r * 0.35...r * 0.35), y: center.y + CGFloat.random(in: -r * 0.3...r * 0.4))
            blob.zPosition = Z.fire
            blob.setScale(0.25)
            layer.addChild(blob)
            let grow = SKAction.scale(to: CGFloat.random(in: 0.9...1.3), duration: TimeInterval.random(in: 0.08...0.14))
            grow.timingMode = .easeOut
            let rise = SKAction.moveBy(x: wind * 20, y: r * CGFloat.random(in: 0.2...0.6), duration: 0.45)
            rise.timingMode = .easeOut
            let shrink = SKAction.group([.scale(to: 0.2, duration: 0.38), .fadeOut(withDuration: 0.38)])
            blob.run(.sequence([grow, .group([rise, shrink]), .removeFromParent()]))
        }

        // 3. The Sonnenfleck cartoon core: solid colour with a plum ink rim
        let core = SKShapeNode(circleOfRadius: r * 0.8)
        core.position = center
        core.fillColor = isHoly ? Art.sun : SKColor(red: 1.0, green: 0.62, blue: 0.24, alpha: 1)
        core.strokeColor = Art.ink
        core.lineWidth = 5
        core.zPosition = Z.ink
        core.setScale(0.4)
        layer.addChild(core)
        let pop = SKAction.scale(to: 1.25, duration: 0.09)
        pop.timingMode = .easeOut
        core.run(.sequence([pop, .group([.scale(to: 0.6, duration: 0.16), .fadeOut(withDuration: 0.16)]), .removeFromParent()]))

        // 4. Shockwaves: a fast bright one and a slower inked ring
        let wave = SKSpriteNode(texture: FXTextures.ring, size: CGSize(width: r * 2, height: r * 2))
        wave.position = center
        wave.color = Art.cream
        wave.colorBlendFactor = 1
        wave.blendMode = .add
        wave.zPosition = Z.sparks
        wave.setScale(0.3)
        layer.addChild(wave)
        let waveGrow = SKAction.scale(to: 2.6 + power * 0.6, duration: 0.32)
        waveGrow.timingMode = .easeOut
        wave.run(.sequence([.group([waveGrow, .fadeOut(withDuration: 0.32)]), .removeFromParent()]))

        let inkRing = SKShapeNode(circleOfRadius: r)
        inkRing.position = center
        inkRing.strokeColor = isHoly ? Art.sun : Art.cream
        inkRing.lineWidth = isHoly ? 7 : 4.5
        inkRing.fillColor = .clear
        inkRing.zPosition = Z.ink
        inkRing.setScale(0.35)
        layer.addChild(inkRing)
        let ringGrow = SKAction.scale(to: 1.9, duration: 0.42)
        ringGrow.timingMode = .easeOut
        inkRing.run(.sequence([.group([ringGrow, .fadeOut(withDuration: 0.42)]), .removeFromParent()]))

        // 5. Embers / sparks flying out under gravity
        burst(FXTextures.hardDot, count: Int(26 * power) + 10, at: center, in: layer, z: Z.sparks,
              lifetime: 0.75, lifetimeRange: 0.5,
              speed: 520 * power + 160, speedRange: 420,
              gravity: -1100,
              scale: 0.32, scaleRange: 0.18, scaleSpeed: -0.3,
              colorSequence: seq([Art.cream, Art.sun, fireOrange, ember], [0, 0.15, 0.5, 1]),
              alphaSequence: numSeq([1, 1, 0], [0, 0.7, 1]),
              blend: .add)

        // 6. Debris tinted like the ground it was blasted out of
        let palette: [SKColor] = debrisColors.isEmpty ? [Art.inkSoft] : debrisColors
        let perColor = max(3, Int(18 * power) / palette.count)
        for color in palette {
            burst(FXTextures.chunk, count: perColor, at: center, in: layer, z: Z.debris,
                  lifetime: 1.1, lifetimeRange: 0.6,
                  speed: 420 * power + 120, speedRange: 340,
                  angle: .pi * 0.5, angleRange: .pi * 1.3,
                  gravity: -1500,
                  scale: 0.75, scaleRange: 0.5,
                  positionRange: CGVector(dx: r * 0.5, dy: r * 0.3),
                  color: color,
                  alphaSequence: numSeq([1, 1, 0], [0, 0.75, 1]),
                  rotationSpeed: 9)
        }

        // 7. Thick lingering gouache smoke drifting with the wind
        let smokeTint = isHoly ? Art.cream : SKColor(red: 0.80, green: 0.72, blue: 0.74, alpha: 1)
        burst(FXTextures.smoke, count: Int(10 * power) + 6, at: center, in: layer, z: Z.smoke,
              lifetime: 2.0, lifetimeRange: 1.0,
              speed: 70, speedRange: 70,
              gravity: 40, wind: wind * 90,
              scale: 0.55 * power + 0.3, scaleRange: 0.3, scaleSpeed: 0.45,
              positionRange: CGVector(dx: r * 0.9, dy: r * 0.7),
              colorSequence: seq([SKColor(red: 0.30, green: 0.18, blue: 0.24, alpha: 1), smokeTint, smokeTint], [0, 0.25, 1]),
              alphaSequence: numSeq([0, 0.75, 0.5, 0], [0, 0.08, 0.5, 1]),
              rotationSpeed: 0.6)

        // 8. Smouldering crater: embers keep drifting up for a moment
        let smoulder = SKEmitterNode()
        smoulder.particleTexture = FXTextures.softDot
        smoulder.particleBirthRate = 26 * power
        smoulder.particleLifetime = 0.9
        smoulder.particleLifetimeRange = 0.4
        smoulder.particleSpeed = 40
        smoulder.particleSpeedRange = 30
        smoulder.emissionAngle = .pi * 0.5
        smoulder.emissionAngleRange = 0.8
        smoulder.particlePositionRange = CGVector(dx: r * 1.4, dy: r * 0.6)
        smoulder.particleScale = 0.14
        smoulder.particleScaleRange = 0.08
        smoulder.particleScaleSpeed = -0.1
        smoulder.particleColorBlendFactor = 1
        smoulder.particleColorSequence = seq([Art.sun, fireOrange, ember], [0, 0.4, 1])
        smoulder.particleAlphaSequence = numSeq([0, 1, 0], [0, 0.2, 1])
        smoulder.particleBlendMode = .add
        smoulder.xAcceleration = wind * 50
        smoulder.position = CGPoint(x: center.x, y: center.y - r * 0.4)
        smoulder.zPosition = Z.sparks
        layer.addChild(smoulder)
        smoulder.run(.sequence([
            .wait(forDuration: 1.4),
            .run { [weak smoulder] in smoulder?.particleBirthRate = 0 },
            .wait(forDuration: 1.4),
            .removeFromParent()
        ]))

        if isHoly {
            holyRays(at: center, in: layer)
            burst(FXTextures.hardDot, count: 40, at: center, in: layer, z: Z.sparks,
                  lifetime: 1.4, lifetimeRange: 0.6, speed: 260, speedRange: 200,
                  gravity: -120, scale: 0.25, scaleRange: 0.15, scaleSpeed: -0.12,
                  colorSequence: seq([Art.cream, Art.sun], [0, 1]),
                  alphaSequence: numSeq([1, 1, 0], [0, 0.6, 1]),
                  blend: .add)
        }
    }

    /// Rotating golden god-rays for the Holy Grenade.
    private static func holyRays(at center: CGPoint, in layer: SKNode) {
        let rays = SKNode()
        rays.position = center
        rays.zPosition = Z.glow + 0.5
        for i in 0..<12 {
            let ray = SKSpriteNode(texture: FXTextures.softDot, size: CGSize(width: 70, height: 900))
            ray.anchorPoint = CGPoint(x: 0.5, y: 0.0)
            ray.color = Art.sun
            ray.colorBlendFactor = 1
            ray.blendMode = .add
            ray.alpha = 0.32
            ray.zRotation = CGFloat(i) / 12 * .pi * 2
            rays.addChild(ray)
        }
        rays.setScale(0.2)
        layer.addChild(rays)
        let open = SKAction.scale(to: 1.0, duration: 0.35)
        open.timingMode = .easeOut
        rays.run(.sequence([
            .group([open, .rotate(byAngle: 0.9, duration: 1.4), .sequence([.wait(forDuration: 0.6), .fadeOut(withDuration: 0.8)])]),
            .removeFromParent()
        ]))
    }

    /// Brief full-screen flash in camera space; strength fades with distance
    /// from the view centre so far-away blasts don't blind the player.
    static func screenFlash(in hud: SKNode, color: SKColor, alpha: CGFloat, duration: TimeInterval = 0.14) {
        guard alpha > 0.02 else { return }
        let flash = SKSpriteNode(color: color, size: CGSize(width: WorldConstants.viewportWidth * 1.2, height: WorldConstants.viewportHeight * 1.2))
        flash.blendMode = .add
        flash.alpha = alpha
        flash.zPosition = 80
        hud.addChild(flash)
        flash.run(.sequence([.fadeOut(withDuration: duration), .removeFromParent()]))
    }

    // MARK: Smaller effects

    static func muzzleFlash(at point: CGPoint, angle: CGFloat, in layer: SKNode) {
        flashGlow(at: point, in: layer, size: 90, color: Art.sun, alpha: 0.95, duration: 0.10, z: Z.fire, grow: 1.5)
        burst(FXTextures.hardDot, count: 10, at: point, in: layer, z: Z.sparks,
              lifetime: 0.22, lifetimeRange: 0.1, speed: 520, speedRange: 240,
              angle: angle, angleRange: 0.55, gravity: -400,
              scale: 0.22, scaleRange: 0.1, scaleSpeed: -0.6,
              colorSequence: seq([Art.cream, Art.sun, fireOrange], [0, 0.4, 1]),
              blend: .add)
    }

    static func dust(at point: CGPoint, in layer: SKNode, amount: Int, spread: CGFloat = 24, tint: SKColor = Art.cream) {
        burst(FXTextures.smoke, count: amount, at: point, in: layer, z: Z.smoke,
              lifetime: 0.55, lifetimeRange: 0.25, speed: 90, speedRange: 60,
              angle: .pi * 0.5, angleRange: .pi * 0.9, gravity: 60,
              scale: 0.22, scaleRange: 0.1, scaleSpeed: 0.35,
              positionRange: CGVector(dx: spread, dy: 4),
              color: tint, alphaSequence: numSeq([0.7, 0.45, 0], [0, 0.5, 1]))
    }

    static func hitSparks(at point: CGPoint, in layer: SKNode, color: SKColor) {
        burst(FXTextures.hardDot, count: 12, at: point, in: layer, z: Z.sparks,
              lifetime: 0.35, lifetimeRange: 0.15, speed: 340, speedRange: 160,
              gravity: -600, scale: 0.26, scaleRange: 0.1, scaleSpeed: -0.5,
              colorSequence: seq([Art.cream, color], [0, 1]), blend: .add)
        let ring = SKSpriteNode(texture: FXTextures.ring, size: CGSize(width: 30, height: 30))
        ring.position = point
        ring.color = Art.cream
        ring.colorBlendFactor = 1
        ring.blendMode = .add
        ring.zPosition = Z.sparks
        layer.addChild(ring)
        ring.run(.sequence([.group([.scale(to: 3.2, duration: 0.2), .fadeOut(withDuration: 0.2)]), .removeFromParent()]))
    }

    static func confetti(at point: CGPoint, in layer: SKNode, colors: [SKColor]) {
        for c in colors {
            burst(FXTextures.chunk, count: 10, at: point, in: layer, z: Z.sparks,
                  lifetime: 1.3, lifetimeRange: 0.4, speed: 380, speedRange: 160,
                  angle: .pi * 0.5, angleRange: .pi * 0.8, gravity: -700,
                  scale: 0.5, scaleRange: 0.25, color: c,
                  alphaSequence: numSeq([1, 1, 0], [0, 0.7, 1]), rotationSpeed: 12)
        }
    }

    static func waterSplash(at point: CGPoint, in layer: SKNode, waterColor: SKColor) {
        burst(FXTextures.hardDot, count: 34, at: point, in: layer, z: Z.sparks,
              lifetime: 0.85, lifetimeRange: 0.3, speed: 430, speedRange: 220,
              angle: .pi * 0.5, angleRange: .pi * 0.55, gravity: -1300,
              scale: 0.38, scaleRange: 0.2,
              positionRange: CGVector(dx: 26, dy: 0),
              colorSequence: seq([Art.cream, waterColor], [0, 1]),
              alphaSequence: numSeq([1, 0.9, 0], [0, 0.7, 1]))
        burst(FXTextures.smoke, count: 8, at: point, in: layer, z: Z.smoke,
              lifetime: 0.7, speed: 80, speedRange: 40,
              angle: .pi * 0.5, angleRange: .pi * 0.7,
              scale: 0.4, scaleSpeed: 0.5, positionRange: CGVector(dx: 30, dy: 0),
              color: Art.cream, alphaSequence: numSeq([0.8, 0], [0, 1]))
        // Ripple rings on the surface
        for k in 0..<2 {
            let ripple = SKShapeNode(ellipseOf: CGSize(width: 60, height: 14))
            ripple.strokeColor = Art.cream
            ripple.lineWidth = 3
            ripple.fillColor = .clear
            ripple.position = point
            ripple.zPosition = Z.ink
            ripple.alpha = 0
            layer.addChild(ripple)
            ripple.run(.sequence([
                .wait(forDuration: 0.12 * Double(k)),
                .fadeAlpha(to: 0.9, duration: 0.02),
                .group([.scale(to: 3.4, duration: 0.7), .fadeOut(withDuration: 0.7)]),
                .removeFromParent()
            ]))
        }
    }

    // MARK: Projectile trails

    /// A continuous trail emitter that lives in the fx layer (so its particles
    /// stay in world space). Move it with the projectile, then `retire` it.
    static func makeTrail(for weapon: WeaponKind, isSubmunition: Bool, in layer: SKNode) -> SKNode? {
        let container = SKNode()
        container.zPosition = Z.smoke
        switch weapon {
        case .bazooka, .airstrike:
            let smoke = SKEmitterNode()
            smoke.particleTexture = FXTextures.smoke
            smoke.particleBirthRate = 70
            smoke.particleLifetime = 1.0
            smoke.particleLifetimeRange = 0.4
            smoke.particleSpeed = 12
            smoke.particleSpeedRange = 10
            smoke.emissionAngleRange = .pi * 2
            smoke.particleScale = 0.16
            smoke.particleScaleSpeed = 0.42
            smoke.particleColorBlendFactor = 1
            smoke.particleColor = Art.cream
            smoke.particleAlphaSequence = numSeq([0.7, 0.35, 0], [0, 0.4, 1])
            smoke.particleRotationRange = .pi * 2
            smoke.targetNode = layer
            container.addChild(smoke)

            let flame = SKEmitterNode()
            flame.particleTexture = FXTextures.softDot
            flame.particleBirthRate = 160
            flame.particleLifetime = 0.16
            flame.particleLifetimeRange = 0.06
            flame.particleSpeed = 20
            flame.emissionAngleRange = .pi * 2
            flame.particleScale = 0.34
            flame.particleScaleSpeed = -1.6
            flame.particleColorBlendFactor = 1
            flame.particleColorSequence = seq([Art.cream, Art.sun, fireOrange], [0, 0.3, 1])
            flame.particleBlendMode = .add
            flame.targetNode = layer
            flame.zPosition = Z.fire
            container.addChild(flame)

        case .grenade, .clusterBomb, .bananaBomb:
            let streak = SKEmitterNode()
            streak.particleTexture = FXTextures.softDot
            streak.particleBirthRate = isSubmunition ? 50 : 70
            streak.particleLifetime = 0.3
            streak.particleScale = isSubmunition ? 0.18 : 0.26
            streak.particleScaleSpeed = -0.7
            streak.particleColorBlendFactor = 1
            streak.particleColor = weapon == .bananaBomb ? Art.sun : Art.cream
            streak.particleAlpha = 0.45
            streak.particleAlphaSpeed = -1.4
            streak.particleBlendMode = .add
            streak.targetNode = layer
            container.addChild(streak)

        case .holyGrenade:
            let glitter = SKEmitterNode()
            glitter.particleTexture = FXTextures.hardDot
            glitter.particleBirthRate = 90
            glitter.particleLifetime = 0.7
            glitter.particleLifetimeRange = 0.3
            glitter.particleSpeed = 30
            glitter.particleSpeedRange = 25
            glitter.emissionAngleRange = .pi * 2
            glitter.yAcceleration = -80
            glitter.particleScale = 0.2
            glitter.particleScaleRange = 0.1
            glitter.particleScaleSpeed = -0.25
            glitter.particleColorBlendFactor = 1
            glitter.particleColorSequence = seq([Art.cream, Art.sun], [0, 1])
            glitter.particleBlendMode = .add
            glitter.targetNode = layer
            container.addChild(glitter)

        case .dynamite:
            let fuse = SKEmitterNode()
            fuse.particleTexture = FXTextures.hardDot
            fuse.particleBirthRate = 60
            fuse.particleLifetime = 0.35
            fuse.particleLifetimeRange = 0.15
            fuse.particleSpeed = 150
            fuse.particleSpeedRange = 80
            fuse.emissionAngle = .pi * 0.5
            fuse.emissionAngleRange = 1.4
            fuse.yAcceleration = -700
            fuse.particleScale = 0.16
            fuse.particleScaleSpeed = -0.4
            fuse.particleColorBlendFactor = 1
            fuse.particleColorSequence = seq([Art.cream, Art.sun, fireOrange], [0, 0.4, 1])
            fuse.particleBlendMode = .add
            fuse.position = CGPoint(x: 0, y: 20)
            fuse.targetNode = layer
            fuse.zPosition = Z.sparks
            container.addChild(fuse)

        case .sheep, .shotgun, .firePunch, .rope, .jetpack, .baseballBat, .blowtorch, .teleport:
            return nil
        }
        layer.addChild(container)
        return container
    }

    /// Stops emitting but lets the existing trail fade naturally before removal.
    static func retireTrail(_ trail: SKNode) {
        for child in trail.children {
            if let emitter = child as? SKEmitterNode {
                emitter.particleBirthRate = 0
            }
        }
        trail.run(.sequence([.wait(forDuration: 1.6), .removeFromParent()]))
    }

    // MARK: Text

    /// Damage number that punches in with overshoot, scaled by how much it hurt.
    static func damageNumber(_ amount: Int, at point: CGPoint, in layer: SKNode) {
        let big = amount >= 40
        let color: SKColor = big ? Art.sun : (amount >= 20 ? Art.coral : SKColor(red: 1.0, green: 0.62, blue: 0.56, alpha: 1))
        let size: CGFloat = 28 + min(CGFloat(amount), 70) * 0.42
        let label = SKLabelNode(attributedText: Art.outlinedText("-\(amount)", size: size, color: color))
        let shadow = SKLabelNode(attributedText: Art.outlinedText("-\(amount)", size: size, color: Art.ink, outline: Art.ink))
        shadow.position = CGPoint(x: 0, y: -4)
        shadow.alpha = 0.55
        shadow.zPosition = -1
        label.addChild(shadow)
        label.position = CGPoint(x: point.x + CGFloat.random(in: -14...14), y: point.y + 40)
        label.zPosition = Z.text
        label.zRotation = CGFloat.random(in: -0.12...0.12)
        label.setScale(0.2)
        layer.addChild(label)

        let up = SKAction.scale(to: big ? 1.5 : 1.3, duration: 0.09)
        up.timingMode = .easeOut
        let settle = SKAction.scale(to: 1.0, duration: 0.10)
        settle.timingMode = .easeInEaseOut
        let drift = SKAction.moveBy(x: CGFloat.random(in: -26...26), y: 78, duration: 1.2)
        drift.timingMode = .easeOut
        label.run(.sequence([
            up, settle,
            .group([drift, .rotate(toAngle: 0, duration: 0.3), .sequence([.wait(forDuration: 0.65), .fadeOut(withDuration: 0.5)])]),
            .removeFromParent()
        ]))
    }

    /// Big centre-screen announcer stinger ("DOPPELTREFFER!") in camera space,
    /// with a spinning sunburst behind it.
    static func announce(_ text: String, subtitle: String? = nil, color: SKColor, in hud: SKNode) {
        let root = SKNode()
        root.position = CGPoint(x: 0, y: 150)
        root.zPosition = 40
        hud.addChild(root)

        let burstNode = SKNode()
        for i in 0..<14 {
            let ray = SKSpriteNode(texture: FXTextures.softDot, size: CGSize(width: 46, height: 420))
            ray.anchorPoint = CGPoint(x: 0.5, y: 0)
            ray.color = color
            ray.colorBlendFactor = 1
            ray.blendMode = .add
            ray.alpha = 0.22
            ray.zRotation = CGFloat(i) / 14 * .pi * 2
            burstNode.addChild(ray)
        }
        burstNode.zPosition = -2
        burstNode.setScale(0.2)
        root.addChild(burstNode)
        burstNode.run(.group([.scale(to: 1.0, duration: 0.25), .rotate(byAngle: 1.2, duration: 1.6)]))

        let label = SKLabelNode(attributedText: Art.outlinedText(text, size: 78, color: color))
        label.verticalAlignmentMode = .center
        let shadow = SKLabelNode(attributedText: Art.outlinedText(text, size: 78, color: Art.ink, outline: Art.ink))
        shadow.verticalAlignmentMode = .center
        shadow.position = CGPoint(x: 0, y: -7)
        shadow.alpha = 0.6
        shadow.zPosition = -1
        label.addChild(shadow)
        root.addChild(label)

        if let subtitle = subtitle {
            let sub = SKLabelNode(attributedText: Art.outlinedText(subtitle, size: 34, color: Art.cream))
            sub.verticalAlignmentMode = .center
            sub.position = CGPoint(x: 0, y: -62)
            root.addChild(sub)
        }

        root.setScale(2.6)
        root.alpha = 0
        root.zRotation = -0.1
        let slam = SKAction.group([.scale(to: 1.0, duration: 0.16), .fadeIn(withDuration: 0.08), .rotate(toAngle: 0.02, duration: 0.16)])
        slam.timingMode = .easeIn
        let wobble = SKAction.sequence([.scale(to: 1.08, duration: 0.07), .scale(to: 1.0, duration: 0.09)])
        let out = SKAction.group([.scale(to: 0.6, duration: 0.22), .fadeOut(withDuration: 0.22), .moveBy(x: 0, y: 60, duration: 0.22)])
        root.run(.sequence([slam, wobble, .wait(forDuration: 1.0), out, .removeFromParent()]))
    }

    // MARK: Atmosphere

    static func makeVignette() -> SKSpriteNode {
        let v = SKSpriteNode(texture: FXTextures.vignette, size: CGSize(width: WorldConstants.viewportWidth, height: WorldConstants.viewportHeight))
        v.alpha = 0.42
        v.zPosition = -10
        return v
    }

    /// Slowly turning soft light shafts behind the sun.
    static func makeSunRays(color: SKColor) -> SKNode {
        let rays = SKNode()
        let count = 9
        for i in 0..<count {
            let ray = SKSpriteNode(texture: FXTextures.softDot, size: CGSize(width: CGFloat(110 + (i % 3) * 40), height: 1500))
            ray.anchorPoint = CGPoint(x: 0.5, y: 0.0)
            ray.color = color
            ray.colorBlendFactor = 1
            ray.blendMode = .add
            ray.alpha = 0.07 + CGFloat(i % 2) * 0.03
            ray.zRotation = CGFloat(i) / CGFloat(count) * .pi * 2
            rays.addChild(ray)
            // Each shaft breathes on its own rhythm
            let breathe = SKAction.sequence([
                .fadeAlpha(to: ray.alpha * 0.4, duration: 2.5 + Double(i % 4) * 0.7),
                .fadeAlpha(to: ray.alpha, duration: 2.5 + Double(i % 3) * 0.9)
            ])
            ray.run(.repeatForever(breathe))
        }
        rays.run(.repeatForever(.rotate(byAngle: .pi * 2, duration: 240)))
        return rays
    }

    /// Glints that twinkle on the water surface.
    static func makeWaterGlint() -> SKSpriteNode {
        let glint = SKSpriteNode(texture: FXTextures.softDot, size: CGSize(width: 34, height: 6))
        glint.color = Art.cream
        glint.colorBlendFactor = 1
        glint.blendMode = .add
        glint.alpha = 0
        return glint
    }
}
