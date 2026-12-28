import SwiftUI
import SceneKit

/// 连接圆盘：微雪 1.75 寸 C 型一体式 CNC 阳极氧化铝合金鹅卵石外壳 + 2.5D 微弧暗夜高对比屏 + Pro 抗锯齿与质感强化。
///
/// 0.16.2.250 Pro 强化版（融合 4 项抗锯齿 + 4 项阳极氧化质感升级）：
/// - 抗锯齿 4 项：
///   1) 4× MSAA + 外层 ~1.7× 超采样（SSAA）+ 显式锁定原生 `contentScaleFactor`，压制透明底外轮廓 1px 阶梯；
///   2) 所有法线 / 粗糙度 / 屏幕贴图统一开启 `mipFilter = .linear` + `maxAnisotropy = 8`，旋转无闪点无锯齿；
///   3) 黑玻璃边框与屏幕合二为一为单张 2048² 羽化抗锯齿贴图 + 单片 2.5D 弧面网格，彻底消除屏框交界深度毛边；
///   4) 几何加密：机身 180 分段（每 2° 一段）、侧键与开孔 32×16 分段，轮廓圆润无折角。
/// - CNC 阳极氧化质感 4 项：
///   1) 三段式中性棚拍高反差环境光（顶棚柔光 → 赤道深炭灰暗反射带 → 底部柔反光）+ 随黑夜模式自动同步；
///   2) 背盖平面 XY 投影 UV（彻底消除极点放射纹）+ 缓存 512² 细腻喷砂法线（intensity 0.14）与同源微粗糙度双贴图（0.38~0.45）；
///   3) SceneKit 原生 PBR `clearCoat`（0.22 / 粗糙度 0.32）模拟阳极氧化微米透明膜层丝绒光泽；
///   4) 压实侧键倒角细缝 / 5 声学沉孔 / 底部硅胶塞阴影贴合感 + 柔和 2.5D 玻璃菲涅尔掠射反光。
struct ConnectPuckSceneView: UIViewRepresentable {
    var spinning: Bool
    var spinSeconds: TimeInterval
    var isDark: Bool = false

    func makeUIView(context: Context) -> SCNView {
        let view = SCNView()
        view.backgroundColor = .clear
        view.contentScaleFactor = UIScreen.main.scale
        view.antialiasingMode = .multisampling4X
        view.autoenablesDefaultLighting = false
        view.allowsCameraControl = false
        view.isPlaying = true
        view.scene = context.coordinator.buildScene(isDark: isDark)
        context.coordinator.scnView = view
        return view
    }

    func updateUIView(_ uiView: SCNView, context: Context) {
        uiView.contentScaleFactor = UIScreen.main.scale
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

        // 静态缓存：512² 喷砂法线 + 同源微粗糙度双贴图 + 2048² 屏框合一贴图，零重复生成开销
        private static let cachedBeadMaps: (normal: UIImage?, roughness: UIImage?) = makeBeadBlastMaps(size: 512)
        private static let cachedUnifiedFace: UIImage = makeUnifiedFaceTexture()
        private static let cachedEnvLight: UIImage = studioEnvironment(isDark: false)
        private static let cachedEnvDark: UIImage = studioEnvironment(isDark: true)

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
            cam.camera?.bloomIntensity = 0.035
            cam.camera?.bloomThreshold = 0.96
            cam.position = SCNVector3(0.08, 0.22, 4.15)
            cam.look(at: SCNVector3(0, -0.02, 0))
            scene.rootNode.addChildNode(cam)

            let ambient = SCNNode()
            ambient.light = SCNLight()
            ambient.light?.type = .ambient
            ambient.light?.intensity = 82
            ambient.light?.color = UIColor(red: 0.80, green: 0.81, blue: 0.83, alpha: 1)
            scene.rootNode.addChildNode(ambient)

            let key = SCNNode()
            key.light = SCNLight()
            key.light?.type = .directional
            key.light?.intensity = 470
            key.light?.castsShadow = false
            key.light?.color = UIColor(red: 0.98, green: 0.985, blue: 0.995, alpha: 1)
            key.eulerAngles = SCNVector3(-0.88, -0.52, 0)
            scene.rootNode.addChildNode(key)

            let fill = SCNNode()
            fill.light = SCNLight()
            fill.light?.type = .directional
            fill.light?.intensity = 175
            fill.light?.color = UIColor(red: 0.80, green: 0.82, blue: 0.85, alpha: 1)
            fill.eulerAngles = SCNVector3(-0.20, 1.08, 0)
            scene.rootNode.addChildNode(fill)

            let rim = SCNNode()
            rim.light = SCNLight()
            rim.light?.type = .directional
            rim.light?.intensity = 250
            rim.light?.color = UIColor(red: 0.89, green: 0.91, blue: 0.95, alpha: 1)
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
            scene.lightingEnvironment.contents = isDark ? Self.cachedEnvDark : Self.cachedEnvLight
            scene.lightingEnvironment.intensity = isDark ? 1.12 : 1.18
        }

