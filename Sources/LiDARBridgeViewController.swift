import UIKit
import ARKit
import SceneKit
import Vision
import WebKit
import AVFoundation
import CoreLocation

/// Fullscreen ARKit + Hardware LiDAR + Apple Vision Hand Pose + CoreLocation GPS engine backing the Lens Pro Web UI.
final class LiDARBridgeViewController: UIViewController, ARSessionDelegate, WKScriptMessageHandler, WKNavigationDelegate, CLLocationManagerDelegate {

    private let webAppURL = URL(string: "https://phone-camera.cloud.run/?native=1")!
    private var arView: ARSCNView!
    private var webView: WKWebView!

    private let locationManager = CLLocationManager()
    private var gpsEnabled = true
    private var latestLocation: CLLocation?
    private var latestHeadingDegrees: Double?

    private let visionQueue = DispatchQueue(label: "com.lenspro.lidar.vision", qos: .userInteractive)
    private var handPoseRequest: VNDetectHumanHandPoseRequest = {
        let req = VNDetectHumanHandPoseRequest()
        req.maximumHandCount = 2
        return req
    }()

    private var isProcessingVision = false
    private var latestHandsJSON: [[String: Any]] = []
    private let handsLock = NSLock()

    private var lastBridgePushTime: TimeInterval = 0
    private var webReady = false
    private var hasHardwareLiDAR = false

