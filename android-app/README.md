# BATZILO Android (Capacitor)

Capacitor wrapper around the existing static BATZILO web app in `../`
(`cricket_team_connect/`, `cricket_ai_white_green/`, `shared/`, `assets/`).
Backend remains the existing Supabase project — no service-role keys in the app.

## Build

Prereqs: Node 20+, JDK 21 (Capacitor 7 requires Java 21), Android SDK (platforms;android-35, build-tools;35.0.0).

```bash
npm install
npm run prepare:web   # copies the existing site into ./www
npm run icons         # regenerate launcher icons (after `npx cap add android`)
npx cap sync android
```

Debug APK:

```bash
cd android && ./gradlew assembleDebug
# android/app/build/outputs/apk/debug/app-debug.apk
```

Release APK (signed; keystore/passwords via env, never committed):

```bash
keytool -genkeypair -v -keystore release.keystore -alias batzilo \
  -keyalg RSA -keysize 2048 -validity 10000
export BATZILO_KEYSTORE=$PWD/release.keystore
export BATZILO_KEY_ALIAS=batzilo
export BATZILO_STORE_PASSWORD=...
export BATZILO_KEY_PASSWORD=...
npm run prepare:web && npm run icons && npx cap sync android
cd android && ./gradlew assembleRelease
# android/app/build/outputs/apk/release/app-release.apk
```

App ID: `com.batzilo.app` · App name: BATZILO · Splash: `#211832`.
