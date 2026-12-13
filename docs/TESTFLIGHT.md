# Olson EBooks on TestFlight

## One-time setup for the owner

1. Confirm an active [Apple Developer Program membership](https://developer.apple.com/account/#/membership), copy the 10-character Team ID, and accept any pending agreements in [App Store Connect](https://appstoreconnect.apple.com/).
2. In [Certificates, Identifiers & Profiles → Identifiers](https://developer.apple.com/account/resources/identifiers/list), register the explicit App ID `org.olsonbooks.olsonEbooks` if it doesn't already exist. In [App Store Connect → Apps](https://appstoreconnect.apple.com/apps), create an app record if needed. Select **iOS** (covers both iPhone and iPad), enter **Olson EBooks**, choose the primary language and registered bundle ID, and enter a unique SKU such as `olson-ebooks-app`.
3. Create or reuse an [Apple Distribution certificate](https://developer.apple.com/account/resources/certificates/list) whose private key you have. Export the certificate **with its private key** from Keychain Access as a password-protected `.p12`. In [Profiles](https://developer.apple.com/account/resources/profiles/list), create a **Distribution → App Store Connect** profile for `org.olsonbooks.olsonEbooks` using that certificate and download the `.mobileprovision` file.
4. In [App Store Connect → Users and Access → Integrations → App Store Connect API](https://appstoreconnect.apple.com/access/integrations/api), create or reuse a team API key that can upload builds (for example, **App Manager**). Copy its Key ID and Issuer ID and download the `AuthKey_….p8` file. New private keys can only be downloaded once.
5. In [GitHub → Settings → Environments](https://github.com/jxolson/olson-ebooks-app/settings/environments), create the `testflight` environment. Under **Deployment branches and tags**, select **Selected branches and tags**, then add a **Branch** rule for `main` and a separate **Tag** rule for `v*`. Enable **Required reviewers** if you want an approval before upload and your plan supports it.
6. Add the following six **Environment secrets**:

   | Environment secret | Value |
   | --- | --- |
   | `IOS_DISTRIBUTION_CERTIFICATE_BASE64` | Base64 of the exported `.p12` |
   | `IOS_DISTRIBUTION_CERTIFICATE_PASSWORD` | Password used to export the `.p12` |
   | `IOS_APP_STORE_PROFILE_BASE64` | Base64 of the downloaded `.mobileprovision` |
   | `APP_STORE_CONNECT_KEY_ID` | Key ID from App Store Connect |
   | `APP_STORE_CONNECT_ISSUER_ID` | Issuer ID from App Store Connect |
   | `APP_STORE_CONNECT_PRIVATE_KEY` | Full `.p8` text, including the BEGIN/END lines |

   To copy a file as Base64 on macOS, run `base64 -i '/path/to/file' | tr -d '\n' | pbcopy`. Scope the secrets to `testflight`; don't commit the signing files or paste them into issues or chat.

   No **Environment variables** are required. The workflow defaults to `APPLE_TEAM_ID=G8CZ26555B` and `IOS_BUNDLE_ID=org.olsonbooks.olsonEbooks`. You can override either default in the `testflight` environment. `APPLE_TEAM_ID` must be the Developer Team ID, not the Issuer ID, and `IOS_BUNDLE_ID` must match the Runner bundle ID and provisioning profile.

## Upload a build

After the workflow is merged, open [Actions → TestFlight](https://github.com/jxolson/olson-ebooks-app/actions/workflows/testflight.yml), select **Run workflow** on `main`, and approve the pending deployment if you enabled required reviewers. Manual runs use the marketing version from `pubspec.yaml`; pushing a version tag such as `v1.0` or `v1.0.0` uploads the tagged commit with that marketing version. Tag a commit already on `main`; the workflow rejects release tags outside its history. The build number is the workflow run number and attempt (for example, `12.2`), so reruns get distinct build numbers. If that marketing version already has uploads with higher build numbers, use a new marketing version.

Once the upload succeeds, wait for Apple to process the build in **Apps → Olson EBooks → TestFlight → iOS**. Resolve any prompts there (such as export compliance) before assigning the build to a tester group. Uploading to TestFlight does not release the app on the App Store.

## Invite and install

- **Internal testers:** Create an **Internal Testing** group in the app's TestFlight tab, add the processed build, and invite eligible App Store Connect users with access to the app.
- **External testers:** Create an **External Testing** group, add the build and requested beta details, and submit for Beta App Review when prompted. Invite testers once the build is available to the group.
- On iPhone or iPad, install [TestFlight](https://apps.apple.com/app/testflight/id899247664), open the invitation, then accept it and tap **Install** next to Olson EBooks.
