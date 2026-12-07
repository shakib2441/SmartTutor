# SmartTutor mobile app

## Firebase Phone Authentication setup

Student and Tutor registration use Firebase Phone Authentication. Email OTP
verification continues through the SmartTutor backend's Gmail SMTP flow.
Firebase client configuration belongs in the mobile app; Firebase Admin
service-account credentials belong only on the backend.

1. Create or select a Firebase project in the Firebase console.
2. In **Authentication → Sign-in method**, enable **Phone**. Configure
   authorized SMS regions, quotas, and billing as appropriate. Firebase phone
   SMS requires the Firebase Blaze (pay-as-you-go) plan and is subject to
   billing, quotas, and regional availability. Firebase Console test phone
   numbers can be used during development without live SMS.
3. Register an Android app with the exact package/application ID
   `com.example.mobile_app` (from `android/app/build.gradle.kts`). Add SHA-1 and
   SHA-256 signing fingerprints for the Android build you test.
4. Install FlutterFire CLI if needed and configure your project:

   ```powershell
   dart pub global activate flutterfire_cli
   flutterfire configure --project=YOUR_FIREBASE_PROJECT_ID
   ```

   Select the Android app (and any other platforms you intend to run). This
   creates Firebase client configuration, including Android's
   `google-services.json`; it belongs at `android/app/google-services.json`.
   The Android Google Services Gradle plugin is enabled. The app initializes
   Firebase using native platform configuration. Never put Firebase Admin
   credentials in the mobile app.
5. From `mobile_app`, fetch dependencies and run:

   ```powershell
   flutter pub get
   flutter run
   ```

Phone numbers are normalized to Bangladesh E.164 (`+880...`) before Firebase
verification. Users can enter the SMS code manually; Android can also complete
verification automatically where supported. Resending has a 60-second app
cooldown and is also subject to Firebase quotas.

Generated Firebase client configuration files are ignored by Git. Configure
the backend separately using `backend/README.md` and the Firebase Admin
environment variables documented in `backend/.env.example`. Real SMS delivery
requires a configured Firebase project and device; automated tests do not send
real SMS.
