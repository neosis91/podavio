package org.podavio.app

import android.content.Context
import androidx.work.Constraints
import androidx.work.CoroutineWorker
import androidx.work.ExistingPeriodicWorkPolicy
import androidx.work.ExistingWorkPolicy
import androidx.work.NetworkType
import androidx.work.OneTimeWorkRequestBuilder
import androidx.work.PeriodicWorkRequestBuilder
import androidx.work.WorkManager
import androidx.work.WorkerParameters
import androidx.work.workDataOf
import java.util.concurrent.TimeUnit

class DownloadWorker(context: Context, params: WorkerParameters) : CoroutineWorker(context, params) {
    override suspend fun doWork(): Result {
        WearStore.init(applicationContext)
        val id = inputData.getLong(EPISODE_ID, 0)
        val episode = WearStore.db.episode(id) ?: return Result.failure()
        return try {
            WearStore.download(applicationContext, episode)
            Result.success()
        } catch (_: Exception) {
            Result.retry()
        }
    }

    companion object {
        const val EPISODE_ID = "episodeId"
    }
}

class RefreshWorker(context: Context, params: WorkerParameters) : CoroutineWorker(context, params) {
    override suspend fun doWork(): Result {
        WearStore.init(applicationContext)
        return try {
            WearStore.refreshAll()
            Result.success()
        } catch (_: Exception) {
            Result.retry()
        }
    }
}

object WearScheduler {
    fun ensureRefresh(context: Context) {
        val request =
            PeriodicWorkRequestBuilder<RefreshWorker>(6, TimeUnit.HOURS)
                .setConstraints(
                    Constraints.Builder().setRequiredNetworkType(NetworkType.CONNECTED).build(),
                )
                .build()
        WorkManager.getInstance(context).enqueueUniquePeriodicWork(
            "podavio-wear-refresh",
            ExistingPeriodicWorkPolicy.KEEP,
            request,
        )
    }

    fun download(context: Context, episodeId: Long) {
        val request =
            OneTimeWorkRequestBuilder<DownloadWorker>()
                .setInputData(workDataOf(DownloadWorker.EPISODE_ID to episodeId))
                .setConstraints(
                    Constraints.Builder().setRequiredNetworkType(NetworkType.UNMETERED).build(),
                )
                .build()
        WorkManager.getInstance(context).enqueueUniqueWork(
            "podavio-wear-download-$episodeId",
            ExistingWorkPolicy.KEEP,
            request,
        )
    }
}
