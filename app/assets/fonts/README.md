# Bundled fonts

Inter is bundled here so the app never fetches it from the network at runtime
(`GoogleFonts.config.allowRuntimeFetching = false` in `lib/main.dart`). Without
the bundled files, web shows a wider fallback font on first paint and tight
labels clip (e.g. the "Lost" filter chip → "Los").

## Populate (run once, from the `app/` folder)

```
powershell -ExecutionPolicy Bypass -File scripts\fetch_inter_fonts.ps1
flutter pub get
```

This downloads the official static Inter TTFs (OFL-licensed) with the exact
filenames `google_fonts` matches:

- `Inter-Regular.ttf`  (w400)
- `Inter-Medium.ttf`   (w500)
- `Inter-SemiBold.ttf` (w600)
- `Inter-Bold.ttf`     (w700)
- `Inter-ExtraBold.ttf`(w800)

They're safe to commit (public, OFL). This README also keeps the folder present
so `flutter` doesn't error on an empty asset directory before the fonts land.
