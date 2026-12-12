# Meta OAuth native return — Android App Links and iOS Universal Links

Production currently cannot be accepted until these files are generated from
the real release signing identities and served by `crm.anvatrix.org`.

## 1. Collect owner-controlled identities

Android package: `com.anvatrix.aicrm`.

Android Release builds now fail closed while owner signing is absent; they never
fall back to the debug key. Before continuing, configure the owner-only
`app/android/key.properties` described in `docs/ANDROID-RELEASE-SIGNING.md` and
choose the actual distribution identity:

- **Google Play:** keep the upload keystore and passwords outside the repository,
  configure the Release bundle with that private upload key, enroll/confirm Play
  App Signing, and copy the SHA-256 from Play Console's **App signing key
  certificate** (not the upload-key certificate).
- **Direct/sideload:** configure the real release keystore outside the repository
  and extract the SHA-256 from that certificate.

Never add the debug fingerprint to production `assetlinks.json` as a workaround,
and never commit a keystore or its passwords.

Obtain the SHA-256 certificate fingerprint for every certificate that can sign
an installed production build (never the debug key). For Play Store installs,
use the **Play App Signing certificate**, not the upload-key certificate. For a
direct/sideload release, use the actual release-keystore certificate:

```bash
keytool -list -v -keystore /secure/path/release.jks -alias YOUR_RELEASE_ALIAS
```

iOS bundle: `com.anvatrix.anvatrixCrm`.

Read the prefix from the release app's signed `application-identifier`
entitlement. It is usually the 10-character Apple Team ID, but legacy accounts
can have a different App ID prefix. The repo does not contain this value and an
agent must never guess it. Enable Associated Domains for the explicit App ID
`com.anvatrix.anvatrixCrm`, then regenerate the provisioning profile.

## 2. Create files on the VPS

```bash
sudo install -d -m 755 /var/www/anvatrix/association
sudo nano /var/www/anvatrix/association/assetlinks.json
sudo nano /var/www/anvatrix/association/apple-app-site-association
sudo chmod 644 /var/www/anvatrix/association/assetlinks.json \
  /var/www/anvatrix/association/apple-app-site-association
```

`assetlinks.json` (replace the fingerprint; retain colon-separated uppercase
SHA-256). `sha256_cert_fingerprints` accepts multiple values, which is useful
when both Play-installed and directly distributed builds are supported:

```json
[
  {
    "relation": ["delegate_permission/common.handle_all_urls"],
    "target": {
      "namespace": "android_app",
      "package_name": "com.anvatrix.aicrm",
      "sha256_cert_fingerprints": [
        "REPLACE_WITH_PLAY_APP_SIGNING_SHA256",
        "REPLACE_WITH_DIRECT_RELEASE_SHA256_IF_USED"
      ]
    }
  }
]
```

`apple-app-site-association` (no `.json` suffix; use the signed App ID prefix,
not an assumed value):

```json
{
  "applinks": {
    "apps": [],
    "details": [
      {
        "appIDs": ["REPLACE_APP_ID_PREFIX.com.anvatrix.anvatrixCrm"],
        "components": [
          { "/": "/app/social/facebook-connect*", "comment": "Facebook OAuth return" },
          { "/": "/app/social/instagram-connect*", "comment": "Instagram OAuth return" }
        ]
      }
    ]
  }
}
```

The repository nginx file is an **HTTP bootstrap template**. Certbot rewrites the
installed site with the active `443 ssl` server, certificate paths, and the
HTTP-to-HTTPS redirect. After TLS exists, **do not copy the repository file over
the installed site**; that can remove the live certificate configuration.

Back up the active site, then merge only the three exact association
`location =` blocks from
`deploy/hostinger/nginx/crm.anvatrix.org.conf` into the active
`server_name crm.anvatrix.org` **HTTPS (`listen 443 ssl`) server**. Inspect the
effective configuration before reloading:

```bash
sudo cp -a /etc/nginx/sites-available/crm.anvatrix.org.conf \
  /etc/nginx/sites-available/crm.anvatrix.org.conf.before-meta-links
sudo nano /etc/nginx/sites-available/crm.anvatrix.org.conf
sudo nginx -T | less
sudo nginx -t
sudo systemctl reload nginx
```

The merged locations must keep `alias /var/www/anvatrix/association/...`,
`default_type application/json`, and must not fall through to Flutter's
`index.html`. A blind `cp` is safe only during the first HTTP-only bootstrap,
before Certbot has ever edited the installed site.

## 3. Verify before claiming mobile OAuth works

All commands must return `200`, `Content-Type: application/json`, and the JSON
body—never the Flutter `index.html`, a redirect, or a placeholder:

```bash
curl -i https://crm.anvatrix.org/.well-known/assetlinks.json
curl -i https://crm.anvatrix.org/.well-known/apple-app-site-association
curl -i https://crm.anvatrix.org/apple-app-site-association
```

Then validate Android with Google's Digital Asset Links API/Play Console and iOS
on a physical release-signed device. Reinstall after association/entitlement
changes because both platforms cache verification.
