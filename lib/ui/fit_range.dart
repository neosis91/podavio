/// Ramène [value] entre [lower] et [upper].
///
/// [num.clamp] lève si [lower] dépasse [upper]. Ici, quand la place réelle
/// est plus petite que le minimum demandé, [value] reste dans cette place.
double fitRange(double value, double lower, double upper) {
  if (!(upper >= lower)) {
    if (!(upper > 0)) return 0;
    if (value < 0) return 0;
    return value > upper ? upper : value;
  }
  return value.clamp(lower, upper);
}

/// Largeur d’une carte « Continuer » sur une seule colonne.
/// 220 est le minimum lisible, mais une étagère plus étroite reste affichable.
double continueColumnWidth(double maxWidth) {
  return fitRange(maxWidth - 30, 220, maxWidth);
}

/// Course du lecteur, du mini-lecteur jusqu’au haut de l’écran.
double playerOpenTravel({
  required double height,
  required double bottomInset,
  required double miniHeight,
}) {
  return fitRange(height - bottomInset - miniHeight, 1, height);
}

/// Hauteur de la carte pendant l’ouverture. [progress] va de 0 à 1.
double playerCardHeight({
  required double progress,
  required double span,
  required double miniHeight,
}) {
  return fitRange(
    miniHeight + (span - miniHeight) * progress,
    miniHeight,
    span,
  );
}
