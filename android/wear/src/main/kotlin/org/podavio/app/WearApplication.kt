package org.podavio.app

import android.app.Application

class WearApplication : Application() {
    override fun onCreate() {
        super.onCreate()
        WearStore.init(this)
        WatchSync.install(this)
        WearScheduler.ensureRefresh(this)
        PlaybackService.start(this)
    }
}
