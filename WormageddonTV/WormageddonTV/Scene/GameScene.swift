import SpriteKit
import SwiftUI

/// "Sonnenfleck" art direction: hand-painted gouache storybook islands.
/// One warm plum ink line, golden top-left light, lagoon rim light, and a
/// small shared palette used by every layer (Painter assets, worms, terrain,
/// sky, HUD and SwiftUI menus).
enum Art {
    static let ink = SKColor(red: 0.231, green: 0.133, blue: 0.271, alpha: 1)       // #3B2245
    static let inkDeep = SKColor(red: 0.145, green: 0.086, blue: 0.180, alpha: 1)   // panels
    static let inkSoft = SKColor(red: 0.290, green: 0.196, blue: 0.345, alpha: 1)   // cards, tracks
    static let cream = SKColor(red: 1.0, green: 0.953, blue: 0.863, alpha: 1)       // #FFF3DC
    static let coral = SKColor(red: 0.949, green: 0.329, blue: 0.357, alpha: 1)     // #F2545B
    static let sun = SKColor(red: 1.0, green: 0.788, blue: 0.290, alpha: 1)         // #FFC94A
    static let leaf = SKColor(red: 0.361, green: 0.769, blue: 0.420, alpha: 1)      // #5CC46B
    static let lagoon = SKColor(red: 0.169, green: 0.702, blue: 0.753, alpha: 1)    // #2BB3C0
    static let sky = SKColor(red: 0.298, green: 0.553, blue: 0.965, alpha: 1)       // #4C8DF6

    /// SF Rounded, matching the SwiftUI menus.
    static func font(_ size: CGFloat, _ weight: UIFont.Weight = .heavy) -> UIFont {
        let base = UIFont.systemFont(ofSize: size, weight: weight)
        guard let rounded = base.fontDescriptor.withDesign(.rounded) else { return base }
        return UIFont(descriptor: rounded, size: size)
    }

    /// HUD label in SF Rounded.
    static func label(_ size: CGFloat, _ weight: UIFont.Weight = .heavy, color: SKColor = cream) -> SKLabelNode {
        let label = SKLabelNode(fontNamed: font(size, weight).fontName)
        label.fontSize = size
        label.fontColor = color
        return label
    }

    static func outlinedText(_ text: String, size: CGFloat, color: SKColor, outline: SKColor = ink) -> NSAttributedString {
        let para = NSMutableParagraphStyle()
        para.alignment = .center
        return NSAttributedString(string: text, attributes: [
            .font: font(size, .black),
            .foregroundColor: color,
            .strokeColor: outline,
            .strokeWidth: -5.0,
            .paragraphStyle: para
        ])
    }

    /// Rounded "ink plate" panel with a soft offset shadow, the HUD's one panel style.
    /// Sits at z -1 so labels added next to it at z 0 always draw on top.
    static func panel(_ rect: CGRect, radius: CGFloat, fillAlpha: CGFloat = 0.88, stroke: SKColor = cream.withAlphaComponent(0.20), lineWidth: CGFloat = 2.4) -> SKShapeNode {
        let panel = SKShapeNode(path: CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil))
        panel.fillColor = inkDeep.withAlphaComponent(fillAlpha)
        panel.strokeColor = stroke
        panel.lineWidth = lineWidth
        panel.zPosition = -1
        let shadow = SKShapeNode(path: CGPath(roundedRect: rect.offsetBy(dx: 0, dy: -5), cornerWidth: radius, cornerHeight: radius, transform: nil))
        shadow.fillColor = SKColor(red: 0.08, green: 0.03, blue: 0.10, alpha: 0.32)
        shadow.strokeColor = .clear
        shadow.zPosition = -0.5
        panel.addChild(shadow)
        return panel
    }
}

extension Color {
    init(art: SKColor) { self.init(uiColor: art) }
}

extension WeaponKind {
    /// Bold, simplified Painter sprite for small sizes (HUD chip, held weapon, projectile).
    var smallIconName: String { iconName + "_small" }
}

protocol GameSceneDelegate: AnyObject {
    func gameSceneDidRequestPause()
    func gameSceneDidFinishMatch(winnerTeamIndex: Int?, teams: [TeamState])
}

private struct SurfaceProp {
    let node: SKNode
    let anchor: CGPoint
}

final class GameScene: SKScene {
    weak var gameDelegate: GameSceneDelegate?

    private(set) var engine: GameEngine
    private var lastUpdateTime: TimeInterval = 0
    private var elapsedTime: TimeInterval = 0
    private var renderedTerrainRevision: Int = -1

    // Game feel ("juice"): trauma shake, hit-stop, slow motion, zoom punch
    private var cameraShake = CameraShake()
    private var cameraBasePosition = CGPoint.zero
    private var cameraBaseScale: CGFloat = 1.0
    private var zoomPunch: CGFloat = 0
    private var hitStopRemaining: TimeInterval = 0
    private var slowMoRemaining: TimeInterval = 0
    private let slowMoDuration: TimeInterval = 1.1

    // Per-entity state from last frame, to detect landings, deaths and steps
    private var wormWasAlive: [Int: Bool] = [:]
    private var wormWasGrounded: [Int: Bool] = [:]
    private var wormLastVelocityY: [Int: CGFloat] = [:]
    private var wormLastWalkStep: [Int: Int] = [:]
    private var crateWasParachuting: [Int: Bool] = [:]
    private var projectileTrails: [Int: SKNode] = [:]
    private var wasCharging = false
    private var lastWeaponBarOpen = false
    private var lastSelectedWeapon: WeaponKind?
    private var lastTickSecond = -1

    // Per-turn scoring for announcer stingers
    private var turnEnemyHits = Set<Int>()
    private var turnAnnouncedHits = 0
    private var turnAnnouncedOwnGoal = false
    private var waterGlints: [(node: SKSpriteNode, phase: Double, speed: CGFloat)] = []

    // Input provider supplied by GameViewController
    var inputProvider: (() -> InputSnapshot)?
    var isGameControllerConnected: Bool = false

    // Layers
    private let worldLayer = SKNode()
    private let skyLayer = SKNode()
    private let cloudLayer = SKNode()
    private let propLayer = SKNode()
    private let terrainSprite = SKSpriteNode()
    private var terrainInkLayers: [SKSpriteNode] = []
    private let terrainPaintMask = SKSpriteNode()
    private let entityLayer = SKNode()
    private let fxLayer = SKNode()
    private let waterBackWave = SKShapeNode()
    private let waterFrontWave = SKShapeNode()
    private let hudCamera = SKCameraNode()

    // Entity node maps
    private var wormNodes: [Int: WormNode] = [:]
    private var projectileNodes: [Int: SKNode] = [:]
    private var crateNodes: [Int: SKNode] = [:]
    private var surfaceProps: [SurfaceProp] = []
    private var clouds: [(node: SKNode, speedFactor: CGFloat)] = []
    private var skyBirds: [(node: SKNode, speed: CGFloat, phase: Double)] = []
    private var twinklingStars: [(node: SKShapeNode, phase: Double)] = []
    private var windMotes: [SKShapeNode] = []

    // Aiming & charge indicators (world space)
    private let aimCrosshair = SKNode()
    private var aimDots: [SKShapeNode] = []
    private let powerMeterNode = SKNode()
    private let powerMeterFill = SKShapeNode()
    private let airstrikeOverlay = SKNode()
    private let airstrikeBeam = SKShapeNode()
    private let airstrikeReticle = SKShapeNode()
    private let ropeOverlay = SKNode()
    private let ropeInkLine = SKShapeNode()
    private let ropeInnerLine = SKShapeNode()
    private let ropeHookSprite = SKSpriteNode(imageNamed: WeaponKind.rope.smallIconName)
    private let teleportOverlay = SKNode()
    private let teleportOuterRing = SKShapeNode(circleOfRadius: 34)
    private let teleportInnerRing = SKShapeNode(circleOfRadius: 20)
    private let teleportDropBeam = SKShapeNode()
    private let teleportLandingRing = SKShapeNode(ellipseOf: CGSize(width: 40, height: 14))

    // HUD Nodes (camera space — always anchored to 1920x1080 viewport!)
    private let hudLayer = SKNode()
    private var teamScoreBars: [(fill: SKShapeNode, hpLabel: SKLabelNode, bg: SKShapeNode, maxHP: Int)] = []
    private let timerBadge = SKShapeNode()
    private let timerLabel = Art.label(20, .heavy)
    private let weaponChipBg = SKShapeNode()
    private let weaponChipIcon = SKSpriteNode()
    private let weaponChipTitle = Art.label(20, .bold)
    private let weaponChipAmmo = Art.label(20, .semibold)
    private let windBarFill = SKShapeNode()
    private let windTextLabel = Art.label(20, .bold)
    private let turnBannerNode = SKNode()
    private let turnBannerBg = SKShapeNode()
    private let turnBannerTitle = Art.label(20, .heavy)
    private let turnBannerSubtitle = Art.label(20, .semibold)
    private let statusPillNode = SKNode()
    private let statusPillBg = SKShapeNode()
    private let statusPillLabel = Art.label(20, .heavy)
    private let controlsHintLabel = Art.label(20, .semibold)

    // 2×5 Illustrated Weapon Drawer Overlay
    private let weaponBarContainer = SKNode()
    private var weaponBarSlots: [(bg: SKShapeNode, ammoLabel: SKLabelNode, kind: WeaponKind)] = []
    private let weaponBarSelectedTitle = Art.label(20, .heavy)
    private let weaponBarHintLabel = Art.label(20, .semibold)

    private var lastChipWeapon: WeaponKind?
    private var didNotifyMatchEnd = false
    var isGameplayPaused = false

    // Free Camera / Map Overview Mode (Karten-Ansicht)
    private(set) var isCameraViewMode = false
    private var cameraViewPos = CGPoint(x: WorldConstants.width * 0.5, y: WorldConstants.height * 0.48)
    private var cameraViewWideZoom = true

    func enterCameraViewMode() {
        isCameraViewMode = true
        cameraViewWideZoom = true
        cameraViewPos = engine.activeWorm?.position ?? CGPoint(x: WorldConstants.width * 0.5, y: WorldConstants.height * 0.48)
    }

    init(config: MatchConfig) {
        self.engine = GameEngine(config: config)
        super.init(size: CGSize(width: WorldConstants.viewportWidth, height: WorldConstants.viewportHeight))
        self.scaleMode = .aspectFit
        self.anchorPoint = CGPoint(x: 0, y: 0)
    }

