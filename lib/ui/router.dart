class AppRoutes {
  static const home = '/home';
  static const welcome = '/welcome';
  static const library = '/library';
  static const episodes = '/episodes';
  static const queue = '/queue';
  static const playlists = '/playlists';
  static const podcasts = '/podcasts';
  static const discover = '/discover';
  static const discoverMore = '/discover/more';
  static const discoverLanguages = '/discover-languages';
  static const preferences = '/preferences';
  static const sync = '/preferences/sync';
  static const webCompanion = '/preferences/web';
  static const webCompanionScan = '/preferences/web/scan';
  static const webCompanionDevice = '/preferences/web/device';
  static const favorites = '/favorites';
  static const history = '/history';
  static const downloads = '/downloads';
  static const cache = '/cache';
  static const appearance = '/appearance';
  static const languages = '/languages';
  static const interfaceLanguage = '/appearance/language';
  static const playback = '/playback';
  static const downloadSettings = '/download-settings';
  static const analysisSettings = '/analysis-settings';
  static const transcriptionSettings = '/transcription-settings';
  static const transcriptionManagement = '/transcription-management';
  static const skipKinds = '/analysis-settings/kinds';
  static const automaticDownloads = '/download-settings/automatic';
  static const network = '/network';
  static const eco = '/eco';
  static const notifications = '/notifications';
  static const activity = '/activity';
  static const about = '/about';
  static const nearbyShare = '/about/nearby-share';
  static const licenses = '/licenses';
  static const backupRestore = '/backup-restore';
  static const stats = '/stats';
  static const opmlImport = '/preferences/opml-import';
  static const player = '/player';

  static String podcast(int id) => '/podcasts/$id';

  static String podcastAbout(int id) => '/podcasts/$id/about';

  static String podcastSettings(int id) => '/podcasts/$id/settings';

  static String podcastSkipSegments(int id) =>
      '/podcasts/$id/settings/segments';

  static String podcastEpisodeAnalyses(int id, {int? episodeId}) {
    final path = '/podcasts/$id/settings/segments/analyses';
    if (episodeId == null) return path;
    return '$path?episode=$episodeId';
  }

  static String episode(int id) => '/episode/$id';

  static String playlist(int id) => '/playlists/$id';
}
