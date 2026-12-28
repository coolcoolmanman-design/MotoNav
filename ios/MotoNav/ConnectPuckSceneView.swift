import SwiftUI
import SceneKit

/// 连接圆盘：微雪 1.75 寸 C 型一体式 CNC 阳极氧化哑光铝合金鹅卵石外壳 + 2.5D 微弧大屏 + 黑夜模式同步棚拍光。
///
/// 0.16.2.248 视觉升级（经交互式 3D 预览定稿后 1:1 移植）：
/// - 单一无缝连续旋转体（Lathe Profile）：正面收紧微倒角银框，侧壁自然外鼓后向背面大幅弧形收窄，彻底消除旧版直筒接缝；
/// - 2.5D 微弧高光黑玻璃 + 1024² 无具体路名 MotoNav 昼夜通透 HUD（左上车速圆、居中蓝路线与车标、底部 ETA 胶囊）；
/// - 材质采用中间值哑光丝光阳极氧化喷砂铝（metalness 0.72 / roughness 0.50 + 各向同性细颗粒法线）；
/// - 侧键去除黑圈改为 CNC 浅灰机加工微细缝 + 5 麦克沉孔 + 底部硅胶 USB-C 防尘塞与挂绳孔；
/// - 随 `isDark` 实时切换白天/黑夜棚拍环境光。
struct ConnectPuckSceneView: UIViewRepresentable {
    var spinning: Bool
    var spinSeconds: TimeInterval
    var isDark: Bool = false

    func makeUIView(context: Context) -> SCNView {
        let view = SCNView()
        view.backgroundColor = .clear
        view.antialiasingMode = .multisampling4X
        view.autoenablesDefaultLighting = false
        view.allowsCameraControl = false
        view.isPlaying = true
        view.scene = context.coordinator.buildScene(isDark: isDark)
        context.coordinator.scnView = view
        return view
    }

