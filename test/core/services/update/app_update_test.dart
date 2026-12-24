import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:Kelivo/core/database/business_migration_engine.dart';
import 'package:Kelivo/core/database/business_startup_gate.dart';
import 'package:Kelivo/core/providers/update_provider.dart';
import 'package:Kelivo/core/services/update/update_manifest.dart';
import 'package:Kelivo/core/services/update/update_downloader.dart';
import 'package:Kelivo/core/services/update/update_installer.dart';
import 'package:Kelivo/core/services/update/update_source.dart';

import '../../../support/business_test_harness.dart';

final manifestJson = {
  'version': '1.3.7',
  'date': '2026-11-22',
  'notes': {
    'en': [
      {
        'title': 'New',
        'items': ['Groups'],
      },
    ],
    'zh': [
      {
        'items': ['分组'],
      },
    ],
  },
};
const releasePath = '/repos/h4rvey-g/kelivo/releases/latest';
const githubRelease = {
  'tag_name': 'v1.3.7',
  'draft': false,
  'prerelease': false,
  'published_at': '2026-11-22T00:00:00Z',
  'body': 'Groups',
};
final release = UpdateManifest.fromJson(manifestJson);
final urls = release.packageUrls(const UpdatePlatform(UpdateTarget.macos));

class _Adapter implements HttpClientAdapter {
  _Adapter(this.respond);
  final FutureOr<ResponseBody> Function(RequestOptions) respond;
  final requests = <RequestOptions>[];
  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? stream,
    Future<void>? cancel,
  ) async {
    requests.add(options);
    return respond(options);
  }

  @override
  void close({bool force = false}) {}
}

UpdateHttp _network(_Adapter adapter) =>
    UpdateHttp(Dio()..httpClientAdapter = adapter);
ResponseBody body(
  String text, [
  int code = 200,
  Map<String, List<String>> headers = const {},
]) => ResponseBody.fromString(text, code, headers: headers);

class _Installer extends UpdateInstaller {
  bool auto = true, handedOff = false;
  void Function()? preparing;
  @override
  Future<bool> canInstall(UpdatePlatform platform) async => auto;
  @override
  Future<bool> handoff(
    UpdatePlatform platform,
    File package,
    String version, {
    required bool Function() mayRestart,
  }) async {
    preparing?.call();
    return handedOff = mayRestart();
  }
}

class _LinuxInstaller extends UpdateInstaller {
  File? opened;
  Uri? link;
  bool canOpenPackage = true;
  bool canOpenLink = true;
  ProcessException? launchError;
  @override
  Future<bool> openPackage(File package) async {
    opened = package;
    if (launchError case final error?) throw error;
    return canOpenPackage;
  }

  @override
  Future<bool> openLink(Uri url) async {
    link = url;
    return canOpenLink;
  }
}

class _LockedPartial extends UpdateDownloader {
  _LockedPartial(super.http, {required super.cacheRoot});
  @override
  Future<void> discardPartial(File file) async =>
      throw const FileSystemException('File is in use');
}

class _LockedPackage extends UpdateDownloader {
  _LockedPackage(super.http, {required super.cacheRoot});
  bool locked = true;
  @override
  Future<void> removePackage(File file, {bool mustRemove = false}) async {
    if (locked && mustRemove) {
      throw const FileSystemException('Update package is locked');
    }
    await super.removePackage(file, mustRemove: mustRemove);
  }
}

UpdateProvider _portableUpdate(
  UpdateHttp http,
  Directory directory, {
  UpdateInstaller? installer,
  UpdateDownloader? downloader,
}) => UpdateProvider(
  source: UpdateSource(http),
  quit: () async {},
  downloader:
      downloader ?? UpdateDownloader(http, cacheRoot: () async => directory),
  installer: installer ?? _Installer(),
  detectPlatform: () async =>
      const UpdatePlatform(UpdateTarget.windowsPortable),
);

