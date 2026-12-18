import 'dart:convert';
import 'dart:typed_data';

/// Passage qu’on peut sauter dans un épisode.
enum SkipSegmentKind {
  intro,
  outro,
  sponsor,
  ad,
  jingle,
  sting,
  selfPromo,
  other,
}

/// D’où vient le passage.
enum SkipSegmentSource {
  /// Empreinte audio partagée entre épisodes du même podcast.
  fingerprint,

  /// Titre de chapitre qui ressemble à une pub ou un sponsor.
  chapter,

  /// Posé à la main dès le départ.
  manual,

  /// Virgule de réseau (pré-roll ou post-roll délimité par un sting).
  network,

  /// Détection de réseau dont le type ou les bornes ont été choisis.
  /// Elle saute encore avec les pubs, contrairement à un passage posé
  /// à la main dès le départ.
  networkEdited,
}

/// Une détection de réseau corrigée le reste. Tout autre passage choisi
/// à la main devient [SkipSegmentSource.manual].
SkipSegmentSource sourceAfterEdit(SkipSegmentSource source) {
  if (source == SkipSegmentSource.network ||
      source == SkipSegmentSource.networkEdited) {
    return SkipSegmentSource.networkEdited;
  }
  return SkipSegmentSource.manual;
}

/// L’analyse ne réécrit ni ne retire ces passages.
bool sourceIsProtected(SkipSegmentSource source) {
  return source == SkipSegmentSource.manual ||
      source == SkipSegmentSource.networkEdited;
}

/// Chapitre de contenu quand le podcast n’a pas donné de titre.
const episodeChapterLabel = 'Episode';

/// Couleur de barre SponsorBlock du type, en ARGB opaque.
///
/// La pub et le sponsor partagent le vert « sponsor ». L’intro, l’outro
/// et l’autopromo reprennent le type du même nom. Le jingle reprend
/// « music_offtopic », la virgule « interaction », le reste « filler ».
int skipKindArgb(SkipSegmentKind kind) {
  switch (kind) {
    case SkipSegmentKind.sponsor:
    case SkipSegmentKind.ad:
      return 0xFF00D400;
    case SkipSegmentKind.selfPromo:
      return 0xFFFFFF00;
    case SkipSegmentKind.intro:
      return 0xFF00FFFF;
    case SkipSegmentKind.outro:
      return 0xFF0202ED;
    case SkipSegmentKind.jingle:
      return 0xFFFF9900;
    case SkipSegmentKind.sting:
      return 0xFFCC00FF;
    case SkipSegmentKind.other:
      return 0xFF7300FF;
  }
}

/// Type affiché. Le sponsor reste distinct de la pub : leur portée diffère.
SkipSegmentKind shownSkipKind(SkipSegmentKind kind) => kind;

/// Pub identique : plusieurs fois, dans l’émission, chez cet hébergeur
/// et chez les autres.
bool spreadsToEveryPodcast(SkipSegmentKind kind) {
  return kind == SkipSegmentKind.ad;
}

/// Virgule : dans l’émission et sur les autres émissions du même hébergeur.
bool spreadsWithinNetwork(SkipSegmentKind kind) {
  return kind == SkipSegmentKind.sting;
}

/// Intro et outro : une seule occurrence par épisode, dans le podcast.
bool oncePerEpisode(SkipSegmentKind kind) {
  return kind == SkipSegmentKind.intro || kind == SkipSegmentKind.outro;
}

/// Le gabarit se cherche aussi hors de son podcast.
///
/// L’intro, l’outro, le jingle, l’autopromo, le sponsor et « autre »
/// restent dans l’émission. La virgule en sort vers le même hébergeur.
/// La pub identique va partout.
bool sharesAcrossPodcasts(SkipSegmentKind kind) {
  return spreadsToEveryPodcast(kind) || spreadsWithinNetwork(kind);
}

/// Phrase anglaise des endroits où [kind] est retrouvé.
///
/// Une virgule en cite deux, une pub trois. Les autres types restent
/// dans l’émission.
String skipKindReach(SkipSegmentKind kind) {
  if (spreadsToEveryPodcast(kind)) {
    return 'Several times in this show, on this host, and on other hosts';
  }
  if (spreadsWithinNetwork(kind)) {
    return 'In this show and on this host';
  }
  return 'In this show';
}