    func updateUIView(_ uiView: SCNView, context: Context) {
        context.coordinator.setDarkMode(isDark)
        context.coordinator.setSpinning(spinning, duration: spinSeconds)
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator {
        weak var scnView: SCNView?
        private weak var sceneRef: SCNScene?
        private var spinRoot: SCNNode?
        private var spinning = false
        private var appliedDark: Bool?

        func buildScene(isDark: Bool) -> SCNScene {
            let scene = SCNScene()
            scene.background.contents = UIColor.clear
            self.sceneRef = scene
            applyLighting(to: scene, isDark: isDark)
            appliedDark = isDark

            let cam = SCNNode()
            cam.camera = SCNCamera()
            cam.camera?.fieldOfView = 32
            cam.camera?.wantsHDR = true
            cam.camera?.wantsExposureAdaptation = false
            cam.camera?.bloomIntensity = 0.04
            cam.camera?.bloomThreshold = 0.96
            cam.position = SCNVector3(0.14, 0.30, 4.15)
            cam.look(at: SCNVector3(0, -0.02, 0))
            scene.rootNode.addChildNode(cam)

            let ambient = SCNNode()
            ambient.light = SCNLight()
            ambient.light?.type = .ambient
            ambient.light?.intensity = 105
            ambient.light?.color = UIColor(red: 0.78, green: 0.80, blue: 0.84, alpha: 1)
            scene.rootNode.addChildNode(ambient)

            let key = SCNNode()
            key.light = SCNLight()
            key.light?.type = .directional
            key.light?.intensity = 420
            key.light?.castsShadow = false
            key.light?.color = UIColor(red: 0.96, green: 0.97, blue: 0.99, alpha: 1)
            key.eulerAngles = SCNVector3(-0.92, 0.52, 0)
            scene.rootNode.addChildNode(key)

            let fill = SCNNode()
            fill.light = SCNLight()
            fill.light?.type = .directional
            fill.light?.intensity = 190
            fill.light?.color = UIColor(red: 0.76, green: 0.79, blue: 0.84, alpha: 1)
            fill.eulerAngles = SCNVector3(-0.22, -1.10, 0)
            scene.rootNode.addChildNode(fill)

            let rim = SCNNode()
            rim.light = SCNLight()
            rim.light?.type = .directional
            rim.light?.intensity = 260
            rim.light?.color = UIColor(red: 0.86, green: 0.90, blue: 0.96, alpha: 1)
            rim.eulerAngles = SCNVector3(-0.25, 2.50, 0)
            scene.rootNode.addChildNode(rim)

            let spinRoot = SCNNode()
            spinRoot.position = SCNVector3(0, 0.02, 0)
            scene.rootNode.addChildNode(spinRoot)
            self.spinRoot = spinRoot

            let puck = makePuck()
            puck.eulerAngles = SCNVector3(-0.22, 0.42, 0)
            spinRoot.addChildNode(puck)

            return scene
        }

        func setDarkMode(_ isDark: Bool) {
            guard appliedDark != isDark, let scene = sceneRef else { return }
            appliedDark = isDark
            applyLighting(to: scene, isDark: isDark)
        }

        private func applyLighting(to scene: SCNScene, isDark: Bool) {
            scene.lightingEnvironment.contents = Self.studioEnvironment(isDark: isDark)
            scene.lightingEnvironment.intensity = isDark ? 1.18 : 1.10
        }

        /// 中间值阳极氧化哑光喷砂原色铝（保留柔和丝光反射，避免过亮镜面感）
        private func beadBlastedAluminum() -> SCNMaterial {
            let alum = SCNMaterial()
            alum.lightingModel = .physicallyBased
            alum.diffuse.contents = UIColor(red: 0.835, green: 0.855, blue: 0.882, alpha: 1)
            alum.metalness.contents = NSNumber(value: 0.72)
            alum.roughness.contents = NSNumber(value: 0.50)
            alum.fresnelExponent = 2.0
            if let grain = Self.beadBlastNormal() {
                alum.normal.contents = grain
                alum.normal.intensity = 0.58
                alum.normal.wrapS = .repeat
                alum.normal.wrapT = .repeat
                alum.normal.contentsTransform = SCNMatrix4MakeScale(7.5, 7.5, 1)
            }
            return alum
        }

        private static func pebbleRadiusAtZ(_ z: Float) -> Float {
            if z >= 0.05 {
                let t = min(1.0, (z - 0.05) / 0.145)
                return 0.905 + 0.095 * sqrtf(max(0, 1 - t * t))
            } else {
                let t = min(1.0, (0.05 - z) / 0.27)
                return 0.72 + 0.28 * powf(max(0, 1 - t * t), 0.62)
            }
        }

        /// 无缝连续旋转体（鹅卵石碗形外壳）
        private func makePebbleLatheGeometry(material: SCNMaterial) -> SCNGeometry {
            var profile: [(Float, Float)] = []
            profile.append((0.895, 0.196))
            for i in 0...14 {
                let t = Float(i) / 14.0
                let ang = Float.pi * 0.5 * (1.0 - t)
                let r = 0.905 + 0.095 * cosf(ang)
                let z = 0.05 + 0.145 * sinf(ang)
                profile.append((r, z))
            }
            for i in 1...26 {
                let t = Float(i) / 26.0
                let z = 0.05 - t * 0.27
                let r = 0.72 + 0.28 * powf(max(0, 1 - t * t), 0.62)
                profile.append((r, z))
            }
            profile.append((0.66, -0.222))
            profile.append((0.0, -0.224))

            let segs = 128
            let nP = profile.count
            var pNorm: [(Float, Float)] = []
            for i in 0..<nP {
                let a = profile[max(0, i - 1)]
                let b = profile[min(nP - 1, i + 1)]
                let dr = b.0 - a.0
                let dz = b.1 - a.1
                let len = max(1e-5, hypotf(dr, dz))
                pNorm.append((-dz / len, dr / len))
            }

            var verts: [SCNVector3] = []
            var norms: [SCNVector3] = []
            var uvs: [CGPoint] = []
            verts.reserveCapacity(nP * (segs + 1))
            norms.reserveCapacity(nP * (segs + 1))
            uvs.reserveCapacity(nP * (segs + 1))

            for j in 0..<nP {
                let (r, z) = profile[j]
                let (nr, nz) = pNorm[j]
                let v = CGFloat(j) / CGFloat(nP - 1)
                for i in 0...segs {
                    let u = CGFloat(i) / CGFloat(segs)
                    let a = Float(u) * Float.pi * 2.0
                    let ca = cosf(a), sa = sinf(a)
                    verts.append(SCNVector3(r * ca, r * sa, z))
                    norms.append(SCNVector3(nr * ca, nr * sa, nz))
                    uvs.append(CGPoint(x: u, y: v))
                }
            }

            let stride = segs + 1
            var indices: [UInt32] = []
            indices.reserveCapacity((nP - 1) * segs * 6)
            for j in 0..<(nP - 1) {
                for i in 0..<segs {
                    let k0 = UInt32(j * stride + i)
                    let k1 = k0 + 1
                    let k2 = UInt32((j + 1) * stride + i)
                    let k3 = k2 + 1
                    indices.append(contentsOf: [k0, k2, k1, k1, k2, k3])
                }
            }

            let geo = SCNGeometry(
                sources: [
                    SCNGeometrySource(vertices: verts),
                    SCNGeometrySource(normals: norms),
                    SCNGeometrySource(textureCoordinates: uvs)
                ],
                elements: [SCNGeometryElement(indices: indices, primitiveType: .triangles)]
            )
            geo.materials = [material]
            return geo
        }

        /// 2.5D 微弧圆形玻璃/屏幕网格
        private func makeDomedDiscGeometry(radius: Float, zBase: Float, domeHeight: Float,
                                           rings: Int, segs: Int, material: SCNMaterial) -> SCNGeometry {
            var verts: [SCNVector3] = []
            var norms: [SCNVector3] = []
            var uvs: [CGPoint] = []
            for j in 0...rings {
                let t = Float(j) / Float(rings)
                let r = t * radius
                let z = zBase + domeHeight * (1.0 - t * t)
                let slope = -2.0 * domeHeight * t / max(0.001, radius)
                let nl = hypotf(slope, 1.0)
                let nr = -slope / nl
                let nz = 1.0 / nl
                for i in 0...segs {
                    let a = Float(i) / Float(segs) * Float.pi * 2.0
                    let ca = cosf(a), sa = sinf(a)
                    verts.append(SCNVector3(r * ca, r * sa, z))
                    norms.append(SCNVector3(nr * ca, nr * sa, nz))
                    uvs.append(CGPoint(x: CGFloat(0.5 + 0.5 * t * ca), y: CGFloat(0.5 - 0.5 * t * sa)))
                }
            }
            let stride = segs + 1
            var indices: [UInt32] = []
            for j in 0..<rings {
                for i in 0..<segs {
                    let k0 = UInt32(j * stride + i)
                    let k1 = k0 + 1
                    let k2 = k0 + UInt32(stride)
                    let k3 = k2 + 1
                    indices.append(contentsOf: [k0, k1, k2, k1, k3, k2])
                }
            }
            let geo = SCNGeometry(
                sources: [
                    SCNGeometrySource(vertices: verts),
                    SCNGeometrySource(normals: norms),
                    SCNGeometrySource(textureCoordinates: uvs)
                ],
                elements: [SCNGeometryElement(indices: indices, primitiveType: .triangles)]
            )
            geo.materials = [material]
            return geo
        }

        /// 贴合鹅卵石曲面侧壁的弧形胶囊（按键 / 细缝 / 底部硅胶塞）
        private func makeRimPillGeometry(alphaCenter: Float, angularHalf: Float, zCenter: Float,
                                         zHalf: Float, proud: Float, material: SCNMaterial) -> SCNGeometry {
            let uSegs = 20, vSegs = 10
            var verts: [SCNVector3] = []
            var norms: [SCNVector3] = []
            var uvs: [CGPoint] = []
            for j in 0...vSegs {
                let v = Float(j) / Float(vSegs) * 2.0 - 1.0
                for i in 0...uSegs {
                    let u = Float(i) / Float(uSegs) * 2.0 - 1.0
                    let d = powf(abs(u), 3.2) + powf(abs(v), 3.2)
                    let h = d >= 1.0 ? 0.0 : sqrtf(max(0.0, 1.0 - d)) * proud
                    let a = alphaCenter + u * angularHalf
                    let z = zCenter + v * zHalf
                    let r = Self.pebbleRadiusAtZ(z) + h
                    let ca = cosf(a), sa = sinf(a)
                    verts.append(SCNVector3(r * ca, r * sa, z))
                    norms.append(SCNVector3(ca, sa, v * 0.22))
                    uvs.append(CGPoint(x: CGFloat((u + 1) * 0.5), y: CGFloat((v + 1) * 0.5)))
                }
            }
            let stride = uSegs + 1
            var indices: [UInt32] = []
            for j in 0..<vSegs {
                for i in 0..<uSegs {
                    let k0 = UInt32(j * stride + i)
                    let k1 = k0 + 1
                    let k2 = k0 + UInt32(stride)
                    let k3 = k2 + 1
                    indices.append(contentsOf: [k0, k1, k2, k1, k3, k2])
                }
            }
            let geo = SCNGeometry(
                sources: [
                    SCNGeometrySource(vertices: verts),
                    SCNGeometrySource(normals: norms),
                    SCNGeometrySource(textureCoordinates: uvs)
                ],
                elements: [SCNGeometryElement(indices: indices, primitiveType: .triangles)]
            )
            geo.materials = [material]
            return geo
        }

        private func makePuck() -> SCNNode {
            let g = SCNNode()
            let alum = beadBlastedAluminum()

            // 1. 一体式 CNC 铝合金鹅卵石机身
            g.addChildNode(SCNNode(geometry: makePebbleLatheGeometry(material: alum)))

            // 2. 2.5D 高光黑玻璃边框
            let bezelMat = SCNMaterial()
            bezelMat.lightingModel = .physicallyBased
            bezelMat.diffuse.contents = UIColor(red: 0.03, green: 0.035, blue: 0.045, alpha: 1)
            bezelMat.metalness.contents = NSNumber(value: 0.08)
            bezelMat.roughness.contents = NSNumber(value: 0.14)
            g.addChildNode(SCNNode(geometry: makeDomedDiscGeometry(
                radius: 0.922, zBase: 0.190, domeHeight: 0.022, rings: 16, segs: 96, material: bezelMat
            )))

            // 3. 2.5D 微弧 AMOLED 导航屏（无具体路名）
            let face = SCNMaterial()
            face.lightingModel = .constant
            let hud = Self.navigationScreenTexture()
            face.diffuse.contents = hud
            face.emission.contents = hud
            face.emission.intensity = 0.25
            g.addChildNode(SCNNode(geometry: makeDomedDiscGeometry(
                radius: 0.855, zBase: 0.196, domeHeight: 0.026, rings: 20, segs: 96, material: face
            )))

            // 4. 柔和低眩光 2.5D 玻璃反射层
            let coverMat = SCNMaterial()
            coverMat.lightingModel = .physicallyBased
            coverMat.diffuse.contents = UIColor(white: 1.0, alpha: 0.03)
            coverMat.metalness.contents = NSNumber(value: 0.04)
            coverMat.roughness.contents = NSNumber(value: 0.12)
            coverMat.transparency = 0.90
            coverMat.transparencyMode = .aOne
            coverMat.blendMode = .alpha
            coverMat.writesToDepthBuffer = false
            let coverNode = SCNNode(geometry: makeDomedDiscGeometry(
                radius: 0.858, zBase: 0.198, domeHeight: 0.026, rings: 14, segs: 72, material: coverMat
            ))
            coverNode.opacity = 0.28
            g.addChildNode(coverNode)

            // 5. 右侧 CNC 银色双侧键（仅微细机加工浅灰缝，无黑圈）+ 5 麦克孔 + 底部硅胶塞/挂绳孔
            addSideControls(to: g, aluminum: alum)

            g.scale = SCNVector3(0.79, 0.79, 0.79)
            return g
        }

        private func addSideControls(to g: SCNNode, aluminum: SCNMaterial) {
            let seamMat = SCNMaterial()
            seamMat.lightingModel = .physicallyBased
            seamMat.diffuse.contents = UIColor(red: 0.40, green: 0.43, blue: 0.48, alpha: 1)
            seamMat.metalness.contents = NSNumber(value: 0.45)
            seamMat.roughness.contents = NSNumber(value: 0.65)

            let holeMat = SCNMaterial()
            holeMat.lightingModel = .physicallyBased
            holeMat.diffuse.contents = UIColor(red: 0.06, green: 0.07, blue: 0.09, alpha: 1)
            holeMat.metalness.contents = NSNumber(value: 0.15)
            holeMat.roughness.contents = NSNumber(value: 0.88)

            let siliconeMat = SCNMaterial()
            siliconeMat.lightingModel = .physicallyBased
            siliconeMat.diffuse.contents = UIColor(red: 0.46, green: 0.48, blue: 0.52, alpha: 1)
            siliconeMat.metalness.contents = NSNumber(value: 0.05)
            siliconeMat.roughness.contents = NSNumber(value: 0.85)

            let zBtn: Float = 0.015
            // 右上长键（+42°）
            g.addChildNode(SCNNode(geometry: makeRimPillGeometry(alphaCenter: 0.74, angularHalf: 0.153, zCenter: zBtn, zHalf: 0.043, proud: 0.007, material: seamMat)))
            g.addChildNode(SCNNode(geometry: makeRimPillGeometry(alphaCenter: 0.74, angularHalf: 0.145, zCenter: zBtn, zHalf: 0.037, proud: 0.024, material: aluminum)))
            // 右下短键（-40°）
            g.addChildNode(SCNNode(geometry: makeRimPillGeometry(alphaCenter: -0.70, angularHalf: 0.086, zCenter: zBtn, zHalf: 0.040, proud: 0.007, material: seamMat)))
            g.addChildNode(SCNNode(geometry: makeRimPillGeometry(alphaCenter: -0.70, angularHalf: 0.078, zCenter: zBtn, zHalf: 0.034, proud: 0.022, material: aluminum)))

            // 右侧 5 孔扬声器/麦克开孔
            for k in -2...2 {
                let a = 0.02 + Float(k) * 0.082
                g.addChildNode(SCNNode(geometry: makeRimPillGeometry(alphaCenter: a, angularHalf: 0.018, zCenter: zBtn, zHalf: 0.018, proud: 0.005, material: holeMat)))
            }

            // 底部硅胶 USB-C 防尘塞 + 左下挂绳孔
            g.addChildNode(SCNNode(geometry: makeRimPillGeometry(alphaCenter: -Float.pi * 0.5, angularHalf: 0.22, zCenter: -0.05, zHalf: 0.052, proud: 0.008, material: siliconeMat)))
            g.addChildNode(SCNNode(geometry: makeRimPillGeometry(alphaCenter: -Float.pi * 0.5 - 0.36, angularHalf: 0.022, zCenter: -0.03, zHalf: 0.022, proud: 0.005, material: holeMat)))
        }

        func setSpinning(_ on: Bool, duration: TimeInterval) {
            guard let spinRoot else { return }
            if on {
                guard !spinning else { return }
                spinning = true
                spinRoot.removeAllActions()
                let spin = SCNAction.rotateBy(x: 0, y: CGFloat.pi * 2, z: 0, duration: duration)
                spin.timingMode = .easeInEaseOut
                spinRoot.runAction(spin) { [weak self] in
                    self?.spinning = false
                }
            } else if !spinning {
                let yaw = CGFloat(spinRoot.eulerAngles.y)
                let settle = SCNAction.rotateTo(x: 0, y: yaw, z: 0, duration: 0.45)
                settle.timingMode = .easeOut
                spinRoot.runAction(settle)
            }
        }

        // MARK: - Helpers

        private static func beadBlastNormal(size: Int = 256) -> UIImage? {
            var heights = [Float](repeating: 0, count: size * size)
            var seed: UInt64 = 0x9E37_79B9_7F4A_7C15
            for i in 0..<(size * size) {
                seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
                heights[i] = Float((seed >> 33) & 0xFF_FFFF) / Float(0xFF_FFFF)
            }
            var tmp = heights
            for _ in 0..<2 {
                for y in 0..<size {
                    for x in 0..<size {
                        var sum: Float = 0
                        for dy in -1...1 {
                            let yy = (y + dy + size) % size
                            for dx in -1...1 {
                                let xx = (x + dx + size) % size
                                sum += tmp[yy * size + xx]
                            }
                        }
                        heights[y * size + x] = sum / 9
                    }
                }
                tmp = heights
            }
            var pixels = [UInt8](repeating: 255, count: size * size * 4)
            let strength: Float = 2.6
            for y in 0..<size {
                for x in 0..<size {
                    let xm = (x - 1 + size) % size
                    let xp = (x + 1) % size
                    let ym = (y - 1 + size) % size
                    let yp = (y + 1) % size
                    let dx = (heights[y * size + xp] - heights[y * size + xm]) * strength
                    let dy = (heights[yp * size + x] - heights[ym * size + x]) * strength
                    let len = sqrt(dx * dx + dy * dy + 1)
                    let i = (y * size + x) * 4
                    pixels[i + 0] = UInt8(clamping: Int(((-dx / len) * 0.5 + 0.5) * 255))
                    pixels[i + 1] = UInt8(clamping: Int(((-dy / len) * 0.5 + 0.5) * 255))
                    pixels[i + 2] = UInt8(clamping: Int(((1 / len) * 0.5 + 0.5) * 255))
                    pixels[i + 3] = 255
                }
            }
            guard let provider = CGDataProvider(data: Data(pixels) as CFData),
                  let cgImage = CGImage(
                    width: size, height: size, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: size * 4,
                    space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                    provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent
                  ) else { return nil }
            return UIImage(cgImage: cgImage)
        }

        private static func studioEnvironment(isDark: Bool) -> UIImage {
            let width: CGFloat = 1024, height: CGFloat = 512
            let format = UIGraphicsImageRendererFormat.default()
            format.scale = 1
            format.opaque = true
            return UIGraphicsImageRenderer(size: CGSize(width: width, height: height), format: format).image { ctx in
                let cg = ctx.cgContext
                let space = CGColorSpaceCreateDeviceRGB()
                let background: [CGColor] = isDark
                    ? [
                        UIColor(red: 0.42, green: 0.46, blue: 0.52, alpha: 1).cgColor,
                        UIColor(red: 0.24, green: 0.27, blue: 0.32, alpha: 1).cgColor,
                        UIColor(red: 0.11, green: 0.13, blue: 0.16, alpha: 1).cgColor
                    ]
                    : [
                        UIColor(red: 0.66, green: 0.68, blue: 0.72, alpha: 1).cgColor,
                        UIColor(red: 0.48, green: 0.50, blue: 0.54, alpha: 1).cgColor,
                        UIColor(red: 0.28, green: 0.30, blue: 0.34, alpha: 1).cgColor
                    ]
                if let grad = CGGradient(colorsSpace: space, colors: background as CFArray, locations: [0, 0.5, 1]) {
                    cg.drawLinearGradient(grad, start: .zero, end: CGPoint(x: 0, y: height), options: [])
                }
                func softbox(_ center: CGPoint, rx: CGFloat, ry: CGFloat, alpha: CGFloat) {
                    let colors = [UIColor(white: 1, alpha: alpha).cgColor, UIColor(white: 1, alpha: 0).cgColor] as CFArray
                    guard let grad = CGGradient(colorsSpace: space, colors: colors, locations: [0, 1]) else { return }
                    cg.saveGState()
                    cg.translateBy(x: center.x, y: center.y)
                    cg.scaleBy(x: 1, y: ry / rx)
                    cg.drawRadialGradient(grad, startCenter: .zero, startRadius: 0, endCenter: .zero, endRadius: rx, options: [])
                    cg.restoreGState()
                }
                let boost: CGFloat = isDark ? 0.78 : 0.68
                softbox(CGPoint(x: width * 0.50, y: height * 0.14), rx: width * 0.46, ry: height * 0.18, alpha: 0.85 * boost)
                softbox(CGPoint(x: width * 0.05, y: height * 0.40), rx: width * 0.18, ry: height * 0.34, alpha: 0.48 * boost)
                softbox(CGPoint(x: width * 0.95, y: height * 0.36), rx: width * 0.16, ry: height * 0.32, alpha: 0.42 * boost)
                softbox(CGPoint(x: width * 0.50, y: height * 0.84), rx: width * 0.42, ry: height * 0.12, alpha: 0.18 * boost)
            }
        }

        /// 1024² 无具体路名 MotoNav 昼夜通透导航屏贴图（圆形安全区对齐，无变形）
        private static func navigationScreenTexture() -> UIImage {
            let side: CGFloat = 1024
            let format = UIGraphicsImageRendererFormat.default()
            format.scale = 1
            format.opaque = true
            return UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format).image { ctx in
                let cg = ctx.cgContext
                let space = CGColorSpaceCreateDeviceRGB()

                // 深蓝大气渐变底色（样式 16 昼夜通透）
                let skyColors = [
                    UIColor(red: 0.027, green: 0.110, blue: 0.212, alpha: 1).cgColor,
                    UIColor(red: 0.043, green: 0.208, blue: 0.388, alpha: 1).cgColor,
                    UIColor(red: 0.059, green: 0.157, blue: 0.278, alpha: 1).cgColor,
                    UIColor(red: 0.035, green: 0.082, blue: 0.149, alpha: 1).cgColor
                ] as CFArray
                if let g = CGGradient(colorsSpace: space, colors: skyColors, locations: [0, 0.38, 0.68, 1]) {
                    cg.drawLinearGradient(g, start: .zero, end: CGPoint(x: 0, y: side), options: [])
                }

                // 下半区 3D 透视路网 + 绿地 + 半透明建筑块
                cg.saveGState()
                cg.clip(to: CGRect(x: 0, y: 355, width: side, height: side - 355))
                UIColor(red: 0.15, green: 0.70, blue: 0.46, alpha: 0.28).setFill()
                UIBezierPath(ovalIn: CGRect(x: 80, y: 550, width: 300, height: 140)).fill()
                UIBezierPath(ovalIn: CGRect(x: 650, y: 515, width: 280, height: 130)).fill()

                cg.setLineCap(.round)
                cg.setStrokeColor(UIColor(red: 0.71, green: 0.86, blue: 1.0, alpha: 0.26).cgColor)
                cg.setLineWidth(10)
                for l in [(140, 460, 890, 460), (80, 585, 945, 585), (40, 735, 980, 735), (120, 880, 900, 880)] {
                    cg.move(to: CGPoint(x: l.0, y: l.1)); cg.addLine(to: CGPoint(x: l.2, y: l.3))
                }
                cg.strokePath()
                cg.setLineWidth(8)
                for l in [(370, 380, 160, 960), (650, 380, 860, 960), (260, 420, 40, 820), (760, 420, 980, 820)] {
                    cg.move(to: CGPoint(x: l.0, y: l.1)); cg.addLine(to: CGPoint(x: l.2, y: l.3))
                }
                cg.strokePath()

                UIColor(red: 0.45, green: 0.72, blue: 0.96, alpha: 0.24).setFill()
                UIColor(red: 0.75, green: 0.91, blue: 1.0, alpha: 0.36).setStroke()
                for rect in [CGRect(x: 245, y: 500, width: 130, height: 90),
                             CGRect(x: 650, y: 490, width: 145, height: 95),
                             CGRect(x: 170, y: 630, width: 155, height: 105),
                             CGRect(x: 690, y: 625, width: 160, height: 110)] {
                    let b = UIBezierPath(rect: rect); b.lineWidth = 3; b.fill(); b.stroke()
                }
                cg.restoreGState()

                // 居中蓝色发光导航线
                func routePath() -> UIBezierPath {
                    let p = UIBezierPath()
                    p.move(to: CGPoint(x: 512, y: 985))
                    p.addLine(to: CGPoint(x: 512, y: 470))
                    p.addQuadCurve(to: CGPoint(x: 468, y: 415), controlPoint: CGPoint(x: 512, y: 425))
                    p.addLine(to: CGPoint(x: 310, y: 392))
                    p.lineCapStyle = .round; p.lineJoinStyle = .round
                    return p
                }
                UIColor(red: 0.14, green: 0.51, blue: 1.0, alpha: 0.48).setStroke()
                let rp1 = routePath(); rp1.lineWidth = 42; rp1.stroke()
                UIColor(red: 0.22, green: 0.74, blue: 0.97, alpha: 1).setStroke()
                let rp2 = routePath(); rp2.lineWidth = 26; rp2.stroke()
                UIColor(red: 0.97, green: 0.98, blue: 0.99, alpha: 1).setStroke()
                let rp3 = routePath(); rp3.lineWidth = 9; rp3.stroke()

                // 居中车标箭头 (512, 650)
                UIColor(red: 0.055, green: 0.455, blue: 0.94, alpha: 0.35).setFill()
                UIBezierPath(ovalIn: CGRect(x: 456, y: 594, width: 112, height: 112)).fill()
                UIColor(red: 0.06, green: 0.14, blue: 0.25, alpha: 1).setFill()
                let puckCircle = UIBezierPath(ovalIn: CGRect(x: 474, y: 612, width: 76, height: 76))
                puckCircle.fill()
                UIColor(red: 0.38, green: 0.65, blue: 0.98, alpha: 1).setStroke()
                puckCircle.lineWidth = 5; puckCircle.stroke()
                UIColor.white.setFill()
                let tri = UIBezierPath()
                tri.move(to: CGPoint(x: 512, y: 624))
                tri.addLine(to: CGPoint(x: 534, y: 668))
                tri.addLine(to: CGPoint(x: 512, y: 659))
                tri.addLine(to: CGPoint(x: 490, y: 668))
                tri.close(); tri.fill()

                func drawText(_ text: String, x: CGFloat, y: CGFloat, size: CGFloat, weight: UIFont.Weight, color: UIColor, centered: Bool = true) {
                    let str = NSAttributedString(string: text, attributes: [
                        .font: UIFont.systemFont(ofSize: size, weight: weight),
                        .foregroundColor: color
                    ])
                    let b = str.boundingRect(with: CGSize(width: side, height: 220), options: [.usesLineFragmentOrigin], context: nil)
                    let dx = centered ? (x - b.width / 2) : x
                    str.draw(at: CGPoint(x: dx, y: y - size * 0.78))
                }

                // 顶部时间
                drawText("16:52", x: 512, y: 112, size: 34, weight: .semibold, color: UIColor(red: 0.89, green: 0.94, blue: 1.0, alpha: 0.85))

                // 顶部左转大箭头 + 200 m
                cg.setStrokeColor(UIColor.white.cgColor)
                cg.setLineWidth(22); cg.setLineCap(.round); cg.setLineJoin(.round)
                cg.move(to: CGPoint(x: 316, y: 315))
                cg.addLine(to: CGPoint(x: 316, y: 224))
                cg.addQuadCurve(to: CGPoint(x: 286, y: 194), control: CGPoint(x: 316, y: 194))
                cg.addLine(to: CGPoint(x: 222, y: 194))
                cg.strokePath()
                cg.move(to: CGPoint(x: 256, y: 160))
                cg.addLine(to: CGPoint(x: 214, y: 194))
                cg.addLine(to: CGPoint(x: 256, y: 228))
                cg.strokePath()

                drawText("200", x: 378, y: 296, size: 132, weight: .bold, color: .white, centered: false)
                drawText("m", x: 632, y: 294, size: 58, weight: .semibold, color: UIColor(red: 0.89, green: 0.94, blue: 1.0, alpha: 0.9), centered: false)

                // 左侧居中半透明车速圆 (178, 540, r76)
                let spdRect = CGRect(x: 102, y: 464, width: 152, height: 152)
                UIColor(red: 0.047, green: 0.125, blue: 0.227, alpha: 0.84).setFill()
                let spdOval = UIBezierPath(ovalIn: spdRect); spdOval.fill()
                UIColor(red: 0.49, green: 0.83, blue: 0.99, alpha: 0.65).setStroke()
                spdOval.lineWidth = 5; spdOval.stroke()
                drawText("48", x: 178, y: 546, size: 58, weight: .bold, color: .white)
                drawText("km/h", x: 178, y: 584, size: 26, weight: .medium, color: UIColor(red: 0.73, green: 0.90, blue: 0.99, alpha: 0.85))

                // 底部通用 ETA 胶囊（无具体路名）
                let pillRect = CGRect(x: 306, y: 804, width: 412, height: 68)
                let pill = UIBezierPath(roundedRect: pillRect, cornerRadius: 34)
                UIColor(red: 0.035, green: 0.094, blue: 0.173, alpha: 0.88).setFill()
                pill.fill()
                UIColor(red: 0.49, green: 0.83, blue: 0.99, alpha: 0.35).setStroke()
                pill.lineWidth = 3; pill.stroke()
                drawText("12分 · 3.0km", x: 512, y: 850, size: 35, weight: .semibold, color: UIColor(red: 0.89, green: 0.95, blue: 1.0, alpha: 1))
            }
        }
    }
}