void version(String value) => PackageInfo.setMockInitialValues(
  appName: 'Kelivo',
  packageName: 'kelivo',
  version: value,
  buildNumber: '88',
  buildSignature: '',
);
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'public manifest round trip, optional section titles and numeric versions',
    () {
      final copy = UpdateManifest.fromJson(release.toJson());
      expect(copy.notes['zh']!.single.title, isNull);
      expect(copy.notes['en']!.single.items, ['Groups']);
      expect(
        UpdateManifest.compareVersions('1.10.0', '1.9.99'),
        greaterThan(0),
      );
      expect(UpdateManifest.compareVersions('1.3', '1.3.0'), 0);
      for (final bad in ['1.3.8/elsewhere', 'beta', '1.3.7+99', '-1.2.3']) {
        expect(
          () => UpdateManifest.fromJson({...manifestJson, 'version': bad}),
          throwsFormatException,
        );
      }
      expect(
        () => UpdateManifest.fromJson({'latest': manifestJson}),
        throwsFormatException,
      );
      expect(
        () => UpdateManifest.fromJson({...manifestJson, 'tag': 'v1.3.8'}),
        throwsFormatException,
      );
    },
  );
  test(
    'selects native assets, desktop renderer, CPU, and external destinations',
    () {
      expect(
        release.filename(
          const UpdatePlatform(UpdateTarget.macos, noImpeller: true),
        ),
        'Kelivo_macos_1.3.7-NoImpeller.dmg',
      );
      expect(
        release.filename(const UpdatePlatform(UpdateTarget.windowsSetup)),
        'Kelivo_windows_1.3.7_setup.exe',
      );
      expect(
        release.filename(
          const UpdatePlatform(UpdateTarget.windowsPortable, noImpeller: true),
        ),
        'Kelivo_windows_1.3.7-NoImpeller.zip',
      );
      for (final abi in ['arm64-v8a', 'armeabi-v7a', 'x86_64']) {
        expect(
          release.filename(UpdatePlatform(UpdateTarget.android, arch: abi)),
          'Kelivo_android_1.3.7_$abi.apk',
        );
      }
      for (final arch in ['x86_64', 'aarch64']) {
        expect(
          release.filename(
            UpdatePlatform(
              UpdateTarget.linuxAppImage,
              arch: arch,
              noImpeller: true,
            ),
          ),
          'Kelivo-1.3.7-NoImpeller-$arch.AppImage',
        );
      }
      expect(
        release.filename(const UpdatePlatform(UpdateTarget.releasePage)),
        isNull,
      );
      expect(
        urls.single.toString(),
        'https://github.com/h4rvey-g/kelivo/releases/download/v1.3.7/Kelivo_macos_1.3.7.dmg',
      );
      expect(urls.first.pathSegments.last, 'Kelivo_macos_1.3.7.dmg');
    },
  );
  test(
    'GitHub checks use only stable releases and skip installed versions',
    () async {
      final adapter = _Adapter((o) {
        expect(o.uri.toString(), 'https://api.github.com$releasePath');
        return body(jsonEncode(githubRelease));
      });
      final source = UpdateSource(_network(adapter));
      final info = (await source.check('1.3.5')).available!;
      expect(info.version, '1.3.7');
      expect(info.notes['en']!.single.items, ['Groups']);
      for (final bad in [
        {'draft': true},
        {'prerelease': true},
        {'tag_name': 'v1.3.8/other'},
      ]) {
        expect(
          () => UpdateManifest.fromGitHub({...githubRelease, ...bad}),
          throwsFormatException,
        );
      }
      final count = adapter.requests.length;
      final same = await source.check('1.3.7');
      expect(same.available, isNull);
      expect(same.current!.version, '1.3.7');
      expect(adapter.requests.length, count + 1);
    },
  );
  test('manual check uses the exact tag of a bare GitHub release', () async {
    SharedPreferences.setMockInitialValues({});
    version('0.3.4');
    final package = Uri.parse(
      'https://github.com/h4rvey-g/kelivo/releases/download/0.3.5/Kelivo_macos_0.3.5.dmg',
    );
    final http = _network(
      _Adapter((o) {
        if (o.uri.path == releasePath) {
          return body(jsonEncode({...githubRelease, 'tag_name': '0.3.5'}));
        }
        expect(o.method, 'HEAD');
        expect(o.uri, package);
        return body('', 200, {
          'content-length': ['12'],
        });
      }),
    );
    final update = UpdateProvider(
      source: UpdateSource(http),
      detectPlatform: () async => const UpdatePlatform(UpdateTarget.macos),
    );
    addTearDown(update.dispose);
    await update.checkForUpdates(manual: true);

    expect(update.check, UpdateCheck.found);
    expect(update.total, 12);
    final saved = UpdateManifest.fromJson(update.release!.toJson());
    expect(saved.version, '0.3.5');
    expect(saved.releasePage.path, '/h4rvey-g/kelivo/releases/tag/0.3.5');
    expect(saved.packageUrls(update.platform), [package]);
  });
  test(
    'HEAD follows secure redirects, falls back for missing mirrored assets, rejects missing size',
    () async {
      final adapter = _Adapter(
        (o) => switch (o.uri.host) {
          'mirror.example' => body('', 404),
          'github.com' => body('', 302, {
            'location': ['https://cdn.example/file'],
          }),
          _ => body('', 200, {
            'content-length': ['12'],
          }),
        },
      );
      expect(
        await UpdateSource(
          _network(adapter),
        ).packageSize([Uri.https('mirror.example', '/missing'), ...urls]),
        12,
      );
      expect(adapter.requests.map((o) => o.method), ['HEAD', 'HEAD', 'HEAD']);
      expect(
        UpdateSource(_network(_Adapter((_) => body('')))).packageSize(urls),
        throwsA(isA<HttpException>()),
      );
      expect(
        UpdateSource(
          _network(
            _Adapter(
              (_) => body('', 302, {
                'location': ['http://cdn.example/file'],
              }),
            ),
          ),
        ).packageSize(urls),
        throwsFormatException,
      );
    },
  );

  group('Sparkle', () {
    const channel = MethodChannel('com.psyche.kelivo/sparkle_update');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    late UpdateProvider update;
    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      version('1.3.6');
      final http = _network(
        _Adapter((o) {
          if (o.uri.path == releasePath) return body(jsonEncode(githubRelease));
          expect(o.method, 'HEAD');
          expect(o.uri, urls.single);
          return body('', 200, {
            'content-length': ['6'],
          });
        }),
      );
      update = UpdateProvider(
        source: UpdateSource(http),
        downloader: UpdateDownloader(
          http,
          cacheRoot: () async => fail('Sparkle owns the DMG'),
        ),
        detectPlatform: () async => const UpdatePlatform(UpdateTarget.macos),
        quit: () async => fail('Sparkle owns the relaunch'),
      );
      await update.checkForUpdates();
      expect(update.phase, UpdatePhase.available);
    });
    tearDown(() {
      update.dispose();
      messenger.setMockMethodCallHandler(channel, null);
    });

    test('downloads once and waits for replies before installing', () async {
      final calls = <String>[];
      final ready = Completer<void>();
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call.method);
        if (call.method == 'downloadUpdate') {
          expect(call.arguments, {'expectedVersion': '1.3.7'});
          await ready.future;
        }
        return null;
      });
      final downloading = update.download();
      await update.download();
      await messenger.handlePlatformMessage(
        channel.name,
        channel.codec.encodeMethodCall(
          const MethodCall('progress', {
            'phase': 'downloading',
            'receivedBytes': 3,
          }),
        ),
        null,
      );
      expect(update.progress, .5);
      ready.complete();
      await downloading;
      expect(update.phase, UpdatePhase.ready);
      update.activeReplyCount = () => 1;
      await update.install();
      expect(calls, ['downloadUpdate']);
      await update.install(interruptReplies: true);
      expect(calls, ['downloadUpdate', 'installUpdate']);
    });

    test(
      'cancellation and verification failures never open an unsigned file',
      () async {
        final pending = Completer<void>();
        messenger.setMockMethodCallHandler(channel, (call) async {
          if (call.method == 'cancelDownload') {
            pending.complete();
            return null;
          }
          expect(call.method, 'downloadUpdate');
          await pending.future;
          throw PlatformException(code: 'update_failed');
        });
        final downloading = update.download();
        await update.cancelDownload();
        await downloading;
        expect(update.phase, UpdatePhase.available);
        await update.download();
        await update.install();
        expect(update.phase, UpdatePhase.failed);
      },
    );
  });

  late Directory temp;
  late File file, part;
  setUp(() async {
    temp = await Directory.systemTemp.createTemp('kelivo-update-test-');
    file = File('${temp.path}/update.apk');
    part = File('${file.path}.part');
  });
  tearDown(() async => temp.delete(recursive: true));
  Future<File> fetch(
    _Adapter adapter, {
    CancelToken? cancel,
    void Function(int)? progress,
  }) => UpdateDownloader(_network(adapter)).download(
    urls: [Uri.https('mirror.example', '/package'), ...urls],
    file: file,
    total: 6,
    cancel: cancel ?? CancelToken(),
    onProgress: progress ?? (_) {},
  );
  test(
    'interruption retains bytes and valid range resumes without duplication',
    () async {
      await expectLater(
        fetch(_Adapter((_) => body('abc'))),
        throwsFormatException,
      );
      expect(await file.exists(), false);
      expect(await part.readAsString(), 'abc');
      final resume = _Adapter((o) {
        expect(o.headers['range'], 'bytes=3-');
        return body('def', 206, {
          'content-range': ['bytes 3-5/6'],
          'content-length': ['3'],
        });
      });
      expect(await (await fetch(resume)).readAsString(), 'abcdef');
      expect(await part.exists(), false);
    },
  );
  test(
    'a 200 ignoring Range truncates the partial; a 416 retries without Range',
    () async {
      for (final rejected in [false, true]) {
        await part.writeAsString('old');
        final a = _Adapter(
          (o) => rejected && o.headers.containsKey('range')
              ? body('', 416)
              : body('abcdef'),
        );
        await fetch(a);
        expect(await file.readAsString(), 'abcdef');
        expect(a.requests.length, rejected ? 2 : 1);
        await file.delete();
      }
    },
  );
  test(
    'wrong ranges, lengths and oversized bodies never promote the partial',
    () async {
      for (final response in [
        body('def', 206, {
          'content-range': ['bytes 1-3/6'],
        }),
        body('def', 206, {
          'content-range': ['bytes 3-5/8'],
        }),
        body('abcdef', 200, {
          'content-length': ['2'],
        }),
        body('abcdefg'),
      ]) {
        await part.writeAsString('abc');
        await expectLater(fetch(_Adapter((_) => response)), throwsA(anything));
        expect(await file.exists(), false);
      }
    },
  );
  test('mirror HTML fallback applies to GET and preserves Range', () async {
    await part.writeAsString('abc');
    final a = _Adapter(
      (o) => o.uri.host == 'mirror.example'
          ? body('unavailable', 200, {
              'content-type': ['text/html'],
            })
          : body('def', 206, {
              'content-range': ['bytes 3-5/6'],
            }),
    );
    expect(await (await fetch(a)).readAsString(), 'abcdef');
    expect(a.requests.last.headers['range'], 'bytes=3-');
  });
  test(
    'provider checks without downloading, restores offline, guards restart, and consumes successful update once',
    () async {
      final business = await createBusinessTestHarness();
      version('1.3.6');
      final a = _Adapter(
        (o) => o.uri.path == releasePath
            ? body(jsonEncode(githubRelease))
            : o.method == 'HEAD'
            ? body('', 200, {
                'content-length': ['6'],
              })
            : body('abcdef'),
      );
      final http = _network(a);
      final installer = _Installer();
      var quits = 0;
      UpdateProvider provider() => UpdateProvider(
        source: UpdateSource(http),
        downloader: UpdateDownloader(http, cacheRoot: () async => temp),
        installer: installer,
        detectPlatform: () async =>
            const UpdatePlatform(UpdateTarget.windowsPortable),
        quit: () async {
          quits++;
        },
      );
      Future<UpdateProvider> launch() async {
        await BusinessStartupGate.migrateAndLoad(
          repository: business.repository,
          legacyPreferences:
              await SharedPreferencesLegacyBusinessPreferences.open(),
        );
        final update = provider();
        await update.initialize();
        return update;
      }

      final first = await launch();
      await first.checkForUpdates();
      expect(first.phase, UpdatePhase.available);
      expect(a.requests.map((o) => o.method), ['GET', 'HEAD']);
      await first.skip();
      await first.checkForUpdates();
      expect(first.visible, false);
      await first.checkForUpdates(manual: true);
      expect(first.visible, true);
      await first.download();
      expect(first.phase, UpdatePhase.ready);
      first.dispose();
      final count = a.requests.length;
      final second = await launch();
      expect(second.phase, UpdatePhase.ready);
      expect(a.requests.length, count);
      var replies = 1;
      second.activeReplyCount = () => replies;
      await second.install();
      expect(quits, 0);
      expect(installer.handedOff, false);
      replies = 0;
      installer.preparing = () {
        replies = 1;
      };
      await second.install();
      expect(second.phase, UpdatePhase.ready);
      expect(quits, 0);
      await second.install(interruptReplies: true);
      expect(quits, 1);
      expect(installer.handedOff, true);
      second.dispose();
      version('1.3.7');
      final updated = await launch();
      expect(updated.installed!.version, '1.3.7');
      expect(updated.previousVersion, '1.3.6');
      expect(
        await (await updated.downloader.package(
          release.filename(updated.platform)!,
        )).exists(),
        false,
      );
      updated.dispose();
      final again = await launch();
      expect(
        again.installed!.toJson(),
        UpdateManifest.fromGitHub(githubRelease).toJson(),
      );
      expect(again.previousVersion, isNull);
      expect(again.visible, isFalse);
      expect(a.requests.length, count);
      again.dispose();
    },
  );
  test(
    'a matching check caches notes for a fresh install without announcing an upgrade',
    () async {
      SharedPreferences.setMockInitialValues({});
      version('1.3.7');
      final bareRelease = {...githubRelease, 'tag_name': '1.3.7'};
      final expected = UpdateManifest.fromGitHub(bareRelease);
      final adapter = _Adapter((_) => body(jsonEncode(bareRelease)));
      final http = _network(adapter);
      final installer = _LinuxInstaller()..canOpenLink = false;
      final first = _portableUpdate(http, temp, installer: installer);
      await first.initialize();
      expect(await first.openInstalledRelease(), isFalse);
      expect(first.openFailed, isFalse);
      expect(
        installer.link.toString(),
        'https://github.com/h4rvey-g/kelivo/releases?q=1.3.7',
      );
      expect(adapter.requests, isEmpty);
      await first.checkForUpdates(manual: true);
      expect(first.check, UpdateCheck.current);
      expect(first.openFailed, isFalse);
      expect(first.release, isNull);
      expect(first.installed!.toJson(), expected.toJson());
      expect(first.previousVersion, isNull);
      first.dispose();

      final offline = _portableUpdate(http, temp, installer: installer);
      await offline.initialize();
      expect(offline.installed!.toJson(), expected.toJson());
      installer.canOpenLink = true;
      expect(await offline.openInstalledRelease(), isTrue);
      expect(
        installer.link.toString(),
        'https://github.com/h4rvey-g/kelivo/releases/tag/1.3.7',
      );
      expect(offline.previousVersion, isNull);
      expect(adapter.requests.single.uri.path, releasePath);
      offline.dispose();

      version('1.3.8');
      final newer = _portableUpdate(http, temp);
      await newer.initialize();
      expect(newer.installed, isNull);
      await newer.checkForUpdates();
      expect(newer.installed, isNull);
      expect(newer.previousVersion, isNull);
      expect(newer.visible, isFalse);
      newer.dispose();
    },
  );
  test('corrupt cached notes do not hide a new release', () async {
    SharedPreferences.setMockInitialValues({'kelivo_update_installed': '{'});
    version('1.3.6');
    final http = _network(_Adapter((_) => body(jsonEncode(githubRelease))));
    final update = UpdateProvider(
      source: UpdateSource(http),
      detectPlatform: () async =>
          const UpdatePlatform(UpdateTarget.releasePage),
    );
    addTearDown(update.dispose);
    await update.checkForUpdates();
    expect(update.installed, isNull);
    expect(update.previousVersion, isNull);
    expect(update.check, UpdateCheck.found);
    expect(update.release!.version, '1.3.7');
  });
  test(
    'cancelled transfer returns to available and can be retried; unwritable desktop opens manually',
    () async {
      SharedPreferences.setMockInitialValues({});
      version('1.3.6');
      final started = Completer<void>(), finish = Completer<void>();
      var first = true;
      final a = _Adapter((o) async {
        if (o.uri.path == releasePath) {
          return body(jsonEncode(githubRelease));
        }
        if (o.method == 'HEAD') {
          return body('', 200, {
            'content-length': ['6'],
          });
        }
        if (first) {
          first = false;
          started.complete();
          await finish.future;
        }
        return body('abcdef');
      });
      final http = _network(a);
      final u = UpdateProvider(
        source: UpdateSource(http),
        downloader: UpdateDownloader(http, cacheRoot: () async => temp),
        installer: _Installer()..auto = false,
        detectPlatform: () async =>
            const UpdatePlatform(UpdateTarget.windowsPortable),
      );
      await u.checkForUpdates();
      final downloading = u.download();
      await started.future;
      expect(u.phase, UpdatePhase.downloading);
      u.cancelDownload();
      finish.complete();
      await downloading;
      expect(u.phase, UpdatePhase.available);
      expect(u.received, 0);
      await u.download();
      expect(u.phase, UpdatePhase.manual);
    },
  );
  test(
    'ARM64 DEB checks, downloads and hands off via GitHub without quitting',
    () async {
      SharedPreferences.setMockInitialValues({});
      version('1.3.6');
      var mirrored = false;
      final adapter = _Adapter((o) {
        expect(
          o.uri.host,
          o.uri.path == releasePath ? 'api.github.com' : 'github.com',
        );
        if (o.uri.path == releasePath) {
          return body(jsonEncode(githubRelease));
        }
        expect(o.uri.pathSegments.last, 'Kelivo_linux_1.3.7_arm64.deb');
        if (!mirrored) return body('', 404);
        return o.method == 'HEAD'
            ? body('', 200, {
                'content-length': ['6'],
              })
            : body('abcdef');
      });
      final http = _network(adapter);
      final installer = _LinuxInstaller();
      final u = UpdateProvider(
        source: UpdateSource(http),
        downloader: UpdateDownloader(http, cacheRoot: () async => temp),
        installer: installer,
        quit: () async => fail('system installer owns the update'),
        detectPlatform: () async =>
            const UpdatePlatform(UpdateTarget.linuxDeb, arch: 'arm64'),
      );
      addTearDown(u.dispose);
      await u.checkForUpdates();
      expect(u.check, UpdateCheck.found);
      expect(u.external, true);
      await u.openRelease();
      expect(
        installer.link.toString(),
        'https://github.com/h4rvey-g/kelivo/releases/tag/v1.3.7',
      );
      mirrored = true;
      await u.checkForUpdates(manual: true);
      expect(u.external, false);
      await u.download();
      expect(u.phase, UpdatePhase.manual);
      u.activeReplyCount = () => 1;
      await u.install();
      expect(await installer.opened!.readAsString(), 'abcdef');
      expect(u.openFailed, false);
      installer.canOpenPackage = false;
      await u.install();
      expect(installer.link, installer.opened!.parent.uri);
      expect(u.openFailed, false);
      installer.link = null;
      installer.launchError = const ProcessException('xdg-open', []);
      await u.install();
      expect(installer.link, installer.opened!.parent.uri);
      expect(u.openFailed, false);
    },
  );
  test(
    'missing optional assets open the release page and become downloadable after the mirror catches up',
    () async {
      SharedPreferences.setMockInitialValues({});
      version('1.3.6');
      var available = false;
      final http = _network(
        _Adapter(
          (o) => o.uri.path == releasePath
              ? body(jsonEncode(githubRelease))
              : available
              ? body('', 200, {
                  'content-length': ['6'],
                })
              : body('', 404),
        ),
      );
      final u = UpdateProvider(
        source: UpdateSource(http),
        downloader: UpdateDownloader(http, cacheRoot: () async => temp),
        detectPlatform: () async =>
            const UpdatePlatform(UpdateTarget.linuxAppImage, arch: 'aarch64'),
      );
      await u.checkForUpdates();
      expect(u.phase, UpdatePhase.available);
      expect(u.external, true);
      available = true;
      await u.checkForUpdates(manual: true);
      expect(u.external, false);
      expect(u.total, 6);
    },
  );
  test(
    'deferred restart waits through a new reply started while the replacement is being staged',
    () async {
      SharedPreferences.setMockInitialValues({});
      version('1.3.6');
      final http = _network(
        _Adapter(
          (o) => o.uri.path == releasePath
              ? body(jsonEncode(githubRelease))
              : o.method == 'HEAD'
              ? body('', 200, {
                  'content-length': ['6'],
                })
              : body('abcdef'),
        ),
      );
      final installer = _Installer();
      final preparing = Completer<void>(), quit = Completer<void>();
      var replies = 1;
      final u = UpdateProvider(
        source: UpdateSource(http),
        downloader: UpdateDownloader(http, cacheRoot: () async => temp),
        installer: installer,
        detectPlatform: () async =>
            const UpdatePlatform(UpdateTarget.windowsPortable),
        quit: () async => quit.complete(),
      );
      u.activeReplyCount = () => replies;
      await u.checkForUpdates();
      await u.download();
      u.waitForReplies();
      expect(installer.handedOff, false);
      installer.preparing = () {
        replies = 1;
        preparing.complete();
      };
      replies = 0;
      await preparing.future;
      await Future<void>.delayed(Duration.zero);
      expect(u.waitingForReplies, true);
      expect(installer.handedOff, false);
      installer.preparing = null;
      replies = 0;
      await quit.future.timeout(const Duration(seconds: 3));
      expect(installer.handedOff, true);
      u.dispose();
    },
  );
  test(
    'rechecking a republished asset discards partial or complete bytes when its size changes',
    () async {
      SharedPreferences.setMockInitialValues({});
      version('1.3.6');
      var size = 6;
      var content = 'old';
      final ranges = <String?>[];
      final http = _network(
        _Adapter((o) {
          if (o.uri.path == releasePath) {
            return body(jsonEncode(githubRelease));
          }
          if (o.method == 'HEAD') {
            return body('', 200, {
              'content-length': ['$size'],
            });
          }
          ranges.add(o.headers['range'] as String?);
          return body(content);
        }),
      );
      final u = _portableUpdate(http, temp);
      await u.checkForUpdates();
      await u.download();
      expect(u.phase, UpdatePhase.failed);
      final file = await u.downloader.package(release.filename(u.platform)!);
      expect(await File('${file.path}.part').length(), 3);
      size = 7;
      content = 'newdata';
      await u.checkForUpdates();
      expect(u.phase, UpdatePhase.available);
      expect(await File('${file.path}.part').exists(), false);
      await u.download();
      expect(await file.readAsString(), content);
      expect(ranges, [null, null]);
      size = 8;
      await u.checkForUpdates(manual: true);
      expect(u.phase, UpdatePhase.available);
      expect(await file.exists(), false);
    },
  );
  test(
    'a restored partial can resume during startup revalidation and the next check honors withdrawal',
    () async {
      SharedPreferences.setMockInitialValues({});
      version('1.3.6');
      final entered = Completer<void>(), finish = Completer<void>();
      var calls = 0, bytes = 0;
      final http = _network(
        _Adapter((o) async {
          if (o.uri.path == releasePath) {
            calls++;
            if (calls == 2) {
              entered.complete();
              await finish.future;
            }
            return body(
              jsonEncode(
                calls == 1
                    ? githubRelease
                    : {...githubRelease, 'tag_name': 'v1.3.6'},
              ),
            );
          }
          if (o.method == 'HEAD') {
            return body('', 200, {
              'content-length': ['6'],
            });
          }
          bytes++;
          return bytes == 1
              ? body('abc')
              : body('def', 206, {
                  'content-range': ['bytes 3-5/6'],
                });
        }),
      );
      final first = _portableUpdate(http, temp);
      await first.checkForUpdates();
      await first.download();
      first.dispose();
      final next = _portableUpdate(http, temp);
      await next.initialize();
      expect(next.phase, UpdatePhase.failed);
      final check = next.checkForUpdates();
      await entered.future;
      await next.download();
      final file = await next.downloader.package(
        release.filename(next.platform)!,
      );
      expect(await file.readAsString(), 'abcdef');
      finish.complete();
      await check;
      expect(next.phase, UpdatePhase.ready);
      expect(await file.exists(), true);
      await next.checkForUpdates();
      expect(next.visible, false);
      expect(await file.exists(), false);
    },
  );
  test(
    'an offline recheck keeps the ready package available for installation',
    () async {
      SharedPreferences.setMockInitialValues({});
      version('1.3.6');
      var offline = false;
      final http = _network(
        _Adapter((o) {
          if (offline) throw const SocketException('Offline');
          if (o.uri.path == releasePath) {
            return body(jsonEncode(githubRelease));
          }
          if (o.method == 'HEAD') {
            return body('', 200, {
              'content-length': ['6'],
            });
          }
          return body('abcdef');
        }),
      );
      final u = _portableUpdate(http, temp);
      await u.checkForUpdates();
      await u.download();
      u.dispose();
      final returning = _portableUpdate(http, temp);
      await returning.initialize();
      offline = true;
      await returning.checkForUpdates();
      expect(returning.check, UpdateCheck.failed);
      expect(returning.phase, UpdatePhase.ready);
      expect(
        await (await returning.downloader.package(
          release.filename(returning.platform)!,
        )).length(),
        6,
      );
    },
  );
  test(
    'an invalid staged bundle is rejected across restart and can be downloaded again',
    () async {
      SharedPreferences.setMockInitialValues({});
      version('1.3.6');
      var gets = 0;
      final http = _network(
        _Adapter((o) {
          if (o.uri.path == releasePath) {
            return body(jsonEncode(githubRelease));
          }
          if (o.method == 'HEAD') {
            return body('', 200, {
              'content-length': ['6'],
            });
          }
          gets++;
          return body(gets == 1 ? 'broken' : 'usable');
        }),
      );
      final installer = _Installer()
        ..preparing = () {
          throw const InvalidUpdatePackage('Wrong bundle ID');
        };
      final u = _portableUpdate(http, temp, installer: installer);
      await u.checkForUpdates();
      await u.download();
      await u.install();
      final file = await u.downloader.package(release.filename(u.platform)!);
      expect(u.invalidPackage, true);
      expect(u.phase, UpdatePhase.failed);
      expect(await file.exists(), false);
      final reopened = _portableUpdate(http, temp);
      await reopened.initialize();
      expect(reopened.invalidPackage, true);
      await reopened.download();
      expect(gets, 2);
      expect(reopened.phase, UpdatePhase.ready);
      expect(reopened.invalidPackage, false);
      expect(await file.readAsString(), 'usable');
    },
  );
  test(
    'a locked partial cannot strand a cancelled transfer in the downloading state',
    () async {
      SharedPreferences.setMockInitialValues({});
      version('1.3.6');
      final entered = Completer<void>(), wait = Completer<void>();
      final http = _network(
        _Adapter((o) async {
          if (o.uri.path == releasePath) {
            return body(jsonEncode(githubRelease));
          }
          if (o.method == 'HEAD') {
            return body('', 200, {
              'content-length': ['6'],
            });
          }
          if (!entered.isCompleted) {
            entered.complete();
            await wait.future;
          }
          return body('abcdef');
        }),
      );
      final u = _portableUpdate(
        http,
        temp,
        downloader: _LockedPartial(http, cacheRoot: () async => temp),
      );
      await u.checkForUpdates();
      final download = u.download();
      await entered.future;
      u.cancelDownload();
      wait.complete();
      await download;
      expect(u.phase, UpdatePhase.failed);
      await u.download();
      expect(u.phase, UpdatePhase.ready);
    },
  );
  test(
    'a locked superseded file loses installation eligibility before cleanup and stays revoked on restart',
    () async {
      SharedPreferences.setMockInitialValues({});
      version('1.3.6');
      var size = 6;
      final http = _network(
        _Adapter((o) {
          if (o.uri.path == releasePath) {
            return body(jsonEncode(githubRelease));
          }
          if (o.method == 'HEAD') {
            return body('', 200, {
              'content-length': ['$size'],
            });
          }
          return body(size == 6 ? 'oldpkg' : 'updated');
        }),
      );
      final downloader = _LockedPackage(http, cacheRoot: () async => temp);
      final installer = _Installer();
      final first = _portableUpdate(
        http,
        temp,
        downloader: downloader,
        installer: installer,
      );
      await first.checkForUpdates();
      await first.download();
      expect(first.phase, UpdatePhase.ready);
      size = 7;
      await first.checkForUpdates(manual: true);
      expect(first.phase, UpdatePhase.failed);
      expect(first.invalidPackage, true);
      expect(first.total, 7);
      await first.install();
      expect(installer.handedOff, false);
      first.dispose();
      final next = _portableUpdate(
        http,
        temp,
        downloader: downloader,
        installer: installer,
      );
      await next.initialize();
      expect(next.phase, UpdatePhase.failed);
      expect(next.total, 7);
      await next.install();
      expect(installer.handedOff, false);
      downloader.locked = false;
      await next.download();
      expect(next.phase, UpdatePhase.ready);
      expect(next.invalidPackage, false);
      final package = await downloader.package(
        release.filename(next.platform)!,
      );
      expect(await package.readAsString(), 'updated');
    },
  );
}
