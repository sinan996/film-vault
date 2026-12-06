# film-vault

FilmVault (Flutter) - Windows cloud build repository.

The app source is stored in bundle/src01.b64 - src03.b64 (base64 of a zip archive,
because this upload channel only supports text files). The GitHub Actions workflow
.github/workflows/build-windows.yml unpacks the bundle, restores all source files
including the app icon, then builds FilmVault for Windows and uploads the result
as the FilmVault-Windows artifact.
