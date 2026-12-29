# Madar Android

Native Kotlin shell for the Madar Supabase platform
(https://compsaan.github.io/MadarSupabase/), separate from the current
Madar app: applicationId `com.compsaan.madar.supabase`, displayed name
Madar, same Madar identity and icon.

- `version.properties` is the single source of truth for the app version.
- Forced updates read `app-version.json` from the MadarSupabase repo
  (Pages, then jsDelivr mirror, then raw GitHub), download automatically
  in the background (mirror first, GitHub release fallback), and only
  prompt to install when complete.
- Release signing comes from repository secrets `MADAR_SB_KEYSTORE_B64`
  and `MADAR_SB_PASSWORD_B64` (same signing key as Madar, alias `madar`),
  decoded by the workflow into `signing/` at build time. No signing
  material lives in this repo.
- Push uses Firebase project `madar-invest`; `app/google-services.json`
  for package `com.compsaan.madar.supabase` must be added before push
  works. The app builds and runs without it.
- The workflow publishes `downloads/Madar-v<version>.apk` and
  `app-version.json` / `platform-mirror.json` to `main`, plus a GitHub
  release `v<version>`.
