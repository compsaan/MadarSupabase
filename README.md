# Madar Android

Native Kotlin shell for the Madar Supabase platform
(https://compsaan.github.io/MadarSupabase/), separate from the current
Madar app: applicationId `com.compsaan.madar.supabase`, displayed name
Madar, same Madar identity and icon.

- `version.properties` is the single source of truth for the app version.
- Two-part version (owner rule, 2027-01-02): starts at v1.14, the second
  number increments each release up to v1.49, then the first number
  increments and the second restarts (v2.0, v2.1, ... v2.49, v3.0) —
  a limit of 50 releases per major number. Updates stay automatic/forced.
- The app is built from the `compsaan/MadarInvest` repo, where the Madar
  signing secrets (`MADAR_KEYSTORE_B64`, `MADAR_PASSWORD_B64`) already
  live; the `build-madar-sb.yml` workflow there checks out this branch,
  builds signed with the same Madar key (alias `madar`), and publishes
  under SB-specific names that never touch the current app's files:
  `downloads/MadarSB-v<version>.apk` and `app-version-sb.json` on
  MadarInvest `main`, plus a GitHub release tagged `sb-v<version>`.
- Forced updates read `app-version-sb.json` from MadarInvest (Pages,
  then jsDelivr mirror, then raw GitHub), download automatically in the
  background (mirror first, GitHub release fallback), and only prompt
  to install when complete.
- No signing material lives in this repo.
- Push uses Firebase project `madar-invest`; `app/google-services.json`
  for package `com.compsaan.madar.supabase` must be added before push
  works. The app builds and runs without it.
