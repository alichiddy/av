# AV (built on v2rayNG)

- App name AV, package a.v. The internal code namespace stays com.v2ray.ang. It installs beside the real v2rayNG.
- Branches: master is an untouched copy of 2dust/v2rayNG. av is our work, and every push to it builds an APK. ci-logs holds build status and log tails written by the build script.
- Build: .github/workflows/av.yml is a thin wrapper. All build logic is in av/ci/run.sh (the GitHub connection used by Claude can edit that script but cannot edit workflow files).
- Signing: the AV key is in av/signing/av.p12.b64, kept in the source on purpose, so install AV APKs only from this repo's releases.
- Each build publishes a release named B<run number> with AV-B<run>.apk (arm64-v8a) and AV-B<run>-universal.apk.
- Changes against upstream: V2rayNG/app/build.gradle.kts (applicationId a.v, versionCode = 765 + run number) and V2rayNG/app/src/playstore/res (app name AV in every language, shortcuts target package a.v).