/// Type d’un titre stocké pour un passage détecté (clé anglaise).
///
/// `null` si le titre n’est pas une de ces clés.
SkipSegmentKind? skipKindForStoredLabel(String title) {
  if (title ==
      detectedChapterLabel(
        SkipSegmentKind.jingle,
        source: SkipSegmentSource.network,
      )) {
    return SkipSegmentKind.jingle;
  }
  for (final kind in SkipSegmentKind.values) {
    if (title == detectedChapterLabel(kind) || title == skipKindLabel(kind)) {
      return kind;
    }
  }
  return null;
}

/// Clé anglaise affichée pour [kind] (traduite par l’interface).
String skipKindLabel(SkipSegmentKind kind) {
  switch (kind) {
    case SkipSegmentKind.intro:
      return 'Intro start';
    case SkipSegmentKind.outro:
      return 'Outro end';
    case SkipSegmentKind.sponsor:
      return 'Sponsor';
    case SkipSegmentKind.ad:
      return 'Ad';
    case SkipSegmentKind.jingle:
      return 'Jingle';
    case SkipSegmentKind.sting:
      return 'Sting';
    case SkipSegmentKind.selfPromo:
      return 'Self-promo';
    case SkipSegmentKind.other:
      return 'Other';
  }
}

/// Clé anglaise du chapitre posé sur un passage détecté.
///
/// L’intro et l’outro ont ici un libellé court. Une virgule apprise
/// (jingle de source réseau) ne porte pas le même nom qu’un jingle.
String detectedChapterLabel(
  SkipSegmentKind kind, {
  SkipSegmentSource source = SkipSegmentSource.fingerprint,
}) {
  if (kind == SkipSegmentKind.jingle && source == SkipSegmentSource.network) {
    return 'Network sting';
  }
  switch (kind) {
    case SkipSegmentKind.intro:
      return 'Intro';
    case SkipSegmentKind.outro:
      return 'Outro';
    default:
      return skipKindLabel(kind);
  }
}

/// Liste JSON des noms d’enum (`["ad","sponsor"]`). Une valeur illisible
/// donne une liste vide.
List<SkipSegmentKind> decodeAutoSkipKinds(String raw) {
  try {
    final decoded = jsonDecode(raw);
    if (decoded is! List) return const [];
    final kinds = <SkipSegmentKind>[];
    for (final item in decoded) {
      if (item is! String) continue;
      for (final kind in SkipSegmentKind.values) {
        if (kind.name == item) {
          if (!kinds.contains(kind)) kinds.add(kind);
          break;
        }
      }
    }
    return kinds;
  } catch (_) {
    return const [];
  }
}

/// Encode [kinds] en JSON, sans doublon, dans l’ordre donné.
String encodeAutoSkipKinds(Iterable<SkipSegmentKind> kinds) {
  final names = <String>[];
  for (final kind in kinds) {
    if (!names.contains(kind.name)) names.add(kind.name);
  }
  return jsonEncode(names);
}

/// Blob little-endian des valeurs uint32 d’une empreinte Chromaprint.
Uint8List encodeFingerprint(List<int> values) {
  final data = Uint8List(values.length * 4);
  final view = ByteData.sublistView(data);
  for (var i = 0; i < values.length; i++) {
    view.setUint32(i * 4, values[i], Endian.little);
  }
  return data;
}

/// Inverse de [encodeFingerprint]. Les octets en trop (pas un multiple de 4)
/// sont ignorés.
List<int> decodeFingerprint(Uint8List data) {
  final view = ByteData.sublistView(data);
  final count = data.lengthInBytes ~/ 4;
  return [for (var i = 0; i < count; i++) view.getUint32(i * 4, Endian.little)];
}

/// Vrai pour un blob Chromaprint utilisable. Un blob qui commence par
/// `Olaf` vient de l’ancien détecteur : l’épisode est réempreinté, et le
/// gabarit est retaillé dans la nouvelle empreinte.
bool isChromaprintPrint(Uint8List data) {
  if (data.lengthInBytes < 32 || data.lengthInBytes % 4 != 0) return false;
  return !(data[0] == 0x4F &&
      data[1] == 0x6C &&
      data[2] == 0x61 &&
      data[3] == 0x66);
}

/// Bornes d’un passage avant et après correction à la main. Un passage
/// créé à la main n’a ni source ni bornes détectées.
class SegmentAnnotation {
  const SegmentAnnotation({
    required this.segmentId,
    required this.episodeId,
    required this.kind,
    required this.detectedSource,
    required this.detectedStartMs,
    required this.detectedEndMs,
    required this.correctedStartMs,
    required this.correctedEndMs,
  });

  final int segmentId;
  final int episodeId;
  final String kind;
  final String? detectedSource;
  final int? detectedStartMs;
  final int? detectedEndMs;
  final int correctedStartMs;
  final int correctedEndMs;
}
