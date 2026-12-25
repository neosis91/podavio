import 'package:flutter_test/flutter_test.dart';
import 'package:podavio/core/description_cleaner.dart';
import 'package:podavio/core/format.dart';

void main() {
  const notes = 'Dans cet épisode, on parle de volcans.';

  String joined(List<ShowNotesSpan> spans) =>
      spans.map((span) => span.text).join();

  test('plainText retire le pied Acast en français', () {
    const html =
        '<p>$notes</p><hr><p>Hébergé par Acast. Visitez '
        '<a href="https://acast.com/privacy">acast.com/privacy</a> '
        'pour plus d’informations.</p>';
    expect(plainText(html), notes);
    expect(stripHostingFooter(html), isNot(contains('Acast')));
  });

  test('showNotesSpans retire Acast même si le lien s’appelle ici', () {
    const html =
        '<p>Voir <a href="https://example.com/notes">le site</a>.</p>'
        '<p>Hébergé par Acast. Visitez '
        '<a href="https://acast.com/privacy">ici</a>.</p>';
    final spans = showNotesSpans(html);
    expect(joined(spans), 'Voir le site.');
    expect(
      spans.any((span) => span.url == 'https://example.com/notes'),
      isTrue,
    );
    expect(
      spans.any((span) => span.url?.contains('acast.com') ?? false),
      isFalse,
    );
  });

  test('Acast anglais, allemand, espagnol, italien, suédois et japonais', () {
    const samples = <String, String>{
      'Hosted on Acast. See acast.com/privacy for more information.':
          'Show notes stay here.',
      'Gehostet von Acast. Weitere Informationen unter acast.com/privacy.':
          'Die Folgenbeschreibung bleibt.',
      'Alojado en Acast. Visita acast.com/privacy para más información.':
          'Las notas del episodio se quedan.',
      'Ospitato da Acast. Visita acast.com/privacy per maggiori informazioni.':
          'Le note della puntata restano.',
      'Hostad av Acast. Se acast.com/privacy för mer information.':
          'Avsnittsanteckningarna är kvar.',
      'Acastによってホストされています。詳細は acast.com/privacy をご覧ください。': 'エピソードの説明は残ります。',
    };

    samples.forEach((footer, body) {
      expect(plainText('$body\n\n$footer'), body);
      expect(plainText('<p>$body</p><p>$footer</p>'), body);
    });
  });

  test('Acast en URL nue, balise br et séparateur ---', () {
    expect(
      plainText('$notes<br><br>Hosted on Acast. See https://acast.com/privacy'),
      notes,
    );
    expect(
      plainText('$notes\n\n---\n\nHébergé par Acast. Voir acast.com/privacy'),
      notes,
    );
  });

  test('retire seulement la ligne Acast collée après un br', () {
    const html =
        '<p>$notes<br>Hébergé par Acast. Visitez acast.com/privacy</p>';
    expect(plainText(html), notes);
  });

  test('Audiomeans, Ausha, Megaphone, Simplecast, Art19, Omny, RedCircle, Spreaker', () {
    const cases = <String, String>{
      'Hébergé par Audiomeans. https://www.audiomeans.fr/politique-de-confidentialite':
          'Notes Audiomeans.',
      'Hébergé par Ausha. https://ausha.co/politique-de-confidentialite':
          'Notes Ausha FR.',
      'Hosted by Ausha. https://ausha.co/privacy-policy': 'Ausha EN notes.',
      'Learn more about your ad choices. Visit megaphone.fm/adchoices':
          'Megaphone notes.',
      'See podcastchoices.com/adchoices for your ad choices.':
          'Simplecast notes.',
      'Hosted by Art19. Privacy: https://art19.com/privacy': 'Art19 notes.',
      'Listener policy: https://omnystudio.com/policies/listener':
          'Omny notes.',
      'Hosted by RedCircle. https://redcircle.com/privacy': 'RedCircle notes.',
      'Distributed by Spreaker. https://www.spreaker.com/privacy':
          'Spreaker notes.',
    };

    cases.forEach((footer, body) {
      expect(plainText('<p>$body</p><p>$footer</p>'), body);
    });
  });

  test('repli texte sans URL de confidentialité', () {
    expect(
      plainText('Notes Buzzsprout.\n\nHosted by Buzzsprout'),
      'Notes Buzzsprout.',
    );
    expect(plainText('Notes Ausha.\n\nHébergé par Ausha'), 'Notes Ausha.');
    expect(
      plainText('Notes RedCircle.\n\nPowered by RedCircle'),
      'Notes RedCircle.',
    );
    expect(
      plainText('Notes ads.\n\nEn savoir plus sur vos choix publicitaires'),
      'Notes ads.',
    );
    expect(
      plainText('English notes.\n\nLearn more about your ad choices'),
      'English notes.',
    );
  });

  test('conserve une phrase éditoriale qui cite Acast ou Spotify', () {
    const editorial =
        'Today we talk about how Acast and Spotify changed podcasting.';
    expect(plainText(editorial), editorial);
    expect(plainText('<p>$editorial</p>'), editorial);
    expect(
      plainText('$editorial\n\nOn cite aussi Megaphone dans cet épisode.'),
      '$editorial\n\nOn cite aussi Megaphone dans cet épisode.',
    );
  });

  test('conserve les liens de soutien des créateurs', () {
    const html =
        '<p>$notes</p>'
        '<p>Soutenez-nous sur <a href="https://www.patreon.com/volcans">Patreon</a>, '
        '<a href="https://fr.tipeee.com/volcans">Tipeee</a> et '
        '<a href="https://plus.acast.com/s/volcans">Acast+</a>.</p>';
    expect(plainText(html), contains('Patreon'));
    expect(plainText(html), contains('Tipeee'));
    expect(plainText(html), contains('Acast+'));
    final spans = showNotesSpans(html);
    expect(
      spans.any((span) => span.url == 'https://www.patreon.com/volcans'),
      isTrue,
    );
    expect(
      spans.any((span) => span.url == 'https://plus.acast.com/s/volcans'),
      isTrue,
    );
  });

  test('ne vide pas une description trop longue pour être un pied de page', () {
    final long =
        '${List.filled(40, 'Un paragraphe éditorial assez long.').join(' ')} '
        'Acast est mentionné ici sans formule d’hébergement.';
    expect(plainText(long), long);
  });
}
