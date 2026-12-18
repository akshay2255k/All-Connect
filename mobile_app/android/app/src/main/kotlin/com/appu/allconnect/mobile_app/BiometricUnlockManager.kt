package com.appu.allconnect.mobile_app

import android.os.Build
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyPermanentlyInvalidatedException
import android.security.keystore.KeyProperties
import android.util.Base64
import androidx.biometric.BiometricManager
import androidx.biometric.BiometricPrompt
import androidx.core.content.ContextCompat
import androidx.fragment.app.FragmentActivity
import java.security.KeyPairGenerator
import java.security.KeyStore
import java.security.PrivateKey
import java.security.Signature
import java.security.spec.ECGenParameterSpec

/**
 * Hardware-backed AndroidKeyStore ECDSA P-256 + BiometricPrompt.CryptoObject signer
 * for Zero-Trust Windows PC Boot & Lock Screen Unlock.
 */
object BiometricUnlockManager {

    private const val ANDROID_KEYSTORE = "AndroidKeyStore"
    private const val KEY_ALIAS = "all_connect_biometric_unlock_p256"

    fun ensureOrCreateKeyPair(reset: Boolean = false): Map<String, Any?> {
        return try {
            val ks = KeyStore.getInstance(ANDROID_KEYSTORE).apply { load(null) }
            if (reset && ks.containsAlias(KEY_ALIAS)) {
                ks.deleteEntry(KEY_ALIAS)
            }
            if (!ks.containsAlias(KEY_ALIAS)) {
                val kpg = KeyPairGenerator.getInstance(
                    KeyProperties.KEY_ALGORITHM_EC,
                    ANDROID_KEYSTORE
                )
                val builder = KeyGenParameterSpec.Builder(
                    KEY_ALIAS,
                    KeyProperties.PURPOSE_SIGN or KeyProperties.PURPOSE_VERIFY
                )
                    .setAlgorithmParameterSpec(ECGenParameterSpec("secp256r1"))
                    .setDigests(KeyProperties.DIGEST_SHA256)
                    .setUserAuthenticationRequired(true)

                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                    // Require live strong biometric authentication on EVERY single unlock (0s validity)
                    builder.setUserAuthenticationParameters(
                        0,
                        KeyProperties.AUTH_BIOMETRIC_STRONG
                    )
                } else {
                    @Suppress("DEPRECATION")
                    builder.setUserAuthenticationValidityDurationSeconds(-1)
                }

                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
                    builder.setInvalidatedByBiometricEnrollment(true)
                }

                kpg.initialize(builder.build())
                val kp = kpg.generateKeyPair()
                val spkiB64 = Base64.encodeToString(kp.public.encoded, Base64.NO_WRAP)
                mapOf("ok" to true, "public_key_spki_b64" to spkiB64)
            } else {
                val cert = ks.getCertificate(KEY_ALIAS)
                if (cert == null) {
                    ensureOrCreateKeyPair(reset = true)
                } else {
                    val spkiB64 = Base64.encodeToString(cert.publicKey.encoded, Base64.NO_WRAP)
                    mapOf("ok" to true, "public_key_spki_b64" to spkiB64)
                }
            }
        } catch (e: Exception) {
            mapOf("ok" to false, "error" to (e.message ?: "Keystore enrollment failed"))
        }
    }

    fun signChallenge(
        activity: FragmentActivity,
        challengeBytes: ByteArray,
        pcName: String,
        onDone: (Map<String, Any?>) -> Unit
    ) {
        val bioMgr = BiometricManager.from(activity)
        val canAuth = bioMgr.canAuthenticate(BiometricManager.Authenticators.BIOMETRIC_STRONG)
        if (canAuth != BiometricManager.BIOMETRIC_SUCCESS) {
            val msg = when (canAuth) {
                BiometricManager.BIOMETRIC_ERROR_NONE_ENROLLED ->
                    "No fingerprint enrolled on this phone"
                BiometricManager.BIOMETRIC_ERROR_NO_HARDWARE,
                BiometricManager.BIOMETRIC_ERROR_HW_UNAVAILABLE ->
                    "Strong biometric hardware unavailable"
                else -> "Biometric authentication unavailable ($canAuth)"
            }
            onDone(mapOf("ok" to false, "error" to msg))
            return
        }

        val signature: Signature = try {
            val ks = KeyStore.getInstance(ANDROID_KEYSTORE).apply { load(null) }
            val priv = ks.getKey(KEY_ALIAS, null) as? PrivateKey
            if (priv == null) {
                onDone(
                    mapOf(
                        "ok" to false,
                        "error" to "Unlock key not enrolled yet. Tap 'Enroll Phone' first."
                    )
                )
                return
            }
            Signature.getInstance("SHA256withECDSA").apply {
                initSign(priv)
            }
        } catch (_: KeyPermanentlyInvalidatedException) {
            try {
                KeyStore.getInstance(ANDROID_KEYSTORE).apply { load(null) }.deleteEntry(KEY_ALIAS)
            } catch (_: Exception) {
            }
            onDone(
                mapOf(
                    "ok" to false,
                    "error" to "Biometrics changed on phone — key invalidated. Please re-enroll."
                )
            )
            return
        } catch (e: Exception) {
            onDone(mapOf("ok" to false, "error" to (e.message ?: "Crypto init failed")))
            return
        }

        var finished = false
        val finishOnce = { payload: Map<String, Any?> ->
            if (!finished) {
                finished = true
                onDone(payload)
            }
        }

        val executor = ContextCompat.getMainExecutor(activity)
        val prompt = BiometricPrompt(
            activity,
            executor,
            object : BiometricPrompt.AuthenticationCallback() {
                override fun onAuthenticationSucceeded(result: BiometricPrompt.AuthenticationResult) {
                    try {
                        val sig = result.cryptoObject?.signature ?: signature
                        sig.update(challengeBytes)
                        val derSig = sig.sign()
                        val b64 = Base64.encodeToString(derSig, Base64.NO_WRAP)
                        finishOnce(mapOf("ok" to true, "signature_b64" to b64))
                    } catch (e: Exception) {
                        finishOnce(mapOf("ok" to false, "error" to "Sign error: ${e.message}"))
                    }
                }

                override fun onAuthenticationError(errorCode: Int, errString: CharSequence) {
                    finishOnce(mapOf("ok" to false, "error" to errString.toString()))
                }

                override fun onAuthenticationFailed() {
                    // System keeps prompt open until max tries or error callback
                }
            }
        )

        val info = BiometricPrompt.PromptInfo.Builder()
            .setTitle("Unlock ${pcName.ifBlank { "Windows PC" }}")
            .setSubtitle("Verify your fingerprint to sign unlock challenge")
            .setNegativeButtonText("Cancel")
            .setAllowedAuthenticators(BiometricManager.Authenticators.BIOMETRIC_STRONG)
            .build()

        try {
            prompt.authenticate(info, BiometricPrompt.CryptoObject(signature))
        } catch (e: Exception) {
            finishOnce(mapOf("ok" to false, "error" to (e.message ?: "Prompt failed")))
        }
    }

    fun hasEnrolledKey(): Boolean {
        return try {
            val ks = KeyStore.getInstance(ANDROID_KEYSTORE).apply { load(null) }
            ks.containsAlias(KEY_ALIAS) && ks.getCertificate(KEY_ALIAS) != null
        } catch (_: Exception) {
            false
        }
    }

    fun verifyBiometricOnly(
        activity: FragmentActivity,
        pcName: String,
        subtitle: String = "Verify your fingerprint to unlock your Windows PC",
        onDone: (Map<String, Any?>) -> Unit
    ) {
        val bioMgr = BiometricManager.from(activity)
        val authenticators =
            BiometricManager.Authenticators.BIOMETRIC_STRONG or
                BiometricManager.Authenticators.BIOMETRIC_WEAK
        val canAuth = bioMgr.canAuthenticate(authenticators)
        if (canAuth != BiometricManager.BIOMETRIC_SUCCESS) {
            val msg = when (canAuth) {
                BiometricManager.BIOMETRIC_ERROR_NONE_ENROLLED ->
                    "No fingerprint enrolled on this phone"
                BiometricManager.BIOMETRIC_ERROR_NO_HARDWARE,
                BiometricManager.BIOMETRIC_ERROR_HW_UNAVAILABLE ->
                    "Biometric hardware unavailable on this phone"
                else -> "Biometric authentication unavailable ($canAuth)"
            }
            onDone(mapOf("ok" to false, "error" to msg))
            return
        }

        var finished = false
        val finishOnce = { payload: Map<String, Any?> ->
            if (!finished) {
                finished = true
                onDone(payload)
            }
        }

        val executor = ContextCompat.getMainExecutor(activity)
        val prompt = BiometricPrompt(
            activity,
            executor,
            object : BiometricPrompt.AuthenticationCallback() {
                override fun onAuthenticationSucceeded(result: BiometricPrompt.AuthenticationResult) {
                    finishOnce(mapOf("ok" to true))
                }

                override fun onAuthenticationError(errorCode: Int, errString: CharSequence) {
                    finishOnce(mapOf("ok" to false, "error" to errString.toString()))
                }

                override fun onAuthenticationFailed() {
                    // System keeps prompt open until max tries or cancel
                }
            }
        )

        val info = BiometricPrompt.PromptInfo.Builder()
            .setTitle("Unlock ${pcName.ifBlank { "Windows PC" }}")
            .setSubtitle(subtitle)
            .setNegativeButtonText("Cancel")
            .setAllowedAuthenticators(authenticators)
            .build()

        try {
            prompt.authenticate(info)
        } catch (e: Exception) {
            finishOnce(mapOf("ok" to false, "error" to (e.message ?: "Prompt failed")))
        }
    }
}
