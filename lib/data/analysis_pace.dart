/// Rythme de l’analyse, lu par l’isolate sans importer le lecteur.
///
/// L’interface le met à jour. Pendant la lecture, l’isolate laisse le
/// cœur libre entre les blocs. L’écran d’analyse ouvert, au premier plan
/// et sans chaleur, ne fait que céder l’ordonnancement : l’utilisateur
/// attend le résultat. Le reste du temps, le calcul laisse vraiment
/// refroidir le téléphone.
enum AnalysisHeat { cool, warm, hot }

class AnalysisPace {
  static var playing = false;
  static var foreground = false;

  /// L’écran d’analyse est visible. Combiné au premier plan, l’utilisateur
  /// attend le résultat.
  static var waiting = false;

  /// Chaleur lue sur le téléphone. [AnalysisHeat.hot] suspend la file.
  static var heat = AnalysisHeat.cool;

  /// `play` pendant la lecture, `front` si l’écran d’analyse est ouvert
  /// et le téléphone est frais, sinon `rest`.
  static String get mode {
    if (playing) return 'play';
    if (waiting && foreground && heat == AnalysisHeat.cool) return 'front';
    return 'rest';
  }
}

/// Blanc entre deux épisodes quand personne ne regarde l’analyse.
Duration analysisRestGap = const Duration(seconds: 2);

/// Attente entre deux lectures de la température, le temps que ça redescende.
Duration analysisHeatPoll = const Duration(seconds: 5);

/// Pause avant l’épisode suivant.
///
/// [between] : un épisode vient de finir et la file n’est pas vide.
/// Trop chaud, on attend que ça redescende, même si l’écran est ouvert.
/// Sinon, l’écran d’analyse au premier plan enchaîne tout de suite.
Duration analysisGap({
  required bool between,
  required bool waiting,
  required bool foreground,
  required AnalysisHeat heat,
  Duration? rest,
  Duration? hold,
}) {
  if (heat == AnalysisHeat.hot) return hold ?? analysisHeatPoll;
  if (!between || (waiting && foreground)) return Duration.zero;
  return rest ?? analysisRestGap;
}

/// Page où l’utilisateur attend le résultat de l’analyse.
bool analysisScreenOpen(String path) {
  final clean = path.split('?').first;
  if (clean == '/analysis-settings' || clean == '/analysis-settings/kinds') {
    return true;
  }
  return clean.endsWith('/segments/analyses');
}

AnalysisHeat analysisHeatFromName(String? name) {
  switch (name) {
    case 'warm':
      return AnalysisHeat.warm;
    case 'hot':
      return AnalysisHeat.hot;
    default:
      return AnalysisHeat.cool;
  }
}
