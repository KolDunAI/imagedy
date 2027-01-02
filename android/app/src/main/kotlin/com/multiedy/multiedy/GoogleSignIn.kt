package com.multiedy.multiedy

import android.app.Activity
import android.content.Intent
import android.content.IntentSender
import com.google.android.gms.auth.api.identity.AuthorizationRequest
import com.google.android.gms.auth.api.identity.AuthorizationResult
import com.google.android.gms.auth.api.identity.ClearTokenRequest
import com.google.android.gms.auth.api.identity.Identity
import com.google.android.gms.common.api.ApiException
import com.google.android.gms.common.api.CommonStatusCodes
import com.google.android.gms.common.api.Scope
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

/**
 * Access token for Google Drive (channel multiedy/google, lib/cloud/google_auth.dart).
 * Google knows the app by package and signature: Google Cloud needs an
 * Android client with the SHA-1 of the key that signs the APK.
 */
class GoogleSignIn(private val activity: Activity) {
    private var pending: MethodChannel.Result? = null

    fun attach(messenger: BinaryMessenger) {
        MethodChannel(messenger, "multiedy/google").setMethodCallHandler { call, result ->
            if (call.method != "token") {
                result.notImplemented()
                return@setMethodCallHandler
            }
            val interactive = call.argument<Boolean>("interactive") == true
            val stale = call.argument<String>("stale")
            if (stale == null) {
                authorize(interactive, result)
            } else {
                // Play services keep the token and would return the same one
                Identity.getAuthorizationClient(activity)
                    .clearToken(ClearTokenRequest.builder().setToken(stale).build())
                    .addOnCompleteListener { authorize(interactive, result) }
            }
        }
    }

    private fun authorize(interactive: Boolean, result: MethodChannel.Result) {
        val request = AuthorizationRequest.builder().setRequestedScopes(listOf(Scope(DRIVE_FILE))).build()
        Identity.getAuthorizationClient(activity).authorize(request)
            .addOnSuccessListener { r ->
                val consent = r.pendingIntent
                when {
                    !r.hasResolution() || consent == null -> finish(r, result)
                    !interactive -> result.error("consent", null, null)
                    else -> {
                        pending?.error("cancelled", null, null)
                        pending = result
                        try {
                            @Suppress("DEPRECATION")
                            activity.startIntentSenderForResult(consent.intentSender, REQUEST, null, 0, 0, 0)
                        } catch (e: IntentSender.SendIntentException) {
                            pending = null
                            result.error("failed", e.message, null)
                        }
                    }
                }
            }
            .addOnFailureListener { fail(it, result) }
    }

    /** true: the answer was for the Google sign-in. */
    fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?): Boolean {
        if (requestCode != REQUEST) return false
        val result = pending ?: return true
        pending = null
        if (resultCode != Activity.RESULT_OK && data == null) {
            result.error("cancelled", null, null)
            return true
        }
        try {
            finish(Identity.getAuthorizationClient(activity).getAuthorizationResultFromIntent(data), result)
        } catch (e: ApiException) {
            fail(e, result)
        }
        return true
    }

    private fun finish(r: AuthorizationResult, result: MethodChannel.Result) {
        val token = r.accessToken
        if (token == null || DRIVE_FILE !in r.grantedScopes) result.error("consent", null, null)
        else result.success(token)
    }

    private fun fail(e: Exception, result: MethodChannel.Result) {
        val code = when ((e as? ApiException)?.statusCode) {
            CommonStatusCodes.CANCELED -> "cancelled"
            CommonStatusCodes.DEVELOPER_ERROR -> "developer"
            CommonStatusCodes.NETWORK_ERROR -> "network"
            CommonStatusCodes.SIGN_IN_REQUIRED, CommonStatusCodes.RESOLUTION_REQUIRED -> "consent"
            else -> "failed"
        }
        result.error(code, e.message, null)
    }

    private companion object {
        const val REQUEST = 0x6753
        const val DRIVE_FILE = "https://www.googleapis.com/auth/drive.file"
    }
}
