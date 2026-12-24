import 'package:flutter_test/flutter_test.dart';
import 'package:wei_video_toolbox/core/engine/process_runner.dart';
import 'package:wei_video_toolbox/core/fs/output_naming.dart';
import 'package:wei_video_toolbox/core/jobs/job_queue.dart';
import 'package:wei_video_toolbox/core/probe/media_probe.dart';
import 'package:wei_video_toolbox/core/update/update_service.dart';

void main() {
  group('output naming', () {
    test('collision adds numeric suffix, never overwrites', () {
      final existing = {'out/movie.mp4', 'out/movie (2).mp4'};
      final path = uniqueOutputPath(
        'out',
        'movie',
        'mp4',
        exists: (p) => existing.contains(p.replaceAll('\\', '/')),
      );
      expect(path.replaceAll('\\', '/'), 'out/movie (3).mp4');
    });

    test('format helpers', () {
      expect(formatBytes(1536), '1.5 KB');
      expect(formatBytes(null), '—');
      expect(formatDuration(3725), '1:02:05');
      expect(formatDuration(65), '1:05');
    });
  });

  group('progress parsing', () {
    test('ffmpeg out_time_ms', () {
      expect(ffmpegProgressFraction('out_time_ms=30000000', 60), 0.5);
      expect(ffmpegProgressFraction('frame=10', 60), isNull);
      expect(ffmpegProgressFraction('out_time_ms=999000000', 60), 1.0);
    });
    test('mkvmerge progress', () {
      expect(mkvmergeProgressFraction('Progress: 42%'), 0.42);
      expect(mkvmergeProgressFraction('done'), isNull);
    });
  });

  group('error classification', () {
    test('plain-language categories', () {
      expect(
        classifyEngineError('No space left on device', 1),
        EngineError.diskFull,
      );
      expect(
        classifyEngineError('Permission denied', 1),
        EngineError.permission,
      );
      expect(
        classifyEngineError('Could not find tag for codec truehd in stream', 1),
        EngineError.codecUnsupported,
      );
      expect(
        classifyEngineError('moov atom not found', 1),
        EngineError.fileDamaged,
      );
      expect(classifyEngineError('something else', 1), EngineError.unknown);
    });
  });

  group('ffprobe parsing', () {
    test('streams and format', () {
      final info = parseFfprobeJson('a.mkv', '''
      {"streams": [
        {"index": 0, "codec_type": "video", "codec_name": "hevc",
         "width": 3840, "height": 2160, "avg_frame_rate": "24000/1001",
         "disposition": {"default": 1, "forced": 0}, "tags": {}},
        {"index": 1, "codec_type": "audio", "codec_name": "aac",
         "channels": 6, "tags": {"language": "jpn", "title": "主音軌"}}
      ],
      "format": {"format_name": "matroska", "duration": "120.5",
                 "size": "1048576"}}
      ''');
      expect(info.tracks.length, 2);
      expect(info.firstVideo!.spec, contains('3840×2160'));
      expect(info.firstVideo!.fps, closeTo(23.976, 0.01));
      expect(info.tracks[1].language, 'jpn');
      expect(info.durationSeconds, 120.5);
    });
  });

  group('update version logic', () {
    ReleaseInfo rel(String version, bool preview) => ReleaseInfo(
      version: version,
      isPreview: preview,
      notes: '- x',
      publishedAt: DateTime(2026),
      assets: const {},
    );

    test('stable beats same-core preview', () {
      expect(compareVersions('0.1.0', '0.1.0-preview.9'), greaterThan(0));
      expect(
        compareVersions('0.1.0-preview.2', '0.1.0-preview.1'),
        greaterThan(0),
      );
      expect(compareVersions('0.2.0-preview.1', '0.1.0'), greaterThan(0));
    });

    test('channel filtering', () {
      final releases = [rel('0.2.0-preview.1', true), rel('0.1.1', false)];
      expect(
        pickUpdate(releases, UpdateChannel.stable, '0.1.0')!.version,
        '0.1.1',
      );
      expect(
        pickUpdate(releases, UpdateChannel.stableAndPreview, '0.1.0')!.version,
        '0.2.0-preview.1',
      );
      expect(pickUpdate(releases, UpdateChannel.stable, '0.1.1'), isNull);
    });

    test('same core: publish time decides, no downgrade to older stable', () {
      ReleaseInfo at(String version, bool preview, int day) => ReleaseInfo(
        version: version,
        isPreview: preview,
        notes: '- x',
        publishedAt: DateTime(2026, 1, day),
        assets: const {},
      );
      // Installed preview published after the stable: no offer.
      final olderStable = [
        at('0.1.0', false, 1),
        at('0.1.0-preview.3', true, 5),
      ];
      expect(
        pickUpdate(
          olderStable,
          UpdateChannel.stableAndPreview,
          '0.1.0-preview.3',
        ),
        isNull,
      );
      // Stable published after installed preview: offered.
      final newerStable = [
        at('0.1.0-preview.3', true, 1),
        at('0.1.0', false, 5),
      ];
      expect(
        pickUpdate(
          newerStable,
          UpdateChannel.stable,
          '0.1.0-preview.3',
        )!.version,
        '0.1.0',
      );
    });

    test('sha256sums parsing and asset picking', () {
      final sums = parseSha256Sums(
        '${'a' * 64}  WVT-0.1.0-setup.exe\n'
        '${'B' * 64} *WVT-0.1.0-windows-portable.zip\n',
      );
      expect(sums['WVT-0.1.0-setup.exe'], 'a' * 64);
      expect(sums['WVT-0.1.0-windows-portable.zip'], 'b' * 64);
      final assets = {
        'WVT-0.1.0-setup.exe': 'u1',
        'WVT-0.1.0-windows-portable.zip': 'u2',
      };
      expect(pickAsset(assets, portable: false), 'WVT-0.1.0-setup.exe');
      expect(
        pickAsset(assets, portable: true),
        'WVT-0.1.0-windows-portable.zip',
      );
    });
  });

  group('job queue', () {
    test('copy concurrency limit and failure isolation', () async {
      final queue = JobQueue(copyConcurrency: 2, encodeConcurrency: 1);
      var running = 0;
      var maxRunning = 0;
      Future<String?> work(JobContext ctx) async {
        running++;
        maxRunning = running > maxRunning ? running : maxRunning;
        await Future<void>.delayed(const Duration(milliseconds: 30));
        running--;
        return 'out';
      }

      final jobs = [
        for (var i = 0; i < 4; i++)
          queue.submit(title: 'j$i', kind: JobKind.copy, run: work),
        queue.submit(
          title: 'bad',
          kind: JobKind.copy,
          run: (ctx) async =>
              throw EngineException(EngineError.unknown, 'boom'),
        ),
      ];
      while (!jobs.every((j) => j.isFinished)) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(maxRunning, lessThanOrEqualTo(2));
      expect(jobs.where((j) => j.status == JobStatus.done).length, 4);
      expect(jobs.last.status, JobStatus.failed);
    });

    test('cancelling a queued job marks it cancelled', () async {
      final queue = JobQueue(copyConcurrency: 1);
      final first = queue.submit(
        title: 'first',
        kind: JobKind.copy,
        run: (ctx) async {
          await Future<void>.delayed(const Duration(milliseconds: 50));
          return null;
        },
      );
      final second = queue.submit(
        title: 'second',
        kind: JobKind.copy,
        run: (ctx) async => null,
      );
      await queue.cancelJob(second);
      expect(second.status, JobStatus.cancelled);
      while (!first.isFinished) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(first.status, JobStatus.done);
    });
  });
}
