# Panecho signing

Panecho releases are **ad-hoc signed**. They have no Developer ID signature
and are not notarized by Apple. No certificate, Apple ID or other secret is
used anywhere in the build.

## How a release is signed

`.github/workflows/panecho-verify-build.yml` does everything:

1. Build `cmux.app` with `CODE_SIGNING_ALLOWED=NO`.
2. Stage it as `Panecho.app` with `scripts/stage-panecho-app.sh`.
3. Sign it with `scripts/adhoc-sign-panecho-bundle.sh Panecho.app panecho.release.entitlements`.
   This must be the last change to the bundle.
4. Package `panecho-macos.zip` and `Panecho.dmg`, each with a `.sha256` file.
5. Check the signature again on the unzipped and the mounted copies.

The signing script signs inside out, deepest code first, never with `--deep`.
Every signature uses the hardened runtime. It never touches
`Contents/Resources/remote-daemons`, because `Info.plist` pins their SHA-256.

## Entitlements

Only unrestricted keys are allowed. A key that needs a Team ID or a
provisioning profile (`com.apple.application-identifier`,
`com.apple.developer.*`, `keychain-access-groups`,
`com.apple.security.application-groups`) makes AMFI kill the app at launch.
The script refuses to sign with such a key and checks every signed binary.

`com.apple.security.cs.disable-library-validation` must stay. With the
hardened runtime on, an ad-hoc app cannot load its own ad-hoc frameworks
without it.

## Publish a release

1. Run `panecho-verify-build` on `main`.
2. Download the artifact. It holds the zip, the dmg and both `.sha256` files.
3. `gh release create panecho-v<version> --latest` with those four files.

Users install with the commands at the top of `README.md`.

## Known limits of ad-hoc signing

- Every build has a new code hash, so macOS forgets privacy permissions
  (Accessibility, Full Disk Access, folders, camera, microphone) after each
  upgrade. `tccutil reset All io.panecho.app` clears stale grants.
- A browser download gets the quarantine mark, and macOS 15 and later then
  block the app. The README install commands use `curl`, which does not set it.
