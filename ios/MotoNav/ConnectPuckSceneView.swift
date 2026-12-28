import SwiftUI
import SceneKit

/// 连接圆盘：微雪 1.75 寸 C 型一体式 CNC 阳极氧化哑光铝合金鹅卵石外壳 + 2.5D 微弧暗夜高对比屏 + 黑夜模式同步棚拍光。
///
/// 0.16.2.250 视觉修复与升级：
/// - 修复 2.5D 正面圆盘三角面绕序反向导致的 SceneKit 背面剔除（彻底解决 249 正面屏幕空白）；
/// - 机身拆分为「无缝侧面弧环」+「平面 XY 投影 UV 背盖」，彻底消除极坐标收拢导致的背面放射状条纹；
/// - 喷砂法线强度由 0.58 精调至细腻阳极氧化 0.14 + 中性银铝棚拍暗带对比光，还原微雪实物丝光银壳；
/// - 正面采用「暗夜高对比屏」（复用 ConnectPuckScreen / 同首页圆屏 Hero 卡片风格：深空暗图 + 发光蓝线 + 200 m + 白底速度圆，无具体路名）；
/// - 初始视角左偏 -0.34 rad，右侧双 CNC 实体键（微细浅灰机加工缝）与 5 颗声学沉孔自然朝向用户。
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
            cam.position = SCNVector3(0.08, 0.22, 4.15)
            cam.look(at: SCNVector3(0, -0.02, 0))
            scene.rootNode.addChildNode(cam)

            let ambient = SCNNode()
            ambient.light = SCNLight()
            ambient.light?.type = .ambient
            ambient.light?.intensity = 85
            ambient.light?.color = UIColor(red: 0.80, green: 0.81, blue: 0.83, alpha: 1)
            scene.rootNode.addChildNode(ambient)

            let key = SCNNode()
            key.light = SCNLight()
            key.light?.type = .directional
            key.light?.intensity = 460
            key.light?.castsShadow = false
            key.light?.color = UIColor(red: 0.98, green: 0.98, blue: 0.99, alpha: 1)
            key.eulerAngles = SCNVector3(-0.88, -0.52, 0)
            scene.rootNode.addChildNode(key)

            let fill = SCNNode()
            fill.light = SCNLight()
            fill.light?.type = .directional
            fill.light?.intensity = 180
            fill.light?.color = UIColor(red: 0.80, green: 0.82, blue: 0.85, alpha: 1)
            fill.eulerAngles = SCNVector3(-0.20, 1.08, 0)
            scene.rootNode.addChildNode(fill)

            let rim = SCNNode()
            rim.light = SCNLight()
            rim.light?.type = .directional
            rim.light?.intensity = 240
            rim.light?.color = UIColor(red: 0.88, green: 0.90, blue: 0.94, alpha: 1)
            rim.eulerAngles = SCNVector3(-0.28, 2.65, 0)
            scene.rootNode.addChildNode(rim)

            let spinRoot = SCNNode()
            spinRoot.position = SCNVector3(0, 0.02, 0)
            scene.rootNode.addChildNode(spinRoot)
            self.spinRoot = spinRoot

            let puck = makePuck()
            // 右侧 CNC 双键与 5 沉孔朝向镜头 3/4 正面（与首页 Hero 圆盘一致）
            puck.eulerAngles = SCNVector3(-0.18, -0.34, 0)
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
            scene.lightingEnvironment.intensity = isDark ? 1.12 : 1.18
        }

        /// 细腻阳极氧化喷砂原色铝（中性银灰 + 极细各向同性颗粒，无粗糙条纹）
        private func beadBlastedAluminum(uvScale: Float) -> SCNMaterial {
            let alum = SCNMaterial()
            alum.lightingModel = .physicallyBased
            alum.diffuse.contents = UIColor(red: 0.78, green: 0.795, blue: 0.815, alpha: 1)
            alum.metalness.contents = NSNumber(value: 0.78)
            alum.roughness.contents = NSNumber(value: 0.42)
            alum.fresnelExponent = 2.0
            if let grain = Self.beadBlastNormal() {
                alum.normal.contents = grain
                alum.normal.intensity = 0.14
                alum.normal.wrapS = .repeat
                alum.normal.wrapT = .repeat
                alum.normal.contentsTransform = SCNMatrix4MakeScale(uvScale, uvScale, 1)
            }
            return alum
        }

        private static func pebbleRadiusAtZ(_ z: Float) -> Float {
            if z >= 0.03 {
                let t = min(1.0, (z - 0.03) / 0.165)
                return 0.90 + 0.10 * sqrtf(max(0, 1 - t * t))
            } else {
                let t = min(1.0, (0.03 - z) / 0.235)
                return 0.72 + 0.28 * powf(max(0, 1 - t * t), 0.62)
            }
        }

        /// 无缝侧面鹅卵石弧环（止于背面肩部 r=0.72，不向圆心塌缩，杜绝极点放射纹）
        private func makeAluminumRimGeometry(material: SCNMaterial) -> SCNGeometry {
            var profile: [(Float, Float)] = []
            profile.append((0.892, 0.195))
            for i in 0...14 {
                let t = Float(i) / 14.0
                let ang = Float.pi * 0.5 * (1.0 - t)
                let r = 0.90 + 0.10 * cosf(ang)
                let z = 0.03 + 0.165 * sinf(ang)
                profile.append((r, z))
            }
            for i in 1...24 {
                let t = Float(i) / 24.0
                let z = 0.03 - t * 0.235
                let r = 0.72 + 0.28 * powf(max(0, 1 - t * t), 0.62)
                profile.append((r, z))
            }

            let segs = 120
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
                    uvs.append(CGPoint(x: u * 3.0, y: v))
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

        /// 平滑微弧背盖：采用平面 XY 投影 UV，彻底消除极点拉伸放射纹
        private func makeBackCapGeometry(material: SCNMaterial) -> SCNGeometry {
            let radius: Float = 0.725
            let zEdge: Float = -0.205
            let domeDepth: Float = 0.014
            let rings = 14
            let segs = 120
            var verts: [SCNVector3] = []
            var norms: [SCNVector3] = []
            var uvs: [CGPoint] = []
            verts.reserveCapacity((rings + 1) * (segs + 1))
            norms.reserveCapacity((rings + 1) * (segs + 1))
            uvs.reserveCapacity((rings + 1) * (segs + 1))

            for j in 0...rings {
                let t = Float(j) / Float(rings)
                let r = t * radius
                let z = zEdge - domeDepth * (1.0 - t * t)
                let slope = 2.0 * domeDepth * t / radius
                let nl = hypotf(slope, 1.0)
                let nr = slope / nl
                let nz = -1.0 / nl
                for i in 0...segs {
                    let a = Float(i) / Float(segs) * Float.pi * 2.0
                    let ca = cosf(a), sa = sinf(a)
                    let x = r * ca
                    let y = r * sa
                    verts.append(SCNVector3(x, y, z))
                    norms.append(SCNVector3(nr * ca, nr * sa, nz))
                    uvs.append(CGPoint(x: CGFloat(0.5 + x * 0.65), y: CGFloat(0.5 + y * 0.65)))
                }
            }

            let stride = segs + 1
            var indices: [UInt32] = []
            indices.reserveCapacity(rings * segs * 6)
            for j in 0..<rings {
                for i in 0..<segs {
                    let k0 = UInt32(j * stride + i)
                    let k1 = k0 + 1
                    let k2 = k0 + UInt32(stride)
                    let k3 = k2 + 1
                    // 背面朝 -Z：从 -Z 观察 CCW 绕序为 [k0, k1, k2, k1, k3, k2]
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

        /// 正面 2.5D 微弧圆形玻璃/屏幕网格（修正 CCW 正面绕序朝 +Z，杜绝背面剔除导致屏幕空白）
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
            indices.reserveCapacity(rings * segs * 6)
            for j in 0..<rings {
                for i in 0..<segs {
                    let k0 = UInt32(j * stride + i)
                    let k1 = k0 + 1
                    let k2 = k0 + UInt32(stride)
                    let k3 = k2 + 1
                    // 正面朝 +Z：(k2 - k0) × (k1 - k0) = +Z
                    indices.append(contentsOf: [k0, k2, k1, k2, k3, k1])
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
                    let d = powf(abs(u), 3.4) + powf(abs(v), 3.4)
                    let h = d >= 1.0 ? 0.0 : sqrtf(max(0.0, 1.0 - d)) * proud
                    let a = alphaCenter + u * angularHalf
                    let z = zCenter + v * zHalf
                    let r = Self.pebbleRadiusAtZ(z) + h
                    let ca = cosf(a), sa = sinf(a)
                    verts.append(SCNVector3(r * ca, r * sa, z))
                    norms.append(SCNVector3(ca, sa, v * 0.20))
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
            let rimAlum = beadBlastedAluminum(uvScale: 4.5)
            let capAlum = beadBlastedAluminum(uvScale: 3.5)

            // 1. 一体式 CNC 铝合金鹅卵石侧壁 + 平面 UV 无纹光滑微弧背盖
            g.addChildNode(SCNNode(geometry: makeAluminumRimGeometry(material: rimAlum)))
            g.addChildNode(SCNNode(geometry: makeBackCapGeometry(material: capAlum)))

            // 2. 2.5D 高光黑玻璃边框
            let bezelMat = SCNMaterial()
            bezelMat.lightingModel = .physicallyBased
            bezelMat.diffuse.contents = UIColor(red: 0.025, green: 0.028, blue: 0.035, alpha: 1)
            bezelMat.metalness.contents = NSNumber(value: 0.06)
            bezelMat.roughness.contents = NSNumber(value: 0.14)
            g.addChildNode(SCNNode(geometry: makeDomedDiscGeometry(
                radius: 0.916, zBase: 0.191, domeHeight: 0.020, rings: 14, segs: 96, material: bezelMat
            )))

            // 3. 2.5D 微弧 AMOLED 暗夜高对比屏（复用 ConnectPuckScreen，与圆屏首页卡片 1:1 统一）
            let face = SCNMaterial()
            face.lightingModel = .constant
            let hud = UIImage(named: "ConnectPuckScreen") ?? Self.darkHeroScreenTexture()
            face.diffuse.contents = hud
            face.emission.contents = hud
            face.emission.intensity = 0.22
            g.addChildNode(SCNNode(geometry: makeDomedDiscGeometry(
                radius: 0.858, zBase: 0.197, domeHeight: 0.024, rings: 18, segs: 96, material: face
            )))

            // 4. 柔和低眩光 2.5D 玻璃反射层
            let coverMat = SCNMaterial()
            coverMat.lightingModel = .physicallyBased
            coverMat.diffuse.contents = UIColor(white: 1.0, alpha: 0.02)
            coverMat.metalness.contents = NSNumber(value: 0.04)
            coverMat.roughness.contents = NSNumber(value: 0.12)
            coverMat.transparency = 0.88
            coverMat.transparencyMode = .aOne
            coverMat.blendMode = .alpha
            coverMat.writesToDepthBuffer = false
            let coverNode = SCNNode(geometry: makeDomedDiscGeometry(
                radius: 0.861, zBase: 0.199, domeHeight: 0.024, rings: 14, segs: 72, material: coverMat
            ))
            coverNode.opacity = 0.24
            g.addChildNode(coverNode)

            // 5. 右侧 CNC 银色双侧键（仅微细机加工浅灰缝，无黑圈）+ 5 麦克沉孔 + 底部硅胶塞/挂绳孔
            addSideControls(to: g, aluminum: capAlum)

            g.scale = SCNVector3(0.80, 0.80, 0.80)
            return g
        }

        private func addSideControls(to g: SCNNode, aluminum: SCNMaterial) {
            let seamMat = SCNMaterial()
            seamMat.lightingModel = .physicallyBased
            seamMat.diffuse.contents = UIColor(red: 0.36, green: 0.38, blue: 0.41, alpha: 1)
            seamMat.metalness.contents = NSNumber(value: 0.52)
            seamMat.roughness.contents = NSNumber(value: 0.58)

            let holeMat = SCNMaterial()
            holeMat.lightingModel = .physicallyBased
            holeMat.diffuse.contents = UIColor(red: 0.05, green: 0.055, blue: 0.065, alpha: 1)
            holeMat.metalness.contents = NSNumber(value: 0.10)
            holeMat.roughness.contents = NSNumber(value: 0.88)

            let siliconeMat = SCNMaterial()
            siliconeMat.lightingModel = .physicallyBased
            siliconeMat.diffuse.contents = UIColor(red: 0.46, green: 0.48, blue: 0.51, alpha: 1)
            siliconeMat.metalness.contents = NSNumber(value: 0.04)
            siliconeMat.roughness.contents = NSNumber(value: 0.84)

            let zBtn: Float = 0.005
            // 右上长键（+41°）
            g.addChildNode(SCNNode(geometry: makeRimPillGeometry(alphaCenter: 0.72, angularHalf: 0.150, zCenter: zBtn, zHalf: 0.040, proud: 0.006, material: seamMat)))
            g.addChildNode(SCNNode(geometry: makeRimPillGeometry(alphaCenter: 0.72, angularHalf: 0.143, zCenter: zBtn, zHalf: 0.035, proud: 0.022, material: aluminum)))
            // 右下短键（-40°）
            g.addChildNode(SCNNode(geometry: makeRimPillGeometry(alphaCenter: -0.70, angularHalf: 0.084, zCenter: zBtn, zHalf: 0.038, proud: 0.006, material: seamMat)))
            g.addChildNode(SCNNode(geometry: makeRimPillGeometry(alphaCenter: -0.70, angularHalf: 0.077, zCenter: zBtn, zHalf: 0.033, proud: 0.020, material: aluminum)))

            // 右侧 5 孔扬声器/麦克开孔
            for k in -2...2 {
                let a = 0.01 + Float(k) * 0.080
                g.addChildNode(SCNNode(geometry: makeRimPillGeometry(alphaCenter: a, angularHalf: 0.016, zCenter: zBtn, zHalf: 0.016, proud: 0.004, material: holeMat)))
            }

            // 底部硅胶 USB-C 防尘塞 + 左下挂绳孔
            g.addChildNode(SCNNode(geometry: makeRimPillGeometry(alphaCenter: -Float.pi * 0.5, angularHalf: 0.21, zCenter: -0.055, zHalf: 0.048, proud: 0.007, material: siliconeMat)))
            g.addChildNode(SCNNode(geometry: makeRimPillGeometry(alphaCenter: -Float.pi * 0.5 - 0.36, angularHalf: 0.020, zCenter: -0.035, zHalf: 0.020, proud: 0.004, material: holeMat)))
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
            let strength: Float = 1.6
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

        /// 中性金属棚拍环境：顶棚柔光 + 赤道深灰暗带（塑造阳极氧化铝的真实金属反差）+ 底部柔和补光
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
                        UIColor(red: 0.72, green: 0.75, blue: 0.80, alpha: 1).cgColor,
                        UIColor(red: 0.44, green: 0.46, blue: 0.50, alpha: 1).cgColor,
                        UIColor(red: 0.14, green: 0.15, blue: 0.18, alpha: 1).cgColor,
                        UIColor(red: 0.28, green: 0.30, blue: 0.34, alpha: 1).cgColor,
                        UIColor(red: 0.18, green: 0.19, blue: 0.22, alpha: 1).cgColor
                    ]
                    : [
                        UIColor(red: 0.92, green: 0.93, blue: 0.95, alpha: 1).cgColor,
                        UIColor(red: 0.64, green: 0.66, blue: 0.69, alpha: 1).cgColor,
                        UIColor(red: 0.22, green: 0.24, blue: 0.27, alpha: 1).cgColor,
                        UIColor(red: 0.54, green: 0.56, blue: 0.59, alpha: 1).cgColor,
                        UIColor(red: 0.34, green: 0.36, blue: 0.39, alpha: 1).cgColor
                    ]
                if let grad = CGGradient(colorsSpace: space, colors: background as CFArray, locations: [0, 0.32, 0.52, 0.76, 1]) {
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
                let boost: CGFloat = isDark ? 0.72 : 0.82
                softbox(CGPoint(x: width * 0.34, y: height * 0.16), rx: width * 0.38, ry: height * 0.16, alpha: 0.85 * boost)
                softbox(CGPoint(x: width * 0.82, y: height * 0.34), rx: width * 0.22, ry: height * 0.28, alpha: 0.44 * boost)
                softbox(CGPoint(x: width * 0.50, y: height * 0.84), rx: width * 0.40, ry: height * 0.12, alpha: 0.22 * boost)
            }
        }

        /// 兜底：暗夜高对比屏贴图（若未加载到 ConnectPuckScreen 资源时绘制同款高对比 HUD）
        private static func darkHeroScreenTexture() -> UIImage {
            let side: CGFloat = 1024
            let format = UIGraphicsImageRendererFormat.default()
            format.scale = 1
            format.opaque = true
            return UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format).image { ctx in
                let cg = ctx.cgContext
                UIColor(red: 0.067, green: 0.090, blue: 0.133, alpha: 1).setFill()
                cg.fill(CGRect(x: 0, y: 0, width: side, height: side))

                cg.setStrokeColor(UIColor(red: 0.51, green: 0.61, blue: 0.75, alpha: 0.12).cgColor)
                cg.setLineWidth(4)
                for x in stride(from: CGFloat(56), to: side, by: 96) {
                    cg.move(to: CGPoint(x: x, y: 0)); cg.addLine(to: CGPoint(x: x + 28, y: side))
                }
                for y in stride(from: CGFloat(72), to: side, by: 104) {
                    cg.move(to: CGPoint(x: 0, y: y)); cg.addLine(to: CGPoint(x: side, y: y - 36))
                }
                cg.strokePath()

                func routePath() -> UIBezierPath {
                    let p = UIBezierPath()
                    p.move(to: CGPoint(x: 820, y: 976))
                    p.addLine(to: CGPoint(x: 544, y: 544))
                    p.addQuadCurve(to: CGPoint(x: 464, y: 472), controlPoint: CGPoint(x: 512, y: 500))
                    p.addLine(to: CGPoint(x: 84, y: 232))
                    p.lineCapStyle = .round; p.lineJoinStyle = .round
                    return p
                }
                UIColor(red: 0.08, green: 0.51, blue: 1.0, alpha: 0.42).setStroke()
                let rp1 = routePath(); rp1.lineWidth = 44; rp1.stroke()
                UIColor(red: 0.22, green: 0.74, blue: 0.97, alpha: 1).setStroke()
                let rp2 = routePath(); rp2.lineWidth = 24; rp2.stroke()
                UIColor(red: 0.88, green: 0.95, blue: 1.0, alpha: 1).setStroke()
                let rp3 = routePath(); rp3.lineWidth = 8; rp3.stroke()

                func drawCentered(_ text: String, y: CGFloat, size: CGFloat, weight: UIFont.Weight, color: UIColor) {
                    let str = NSAttributedString(string: text, attributes: [
                        .font: UIFont.systemFont(ofSize: size, weight: weight),
                        .foregroundColor: color
                    ])
                    let b = str.boundingRect(with: CGSize(width: side, height: 220), options: [.usesLineFragmentOrigin], context: nil)
                    str.draw(at: CGPoint(x: (side - b.width) / 2, y: y - size * 0.78))
                }

                // 顶部左转圆徽
                let badge = UIBezierPath(ovalIn: CGRect(x: 428, y: 96, width: 168, height: 168))
                UIColor(red: 0.09, green: 0.13, blue: 0.19, alpha: 0.9).setFill(); badge.fill()
                UIColor(red: 0.71, green: 0.80, blue: 0.92, alpha: 0.35).setStroke(); badge.lineWidth = 4; badge.stroke()
                cg.setStrokeColor(UIColor.white.cgColor); cg.setLineWidth(14); cg.setLineCap(.round); cg.setLineJoin(.round)
                cg.move(to: CGPoint(x: 536, y: 216)); cg.addLine(to: CGPoint(x: 536, y: 172))
                cg.addQuadCurve(to: CGPoint(x: 520, y: 156), controlPoint: CGPoint(x: 536, y: 156))
                cg.addLine(to: CGPoint(x: 480, y: 156)); cg.strokePath()
                cg.move(to: CGPoint(x: 500, y: 134)); cg.addLine(to: CGPoint(x: 474, y: 156)); cg.addLine(to: CGPoint(x: 500, y: 178)); cg.strokePath()

                drawCentered("200 m", y: 396, size: 124, weight: .bold, color: .white)
                drawCentered("即将左转", y: 456, size: 44, weight: .medium, color: UIColor(red: 0.75, green: 0.82, blue: 0.90, alpha: 0.82))

                // 底部纯白速度圆
                UIColor.white.setFill()
                UIBezierPath(ovalIn: CGRect(x: 380, y: 664, width: 264, height: 264)).fill()
                drawCentered("28", y: 810, size: 108, weight: .bold, color: UIColor(red: 0.09, green: 0.11, blue: 0.14, alpha: 1))
                drawCentered("km/h", y: 868, size: 40, weight: .medium, color: UIColor(red: 0.39, green: 0.45, blue: 0.55, alpha: 1))
            }
        }
    }
}