        private static func configureFiltering(_ prop: SCNMaterialProperty, repeatUV: Bool, uvScale: Float = 1.0) {
            prop.minificationFilter = .linear
            prop.magnificationFilter = .linear
            prop.mipFilter = .linear
            prop.maxAnisotropy = 8
            if repeatUV {
                prop.wrapS = .repeat
                prop.wrapT = .repeat
                if uvScale != 1.0 {
                    prop.contentsTransform = SCNMatrix4MakeScale(uvScale, uvScale, 1)
                }
            } else {
                prop.wrapS = .clamp
                prop.wrapT = .clamp
            }
        }

        /// Pro 细腻阳极氧化喷砂原色铝（512² 法线 + 同源微粗糙度双贴图 + clearCoat 氧化膜 + 8× 各向异性 Mipmap）
        private func beadBlastedAluminum(uvScale: Float) -> SCNMaterial {
            let alum = SCNMaterial()
            alum.lightingModel = .physicallyBased
            alum.diffuse.contents = UIColor(red: 0.785, green: 0.80, blue: 0.82, alpha: 1)
            alum.metalness.contents = NSNumber(value: 0.80)
            alum.fresnelExponent = 2.0

            // 阳极氧化微米透明膜层：低强度 + 磨砂粗糙度，弧面边缘呈现丝绒金属光泽
            alum.clearCoat.contents = NSNumber(value: 0.22)
            alum.clearCoatRoughness.contents = NSNumber(value: 0.32)

            if let normalImg = Self.cachedBeadMaps.normal {
                alum.normal.contents = normalImg
                alum.normal.intensity = 0.14
                Self.configureFiltering(alum.normal, repeatUV: true, uvScale: uvScale)
            }
            if let roughImg = Self.cachedBeadMaps.roughness {
                alum.roughness.contents = roughImg
                Self.configureFiltering(alum.roughness, repeatUV: true, uvScale: uvScale)
            } else {
                alum.roughness.contents = NSNumber(value: 0.42)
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

        /// 无缝侧面鹅卵石弧环（180 分段每 2° 一段，止于背面肩部 r=0.72，不向圆心塌缩）
        private func makeAluminumRimGeometry(material: SCNMaterial) -> SCNGeometry {
            var profile: [(Float, Float)] = []
            profile.append((0.892, 0.195))
            for i in 0...16 {
                let t = Float(i) / 16.0
                let ang = Float.pi * 0.5 * (1.0 - t)
                let r = 0.90 + 0.10 * cosf(ang)
                let z = 0.03 + 0.165 * sinf(ang)
                profile.append((r, z))
            }
            for i in 1...28 {
                let t = Float(i) / 28.0
                let z = 0.03 - t * 0.235
                let r = 0.72 + 0.28 * powf(max(0, 1 - t * t), 0.62)
                profile.append((r, z))
            }

            let segs = 180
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

        /// 平滑微弧背盖（180 分段 + 平面 XY 投影 UV，彻底消除极点拉伸放射纹）
        private func makeBackCapGeometry(material: SCNMaterial) -> SCNGeometry {
            let radius: Float = 0.725
            let zEdge: Float = -0.205
            let domeDepth: Float = 0.014
            let rings = 16
            let segs = 180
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

        /// 正面 2.5D 微弧圆盘（180 分段 + 正确 CCW 正面绕序朝 +Z，彻底杜绝背面剔除空白）
        private func makeDomedDiscGeometry(radius: Float, zBase: Float, domeHeight: Float,
                                           rings: Int, segs: Int, material: SCNMaterial) -> SCNGeometry {
            var verts: [SCNVector3] = []
            var norms: [SCNVector3] = []
            var uvs: [CGPoint] = []
            verts.reserveCapacity((rings + 1) * (segs + 1))
            norms.reserveCapacity((rings + 1) * (segs + 1))
            uvs.reserveCapacity((rings + 1) * (segs + 1))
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

        /// 贴合鹅卵石曲面侧壁的高精度弧形胶囊（32×16 分段，边缘顺滑无折线）
        private func makeRimPillGeometry(alphaCenter: Float, angularHalf: Float, zCenter: Float,
                                         zHalf: Float, proud: Float, material: SCNMaterial) -> SCNGeometry {
            let uSegs = 32, vSegs = 16
            var verts: [SCNVector3] = []
            var norms: [SCNVector3] = []
            var uvs: [CGPoint] = []
            verts.reserveCapacity((vSegs + 1) * (uSegs + 1))
            norms.reserveCapacity((vSegs + 1) * (uSegs + 1))
            uvs.reserveCapacity((vSegs + 1) * (uSegs + 1))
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
            indices.reserveCapacity(vSegs * uSegs * 6)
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
            let rimAlum = beadBlastedAluminum(uvScale: 3.6)
            let capAlum = beadBlastedAluminum(uvScale: 2.8)

            // 1. 一体式 CNC 铝合金鹅卵石侧壁（180 分段）+ 平面 XY UV 无放射纹微弧背盖（180 分段）
            g.addChildNode(SCNNode(geometry: makeAluminumRimGeometry(material: rimAlum)))
            g.addChildNode(SCNNode(geometry: makeBackCapGeometry(material: capAlum)))

            // 2. 屏框合一单片 2.5D 微弧圆盘（2048² 羽化抗锯齿贴图 + 8× 各向异性 Mipmap，彻底消除屏框交界毛边）
            let face = SCNMaterial()
            face.lightingModel = .constant
            let unifiedTex = Self.cachedUnifiedFace
            face.diffuse.contents = unifiedTex
            Self.configureFiltering(face.diffuse, repeatUV: false)
            face.emission.contents = unifiedTex
            face.emission.intensity = 0.16
            Self.configureFiltering(face.emission, repeatUV: false)
            g.addChildNode(SCNNode(geometry: makeDomedDiscGeometry(
                radius: 0.916, zBase: 0.191, domeHeight: 0.025, rings: 22, segs: 180, material: face
            )))

            // 3. 2.5D 玻璃表层柔和掠射菲涅尔反光罩（覆盖完整 0.916 半径，无双盘台阶毛边）
            let coverMat = SCNMaterial()
            coverMat.lightingModel = .physicallyBased
            coverMat.diffuse.contents = UIColor(white: 1.0, alpha: 0.015)
            coverMat.metalness.contents = NSNumber(value: 0.04)
            coverMat.roughness.contents = NSNumber(value: 0.08)
            coverMat.clearCoat.contents = NSNumber(value: 0.65)
            coverMat.clearCoatRoughness.contents = NSNumber(value: 0.06)
            coverMat.fresnelExponent = 3.5
            coverMat.transparency = 0.88
            coverMat.transparencyMode = .aOne
            coverMat.blendMode = .alpha
            coverMat.writesToDepthBuffer = false
            let coverNode = SCNNode(geometry: makeDomedDiscGeometry(
                radius: 0.916, zBase: 0.193, domeHeight: 0.025, rings: 18, segs: 144, material: coverMat
            ))
            coverNode.opacity = 0.22
            g.addChildNode(coverNode)

            // 4. 右侧 CNC 银色双侧键（微阴影倒角缝，无粗黑圈）+ 5 麦克沉孔 + 底部硅胶塞/挂绳孔
            addSideControls(to: g, aluminum: capAlum)

            g.scale = SCNVector3(0.80, 0.80, 0.80)
            return g
        }

        private func addSideControls(to g: SCNNode, aluminum: SCNMaterial) {
            // 加深微阴影倒角缝，增强 CNC 贴合立体感但绝不成粗黑圈
            let seamMat = SCNMaterial()
            seamMat.lightingModel = .physicallyBased
            seamMat.diffuse.contents = UIColor(red: 0.22, green: 0.235, blue: 0.26, alpha: 1)
            seamMat.metalness.contents = NSNumber(value: 0.45)
            seamMat.roughness.contents = NSNumber(value: 0.64)

            let holeMat = SCNMaterial()
            holeMat.lightingModel = .physicallyBased
            holeMat.diffuse.contents = UIColor(red: 0.032, green: 0.036, blue: 0.044, alpha: 1)
            holeMat.metalness.contents = NSNumber(value: 0.08)
            holeMat.roughness.contents = NSNumber(value: 0.92)

            let siliconeMat = SCNMaterial()
            siliconeMat.lightingModel = .physicallyBased
            siliconeMat.diffuse.contents = UIColor(red: 0.44, green: 0.46, blue: 0.49, alpha: 1)
            siliconeMat.metalness.contents = NSNumber(value: 0.04)
            siliconeMat.roughness.contents = NSNumber(value: 0.86)

            let zBtn: Float = 0.005
            // 右上长键（+41°）
            g.addChildNode(SCNNode(geometry: makeRimPillGeometry(alphaCenter: 0.72, angularHalf: 0.151, zCenter: zBtn, zHalf: 0.041, proud: 0.006, material: seamMat)))
            g.addChildNode(SCNNode(geometry: makeRimPillGeometry(alphaCenter: 0.72, angularHalf: 0.143, zCenter: zBtn, zHalf: 0.035, proud: 0.022, material: aluminum)))
            // 右下短键（-40°）
            g.addChildNode(SCNNode(geometry: makeRimPillGeometry(alphaCenter: -0.70, angularHalf: 0.085, zCenter: zBtn, zHalf: 0.039, proud: 0.006, material: seamMat)))
            g.addChildNode(SCNNode(geometry: makeRimPillGeometry(alphaCenter: -0.70, angularHalf: 0.077, zCenter: zBtn, zHalf: 0.033, proud: 0.020, material: aluminum)))

            // 右侧 5 孔扬声器/麦克沉孔
            for k in -2...2 {
                let a = 0.01 + Float(k) * 0.080
                g.addChildNode(SCNNode(geometry: makeRimPillGeometry(alphaCenter: a, angularHalf: 0.016, zCenter: zBtn, zHalf: 0.016, proud: 0.004, material: holeMat)))
            }

            // 底部硅胶 USB-C 防尘塞 + 左下挂绳孔
            g.addChildNode(SCNNode(geometry: makeRimPillGeometry(alphaCenter: -Float.pi * 0.5, angularHalf: 0.215, zCenter: -0.055, zHalf: 0.050, proud: 0.005, material: seamMat)))
            g.addChildNode(SCNNode(geometry: makeRimPillGeometry(alphaCenter: -Float.pi * 0.5, angularHalf: 0.208, zCenter: -0.055, zHalf: 0.045, proud: 0.008, material: siliconeMat)))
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

        // MARK: - Procedural Textures (Cached Once)

        /// 512² 细腻喷砂法线 + 同源微粗糙度双贴图（0.38~0.45 细微颗粒波动）
        private static func makeBeadBlastMaps(size: Int = 512) -> (UIImage?, UIImage?) {
            let count = size * size
            var heights = [Float](repeating: 0, count: count)
            var seed: UInt64 = 0x9E37_79B9_7F4A_7C15
            for i in 0..<count {
                seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
                heights[i] = Float((seed >> 33) & 0xFF_FFFF) / Float(0xFF_FFFF)
            }
            // 1 次 3×3 环形平滑，保持极细阳极氧化微粒质感而不结块
            var smooth = [Float](repeating: 0, count: count)
            for y in 0..<size {
                let ym = (y - 1 + size) % size
                let yp = (y + 1) % size
                for x in 0..<size {
                    let xm = (x - 1 + size) % size
                    let xp = (x + 1) % size
                    let sum =
                        heights[ym * size + xm] + heights[ym * size + x] + heights[ym * size + xp] +
                        heights[y  * size + xm] + heights[y  * size + x] * 2.0 + heights[y  * size + xp] +
                        heights[yp * size + xm] + heights[yp * size + x] + heights[yp * size + xp]
                    smooth[y * size + x] = sum / 10.0
                }
            }

            var normPixels = [UInt8](repeating: 255, count: count * 4)
            var roughPixels = [UInt8](repeating: 106, count: count)
            let strength: Float = 1.5
            for y in 0..<size {
                let ym = (y - 1 + size) % size
                let yp = (y + 1) % size
                for x in 0..<size {
                    let xm = (x - 1 + size) % size
                    let xp = (x + 1) % size
                    let idx = y * size + x
                    let dx = (smooth[y * size + xp] - smooth[y * size + xm]) * strength
                    let dy = (smooth[yp * size + x] - smooth[ym * size + x]) * strength
                    let len = sqrt(dx * dx + dy * dy + 1.0)
                    let i = idx * 4
                    normPixels[i + 0] = UInt8(clamping: Int(((-dx / len) * 0.5 + 0.5) * 255))
                    normPixels[i + 1] = UInt8(clamping: Int(((-dy / len) * 0.5 + 0.5) * 255))
                    normPixels[i + 2] = UInt8(clamping: Int(((1.0 / len) * 0.5 + 0.5) * 255))
                    normPixels[i + 3] = 255
                    // 同源微粗糙度：0.38..0.45（对应 97..115）
                    let rVal = 0.38 + smooth[idx] * 0.07
                    roughPixels[idx] = UInt8(clamping: Int(rVal * 255.0))
                }
            }

            var normalImg: UIImage?
            if let provider = CGDataProvider(data: Data(normPixels) as CFData),
               let cg = CGImage(
                width: size, height: size, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: size * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent
               ) {
                normalImg = UIImage(cgImage: cg)
            }

            var roughImg: UIImage?
            if let provider = CGDataProvider(data: Data(roughPixels) as CFData),
               let cg = CGImage(
                width: size, height: size, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: size,
                space: CGColorSpaceCreateDeviceGray(),
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent
               ) {
                roughImg = UIImage(cgImage: cg)
            }

            return (normalImg, roughImg)
        }

        /// 三段式中性金属棚拍环境：亮银顶棚柔光 → 赤道深炭灰反射带 → 柔和底反光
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
                        UIColor(red: 0.78, green: 0.80, blue: 0.84, alpha: 1).cgColor,
                        UIColor(red: 0.46, green: 0.48, blue: 0.52, alpha: 1).cgColor,
                        UIColor(red: 0.11, green: 0.12, blue: 0.15, alpha: 1).cgColor,
                        UIColor(red: 0.30, green: 0.32, blue: 0.36, alpha: 1).cgColor,
                        UIColor(red: 0.17, green: 0.18, blue: 0.21, alpha: 1).cgColor
                    ]
                    : [
                        UIColor(red: 0.95, green: 0.96, blue: 0.97, alpha: 1).cgColor,
                        UIColor(red: 0.66, green: 0.68, blue: 0.70, alpha: 1).cgColor,
                        UIColor(red: 0.18, green: 0.195, blue: 0.22, alpha: 1).cgColor,
                        UIColor(red: 0.56, green: 0.58, blue: 0.61, alpha: 1).cgColor,
                        UIColor(red: 0.34, green: 0.36, blue: 0.39, alpha: 1).cgColor
                    ]
                if let grad = CGGradient(colorsSpace: space, colors: background as CFArray, locations: [0, 0.30, 0.51, 0.75, 1]) {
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
                let boost: CGFloat = isDark ? 0.76 : 0.86
                softbox(CGPoint(x: width * 0.34, y: height * 0.15), rx: width * 0.38, ry: height * 0.15, alpha: 0.88 * boost)
                softbox(CGPoint(x: width * 0.82, y: height * 0.34), rx: width * 0.22, ry: height * 0.28, alpha: 0.46 * boost)
                softbox(CGPoint(x: width * 0.50, y: height * 0.84), rx: width * 0.40, ry: height * 0.12, alpha: 0.24 * boost)
            }
        }

        /// 屏框合一 2048² 抗锯齿贴图：外圈深黑玻璃边框 + 2px 软羽化内沿 + 暗夜高对比屏（ConnectPuckScreen）
        private static func makeUnifiedFaceTexture() -> UIImage {
            let side: CGFloat = 2048
            let format = UIGraphicsImageRendererFormat.default()
            format.scale = 1
            format.opaque = true
            let screenImg = UIImage(named: "ConnectPuckScreen") ?? darkHeroScreenTexture()
            return UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format).image { ctx in
                let cg = ctx.cgContext
                // 1. 纯黑高光玻璃外边框底
                UIColor(red: 0.022, green: 0.025, blue: 0.032, alpha: 1).setFill()
                cg.fill(CGRect(x: 0, y: 0, width: side, height: side))

                // 2. 屏幕有效显示区（r = 0.858 / 0.916 ≈ 93.67%）
                let screenRatio: CGFloat = 0.858 / 0.916
                let inset = side * (1.0 - screenRatio) * 0.5
                let screenRect = CGRect(x: inset, y: inset, width: side - inset * 2, height: side - inset * 2)

                cg.saveGState()
                UIBezierPath(ovalIn: screenRect).addClip()
                screenImg.draw(in: screenRect)
                cg.restoreGState()

                // 3. 屏框交界处极细腻 4px 软羽化暗角过渡，彻底消除屏框接缝锯齿
                let center = CGPoint(x: side * 0.5, y: side * 0.5)
                let rOuter = screenRect.width * 0.5 + 3.0
                let rInner = screenRect.width * 0.5 - 6.0
                let colors = [
                    UIColor(red: 0.022, green: 0.025, blue: 0.032, alpha: 0.0).cgColor,
                    UIColor(red: 0.022, green: 0.025, blue: 0.032, alpha: 0.85).cgColor,
                    UIColor(red: 0.022, green: 0.025, blue: 0.032, alpha: 1.0).cgColor
                ] as CFArray
                if let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0.0, 0.72, 1.0]) {
                    cg.drawRadialGradient(grad, startCenter: center, startRadius: rInner, endCenter: center, endRadius: rOuter, options: [.drawsAfterEndLocation])
                }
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

                UIColor.white.setFill()
                UIBezierPath(ovalIn: CGRect(x: 380, y: 664, width: 264, height: 264)).fill()
                drawCentered("28", y: 810, size: 108, weight: .bold, color: UIColor(red: 0.09, green: 0.11, blue: 0.14, alpha: 1))
                drawCentered("km/h", y: 868, size: 40, weight: .medium, color: UIColor(red: 0.39, green: 0.45, blue: 0.55, alpha: 1))
            }
        }
    }
}
