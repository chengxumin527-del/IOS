# APK Analyzer

SwiftUI iOS app that reads an APK or IPA chosen from the Files app, on the device, and shows what is inside.

- APK: package name, version, SDK levels, permissions, components, file list, and decoded AndroidManifest.xml.
- IPA: detected by `Payload/<Name>.app/`, and shows the app name, bundle identifier, version and build, minimum OS version, device families, privacy usage descriptions (`NS*UsageDescription`), URL schemes, embedded frameworks, app extensions, and a file tree. XML and binary (`bplist00`) Info.plist files are both supported.

It only reads files the user picks. It does not list or extract apps installed on the phone.

The GitHub Actions workflow `.github/workflows/build-unsigned-ipa.yml` builds an unsigned IPA on a macOS runner. The IPA is not signed. 爱思助手 still needs to sign it with a free Apple ID before a non-jailbroken iPhone will install it.
