# APK Analyzer

SwiftUI iOS app that reads an APK on the device and shows the package name, version, SDK levels, permissions, components, file list, and decoded AndroidManifest.xml.

The GitHub Actions workflow `.github/workflows/build-unsigned-ipa.yml` builds an unsigned IPA on a macOS runner. The IPA is not signed. 爱思助手 still needs to sign it with a free Apple ID before a non-jailbroken iPhone will install it.
