package org.podavio.app

internal enum class DecodePace { FAST, NORMAL, QUIET }

/// Chaleur du téléphone. Les valeurs suivent `PowerManager` :
/// 2 modéré, 3 sévère et au-dessus.
internal enum class AnalysisHeat { COOL, WARM, HOT }

internal fun heatOf(status: Int): AnalysisHeat {
    return when {
        status >= 3 -> AnalysisHeat.HOT
        status >= 2 -> AnalysisHeat.WARM
        else -> AnalysisHeat.COOL
    }
}

internal fun heatName(heat: AnalysisHeat): String {
    return when (heat) {
        AnalysisHeat.COOL -> "cool"
        AnalysisHeat.WARM -> "warm"
        AnalysisHeat.HOT -> "hot"
    }
}

/// Priorité du décodage d’analyse.
///
/// Un téléchargement garde la priorité normale tant que le téléphone
/// n’a pas chaud. Pendant la lecture, le décodage reste discret.
/// Les gros cœurs ne sont repris que si l’écran d’analyse est ouvert
/// et que la température est encore fraîche. Dès qu’elle monte, ou
/// que personne ne regarde, on laisse tous les cœurs à basse priorité.
internal fun wantedDecodePace(
    downloading: Boolean,
    playing: Boolean,
    waiting: Boolean,
    heat: AnalysisHeat,
): DecodePace {
    if (heat != AnalysisHeat.COOL) return DecodePace.QUIET
    if (playing && !downloading) return DecodePace.QUIET
    if (downloading) return DecodePace.NORMAL
    if (!waiting) return DecodePace.QUIET
    return DecodePace.FAST
}
