@echo off
echo ===============================================================
echo   BUILD OPENKARAOKE PROTECTED RELEASE APK (ANTI-RE HARDENED)
echo ===============================================================
echo   - Dart AOT Obfuscation (--obfuscate)
echo   - Split Debug Symbols (--split-debug-info=build\symbols)
echo   - Android R8 Full Minification + Resource Shrinking
echo ===============================================================
flutter build apk --release --obfuscate --split-debug-info=build\symbols --target-platform android-arm64
if errorlevel 1 exit /b 1
copy /Y build\app\outputs\flutter-apk\app-release.apk "X:\05_AI_Studio_Outputs\Antigravity_Exports\OpenKaraoke-release-protected.apk"
echo.
echo [OK] Protected Release APK siap!
