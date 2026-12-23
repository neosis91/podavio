package org.podavio.app

import android.Manifest
import android.app.RemoteInput
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.wear.input.RemoteInputIntentHelper
import kotlinx.coroutines.flow.MutableStateFlow

class MainActivity : ComponentActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        WearStore.init(this)
        WatchSync.install(this)
        PlaybackService.start(this)
        if (Build.VERSION.SDK_INT >= 33 &&
            checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) !=
            PackageManager.PERMISSION_GRANTED
        ) {
            requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), 1)
        }
        setContent { WearApp(onAddFeed = { launchFeedInput() }) }
    }

    private fun launchFeedInput() {
        val intent = RemoteInputIntentHelper.createActionRemoteInputIntent()
        val remoteInputs =
            listOf(
                RemoteInput.Builder(FEED_KEY)
                    .setLabel(getString(R.string.feed_url))
                    .build(),
            )
        RemoteInputIntentHelper.putRemoteInputsExtra(intent, remoteInputs)
        startActivityForResult(intent, REQUEST_FEED)
    }

    @Deprecated("Wear RemoteInput still returns through onActivityResult.")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode != REQUEST_FEED || resultCode != RESULT_OK || data == null) return
        val url = RemoteInput.getResultsFromIntent(data)?.getCharSequence(FEED_KEY)?.toString()?.trim()
        if (!url.isNullOrBlank()) pendingFeed.value = url
    }

    companion object {
        private const val REQUEST_FEED = 41
        private const val FEED_KEY = "feed"
        val pendingFeed = MutableStateFlow<String?>(null)
    }
}
