# Madar Admin Android

Separate admin app for Madar (Supabase), like the FXMT admin model:
password-only sign-in verified server-side, fingerprint lock over the
saved session, immediate push for new money requests, approve/reject
reflected at once. Nothing administrative lives in the customer app,
and the admin has no customer account or profile.

- applicationId `com.compsaan.madar.admin`, displayed name إدارة Madar.
- Loads https://compsaan.github.io/MadarSupabase/admin.html
- `version.properties` is the single source of truth for the version.
- Built from the `compsaan/MadarInvest` repo, where the Madar signing
  secrets already live; the `build-madar-admin.yml` workflow there
  checks out this branch (`admin-app` in MadarSupabase), builds signed
  with the same Madar key (alias `madar`), and publishes
  `downloads/MadarAdmin-v<version>.apk` and `app-version-admin.json`
  on MadarInvest `main`, plus a release tagged `admin-v<version>`.
- Forced updates read `app-version-admin.json` (Pages, jsDelivr, raw);
  offline opens normally.
- Push needs a Firebase Android app registered for
  `com.compsaan.madar.admin` in project `madar-invest` and its
  `google-services.json` in `app/`. Until then the app builds and runs
  without push, and new-deposit alerts reach the owner through the
  Madar platform app on his phone (exactly once, never both).
- No signing material lives in this repo.
