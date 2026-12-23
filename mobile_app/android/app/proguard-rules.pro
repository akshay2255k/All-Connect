# Keep All Connect Android native classes, callbacks & JNI bridges
-keep class com.appu.allconnect.mobile_app.** { *; }
-keepclassmembers class com.appu.allconnect.mobile_app.** { *; }
-keep class com.appu.allconnect.mobile_app.ScreenControlAccessibilityService { *; }
-keep class com.appu.allconnect.mobile_app.ClipboardAccessibilityService { *; }
-keep class com.appu.allconnect.mobile_app.KeepAliveService { *; }
-keep class com.appu.allconnect.mobile_app.VolumeBoosterEngine { *; }
-keep class com.appu.allconnect.mobile_app.NativeBridge { *; }

# Keep manifest-referenced Android components & FileProvider intact under R8
-keep class androidx.core.content.FileProvider { *; }
-keep class * extends android.app.Application { *; }
-keep class * extends android.app.Activity { *; }
-keep class * extends android.app.Service { *; }
-keep class * extends android.content.BroadcastReceiver { *; }
-keep class * extends android.accessibilityservice.AccessibilityService { *; }
-keep class * extends android.service.notification.NotificationListenerService { *; }

# Keep Flutter Engine & Plugin MethodChannels
-keep class io.flutter.app.** { *; }
-keep class io.flutter.plugin.** { *; }
-keep class io.flutter.view.** { *; }
-keep class io.flutter.embedding.** { *; }
-keepattributes *Annotation*,Signature,InnerClasses,EnclosingMethod

# Keep AndroidX Biometric & CryptoObject classes
-keep class androidx.biometric.** { *; }

# Keep Bluetooth hidden reflection calls (BluetoothHeadset / BluetoothA2dp / BluetoothAdapter)
-keepclassmembers class android.bluetooth.** { *; }
-dontwarn android.bluetooth.**

# Suppress optional Play Core deferred-components references in Flutter embedding
-dontwarn com.google.android.play.core.**

# Keep ML Kit Text Recognition
-keep class com.google.mlkit.** { *; }
-keep class com.google.android.gms.internal.mlkit_vision_text_common.** { *; }
-dontwarn com.google.mlkit.**
-dontwarn org.bouncycastle.**
