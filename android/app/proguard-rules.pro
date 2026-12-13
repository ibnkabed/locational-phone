# Release build: shrunk and obfuscated (the subscription check is harder to find and change).
-dontwarn org.osmdroid.**
-dontwarn org.bouncycastle.**
-keep class org.osmdroid.** { *; }
