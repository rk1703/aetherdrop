# AetherDrop Zero-Cost Deployment & Packaging Guide

This guide details how to build, deploy, and distribute **AetherDrop** permanently on **$0 free-tier cloud infrastructure**.

---

## 1. Zero-Cost Web PWA Deployment (Cloudflare Pages)

Cloudflare Pages provides **unlimited bandwidth, global CDN, and free custom SSL domains** for static web applications.

### Step 1: Build the Web PWA
```powershell
flutter build web --release
```
The compiled static assets will be located in `build/web`.

### Step 2: Deploy to Cloudflare Pages
#### Option A: Direct Git Integration (Automatic)
1. Push your repository to GitHub.
2. Open the [Cloudflare Dashboard](https://dash.cloudflare.com) -> **Workers & Pages** -> **Create Application** -> **Pages** -> **Connect to Git**.
3. Select your repository.
4. Set the build settings:
   * **Framework preset**: None
   * **Build command**: `flutter build web --release`
   * **Build output directory**: `build/web`
5. Click **Save and Deploy**. Your web app is live at `https://aetherdrop.pages.dev` with unlimited free bandwidth!

#### Option B: Deploy via Wrangler CLI
```bash
npx wrangler pages deploy build/web --project-name aetherdrop
```

---

## 2. Zero-Cost Firebase Setup (Signaling & Identity)

AetherDrop uses the **Firebase Spark Plan** ($0 permanently).

### Step 1: Create Free Firebase Project
1. Go to [Firebase Console](https://console.firebase.google.com).
2. Click **Add project** -> Name it `aetherdrop-mesh` -> Disable Google Analytics (optional).
3. Confirm creation on the **Spark ($0)** plan.

### Step 2: Enable Realtime Database (Signaling)
1. In the sidebar, navigate to **Build** -> **Realtime Database** -> **Create Database**.
2. Select a region near your primary users (e.g., `us-central1`).
3. Under the **Rules** tab, paste the rules from [`docs/FIREBASE_SCHEMA.md`](FIREBASE_SCHEMA.md).

### Step 3: Enable Authentication (Optional Hybrid Accounts)
1. In the sidebar, navigate to **Build** -> **Authentication** -> **Get Started**.
2. Enable **Email/Password** or **Anonymous** sign-in providers.

---

## 3. Windows Native Desktop Packaging

### Building Portable Release Binaries
```powershell
flutter build windows --release
```
The output directory `build/windows/x64/runner/Release` contains `aetherdrop.exe` and its runtime DLLs.

### Creating a Standalone Windows Installer (`.exe`)
1. Download and install [Inno Setup](https://jrsoftware.org/isdl.php) (free open-source installer compiler).
2. Open [`windows/installer/aetherdrop_setup.iss`](../windows/installer/aetherdrop_setup.iss).
3. Click **Build** -> **Compile**.
4. The standalone installer `AetherDrop-Setup.exe` will be generated in `build/windows/installer/`.

---

## 4. Android APK Generation

```powershell
flutter build apk --release --split-per-abi
```
Outputs optimized architecture-specific APKs in `build/app/outputs/flutter-apk/`:
* `app-arm64-v8a-release.apk` (modern phones)
* `app-armeabi-v7a-release.apk` (older devices)

---

## 5. Automated CI/CD Releases via GitHub Actions

When you push a git tag (e.g., `git tag v0.1.0 && git push origin v0.1.0`), the workflow in [`.github/workflows/release.yml`](../.github/workflows/release.yml) automatically:
1. Runs full analyzer and test checks.
2. Compiles Windows desktop `.zip` and Web PWA `.zip`.
3. Creates a new GitHub Release with direct download links.
