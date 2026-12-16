package org.podavio.app

internal enum class DecodePace { FAST, NORMAL, QUIET }

/// Priorité du décodage d’analyse.
///
/// Un téléchargement garde la priorité normale. Pendant la lecture, même
/// d’un fichier déjà complet, le décodage reste discret. Au repos, les
/// cœurs rapides sont repris.
internal fun wantedDecodePace(downloading: Boolean, playing: Boolean): DecodePace {
    return when {
        downloading -> DecodePace.NORMAL
        playing -> DecodePace.QUIET
        else -> DecodePace.FAST
    }
}
