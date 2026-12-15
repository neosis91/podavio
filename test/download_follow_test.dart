import 'package:flutter_test/flutter_test.dart';
import 'package:podavio/data/download_follow.dart';

void main() {
  test('an mp3 still downloading can be decoded alongside', () {
    expect(
      canFollowDownload(
        mimeType: 'audio/mpeg',
        url: 'https://example.com/show',
        received: followDownloadMinBytes,
        total: followDownloadMinBytes * 4,
      ),
      isTrue,
    );
    expect(
      canFollowDownload(
        mimeType: null,
        url: 'https://example.com/episode.mp3',
        received: followDownloadMinBytes + 1,
        total: followDownloadMinBytes * 8,
      ),
      isTrue,
    );
  });

  test('a finished file, a short prefix or another codec waits', () {
    expect(
      canFollowDownload(
        mimeType: 'audio/mpeg',
        url: 'https://example.com/a.mp3',
        received: 1000,
        total: followDownloadMinBytes * 4,
      ),
      isFalse,
    );
    expect(
      canFollowDownload(
        mimeType: 'audio/mpeg',
        url: 'https://example.com/a.mp3',
        received: followDownloadMinBytes * 4,
        total: followDownloadMinBytes * 4,
      ),
      isFalse,
    );
    expect(
      canFollowDownload(
        mimeType: 'audio/mp4',
        url: 'https://example.com/a.m4a',
        received: followDownloadMinBytes,
        total: followDownloadMinBytes * 4,
      ),
      isFalse,
    );
    expect(
      canFollowDownload(
        mimeType: null,
        url: 'https://example.com/audio',
        received: followDownloadMinBytes,
        total: followDownloadMinBytes * 4,
      ),
      isFalse,
    );
  });
}
