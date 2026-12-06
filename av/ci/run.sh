#!/usr/bin/env bash
# AV build script. Called by .github/workflows/av.yml ("bash av/ci/run.sh").
# All build logic lives here, so it can be changed without touching the workflow file.
set -euo pipefail

WS="${GITHUB_WORKSPACE:?}"
RUN="${AV_RUN:?}"
LOGDIR="$RUNNER_TEMP/av-logs"
OUT="$RUNNER_TEMP/out"
mkdir -p "$LOGDIR" "$OUT"
cd "$WS"

# AV signing key (kept in the repo on purpose, see av/README.md)
KEY_FILE="$RUNNER_TEMP/av.p12"
KEY_ALIAS="av"
KEY_PASS="cc35a685b738f248a0235906"
KEY_FP="57:1D:13:09:61:39:28:4B:C5:26:D2:27:02:21:C1:67:93:25:F9:4D:12:DE:39:B8:5B:BD:C9:06:F9:71:F0:5C"
KEY_SHA256="571d13096139284bc526d2270221c1679325f94d12de39b85bbdc906f971f05c"

NDK_VER="30.0.16248370"
BT="$ANDROID_HOME/build-tools/37.0.0"

STEP="start"
STEPS=""
APK_URL=""

publish_status() {
  local code="$1"
  local result="success"
  if [ "$code" -ne 0 ]; then result="failure"; fi
  local W="$RUNNER_TEMP/cilogs"
  rm -rf "$W"
  local URL="https://x-access-token:${GH_TOKEN:-}@github.com/${GITHUB_REPOSITORY}.git"
  if git ls-remote --exit-code --heads "$URL" ci-logs > /dev/null 2>&1; then
    git clone -q --depth 1 --branch ci-logs "$URL" "$W"
  else
    mkdir -p "$W"
    (cd "$W" && git init -q && git checkout -q -b ci-logs && git remote add origin "$URL")
  fi
  cd "$W" || return 0
  git config user.name "AV CI"
  git config user.email "av-ci@users.noreply.github.com"
  rm -rf latest
  mkdir -p latest
  {
    echo "run: B${RUN}"
    echo "result: ${result}"
    if [ "$code" -ne 0 ]; then echo "failed_step: ${STEP}"; else echo "failed_step: none"; fi
    echo "steps_done:${STEPS}"
    echo "run_url: ${GITHUB_SERVER_URL}/${GITHUB_REPOSITORY}/actions/runs/${GITHUB_RUN_ID}"
    echo "branch: ${GITHUB_REF_NAME}"
    echo "commit: ${GITHUB_SHA}"
    echo "time_utc: $(date -u +%Y-%m-%dT%H:%M:%SZ)"
    if [ -n "$APK_URL" ]; then echo "apk_url: ${APK_URL}"; fi
  } > latest/status.txt
  for F in "$LOGDIR"/*.log; do
    [ -f "$F" ] || continue
    tail -n 150 "$F" > "latest/$(basename "$F" .log).tail.txt"
  done
  if [ -f "$LOGDIR/gradle-build.log" ]; then
    grep -nE '^e: |error:|FAILURE|What went wrong|Execution failed|BUILD (FAILED|SUCCESSFUL)' "$LOGDIR/gradle-build.log" | head -n 80 > latest/gradle-errors.txt || true
  fi
  git add -A
  git commit -q -m "AV CI B${RUN}: ${result}" || true
  git push -q origin ci-logs 2>&1 | tail -n 3 || true
}

finish() {
  local code=$?
  set +e
  publish_status "$code"
  exit "$code"
}
trap finish EXIT

phase() { STEP="$1"; echo "::group::$1"; }
endphase() { echo "::endgroup::"; STEPS="${STEPS} ${STEP}"; }

echo "AV build B${RUN}"

phase key
base64 -d av/signing/av.p12.b64 > "$KEY_FILE"
keytool -list -keystore "$KEY_FILE" -storepass "$KEY_PASS" 2>&1 | tee "$LOGDIR/key.log"
grep -qi "$KEY_FP" "$LOGDIR/key.log"
endphase

phase ndk
SDKM="$ANDROID_HOME/cmdline-tools/latest/bin/sdkmanager"
"$SDKM" --channel=0 --install "ndk;$NDK_VER" <<< "y" 2>&1 | tee "$LOGDIR/ndk.log"
export NDK_HOME="$ANDROID_HOME/ndk/$NDK_VER"
test -d "$NDK_HOME"
GRADLE_FILE="V2rayNG/app/build.gradle.kts"
sed -i "/^    namespace = \"com.v2ray.ang\"/a\\    ndkVersion = \"$NDK_VER\"" "$GRADLE_FILE"
grep -n "ndkVersion" "$GRADLE_FILE" | tee -a "$LOGDIR/ndk.log"
grep -q "ndkVersion = \"$NDK_VER\"" "$GRADLE_FILE"
endphase

phase hevtun
if [ -n "$(ls -A "$WS/libs" 2>/dev/null)" ]; then
  echo "libhevtun restored from cache" | tee "$LOGDIR/hevtun.log"
else
  bash compile-hevtun.sh 2>&1 | tee "$LOGDIR/hevtun.log"
fi
cp -r "$WS/libs" "$WS/V2rayNG/app"
endphase

phase aar
TAG_LIB=$(git -C AndroidLibXrayLite describe --tags --abbrev=0)
echo "AndroidLibXrayLite tag: $TAG_LIB" | tee "$LOGDIR/aar.log"
mkdir -p V2rayNG/app/libs
gh release download "$TAG_LIB" --repo 2dust/AndroidLibXrayLite --pattern libv2ray.aar --dir V2rayNG/app/libs --clobber 2>&1 | tee -a "$LOGDIR/aar.log"
ls -la V2rayNG/app/libs | tee -a "$LOGDIR/aar.log"
test -s V2rayNG/app/libs/libv2ray.aar
endphase

phase build
cd "$WS/V2rayNG"
echo "sdk.dir=${ANDROID_HOME}" > local.properties
chmod 755 gradlew
./gradlew licenseFdroidReleaseReport 2>&1 | tee "$LOGDIR/gradle-license.log"
./gradlew assemblePlaystoreRelease --stacktrace \
  -PAV_BUILD="$RUN" \
  -Pandroid.injected.signing.store.file="$KEY_FILE" \
  -Pandroid.injected.signing.store.type=pkcs12 \
  -Pandroid.injected.signing.store.password="$KEY_PASS" \
  -Pandroid.injected.signing.key.alias="$KEY_ALIAS" \
  -Pandroid.injected.signing.key.password="$KEY_PASS" \
  2>&1 | tee "$LOGDIR/gradle-build.log"
cd "$WS"
endphase

phase verify
APKDIR="$WS/V2rayNG/app/build/outputs/apk/playstore/release"
{ echo "== APK files =="; ls -la "$APKDIR"; } 2>&1 | tee "$LOGDIR/verify.log"
ARM=$(ls "$APKDIR"/*arm64-v8a*.apk | head -n 1)
UNI=$(ls "$APKDIR"/*universal*.apk | head -n 1)
for F in "$ARM" "$UNI"; do
  echo "== $(basename "$F") ==" | tee -a "$LOGDIR/verify.log"
  "$BT/aapt2" dump badging "$F" > "$RUNNER_TEMP/badging.txt"
  grep -E "^package:|^application-label:|^sdkVersion|^targetSdkVersion" "$RUNNER_TEMP/badging.txt" | tee -a "$LOGDIR/verify.log"
  if ! "$BT/apksigner" verify --verbose --print-certs "$F" > "$RUNNER_TEMP/sig.txt" 2>&1; then
    tee -a "$LOGDIR/verify.log" < "$RUNNER_TEMP/sig.txt"
    echo "SIGNATURE CHECK FAILED" | tee -a "$LOGDIR/verify.log"
    exit 1
  fi
  grep -E "^Verifies|^Verified using|^Number of signers|certificate SHA-256" "$RUNNER_TEMP/sig.txt" | tee -a "$LOGDIR/verify.log"
  grep -qi "$KEY_SHA256" "$RUNNER_TEMP/sig.txt" || { echo "WRONG SIGNING KEY" | tee -a "$LOGDIR/verify.log"; exit 1; }
  grep -q "^package: name='a.v' " "$RUNNER_TEMP/badging.txt" || { echo "WRONG PACKAGE" | tee -a "$LOGDIR/verify.log"; exit 1; }
  grep -q "^application-label:'AV'" "$RUNNER_TEMP/badging.txt" || { echo "WRONG APP NAME" | tee -a "$LOGDIR/verify.log"; grep "^application-label" "$RUNNER_TEMP/badging.txt" | tee -a "$LOGDIR/verify.log"; exit 1; }
  if grep -qE "^application-label[^:]*:'v2rayNG" "$RUNNER_TEMP/badging.txt"; then
    echo "OLD NAME STILL PRESENT IN SOME LANGUAGE" | tee -a "$LOGDIR/verify.log"
    grep "^application-label" "$RUNNER_TEMP/badging.txt" | tee -a "$LOGDIR/verify.log"
    exit 1
  fi
done
cp "$ARM" "$OUT/AV-B${RUN}.apk"
cp "$UNI" "$OUT/AV-B${RUN}-universal.apk"
ls -la "$OUT" | tee -a "$LOGDIR/verify.log"
echo "VERIFY OK" | tee -a "$LOGDIR/verify.log"
endphase

phase release
TAG="B${RUN}"
gh release delete "$TAG" --repo "$GITHUB_REPOSITORY" --yes --cleanup-tag > /dev/null 2>&1 || true
gh release create "$TAG" "$OUT/AV-B${RUN}.apk" "$OUT/AV-B${RUN}-universal.apk" \
  --repo "$GITHUB_REPOSITORY" --target "$GITHUB_SHA" --title "AV B${RUN}" \
  --notes "AV build B${RUN} from commit ${GITHUB_SHA::7}. Package a.v, signed with the AV key." 2>&1 | tee "$LOGDIR/release.log"
URL="https://github.com/${GITHUB_REPOSITORY}/releases/download/${TAG}/AV-B${RUN}.apk"
A=$(sha256sum "$OUT/AV-B${RUN}.apk" | cut -d' ' -f1)
OK=0
for i in 1 2 3 4 5 6; do
  sleep 8
  curl -sSL -o "$RUNNER_TEMP/dl.apk" -w "try $i http=%{http_code} bytes=%{size_download}\n" "$URL" 2>&1 | tee -a "$LOGDIR/release.log"
  B=$(sha256sum "$RUNNER_TEMP/dl.apk" | cut -d' ' -f1)
  if [ "$A" = "$B" ]; then OK=1; break; fi
done
echo "sha256 built=$A downloaded=$B" | tee -a "$LOGDIR/release.log"
[ "$OK" = 1 ]
APK_URL="$URL"
echo "LINK OK $URL" | tee -a "$LOGDIR/release.log"
endphase
