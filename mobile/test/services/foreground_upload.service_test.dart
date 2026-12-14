import 'dart:async';
import 'dart:io';

import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/data/db/main/database.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/domain/models/store.model.dart';
import 'package:immich_mobile/domain/services/store.service.dart';
import 'package:immich_mobile/entities/store.entity.dart';
import 'package:immich_mobile/infrastructure/repositories/settings.repository.dart';
import 'package:immich_mobile/infrastructure/repositories/store.repository.dart';
import 'package:immich_mobile/platform/connectivity_api.g.dart';
import 'package:immich_mobile/repositories/upload.repository.dart';
import 'package:immich_mobile/services/foreground_upload.service.dart';
import 'package:mocktail/mocktail.dart';

import '../api.mocks.dart';
import '../fixtures/asset.stub.dart';
import '../infrastructure/repository.mock.dart';
import '../mocks/asset_entity.mock.dart';
import '../repository.mocks.dart';
import '../service.mocks.dart';

void main() {
  late ForegroundUploadService sut;
  late MockUploadRepository mockUploadRepository;
  late MockStorageRepository mockStorageRepository;
  late MockBackupRepository mockBackupRepository;
  late MockConnectivityApi mockConnectivityApi;
  late MockAssetMediaRepository mockAssetMediaRepository;
  late MockAssetService mockAssetService;
  late Drift db;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (MethodCall methodCall) async => 'test',
    );
    db = Drift(DatabaseConnection(NativeDatabase.memory(), closeStreamsSynchronously: true));
    await StoreService.init(storeRepository: StoreRepository(db));
    await SettingsRepository.ensureInitialized(db);

    await Store.put(StoreKey.serverEndpoint, 'http://demo.immich.app');
    await Store.put(StoreKey.deviceId, 'device-id');

    registerFallbackValue(File('file'));
    registerFallbackValue(<String, String>{});
  });

  setUp(() {
    mockUploadRepository = MockUploadRepository();
    mockStorageRepository = MockStorageRepository();
    mockBackupRepository = MockBackupRepository();
    mockConnectivityApi = MockConnectivityApi();
    mockAssetMediaRepository = MockAssetMediaRepository();
    mockAssetService = MockAssetService();
    when(() => mockAssetService.getLocalAsset(any())).thenAnswer((_) async => null);
    when(() => mockAssetService.stackEditedUpload(any(), any(), any())).thenAnswer((_) async {});

    sut = ForegroundUploadService(
      mockUploadRepository,
      mockStorageRepository,
      mockBackupRepository,
      mockConnectivityApi,
      mockAssetMediaRepository,
      mockAssetService,
    );
  });

  List<Map<String, String>> captureFields() {
    final captured = <Map<String, String>>[];
    when(
      () => mockUploadRepository.uploadFile(
        file: any(named: 'file'),
        originalFileName: any(named: 'originalFileName'),
        fields: any(named: 'fields'),
        cancelToken: any(named: 'cancelToken'),
        onProgress: any(named: 'onProgress'),
        logContext: any(named: 'logContext'),
      ),
    ).thenAnswer((invocation) async {
      final fields = invocation.namedArguments[#fields] as Map<String, String>;
      captured.add(Map.of(fields));
      return UploadResult.success(remoteAssetId: 'remote-${captured.length}');
    });
    return captured;
  }

  List<String> captureOriginalFileNames() {
    final captured = <String>[];
    when(
      () => mockUploadRepository.uploadFile(
        file: any(named: 'file'),
        originalFileName: any(named: 'originalFileName'),
        fields: any(named: 'fields'),
        cancelToken: any(named: 'cancelToken'),
        onProgress: any(named: 'onProgress'),
        logContext: any(named: 'logContext'),
      ),
    ).thenAnswer((invocation) async {
      captured.add(invocation.namedArguments[#originalFileName] as String);
      return UploadResult.success(remoteAssetId: 'remote-${captured.length}');
    });
    return captured;
  }

  group('uploadCandidates', () {
    setUp(() {
      when(() => mockStorageRepository.clearCache()).thenAnswer((_) async {});
      when(() => mockConnectivityApi.getCapabilities()).thenAnswer((_) async => [NetworkCapability.unmetered]);
    });

    List<LocalAsset> stubCandidates(String userId, int count) {
      final assets = List.generate(count, (index) => LocalAssetStub.image1.copyWith(id: '$userId-$index'));
      final entity = MockAssetEntity();
      when(() => entity.isLivePhoto).thenReturn(false);
      when(() => mockBackupRepository.getCandidates(userId)).thenAnswer((_) async => assets);
      for (final asset in assets) {
        when(() => mockStorageRepository.getAssetEntityForAsset(asset)).thenAnswer((_) async => entity);
        when(() => mockStorageRepository.isAssetAvailableLocally(asset.id)).thenAnswer((_) async => true);
        when(() => mockStorageRepository.getFileForAsset(asset.id)).thenAnswer((_) async => File('/${asset.id}.jpg'));
        when(() => mockAssetMediaRepository.getOriginalFilename(asset.id)).thenAnswer((_) async => asset.name);
      }
      return assets;
    }

    void stubUploads(Future<UploadResult> Function(String id) upload) {
      when(
        () => mockUploadRepository.uploadFile(
          file: any(named: 'file'),
          originalFileName: any(named: 'originalFileName'),
          fields: any(named: 'fields'),
          cancelToken: any(named: 'cancelToken'),
          onProgress: any(named: 'onProgress'),
          logContext: any(named: 'logContext'),
        ),
      ).thenAnswer((invocation) {
        final fields = invocation.namedArguments[#fields] as Map<String, String>;
        return upload(fields['deviceAssetId']!);
      });
    }

    test('service cancel stops all active runs', () async {
      stubCandidates('run-a', 6);
      stubCandidates('run-b', 6);
      final startedA = Completer<void>();
      final startedB = Completer<void>();
      final result = Completer<UploadResult>();
      final uploadsA = <String>[];
      final uploadsB = <String>[];
      stubUploads((id) {
        final uploads = id.startsWith('run-a-') ? uploadsA : uploadsB;
        final started = id.startsWith('run-a-') ? startedA : startedB;
        uploads.add(id);
        if (uploads.length == 3) {
          started.complete();
        }
        return result.future;
      });

      final runA = sut.uploadCandidates('run-a', Completer<void>());
      await startedA.future;
      final runB = sut.uploadCandidates('run-b', Completer<void>());
      await startedB.future;
      sut.cancel();
      result.complete(UploadResult.success(remoteAssetId: 'remote'));
      await Future.wait([runA, runB]);

      expect(uploadsA, hasLength(3));
      expect(uploadsB, hasLength(3));
    });

    for (final sequential in [false, true]) {
      final mode = sequential ? 'sequential' : 'worker pool';
      final workers = sequential ? 1 : 3;

      test('a cancelled older run cannot stop a newer $mode run', () async {
        stubCandidates('run-a', 6);
        final candidatesB = stubCandidates('run-b', 6);
        final startedA = Completer<void>();
        final startedB = Completer<void>();
        final resultA = Completer<UploadResult>();
        final resultB = Completer<UploadResult>();
        final uploadsA = <String>[];
        final uploadsB = <String>[];
        final succeededB = <String>[];

        stubUploads((id) {
          if (id.startsWith('run-a-')) {
            uploadsA.add(id);
            if (uploadsA.length == 3) {
              startedA.complete();
            }
            return resultA.future;
          }
          uploadsB.add(id);
          if (uploadsB.length == workers) {
            startedB.complete();
          }
          return resultB.future;
        });

        final cancelA = Completer<void>();
        final runA = sut.uploadCandidates('run-a', cancelA);
        await startedA.future;
        cancelA.complete();

        final runB = sut.uploadCandidates(
          'run-b',
          Completer<void>(),
          useSequentialUpload: sequential,
          callbacks: UploadCallbacks(onSuccess: (id, _) => succeededB.add(id)),
        );
        await startedB.future;

        // With the old shared flag, B resets it while holding its first wave in flight.
        // Wait for A's cancelled results to be processed before releasing B.
        resultA.complete(UploadResult.cancelled());
        await runA;
        resultB.complete(UploadResult.success(remoteAssetId: 'remote-b'));
        await runB;

        expect(uploadsA, hasLength(3));
        expect(uploadsB, unorderedEquals(candidatesB.map((asset) => asset.id)));
        expect(succeededB, unorderedEquals(candidatesB.map((asset) => asset.id)));
      });

      for (final stop in ['cancelled result', 'quota exceeded', 'cancel token', 'service cancel']) {
        test('$mode stops its own run on $stop and allows a later run', () async {
          stubCandidates('run', 6);
          final started = Completer<void>();
          final result = Completer<UploadResult>();
          final uploads = <String>[];
          final errors = <String>[];
          stubUploads((id) {
            uploads.add(id);
            if (uploads.length == workers) {
              started.complete();
            }
            return result.future;
          });

          final cancelToken = Completer<void>();
          final run = sut.uploadCandidates(
            'run',
            cancelToken,
            useSequentialUpload: sequential,
            callbacks: UploadCallbacks(onError: (_, message) => errors.add(message)),
          );
          await started.future;
          if (stop == 'cancel token') {
            cancelToken.complete();
          } else if (stop == 'service cancel') {
            sut.cancel();
          }
          result.complete(
            stop == 'cancelled result'
                ? UploadResult.cancelled()
                : stop == 'quota exceeded'
                ? UploadResult.error(errorMessage: 'Quota has been exceeded!')
                : UploadResult.success(remoteAssetId: 'remote'),
          );
          await run;

          expect(uploads, hasLength(workers));
          expect(errors, stop == 'quota exceeded' ? List.filled(workers, 'Quota has been exceeded!') : isEmpty);

          final laterCandidates = stubCandidates('later', 6);
          final laterUploads = <String>[];
          stubUploads((id) async {
            laterUploads.add(id);
            return UploadResult.success(remoteAssetId: 'remote-later');
          });
          await sut.uploadCandidates('later', Completer<void>(), useSequentialUpload: sequential);
          expect(laterUploads, unorderedEquals(laterCandidates.map((asset) => asset.id)));
        });
      }
    }
  });

  group('uploadSingleAsset', () {
    test('should upload the motion part hidden and keep the still image visible', () async {
      final asset = LocalAssetStub.image1;
      final mockEntity = MockAssetEntity();
      final stillFile = File('/path/to/still.heic');
      final videoFile = File('/path/to/motion.mov');

      when(() => mockEntity.isLivePhoto).thenReturn(true);
      when(() => mockStorageRepository.getAssetEntityForAsset(asset)).thenAnswer((_) async => mockEntity);
      when(() => mockStorageRepository.isAssetAvailableLocally(asset.id)).thenAnswer((_) async => true);
      when(() => mockStorageRepository.getFileForAsset(asset.id)).thenAnswer((_) async => stillFile);
      when(() => mockStorageRepository.getMotionFileForAsset(asset)).thenAnswer((_) async => videoFile);
      when(() => mockAssetMediaRepository.getOriginalFilename(asset.id)).thenAnswer((_) async => 'live.heic');

      final captured = captureFields();

      await sut.uploadSingleAsset(asset, null, callbacks: const UploadCallbacks());

      expect(captured, hasLength(2));
      expect(captured[0]['visibility'], equals('hidden'));
      expect(captured[0].containsKey('livePhotoVideoId'), isFalse);
      expect(captured[1].containsKey('visibility'), isFalse);
      expect(captured[1]['livePhotoVideoId'], equals('remote-1'));
    });

    test('should not set visibility for a regular photo', () async {
      final asset = LocalAssetStub.image1;
      final mockEntity = MockAssetEntity();
      final stillFile = File('/path/to/photo.jpg');

      when(() => mockEntity.isLivePhoto).thenReturn(false);
      when(() => mockStorageRepository.getAssetEntityForAsset(asset)).thenAnswer((_) async => mockEntity);
      when(() => mockStorageRepository.isAssetAvailableLocally(asset.id)).thenAnswer((_) async => true);
      when(() => mockStorageRepository.getFileForAsset(asset.id)).thenAnswer((_) async => stillFile);
      when(() => mockAssetMediaRepository.getOriginalFilename(asset.id)).thenAnswer((_) async => 'photo.jpg');

      final captured = captureFields();

      await sut.uploadSingleAsset(asset, null, callbacks: const UploadCallbacks());

      expect(captured, hasLength(1));
      expect(captured[0].containsKey('visibility'), isFalse);
    });

    test('corrects the extension when iOS returns a rendered file for a .dng asset', () async {
      final asset = LocalAssetStub.image1;
      final mockEntity = MockAssetEntity();
      final stillFile = File('/path/to/IMG_6499.jpg');

      when(() => mockEntity.isLivePhoto).thenReturn(false);
      when(() => mockStorageRepository.getAssetEntityForAsset(asset)).thenAnswer((_) async => mockEntity);
      when(() => mockStorageRepository.isAssetAvailableLocally(asset.id)).thenAnswer((_) async => true);
      when(() => mockStorageRepository.getFileForAsset(asset.id)).thenAnswer((_) async => stillFile);
      when(() => mockAssetMediaRepository.getOriginalFilename(asset.id)).thenAnswer((_) async => 'IMG_6499.dng');

      final names = captureOriginalFileNames();

      await sut.uploadSingleAsset(asset, null, callbacks: const UploadCallbacks());

      expect(names, equals(['IMG_6499.jpg']));
    });

    test('keeps the .dng extension for a genuine RAW original', () async {
      final asset = LocalAssetStub.image1;
      final mockEntity = MockAssetEntity();
      final stillFile = File('/path/to/IMG_5210.dng');

      when(() => mockEntity.isLivePhoto).thenReturn(false);
      when(() => mockStorageRepository.getAssetEntityForAsset(asset)).thenAnswer((_) async => mockEntity);
      when(() => mockStorageRepository.isAssetAvailableLocally(asset.id)).thenAnswer((_) async => true);
      when(() => mockStorageRepository.getFileForAsset(asset.id)).thenAnswer((_) async => stillFile);
      when(() => mockAssetMediaRepository.getOriginalFilename(asset.id)).thenAnswer((_) async => 'IMG_5210.dng');

      final names = captureOriginalFileNames();

      await sut.uploadSingleAsset(asset, null, callbacks: const UploadCallbacks());

      expect(names, equals(['IMG_5210.dng']));
    });

    test('borrows the extension from the asset name for an extensionless name (DJI/Fusion)', () async {
      final asset = LocalAssetStub.image1;
      final mockEntity = MockAssetEntity();
      final stillFile = File('/path/to/DJI_0001');

      when(() => mockEntity.isLivePhoto).thenReturn(false);
      when(() => mockStorageRepository.getAssetEntityForAsset(asset)).thenAnswer((_) async => mockEntity);
      when(() => mockStorageRepository.isAssetAvailableLocally(asset.id)).thenAnswer((_) async => true);
      when(() => mockStorageRepository.getFileForAsset(asset.id)).thenAnswer((_) async => stillFile);
      when(() => mockAssetMediaRepository.getOriginalFilename(asset.id)).thenAnswer((_) async => 'DJI_0001');

      final names = captureOriginalFileNames();

      await sut.uploadSingleAsset(asset, null, callbacks: const UploadCallbacks());

      expect(names, equals(['DJI_0001.jpg']));
    });

    test('stacks a plain photo after its upload', () async {
      final asset = LocalAssetStub.image1.copyWith(checksum: 'sha');
      final mockEntity = MockAssetEntity();
      final stillFile = File('/path/to/photo.jpg');

      when(() => mockEntity.isLivePhoto).thenReturn(false);
      when(() => mockStorageRepository.getAssetEntityForAsset(asset)).thenAnswer((_) async => mockEntity);
      when(() => mockStorageRepository.isAssetAvailableLocally(asset.id)).thenAnswer((_) async => true);
      when(() => mockStorageRepository.getFileForAsset(asset.id)).thenAnswer((_) async => stillFile);
      when(() => mockAssetMediaRepository.getOriginalFilename(asset.id)).thenAnswer((_) async => 'photo.jpg');
      captureFields();

      await sut.uploadSingleAsset(asset, null, callbacks: const UploadCallbacks());

      verify(() => mockAssetService.getLocalAsset(asset.id)).called(1);
      verify(() => mockAssetService.stackEditedUpload(asset.localId!, 'remote-1', 'sha')).called(1);
      verifyNoMoreInteractions(mockAssetService);
    });

    test('stacks the still of a live photo, not its video', () async {
      final asset = LocalAssetStub.image1.copyWith(checksum: 'sha');
      final mockEntity = MockAssetEntity();
      final stillFile = File('/path/to/still.heic');
      final videoFile = File('/path/to/motion.mov');

      when(() => mockEntity.isLivePhoto).thenReturn(true);
      when(() => mockStorageRepository.getAssetEntityForAsset(asset)).thenAnswer((_) async => mockEntity);
      when(() => mockStorageRepository.isAssetAvailableLocally(asset.id)).thenAnswer((_) async => true);
      when(() => mockStorageRepository.getFileForAsset(asset.id)).thenAnswer((_) async => stillFile);
      when(() => mockStorageRepository.getMotionFileForAsset(asset)).thenAnswer((_) async => videoFile);
      when(() => mockAssetMediaRepository.getOriginalFilename(asset.id)).thenAnswer((_) async => 'live.heic');
      captureFields();

      await sut.uploadSingleAsset(asset, null, callbacks: const UploadCallbacks());

      verify(() => mockAssetService.getLocalAsset(asset.id)).called(1);
      verify(() => mockAssetService.stackEditedUpload(asset.localId!, 'remote-2', 'sha')).called(1);
      verifyNoMoreInteractions(mockAssetService);
    });

    test('does not upload a photo the server already has', () async {
      final asset = LocalAssetStub.image1.copyWith(checksum: 'sha');
      final succeeded = <String>[];
      when(() => mockAssetService.getLocalAsset(asset.id)).thenAnswer((_) async => asset.copyWith(remoteId: 'remote'));

      await sut.uploadSingleAsset(
        asset,
        null,
        callbacks: UploadCallbacks(onSuccess: (_, remoteId) => succeeded.add(remoteId)),
      );

      expect(succeeded, equals(['remote']));
      verify(() => mockAssetService.stackEditedUpload(asset.localId!, 'remote', 'sha')).called(1);
      verifyZeroInteractions(mockStorageRepository);
      verifyZeroInteractions(mockUploadRepository);
    });
  });
}
