# Android release signing

Release APKs and app bundles are fail-closed: they are never signed with Android's debug key. Debug builds, tests, and lint do not require release credentials.

## Status — CONFIGURED (owner machine, 2026-07-20)

Signing is set up on the owner's machine: `app/android/key.properties` exists (gitignored) and
references the owner's existing **PKCS12 upload keystore** stored outside the repo. A release
build (`flutter build apk/appbundle --release`) signs correctly. Agents: do not read, print, or
regenerate the keystore/passwords, do not change the key alias, and do not weaken the
`validateReleaseSigning` guard. See the "Android Release Signing" gate in `AGENTS.md`.

## Owner setup

1. Locate the existing production/upload keystore in the owner's secret storage. Do not overwrite an existing Play upload or app-signing key.
2. Copy `app/android/key.properties.example` to `app/android/key.properties` on the trusted release machine.
3. Fill `storeFile`, `storePassword`, `keyAlias`, and `keyPassword`. Prefer an absolute `storeFile` outside the repository. On Windows, use forward slashes, for example `C:/secure/anvatrix-upload-keystore.jks`.
4. Keep both files out of source control and backups that are not approved for secrets. The repository ignores `key.properties`, `*.jks`, and `*.keystore` at every depth.

Do not paste any of these values into Gradle files, CI logs, chat, tickets, or screenshots.

## Validation and build

From `app/android`, validate the local owner configuration:

```powershell
.\gradlew.bat :app:validateReleaseSigning
```

Then build from `app` as usual:

```powershell
flutter build appbundle --release
```

If the properties file, any required value, or the referenced keystore is missing, the release build stops with an actionable `Android release signing is not configured` error. A wrong alias or password is rejected by Android's signing task without printing the secret.

For CI, materialize `app/android/key.properties` and the keystore from the approved secret manager only for the duration of the release job, then remove them in the job cleanup phase. Never base64-encode a keystore into a tracked repository file.