    required init?(coder aDecoder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func didMove(to view: SKView) {
        removeAllChildren()
        backgroundColor = engine.config.mapTheme.skyTop

        addChild(worldLayer)
        worldLayer.addChild(skyLayer)
        worldLayer.addChild(cloudLayer)

        terrainSprite.anchorPoint = CGPoint(x: 0, y: 0)
        terrainSprite.position = .zero
        terrainSprite.size = CGSize(width: WorldConstants.width, height: WorldConstants.height)
        terrainSprite.zPosition = 10
        worldLayer.addChild(terrainSprite)

        // Plum ink outline + soft drop shadow around the destructible terrain, built
        // from tinted copies of the terrain texture so craters get outlined too.
        terrainInkLayers.removeAll()
        let inkOffsets: [(CGPoint, SKColor, CGFloat)] = [
            (CGPoint(x: 0, y: -9), SKColor(red: 0.10, green: 0.04, blue: 0.14, alpha: 1), 0.30),
            (CGPoint(x: -3.5, y: 0), Art.ink, 1), (CGPoint(x: 3.5, y: 0), Art.ink, 1),
            (CGPoint(x: 0, y: 3.5), Art.ink, 1), (CGPoint(x: 0, y: -3.5), Art.ink, 1),
            (CGPoint(x: -2.5, y: 2.5), Art.ink, 1), (CGPoint(x: 2.5, y: 2.5), Art.ink, 1),
            (CGPoint(x: -2.5, y: -2.5), Art.ink, 1), (CGPoint(x: 2.5, y: -2.5), Art.ink, 1)
        ]
        for (offset, color, alpha) in inkOffsets {
            let ink = SKSpriteNode()
            ink.anchorPoint = .zero
            ink.size = terrainSprite.size
            ink.position = offset
            ink.color = color
            ink.colorBlendFactor = 1
            ink.alpha = alpha
            ink.zPosition = 9.5
            worldLayer.addChild(ink)
            terrainInkLayers.append(ink)
        }

        // Hand-painted gouache brushwork multiplied over the procedural terrain,
        // clipped to the live terrain texture so craters stay clean.
        terrainPaintMask.anchorPoint = .zero
        terrainPaintMask.size = terrainSprite.size
        let paintCrop = SKCropNode()
        paintCrop.maskNode = terrainPaintMask
        paintCrop.zPosition = 10.5
        let paintTex = SKTexture(imageNamed: "terrain_paint")
        let tile: CGFloat = 400
        var ty: CGFloat = 0
        var row = 0
        while ty < WorldConstants.height {
            var tx: CGFloat = 0
            var col = 0
            while tx < WorldConstants.width {
                let t = SKSpriteNode(texture: paintTex, size: CGSize(width: tile, height: tile))
                t.anchorPoint = CGPoint(x: 0.5, y: 0.5)
                t.position = CGPoint(x: tx + tile * 0.5, y: ty + tile * 0.5)
                // Mirror alternate tiles so the seams line up
                t.xScale = col % 2 == 0 ? 1 : -1
                t.yScale = row % 2 == 0 ? 1 : -1
                t.blendMode = .multiply
                paintCrop.addChild(t)
                tx += tile
                col += 1
            }
            ty += tile
            row += 1
        }
        worldLayer.addChild(paintCrop)

        propLayer.zPosition = 12
        worldLayer.addChild(propLayer)

        entityLayer.zPosition = 20
        worldLayer.addChild(entityLayer)

        fxLayer.zPosition = 30
        worldLayer.addChild(fxLayer)

        waterBackWave.zPosition = 18
        waterFrontWave.zPosition = 26
        worldLayer.addChild(waterBackWave)
        worldLayer.addChild(waterFrontWave)

        buildBackdrop()
        buildSurfaceProps()
        buildAimingIndicators()
        buildWormNodes()
        syncTerrainTextureIfNeeded()

        // Camera starts centered on the active worm inside the 2880x1500 world
        let startTarget = engine.activeWorm?.position ?? CGPoint(x: WorldConstants.width * 0.5, y: WorldConstants.height * 0.45)
        hudCamera.position = clampedCameraPosition(for: startTarget, scale: 1.0)
        hudCamera.setScale(1.0)
        cameraBasePosition = hudCamera.position
        cameraBaseScale = 1.0
        addChild(hudCamera)
        self.camera = hudCamera

        // Soft plum vignette framing the action (under the HUD)
        let vignette = JuiceFX.makeVignette()
        vignette.zPosition = 90
        hudCamera.addChild(vignette)

        hudLayer.zPosition = 100
        hudCamera.addChild(hudLayer)
        buildHUD()
        buildWeaponBar()
        updateHUD()

        for worm in engine.worms {
            wormWasAlive[worm.id] = worm.isAlive
            wormWasGrounded[worm.id] = worm.isGrounded
        }
        SoundEngine.shared.startMusic()
    }

    override func willMove(from view: SKView) {
        SoundEngine.shared.stopCharge()
        SoundEngine.shared.stopMusic()
    }

    // MARK: - Backdrop Construction (2880 × 1500 World)

    private func buildBackdrop() {
        let theme = engine.config.mapTheme

        let skyTex = makeSkyGradientTexture(top: theme.skyTop, mid: theme.skyMid, bottom: theme.skyBottom)
        let skySprite = SKSpriteNode(texture: skyTex, size: CGSize(width: WorldConstants.width + 600, height: WorldConstants.height + 500))
        skySprite.position = CGPoint(x: WorldConstants.width * 0.5, y: WorldConstants.height * 0.5)
        skySprite.zPosition = 0
        skyLayer.addChild(skySprite)

        // Twinkling upper-sky stars (small four-point sparkles in warm cream)
        twinklingStars.removeAll()
        if theme.showsStars {
            var rng = SeededRNG(seed: engine.config.seed ^ 0x51A4)
            for _ in 0..<64 {
                let r = rng.nextCGFloat(in: 2.2...4.4)
                let star = SKShapeNode(path: sparklePath(radius: r))
                star.fillColor = Art.cream.withAlphaComponent(0.9)
                star.strokeColor = .clear
                star.position = CGPoint(
                    x: rng.nextCGFloat(in: 60...(WorldConstants.width - 60)),
                    y: rng.nextCGFloat(in: (WorldConstants.height * 0.55)...(WorldConstants.height - 36))
                )
                star.zPosition = 1
                skyLayer.addChild(star)
                twinklingStars.append((star, rng.nextDouble() * .pi * 2))
            }
        }

        // Painted sun / moon: soft halo rings plus a cream disc with a plum ink rim
        let sunPos = CGPoint(x: WorldConstants.width * 0.76, y: WorldConstants.height * 0.78)
        for (radius, alpha) in [(260, 0.06), (180, 0.11), (120, 0.20)] as [(CGFloat, CGFloat)] {
            let glow = SKShapeNode(circleOfRadius: radius)
            glow.fillColor = theme.sunColor.withAlphaComponent(alpha)
            glow.strokeColor = .clear
            glow.position = sunPos
            glow.zPosition = 1
            skyLayer.addChild(glow)
        }
        // Slowly turning light shafts (softer moonbeams at night)
        let sunRays = JuiceFX.makeSunRays(color: theme.sunColor)
        sunRays.position = sunPos
        sunRays.zPosition = 0.5
        sunRays.alpha = theme.showsStars ? 0.5 : 1.0
        skyLayer.addChild(sunRays)

        let sunDisc = SKShapeNode(circleOfRadius: 74)
        sunDisc.fillColor = theme.sunColor
        sunDisc.strokeColor = Art.ink.withAlphaComponent(0.35)
        sunDisc.lineWidth = 4
        sunDisc.position = sunPos
        sunDisc.zPosition = 2
        skyLayer.addChild(sunDisc)
        let sunShine = SKShapeNode(ellipseOf: CGSize(width: 54, height: 34))
        sunShine.fillColor = SKColor.white.withAlphaComponent(0.45)
        sunShine.strokeColor = .clear
        sunShine.position = CGPoint(x: sunPos.x - 20, y: sunPos.y + 24)
        sunShine.zRotation = 0.5
        sunShine.zPosition = 2.1
        skyLayer.addChild(sunShine)

        // Two painted parallax island ranges (one Painter strip, tinted per mood)
        addHorizonStrip(scale: 2.25, baseY: 70, color: theme.farHillColor, z: 2.5, flipped: false, xOffset: -260)
        addHorizonStrip(scale: 1.55, baseY: 56, color: theme.hillColor, z: 3, flipped: true, xOffset: 120)

        // Painted gouache clouds drifting with the wind
        cloudLayer.zPosition = 5
        clouds.removeAll()
        let cloudTint = theme.showsStars ? theme.skyMid : theme.sunColor
        for i in 0..<10 {
            let cloud = SKSpriteNode(imageNamed: "bg_cloud")
            cloud.setScale(CGFloat(0.55 + Double(i % 3) * 0.28))
            cloud.color = cloudTint
            cloud.colorBlendFactor = theme.showsStars ? 0.45 : 0.12
            cloud.alpha = theme.showsStars ? 0.62 : 0.92
            if i % 2 == 1 { cloud.xScale *= -1 }
            cloud.position = CGPoint(
                x: CGFloat(i) * 310 + 80,
                y: WorldConstants.height - 140 - CGFloat((i * 67) % 330)
            )
            cloudLayer.addChild(cloud)
            clouds.append((cloud, CGFloat(0.65 + Double(i % 4) * 0.25)))
        }

        // Distant gliding birds in soft plum ink
        skyBirds.removeAll()
        for i in 0..<5 {
            let bird = makeBirdNode()
            bird.position = CGPoint(
                x: 240 + CGFloat(i) * 520,
                y: WorldConstants.height - 260 - CGFloat((i * 83) % 240)
            )
            bird.zPosition = 6
            cloudLayer.addChild(bird)
            skyBirds.append((bird, CGFloat(34 + i * 7), Double(i) * 1.3))
        }

        // Twinkling glints on the water surface
        waterGlints.removeAll()
        for i in 0..<18 {
            let glint = JuiceFX.makeWaterGlint()
            glint.position = CGPoint(x: CGFloat(i) * (WorldConstants.width / 18) + CGFloat((i * 53) % 120), y: engine.waterY)
            glint.zPosition = 27
            worldLayer.addChild(glint)
            waterGlints.append((glint, Double(i) * 1.37, CGFloat(8 + (i % 4) * 5)))
        }

        // Drifting pollen motes across the larger world
        windMotes.removeAll()
        for i in 0..<42 {
            let mote = SKShapeNode(circleOfRadius: CGFloat(2.0 + Double(i % 3) * 0.9))
            mote.fillColor = Art.cream.withAlphaComponent(0.42)
            mote.strokeColor = .clear
            mote.position = CGPoint(
                x: CGFloat((i * 113) % Int(WorldConstants.width)),
                y: CGFloat(150 + (i * 57) % Int(WorldConstants.height - 200))
            )
            mote.zPosition = 14
            worldLayer.addChild(mote)
            windMotes.append(mote)
        }
    }

    private func addHorizonStrip(scale: CGFloat, baseY: CGFloat, color: SKColor, z: CGFloat, flipped: Bool, xOffset: CGFloat) {
        let probe = SKTexture(imageNamed: "bg_far_islands")
        let stripW = probe.size().width * scale
        var x = xOffset
        var i = 0
        while x < WorldConstants.width + 300 {
            let strip = SKSpriteNode(texture: probe)
            strip.anchorPoint = CGPoint(x: 0, y: 0)
            strip.setScale(scale)
            let flip = (i % 2 == 1) != flipped
            if flip {
                strip.xScale = -scale
                strip.position = CGPoint(x: x + stripW, y: baseY)
            } else {
                strip.position = CGPoint(x: x, y: baseY)
            }
            strip.color = color.withAlphaComponent(1)
            strip.colorBlendFactor = 0.82
            strip.alpha = max(0.55, color.cgColor.alpha)
            strip.zPosition = z
            skyLayer.addChild(strip)
            x += stripW - 2
            i += 1
        }
    }

    private func sparklePath(radius r: CGFloat) -> CGPath {
        let p = CGMutablePath()
        p.move(to: CGPoint(x: 0, y: r))
        p.addQuadCurve(to: CGPoint(x: r, y: 0), control: .zero)
        p.addQuadCurve(to: CGPoint(x: 0, y: -r), control: .zero)
        p.addQuadCurve(to: CGPoint(x: -r, y: 0), control: .zero)
        p.addQuadCurve(to: CGPoint(x: 0, y: r), control: .zero)
        p.closeSubpath()
        return p
    }

    private func makeBirdNode() -> SKNode {
        let p = CGMutablePath()
        p.move(to: CGPoint(x: -12, y: 2))
        p.addQuadCurve(to: CGPoint(x: 0, y: 0), control: CGPoint(x: -5, y: 8))
        p.addQuadCurve(to: CGPoint(x: 12, y: 2), control: CGPoint(x: 5, y: 8))
        let bird = SKShapeNode(path: p)
        bird.strokeColor = Art.ink.withAlphaComponent(0.55)
        bird.lineWidth = 2.6
        bird.lineCap = .round
        return bird
    }

    private func makeSkyGradientTexture(top: SKColor, mid: SKColor, bottom: SKColor) -> SKTexture {
        let h = 256
        var pixels = [UInt8](repeating: 255, count: h * 4)
        var r1: CGFloat = 0, g1: CGFloat = 0, b1: CGFloat = 0, a1: CGFloat = 0
        var r2: CGFloat = 0, g2: CGFloat = 0, b2: CGFloat = 0, a2: CGFloat = 0
        var r3: CGFloat = 0, g3: CGFloat = 0, b3: CGFloat = 0, a3: CGFloat = 0
        top.getRed(&r1, green: &g1, blue: &b1, alpha: &a1)
        mid.getRed(&r2, green: &g2, blue: &b2, alpha: &a2)
        bottom.getRed(&r3, green: &g3, blue: &b3, alpha: &a3)

        for y in 0..<h {
            let t = CGFloat(y) / CGFloat(h - 1)
            let r: CGFloat
            let g: CGFloat
            let b: CGFloat
            if t < 0.55 {
                let u = t / 0.55
                r = r1 + (r2 - r1) * u
                g = g1 + (g2 - g1) * u
                b = b1 + (b2 - b1) * u
            } else {
                let u = (t - 0.55) / 0.45
                r = r2 + (r3 - r2) * u
                g = g2 + (g3 - g2) * u
                b = b2 + (b3 - b2) * u
            }
            let off = y * 4
            pixels[off] = UInt8(max(0, min(255, Int(r * 255))))
            pixels[off + 1] = UInt8(max(0, min(255, Int(g * 255))))
            pixels[off + 2] = UInt8(max(0, min(255, Int(b * 255))))
            pixels[off + 3] = 255
        }
        let data = Data(pixels)
        if let provider = CGDataProvider(data: data as CFData),
           let cg = CGImage(
            width: 1,
            height: h,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: true,
            intent: .defaultIntent
           ) {
            return SKTexture(cgImage: cg)
        }
        return SKTexture()
    }

    // MARK: - Destructible Painted Island Props (Painter Assets)

    private func buildSurfaceProps() {
        propLayer.removeAllChildren()
        surfaceProps.removeAll()
        // Hedgewars maps bring their own painted scenery; island props would clash.
        guard !engine.config.mapStyle.isHedgewarsArt else { return }

        var rng = SeededRNG(seed: engine.config.seed ^ 0xF10E)
        var towersPlaced = 0
        var lastTowerX: CGFloat = -999
        var lastTallX: CGFloat = -999

        var x: CGFloat = 120
        while x < WorldConstants.width - 120 {
            x += rng.nextCGFloat(in: 40...84)
            guard let sy = engine.terrain.surfaceY(atWorldX: x),
                  sy > WorldConstants.initialWaterY + 34,
                  let syL = engine.terrain.surfaceY(atWorldX: x - 20),
                  let syR = engine.terrain.surfaceY(atWorldX: x + 20),
                  abs(syL - syR) < 22 else { continue }

            let nearWorm = engine.worms.contains { hypot($0.position.x - x, $0.position.y - sy) < 34 }
            if nearWorm { continue }

            // (asset, target height range, sways in the breeze)
            let roll = rng.nextDouble()
            let pick: (String, ClosedRange<CGFloat>, Bool)
            if towersPlaced < 2 && sy > 500 && (x - lastTowerX) > 740 && roll < 0.22 {
                pick = ("prop_tower", 118...138, false)
                towersPlaced += 1
                lastTowerX = x
                lastTallX = x
            } else if roll < 0.42 && (x - lastTallX) > 120 {
                pick = Bool(rng.nextDouble() < 0.5) ? ("prop_tree", 96...132, true) : ("prop_palm", 118...152, true)
                lastTallX = x
            } else if roll < 0.68 {
                pick = ("prop_flowers", 30...44, false)
            } else if roll < 0.84 {
                pick = ("prop_rocks", 30...46, false)
            } else {
                continue
            }

            let sprite = SKSpriteNode(imageNamed: pick.0)
            let targetH = rng.nextCGFloat(in: pick.1)
            sprite.setScale(targetH / max(1, sprite.size.height))
            if rng.nextDouble() < 0.5 { sprite.xScale *= -1 }
            sprite.anchorPoint = CGPoint(x: 0.5, y: 0.03)
            sprite.position = CGPoint(x: x, y: sy - 5)
            sprite.zPosition = pick.2 ? 0 : 1
            if pick.2 {
                let amp = CGFloat(0.022 + rng.nextDouble() * 0.02)
                let dur = 1.6 + rng.nextDouble() * 0.9
                let sway = SKAction.sequence([
                    .rotate(toAngle: amp, duration: dur, shortestUnitArc: true),
                    .rotate(toAngle: -amp, duration: dur, shortestUnitArc: true)
                ])
                sway.timingMode = .easeInEaseOut
                sprite.run(.repeatForever(sway))
            }
            propLayer.addChild(sprite)
            surfaceProps.append(SurfaceProp(node: sprite, anchor: CGPoint(x: x, y: sy - 10)))
        }
    }

    private func pruneDestroyedProps() {
        var i = 0
        while i < surfaceProps.count {
            let prop = surfaceProps[i]
            if !engine.terrain.isSolid(worldPoint: prop.anchor) {
                prop.node.removeAllActions()
                prop.node.run(.sequence([
                    .group([
                        .moveBy(x: CGFloat.random(in: -34...34), y: 42, duration: 0.42),
                        .rotate(byAngle: CGFloat.random(in: -1.6...1.6), duration: 0.42),
                        .fadeOut(withDuration: 0.42)
                    ]),
                    .removeFromParent()
                ]))
                surfaceProps.remove(at: i)
            } else {
                i += 1
            }
        }
    }

    // MARK: - Aiming & World Indicators

    private func buildAimingIndicators() {
        // Crosshair: sunflower ring on a thick plum ink ring so it pops on sky and terrain
        let inkRing = SKShapeNode(circleOfRadius: 14)
        inkRing.strokeColor = Art.ink
        inkRing.lineWidth = 7
        inkRing.fillColor = Art.cream.withAlphaComponent(0.18)
        aimCrosshair.addChild(inkRing)

        let ring = SKShapeNode(circleOfRadius: 14)
        ring.strokeColor = Art.sun
        ring.lineWidth = 3.2
        ring.fillColor = .clear
        aimCrosshair.addChild(ring)

        let tickPath: CGPath = {
            let p = CGMutablePath()
            p.move(to: CGPoint(x: -22, y: 0)); p.addLine(to: CGPoint(x: -9, y: 0))
            p.move(to: CGPoint(x: 9, y: 0)); p.addLine(to: CGPoint(x: 22, y: 0))
            p.move(to: CGPoint(x: 0, y: -22)); p.addLine(to: CGPoint(x: 0, y: -9))
            p.move(to: CGPoint(x: 0, y: 9)); p.addLine(to: CGPoint(x: 0, y: 22))
            return p
        }()
        let tickInk = SKShapeNode(path: tickPath)
        tickInk.strokeColor = Art.ink
        tickInk.lineWidth = 6.5
        tickInk.lineCap = .round
        aimCrosshair.addChild(tickInk)
        let ticks = SKShapeNode(path: tickPath)
        ticks.strokeColor = Art.cream
        ticks.lineWidth = 2.6
        ticks.lineCap = .round
        aimCrosshair.addChild(ticks)

        let center = SKShapeNode(circleOfRadius: 3)
        center.fillColor = Art.coral
        center.strokeColor = Art.ink
        center.lineWidth = 1.6
        aimCrosshair.addChild(center)
        aimCrosshair.zPosition = 28
        worldLayer.addChild(aimCrosshair)

        // Dotted sightline between worm and crosshair
        aimDots.removeAll()
        for i in 0..<3 {
            let dot = SKShapeNode(circleOfRadius: CGFloat(3.8 - Double(i) * 0.5))
            dot.fillColor = Art.cream
            dot.strokeColor = Art.ink
            dot.lineWidth = 1.8
            dot.zPosition = 27
            worldLayer.addChild(dot)
            aimDots.append(dot)
        }

        powerMeterNode.zPosition = 29
        powerMeterNode.addChild(powerMeterFill)
        worldLayer.addChild(powerMeterNode)

        airstrikeOverlay.zPosition = 32
        airstrikeBeam.strokeColor = Art.sky.withAlphaComponent(0.85)
        airstrikeBeam.lineWidth = 4
        airstrikeOverlay.addChild(airstrikeBeam)

        let retInk = SKShapeNode(circleOfRadius: 42)
        retInk.strokeColor = Art.ink
        retInk.lineWidth = 9
        retInk.fillColor = Art.coral.withAlphaComponent(0.20)
        airstrikeReticle.addChild(retInk)
        let ret = SKShapeNode(circleOfRadius: 42)
        ret.strokeColor = Art.coral
        ret.lineWidth = 4
        ret.fillColor = .clear
        airstrikeReticle.addChild(ret)
        let plane = SKSpriteNode(imageNamed: WeaponKind.airstrike.smallIconName)
        plane.setScale(44 / max(1, plane.size.height))
        plane.position = CGPoint(x: 0, y: 70)
        airstrikeReticle.addChild(plane)
        airstrikeOverlay.addChild(airstrikeReticle)
        airstrikeOverlay.isHidden = true
        worldLayer.addChild(airstrikeOverlay)

        // Ninja-Seil rope & grappling hook anchor
        ropeOverlay.zPosition = 27
        ropeInkLine.strokeColor = Art.ink
        ropeInkLine.lineWidth = 8.5
        ropeInkLine.lineCap = .round
        ropeOverlay.addChild(ropeInkLine)

        ropeInnerLine.strokeColor = Art.sun
        ropeInnerLine.lineWidth = 3.8
        ropeInnerLine.lineCap = .round
        ropeOverlay.addChild(ropeInnerLine)

        let hookScale = 30 / max(1, max(ropeHookSprite.size.width, ropeHookSprite.size.height))
        ropeHookSprite.setScale(hookScale)
        ropeOverlay.addChild(ropeHookSprite)
        ropeOverlay.isHidden = true
        worldLayer.addChild(ropeOverlay)

        // Teleport swirling portal reticle
        teleportOverlay.zPosition = 33
        teleportOuterRing.strokeColor = Art.lagoon
        teleportOuterRing.fillColor = Art.lagoon.withAlphaComponent(0.18)
        teleportOuterRing.lineWidth = 5
        teleportOverlay.addChild(teleportOuterRing)

        teleportInnerRing.strokeColor = Art.sun
        teleportInnerRing.fillColor = Art.cream.withAlphaComponent(0.24)
        teleportInnerRing.lineWidth = 3
        teleportOverlay.addChild(teleportInnerRing)

        let portalIcon = SKSpriteNode(imageNamed: WeaponKind.teleport.smallIconName)
        portalIcon.setScale(34 / max(1, max(portalIcon.size.width, portalIcon.size.height)))
        teleportOverlay.addChild(portalIcon)
        teleportOverlay.isHidden = true
        worldLayer.addChild(teleportOverlay)

        // Vertical drop beam + exact landing ring beneath Teleport portal
        teleportDropBeam.strokeColor = Art.sun.withAlphaComponent(0.75)
        teleportDropBeam.lineWidth = 3.5
        teleportDropBeam.zPosition = 32
        teleportDropBeam.isHidden = true
        worldLayer.addChild(teleportDropBeam)

        teleportLandingRing.strokeColor = Art.sun
        teleportLandingRing.fillColor = Art.lagoon.withAlphaComponent(0.35)
        teleportLandingRing.lineWidth = 3.2
        teleportLandingRing.zPosition = 32
        teleportLandingRing.isHidden = true
        worldLayer.addChild(teleportLandingRing)
    }

    private func buildWormNodes() {
        wormNodes.removeAll()
        for worm in engine.worms {
            let desc = engine.teams[worm.teamIndex].descriptor
            let node = WormNode(worm: worm, team: desc)
            entityLayer.addChild(node)
            wormNodes[worm.id] = node
        }
    }

    // MARK: - HUD (Anchored to 1920 × 1080 tvOS Viewport)

    private func buildHUD() {
        let halfW = WorldConstants.viewportWidth * 0.5
        let halfH = WorldConstants.viewportHeight * 0.5
        let safeX: CGFloat = 84
        let safeY: CGFloat = 58

        // Top-Left: Team Scoreboard (ink plates with a team-color health bar)
        teamScoreBars.removeAll()
        for (idx, team) in engine.teams.enumerated() {
            let maxHP = engine.config.wormsPerTeam * 100
            let yOffset = halfH - safeY - 24 - CGFloat(idx) * 52
            let xLeft = -halfW + safeX

            let bg = Art.panel(CGRect(x: -170, y: -21, width: 340, height: 42), radius: 14, stroke: team.descriptor.color)
            bg.position = CGPoint(x: xLeft + 170, y: yOffset)
            hudLayer.addChild(bg)

            let dot = SKShapeNode(circleOfRadius: 9)
            dot.fillColor = team.descriptor.color
            dot.strokeColor = Art.cream
            dot.lineWidth = 2
            dot.position = CGPoint(x: xLeft + 22, y: yOffset + 4)
            hudLayer.addChild(dot)

            let name = Art.label(16, .bold)
            name.text = "S\(idx + 1) · \(team.descriptor.name)"
            name.horizontalAlignmentMode = .left
            name.verticalAlignmentMode = .center
            name.position = CGPoint(x: xLeft + 40, y: yOffset + 5)
            hudLayer.addChild(name)

            let hpLabel = Art.label(17, .heavy, color: team.descriptor.color)
            hpLabel.text = "\(maxHP)"
            hpLabel.horizontalAlignmentMode = .right
            hpLabel.verticalAlignmentMode = .center
            hpLabel.position = CGPoint(x: xLeft + 326, y: yOffset + 5)
            hudLayer.addChild(hpLabel)

            let track = SKShapeNode(rect: CGRect(x: xLeft + 40, y: yOffset - 14, width: 286, height: 8), cornerRadius: 4)
            track.fillColor = Art.inkSoft
            track.strokeColor = .clear
            hudLayer.addChild(track)

            let fill = SKShapeNode()
            fill.fillColor = team.descriptor.color
            fill.strokeColor = .clear
            fill.position = CGPoint(x: xLeft + 40, y: yOffset - 14)
            hudLayer.addChild(fill)

            teamScoreBars.append((fill, hpLabel, bg, maxHP))
        }

        // Top-Right: Wind Gauge
        let windX = halfW - safeX - 140
        let windY = halfH - safeY - 26
        let windBg = Art.panel(CGRect(x: -140, y: -30, width: 280, height: 60), radius: 16)
        windBg.position = CGPoint(x: windX, y: windY)
        hudLayer.addChild(windBg)

        windTextLabel.fontSize = 16
        windTextLabel.fontColor = Art.cream
        windTextLabel.verticalAlignmentMode = .center
        windTextLabel.position = CGPoint(x: windX, y: windY + 12)
        hudLayer.addChild(windTextLabel)

        let windTrack = SKShapeNode(rectOf: CGSize(width: 236, height: 12), cornerRadius: 6)
        windTrack.fillColor = Art.inkSoft
        windTrack.strokeColor = .clear
        windTrack.position = CGPoint(x: windX, y: windY - 12)
        hudLayer.addChild(windTrack)

        windBarFill.position = CGPoint(x: windX, y: windY - 12)
        windBarFill.strokeColor = .clear
        hudLayer.addChild(windBarFill)

        let centerTick = SKShapeNode(rectOf: CGSize(width: 3, height: 18), cornerRadius: 1.5)
        centerTick.fillColor = Art.cream
        centerTick.strokeColor = .clear
        centerTick.position = CGPoint(x: windX, y: windY - 12)
        hudLayer.addChild(centerTick)

        // Bottom-Left: Turn Timer + Active Weapon Chip (bold small sprite)
        let blX = -halfW + safeX
        let blY = -halfH + safeY + 34

        timerBadge.path = CGPath(roundedRect: CGRect(x: 0, y: 0, width: 88, height: 72), cornerWidth: 18, cornerHeight: 18, transform: nil)
        timerBadge.fillColor = Art.inkDeep.withAlphaComponent(0.9)
        timerBadge.strokeColor = Art.cream.withAlphaComponent(0.25)
        timerBadge.lineWidth = 3
        timerBadge.position = CGPoint(x: blX, y: blY - 36)
        timerBadge.zPosition = -1
        hudLayer.addChild(timerBadge)

        timerLabel.fontSize = 36
        timerLabel.fontColor = Art.cream
        timerLabel.verticalAlignmentMode = .center
        timerLabel.position = CGPoint(x: blX + 44, y: blY)
        hudLayer.addChild(timerLabel)

        weaponChipBg.path = CGPath(roundedRect: CGRect(x: 0, y: 0, width: 340, height: 72), cornerWidth: 18, cornerHeight: 18, transform: nil)
        weaponChipBg.fillColor = Art.inkDeep.withAlphaComponent(0.9)
        weaponChipBg.lineWidth = 3
        weaponChipBg.position = CGPoint(x: blX + 100, y: blY - 36)
        weaponChipBg.zPosition = -1
        hudLayer.addChild(weaponChipBg)

        let chipDisc = SKShapeNode(circleOfRadius: 28)
        chipDisc.fillColor = Art.cream
        chipDisc.strokeColor = Art.ink
        chipDisc.lineWidth = 2
        chipDisc.position = CGPoint(x: blX + 138, y: blY)
        hudLayer.addChild(chipDisc)

        weaponChipIcon.position = CGPoint(x: blX + 138, y: blY)
        weaponChipIcon.zPosition = 1
        hudLayer.addChild(weaponChipIcon)

        weaponChipTitle.fontSize = 21
        weaponChipTitle.fontColor = Art.cream
        weaponChipTitle.horizontalAlignmentMode = .left
        weaponChipTitle.verticalAlignmentMode = .center
        weaponChipTitle.position = CGPoint(x: blX + 178, y: blY + 12)
        hudLayer.addChild(weaponChipTitle)

        weaponChipAmmo.fontSize = 15
        weaponChipAmmo.horizontalAlignmentMode = .left
        weaponChipAmmo.verticalAlignmentMode = .center
        weaponChipAmmo.position = CGPoint(x: blX + 178, y: blY - 13)
        hudLayer.addChild(weaponChipAmmo)

        // Bottom-Right: Control Hint Strip
        let hintBg = Art.panel(CGRect(x: -400, y: -21, width: 800, height: 42), radius: 21, fillAlpha: 0.78, stroke: Art.cream.withAlphaComponent(0.14), lineWidth: 1.6)
        hintBg.position = CGPoint(x: halfW - safeX - 400, y: blY - 12)
        hudLayer.addChild(hintBg)

        controlsHintLabel.fontSize = 15.5
        controlsHintLabel.fontColor = Art.cream.withAlphaComponent(0.95)
        controlsHintLabel.verticalAlignmentMode = .center
        controlsHintLabel.position = hintBg.position
        hudLayer.addChild(controlsHintLabel)

        // Top-Center: Turn Announcement Banner (cream ribbon with team-colored ink)
        turnBannerNode.position = CGPoint(x: 0, y: halfH - safeY - 60)
        turnBannerBg.path = CGPath(roundedRect: CGRect(x: -360, y: -46, width: 720, height: 92), cornerWidth: 24, cornerHeight: 24, transform: nil)
        turnBannerBg.fillColor = Art.cream
        turnBannerBg.lineWidth = 5
        turnBannerNode.addChild(turnBannerBg)
        let bannerShadow = SKShapeNode(path: CGPath(roundedRect: CGRect(x: -360, y: -53, width: 720, height: 92), cornerWidth: 24, cornerHeight: 24, transform: nil))
        bannerShadow.fillColor = Art.ink.withAlphaComponent(0.45)
        bannerShadow.strokeColor = .clear
        bannerShadow.zPosition = -1
        turnBannerNode.addChild(bannerShadow)

        turnBannerTitle.fontSize = 28
        turnBannerTitle.fontColor = Art.ink
        turnBannerTitle.verticalAlignmentMode = .center
        turnBannerTitle.position = CGPoint(x: 0, y: 13)
        turnBannerTitle.zPosition = 1
        turnBannerNode.addChild(turnBannerTitle)

        turnBannerSubtitle.fontSize = 18
        turnBannerSubtitle.fontColor = Art.inkSoft
        turnBannerSubtitle.verticalAlignmentMode = .center
        turnBannerSubtitle.position = CGPoint(x: 0, y: -19)
        turnBannerSubtitle.zPosition = 1
        turnBannerNode.addChild(turnBannerSubtitle)
        hudLayer.addChild(turnBannerNode)

        // Top-Center Persistent Status Pill (Camera View / Shotgun 2nd shot / Retreat / Tools)
        statusPillNode.position = CGPoint(x: 0, y: halfH - safeY - 34)
        statusPillBg.path = CGPath(roundedRect: CGRect(x: -370, y: -24, width: 740, height: 48), cornerWidth: 24, cornerHeight: 24, transform: nil)
        statusPillBg.strokeColor = Art.ink
        statusPillBg.lineWidth = 4
        statusPillNode.addChild(statusPillBg)

        statusPillLabel.fontSize = 20
        statusPillLabel.fontColor = Art.cream
        statusPillLabel.verticalAlignmentMode = .center
        statusPillLabel.zPosition = 1
        statusPillNode.addChild(statusPillLabel)
        statusPillNode.isHidden = true
        hudLayer.addChild(statusPillNode)
    }

    // MARK: - 3×5 Painted Weapon Drawer (15 weapons & tools)

    private func buildWeaponBar() {
        weaponBarContainer.position = CGPoint(x: 0, y: -12)
        weaponBarContainer.zPosition = 130
        weaponBarContainer.isHidden = true

        let backdrop = Art.panel(CGRect(x: -580, y: -316, width: 1160, height: 632), radius: 36, fillAlpha: 0.96, stroke: Art.cream.withAlphaComponent(0.28), lineWidth: 3)
        weaponBarContainer.addChild(backdrop)

        // Header ribbon
        let ribbon = SKShapeNode(rectOf: CGSize(width: 340, height: 50), cornerRadius: 25)
        ribbon.fillColor = Art.sun
        ribbon.strokeColor = Art.ink
        ribbon.lineWidth = 4
        ribbon.position = CGPoint(x: 0, y: 316)
        weaponBarContainer.addChild(ribbon)

        let header = Art.label(24, .black, color: Art.ink)
        header.text = "WAFFENKAMMER"
        header.verticalAlignmentMode = .center
        header.position = CGPoint(x: 0, y: 316)
        weaponBarContainer.addChild(header)

        weaponBarSlots.removeAll()
        let weapons = WeaponKind.allCases
        let cols = 5
        let cardW: CGFloat = 200
        let cardH: CGFloat = 144
        let gapX: CGFloat = 18
        let totalW = CGFloat(cols) * cardW + CGFloat(cols - 1) * gapX
        let startX = -totalW * 0.5 + cardW * 0.5
        let rowY: [CGFloat] = [194, 34, -126]

        for (i, weapon) in weapons.enumerated() {
            let row = i / cols
            let col = i % cols
            let x = startX + CGFloat(col) * (cardW + gapX)
            let y = rowY[min(row, rowY.count - 1)]

            let slotBg = SKShapeNode(rectOf: CGSize(width: cardW, height: cardH), cornerRadius: 20)
            slotBg.fillColor = Art.inkSoft
            slotBg.lineWidth = 3
            slotBg.position = CGPoint(x: x, y: y)
            weaponBarContainer.addChild(slotBg)

            // Cream "paper" medallion behind the painted icon
            let medallion = SKShapeNode(circleOfRadius: 40)
            medallion.fillColor = Art.cream.withAlphaComponent(0.16)
            medallion.strokeColor = weapon.accentColor.withAlphaComponent(0.55)
            medallion.lineWidth = 2.4
            medallion.position = CGPoint(x: 0, y: 12)
            slotBg.addChild(medallion)

            let icon = SKSpriteNode(imageNamed: weapon.iconName)
            let iconScale = 80 / max(1, max(icon.size.width, icon.size.height))
            icon.setScale(iconScale)
            icon.position = CGPoint(x: 0, y: 12)
            slotBg.addChild(icon)

            // Feature tag pill (top-left)
            let tagW = CGFloat(weapon.tagBadge.count) * 6.5 + 15
            let tagBg = SKShapeNode(rectOf: CGSize(width: tagW, height: 21), cornerRadius: 10.5)
            tagBg.fillColor = weapon == .shotgun ? Art.sun : weapon.accentColor
            tagBg.strokeColor = Art.ink
            tagBg.lineWidth = 2
            tagBg.position = CGPoint(x: -cardW * 0.5 + tagW * 0.5 + 8, y: cardH * 0.5 - 15)
            slotBg.addChild(tagBg)

            let tagLabel = Art.label(10, .black, color: Art.ink)
            tagLabel.text = weapon.tagBadge
            tagLabel.verticalAlignmentMode = .center
            tagBg.addChild(tagLabel)

            // Ammo pill (top-right)
            let ammoBg = SKShapeNode(rectOf: CGSize(width: 38, height: 22), cornerRadius: 11)
            ammoBg.fillColor = Art.inkDeep
            ammoBg.strokeColor = Art.cream.withAlphaComponent(0.4)
            ammoBg.lineWidth = 1.5
            ammoBg.position = CGPoint(x: cardW * 0.5 - 27, y: cardH * 0.5 - 16)
            slotBg.addChild(ammoBg)

            let ammo = Art.label(13.5, .heavy)
            ammo.text = "∞"
            ammo.verticalAlignmentMode = .center
            ammoBg.addChild(ammo)

            let title = Art.label(15.5, .heavy)
            title.text = weapon.name
            title.verticalAlignmentMode = .center
            title.position = CGPoint(x: 0, y: -48)
            slotBg.addChild(title)

            weaponBarSlots.append((slotBg, ammo, weapon))
        }

        // Bottom info strip for the highlighted weapon
        weaponBarSelectedTitle.fontSize = 20
        weaponBarSelectedTitle.fontColor = Art.sun
        weaponBarSelectedTitle.verticalAlignmentMode = .center
        weaponBarSelectedTitle.position = CGPoint(x: 0, y: -236)
        weaponBarContainer.addChild(weaponBarSelectedTitle)

        weaponBarHintLabel.fontSize = 16.5
        weaponBarHintLabel.fontColor = Art.cream.withAlphaComponent(0.92)
        weaponBarHintLabel.verticalAlignmentMode = .center
        weaponBarHintLabel.position = CGPoint(x: 0, y: -266)
        weaponBarContainer.addChild(weaponBarHintLabel)

        hudLayer.addChild(weaponBarContainer)
    }

    // MARK: - Frame Loop

    override func update(_ currentTime: TimeInterval) {
        if lastUpdateTime == 0 {
            lastUpdateTime = currentTime
        }
        let realDt = min(0.05, max(0, currentTime - lastUpdateTime))
        lastUpdateTime = currentTime

        guard !isGameplayPaused else {
            if wasCharging {
                wasCharging = false
                SoundEngine.shared.stopCharge()
            }
            return
        }

        // Hit-stop freezes the world for a few frames on heavy hits; slow motion
        // eases back to full speed after a knockout. Camera and audio keep real time.
        var timeScale: CGFloat = 1.0
        if hitStopRemaining > 0 {
            hitStopRemaining -= realDt
            timeScale = 0.02
        } else if slowMoRemaining > 0 {
            slowMoRemaining = max(0, slowMoRemaining - realDt)
            let k = CGFloat(slowMoRemaining / slowMoDuration)
            timeScale = 1.0 - 0.72 * k * k
        }
        speed = timeScale
        let dt = realDt * TimeInterval(timeScale)
        SoundEngine.shared.update(dt: realDt)

        elapsedTime += dt

        var input = inputProvider?() ?? InputSnapshot()

        // Toggle Karten-Ansicht (2× Play/Pause on Siri Remote, L2 on controller)
        if input.toggleCameraViewPressed {
            if isCameraViewMode {
                isCameraViewMode = false
            } else {
                // Close weapon bar if double-click Play/Pause just opened it
                if engine.isWeaponBarOpen {
                    var close = InputSnapshot(); close.toggleWeaponBarPressed = true
                    engine.update(dt: 1.0 / 60.0, input: &close)
                }
                enterCameraViewMode()
            }
            updateHUD()
            return
        }

        // In Karten-Ansicht: pan smoothly with ← → ↑ ↓, toggle zoom with Auswahl, exit with Menu/Play-Pause
        if isCameraViewMode {
            if input.pausePressed || input.toggleWeaponBarPressed {
                isCameraViewMode = false
                updateHUD()
                return
            }
            if input.firePressed {
                cameraViewWideZoom.toggle()
            }
            let panSpeed: CGFloat = cameraViewWideZoom ? 1050 : 780
            cameraViewPos.x = max(120, min(WorldConstants.width - 120, cameraViewPos.x + input.moveX * panSpeed * CGFloat(dt)))
            cameraViewPos.y = max(120, min(WorldConstants.height - 120, cameraViewPos.y + input.aimY * panSpeed * CGFloat(dt)))
            updateEnvironment(dt: dt)
            syncWorms()
            syncCrates()
            updateCamera(dt: realDt)
            updateHUD()
            return
        }

        if input.pausePressed {
            isGameplayPaused = true
            gameDelegate?.gameSceneDidRequestPause()
            return
        }

        engine.update(dt: dt, input: &input)
        handleEngineEvents(engine.drainEvents())
        updateFeedbackSounds()

        syncTerrainTextureIfNeeded()
        updateEnvironment(dt: dt)
        syncWorms()
        detectWormTransitions()
        syncProjectiles()
        syncCrates()
        updateAimingAndOverlays()
        updateCamera(dt: realDt)
        updateHUD()
    }

    /// Charge tone, weapon bar whoosh and weapon-select clicks.
    private func updateFeedbackSounds() {
        var isCharging = false
        if case .charging = engine.phase { isCharging = true }
        if isCharging != wasCharging {
            wasCharging = isCharging
            if isCharging {
                SoundEngine.shared.startCharge()
            } else {
                SoundEngine.shared.stopCharge()
            }
        }

        if engine.isWeaponBarOpen != lastWeaponBarOpen {
            lastWeaponBarOpen = engine.isWeaponBarOpen
            SoundEngine.shared.play(.weaponBarOpen, volume: lastWeaponBarOpen ? 1.0 : 0.6)
        }

        let weapon = engine.selectedWeapon
        if weapon != lastSelectedWeapon {
            var isBanner = false
            if case .turnBanner = engine.phase { isBanner = true }
            if lastSelectedWeapon != nil && !isBanner {
                SoundEngine.shared.play(.weaponSelect)
            }
            lastSelectedWeapon = weapon
        }
    }

    /// Landings (squash + dust + thud), footsteps and knockouts, derived by
    /// comparing each worm with its state on the previous frame.
    private func detectWormTransitions() {
        for worm in engine.worms {
            let id = worm.id
            let wasAlive = wormWasAlive[id] ?? worm.isAlive
            wormWasAlive[id] = worm.isAlive
            if wasAlive && !worm.isAlive {
                if worm.isDrowned {
                    slowMoRemaining = max(slowMoRemaining, slowMoDuration * 0.6)
                } else {
                    wormKnockedOut(worm)
                }
            }
            guard worm.isAlive, let node = wormNodes[id] else { continue }

            let wasGrounded = wormWasGrounded[id] ?? worm.isGrounded
            let lastVY = wormLastVelocityY[id] ?? 0
            if !wasGrounded && worm.isGrounded && lastVY < -240 {
                let strength = min(1.0, (-lastVY - 240) / 700)
                node.punchSquash(0.14 + 0.30 * strength)
                let feet = CGPoint(x: worm.position.x, y: worm.position.y - 14)
                JuiceFX.dust(at: feet, in: fxLayer, amount: 4 + Int(strength * 9), spread: 12 + 18 * strength)
                SoundEngine.shared.play(.land, at: feet, volume: Float(0.45 + 0.55 * strength))
                if strength > 0.45 { cameraShake.add(0.16 * strength) }
            }
            wormWasGrounded[id] = worm.isGrounded
            wormLastVelocityY[id] = worm.velocity.dy

            if worm.isGrounded && id == engine.activeWormID {
                let step = Int(floor(worm.walkPhase / .pi))
                if let last = wormLastWalkStep[id], last != step {
                    let feet = CGPoint(x: worm.position.x - worm.facing * 6, y: worm.position.y - 14)
                    SoundEngine.shared.play(.footstep, at: feet)
                    if step % 2 == 0 {
                        JuiceFX.dust(at: feet, in: fxLayer, amount: 2, spread: 4)
                    }
                }
                wormLastWalkStep[id] = step
            }
        }
    }

    private func wormKnockedOut(_ worm: WormState) {
        let teamColor = engine.teams[worm.teamIndex].descriptor.color
        JuiceFX.confetti(at: worm.position, in: fxLayer, colors: [teamColor, Art.sun, Art.cream])
        JuiceFX.hitSparks(at: worm.position, in: fxLayer, color: teamColor)
        spawnFloatingText("K.O.!", at: CGPoint(x: worm.position.x, y: worm.position.y + 70), color: Art.coral, fontSize: 40)
        SoundEngine.shared.play(.wormDeath, at: worm.position)
        cameraShake.add(0.25)
        slowMoRemaining = slowMoDuration
    }

    private func syncTerrainTextureIfNeeded() {
        guard renderedTerrainRevision != engine.terrain.revision else { return }
        renderedTerrainRevision = engine.terrain.revision
        let tex = engine.terrain.makeTexture()
        terrainSprite.texture = tex
        for ink in terrainInkLayers { ink.texture = tex }
        terrainPaintMask.texture = tex
        pruneDestroyedProps()
    }

    private func updateEnvironment(dt: TimeInterval) {
        for item in twinklingStars {
            let tw = 0.45 + 0.55 * sin(elapsedTime * 2.2 + item.phase)
            item.node.alpha = CGFloat(tw)
        }

        let baseDrift = engine.wind * 75 + (engine.wind >= 0 ? 14 : -14)
        for item in clouds {
            item.node.position.x += baseDrift * item.speedFactor * CGFloat(dt)
            if item.node.position.x > WorldConstants.width + 200 {
                item.node.position.x = -200
            } else if item.node.position.x < -200 {
                item.node.position.x = WorldConstants.width + 200
            }
        }

        for bird in skyBirds {
            bird.node.position.x += bird.speed * CGFloat(dt)
            bird.node.position.y += CGFloat(sin(elapsedTime * 3.8 + bird.phase) * 14.0 * dt)
            bird.node.yScale = CGFloat(0.75 + 0.35 * sin(elapsedTime * 6.5 + bird.phase))
            if bird.node.position.x > WorldConstants.width + 80 {
                bird.node.position.x = -80
            }
        }

        for mote in windMotes {
            mote.position.x += (engine.wind * 230) * CGFloat(dt)
            mote.position.y -= 18 * CGFloat(dt)
            if mote.position.x > WorldConstants.width + 20 { mote.position.x = -20 }
            if mote.position.x < -20 { mote.position.x = WorldConstants.width + 20 }
            if mote.position.y < engine.waterY { mote.position.y = WorldConstants.height - 20 }
        }

        for item in waterGlints {
            item.node.position.x += item.speed * CGFloat(dt)
            if item.node.position.x > WorldConstants.width + 40 { item.node.position.x = -40 }
            let wave = sin(item.node.position.x * 0.014 + CGFloat(elapsedTime * 2.7 + 1.4)) * 7.5
            item.node.position.y = engine.waterY + wave - 10
            let s = max(0, sin(elapsedTime * 1.3 + item.phase))
            item.node.alpha = CGFloat(pow(s, 6)) * 0.85
        }

        updateWaterWave(node: waterBackWave, baseY: engine.waterY + 8, phase: elapsedTime * 1.9, amp: 6.0, color: engine.config.mapTheme.waterColor.withAlphaComponent(0.55))
        updateWaterWave(node: waterFrontWave, baseY: engine.waterY, phase: elapsedTime * 2.7 + 1.4, amp: 7.5, color: engine.config.mapTheme.waterColor)
    }

    private func updateWaterWave(node: SKShapeNode, baseY: CGFloat, phase: TimeInterval, amp: CGFloat, color: SKColor) {
        let p = CGMutablePath()
        p.move(to: CGPoint(x: -160, y: -160))
        let step: CGFloat = 56
        var x: CGFloat = -160
        while x <= WorldConstants.width + 180 {
            let y = baseY + sin(x * 0.014 + CGFloat(phase)) * amp
            p.addLine(to: CGPoint(x: x, y: y))
            x += step
        }
        p.addLine(to: CGPoint(x: WorldConstants.width + 180, y: -160))
        p.closeSubpath()
        node.path = p
        node.fillColor = color
        node.strokeColor = Art.cream.withAlphaComponent(node === waterFrontWave ? 0.85 : 0.4)
        node.lineWidth = node === waterFrontWave ? 4 : 3
    }

    // MARK: - Entity Synchronization

    private func syncWorms() {
        for worm in engine.worms {
            guard let node = wormNodes[worm.id] else { continue }
            let isActive = (worm.id == engine.activeWormID)
            node.sync(with: worm, isActive: isActive, weapon: engine.selectedWeapon, time: elapsedTime)
        }
    }

    private func syncProjectiles() {
        let activeIDs = Set(engine.projectiles.map(\.id))

        for (id, node) in projectileNodes where !activeIDs.contains(id) {
            node.removeFromParent()
            projectileNodes.removeValue(forKey: id)
        }
        for (id, trail) in projectileTrails where !activeIDs.contains(id) {
            JuiceFX.retireTrail(trail)
            projectileTrails.removeValue(forKey: id)
        }

        for proj in engine.projectiles {
            let node: SKNode
            if let existing = projectileNodes[proj.id] {
                node = existing
            } else {
                node = makeProjectileNode(for: proj)
                entityLayer.addChild(node)
                projectileNodes[proj.id] = node
                if let trail = JuiceFX.makeTrail(for: proj.weapon, isSubmunition: proj.isSubmunition, in: fxLayer) {
                    projectileTrails[proj.id] = trail
                }
            }
            node.position = proj.position
            if let trail = projectileTrails[proj.id] {
                // Rocket exhaust sits behind the nose, opposite the flight direction
                if proj.weapon == .bazooka || proj.weapon == .airstrike {
                    let len = max(1, hypot(proj.velocity.dx, proj.velocity.dy))
                    trail.position = CGPoint(x: proj.position.x - proj.velocity.dx / len * 18, y: proj.position.y - proj.velocity.dy / len * 18)
                } else {
                    trail.position = proj.position
                }
            }
            if let body = node.childNode(withName: "body") {
                if proj.weapon == .sheep {
                    body.xScale = proj.sheepDirection >= 0 ? 1 : -1
                    body.zRotation = CGFloat(sin(elapsedTime * 14.0) * 0.14)
                } else if proj.weapon == .dynamite {
                    let pulse = 1.0 + CGFloat(sin(elapsedTime * 18.0) * 0.08)
                    body.setScale(pulse)
                } else {
                    body.zRotation = proj.rotation
                }
            }
            if let fuse = proj.fuseRemaining, let label = node.childNode(withName: "fuseLabel") as? SKLabelNode {
                let sec = max(1, Int(ceil(fuse)))
                label.text = "\(sec)"
                label.fontColor = fuse < 1.0 ? Art.coral : Art.cream
            }
            if proj.weapon == .dynamite && Int(elapsedTime * 60) % 5 == 0 {
                spawnSmokePuff(at: CGPoint(x: proj.position.x, y: proj.position.y + 18), radius: 4, alpha: 0.65)
            }
        }
    }

    private func makeProjectileNode(for proj: ProjectileState) -> SKNode {
        let root = SKNode()
        let body = SKNode()
        body.name = "body"

        // Flying projectiles use the bold small sprites plus a soft cream halo so
        // they always separate from sky, terrain and water.
        func sprite(_ name: String, maxSide: CGFloat) -> SKSpriteNode {
            let s = SKSpriteNode(imageNamed: name)
            s.setScale(maxSide / max(1, max(s.size.width, s.size.height)))
            return s
        }

        switch proj.weapon {
        case .bazooka, .airstrike:
            let rocket = sprite("proj_rocket", maxSide: proj.weapon == .airstrike ? 38 : 42)
            if proj.weapon == .airstrike {
                rocket.color = Art.sky
                rocket.colorBlendFactor = 0.45
            }
            body.addChild(rocket)

        case .grenade, .clusterBomb, .holyGrenade, .bananaBomb, .dynamite:
            let sz: CGFloat = proj.isSubmunition ? 24 : (proj.weapon == .dynamite ? 40 : (proj.weapon == .holyGrenade ? 38 : 34))
            let halo = SKShapeNode(circleOfRadius: sz * 0.55)
            halo.fillColor = Art.cream.withAlphaComponent(0.28)
            halo.strokeColor = .clear
            root.addChild(halo)
            body.addChild(sprite(proj.weapon.smallIconName, maxSide: sz))

        case .sheep:
            body.addChild(sprite(WeaponKind.sheep.smallIconName, maxSide: 50))

        case .shotgun, .firePunch, .rope, .jetpack, .baseballBat, .blowtorch, .teleport:
            break
        }

        root.addChild(body)

        if proj.fuseRemaining != nil {
            let fuseBg = SKShapeNode(circleOfRadius: 13)
            fuseBg.fillColor = Art.inkDeep
            fuseBg.strokeColor = Art.cream
            fuseBg.lineWidth = 2
            fuseBg.position = CGPoint(x: 0, y: 34)
            root.addChild(fuseBg)

            let fuseLabel = Art.label(17, .black)
            fuseLabel.name = "fuseLabel"
            fuseLabel.verticalAlignmentMode = .center
            fuseLabel.position = CGPoint(x: 0, y: 34)
            root.addChild(fuseLabel)
        }

        return root
    }

    private func syncCrates() {
        let activeIDs = Set(engine.crates.map(\.id))
        for (id, node) in crateNodes where !activeIDs.contains(id) {
            node.removeFromParent()
            crateNodes.removeValue(forKey: id)
        }

        for crate in engine.crates {
            let node: SKNode
            if let existing = crateNodes[crate.id] {
                node = existing
            } else {
                node = makeCrateNode(for: crate)
                entityLayer.addChild(node)
                crateNodes[crate.id] = node
            }
            node.position = crate.position
            let wasFalling = crateWasParachuting[crate.id] ?? crate.isParachuting
            if wasFalling && !crate.isParachuting {
                let base = CGPoint(x: crate.position.x, y: crate.position.y - 18)
                JuiceFX.dust(at: base, in: fxLayer, amount: 8, spread: 22)
                SoundEngine.shared.play(.crateLand, at: base)
                node.setScale(1.0)
                node.run(.sequence([.scaleX(to: 1.18, y: 0.82, duration: 0.06), .scale(to: 1.0, duration: 0.18)]))
            }
            crateWasParachuting[crate.id] = crate.isParachuting
            if let chute = node.childNode(withName: "chute") {
                chute.isHidden = !crate.isParachuting
                if crate.isParachuting {
                    node.zRotation = CGFloat(sin(elapsedTime * 3.2 + Double(crate.id)) * 0.12)
                } else {
                    node.zRotation = 0
                }
            }
        }
    }

    private func makeCrateNode(for crate: CrateState) -> SKNode {
        let root = SKNode()

        // Striped coral/cream parachute with plum ink, matching the painted crates
        let chute = SKNode()
        chute.name = "chute"
        let canopyPath: CGPath = {
            let p = CGMutablePath()
            p.addArc(center: CGPoint(x: 0, y: 42), radius: 32, startAngle: 0, endAngle: .pi, clockwise: false)
            p.addQuadCurve(to: CGPoint(x: 32, y: 42), control: CGPoint(x: 0, y: 32))
            p.closeSubpath()
            return p
        }()
        let canopy = SKShapeNode(path: canopyPath)
        canopy.fillColor = Art.cream
        canopy.strokeColor = Art.ink
        canopy.lineWidth = 3
        chute.addChild(canopy)
        let stripe = SKShapeNode(path: {
            let p = CGMutablePath()
            p.move(to: CGPoint(x: -9, y: 38))
            p.addLine(to: CGPoint(x: -6, y: 73))
            p.addLine(to: CGPoint(x: 6, y: 73))
            p.addLine(to: CGPoint(x: 9, y: 38))
            p.closeSubpath()
            return p
        }())
        stripe.fillColor = Art.coral
        stripe.strokeColor = .clear
        stripe.zPosition = 0.1
        chute.addChild(stripe)
        let canopyInk = SKShapeNode(path: canopyPath)
        canopyInk.fillColor = .clear
        canopyInk.strokeColor = Art.ink
        canopyInk.lineWidth = 3
        canopyInk.zPosition = 0.2
        chute.addChild(canopyInk)

        let strings = SKShapeNode(path: {
            let p = CGMutablePath()
            p.move(to: CGPoint(x: -30, y: 40)); p.addLine(to: CGPoint(x: -12, y: 16))
            p.move(to: CGPoint(x: 30, y: 40)); p.addLine(to: CGPoint(x: 12, y: 16))
            p.move(to: CGPoint(x: 0, y: 36)); p.addLine(to: CGPoint(x: 0, y: 18))
            return p
        }())
        strings.strokeColor = Art.ink.withAlphaComponent(0.8)
        strings.lineWidth = 1.8
        chute.addChild(strings)
        root.addChild(chute)

        let isHealth: Bool
        if case .health = crate.kind { isHealth = true } else { isHealth = false }

        let sprite = SKSpriteNode(imageNamed: isHealth ? "crate_med" : "crate_weapon")
        sprite.setScale(40 / max(1, sprite.size.height))
        sprite.zPosition = 0.5
        root.addChild(sprite)

        return root
    }

    private func updateAimingAndOverlays() {
        let weaponUsesAim: Bool
        switch engine.selectedWeapon {
        case .bazooka, .grenade, .clusterBomb, .shotgun, .holyGrenade, .bananaBomb, .rope, .baseballBat, .blowtorch:
            weaponUsesAim = true
        case .airstrike, .sheep, .firePunch, .dynamite, .jetpack, .teleport:
            weaponUsesAim = false
        }

        let showAim: Bool
        switch engine.phase {
        case .playerControl, .charging:
            showAim = !engine.isWeaponBarOpen && weaponUsesAim
        default:
            showAim = false
        }

        if showAim, let worm = engine.activeWorm, worm.isAlive {
            aimCrosshair.isHidden = false
            let dir = worm.aimDirection
            let dist: CGFloat = 104
            aimCrosshair.position = CGPoint(x: worm.position.x + dir.dx * dist, y: worm.position.y + 4 + dir.dy * dist)
            aimCrosshair.zRotation = CGFloat(elapsedTime * 1.4)

            for (idx, dot) in aimDots.enumerated() {
                let frac = CGFloat(idx + 1) / CGFloat(aimDots.count + 1)
                dot.isHidden = false
                dot.position = CGPoint(x: worm.position.x + dir.dx * dist * frac, y: worm.position.y + 4 + dir.dy * dist * frac)
            }
        } else {
            aimCrosshair.isHidden = true
            for dot in aimDots { dot.isHidden = true }
        }

        if case .charging(let power) = engine.phase, let worm = engine.activeWorm, worm.isAlive {
            powerMeterNode.isHidden = false
            powerMeterNode.position = CGPoint(x: worm.position.x, y: worm.position.y + 4)
            powerMeterNode.zRotation = worm.worldAimAngle

            // Tapered Worms-style charge wedge: grows smoothly up to (never past) the crosshair ring!
            let length = 12 + power * 60
            let tipHalfH = 3.5 + power * 9.5
            let path = CGMutablePath()
            path.move(to: CGPoint(x: 20, y: -3.5))
            path.addLine(to: CGPoint(x: 20 + length, y: -tipHalfH))
            path.addLine(to: CGPoint(x: 20 + length, y: tipHalfH))
            path.addLine(to: CGPoint(x: 20, y: 3.5))
            path.closeSubpath()
            powerMeterFill.path = path
            // Leaf → sunflower → coral as the charge builds, outlined in plum ink
            let low = power < 0.5 ? Art.leaf : Art.sun
            let high = power < 0.5 ? Art.sun : Art.coral
            let t = power < 0.5 ? power * 2 : (power - 0.5) * 2
            var r1: CGFloat = 0, g1: CGFloat = 0, b1: CGFloat = 0, a1: CGFloat = 0
            var r2: CGFloat = 0, g2: CGFloat = 0, b2: CGFloat = 0, a2: CGFloat = 0
            low.getRed(&r1, green: &g1, blue: &b1, alpha: &a1)
            high.getRed(&r2, green: &g2, blue: &b2, alpha: &a2)
            powerMeterFill.fillColor = SKColor(red: r1 + (r2 - r1) * t, green: g1 + (g2 - g1) * t, blue: b1 + (b2 - b1) * t, alpha: 1)
            powerMeterFill.strokeColor = Art.ink
            powerMeterFill.lineWidth = 3.4
        } else {
            powerMeterNode.isHidden = true
        }

        if case .airstrikeAiming(let targetX) = engine.phase {
            airstrikeOverlay.isHidden = false
            let groundY = engine.terrain.surfaceY(atWorldX: targetX) ?? engine.waterY
            let beamPath = CGMutablePath()
            beamPath.move(to: CGPoint(x: targetX, y: WorldConstants.height))
            beamPath.addLine(to: CGPoint(x: targetX, y: groundY))
            airstrikeBeam.path = beamPath
            airstrikeReticle.position = CGPoint(x: targetX, y: max(groundY, engine.waterY + 24))
            airstrikeReticle.setScale(1.0 + CGFloat(sin(elapsedTime * 8.0) * 0.10))
        } else {
            airstrikeOverlay.isHidden = true
        }

        // Ninja-Seil live rope
        if case .ropeSwinging(let anchor, _) = engine.phase, let worm = engine.activeWorm, worm.isAlive {
            ropeOverlay.isHidden = false
            let path = CGMutablePath()
            path.move(to: CGPoint(x: worm.position.x, y: worm.position.y + 6))
            path.addLine(to: anchor)
            ropeInkLine.path = path
            ropeInnerLine.path = path
            ropeHookSprite.position = anchor
            ropeHookSprite.zRotation = atan2(anchor.y - worm.position.y, anchor.x - worm.position.x) - .pi * 0.25
        } else {
            ropeOverlay.isHidden = true
        }

        // Teleport live portal reticle + exact landing ledge preview
        if case .teleportAiming(let target) = engine.phase {
            teleportOverlay.isHidden = false
            teleportOverlay.position = target
            teleportOverlay.setScale(1.0 + CGFloat(sin(elapsedTime * 7.0) * 0.08))

            switch engine.validateTeleportTarget(target) {
            case .valid(let landing):
                teleportOuterRing.strokeColor = Art.lagoon
                teleportOuterRing.fillColor = Art.lagoon.withAlphaComponent(0.20)
                teleportInnerRing.strokeColor = Art.sun
                teleportDropBeam.isHidden = false
                teleportLandingRing.isHidden = false
                let beam = CGMutablePath()
                beam.move(to: target)
                beam.addLine(to: landing)
                teleportDropBeam.path = beam
                teleportLandingRing.position = CGPoint(x: landing.x, y: landing.y - WorldConstants.wormRadius + 2)
                teleportLandingRing.setScale(1.0 + CGFloat(sin(elapsedTime * 9.0) * 0.10))
            case .insideTerrain, .overWater:
                teleportOuterRing.strokeColor = Art.coral
                teleportOuterRing.fillColor = Art.coral.withAlphaComponent(0.24)
                teleportInnerRing.strokeColor = Art.coral
                teleportDropBeam.isHidden = true
                teleportLandingRing.isHidden = true
            }
        } else {
            teleportOverlay.isHidden = true
            teleportDropBeam.isHidden = true
            teleportLandingRing.isHidden = true
        }
    }

    // MARK: - Smooth Camera Panning & Zoom Across 2880 × 1500 World

    private func clampedCameraPosition(for target: CGPoint, scale: CGFloat) -> CGPoint {
        let halfVisibleW = (WorldConstants.viewportWidth * scale) * 0.5
        let halfVisibleH = (WorldConstants.viewportHeight * scale) * 0.5
        let minX = min(WorldConstants.width * 0.5, halfVisibleW)
        let maxX = max(WorldConstants.width * 0.5, WorldConstants.width - halfVisibleW)
        let minY = min(WorldConstants.height * 0.5, halfVisibleH)
        let maxY = max(WorldConstants.height * 0.5, WorldConstants.height - halfVisibleH)
        return CGPoint(
            x: max(minX, min(maxX, target.x)),
            y: max(minY, min(maxY, target.y))
        )
    }

    private func updateCamera(dt: TimeInterval) {
        var target = CGPoint(x: WorldConstants.width * 0.5, y: WorldConstants.height * 0.45)
        var targetScale: CGFloat = 1.04

        if isCameraViewMode {
            target = cameraViewPos
            targetScale = cameraViewWideZoom ? 1.48 : 0.92
        } else {
        switch engine.phase {
        case .projectileInFlight:
            if let proj = engine.projectiles.first {
                target = proj.position
                targetScale = 1.08
            }
        case .airstrikeAiming(let targetX):
            target = CGPoint(x: targetX, y: WorldConstants.height * 0.48)
            targetScale = 1.36 // Wide dramatic overview of the 50% larger world!
        case .teleportAiming(let pt):
            target = pt
            targetScale = 1.36
        case .ropeSwinging, .jetpackFlying:
            if let worm = engine.activeWorm {
                target = worm.position
                targetScale = 1.12
            }
        case .blowtorching, .retreat:
            if let worm = engine.activeWorm {
                target = worm.position
                targetScale = 1.02
            }
        case .settling:
            if let exp = engine.lastExplosionPoint {
                target = exp
                targetScale = 1.08
            } else if let worm = engine.activeWorm {
                target = worm.position
                targetScale = 1.04
            }
        case .charging(let power):
            // Lean in slightly while charging to build tension
            if let worm = engine.activeWorm, worm.isAlive {
                target = worm.position
                targetScale = 1.02 - 0.08 * power
            }
        default:
            if let worm = engine.activeWorm, worm.isAlive {
                target = worm.position
                targetScale = engine.isWeaponBarOpen ? 1.15 : 1.02
            }
        }
        }

        // The smoothed "base" camera never sees the shake, so shake can't feed
        // back into the follow lerp.
        let lerp = min(1.0, CGFloat(dt) * 4.5)
        cameraBaseScale += (targetScale - cameraBaseScale) * lerp
        let clampedTarget = clampedCameraPosition(for: target, scale: cameraBaseScale)
        cameraBasePosition = CGPoint(
            x: cameraBasePosition.x + (clampedTarget.x - cameraBasePosition.x) * lerp,
            y: cameraBasePosition.y + (clampedTarget.y - cameraBasePosition.y) * lerp
        )

        zoomPunch *= CGFloat(pow(0.004, dt))
        let shake = cameraShake.update(dt: dt)
        hudCamera.setScale(cameraBaseScale * (1.0 - zoomPunch))
        hudCamera.position = CGPoint(x: cameraBasePosition.x + shake.offset.x, y: cameraBasePosition.y + shake.offset.y)
        hudCamera.zRotation = shake.angle

        SoundEngine.shared.listenerX = cameraBasePosition.x
        SoundEngine.shared.listenerHalfWidth = WorldConstants.viewportWidth * cameraBaseScale * 0.5
    }

    /// Shake + flash + zoom punch for an impact at `point`, scaled down with
    /// distance from what the player is looking at.
    private func impactFeedback(at point: CGPoint, trauma: CGFloat, flash: CGFloat = 0, punch: CGFloat = 0) {
        let dist = hypot(point.x - cameraBasePosition.x, point.y - cameraBasePosition.y)
        let falloff = max(0.25, 1.0 - dist / 1900)
        cameraShake.add(trauma * falloff)
        zoomPunch = max(zoomPunch, punch * falloff)
        if flash > 0 {
            JuiceFX.screenFlash(in: hudCamera, color: Art.cream, alpha: flash * falloff)
        }
    }

    // MARK: - HUD Refresh (German + Clear Multi-Shot & Retreat)

    private func updateHUD() {
        for (idx, item) in teamScoreBars.enumerated() {
            let hp = engine.teamHealthTotal(idx)
            item.hpLabel.text = "\(hp)"
            let frac = max(0, min(1, CGFloat(hp) / CGFloat(max(1, item.maxHP))))
            let barW = max(0, 286 * frac)
            item.fill.path = CGPath(roundedRect: CGRect(x: 0, y: 0, width: barW, height: 8), cornerWidth: 4, cornerHeight: 4, transform: nil)
            let isCurrent = (idx == engine.currentTeamIndex)
            item.bg.lineWidth = isCurrent ? 4 : 1.6
            item.bg.alpha = hp > 0 ? 1.0 : 0.42
        }

        // Timer (shows retreat countdown while fleeing Dynamite!)
        let displaySecs: Int
        let urgent: Bool
        if case .retreat(let rem) = engine.phase {
            displaySecs = max(1, Int(ceil(rem)))
            urgent = true
        } else {
            displaySecs = max(0, Int(ceil(engine.turnTimeRemaining)))
            urgent = displaySecs <= 5 && engine.phase == .playerControl
        }
        timerLabel.text = "\(displaySecs)"
        // Last seconds: tick-tock and a heartbeat pulse on the timer
        if urgent && displaySecs != lastTickSecond && displaySecs > 0 && !isCameraViewMode {
            SoundEngine.shared.play(displaySecs <= 3 ? .timerTickUrgent : .timerTick)
            timerLabel.removeAction(forKey: "pulse")
            timerLabel.setScale(displaySecs <= 3 ? 1.55 : 1.3)
            let settle = SKAction.scale(to: 1.0, duration: 0.25)
            settle.timingMode = .easeOut
            timerLabel.run(settle, withKey: "pulse")
        }
        lastTickSecond = displaySecs
        timerLabel.fontColor = urgent ? Art.coral : Art.cream
        timerBadge.strokeColor = urgent ? Art.coral : Art.cream.withAlphaComponent(0.25)

        // Active Weapon Chip with Painter Icon & Clear Multi-Shot Pips
        let w = engine.selectedWeapon
        if lastChipWeapon != w {
            let tex = SKTexture(imageNamed: w.smallIconName)
            weaponChipIcon.texture = tex
            let s = 46 / max(tex.size().width, tex.size().height)
            weaponChipIcon.size = CGSize(width: tex.size().width * s, height: tex.size().height * s)
            lastChipWeapon = w
        }
        weaponChipTitle.text = w.name
        weaponChipBg.strokeColor = w.accentColor.withAlphaComponent(0.88)

        if w == .shotgun {
            if engine.shotgunShotsRemaining == 1 {
                weaponChipAmmo.text = "● ○  Noch 1 Schuss!"
                weaponChipAmmo.fontColor = Art.sun
            } else {
                weaponChipAmmo.text = "● ●  2 Schüsse pro Zug"
                weaponChipAmmo.fontColor = Art.cream.withAlphaComponent(0.85)
            }
        } else if let ammo = engine.currentTeam.ammoCount(for: w) {
            weaponChipAmmo.text = "Vorrat: ×\(ammo) · \(w.tagBadge)"
            weaponChipAmmo.fontColor = Art.cream.withAlphaComponent(0.85)
        } else {
            weaponChipAmmo.text = "Vorrat: ∞ · \(w.tagBadge)"
            weaponChipAmmo.fontColor = Art.cream.withAlphaComponent(0.85)
        }

        // Wind gauge
        let windPct = Int(round(abs(engine.wind) * 100))
        if windPct < 4 {
            windTextLabel.text = "WINDSTILLE •"
        } else {
            let arrow = engine.wind > 0 ? "→" : "←"
            windTextLabel.text = "WIND \(windPct)% \(arrow)"
        }
        let fillW = abs(engine.wind) * 112
        let fillX = engine.wind >= 0 ? 0 : -fillW
        windBarFill.path = CGPath(roundedRect: CGRect(x: fillX, y: -6, width: fillW, height: 12), cornerWidth: 6, cornerHeight: 6, transform: nil)
        windBarFill.fillColor = engine.wind >= 0 ? Art.lagoon : Art.sun

        // Turn Banner (hidden while inspecting map)
        if case .turnBanner = engine.phase, !isCameraViewMode {
            turnBannerNode.isHidden = false
            let desc = engine.currentTeam.descriptor
            turnBannerBg.strokeColor = desc.color
            turnBannerTitle.text = "SPIELER \(desc.index + 1) – \(desc.name.uppercased())"
            let wormName = engine.activeWorm?.name ?? ""
            turnBannerSubtitle.text = "\(wormName) ist dran · Fernbedienung weitergeben!"
        } else {
            turnBannerNode.isHidden = true
        }

        // Persistent Status Pill for Camera View, Retreat, Shotgun 2nd Shot, Rope, Jetpack, Blowtorch, Teleport
        if isCameraViewMode {
            statusPillNode.isHidden = false
            statusPillBg.fillColor = Art.lagoon
            statusPillLabel.fontColor = Art.cream
            statusPillLabel.text = cameraViewWideZoom
                ? "KARTEN-ANSICHT (WEIT) · ←→↑↓ UMSEHEN · AUSWAHL: ZOOM"
                : "KARTEN-ANSICHT (NAH) · ←→↑↓ UMSEHEN · AUSWAHL: WEIT"
        } else if case .retreat(let rem) = engine.phase {
            statusPillNode.isHidden = false
            let hasDynamite = engine.projectiles.contains(where: { $0.weapon == .dynamite })
            statusPillBg.fillColor = hasDynamite ? Art.coral : Art.lagoon
            statusPillLabel.text = hasDynamite
                ? "DYNAMIT TICKT! SCHNELL WEGRENNEN! (\(max(1, Int(ceil(rem))))s)"
                : "RÜCKZUG · LAUF IN DECKUNG! (\(max(1, Int(ceil(rem))))s)"
        } else if case .ropeSwinging = engine.phase {
            statusPillNode.isHidden = false
            statusPillBg.fillColor = Art.sun
            statusPillLabel.fontColor = Art.ink
            statusPillLabel.text = "NINJA-SEIL · ←/→ SCHWINGEN · AUSWAHL: ABSPRINGEN!"
        } else if case .jetpackFlying(let fuel) = engine.phase {
            statusPillNode.isHidden = false
            statusPillBg.fillColor = Art.lagoon
            statusPillLabel.fontColor = Art.cream
            statusPillLabel.text = "JETPACK · TREIBSTOFF \(max(0, Int(round(fuel * 100))))% · AUSWAHL: LANDEN"
        } else if case .blowtorching = engine.phase {
            statusPillNode.isHidden = false
            statusPillBg.fillColor = Art.sky
            statusPillLabel.fontColor = Art.cream
            statusPillLabel.text = "SCHWEISSBRENNER · ↑/↓ TUNNEL LENKEN · AUSWAHL: STOP"
        } else if case .teleportAiming(let pt) = engine.phase {
            statusPillNode.isHidden = false
            statusPillLabel.fontColor = Art.cream
            switch engine.validateTeleportTarget(pt) {
            case .valid:
                statusPillBg.fillColor = Art.lagoon
                statusPillLabel.text = "TELEPORT · ←→↑↓ ZIEL WÄHLEN · AUSWAHL: LANDEN!"
            case .insideTerrain:
                statusPillBg.fillColor = Art.coral
                statusPillLabel.text = "TELEPORT · HIER IST FELS – FREIEN PLATZ WÄHLEN!"
            case .overWater:
                statusPillBg.fillColor = Art.coral
                statusPillLabel.text = "TELEPORT · NUR WASSER DARUNTER – ÜBER LAND ZIELEN!"
            }
        } else if engine.shotgunShotsRemaining == 1 && engine.phase == .playerControl {
            statusPillNode.isHidden = false
            statusPillBg.fillColor = SKColor(red: 0.93, green: 0.55, blue: 0.20, alpha: 1)
            statusPillLabel.fontColor = Art.cream
            statusPillLabel.text = "SCHROTFLINTE · NOCH 1 SCHUSS ÜBRIG! (● ○)"
        } else {
            statusPillNode.isHidden = true
            statusPillLabel.fontColor = Art.cream
        }

        // 2×5 Illustrated Weapon Drawer
        weaponBarContainer.isHidden = !engine.isWeaponBarOpen
        if engine.isWeaponBarOpen {
            for (i, slot) in weaponBarSlots.enumerated() {
                let isSelected = (i == engine.weaponBarSelectionIndex)
                let canUse = engine.currentTeam.canUse(slot.kind)
                slot.bg.lineWidth = isSelected ? 6 : 2.5
                slot.bg.strokeColor = isSelected ? Art.sun : Art.ink
                slot.bg.fillColor = isSelected ? slot.kind.accentColor.withAlphaComponent(0.42) : Art.inkSoft
                slot.bg.setScale(isSelected ? 1.06 : 1.0)
                slot.bg.zPosition = isSelected ? 5 : 1
                slot.bg.alpha = canUse ? 1.0 : 0.34
                if let count = engine.currentTeam.ammoCount(for: slot.kind) {
                    if count == 0 && slot.kind.isCrateSuperWeapon {
                        slot.ammoLabel.text = "★0"
                        slot.ammoLabel.fontColor = Art.sun
                    } else {
                        slot.ammoLabel.text = "×\(count)"
                        slot.ammoLabel.fontColor = Art.cream
                    }
                } else {
                    slot.ammoLabel.text = "∞"
                    slot.ammoLabel.fontColor = Art.cream
                }
            }
            let highlighted = WeaponKind.allCases[engine.weaponBarSelectionIndex]
            let countZeroCrate = (engine.currentTeam.ammoCount(for: highlighted) == 0 && highlighted.isCrateSuperWeapon)
            weaponBarSelectedTitle.text = countZeroCrate
                ? "\(highlighted.name.uppercased())  ·  NUR IN GOLDENEN WAFFENKISTEN!"
                : "\(highlighted.name.uppercased())  ·  \(highlighted.tagBadge)"
            weaponBarHintLabel.text = highlighted.hint
        }

        // Context-sensitive Controls Hint
        if isCameraViewMode {
            controlsHintLabel.text = "← → ↑ ↓ Karte erkunden  ·  Auswahl: Zoom wechseln  ·  Menü / Play-Pause: Zurück zum Wurm"
        } else if engine.isWeaponBarOpen {
            controlsHintLabel.text = "← → ↑ ↓ Waffe wählen  ·  Auswahl: Nehmen  ·  2× Play/Pause: Karten-Ansicht"
        } else if case .airstrikeAiming = engine.phase {
            controlsHintLabel.text = "← / → Ziel verschieben  ·  Auswahl drücken: 5 Raketen rufen!  ·  Play/Pause: Abbruch"
        } else if case .teleportAiming = engine.phase {
            controlsHintLabel.text = "← → ↑ ↓ Ziel wählen  ·  Auswahl drücken: Zauber-Sprung!  ·  Play/Pause: Abbruch"
        } else if case .ropeSwinging = engine.phase {
            controlsHintLabel.text = "← / → Schwingen  ·  ↑ / ↓ Seil kürzer/länger  ·  Auswahl: Abspringen!"
        } else if case .jetpackFlying = engine.phase {
            controlsHintLabel.text = "↑ Fliegen  ·  ← / → Steuern  ·  Auswahl: Landen (Zug läuft weiter!)"
        } else if case .blowtorching = engine.phase {
            controlsHintLabel.text = "↑ / ↓ Tunnel-Winkel lenken  ·  Auswahl: Aufhören"
        } else if case .retreat = engine.phase {
            controlsHintLabel.text = "← / → Schnell in Deckung laufen!  ·  2×↑ Hüpfen!"
        } else if case .projectileInFlight = engine.phase, engine.projectiles.contains(where: { $0.weapon == .sheep }) {
            controlsHintLabel.text = "Super-Schaf läuft!  ·  Auswahl drücken für Sofort-Knall!"
        } else if isGameControllerConnected {
            controlsHintLabel.text = "Stick: Laufen & Zielen · R2/X: Schießen · A: Hüpfen · L1/R1/Y: Waffen · L2: Karte"
        } else {
            controlsHintLabel.text = "Klicken: ←/→ Laufen · ↑/↓ Zielen · Auswahl: Schießen · 2×↑ Hüpfen · Play: Waffen · 2×Play: Karte"
        }
    }

    // MARK: - VFX & Audio Event Handling

    private func handleEngineEvents(_ events: [GameEvent]) {
        var frameMaxDamage = 0
        var frameHadExplosion = false
        var frameOwnGoal = false

        for event in events {
            switch event {
            case .explosion(let center, let radius, let isHoly):
                frameHadExplosion = true
                spawnExplosionFX(at: center, radius: radius, isHoly: isHoly)
                let power = min(1.6, radius / 70)
                if isHoly {
                    impactFeedback(at: center, trauma: 0.95, flash: 0.55, punch: 0.07)
                    SoundEngine.shared.play(.holyExplosion, at: center)
                } else {
                    impactFeedback(at: center, trauma: 0.22 + 0.38 * power, flash: 0.10 + 0.14 * power, punch: 0.025 * power)
                    let effect: SoundEffect = radius < 45 ? .explosionSmall : (radius < 90 ? .explosion : .explosionBig)
                    SoundEngine.shared.play(effect, at: center)
                }

            case .shotgunTracer(let from, let to):
                spawnShotgunTracer(from: from, to: to)
                JuiceFX.hitSparks(at: to, in: fxLayer, color: Art.sun)
                let angle = atan2(to.y - from.y, to.x - from.x)
                JuiceFX.muzzleFlash(at: from, angle: angle, in: fxLayer)
                cameraShake.addKick(dx: -cos(angle) * 22, dy: -sin(angle) * 22)
                impactFeedback(at: from, trauma: 0.2)

            case .shotgunSecondShotReady(let pos):
                spawnFloatingText("NOCH 1 SCHUSS!", at: CGPoint(x: pos.x, y: pos.y + 52), color: SKColor(red: 1.0, green: 0.86, blue: 0.30, alpha: 1), fontSize: 28)

            case .firePunchBurst(let pos, _):
                spawnExplosionFX(at: pos, radius: 40, isHoly: false)
                spawnSparkleBurst(at: pos, color: SKColor(red: 1.0, green: 0.45, blue: 0.14, alpha: 1))
                spawnFloatingText("FEUERFAUST!", at: CGPoint(x: pos.x, y: pos.y + 42), color: SKColor(red: 1.0, green: 0.62, blue: 0.18, alpha: 1), fontSize: 30)
                impactFeedback(at: pos, trauma: 0.4, flash: 0.12, punch: 0.03)
                SoundEngine.shared.play(.firePunch, at: pos)

            case .baseballHit(let pos, let didHitEnemy):
                spawnSparkleBurst(at: pos, color: Art.sun)
                spawnFloatingText(didHitEnemy ? "HOMERUN!" : "DANEBEN!", at: CGPoint(x: pos.x, y: pos.y + 44), color: didHitEnemy ? Art.sun : Art.cream, fontSize: didHitEnemy ? 34 : 24)
                if didHitEnemy {
                    JuiceFX.hitSparks(at: pos, in: fxLayer, color: Art.sun)
                    impactFeedback(at: pos, trauma: 0.45, flash: 0.15, punch: 0.04)
                    hitStopRemaining = max(hitStopRemaining, 0.12)
                }
                SoundEngine.shared.play(.baseballCrack, at: pos)

            case .ropeAttached(let anchor):
                spawnSparkleBurst(at: anchor, color: Art.sun)
                JuiceFX.dust(at: anchor, in: fxLayer, amount: 4, spread: 6)
                SoundEngine.shared.play(.ropeHook, at: anchor)

            case .ropeMissed(let pos):
                spawnFloatingText("KEIN HALT!", at: CGPoint(x: pos.x, y: pos.y + 42), color: Art.cream, fontSize: 22)

            case .teleported(let from, let to):
                spawnSparkleBurst(at: from, color: Art.lagoon)
                spawnSparkleBurst(at: to, color: Art.sun)
                JuiceFX.hitSparks(at: to, in: fxLayer, color: Art.lagoon)
                spawnFloatingText("ZAPP!", at: CGPoint(x: to.x, y: to.y + 46), color: Art.sun, fontSize: 32)
                SoundEngine.shared.play(.teleportWarp, at: to)

            case .blowtorchSpark(let pos):
                spawnSmokePuff(at: pos, radius: 9, alpha: 0.58)
                let spark = SKShapeNode(circleOfRadius: 4)
                spark.fillColor = Bool.random() ? Art.lagoon : Art.sun
                spark.strokeColor = .clear
                spark.position = pos
                spark.zPosition = JuiceFX.Z.sparks
                fxLayer.addChild(spark)
                spark.run(.sequence([.group([.moveBy(x: CGFloat.random(in: -26...26), y: CGFloat.random(in: -14...26), duration: 0.22), .fadeOut(withDuration: 0.22)]), .removeFromParent()]))

            case .jetpackThrust(let pos):
                spawnSmokePuff(at: pos, radius: 10, alpha: 0.62)
                let flame = SKShapeNode(circleOfRadius: 7)
                flame.fillColor = Art.sun
                flame.strokeColor = Art.coral
                flame.lineWidth = 2
                flame.position = pos
                flame.zPosition = JuiceFX.Z.fire
                fxLayer.addChild(flame)
                flame.run(.sequence([.group([.moveBy(x: 0, y: -22, duration: 0.18), .scale(to: 0.2, duration: 0.18), .fadeOut(withDuration: 0.18)]), .removeFromParent()]))
                SoundEngine.shared.play(.jetpackPuff, at: pos)

            case .sheepBaa(let pos):
                spawnFloatingText("MÄH!!", at: CGPoint(x: pos.x, y: pos.y + 40), color: .white, fontSize: 28)
                SoundEngine.shared.play(.sheepBaa, at: pos)

            case .dynamitePlaced(let pos):
                spawnFloatingText("LAUF WEG!", at: CGPoint(x: pos.x, y: pos.y + 46), color: SKColor(red: 1.0, green: 0.34, blue: 0.28, alpha: 1), fontSize: 30)
                SoundEngine.shared.play(.dynamitePlace, at: pos)

            case .wormDamaged(let wormID, let amount, let pos):
                JuiceFX.damageNumber(amount, at: pos, in: fxLayer)
                JuiceFX.hitSparks(at: pos, in: fxLayer, color: Art.coral)
                SoundEngine.shared.play(.hurt, at: pos)
                frameMaxDamage = max(frameMaxDamage, amount)
                if let worm = engine.worms.first(where: { $0.id == wormID }) {
                    if worm.teamIndex == engine.currentTeamIndex {
                        frameOwnGoal = true
                    } else {
                        turnEnemyHits.insert(wormID)
                    }
                }

            case .wormDrowned(let wormID, let pos):
                spawnWaterSplash(at: pos)
                if wormID >= 0 {
                    spawnFloatingText("PLATSCH!", at: CGPoint(x: pos.x, y: pos.y + 46), color: SKColor(red: 0.48, green: 0.90, blue: 1.0, alpha: 1), fontSize: 28)
                    cameraShake.add(0.2)
                }
                SoundEngine.shared.play(.splash, at: pos)

            case .wormJumped(let pos, _):
                spawnSmokePuff(at: CGPoint(x: pos.x, y: pos.y - 12), radius: 8, alpha: 0.45)
                JuiceFX.dust(at: CGPoint(x: pos.x, y: pos.y - 14), in: fxLayer, amount: 4, spread: 10)
                wormNodes[engine.activeWormID]?.punchSquash(-0.22)
                SoundEngine.shared.play(.jump, at: pos)

            case .projectileFired(let weapon, let pos):
                switch weapon {
                case .airstrike:
                    SoundEngine.shared.play(.airstrikeWhistle, at: pos)
                case .bazooka:
                    spawnSmokePuff(at: pos, radius: 13, alpha: 0.72)
                    let angle = engine.activeWorm?.worldAimAngle ?? 0
                    JuiceFX.muzzleFlash(at: pos, angle: angle, in: fxLayer)
                    cameraShake.addKick(dx: -cos(angle) * 18, dy: -sin(angle) * 18)
                    impactFeedback(at: pos, trauma: 0.14)
                    SoundEngine.shared.play(.bazookaFire, at: pos)
                case .shotgun:
                    SoundEngine.shared.play(.shotgun, at: pos)
                default:
                    spawnSmokePuff(at: pos, radius: 9, alpha: 0.5)
                    SoundEngine.shared.play(.throwWhoosh, at: pos)
                }

            case .grenadeBounce(let pos):
                SoundEngine.shared.play(.grenadeBounce, at: pos)
                JuiceFX.dust(at: pos, in: fxLayer, amount: 2, spread: 4)

            case .crateCollected(let pos, let label, let isHealth):
                let col = isHealth ? SKColor(red: 0.34, green: 0.96, blue: 0.56, alpha: 1) : SKColor(red: 1.0, green: 0.88, blue: 0.30, alpha: 1)
                spawnSparkleBurst(at: pos, color: col)
                JuiceFX.confetti(at: pos, in: fxLayer, colors: [col, Art.cream])
                spawnFloatingText(label, at: CGPoint(x: pos.x, y: pos.y + 28), color: col, fontSize: 26)
                SoundEngine.shared.play(.cratePickup, at: pos)

            case .crateDropped(let pos, let isHealth):
                let col = isHealth ? Art.leaf : Art.sun
                let text = isHealth ? "MEDIZINKISTE!" : "WAFFENKISTE!"
                spawnFloatingText(text, at: CGPoint(x: pos.x, y: min(WorldConstants.height - 120, pos.y - 40)), color: col, fontSize: 24)
                SoundEngine.shared.play(.cratePickup, at: pos)

            case .turnStarted:
                turnEnemyHits.removeAll()
                turnAnnouncedHits = 0
                turnAnnouncedOwnGoal = false
                lastTickSecond = -1
                SoundEngine.shared.play(.turnStart)
                // Pop the turn banner in with a little overshoot
                turnBannerNode.removeAction(forKey: "pop")
                turnBannerNode.setScale(0.5)
                let up = SKAction.scale(to: 1.08, duration: 0.16)
                up.timingMode = .easeOut
                turnBannerNode.run(.sequence([up, .scale(to: 1.0, duration: 0.1)]), withKey: "pop")

            case .suddenDeathTriggered:
                JuiceFX.announce("WASSERALARM!", subtitle: "Das Wasser steigt!", color: Art.coral, in: hudLayer)
                JuiceFX.screenFlash(in: hudCamera, color: Art.coral, alpha: 0.35, duration: 0.5)
                cameraShake.add(0.5)
                SoundEngine.shared.play(.suddenDeathAlarm)

            case .holyChoir(let pos):
                spawnSparkleBurst(at: pos, color: SKColor(red: 1.0, green: 0.92, blue: 0.34, alpha: 1))
                spawnFloatingText("HALLELUJA!", at: CGPoint(x: pos.x, y: pos.y + 48), color: SKColor(red: 1.0, green: 0.92, blue: 0.34, alpha: 1), fontSize: 38)
                SoundEngine.shared.play(.holyChoir, at: pos)

            case .matchEnded(let winnerTeamIndex):
                SoundEngine.shared.stopCharge()
                SoundEngine.shared.stopMusic()
                SoundEngine.shared.play(.victory)
                if !didNotifyMatchEnd {
                    didNotifyMatchEnd = true
                    gameDelegate?.gameSceneDidFinishMatch(winnerTeamIndex: winnerTeamIndex, teams: engine.teams)
                }
            }
        }

        // Heavy hits freeze the frame for a beat so they land
        if frameMaxDamage > 0 {
            hitStopRemaining = max(hitStopRemaining, frameMaxDamage >= 35 ? 0.11 : 0.06)
        } else if frameHadExplosion {
            hitStopRemaining = max(hitStopRemaining, 0.03)
        }
        // Own goals only count for blasts, not for clumsy fall damage
        announceTurnHighlights(frameMaxDamage: frameMaxDamage, ownGoal: frameOwnGoal && frameHadExplosion)
    }

    /// Announcer stingers for multi-hits, huge hits and own goals.
    private func announceTurnHighlights(frameMaxDamage: Int, ownGoal: Bool) {
        let hits = turnEnemyHits.count
        if hits >= 2 && hits > turnAnnouncedHits {
            turnAnnouncedHits = hits
            let text: String
            switch hits {
            case 2: text = "DOPPELTREFFER!"
            case 3: text = "DREIFACHTREFFER!"
            default: text = "MEGA-TREFFER!"
            }
            JuiceFX.announce(text, subtitle: "\(hits) Würmer erwischt", color: Art.sun, in: hudLayer)
            SoundEngine.shared.play(.comboStinger)
        } else if frameMaxDamage >= 45 && turnAnnouncedHits == 0 {
            turnAnnouncedHits = 1
            JuiceFX.announce("VOLLTREFFER!", subtitle: "\(frameMaxDamage) Schaden", color: Art.sun, in: hudLayer)
            SoundEngine.shared.play(.comboStinger)
        } else if ownGoal && !turnAnnouncedOwnGoal && turnEnemyHits.isEmpty {
            turnAnnouncedOwnGoal = true
            JuiceFX.announce("EIGENTOR!", subtitle: "Autsch…", color: Art.coral, in: hudLayer)
        }
    }

    private func spawnSparkleBurst(at center: CGPoint, color: SKColor) {
        let colors = [color, Art.cream, Art.sun]
        for i in 0..<14 {
            let star = SKShapeNode(path: sparklePath(radius: CGFloat.random(in: 6...10)))
            star.fillColor = colors[i % colors.count]
            star.strokeColor = .clear
            star.position = center
            star.zPosition = JuiceFX.Z.sparks
            fxLayer.addChild(star)
            let angle = CGFloat(i) / 14.0 * .pi * 2 + CGFloat.random(in: -0.2...0.2)
            let dist = CGFloat.random(in: 38...88)
            star.run(.sequence([
                .group([
                    .moveBy(x: cos(angle) * dist, y: sin(angle) * dist + 20, duration: 0.52),
                    .scale(to: 0.2, duration: 0.52),
                    .fadeOut(withDuration: 0.52)
                ]),
                .removeFromParent()
            ]))
        }
    }

    private func spawnExplosionFX(at center: CGPoint, radius: CGFloat, isHoly: Bool) {
        let debris = engine.terrain.sampleColors(around: center, radius: radius, count: 3).map {
            SKColor(red: CGFloat($0.r) / 255, green: CGFloat($0.g) / 255, blue: CGFloat($0.b) / 255, alpha: 1)
        }
        JuiceFX.explosion(at: center, radius: radius, isHoly: isHoly, debrisColors: debris, wind: engine.wind, in: fxLayer)
    }

    private func spawnSmokePuff(at point: CGPoint, radius: CGFloat, alpha: CGFloat) {
        let puff = SKShapeNode(circleOfRadius: radius)
        puff.position = point
        puff.fillColor = Art.cream.withAlphaComponent(alpha)
        puff.strokeColor = .clear
        puff.zPosition = JuiceFX.Z.smoke
        fxLayer.addChild(puff)
        puff.run(.sequence([
            .group([
                .moveBy(x: engine.wind * 28, y: CGFloat.random(in: 22...48), duration: 0.55),
                .scale(to: 1.8, duration: 0.55),
                .fadeOut(withDuration: 0.55)
            ]),
            .removeFromParent()
        ]))
    }

    private func spawnShotgunTracer(from start: CGPoint, to end: CGPoint) {
        let path = CGMutablePath()
        path.move(to: start)
        path.addLine(to: end)
        let glow = SKShapeNode(path: path)
        glow.strokeColor = Art.sun
        glow.lineWidth = 16
        glow.alpha = 0.45
        glow.blendMode = .add
        glow.zPosition = JuiceFX.Z.glow
        fxLayer.addChild(glow)
        glow.run(.sequence([.fadeOut(withDuration: 0.22), .removeFromParent()]))

        let line = SKShapeNode(path: path)
        line.strokeColor = Art.cream
        line.lineWidth = 4.2
        line.zPosition = JuiceFX.Z.sparks
        fxLayer.addChild(line)
        line.run(.sequence([
            .fadeOut(withDuration: 0.16),
            .removeFromParent()
        ]))
    }

    private func spawnWaterSplash(at point: CGPoint) {
        JuiceFX.waterSplash(at: point, in: fxLayer, waterColor: engine.config.mapTheme.waterColor)
    }

    private func spawnFloatingText(_ text: String, at point: CGPoint, color: SKColor, fontSize: CGFloat) {
        // Comic pop text: palette fill with a thick plum ink outline + drop shadow
        let label = SKLabelNode(attributedText: Art.outlinedText(text, size: fontSize, color: color))
        label.position = point

        let shadow = SKLabelNode(attributedText: Art.outlinedText(text, size: fontSize, color: Art.ink, outline: Art.ink))
        shadow.position = CGPoint(x: 0, y: -4)
        shadow.alpha = 0.55
        shadow.zPosition = -1
        label.addChild(shadow)

        label.zPosition = JuiceFX.Z.text
        label.setScale(0.6)
        label.run(.scale(to: 1.0, duration: 0.14))
        fxLayer.addChild(label)
        label.run(.sequence([
            .group([
                .moveBy(x: 0, y: 64, duration: 1.15),
                .sequence([.wait(forDuration: 0.60), .fadeOut(withDuration: 0.55)])
            ]),
            .removeFromParent()
        ]))
    }
}
