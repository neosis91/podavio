package org.podavio.app

/**
 * Relais historique de `updatePlaybackState`.
 * La montre lit désormais toute seule : le pont GitHub ne s’en sert plus.
 * Reste nul dans le build F-Droid.
 */
object WearPlaybackFanout {
    @Volatile
    var dispatch: ((Map<*, *>) -> Unit)? = null
}