    override var prefersStatusBarHidden: Bool { false }
    override var preferredStatusBarStyle: UIStatusBarStyle { .lightContent }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        setupARView()
        setupWebView()
        setupLocationManager()
        startARSession()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        startARSession()
        if gpsEnabled {
            startLocationUpdatesIfAuthorized()
        }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        arView.session.pause()
        locationManager.stopUpdatingLocation()
        locationManager.stopUpdatingHeading()
    }

    // MARK: - CoreLocation GPS & True Heading Setup

    private func setupLocationManager() {
        locationManager.delegate = self
        locationManager.desiredAccuracy = kCLLocationAccuracyBest
        locationManager.distanceFilter = 2.0
        locationManager.requestWhenInUseAuthorization()
        startLocationUpdatesIfAuthorized()
    }

    private func startLocationUpdatesIfAuthorized() {
        guard gpsEnabled else { return }
        let status = locationManager.authorizationStatus
        if status == .authorizedWhenInUse || status == .authorizedAlways {
            locationManager.startUpdatingLocation()
            if CLLocationManager.headingAvailable() {
                locationManager.startUpdatingHeading()
            }
        } else if status == .notDetermined {
            locationManager.requestWhenInUseAuthorization()
        }
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        startLocationUpdatesIfAuthorized()
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let loc = locations.last, loc.horizontalAccuracy >= 0 else { return }
        latestLocation = loc
        pushLatestGpsToWeb()
    }

    func locationManager(_ manager: CLLocationManager, didUpdateHeading newHeading: CLHeading) {
        let hdg = newHeading.trueHeading >= 0 ? newHeading.trueHeading : newHeading.magneticHeading
        if hdg >= 0 {
            latestHeadingDegrees = hdg
            pushLatestGpsToWeb()
        }
    }

    private func pushLatestGpsToWeb() {
        guard webReady, gpsEnabled, let loc = latestLocation else { return }
        var payload: [String: Any] = [
            "latitude": loc.coordinate.latitude,
            "longitude": loc.coordinate.longitude,
            "accuracy": loc.horizontalAccuracy,
            "timestamp": loc.timestamp.timeIntervalSince1970 * 1000.0
        ]
        if loc.verticalAccuracy >= 0 {
            payload["altitude"] = loc.altitude
        }
        if let hdg = latestHeadingDegrees, hdg >= 0 {
            payload["heading"] = hdg
        } else if loc.course >= 0 {
            payload["heading"] = loc.course
        }
        guard let data = try? JSONSerialization.data(withJSONObject: payload, options: []),
              let jsonStr = String(data: data, encoding: .utf8) else { return }
        DispatchQueue.main.async { [weak self] in
            self?.webView.evaluateJavaScript("window.__onNativeGPSUpdate && window.__onNativeGPSUpdate(\(jsonStr));", completionHandler: nil)
        }
    }

    // MARK: - ARKit + Hardware LiDAR Setup

    private func setupARView() {
        arView = ARSCNView(frame: view.bounds)
        arView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        arView.session.delegate = self
        arView.automaticallyUpdatesLighting = true
        arView.rendersCameraGrain = false
        view.addSubview(arView)
    }

    private func startARSession() {
        guard ARWorldTrackingConfiguration.isSupported else { return }
        let config = ARWorldTrackingConfiguration()
        config.worldAlignment = .gravity
        config.planeDetection = [.horizontal, .vertical]
        config.environmentTexturing = .automatic

        // Enable Hardware LiDAR Scene Depth + Mesh Reconstruction when present (iPhone 12 Pro – 17/18 Pro, iPad Pro)
        if ARWorldTrackingConfiguration.supportsFrameSemantics(.smoothedSceneDepth) {
            config.frameSemantics.insert(.smoothedSceneDepth)
            hasHardwareLiDAR = true
        } else if ARWorldTrackingConfiguration.supportsFrameSemantics(.sceneDepth) {
            config.frameSemantics.insert(.sceneDepth)
            hasHardwareLiDAR = true
        } else {
            hasHardwareLiDAR = false
        }

        if ARWorldTrackingConfiguration.supportsSceneReconstruction(.mesh) {
            config.sceneReconstruction = .mesh
            hasHardwareLiDAR = true
        }

        if config.isAutoFocusEnabled == false {
            config.isAutoFocusEnabled = true
        }

        arView.session.run(config, options: [.resetTracking, .removeExistingAnchors])
    }

    // MARK: - Transparent Fullscreen WKWebView Setup

    private func setupWebView() {
        let userController = WKUserContentController()
        let bootstrapJS = """
        window.__NATIVE_LIDAR_BRIDGE__ = true;
        document.documentElement.classList.add('native-lidar-active');
        """
        let bootScript = WKUserScript(source: bootstrapJS, injectionTime: .atDocumentStart, forMainFrameOnly: true)
        userController.addUserScript(bootScript)
        userController.add(self, name: "lidarBridge")

        let wkConfig = WKWebViewConfiguration()
        wkConfig.userContentController = userController
        wkConfig.allowsInlineMediaPlayback = true
        wkConfig.mediaTypesRequiringUserActionForPlayback = []

        webView = WKWebView(frame: view.bounds, configuration: wkConfig)
        webView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.scrollView.backgroundColor = .clear
        webView.scrollView.bounces = false
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        webView.navigationDelegate = self
        view.addSubview(webView)

        let req = URLRequest(url: webAppURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        webView.load(req)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        webReady = true
        pushLatestGpsToWeb()
    }

    // MARK: - ARSessionDelegate (60fps ARKit + LiDAR + Neural Engine Hand Tracking)

    func session(_ session: ARSession, didUpdate frame: ARFrame) {
        let now = frame.timestamp
        // Throttle JS bridge pushes to ~30 Hz so WebView UI & Three.js stay silky-smooth
        guard webReady, (now - lastBridgePushTime) >= (1.0 / 30.0) else { return }
        lastBridgePushTime = now

        let viewportSize = arView.bounds.size
        guard viewportSize.width > 0, viewportSize.height > 0 else { return }

        let interfaceOrientation: UIInterfaceOrientation = {
            if let scene = view.window?.windowScene {
                return scene.interfaceOrientation
            }
            return .portrait
        }()

        let displayTransform = frame.displayTransform(for: interfaceOrientation, viewportSize: CGSize(width: 1.0, height: 1.0))
        let invDisplayTransform = displayTransform.inverted()

        // 1. Sample Hardware LiDAR depth map (meters) at screen center (0.5, 0.5)
        let depthBuffer = (frame.smoothedSceneDepth ?? frame.sceneDepth)?.depthMap
        let centerImgPt = CGPoint(x: 0.5, y: 0.5).applying(invDisplayTransform)
        let centerLiDARM = sampleDepthMeters(depthBuffer: depthBuffer, normImgPt: centerImgPt)

        // 2. Dispatch non-blocking Apple Neural Engine 21-point Hand Pose Detection
        if !isProcessingVision {
            isProcessingVision = true
            let pixelBuffer = frame.capturedImage
            let retainedDepth = depthBuffer
            let dispTf = displayTransform
            let invTf = invDisplayTransform
            visionQueue.async { [weak self] in
                guard let self = self else { return }
                defer { self.isProcessingVision = false }
                let detected = self.detectHands(
                    pixelBuffer: pixelBuffer,
                    depthBuffer: retainedDepth,
                    displayTransform: dispTf,
                    invDisplayTransform: invTf
                )
                self.handsLock.lock()
                self.latestHandsJSON = detected
                self.handsLock.unlock()
            }
        }

        // 3. Orientation-corrected 6DoF Camera World Matrix & Projection Matrix for Three.js
        let viewMatrix = frame.camera.viewMatrix(for: interfaceOrientation)
        let camWorldMatrix = viewMatrix.inverse
        let projMatrix = frame.camera.projectionMatrix(
            for: interfaceOrientation,
            viewportSize: viewportSize,
            zNear: 0.02,
            zFar: 40.0
        )

        // 4. Perform real ARKit + LiDAR 3D world raycast at screen center
        let centerHit = performWorldRaycast(normScreenX: 0.5, normScreenY: 0.5, frame: frame, camWorld: camWorldMatrix, proj: projMatrix, fallbackLiDARM: centerLiDARM)

        handsLock.lock()
        let handsSnapshot = latestHandsJSON
        handsLock.unlock()

        var payload: [String: Any] = [
            "hasLiDAR": hasHardwareLiDAR && (depthBuffer != nil),
            "trackingState": describeTracking(frame.camera.trackingState),
            "cameraWorldMatrix": matrixToArray(camWorldMatrix),
            "projectionMatrix": matrixToArray(projMatrix),
            "hands": handsSnapshot
        ]
        if let d = centerLiDARM {
            payload["centerDepthM"] = Double(d)
        }
        if let hit = centerHit {
            payload["centerHit"] = hit
        }

        guard let jsonData = try? JSONSerialization.data(withJSONObject: payload, options: []),
              let jsonStr = String(data: jsonData, encoding: .utf8) else { return }

        DispatchQueue.main.async { [weak self] in
            self?.webView.evaluateJavaScript("window.__onNativeLiDARFrame && window.__onNativeLiDARFrame(\(jsonStr));", completionHandler: nil)
        }
    }

    // MARK: - LiDAR Depth Buffer Sampling & 3D Raycast

    private func sampleDepthMeters(depthBuffer: CVPixelBuffer?, normImgPt: CGPoint) -> Float? {
        guard let buf = depthBuffer else { return nil }
        let nx = max(0.0, min(0.999, normImgPt.x))
        let ny = max(0.0, min(0.999, normImgPt.y))

        CVPixelBufferLockBaseAddress(buf, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buf, .readOnly) }

        let width = CVPixelBufferGetWidth(buf)
        let height = CVPixelBufferGetHeight(buf)
        let bytesPerRow = CVPixelBufferGetBytesPerRow(buf)
        guard width > 0, height > 0, let base = CVPixelBufferGetBaseAddress(buf) else { return nil }

        let px = min(width - 1, max(0, Int(nx * CGFloat(width))))
        let py = min(height - 1, max(0, Int(ny * CGFloat(height))))
        let rowPtr = base.advanced(by: py * bytesPerRow).assumingMemoryBound(to: Float32.self)
        let depth = rowPtr[px]
        if depth.isFinite && depth > 0.05 && depth < 12.0 {
            return depth
        }
        return nil
    }

    private func performWorldRaycast(
        normScreenX: CGFloat,
        normScreenY: CGFloat,
        frame: ARFrame,
        camWorld: simd_float4x4,
        proj: simd_float4x4,
        fallbackLiDARM: Float?
    ) -> [String: Any]? {
        let pt = CGPoint(x: normScreenX * arView.bounds.width, y: normScreenY * arView.bounds.height)

        // Prefer ARKit LiDAR mesh / existing plane geometry raycast first, then estimatedPlane
        if let query = arView.raycastQuery(from: pt, allowing: .existingPlaneGeometry, alignment: .any),
           let first = arView.session.raycast(query).first {
            let pos = first.worldTransform.columns.3
            let camPos = camWorld.columns.3
            let dist = simd_distance(simd_float3(pos.x, pos.y, pos.z), simd_float3(camPos.x, camPos.y, camPos.z))
            return ["x": safeDouble(pos.x), "y": safeDouble(pos.y), "z": safeDouble(pos.z), "distM": safeDouble(dist), "source": "lidar-mesh"]
        }

        if let query = arView.raycastQuery(from: pt, allowing: .estimatedPlane, alignment: .any),
           let first = arView.session.raycast(query).first {
            let pos = first.worldTransform.columns.3
            let camPos = camWorld.columns.3
            let dist = simd_distance(simd_float3(pos.x, pos.y, pos.z), simd_float3(camPos.x, camPos.y, camPos.z))
            return ["x": safeDouble(pos.x), "y": safeDouble(pos.y), "z": safeDouble(pos.z), "distM": safeDouble(dist), "source": "lidar-plane"]
        }

        // Unproject direct LiDAR depth pixel into 3D world space if raycast had no plane yet!
        if let d = fallbackLiDARM, d > 0.08 {
            let ndcX = Float(normScreenX * 2.0 - 1.0)
            let ndcY = Float(1.0 - normScreenY * 2.0)
            let invProj = proj.inverse
            var clip = simd_float4(ndcX, ndcY, -0.5, 1.0)
            clip = invProj * clip
            if abs(clip.w) > 1e-5 {
                let viewDir = simd_normalize(simd_float3(clip.x / clip.w, clip.y / clip.w, clip.z / clip.w))
                let worldDir4 = camWorld * simd_float4(viewDir.x, viewDir.y, viewDir.z, 0.0)
                let worldDir = simd_normalize(simd_float3(worldDir4.x, worldDir4.y, worldDir4.z))
                let camPos = simd_float3(camWorld.columns.3.x, camWorld.columns.3.y, camWorld.columns.3.z)
                let hit = camPos + worldDir * d
                return ["x": safeDouble(hit.x), "y": safeDouble(hit.y), "z": safeDouble(hit.z), "distM": safeDouble(d), "source": "lidar-depth"]
            }
        }
        return nil
    }

    // MARK: - Apple Vision 21-Joint Hand Tracking + LiDAR Hand Depth

    private func detectHands(
        pixelBuffer: CVPixelBuffer,
        depthBuffer: CVPixelBuffer?,
        displayTransform: CGAffineTransform,
        invDisplayTransform: CGAffineTransform
    ) -> [[String: Any]] {
        let handler = VNImageRequestHandler(cvPixelBuffer: pixelBuffer, orientation: .up, options: [:])
        do {
            try handler.perform([handPoseRequest])
        } catch {
            return []
        }
        guard let observations = handPoseRequest.results, !observations.isEmpty else { return [] }

        // Exact MediaPipe 21-landmark ordering so web gesture & 3D grab logic works identically!
        let orderedJoints: [VNHumanHandPoseObservation.JointName] = [
            .wrist,
            .thumbCMC, .thumbMP, .thumbIP, .thumbTip,
            .indexMCP, .indexPIP, .indexDIP, .indexTip,
            .middleMCP, .middlePIP, .middleDIP, .middleTip,
            .ringMCP, .ringPIP, .ringDIP, .ringTip,
            .littleMCP, .littlePIP, .littleDIP, .littleTip
        ]

        var outHands: [[String: Any]] = []
        for (idx, obs) in observations.enumerated() {
            guard let recognized = try? obs.recognizedPoints(.all) else { continue }
            var pts: [[String: Double]] = []
            var validCount = 0

            for joint in orderedJoints {
                if let p = recognized[joint], p.confidence > 0.2 {
                    // Vision .up origin is bottom-left -> top-left raw image -> screen viewport
                    let rawTopLeft = CGPoint(x: p.location.x, y: 1.0 - p.location.y)
                    let screenPt = rawTopLeft.applying(displayTransform)
                    pts.append(["x": Double(screenPt.x), "y": Double(screenPt.y)])
                    validCount += 1
                } else {
                    pts.append(["x": 0.5, "y": 0.5])
                }
            }
            guard validCount >= 14 else { continue }

            // Measure real hardware LiDAR distance right at the palm center (middleMCP = index 9)!
            let palmScreen = CGPoint(x: pts[9]["x"] ?? 0.5, y: pts[9]["y"] ?? 0.5)
            let palmRaw = palmScreen.applying(invDisplayTransform)
            let lidarCm: Int? = {
                if let m = sampleDepthMeters(depthBuffer: depthBuffer, normImgPt: palmRaw) {
                    return Int((m * 100.0).rounded())
                }
                return nil
            }()

            let chirality: String = {
                if #available(iOS 15.0, *) {
                    switch obs.chirality {
                    case .left: return "Left"
                    case .right: return "Right"
                    default: break
                    }
                }
                return "Hand \(idx + 1)"
            }()

            var handObj: [String: Any] = [
                "handedness": chirality,
                "landmarks": pts
            ]
            if let cm = lidarCm {
                handObj["lidarDistCm"] = cm
            }
            outHands.append(handObj)
        }
        return outHands
    }

    // MARK: - JS -> Swift Hardware Controls & LiDAR Raycast Bridge

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.name == "lidarBridge",
              let body = message.body as? [String: Any],
              let action = body["action"] as? String else { return }

        switch action {
        case "raycast":
            guard let nx = body["x"] as? Double,
                  let ny = body["y"] as? Double,
                  let reqId = body["reqId"] as? String,
                  let frame = arView.session.currentFrame else { return }

            let interfaceOrientation = view.window?.windowScene?.interfaceOrientation ?? .portrait
            let camWorld = frame.camera.viewMatrix(for: interfaceOrientation).inverse
            let proj = frame.camera.projectionMatrix(for: interfaceOrientation, viewportSize: arView.bounds.size, zNear: 0.02, zFar: 40.0)
            let invTf = frame.displayTransform(for: interfaceOrientation, viewportSize: CGSize(width: 1, height: 1)).inverted()
            let imgPt = CGPoint(x: nx, y: ny).applying(invTf)
            let depthM = sampleDepthMeters(depthBuffer: (frame.smoothedSceneDepth ?? frame.sceneDepth)?.depthMap, normImgPt: imgPt)

            if let hit = performWorldRaycast(normScreenX: CGFloat(nx), normScreenY: CGFloat(ny), frame: frame, camWorld: camWorld, proj: proj, fallbackLiDARM: depthM),
               let data = try? JSONSerialization.data(withJSONObject: hit, options: []),
               let json = String(data: data, encoding: .utf8) {
                webView.evaluateJavaScript("window.__onNativeRaycastResult && window.__onNativeRaycastResult('\(reqId)', \(json));", completionHandler: nil)
            }

        case "cameraControls":
            applyHardwareCameraControls(body)

        case "setGpsEnabled":
            let enabled = (body["enabled"] as? Bool) ?? true
            gpsEnabled = enabled
            if enabled {
                startLocationUpdatesIfAuthorized()
                pushLatestGpsToWeb()
            } else {
                locationManager.stopUpdatingLocation()
                locationManager.stopUpdatingHeading()
            }

        case "captureSnapshot":
            var snap = arView.snapshot()
            if let rx = body["x"] as? Double,
               let ry = body["y"] as? Double,
               let rw = body["w"] as? Double,
               let rh = body["h"] as? Double,
               rw > 0.05, rh > 0.05,
               let cg = snap.cgImage {
                let fullW = Double(cg.width)
                let fullH = Double(cg.height)
                let cropRect = CGRect(
                    x: max(0.0, rx * fullW),
                    y: max(0.0, ry * fullH),
                    width: min(fullW, rw * fullW),
                    height: min(fullH, rh * fullH)
                ).integral
                if cropRect.width > 16, cropRect.height > 16, let croppedCg = cg.cropping(to: cropRect) {
                    snap = UIImage(cgImage: croppedCg, scale: snap.scale, orientation: snap.imageOrientation)
                }
            }
            if let jpg = snap.jpegData(compressionQuality: 0.92) {
                let b64 = jpg.base64EncodedString()
                webView.evaluateJavaScript("window.__onNativeCameraSnapshot && window.__onNativeCameraSnapshot('data:image/jpeg;base64,\(b64)');", completionHandler: nil)
            }

        case "resetAR":
            startARSession()

        default:
            break
        }
    }

    private func applyHardwareCameraControls(_ params: [String: Any]) {
        guard let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back) else { return }
        do {
            try device.lockForConfiguration()
            defer { device.unlockForConfiguration() }

            if let zoom = params["zoom"] as? Double {
                let clamped = max(1.0, min(Double(device.activeFormat.videoMaxZoomFactor), min(zoom, 8.0)))
                device.videoZoomFactor = CGFloat(clamped)
            }

            if let torch = params["torch"] as? Bool, device.hasTorch {
                device.torchMode = torch ? .on : .off
            }

            if let ev = params["ev"] as? Double {
                let clampedEV = max(Double(device.minExposureTargetBias), min(Double(device.maxExposureTargetBias), ev))
                device.setExposureTargetBias(Float(clampedEV), completionHandler: nil)
            }

            let shutterAuto = (params["shutterAuto"] as? Bool) ?? true
            let isoAuto = (params["isoAuto"] as? Bool) ?? true
            if (!shutterAuto || !isoAuto) && device.isExposureModeSupported(.custom) {
                let format = device.activeFormat
                let reqSec = (params["shutterSec"] as? Double) ?? Double(CMTimeGetSeconds(device.exposureDuration))
                let minSec = Double(CMTimeGetSeconds(format.minExposureDuration))
                let maxSec = min(0.25, Double(CMTimeGetSeconds(format.maxExposureDuration)))
                let clampedSec = max(minSec, min(maxSec, reqSec))
                let dur = CMTimeMakeWithSeconds(clampedSec, preferredTimescale: 1_000_000)

                let reqISO = Float((params["iso"] as? Double) ?? Double(device.iso))
                let clampedISO = max(format.minISO, min(format.maxISO, reqISO))
                device.setExposureModeCustom(duration: dur, iso: clampedISO, completionHandler: nil)
            } else if device.isExposureModeSupported(.continuousAutoExposure) {
                device.exposureMode = .continuousAutoExposure
            }

            let focusAuto = (params["focusAuto"] as? Bool) ?? true
            if !focusAuto, let fDist = params["focusDist"] as? Double, device.isFocusModeSupported(.locked) {
                let lensPos = Float(max(0.0, min(1.0, fDist)))
                device.setFocusModeLocked(lensPosition: lensPos, completionHandler: nil)
            } else if device.isFocusModeSupported(.continuousAutoFocus) {
                device.focusMode = .continuousAutoFocus
            }
        } catch {
            // Ignore transient lock failure while ARSession configures capture format
        }
    }

    // MARK: - Helpers

    private func safeDouble(_ v: Float) -> Double {
        return v.isFinite ? Double(v) : 0.0
    }

    private func matrixToArray(_ m: simd_float4x4) -> [Double] {
        return [
            safeDouble(m.columns.0.x), safeDouble(m.columns.0.y), safeDouble(m.columns.0.z), safeDouble(m.columns.0.w),
            safeDouble(m.columns.1.x), safeDouble(m.columns.1.y), safeDouble(m.columns.1.z), safeDouble(m.columns.1.w),
            safeDouble(m.columns.2.x), safeDouble(m.columns.2.y), safeDouble(m.columns.2.z), safeDouble(m.columns.2.w),
            safeDouble(m.columns.3.x), safeDouble(m.columns.3.y), safeDouble(m.columns.3.z), safeDouble(m.columns.3.w)
        ]
    }

    private func describeTracking(_ state: ARCamera.TrackingState) -> String {
        switch state {
        case .normal: return "normal"
        case .notAvailable: return "initializing"
        case .limited(let reason):
            switch reason {
            case .initializing: return "initializing"
            case .excessiveMotion: return "slow-down"
            case .insufficientFeatures: return "low-light"
            case .relocalizing: return "relocalizing"
            @unknown default: return "limited"
            }
        }
    }
}
