import 'package:flutter_test/flutter_test.dart';
import 'package:anitube/core/models/stream_source.dart';
import 'package:anitube/core/services/hianime_scraper.dart';
import 'package:anitube/core/services/subtitle_service.dart';
import 'package:anitube/providers/player_provider.dart';

void main() {
  test('SubtitleService parseWebVTT test', () {
    const sampleVtt = '''WEBVTT

00:01.000 --> 00:03.500
<b>Beyond Journey's End</b>

00:05.200 --> 00:08.800
<i>Frieren the slayer</i>
''';

    final service = SubtitleService();
    final cues = service.parseWebVTT(sampleVtt);

    expect(cues.length, 2);
    expect(cues[0].text, "Beyond Journey's End");
    expect(cues[0].start, const Duration(seconds: 1));
    expect(cues[0].end, const Duration(seconds: 3, milliseconds: 500));
    expect(cues[0].isActiveAt(const Duration(seconds: 2)), isTrue);
    expect(cues[0].isActiveAt(const Duration(seconds: 4)), isFalse);

    expect(cues[1].text, "Frieren the slayer");
  });

  test('SubtitleService parses ASS dialogue cues cleanly', () {
    const sampleAss = '''[Script Info]
Title: Anime Dub CC
[Events]
Format: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text
Dialogue: 0,0:00:12.34,0:00:15.67,Default,,0,0,0,,{\\an8}Welcome to the Grand Line!
''';
    final service = SubtitleService();
    final cues = service.parseWebVTT(sampleAss);
    expect(cues.length, 1);
    expect(cues.first.text, 'Welcome to the Grand Line!');
    expect(cues.first.start, const Duration(seconds: 12, milliseconds: 340));
    expect(cues.first.end, const Duration(seconds: 15, milliseconds: 670));
  });

  test('Beta.cno, Gestdown (SubSearch), and CC.Edatribe parsers produce clean tracks', () {
    final cnoTracks = SubtitleService.parseBetaCnoSubsJson(
      '''
      {
        "files": [
          {"id": "ad-abc123", "lang": "en", "label": "English", "source": "Addic7ed", "release": "NF.WEBRip.1080p-EDITH"},
          {"id": "os-999", "lang": "es", "label": "Spanish", "source": "OpenSubtitles", "release": "WEB-DL"}
        ]
      }
      ''',
      subRef: 'tv/111110/1/1',
    );
    expect(cnoTracks.length, 2);
    expect(cnoTracks.first.provider, 'cno');
    expect(cnoTracks.first.file, 'https://beta.cno.to/screen/subs/tv/111110/1/1/en.vtt?file=ad-abc123');
    expect(cnoTracks.first.label, contains('English'));

    final showId = SubtitleService.pickGestdownShowId(
      '''
      {
        "shows": [
          {"id": "5Sy", "name": "One Piece"},
          {"id": "02uCJM", "name": "One Piece (2023)"}
        ]
      }
      ''',
      title: 'One Piece (2023)',
    );
    expect(showId, '02uCJM');

    final gestdownTracks = SubtitleService.parseGestdownListJson('''
      {
        "matchingSubtitles": [
          {
            "version": "NF.WEBRip.1080p-EDITH",
            "language": "English",
            "hearingImpaired": false,
            "downloadUri": "/subtitles/download/02uCRyfp"
          }
        ]
      }
    ''');
    expect(gestdownTracks.length, 1);
    expect(gestdownTracks.first.provider, 'gestdown');
    expect(gestdownTracks.first.file, 'https://api.gestdown.info/subtitles/download/02uCRyfp');

    final folder = SubtitleService.pickCcFolder(
      ['[0001]Teasing Master Takagi san', '[0010]Attack on Titan', '[M001]Your Name'],
      title: 'Attack on Titan',
    );
    expect(folder, '[0010]Attack on Titan');

    final ccTracks = SubtitleService.parseCcFilesJson(
      [
        {'name': 'Attack On Titan - 01.srt', 'type': 'file'},
        {'name': 'Attack On Titan - 02.srt', 'type': 'file'},
      ],
      baseDirUrl: 'https://cc.edatribe.com/files/TV%20series/%5B0010%5DAttack%20on%20Titan',
      episode: 2,
    );
    expect(ccTracks.length, 1);
    expect(ccTracks.first.provider, 'cc_edatribe');
    expect(ccTracks.first.file, endsWith('Attack%20On%20Titan%20-%2002.srt'));
  });

  test('PlayerProvider does not auto-select non-English tracks when English is missing', () {
    final tracks = [
      SubtitleTrack(label: 'Greek', file: 'https://cdn.test/greek.vtt', kind: 'captions', provider: 'builtin'),
      SubtitleTrack(label: 'German', file: 'https://cdn.test/german.vtt', kind: 'captions', provider: 'builtin'),
      SubtitleTrack(label: 'Hungarian', file: 'https://cdn.test/hun.vtt', kind: 'captions', provider: 'builtin'),
      SubtitleTrack(label: 'Korean', file: 'https://cdn.test/kor.vtt', kind: 'captions', provider: 'builtin'),
      SubtitleTrack(label: 'Polish', file: 'https://cdn.test/pol.vtt', kind: 'captions', provider: 'builtin'),
    ];

    expect(PlayerProvider.isEnglishSubtitleTrack(tracks[0]), isFalse);
    expect(PlayerProvider.isEnglishSubtitleTrack(tracks[1]), isFalse);
    expect(PlayerProvider.isEnglishSubtitleTrack(SubtitleTrack(label: 'French', file: 'f')), isFalse);
    expect(PlayerProvider.isEnglishSubtitleTrack(SubtitleTrack(label: 'Bengali', file: 'b')), isFalse);

    final player = PlayerProvider(HiAnimeScraper());
    expect(player.pickPreferredEnglishTrack(tracks), isNull);

    final withEnglish = [
      ...tracks,
      SubtitleTrack(label: 'English · Addic7ed [Forced]', file: 'https://cdn.test/en-f.vtt', provider: 'cno'),
      SubtitleTrack(label: 'English · Addic7ed', file: 'https://cdn.test/en.vtt', provider: 'cno'),
    ];
    final picked = player.pickPreferredEnglishTrack(withEnglish);
    expect(picked, isNotNull);
    expect(picked!.file, equals('https://cdn.test/en.vtt'));
    expect(PlayerProvider.isEnglishSubtitleTrack(SubtitleTrack(label: 'en-US', file: 'u')), isTrue);
  });
}
