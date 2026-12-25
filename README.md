# Lens Pro LiDAR — iOS Hardware LiDAR + ARKit Wrapper

Native iOS Swift wrapper (`ARSession` + `.smoothedSceneDepth` LiDAR + Apple Neural Engine 21-Point Hand Pose + `AVCaptureDevice` manual pro camera controls) for **https://phone-camera.cloud.run** (companion web repository: **[aelhossi/lens-pro-vision-web](https://github.com/aelhossi/lens-pro-vision-web)**).

## What This App Unlocks on iPhone Pro
- **True 60 fps Hardware LiDAR Depth (`sceneDepth` & `.mesh` reconstruction)**: Streams real millimeter-accurate LiDAR distances and 3D world raycasts directly into the **Measure** and **Spatial 3D** tabs of `https://phone-camera.cloud.run`.
- **Rock-Solid 6DoF World Anchoring**: Streams ARKit's LiDAR-fused 6DoF camera transform and projection matrix to Three.js so placed **Cube, Sphere, Torus, Cone, Cylinder, and Crystal** objects and 3D measurements stay locked in the room even as you walk around.
- **Neural Engine 21-Landmark Hand Tracking + Real LiDAR Hand Depth**: Runs `VNDetectHumanHandPoseRequest` on the iPhone Neural Engine and samples the hardware LiDAR depth map directly on your palm/fingertips.
- **Hardware Manual Photography Controls**: Drives physical `AVCaptureDevice` optical/digital zoom, manual ISO, manual shutter duration, EV exposure bias, focus lock, and torch.
- **Live Cloud Updates**: Loads the UI from `https://phone-camera.cloud.run/?native=1`, so UI updates deployed to Cloud Run appear immediately without reinstalling the `.ipa`.

---

## How to Install on Your iPhone Without a Mac (Windows / Linux + Free Apple ID)

### Step 1: Download `LensProLiDAR.ipa` from GitHub
1. Open the **Actions** tab (or **Releases** page) of this GitHub repository.
2. Click the latest **Build iOS LiDAR IPA** run and download **`LensProLiDAR-iOS-IPA`** (unzip it once on your PC to get `LensProLiDAR.ipa`).

### Step 2: Sideload onto Your iPhone Using Sideloadly (Windows — Free)
1. On your Windows PC, install **iTunes** and **iCloud** (direct non-Microsoft-Store versions from Apple) and download **[Sideloadly](https://sideloadly.io/)**.
2. Connect your iPhone to your PC with a USB cable and tap **Trust This Computer** on your iPhone.
3. Open **Sideloadly**, drag **`LensProLiDAR.ipa`** into the IPA slot, enter your **Apple ID email**, and click **Start** (enter your Apple ID password + 2FA code when prompted — sent directly to Apple to issue a free personal development certificate).
4. Once installed on your iPhone:
   - Go to **Settings → General → VPN & Device Management** → tap your Apple ID under *Developer App* → tap **Trust**.
   - On iOS 16+, go to **Settings → Privacy & Security → Developer Mode** → toggle **On** (restarts phone once).
5. Tap **Lens Pro LiDAR** on your home screen and grant Camera access!

*(Tip: You can also install via **AltStore** or **SideStore** so the free 7-day Apple ID signature refreshes automatically over Wi-Fi without plugging in a cable.)*
