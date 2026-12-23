import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:podavio/data/app_database.dart';
import 'package:podavio/data/chapter_loader.dart';
import 'package:podavio/data/models.dart';

void main() {
  test('ensureChapters ignore une base déjà fermée', () async {
    final database = AppDatabase(NativeDatabase.memory());
    final podcastId = (await database.saveFeed(
      const FeedDraft(
        feedUrl: 'https://example.com/feed.xml',
        title: 'Essai',
        author: 'Auteur',
        description: '',
        episodes: [
          EpisodeDraft(
            guid: 'ep-1',
            title: 'Premier',
            description: '',
            audioUrl: 'https://example.com/episode.mp3',
            chaptersUrl: 'https://example.com/chapters.json',
          ),
        ],
      ),
    )).podcastId;
    final episode = (await database.watchEpisodes(podcastId: podcastId).first)
        .single
        .episode;
    await database.close();

    await ChapterLoader(database).ensureChapters(episode.id);
  });
}
